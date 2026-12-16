{ lib, ... }:

# Desktops: a PC someone sits at, on the home network, not labs. Hyprland, Secure Boot (Windows' anti-cheat needs it on)
# and hibernation. Each host adds its GPU and, with Windows on a second disk, dual boot (modules/desktop/README.md).
# Not deployed by homelab-deploy, rebuild on the desktop itself.
{
  homelab.desktop = {
    enable = true;
    hyprland.enable = true;
  };

  homelab.boot.secureBoot.enable = lib.mkDefault true;
  homelab.hibernate.enable = lib.mkDefault true;

  # Firmware for the NIC, Wi-Fi and Bluetooth, and CPU microcode.
  hardware.enableRedistributableFirmware = true;
  homelab.unfree.allow = [ "linux-firmware" "intel-ucode" "amd-ucode" ];

  # Not on labs: no address the logs VM can take the journal from.
  homelab.logs.shipTo = null;
}
