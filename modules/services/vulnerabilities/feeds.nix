{ config, lib, pkgs, ... }:

# The edge's part of the vulnerability scan (README.md): it downloads the public data once a week and serves it to the
# monitoring VM, which has no way to the internet, on a site that VM reaches already.
let
  cfg = config.homelab.vulnerabilities.feeds;
  inherit (lib) mkOption types;
  user = "vulnerability-data";
  state = "/var/lib/vulnerability-data";

  feeds = pkgs.writeShellApplication {
    name = "vulnerability-data";
    runtimeInputs = [ pkgs.coreutils pkgs.curl pkgs.gzip pkgs.jq pkgs.unzip pkgs.xz ];
    text = builtins.readFile ./scripts/feeds.sh;
  };
in
{
  options.homelab.vulnerabilities.feeds = {
    enable = lib.mkEnableOption "the copy of the public vulnerability data, for the scan on the monitoring VM";
    site = mkOption {
      type = types.str;
      example = "ntfy";
      description = "nginx virtual host that serves the data, at /vulnerability-data/.";
    };
    allow = mkOption {
      type = types.listOf types.str;
      example = [ "192.0.2.11" ];
      description = "Addresses and networks that may read it, for nginx's `allow`. The data is public, the bandwidth is not.";
    };
    schedule = mkOption {
      type = types.str;
      default = "Mon *-*-* 05:00:00";
      description = "When to download the data (systemd OnCalendar). Some hours before the scan.";
    };
    years = mkOption {
      type = types.ints.positive;
      default = 6;
      description = "How many years of CVEs to get, this year's included.";
    };
    nvd = mkOption {
      type = types.str;
      default = "https://github.com/fkie-cad/nvd-json-data-feeds/releases/latest/download";
      description = "Where the NVD's CVEs are, a file CVE-<year>.json.xz for each year.";
    };
    kev = mkOption {
      type = types.str;
      default = "https://raw.githubusercontent.com/cisagov/kev-data/develop/known_exploited_vulnerabilities.json";
      description = "CISA's list of vulnerabilities that attackers use.";
    };
    kernel = mkOption {
      type = types.str;
      default = "https://osv-vulnerabilities.storage.googleapis.com/Linux/all.zip";
      description = "The kernel developers' own CVE records, in OSV's format: they say which release of each branch has the fix.";
    };
    epss = mkOption {
      type = types.str;
      default = "https://raw.githubusercontent.com/empiricalsec/epss_scores/main/%Y/epss_scores-%F.csv.gz";
      description = "The day's EPSS scores, how likely an attack is. A date(1) pattern.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.vulnerability-data = {
      description = "Download of the public vulnerability data";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      environment = {
        NVD = cfg.nvd;
        KEV = cfg.kev;
        KERNEL = cfg.kernel;
        # systemd reads a single % as a specifier.
        EPSS = lib.replaceStrings [ "%" ] [ "%%" ] cfg.epss;
        YEARS = toString cfg.years;
      };
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe feeds;
        # Not a DynamicUser: nginx reads the directory.
        User = user;
        Group = user;
        StateDirectory = "vulnerability-data";
        StateDirectoryMode = "0755";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateDevices = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
        CapabilityBoundingSet = "";
        RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
        RestrictSUIDSGID = true;
        TimeoutStartSec = "1h";
      };
    };
    systemd.timers.vulnerability-data = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = cfg.schedule;
        Persistent = true;
      };
    };
    users.users.${user} = {
      isSystemUser = true;
      group = user;
    };
    users.groups.${user} = { };

    services.nginx.virtualHosts.${cfg.site}.locations."^~ /vulnerability-data/" = {
      alias = "${state}/current/";
      extraConfig = lib.concatMapStrings (from: "allow ${from};\n") cfg.allow + "deny all;\n";
    };
  };
}
