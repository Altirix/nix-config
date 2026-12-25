{ config, lib, pkgs, utils, ... }:

# Directories of a big pool for the VMs on this host (README.md): a ZFS dataset each, with snapshots that the VMs can't
# reach, attached to the VMs that name it as a shared directory. Nothing goes over the network.
let
  cfg = config.homelab.shares;
  inherit (lib) mkOption types;

  dataset = name: "${cfg.pool}/${name}";
  mountpoint = name: "${cfg.root}/${name}";
  # Not the mount point: this one is only there while the dataset is mounted. Without it Incus refuses to start the VM,
  # which would else write to the host's root disk.
  directory = name: "${mountpoint name}/data";

  datasetScript = pkgs.writeShellApplication {
    name = "shares-dataset";
    runtimeInputs = [ config.boot.zfs.package pkgs.coreutils ];
    text = builtins.readFile ./scripts/shares-dataset.sh;
  };

  properties = share: [
    "recordsize=${share.recordsize}"
    "quota=${if share.quota == null then "none" else share.quota}"
    # A VM's root can write any file here, so none of them may be a program or a device on the host.
    "exec=off"
    "setuid=off"
    "devices=off"
  ];
in
{
  imports = [ ../backup ];

  options.homelab.shares = {
    pool = mkOption {
      type = types.str;
      example = "tank";
      description = "The zpool that holds the shares (homelab.storage.pools). Declare no dataset of a share there.";
    };

    root = mkOption {
      type = types.str;
      default = "/srv/shares";
      description = "Directory with a mount point for each share.";
    };

    sets = mkOption {
      default = { };
      description = "The shares, by name. The name is the dataset's: a new name is a new, empty share.";
      type = types.attrsOf (types.submodule {
        options = {
          vms = mkOption {
            default = { };
            example = { immich.path = "/srv/photos"; };
            description = "The VMs on this host that get the share, by name. All others can't see it.";
            type = types.attrsOf (types.submodule {
              options = {
                path = mkOption {
                  type = types.str;
                  description = "Where the VM has the share.";
                };
                readOnly = mkOption {
                  type = types.bool;
                  default = false;
                  description = "The VM can only read the share. The host enforces it.";
                };
              };
            });
          };
          quota = mkOption {
            type = types.nullOr types.str;
            default = null;
            example = "4T";
            description = "Most the share may use, its snapshots included. Null: the whole pool.";
          };
          recordsize = mkOption {
            type = types.str;
            default = "1M";
            description = "ZFS recordsize for new files. 1M is for whole files (photos, films, backups), not databases.";
          };
          daily = mkOption {
            type = types.ints.unsigned;
            default = 14;
            description = "Number of daily snapshots to keep.";
          };
          monthly = mkOption {
            type = types.ints.unsigned;
            default = 3;
            description = "Number of monthly snapshots to keep.";
          };
          offsite = mkOption {
            type = types.bool;
            default = true;
            description = "Add the share to this host's off-site backup (homelab.backup). Off for what can be fetched again.";
          };
        };
      });
    };

    devices = mkOption {
      type = types.attrsOf (types.attrsOf (types.attrsOf types.str));
      readOnly = true;
      description = "Read only. VM name to its shares, as devices of its Incus profile.";
      default = lib.foldl' lib.recursiveUpdate { } (lib.concatLists (lib.mapAttrsToList
        (name: share: lib.mapAttrsToList
          (vm: use: {
            ${vm}."share-${name}" = {
              type = "disk";
              source = directory name;
              inherit (use) path;
              readonly = lib.boolToString use.readOnly;
            };
          })
          share.vms)
        cfg.sets));
      defaultText = lib.literalMD "made from `sets`";
    };
  };

  config = lib.mkIf (cfg.sets != { }) {
    # Imported by its own unit, not through fileSystems: the host still boots, and answers ssh, without its big disks.
    boot.zfs.extraPools = [ cfg.pool ];

    systemd.services.shares = {
      description = "Datasets of the shares";
      wantedBy = [ "multi-user.target" ];
      requires = [ "zfs-import-${utils.escapeSystemdPath cfg.pool}.service" ];
      after = [ "zfs-import-${utils.escapeSystemdPath cfg.pool}.service" "zfs-mount.service" ];
      # Which starts the VMs.
      before = [ "incus.service" "incus-startup.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = lib.mapAttrsToList
          (name: share: utils.escapeSystemdExecArgs ([ (lib.getExe datasetScript) (dataset name) (mountpoint name) ] ++ properties share))
          cfg.sets;
      };
    };

    # On the host, so a VM that is taken over can't delete them.
    services.sanoid = {
      enable = true;
      datasets = lib.mapAttrs'
        (name: share: lib.nameValuePair (dataset name) {
          autosnap = true;
          autoprune = true;
          hourly = 0;
          inherit (share) daily monthly;
          yearly = 0;
        })
        cfg.sets;
    };
    systemd.services.sanoid = {
      requires = [ "shares.service" ];
      after = [ "shares.service" ];
    };

    homelab.backup.paths = map directory (lib.attrNames (lib.filterAttrs (_: share: share.offsite) cfg.sets));
  };
}
