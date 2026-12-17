{ config, lib, ... }:

# Hibernation to a swap device (homelab.storage.boot.swapSize makes one and sets boot.resumeDevice). Units in
# `before` must succeed first, or the system does not hibernate: a desktop gives back a disk another OS uses while
# this one sleeps (modules/desktop/dual-boot.nix).
let
  cfg = config.homelab.hibernate;

  # Every way into hibernation, hybrid sleep and suspend-then-hibernate write the image too.
  sleepUnits = [
    "systemd-hibernate.service"
    "systemd-hybrid-sleep.service"
    "systemd-suspend-then-hibernate.service"
  ];
in
{
  options.homelab.hibernate = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Allow hibernation. Needs a swap device at least the size of RAM, set as boot.resumeDevice.";
    };
    before = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Oneshot services (names without .service) that run before each hibernation. A failed one stops the
        hibernation.
      '';
      example = [ "windows-release" ];
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.boot.resumeDevice != "";
        message = "hibernate: no boot.resumeDevice, set homelab.storage.boot.swapSize";
      }
    ];

    systemd.services = lib.genAttrs cfg.before (_: {
      before = sleepUnits;
      requiredBy = sleepUnits;
    });
  };
}
