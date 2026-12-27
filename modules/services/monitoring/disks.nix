{ config, lib, pkgs, ... }:

# What the exporters don't tell about a host's disks (scripts/disk-metric.sh), every 5 minutes: ZFS' error counts per disk
# on every host with ZFS, and with `metrics.smart` which disks answer SMART, NVMe media errors and wear.
let
  cfg = config.homelab.monitoring;
  zfs = config.boot.zfs.enabled;
  inherit (cfg.metrics) smart;

  script = pkgs.writeShellApplication {
    name = "disk-metric";
    runtimeInputs = [ pkgs.coreutils pkgs.jq ]
      ++ lib.optional zfs config.boot.zfs.package
      ++ lib.optionals smart [ pkgs.smartmontools pkgs.util-linux ];
    text = builtins.readFile ./scripts/disk-metric.sh;
  };
in
{
  config = lib.mkIf (cfg.shipTo != null && cfg.metrics.enable && (zfs || smart)) {
    systemd.services.disk-metric = {
      description = "Errors and SMART of the disks, for monitoring";
      startAt = "*:0/5";
      environment = {
        DIR = cfg.metrics.textfileDir;
        ZFS = if zfs then "1" else "0";
        SMART = if smart then "1" else "0";
        TYPES = builtins.toJSON cfg.metrics.smartTypes;
      };
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe script;
        # A disk or a pool that hangs: the unit fails, which is an alert too.
        TimeoutStartSec = "4min";
      };
    };
  };
}
