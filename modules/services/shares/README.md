# shares

Directories of a storage server's big pool, for the VMs on that server (`homelab.shares`). Each share is a ZFS dataset.
Incus gives it to a VM as a shared directory, so nothing goes over the network. `modules/storage.nix` turns it on.

| Part | What it does |
|---|---|
| `shares.service` | Makes missing datasets, sets their properties and mounts them, before Incus starts the VMs |
| `sanoid.service` | A snapshot each day and month. It runs on the host, so a VM can't delete a snapshot |
| `homelab.shares.devices` | The devices that `modules/storage.nix` puts in each VM's profile |

## The storage server

It is a server on its own, not a member of the cluster. It has one 1 GbE card, and Ceph needs the mesh.

| Rule | Why |
|---|---|
| The host serves nothing. It has ssh and the Incus UI, on mgmt | A hole in a service is not a hole in the host with all the files |
| Each service is a VM with a labs address, as in the cluster | The router's zones, the edge and sign-in work as they are |
| A VM gets only its own shares. The Incus project allows no directory of the host outside `/srv/shares` | A service that is taken over reaches its own files and no others |
| A VM's own disk and its databases are in the pool `fast`, on SSDs | A database on the hard disks is slow, and a snapshot of it is not a backup |

A VM names its server with `homelab.vm.server`. The cluster then does not make its profile, the server does.

## Add a share

In the storage server's `storage.nix`:

```nix
homelab.shares.sets.photos = {
  vms.immich.path = "/srv/photos";
  quota = "8T";
};
```

In the VM: `homelab.vm.server = "baikal";`. Deploy the storage server first, it makes the dataset and the profile.
A share that a running VM gets for the first time needs a restart of the VM.

| Option of a share | Default | Meaning |
|---|---|---|
| `vms.<name>.path` | none | Where the VM has the share |
| `vms.<name>.readOnly` | `false` | The VM can only read. The host enforces it |
| `quota` | none | Most it may use, snapshots included |
| `recordsize` | `1M` | For whole files, not for databases |
| `daily`, `monthly` | `14`, `3` | Snapshots to keep |
| `offsite` | `true` | In the host's off-site backup ([backup README](../backup/README.md)), once that is on. Off for what can be fetched again |

A VM's root can write each file of its share under any owner. The files can't be run on the host (`exec`, `setuid` and
`devices` are off). A share that is removed here stays on the disks: `sudo zfs destroy -r tank/<share>` deletes it.

## Get a file back

On the storage server:

```sh
ls /srv/shares/photos/.zfs/snapshot/
sudo cp -a /srv/shares/photos/.zfs/snapshot/<snapshot>/data/<file> /srv/shares/photos/data/<file>
```

The VMs get the directory `data` in the dataset, not the dataset. They don't see `.zfs`. If the pool is not there,
`data` is not there either, and Incus does not start the VM.

## Set up a storage server

`hosts/storage/baikal` is ready but for what only the machine can tell. It has no `default.nix` yet, so it is not built.

1. Boot the NixOS installer on it, with its network card in the switch port that it will keep. The port is a trunk with
   VLAN 90 and 100 tagged, and protected from the other hypervisors' ports, as theirs are.
2. Look at the disks. Note which serial is in which bay:

   ```sh
   lsblk -d -o NAME,SIZE,ROTA,TRAN,PHY-SEC,LOG-SEC,WWN,MODEL,SERIAL
   ls -l /dev/disk/by-id/ | grep -v part
   ip -br link
   ```

   A used SAS drive can come with 520 byte sectors (`LOG-SEC`), which Linux can't use. This changes it, erases the drive
   and takes hours on a hard disk: `sudo sg_format --format --size=512 /dev/sgN`.
3. Test the hard disks before they hold anything. It takes most of a day, all of them at the same time:

   ```sh
   sudo smartctl -t long /dev/sdX
   sudo smartctl -a /dev/sdX          # after it
   ```

4. Replace each `FILL-IN` in `storage.nix` and `networking.nix`. Add the `hardware-configuration.nix`
   (`nixos-generate-config --show-hardware-config --no-filesystems`), and in `default.nix`:

   ```nix
   {
     system.stateVersion = "26.11";
   }
   ```

5. Install it. **It erases all the disks in `storage.nix`:**

   ```sh
   nix run github:nix-community/nixos-anywhere -- --flake .#baikal root@<ip>
   ```

6. `homelab-router apply` gives it its name, then `homelab-deploy switch baikal` works as for the hypervisors.

It needs no secret until its off-site backup is on.

## Disks

| Task | How |
|---|---|
| A disk fails | `ZpoolNotOnline` or `SmartFailing` reaches the phone. Change the disk's id in `storage.nix`, partition the new one the same way, then `sudo zpool replace tank <old> /dev/disk/by-partlabel/disk-<name>-zfs` |
| More room in `tank` | One disk at a time: `sudo zpool attach tank raidz2-0 <disk>`. Old files keep their old ratio of parity until they are written again |
| More room in `fast` | Another pair as a mirror |

There is no UPS. ZFS stays consistent through a power cut, and a program loses at most the last seconds that it did not
sync. So never set `sync=disabled`.
