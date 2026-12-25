{ config, lib, pkgs, ... }:

# The weekly vulnerability scan on the monitoring VM (README.md): every host's package list, from the journal
# (default.nix), against the public data that the edge serves (feeds.nix).
let
  cfg = config.homelab.vulnerabilities.scan;
  inherit (config.homelab) monitoring;
  inherit (lib) mkOption types;
in
{
  options.homelab.vulnerabilities.scan = {
    enable = lib.mkEnableOption ''
      the weekly vulnerability scan of every host that sends its journal here. It tells the ntfy topic of
      `homelab.monitoring.alerts.ntfy` about the urgent findings'';
    data = mkOption {
      type = types.str;
      example = "https://ntfy.example.com/vulnerability-data";
      description = "URL of the public data, from a host with `homelab.vulnerabilities.feeds`.";
    };
    schedule = mkOption {
      type = types.str;
      default = "Mon *-*-* 18:00:00";
      description = "When the scan runs (systemd OnCalendar), and so when the phone hears of it.";
    };
    epss = mkOption {
      type = types.numbers.between 0 1;
      default = 0.1;
      description = ''
        From which EPSS score on a finding is urgent: the likelihood that attackers use it within 30 days. What they
        use already is always urgent.
      '';
    };
    ignore = mkOption {
      type = types.attrsOf types.str;
      default = { };
      example = { CVE-2022-36883 = "Jenkins' git plugin, not git"; };
      description = ''
        CVEs that are false alarms, each with the reason. The repo is public: never name one here that a host really
        has.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [{
      assertion = monitoring.collector.enable && monitoring.alerts.ntfy != null;
      message = "homelab.vulnerabilities.scan reads the collector's logs and sends to homelab.monitoring.alerts.ntfy, so it needs both.";
    }];

    systemd.services.vulnerability-scan = {
      description = "Scan of every host's packages for known vulnerabilities";
      after = [ "victorialogs.service" ];
      environment = {
        LOGS = "http://127.0.0.1:${toString monitoring.collector.logsPort}";
        DATA = cfg.data;
        NTFY = monitoring.alerts.ntfy;
        UI = monitoring.grafana.url;
        EPSS = toString cfg.epss;
        # systemd reads a single % as a specifier.
        IGNORE = lib.replaceStrings [ "%" ] [ "%%" ] (builtins.toJSON cfg.ignore);
        PYTHONDONTWRITEBYTECODE = "1";
      };
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${pkgs.python3.interpreter} ${./scan}/scan.py";
        SyslogIdentifier = "vulnerability-scan";
        DynamicUser = true;
        StateDirectory = "vulnerability-scan";
        # The account alerts are sent with (monitoring/alerts.nix).
        LoadCredential = [ "ntfy-password:${config.sops.secrets.ntfy-password.path}" ];
        Nice = 19;
        IOSchedulingClass = "idle";
        # It needs about 200 MB. The databases beside it come first.
        MemoryMax = "1G";
        ProtectHome = true;
        PrivateDevices = true;
        CapabilityBoundingSet = "";
        RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
        TimeoutStartSec = "1h";
      };
    };
    systemd.timers.vulnerability-scan = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = cfg.schedule;
        Persistent = true;
      };
    };
  };
}
