{ config, lib, pkgs, ... }:

# Every host lists its packages for the weekly vulnerability scan (README.md): once a day to the journal, which goes to
# the monitoring VM. The host looks nothing up itself, so it needs no way to the internet and no vulnerability data.
let
  cfg = config.homelab.vulnerabilities;

  patched = pkgs.runCommand "patched-cves" { nativeBuildInputs = [ pkgs.python3 ]; } ''
    python3 ${./scripts/patched.py} ${pkgs.path} > $out
    test -s $out
  '';
  inventory = pkgs.writeShellApplication {
    name = "package-inventory";
    runtimeInputs = [ config.nix.package pkgs.coreutils pkgs.gawk pkgs.gnugrep ];
    text = builtins.readFile ./scripts/inventory.sh;
  };
in
{
  options.homelab.vulnerabilities.inventory.enable = lib.mkOption {
    type = lib.types.bool;
    default = config.homelab.monitoring.shipTo != null;
    defaultText = lib.literalMD "on where the journal goes to a collector (`homelab.monitoring.shipTo`)";
    description = "List this host's packages in the journal once a day, for the vulnerability scan on the collector.";
  };

  config = lib.mkIf cfg.inventory.enable {
    systemd.services.package-inventory = {
      description = "List of this host's packages for the vulnerability scan";
      environment = {
        PATCHED = patched;
        SYSTEM = "/run/current-system";
        # Through the daemon: the unit's user can't open the store's database.
        NIX_REMOTE = "daemon";
        HOME = "/tmp";
      };
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe inventory;
        SyslogIdentifier = "package-inventory";
        DynamicUser = true;
        Nice = 19;
        IOSchedulingClass = "idle";
        PrivateNetwork = true;
        ProtectHome = true;
        TimeoutStartSec = "15min";
      };
    };
    systemd.timers.package-inventory = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "daily";
        # The VMs share the hypervisors' disks, so not all at once.
        RandomizedDelaySec = "2h";
        # A host that was off at that time lists them when it is back.
        Persistent = true;
      };
    };
  };
}
