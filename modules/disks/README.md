# Disks

`homelab.storage` writes disko config. Disk names, zpool members and boot slots become
partition labels (`disk-<disk>-<partition>`). **Renaming one on an installed host makes
it unbootable.**

| Member | Partition |
|---|---|
| `nvme1` | `disk-nvme1-zfs` |
| `nvme2-v1` | `disk-nvme2-v1-zfs` (disk split between vdevs) |
| boot slot N | `disk-<disk>-ESPN`, `disk-<disk>-zfsN` (`disk-<disk>-biosN` with `boot.bios`) |
| ceph disk | `disk-<disk>-ceph` |

An HDD pool with SSD metadata, L2ARC and a hot spare. `size` applies to every member of a
pool, so only split a disk between members when the pool has a fixed `size`:

```nix
homelab.storage.pools.tank = {
  vdevs = [ { mode = "raidz2"; members = [ "hdd1" "hdd2" "hdd3" "hdd4" "hdd5" "hdd6" ]; } ];
  special = [ { mode = "mirror"; members = [ "ssd1" "ssd2" ]; } ];
  cache = [ "nvme1" ];
  spare = [ "hdd7" ];
  datasets.bulk = { mountpoint = "/mnt/tank"; options.recordsize = "1M"; };
};
```

disko sets ZFS properties only when its script runs, a deploy never does. After a change to `options` on an installed
host, set it there too: `sudo zfs set <property>=<value> <pool>/<dataset>`, or `sudo zfs inherit <property>
<pool>/<dataset>` for one that was removed.

An encrypted root with swap for hibernation (an ext4 or btrfs root on one boot disk). The ESP stays plain, the rest is
one LUKS container with LVM inside:

```nix
homelab.storage.boot = {
  disks = [ "nixos" ];
  filesystem = "btrfs";
  luks.enable = true;   # /dev/mapper/crypt-root, a password at boot
  swapSize = "32G";     # /dev/system/swap, the resume device: at least the size of RAM
};
```

| Device | Path |
|---|---|
| LUKS container | partition `disk-<disk>-root1`, opened as `/dev/mapper/<luks.name>` |
| swap | `/dev/<volumeGroup>/swap` |
| root | `/dev/<volumeGroup>/root` |

disko reads the LUKS password from `luks.passwordFile` only when it formats the disk. nixos-anywhere copies it there with
`--disk-encryption-keys /tmp/disk.key <local file>`.

Check a change against the current disko script before deploying:

```sh
nix eval --raw .#nixosConfigurations.<name>.config.system.build.diskoScript.drvPath
```

