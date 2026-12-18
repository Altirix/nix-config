{ lib, options, ... }:

# Desktops and laptops: a machine someone sits at, on the home network, not labs. Hyprland, Secure Boot (Windows'
# anti-cheat needs it on), hibernation and one encrypted NVMe. Each host adds its disk id, swap size, GPU, and with
# Windows on a second disk, dual boot (modules/desktop/README.md). Not deployed by homelab-deploy, rebuild on the
# machine itself.
{
  homelab.desktop = {
    enable = true;
    hyprland.enable = true;
    # The login password, once the host has a secrets.yaml (modules/desktop/README.md, Install).
    passwordSecret = lib.mkIf options.sops.defaultSopsFile.isDefined "user-password";
  };

  # The screen login is homelab.desktop.user's, admin stays key-only.
  homelab.console.secretsFile = null;

  homelab.boot.secureBoot.enable = lib.mkDefault true;
  homelab.hibernate.enable = lib.mkDefault true;

  # One NVMe for NixOS: an ESP, then LUKS with LVM inside, swap for hibernation and a btrfs root. A Windows disk is never
  # listed, disko never touches it. The host sets `disks.nixos` and `boot.swapSize` (at least the size of RAM).
  homelab.storage.boot = {
    disks = [ "nixos" ];
    filesystem = "btrfs";
    luks.enable = true;
    btrfs.subvolumes = {
      "@root".mountpoint = "/";
      "@nix".mountpoint = "/nix";
      "@var".mountpoint = "/var";
      "@home".mountpoint = "/home";
    };
  };

  # Firmware for the NIC, Wi-Fi and Bluetooth, and CPU microcode.
  hardware.enableRedistributableFirmware = true;
  homelab.unfree.allow = [ "linux-firmware" "intel-ucode" "amd-ucode" ];

  # Not on labs: the monitoring VM can't take its journal or metrics from there.
  homelab.monitoring.shipTo = null;
}
