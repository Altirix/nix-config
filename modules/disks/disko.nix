{ config, lib, ... }:

# Builds disko.devices from a short per-host description.
#
# Partition labels are disko's `disk-<disk>-<partition>` and zpool members resolve
# through them, so renaming a disk, member or boot slot makes an installed host unbootable.
let
  cfg = config.homelab.storage;
  inherit (lib) mkOption types;

  # SSDs and USB bridges here report 512B physical sectors, they are 4K.
  defaultPoolOptions = {
    ashift = "12";
    autotrim = "on";
  };

  defaultRootFsOptions = {
    compression = "lz4";
    atime = "off";
    xattr = "sa";
    acltype = "posixacl";
    mountpoint = "none";
  };

  # Legacy mounts, so systemd owns the mount ordering.
  dataset = types.submodule {
    options = {
      mountpoint = mkOption {
        type = types.str;
        description = "Path where the dataset is mounted.";
      };
      mountOptions = mkOption {
        type = types.nullOr (types.listOf types.str);
        default = null;
        description = "Mount options for the dataset. Null uses the disko default.";
      };
      options = mkOption {
        type = types.attrsOf types.str;
        default = { };
        description = "ZFS properties of the dataset. The mountpoint property is always legacy.";
      };
    };
  };

  vdev = types.submodule {
    options = {
      mode = mkOption {
        type = types.str;
        default = "";
        description = "Vdev layout, e.g. mirror or raidz1. Empty means a stripe.";
      };
      members = mkOption {
        type = types.listOf types.str;
        description = "Pool members in this vdev, named as in the pool `members` option.";
      };
    };
  };

  pool = types.submodule {
    options = {
      mode = mkOption {
        type = types.str;
        default = "";
        description = "Layout over `members` when `vdevs` is empty.";
      };
      members = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = ''
          Pool members when `vdevs` is empty. A member is a disk name (partition `zfs`)
          or `<disk>-<slice>` (partition `<slice>-zfs`) for a disk split between vdevs.
        '';
      };
      vdevs = mkOption {
        type = types.listOf vdev;
        default = [ ];
        description = "Data vdevs of the pool. Empty makes one vdev from `mode` and `members`.";
      };
      log = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Members of the log vdev (SLOG). Empty means no log vdev.";
      };
      special = mkOption {
        type = types.listOf vdev;
        default = [ ];
        description = "Special vdevs, e.g. metadata on SSD for an HDD pool.";
      };
      dedup = mkOption {
        type = types.listOf vdev;
        default = [ ];
        description = "Dedup table vdevs. Empty means no dedup vdev.";
      };
      cache = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Members used as cache (L2ARC). Empty means no cache.";
      };
      spare = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Members used as hot spares. Empty means no spares.";
      };
      size = mkOption {
        type = types.str;
        default = "100%";
        description = "Partition size for every member.";
      };
      options = mkOption {
        type = types.attrsOf types.str;
        default = { };
        description = "Merged over ashift 12 and autotrim on.";
      };
      rootFsOptions = mkOption {
        type = types.attrsOf types.str;
        default = { };
        description = "Merged over lz4, atime off, xattr sa, posixacl.";
      };
      datasets = mkOption {
        type = types.attrsOf dataset;
        default = { };
        description = "Datasets of the pool, keyed by dataset name.";
      };
    };
  };

  subvolume = types.submodule {
    options = {
      mountpoint = mkOption {
        type = types.str;
        description = "Path where the subvolume is mounted.";
      };
      mountOptions = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Mount options added after the filesystem `mountOptions`.";
      };
    };
  };

  btrfsMountOptions = mkOption {
    type = types.listOf types.str;
    default = [ "compress=zstd" "noatime" ];
    description = "Applied to every subvolume.";
  };

  mkBtrfs = fs: {
    type = "btrfs";
    extraArgs = [ "-f" ];
    subvolumes = lib.mapAttrs
      (_: sv: {
        inherit (sv) mountpoint;
        mountOptions = fs.mountOptions ++ sv.mountOptions;
      })
      fs.subvolumes;
  };

  mkDataset = ds: {
    type = "zfs_fs";
    inherit (ds) mountpoint;
    options = { mountpoint = "legacy"; } // ds.options;
  } // lib.optionalAttrs (ds.mountOptions != null) { inherit (ds) mountOptions; };

  supportVdevs = p: p.log != [ ] || p.special != [ ] || p.dedup != [ ] || p.cache != [ ] || p.spare != [ ];

  mkPool = p: {
    type = "zpool";
    mode =
      if p.vdevs == [ ] && !supportVdevs p then p.mode
      else {
        topology = {
          type = "topology";
          vdev = map (v: { inherit (v) mode members; })
            (if p.vdevs != [ ] then p.vdevs else [{ inherit (p) mode members; }]);
        }
        // lib.optionalAttrs (p.log != [ ]) { log = [{ members = p.log; }]; }
        // lib.optionalAttrs (p.special != [ ]) { special = map (v: { inherit (v) mode members; }) p.special; }
        // lib.optionalAttrs (p.dedup != [ ]) { dedup = map (v: { inherit (v) mode members; }) p.dedup; }
        // lib.optionalAttrs (p.cache != [ ]) { inherit (p) cache; }
        // lib.optionalAttrs (p.spare != [ ]) { inherit (p) spare; };
      };
    options = defaultPoolOptions // p.options;
    rootFsOptions = defaultRootFsOptions // p.rootFsOptions;
    datasets = lib.mapAttrs (_: mkDataset) p.datasets;
  };

  diskOf = member: lib.findSingle (disk: member == disk || lib.hasPrefix "${disk}-" member)
    (throw "storage: zpool member ${member} matches no disk")
    (throw "storage: zpool member ${member} matches more than one disk")
    (lib.attrNames cfg.disks);

  zfsPartitions = lib.concatLists (lib.mapAttrsToList
    (name: p:
      map
        (member: rec {
          inherit member;
          disk = diskOf member;
          partition = if member == disk then "zfs" else "${lib.removePrefix "${disk}-" member}-zfs";
          value = {
            inherit (p) size;
            content = {
              type = "zfs";
              pool = name;
            };
          };
        })
        (p.members ++ lib.concatMap (v: v.members) (p.vdevs ++ p.special ++ p.dedup) ++ p.log ++ p.cache ++ p.spare))
    cfg.pools);

  # Slot 1 mounts /boot, slot N mounts /boot-N.
  bootSlots = lib.imap1
    (i: disk: {
      inherit disk;
      index = toString i;
      mountpoint = if i == 1 then "/boot" else "/boot-${toString i}";
    })
    cfg.boot.disks;

  partitionsFor = disk:
    lib.listToAttrs
      (lib.concatMap
        (slot: lib.optionals (slot.disk == disk) (lib.optional cfg.boot.bios
          (lib.nameValuePair "bios${slot.index}" {
            size = "1M";
            type = "EF02";
          })
        ++ [
          (lib.nameValuePair "ESP${slot.index}" ({
            size = cfg.boot.espSize;
            type = "EF00";
            content = {
              type = "filesystem";
              format = "vfat";
              inherit (slot) mountpoint;
              mountOptions = [ "umask=0077" ];
            };
          } // lib.optionalAttrs (cfg.boot.espStart != null) { start = cfg.boot.espStart; }))
          (if cfg.boot.filesystem == "zfs" then
            lib.nameValuePair "zfs${slot.index}"
              {
                size = "100%";
                content = {
                  type = "zfs";
                  pool = cfg.boot.pool;
                };
              }
          else
            lib.nameValuePair "root${slot.index}" {
              size = "100%";
              content = rootPartition;
            })
        ]))
        bootSlots)
    // lib.optionalAttrs (cfg.btrfs ? ${disk}) {
      btrfs = {
        size = "100%";
        content = mkBtrfs cfg.btrfs.${disk};
      };
    }
    # Left unformatted, ceph-volume claims it.
    // lib.optionalAttrs (lib.elem disk cfg.ceph.disks) {
      ceph = {
        size = "100%";
        type = "8300";
      };
    }
    // lib.listToAttrs (map (p: lib.nameValuePair p.partition p.value)
      (lib.filter (p: p.disk == disk) zfsPartitions));

  # A non-zfs root: the filesystem itself, or under LUKS and/or LVM when the root is encrypted or shares its disk with
  # swap. Swap sits next to the root in the LVM volume group, so it is encrypted with it.
  rootFilesystem = if cfg.boot.filesystem == "btrfs" then mkBtrfs cfg.boot.btrfs else {
    type = "filesystem";
    format = cfg.boot.filesystem;
    mountpoint = "/";
  };
  withSwap = cfg.boot.swapSize != null;
  rootVolume = if withSwap then { type = "lvm_pv"; vg = cfg.boot.volumeGroup; } else rootFilesystem;
  rootPartition =
    if cfg.boot.luks.enable then {
      type = "luks";
      inherit (cfg.boot.luks) name passwordFile;
      settings.allowDiscards = true;
      content = rootVolume;
    } else rootVolume;

  usedDisks = cfg.boot.disks ++ cfg.ceph.disks ++ lib.attrNames cfg.btrfs ++ map (p: p.disk) zfsPartitions;
in
{
  options.homelab.storage = {
    # Names end up in partition labels, never rename them.
    disks = mkOption {
      type = types.attrsOf types.str;
      default = { };
      description = "Disk name to /dev/disk/by-id entry or absolute path. Empty disables this module.";
    };

    boot = {
      disks = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Each gets an ESP and the root, more than one mirrors both (zfs only).";
      };
      filesystem = mkOption {
        type = types.enum [ "ext4" "btrfs" "zfs" ];
        default = "ext4";
        description = "Filesystem of the root partition.";
      };
      bios = mkOption {
        type = types.bool;
        default = false;
        description = "Add a BIOS boot partition next to each ESP. Grub then boots on BIOS and UEFI.";
      };
      devices = mkOption {
        type = types.listOf types.str;
        readOnly = true;
        default = map (disk: config.disko.devices.disk.${disk}.device) cfg.boot.disks;
        description = "Device paths of the boot disks, in `disks` order. Read only.";
      };
      pool = mkOption {
        type = types.str;
        default = "boot-zfs-mirror";
        description = "Name of the root zpool. Only for a zfs root.";
      };
      espSize = mkOption {
        type = types.str;
        default = "1G";
        description = "Size of each ESP.";
      };
      espStart = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = ''
          Start of each ESP. It leaves the sectors before the ESP free, e.g. for a loader written to raw sectors.
          Null uses the disko default.
        '';
      };
      options = mkOption {
        type = types.attrsOf types.str;
        default = { };
        description = "Pool options of the root zpool, merged over ashift 12 and autotrim on. Only for a zfs root.";
      };
      rootFsOptions = mkOption {
        type = types.attrsOf types.str;
        default."com.sun:auto-snapshot" = "false";
        description = ''
          Root dataset properties of the root zpool, merged over lz4, atime off, xattr sa, posixacl.
          Only for a zfs root.
        '';
      };
      datasets = mkOption {
        type = types.attrsOf dataset;
        default = {
          root.mountpoint = "/";
          nix = {
            mountpoint = "/nix";
            options.compression = "zstd";
          };
          var.mountpoint = "/var";
        };
        description = "Datasets of the root zpool, keyed by dataset name. Only for a zfs root.";
      };
      btrfs = {
        mountOptions = btrfsMountOptions;
        subvolumes = mkOption {
          type = types.attrsOf subvolume;
          default = {
            "@root".mountpoint = "/";
            "@nix".mountpoint = "/nix";
            "@var".mountpoint = "/var";
          };
          description = ''
            Subvolumes of the root btrfs, keyed by name. Only for a btrfs root.
            They keep / snapshottable apart from /nix and /var.
          '';
        };
      };
      luks = {
        enable = mkOption {
          type = types.bool;
          default = false;
          description = "Encrypt the root (and swap) with LUKS. A password unlocks it at boot. Not for a zfs root.";
        };
        name = mkOption {
          type = types.str;
          default = "crypt-root";
          description = "Name of the unlocked device, /dev/mapper/<name>. Changing it on an installed host breaks boot.";
        };
        passwordFile = mkOption {
          type = types.str;
          default = "/tmp/disk.key";
          description = ''
            File with the LUKS password, read only when disko formats the disk (nixos-anywhere
            `--disk-encryption-keys /tmp/disk.key <local file>`). The installed system asks at boot.
          '';
        };
      };
      swapSize = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = ''
          Size of a swap volume next to the root, e.g. "32G". It is the resume device for hibernation, so make it at
          least the size of RAM. The root then sits in LVM (volume group `volumeGroup`). Null: no swap. Not for a zfs
          root.
        '';
        example = "32G";
      };
      volumeGroup = mkOption {
        type = types.str;
        default = "system";
        description = "LVM volume group of the root and swap, used with `swapSize`. Never rename it on an installed host.";
      };
      espMountpoints = mkOption {
        type = types.listOf types.str;
        readOnly = true;
        default = map (slot: slot.mountpoint) bootSlots;
        description = "Mount point of each ESP: /boot for the first boot disk, /boot-N for disk N. Read only.";
      };
    };

    ceph = {
      disks = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = ''
          Disks given whole to ceph, as an unformatted `ceph` partition.
          The order sets the OSD ids, so only append to the list.
        '';
      };
      devices = mkOption {
        type = types.listOf types.str;
        readOnly = true;
        default = map (disk: config.disko.devices.disk.${disk}.content.partitions.ceph.device) cfg.ceph.disks;
        description = "Device paths of the ceph partitions, in `disks` order. Read only.";
      };
    };

    pools = mkOption {
      type = types.attrsOf pool;
      default = { };
      description = "Data zpools, keyed by pool name. The root zpool is set in `boot`.";
    };

    btrfs = mkOption {
      type = types.attrsOf (types.submodule {
        options = {
          mountOptions = btrfsMountOptions;
          subvolumes = mkOption {
            type = types.attrsOf subvolume;
            description = "Subvolumes of the filesystem, keyed by name.";
          };
        };
      });
      default = { };
      description = ''
        Disk name to a whole-disk btrfs (partition `btrfs`) on one device.
        Mirrors go in zfs pools.
      '';
    };
  };

  config = lib.mkIf (cfg.disks != { }) {
    assertions = [
      {
        assertion = lib.all (disk: cfg.disks ? ${disk}) (cfg.boot.disks ++ cfg.ceph.disks ++ lib.attrNames cfg.btrfs);
        message = "storage: boot, ceph and btrfs disks must be listed in homelab.storage.disks";
      }
      {
        assertion = lib.all (disk: lib.elem disk usedDisks) (lib.attrNames cfg.disks);
        message = "storage: every disk in homelab.storage.disks must be used";
      }
      {
        assertion = cfg.boot.filesystem == "zfs" || lib.length cfg.boot.disks <= 1;
        message = "storage: only a zfs root can be mirrored across boot disks";
      }
      {
        assertion = cfg.boot.filesystem != "zfs" || !(cfg.boot.luks.enable || withSwap);
        message = "storage: boot.luks and boot.swapSize are for an ext4 or btrfs root, not zfs";
      }
      {
        assertion = lib.length cfg.boot.disks <= 1 || !(cfg.boot.luks.enable || withSwap);
        message = "storage: boot.luks and boot.swapSize need a single boot disk";
      }
      {
        assertion = lib.allUnique (map (p: p.member) zfsPartitions);
        message = "storage: a zpool member is listed twice";
      }
      {
        assertion = lib.all (disk: lib.count (p: p.size == "100%") (lib.attrValues (partitionsFor disk)) <= 1)
          (lib.attrNames cfg.disks);
        message = "storage: a disk split between members needs a fixed `size` on the pools using it";
      }
    ];

    disko.devices = {
      disk = lib.mapAttrs
        (name: id: {
          type = "disk";
          device = if lib.hasPrefix "/" id then id else "/dev/disk/by-id/${id}";
          content = {
            type = "gpt";
            partitions = partitionsFor name;
          };
        })
        cfg.disks;

      zpool = lib.optionalAttrs (cfg.boot.disks != [ ] && cfg.boot.filesystem == "zfs")
        {
          # Members are the zfsN boot partitions, disko finds them by pool name.
          ${cfg.boot.pool} = mkPool (lib.genAttrs [ "members" "vdevs" "log" "special" "dedup" "cache" "spare" ] (_: [ ]) // {
            mode = if lib.length cfg.boot.disks > 1 then "mirror" else "";
            inherit (cfg.boot) options rootFsOptions datasets;
          });
        } // lib.mapAttrs (_: mkPool) cfg.pools;

      lvm_vg = lib.optionalAttrs (cfg.boot.disks != [ ] && cfg.boot.filesystem != "zfs" && withSwap) {
        ${cfg.boot.volumeGroup} = {
          type = "lvm_vg";
          lvs = {
            swap = {
              size = cfg.boot.swapSize;
              content = {
                type = "swap";
                resumeDevice = true;
              };
            };
            # 100%FREE goes after swap, disko orders the volumes by size.
            root = {
              size = "100%FREE";
              content = rootFilesystem;
            };
          };
        };
      };
    };
  };
}
