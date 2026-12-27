# Incus

A cluster across the three hypervisors (`modules/compute.nix`), bootstrapped and preseeded by
`scripts/incus-bootstrap.sh` on every member at every start. Networks, pools, projects and profiles are
cluster-wide, per host keys go in `homelab.incus.members`.

With `homelab.incus.cluster.enable = false` it is a server on its own, for the storage server
([shares README](../shares/README.md)): no join key, no relay to other members. `ssh <name>.incus` works through that server.

## Projects

Each VM of the cluster is in the project of its labs zone ([networking README](../../networking/README.md)). The address
in the VM's `networking.nix` decides it, `zones` in `modules/compute.nix` has the list.

| Project | Zone | VMs |
|---|---|---|
| `internal` | `10.100.0` shared | auth, vault, monitoring, dls |
| `agents` | `10.100.1` | mcp-data, mcp-sandbox, mcp-web, dev, fw-ig5236, agent-store |
| `web` | `10.100.2` apps | balance, inventree, llm, paperless, partdb |
| `work` | `10.100.3` | Windows-11 |
| `trap` | `10.100.4` | contexthole |
| `ci` | `10.100.6` | the CI runners |

`incus` only looks at one project, `default` if you name none, and no VM belongs in that one:

```sh
incus list --all-projects
incus restart --project web paperless
incus project switch web        # from now on, for this user on this machine
```

What a project does and does not do:

- It limits what its VMs can be given: only `work` may take a GPU or a USB device. No project gets a directory of the host or
  the `labs-mesh` network.
- It has its own VMs, snapshots and profiles. A VM can only take a pin of its own project.
- A client certificate can be limited to some projects (`incus config trust add-certificate <file> --restricted --projects ci`).
  The two admin certificates and `admin` on the hypervisors reach all of them.
- **It does not separate the network.** What a VM may reach is up to the router's rules for its zone and the pin on its
  address. Two VMs in one project reach each other no more than before.
- It does not share out memory, CPU or disk. Pools, networks, ISOs and data volumes are the same for all projects.

The storage server is not in the cluster. Its VMs stay in its `default` project.

### Move a VM to its project

Nothing moves by itself. Deploy the hypervisors first, then on any of them:

```sh
incus-to-project partdb inventree
```

One VM after the other, it stops the VM, copies its root disk and snapshots, removes the old ones and starts it again. The
VM is off for as long as the copy takes, and the pool needs room for a second copy of its disk. If a step fails, the VM
starts again where it is. It keeps its host key, address, network card and data volumes. A VM that is off stays off.

After a VM's address moves to another zone, do the same.

## ssh into VMs

`ssh <name>.incus` reaches a VM's sshd over vsock, so it works before the VM has a network and is how VMs get
installed ([hosts/README.md](../../../hosts/README.md)). On a hypervisor it works as is; from another machine, the
same name goes through any member, which relays to the one running the VM over the mesh (your key logs in, members
only relay):

```
Host *.incus
    ProxyCommand ssh admin@<any member> incus-ssh-proxy %h %p
```

Relay failures only show on the member running the VM: `journalctl -u 'incus-ssh-relay@*'`. Once the
router lets home into labs (`labs: home ssh, rdp`, Altirix/Mikrotik), use `ssh admin@<name>.labs.internal`:
vsock is for installing and for a VM whose network is broken.

## Windows VMs

Windows 11 Pro installs unattended from the ISO as Microsoft ships it, no repacking: the root disk is nvme and
the media usb, Windows has inbox drivers for both. The bootstrap imports the answer ISO into `ceph` as
`windows-unattend` (`config/windows/autounattend.xml`, `scripts/windows/*.ps1` and the virtio driver msi),
and replaces it when they change. At first logon `setup.ps1` installs the virtio drivers, runs `debloat.ps1`
and schedules it on every boot from `C:\Program Files\debloat` (Pro brings apps back on feature updates),
turns on RDP, then reboots into a forced password change for `admin`. Both log to `C:\Program Files\debloat`.

The install ISO has to carry `homelab.incus.windows.language` (en-GB, "English International"). Import each
build under its own name:

```sh
incus storage volume import ceph Win11_<build>_EnglishInternational_x64.iso win11-<build> --type=iso
incus init win11 --project work --empty --vm -p default -p windows -c image.os=Windows
incus config device add --project work win11 install disk pool=ceph source=win11-<build> io.bus=usb boot.priority=10
incus config device add --project work win11 unattend disk pool=ceph source=windows-unattend io.bus=usb
incus start --project work win11 --console=vga   # press a key at "Press any key to boot from CD"
```

Profiles apply in order, `default` has to come before `windows` or its root disk replaces the nvme one. From
the web UI, create an empty VM with those profiles and put the same devices (with `io.bus: usb`) and
`image.os: Windows` in its YAML, its own custom ISO option attaches the ISO on a bus Windows setup can't read.

Once at the desktop, detach both. The answer file wipes disk 0, so a VM must never boot it again:

```sh
incus config device remove --project work win11 install
incus config device remove --project work win11 unattend
```

Set the password from the console, RDP needs it (NLA). Activate with your own key (`slmgr /ipk <key>`), the
answer file only uses the generic one to pick Pro.

It has no labs network until it has an address (the bridge drops what an unpinned instance sends). Add one to
`otherAddresses` in `modules/compute.nix` (VMs you work in go in the work zone, `10.100.3.0/24`), deploy the
hypervisors, then in the
guest (a /32 with the router on-link, like the NixOS VMs). Windows doesn't order its NICs like incus, so pick
the labs one by the MAC from `incus config get --project work win11 volatile.eth0.hwaddr`:

```powershell
$nic = (Get-NetAdapter | Where-Object MacAddress -eq '<eth0 MAC, dashes>').Name
New-NetIPAddress -InterfaceAlias $nic -IPAddress 10.100.3.10 -PrefixLength 32
New-NetRoute -InterfaceAlias $nic -DestinationPrefix 10.100.0.1/32 -NextHop 0.0.0.0
New-NetRoute -InterfaceAlias $nic -DestinationPrefix 0.0.0.0/0 -NextHop 10.100.0.1
Set-DnsClientServerAddress -InterfaceAlias $nic -ServerAddresses 1.1.1.1,1.0.0.1
```

## vGPU

Hypervisors keep the card and hand out mediated slices (`modules/services/vgpu/host.nix`), list the types with
`incus info --resources`. Guests license against `dls` (`10.100.0.12`) over labs, through the router
(`labs: dls in`, Altirix/Mikrotik).

A Windows guest takes the slice before it starts:

```sh
incus init win11 --project work --empty --vm -p default -p windows -c image.os=Windows
incus config device add --project work win11 gpu gpu gputype=mdev mdev=nvidia-<id>
```

Then in the guest: its labs address (above), the GRID Windows driver from the same zip as the host's, and the
client token from `dls` (`services.fastapi-dls.listen.ip`). Tokens carry that address, a guest licensed before dls
moved fetches a new one.

18.x and later drivers (the pin is 19.x) only trust a DLS whose root certificate is patched in. NixOS guests
get that from `homelab.vgpu.license.rootCa`, Windows needs the same patch on `nvxdapix.dll`
(gridd-unlock-patcher, see the FastAPI-DLS docs) with `dls`'s `/var/lib/fastapi-dls/cert/my_root_certificate.pem`.
Without it the token is fetched but the guest stays unlicensed and throttled.

```powershell
$tokens = "$env:ProgramFiles\NVIDIA Corporation\vGPU Licensing\ClientConfigToken"
curl.exe --fail --insecure -L https://10.100.0.12/-/client-token -o "$tokens\client_configuration_token.tok"
Restart-Service NVDisplay.ContainerLocalSystem
nvidia-smi -q | Select-String License
```

## Metrics

`homelab.incus.metrics`, on in `modules/compute.nix`. Each member sends the metrics of its own instances: CPU,
memory, disk, network and processes, labelled `name`, `project` and `type`. They go to the monitoring VM with the
host's own ([monitoring README](../monitoring/README.md)). Grafana shows them in the Incus dashboard.

| Item | Value |
|---|---|
| Certificate | `/var/lib/incus-metrics/{cert,key}.pem`, made on the host at the first start (`scripts/incus-metrics-cert.sh`) |
| Trust | the bootstrap adds it as `metrics-<host>`, type `metrics`: it reads `/1.0/metrics` and nothing else |
| Scrape | vmagent, `https://127.0.0.1:8443/1.0/metrics`, every minute, job `incus` |

A lost certificate is made again and trusted at the next start. Remove the old trust entry by hand:

```sh
incus config trust list
incus config trust remove <fingerprint>
```

## Memory

The limits of the VMs (`homelab.vm.memory`) may add up to more than the host has: a limit is what a VM can take, not
what it holds. This works while they don't all need it at once. It is the same on the storage server.

| Part | What it does | Where |
|---|---|---|
| VMs give memory back | Every 10 minutes a VM drops the quarter of its page cache that was not read for the longest time, and its balloon device hands the free memory to the host | `modules/virtual/give-back-cache.sh` |
| Ceph and Incus stay | The kernel stops them last | here, `modules/services/ceph` |
| Which VM goes first | `homelab.vm.oomPriority`, the highest first | `scripts/incus-oom-priority.sh`, every minute |
| Alerts | `HypervisorMemoryLow`, `HypervisorMemoryCritical`, `OOMKill` | [monitoring README](../monitoring/README.md#alerts) |

| VM | `oomPriority` | Why |
|---|---|---|
| CI runners | 500 | A job can run again |
| `mcp-sandbox`, `mcp-web` | 200 | A session can start again |
| the others | 0 | The largest goes first |
| `auth`, `vault`, `monitoring` | -300 | Sign-in, passwords, and the alerts themselves |

A VM that the kernel stopped stays off: `incus start --project <project> <vm>`.

- The hypervisors have no swap, so there is no slow phase before the kernel stops a VM: act on the first alert. The VMs
  have compressed swap of their own (zram, `modules/virtual.nix`).
- A VM with a vGPU slice (or another passed through device) holds all of its memory from its start. Count its limit as
  used.
- Windows gives back what its programs free, not its file cache. So count most of its limit too.
- `incus list --all-projects -c nsLmM` counts a VM's page cache as used. What the host really gives to a VM is the size of its QEMU
  process.
- KSM, which merges equal memory of VMs, stays off: a VM can find out what another one holds, and `mcp-sandbox` runs
  unknown code.

The balloon setting is there from the VM's start. A VM that this lists was started by an older Incus and gives nothing
back until `incus restart --project <project> <vm>` (its directory is `<project>_<vm>`):

```sh
sudo sh -c 'grep -L free-page-reporting /run/incus/*/qemu.conf'
```

What each VM holds, on the hypervisor that runs it:

```sh
for f in /run/incus/*/qemu.pid; do
  pid=$(sudo cat "$f"); vm=${f%/qemu.pid}
  echo "${vm##*/} $(grep VmRSS /proc/$pid/status | tr -s '\t \n' ' ') score $(cat /proc/$pid/oom_score_adj)"
done
```

## Snapshots

Incus takes a snapshot of each running VM's root disk every night at 05:00, to undo a bad update. The settings are in
the `default` profile (`labs.nix`), on the hypervisors and on the storage server.

| Item | Value |
|---|---|
| Name | `daily-<date>` |
| Kept | 7 days. One made by hand stays until you delete it |
| Left out | VMs with `homelab.vm.snapshots = false`: `mcp-sandbox` (reset from its own `clean`), `ci-1`, `ci-2`, `ci-3`, `ci-public` |
| Alerts | `SnapshotStale`, `IncusPoolFilling`, `IncusPoolFull` ([monitoring README](../monitoring/README.md#alerts)) |

- A snapshot is on the same disks as the VM. It is not a backup ([backup README](../backup/README.md)).
- Data volumes on Ceph and the storage server's shares are not in it: a restore leaves them as they are.
- A database starts from it as after a power cut. The dumps of the nightly backup, where backups are on, are in it too.
- A stopped VM gets none, and its old ones still go after 7 days. Before you leave a VM off, make one by hand.

Before a risky update, on any hypervisor (on the storage server, for its own VMs, without `--project`):

```sh
incus snapshot create --project <project> <vm> before-update
```

To go back:

```sh
incus snapshot list --project <project> <vm>
incus snapshot restore --project <project> <vm> before-update --diskonly   # or daily-<date>
```

This stops the VM, puts the root disk back and starts it again. **All that the VM wrote to it since is gone**, the rows
of its databases too. `--diskonly` keeps the instance's settings as they are now.

ZFS goes back to the newest snapshot only. For an older one, allow Incus to delete the newer ones, `before-update`
included, for this one restore (`nvme` is the VM's pool, on the storage server it is `fast`):

```sh
incus storage volume set --project <project> nvme virtual-machine/<vm> zfs.remove_snapshots=true
incus snapshot restore --project <project> <vm> daily-<date> --diskonly
incus storage volume unset --project <project> nvme virtual-machine/<vm> zfs.remove_snapshots
```

Then deploy the VM from a commit without the bad update, or the next deploy brings it back.
Do not `incus copy` a VM to keep its present state first: the copy holds on to the disk, and Incus then refuses to
restore an older snapshot.
