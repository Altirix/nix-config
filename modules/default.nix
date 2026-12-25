{ inputs, lib, ... }:

# Every host gets this: the generic building blocks and the baseline config.
# Host-type modules (compute.nix, storage.nix, virtual.nix, edge.nix, sbc.nix, wsl.nix, desktop.nix) add their own
# blocks on top, flake.nix imports the one named by the host's group directory. printer.nix is an SBC role that imports
# sbc.nix.
{
  imports = [
    inputs.disko.nixosModules.disko
    inputs.sops-nix.nixosModules.sops
    ./packages.nix
    ./system/ssh.nix
    ./system/secrets.nix
    ./services/monitoring
    ./services/vulnerabilities
    ./disks/disko.nix
    ./system/boot.nix
    ./system/secure-boot.nix
    ./system/hibernate.nix
    ./system/unfree.nix
    ./system/deploy
    ./system/ci.nix
    ./system/tools.nix
    ./networking/lan.nix
    ./networking/wifi.nix
    ./disks/zfs.nix
    ./hardware/rock5c.nix
    ./hardware/chromebook
    ./hardware/tomato.nix
    ./hardware/nvidia.nix
    ./desktop
  ];

  # --- Boot ---
  boot.loader.systemd-boot.enable = lib.mkDefault true;
  boot.loader.efi.canTouchEfiVariables = lib.mkDefault true;

  # --- Monitoring ---
  # Every host's journal and metrics go to the monitoring VM (modules/services/monitoring).
  homelab.monitoring.shipTo = lib.mkDefault "monitoring";

  # --- Locale / time ---
  time.timeZone = lib.mkDefault "Europe/London";
  i18n.defaultLocale = lib.mkDefault "en_GB.UTF-8";

  nixpkgs.config.allowUnfree = false;

  nix.settings = {
    experimental-features = [ "nix-command" "flakes" ];
    auto-optimise-store = true;
  };

  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 14d";
    # The VMs share the hypervisors' disks, so not all at midnight. Kept short for WSL, which may not run for long.
    randomizedDelaySec = "1h";
  };

  # --- Users ---
  users.mutableUsers = false;

  users.users.admin = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
  };

  security.sudo.wheelNeedsPassword = false;

}
