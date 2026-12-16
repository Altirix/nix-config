{ config, lib, pkgs, ... }:

# Windows on its own disk next to a NixOS desktop that hibernates. Windows always shuts down fully, so NixOS can mount
# its partitions or boot the same install in a VM. Rules, each kept by a script in scripts/:
#
# - Before NixOS hibernates, it gives the disk back: the VM is off and the partitions are unmounted
#   (windows-release, a homelab.hibernate.before unit).
# - The VM only starts on a clean disk that the host does not mount (windows-vm-guard, a libvirt hook).
# - ntfs-3g refuses to mount a hibernated or unclean (Fast Startup) volume.
let
  cfg = config.homelab.desktop.dualBoot;
  desktop = config.homelab.desktop;

  partitions = lib.attrValues cfg.windows.partitions;
  mounted = lib.filter (p: p.mountpoint != null) partitions;
  devices = map (p: p.device) partitions;

  env = {
    WINDOWS_VM = cfg.windows.vm;
    WINDOWS_DEVICES = lib.concatStringsSep " " devices;
    WINDOWS_MOUNTS = lib.concatStringsSep " " (map (p: p.mountpoint) mounted);
    WINDOWS_BOOT_ENTRY = cfg.windows.bootEntry;
  };

  release = pkgs.writeShellApplication {
    name = "windows-release";
    runtimeInputs = with pkgs; [ libvirt util-linux gnugrep ];
    runtimeEnv = env;
    text = builtins.readFile ./scripts/windows-release.sh;
  };

  guard = pkgs.writeShellApplication {
    name = "windows-vm-guard";
    runtimeInputs = with pkgs; [ ntfs3g util-linux ];
    runtimeEnv = env;
    text = builtins.readFile ./scripts/windows-vm-guard.sh;
  };

  swapToWindows = pkgs.writeShellApplication {
    name = "swap-to-windows";
    # sudo is the setuid wrapper on PATH, not pkgs.sudo.
    runtimeInputs = with pkgs; [ efibootmgr gnugrep coreutils systemd ];
    runtimeEnv = env // {
      HIBERNATE = lib.boolToString config.homelab.hibernate.enable;
      # Run directly, not as windows-release.service: a refusal here only prints why, its OnFailure units don't run.
      WINDOWS_RELEASE = lib.getExe release;
    };
    text = builtins.readFile ./scripts/swap-to-windows.sh;
  };

  partition = lib.types.submodule {
    options = {
      device = lib.mkOption {
        type = lib.types.str;
        description = "The NTFS partition, by a stable path such as /dev/disk/by-partuuid/<uuid>.";
      };
      mountpoint = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Where NixOS mounts it on first use. Null: never mounted, only checked before the VM starts.";
      };
      readOnly = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Mount read-only. Keep it for C:, Windows' ACLs and system files are not for Linux to write.";
      };
    };
  };
in
{
  options.homelab.desktop.dualBoot = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Windows on its own disk: `swap-to-windows`, its partitions mounted on demand and its install as a libvirt VM,
        with the guards that keep only one user of the disk at a time.
      '';
    };
    windows = {
      bootEntry = lib.mkOption {
        type = lib.types.str;
        default = "Windows Boot Manager";
        description = "Label of Windows' firmware boot entry (`efibootmgr`), started once by `swap-to-windows`.";
      };
      vm = lib.mkOption {
        type = lib.types.str;
        default = "windows";
        description = "Name of the libvirt domain that boots the Windows disk. Only this domain is guarded.";
      };
      partitions = lib.mkOption {
        type = lib.types.attrsOf partition;
        default = { };
        description = ''
          Windows' NTFS partitions, keyed by a name. Each is checked before the VM starts and released before
          hibernation. Empty before Windows is installed.
        '';
        example = {
          system = {
            device = "/dev/disk/by-partuuid/00000000-0000-0000-0000-000000000000";
            mountpoint = "/mnt/windows";
          };
        };
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = desktop.enable;
        message = "dual-boot: needs homelab.desktop.enable";
      }
    ];

    environment.systemPackages = [ swapToWindows pkgs.efibootmgr ];

    # --- The Windows partitions on NixOS ---
    boot.supportedFilesystems = [ "ntfs" ];
    fileSystems = lib.listToAttrs (map
      (p: lib.nameValuePair p.mountpoint {
        inherit (p) device;
        fsType = "ntfs-3g";
        options = [
          # Mounted on first access, unmounted after 5 idle minutes, and never at boot.
          "noauto"
          "nofail"
          "x-systemd.automount"
          "x-systemd.idle-timeout=5min"
          "uid=${toString config.users.users.${desktop.user}.uid}"
          "gid=${toString config.users.groups.users.gid}"
          # Refuse names Windows can't open.
          "windows_names"
        ] ++ lib.optional p.readOnly "ro";
      })
      mounted);

    # --- Released before every hibernation ---
    homelab.hibernate.before = lib.mkIf config.homelab.hibernate.enable [ "windows-release" ];
    systemd.services.windows-release = {
      description = "Give the Windows disk back before hibernation";
      after = [ "libvirtd.service" ];
      # No hibernation, so no Windows next: a BootNext swap-to-windows set would start it at the next reboot. A laptop
      # suspends instead, so a shut lid never leaves it running in a bag.
      onFailure = [ "windows-bootnext-clear.service" ]
        ++ lib.optional desktop.laptop.enable "windows-release-suspend.service";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe release;
      };
    };
    systemd.services.windows-release-suspend = lib.mkIf desktop.laptop.enable {
      description = "Suspend when hibernation could not release the Windows disk";
      after = [ "windows-bootnext-clear.service" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${pkgs.systemd}/bin/systemctl --no-block suspend";
      };
    };
    systemd.services.windows-bootnext-clear = {
      description = "Clear a one-time boot into Windows";
      serviceConfig = {
        Type = "oneshot";
        # Fails when no BootNext is set, which is fine.
        ExecStart = "-${lib.getExe pkgs.efibootmgr} --quiet --delete-bootnext";
      };
    };

    # --- The same Windows install in a VM ---
    virtualisation.libvirtd = {
      enable = true;
      qemu.swtpm.enable = true;
      # A VM saved to disk at shutdown still holds the Windows disk. Shut it down cleanly instead, and never start
      # it by itself.
      onBoot = "ignore";
      onShutdown = "shutdown";
      shutdownTimeout = 120;
      hooks.qemu.windows-vm-guard = lib.getExe guard;
    };
    programs.virt-manager.enable = true;
    users.users.${desktop.user}.extraGroups = [ "libvirtd" ];
  };
}
