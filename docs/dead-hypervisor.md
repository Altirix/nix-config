# A dead hypervisor

What to do when andromeda, bode or centaurus is gone, and how to get its VMs back. Nobody has run this guide from start
to end. **Untested** marks the steps that come only from reading the code and the tools' own documentation.

The examples have `bode` dead and `centaurus` alive. "On a survivor" means as `admin` on a hypervisor that still runs.
"On the WSL box" means in an up to date checkout of this repo. `auth` is in the Incus project `internal`, the
[incus README](../modules/services/incus/README.md#projects) has the others.

## What is lost

| Where it was | After one hypervisor dies |
|---|---|
| Pool `ceph`: `logs-data`, `metrics-data`, `rea-data`, ISOs | Safe. The other two have it. |
| Pool `nvme`: the disk of every VM on that hypervisor | Lost with its disks. No other machine has a copy. |
| Pool `bulk` | The same |
| Snapshots of a VM, and dumps in its `/var/backup` | Lost too. They are on the same disks. |
| Incus' cluster, projects, networks, profiles and address pins | Safe. Each hypervisor has the cluster database, and this repo makes them again. |
| The host key, which opens the host's sops files | Lost. An admin device opens the files too, so a new key can be added. |

**Off-site backups are off on every host.** Until they are on ([backup README](../modules/services/backup/README.md)), a VM
whose disk is lost starts empty. [Each VM](#each-vm) says what that means. [Before it happens](#before-it-happens) has
a way to keep a second copy in the lab until then.

On bode and centaurus both halves of the `nvme` mirror are on one card. If the card dies, all VMs on that host are lost,
with the rest of the machine fine.

## First

1. Do not restart, deploy or power off another hypervisor. Ceph and Incus need two of the three. With two down, every VM
   stops.
2. Turn the dead one off and unplug it. If it only lost its network, it still runs its VMs, and a second copy of one would
   write to the same Ceph volume.
3. On a survivor, look at what is left:

   ```sh
   sudo ceph -s                     # 2 of 3 mons in quorum, 4 of 6 OSDs up
   sudo ceph osd pool ls detail     # size 3 and min_size 2: data stays available on two hosts
   incus cluster list               # the dead one is OFFLINE
   incus list --all-projects -c ensL                # its VMs, state ERROR. Save this list.
   ```

   `degraded` in `ceph -s` is normal until the third host is back.

4. Find out what died:

   | Dead | Do |
   |---|---|
   | Board, CPU, memory or power supply. The disks are fine | [A](#a-the-disks-are-fine). Nothing is lost. |
   | One boot disk, one SATA disk or one disk of a mirror | Not this guide. The host still runs, replace the disk. |
   | Both boot disks. The NVMe disks are fine | [B](#b-only-the-boot-disks-died). The VMs come back. |
   | The NVMe pool. The host still runs | [C](#c-the-nvme-pool-died) |
   | Everything, or the machine is gone | [D](#d-everything-is-gone) |

If the machine was stolen, its boot disks hold the host key in plain text. It opens `secrets/compute.yaml`. Replace the
values in that file too, and those of each VM that ran there.

## A. The disks are fine

Put all the disks in a machine that works, in the same slots if it is the same board. Do not remove the host from the
cluster and do not install it again. It starts as itself, and so do its VMs. Any UEFI machine can boot the disks.

A different board can name its network ports differently. The host then has no network, and it has no console password.
So look at the names first (**untested**):

1. Start the [installer](#start-the-installer) and compare `ip -br link` with `hosts/compute/bode/networking.nix`:
   `homelab.lan.interface` and `homelab.mesh.interfaces`.
2. The same: import nothing, restart from the disks.
3. Different: correct the file on the WSL box and commit it. In the installer, import the root pool:

   ```sh
   zpool import -f -N boot-zfs-mirror
   zpool import -f -N nvme-zfs-mirror2         # andromeda: nvme-zfs-raid10
   zpool import -f -N usb-zfs-mirror2-slog
   ```

   Then, on the WSL box, install the new system over the old one. `--disko-mode mount` formats nothing:

   ```sh
   nixos-anywhere --flake .#bode --target-host root@10.90.0.18 --disko-mode mount --phases disko,install,reboot
   ```

If you import a pool in the installer, export it before you restart by hand (`zpool export -a`). Otherwise the host refuses
to import its root.

Then do the [checks](#checks).

## B. Only the boot disks died

The VMs' disks are whole, but Incus' record of them must be made again. All of this is **untested**.

**Never run `nixos-anywhere` without `--disko-mode format` here.** Its default wipes every disk in `storage.nix`, the
VMs' too.

1. Do [Remove the dead host](#remove-the-dead-host), but not its `ceph osd destroy`: the OSDs are on the SATA disks and
   come back by themselves.
2. Do [Prepare the config](#prepare-the-config) with the two new boot disks.
3. Start the [installer](#start-the-installer). Clear the two new boot disks if they were used before. Check each name
   twice:

   ```sh
   wipefs -a /dev/disk/by-id/<new boot disk>
   ```

4. In the installer, move the old datasets aside. Incus only joins with empty ones:

   ```sh
   zpool import -f -N nvme-zfs-mirror2         # andromeda: nvme-zfs-raid10
   zfs rename nvme-zfs-mirror2/vm nvme-zfs-mirror2/vm-old
   zpool import -f -N usb-zfs-mirror2-slog
   zfs rename usb-zfs-mirror2-slog/bulk usb-zfs-mirror2-slog/bulk-old
   ```

5. On the WSL box, install. `format` makes only what is missing:

   ```sh
   nixos-anywhere --flake .#bode --target-host root@10.90.0.18 --disko-mode format --extra-files /tmp/bode
   ```

6. Do the [checks](#checks). The host must be back in the cluster before the next step.
7. On bode, move each VM's two datasets back, then let Incus find them:

   ```sh
   sudo zfs list -r -o name nvme-zfs-mirror2/vm-old/virtual-machines
   sudo zfs rename nvme-zfs-mirror2/vm-old/virtual-machines/internal_auth nvme-zfs-mirror2/vm/virtual-machines/internal_auth
   sudo zfs rename nvme-zfs-mirror2/vm-old/virtual-machines/internal_auth.block nvme-zfs-mirror2/vm/virtual-machines/internal_auth.block
   incus admin recover       # no other pool to add, scan: yes, recover: yes
   incus start --project internal auth
   ```

   A VM that you already made again elsewhere under that name has to go first, or stays as it is.
8. Look in `bulk-old` in the same way. Destroy the `-old` datasets only when every VM runs.

## C. The NVMe pool died

First look whether it is really gone:

```sh
sudo zpool status
```

- `DEGRADED`: nothing is lost yet. Move the VMs away one at a time, then replace the disk:

  ```sh
  incus stop --project internal auth
  incus move --project internal auth --target centaurus
  incus start --project internal auth
  ```

- Gone or `SUSPENDED`: the VMs on it are lost. The host's OSDs and mon still run, but it will not start again without the
  pool, so do not restart it to try. Bring its VMs back with a new install of the host (**untested**): turn it off and do
  [D](#d-everything-is-gone) with a new card. The install wipes the healthy SATA and boot disks too, and Ceph fills the new
  OSDs from the other two hosts.

## D. Everything is gone

New hardware can take days. The VMs do not have to wait for it.

1. [Remove the dead host](#remove-the-dead-host).
2. [Bring the VMs back](#bring-the-vms-back) on the two survivors.
3. When there is new hardware: [Prepare the config](#prepare-the-config), [Start the installer](#start-the-installer), then
   [Install](#install).
4. Do the [checks](#checks), then [move VMs back](#move-vms-back).

### Remove the dead host

Only when its boot disks will not come back. On a survivor (**untested**):

```sh
incus cluster remove bode --force
```

Incus then forgets the VMs that were on it, so their names are free again. Their disks and the volumes in `ceph` are not
touched. This has to happen before the new install:

- a new host cannot join while the old name is in the cluster,
- andromeda is the seed (`modules/compute.nix`). If no other member answers, it tries to make a new cluster. The pool in
  Ceph stops that, but it can leave a half-made Incus behind.

For a host whose SATA disks are gone or will be wiped, free the OSD ids. Without this the new OSDs are never made
(`already in use` in the journal). Ids per host are in the [ceph README](../modules/services/ceph/README.md#osd-ids):

```sh
sudo ceph osd tree                                  # bode's are 20 and 21, both down
sudo ceph osd destroy 20 --yes-i-really-mean-it
sudo ceph osd destroy 21 --yes-i-really-mean-it
```

Leave the mon alone. The new one takes the same name and address and copies the data from the others.

### Prepare the config

On the WSL box.

1. Put the new disks' ids in `hosts/compute/bode/storage.nix`. Change the ids only. Never rename `boot1`, `sata1` and so on,
   and keep the order of `ceph.disks`. The installer shows the ids:

   ```sh
   ls -l /dev/disk/by-id | grep -v part
   ```

2. On a different board, also check the port names in `networking.nix` (`ip -br link` in the installer) and the modules in
   `hardware-configuration.nix`. Keep the host's name, address, `nodeId` and `system.stateVersion`.
3. Make a host key, and print its age key:

   ```sh
   install -d -m 755 /tmp/bode/etc/ssh
   ssh-keygen -t ed25519 -N "" -C bode -f /tmp/bode/etc/ssh/ssh_host_ed25519_key
   nix run nixpkgs#ssh-to-age -- -i /tmp/bode/etc/ssh/ssh_host_ed25519_key.pub
   ```

4. Put that age key on the `&host_bode` line of `.sops.yaml`, then give it the secrets:

   ```sh
   sops updatekeys secrets/compute.yaml
   git add -A && git commit -m "bode: new disks and host key"
   git push
   ```

5. Forget the old host key:

   ```sh
   ssh-keygen -R bode.mgmt.internal
   ssh-keygen -R 10.90.0.18
   ```

andromeda only: its vGPU driver needs a zip that NVIDIA does not offer for download
([vgpu README](../modules/services/vgpu/README.md#host)). Add your copy to the store of the WSL box first. Without a copy,
set `homelab.vgpu.enable = false` in `hosts/compute/andromeda/default.nix` and install without the card.

### Start the installer

Boot the NixOS minimal ISO from USB, with a screen and keyboard. The switch port has only tagged VLANs, so set the
management address by hand (**untested**). Port and address are in the host's `networking.nix`:

| Host | Port | Address |
|---|---|---|
| andromeda | `enp7s0` | `10.90.0.11/24` |
| bode | `enp8s0` | `10.90.0.18/24` |
| centaurus | `enp8s0` | `10.90.0.19/24` |

```sh
sudo -i
passwd                              # for this installer only
ip link set enp8s0 up
ip link add link enp8s0 name mgmt type vlan id 90
ip address add 10.90.0.18/24 dev mgmt
ip link set mgmt up
ip route add default via 10.90.0.1
echo nameserver 10.90.0.1 > /etc/resolv.conf
```

### Install

This wipes every disk in the host's `storage.nix`. Connect the two mesh cables first, the new host joins Ceph and Incus
through them. On the WSL box:

```sh
nixos-anywhere --flake .#bode --target-host root@10.90.0.18 --extra-files /tmp/bode
rm -r /tmp/bode
```

After the restart the host makes its mon, mgr and OSDs and joins Incus by itself. Each part tries again every 15 seconds
until it works.

### Checks

On the new host:

```sh
sudo ceph -s                        # 3 mons in quorum, 6 OSDs up and in
incus cluster list                  # all three, ONLINE
systemctl --failed
```

Ceph copies its data back first. Wait until all PGs are `active+clean` before you restart or deploy another hypervisor.

If something does not come up:

```sh
journalctl -b -u incus-bootstrap -u 'ceph-*-bootstrap'
```

| You see | Do |
|---|---|
| `no cluster member handed out a join token yet`, or `... is in a cluster but gave no join token` | Remove the old name from the cluster ([above](#remove-the-dead-host)). Check the mesh: `ping 10.255.0.1`, `.2`, `.3`. |
| `The osd ID 20 is already in use` | `sudo ceph osd destroy 20 --yes-i-really-mean-it` |
| An OSD is up but not in | `sudo ceph osd in 20` |
| On andromeda, `Pool 'incus' in cluster 'ceph' seems to be in use by another Incus instance` | It reached no other member and tried to make a new cluster. Never set `force_reuse`. Check the mesh (the row above), it tries again. If it still does not join, see below. |
| No secrets in `/run/secrets` | The host key does not match `.sops.yaml`. Compare it with `ssh-to-age`. |

**andromeda does not join** (**untested**): a failed try can leave storage pools in its own Incus that stop the next one.
Start over with an empty Incus, once `ping 10.255.0.2` and `ping 10.255.0.3` answer. Only do this on a fresh install with
no VMs on it. In case B, `vm-old` and `bulk-old` stay as they are:

```sh
sudo systemctl stop incus.service incus.socket
findmnt -rno TARGET | grep '^/var/lib/incus/' | sort -r | xargs -r sudo umount -l
sudo rm -rf /var/lib/incus
sudo umount /mnt/vm /mnt/bulk
sudo zfs destroy -r nvme-zfs-raid10/vm
sudo zfs create -o mountpoint=legacy -o recordsize=16K nvme-zfs-raid10/vm
sudo zfs destroy -r usb-zfs-mirror2-slog/bulk
sudo zfs create -o mountpoint=legacy -o recordsize=1M usb-zfs-mirror2-slog/bulk
sudo mount /mnt/vm
sudo mount /mnt/bulk
sudo systemctl start incus.socket incus.service
```

Last, on any hypervisor, remove the trust in the old host's metrics certificate. There are two `metrics-bode` now, the older
one goes:

```sh
incus config trust list
incus config trust remove <fingerprint>
```

On the WSL box, `homelab-deploy status` must show the host up to date.

## Bring the VMs back

Start with `auth`: the sites behind sign-in and MCP need it. Then `dls` and `monitoring`, then the apps. Leave the CI
VMs for last, or off, when memory is short.

### From a standby copy

If there is a copy ([Before it happens](#before-it-happens)), use it. It has the VM's host key, so no secret changes. After
[Remove the dead host](#remove-the-dead-host), on a survivor (**untested**):

```sh
incus rename --project internal auth-standby auth
incus start --project internal auth
```

It is as old as the last copy.

### From nothing

1. On the WSL box, make a new host key, as for a hypervisor. Only the VMs with a file in
   `creation_rules` of `.sops.yaml` need one. `partdb`, `inventree`, `dls`, `vault` and the CI VMs do not, leave out steps 1 and 2 and
   `--extra-files` for them:

   ```sh
   install -d -m 755 /tmp/auth/etc/ssh
   ssh-keygen -t ed25519 -N "" -C auth -f /tmp/auth/etc/ssh/ssh_host_ed25519_key
   nix run nixpkgs#ssh-to-age -- -i /tmp/auth/etc/ssh/ssh_host_ed25519_key.pub
   ```

2. Put the age key on the VM's `&host_...` line in `.sops.yaml`. Then give it its secrets, commit and push:

   ```sh
   sops updatekeys secrets/*.yaml hosts/*/*/secrets.yaml
   git add -A && git commit -m "auth: new host key"
   git push
   ssh-keygen -R auth.labs.internal
   ```

3. Install it as in [Add a VM](../hosts/README.md#add-a-vm), from `incus init` on, and name the survivor:

   ```sh
   incus init auth --project internal --empty --vm -p default -p auth --target centaurus
   ```

   Its profile and address pin are still there, so no hypervisor needs a deploy. The router still has its name and rules, so
   `homelab-router apply` is not needed either. If the installer stops at `Access Denied`, turn Secure Boot off for this VM:
   `incus config set --project internal auth security.secureboot=false`.

4. Attach its volume from `ceph`, if it has one. **Do not format it.** Leave out the `mkfs.ext4` of the other READMEs, the
   data is still on it:

   ```sh
   incus config device add --project internal monitoring data disk pool=ceph source=logs-data
   incus config device add --project internal monitoring metrics disk pool=ceph source=metrics-data
   incus config device add --project agents mcp-sandbox data disk pool=ceph source=rea-data
   ```

   If Incus says that a volume is in use, check that the dead host is off. Its lock ends after about a minute.

5. Restore its data, if there is a backup: [Restoring](../modules/services/backup/README.md#restoring).

### Each VM

"Lost" is what is gone today, with no off-site backup and no standby copy.

| VM | Lost | By hand after the install |
|---|---|---|
| `auth` | Passkeys and passwords. People, groups and clients come back from this repo, but people get new ids | A new sign-in link for each person ([sso README](../modules/services/sso/README.md#set-up), step 4). Put the new ids in Switchboard's scopes. Balance and Finance can take a person for a new one |
| `balance` | Every group, expense and receipt photo, all of Finance | Nothing brings them back |
| `paperless` | Every document and tag | Import the originals again, if you still have them |
| `vault` | Every password that no app still holds | Before an app signs out, export from it. Then make the account again and import ([vaultwarden README](../modules/services/vaultwarden/README.md#when-the-lab-is-down)) |
| `partdb`, `inventree` | The parts, stock and attachments | Enter them again |
| `llm` | Open WebUI's accounts, chats and uploads | |
| `mcp-data` | The memory graph, the relay's deploy keys | Add each project's new deploy key on GitHub ([switchboard README](../modules/services/switchboard/README.md)) |
| `mcp-sandbox` | Nothing, `rea-data` is in `ceph` | Attach the volume. Take the `clean` snapshot again ([mcp README](../modules/services/mcp/README.md)) |
| `monitoring` | Changes made in Grafana by hand. Logs and metrics are in `ceph` | Attach the two volumes |
| `mcp-web` | Nothing | |
| `dls` | The root certificate that the vGPU guests trust | Give each guest the new certificate and a new token ([vgpu README](../modules/services/vgpu/README.md#guest)) |
| `ci-1`, `ci-2`, `ci-3` | What long CI tests kept to carry on from | Install it again, then remove its old host key on `ci-control` ([ci-control README](../modules/services/ci-control/README.md#when-a-job-waits)) |
| `ci-control` | The GitHub token and its ssh key | Set it up again ([ci-control README](../modules/services/ci-control/README.md#set-up)) |
| `github-mirror` | The GitHub token. It is on the storage server, and so are its copies | Put a token on it ([github-mirror README](../modules/services/github-mirror/README.md#set-up)) |
| `dev` | T3 Code's threads, work that was not pushed, the agents' sign-ins | Set it up again ([code README](../modules/services/code/README.md)) |
| `contexthole` | What the dashboard stored | Set it up again ([contexthole README](../modules/services/contexthole/README.md)) |
| `Windows-11` | Everything on it | Install it again ([incus README](../modules/services/incus/README.md#windows-vms)) |

### Move VMs back

When Ceph is healthy again. The VM is off for as long as its disk takes to copy:

```sh
incus stop --project internal auth
incus move --project internal auth --target bode
incus start --project internal auth
```

Keep `ci-1` on bode, `ci-2` on centaurus and `ci-3` on andromeda: each has the size that fits there. A guest with a vGPU slice only runs on andromeda.

## Before it happens

Do these now, while all three run.

1. Save where each VM runs, outside the lab. This repo does not know it. On a hypervisor:

   ```sh
   incus list --all-projects -c ensL
   ```

2. Keep a copy of the vGPU zip outside andromeda.
3. Keep a NixOS minimal ISO on a USB stick.
4. Until off-site backups are on, keep a standby copy of the VMs that hold data you cannot make again: `auth`, `vault`, `balance`,
   `paperless`, `partdb`, `inventree`, `llm`, `mcp-data`, `dls`. The copy must be on another hypervisor than the VM, in its
   `nvme` pool. The VM keeps running (**untested**). For a VM that is not on centaurus:

   ```sh
   incus copy --project internal auth auth-standby --target centaurus --stateless --instance-only
   ```

   To bring the copy up to date later:

   ```sh
   incus copy --project internal auth auth-standby --target centaurus --stateless --instance-only --refresh
   ```

   Never start the copy while the VM runs. The copy is what the disk held at that moment, as after a power cut. It helps
   against a dead hypervisor. It does not help against fire, theft or a mistake that you copy along, so it does not replace
   the backups.
