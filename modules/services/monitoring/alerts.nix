{ config, lib, pkgs, ... }:

# vmalert on the collector: it checks the rules in config/alerts.yml against VictoriaMetrics every minute and writes
# their state back (the ALERTS series). Grafana shows the rules and what fires (Alerting, through VictoriaMetrics'
# -vmalert.proxyURL), so do vmalert's own pages (/metrics/vmalert/ on the query port, collector.nix). With `ntfy` set, Alertmanager on loopback sends what fires to that ntfy topic
# (config/alertmanager.yml). Without it nothing is sent anywhere.
let
  cfg = config.homelab.monitoring.alerts;
  collector = config.homelab.monitoring.collector;
  vmalert = config.services.vmalert.package;
  metrics = "http://127.0.0.1:${toString collector.metricsPort}";

  # Ceph's own rules (monitoring/ceph-mixin), without the groups for what the lab doesn't run (cephadm, CephFS,
  # NVMe-oF, RBD mirroring, the hardware module) and `nodes`, which config/alerts.yml covers for every host.
  cephRules = pkgs.runCommand "ceph-alerts.yml" { nativeBuildInputs = [ pkgs.yq-go ]; } ''
    yq '.groups |= map(select(.name | test("^(nodes|cephadm|hardware|mds|nvmeof|rbdmirror)$") | not))' \
      ${pkgs.ceph.src}/monitoring/ceph-mixin/prometheus_alerts.yml > $out
  '';
  ruleFiles = [ ./config/alerts.yml ] ++ lib.optional collector.ceph cephRules;

  alertmanagerPort = 9093;
  alertmanagerPrefix = "/alertmanager";
  alertmanager = "http://127.0.0.1:${toString alertmanagerPort}";
  vmalertPort = 8880;
  passwordFile = "/run/credentials/alertmanager.service/ntfy-password";

  # Checked at build, a rule vmalert would refuse never deploys.
  rules = pkgs.runCommand "alerts" { } ''
    ${vmalert}/bin/vmalert -dryRun ${lib.concatMapStringsSep " " (f: "-rule=${f}") ruleFiles}
    mkdir $out
    ${lib.concatImapStrings (i: f: "cp ${f} $out/${toString i}.yml\n") ruleFiles}
  '';
in
{
  options.homelab.monitoring.alerts = {
    notifier = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "http://alertmanager.example.com:9093";
      description = ''
        Alertmanager that vmalert sends firing alerts to. null sends them nowhere, they only show in Grafana. With
        `ntfy` set, the one on loopback.
      '';
    };

    ntfy = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "https://ntfy.example.com/alerts";
      description = ''
        ntfy topic that Alertmanager sends alerts to, as the account `alertmanager`. Its password is ntfy-password in
        the host's secrets.yaml. The Watchdog alert goes to the topic `heartbeat` on the same server every 5 minutes.
        null runs no Alertmanager.
      '';
    };

    listenAddress = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1:${toString vmalertPort}";
      readOnly = true;
      description = "Address of vmalert's API on loopback, for VictoriaMetrics' -vmalert.proxyURL.";
    };
  };

  config = lib.mkIf collector.enable (lib.mkMerge [{
    services.vmalert.instances."" = {
      enable = true;
      settings = {
        "datasource.url" = metrics;
        # The state of each alert as ALERTS series, read back after a restart so a firing alert keeps its start time.
        "remoteWrite.url" = metrics;
        "remoteRead.url" = metrics;
        "httpListenAddr" = cfg.listenAddress;
        "external.url" = config.homelab.monitoring.grafana.url;
        "rule" = map (i: "${rules}/${toString i}.yml") (lib.range 1 (lib.length ruleFiles));
      } // (if cfg.notifier == null then { "notifier.blackhole" = true; } else { "notifier.url" = [ cfg.notifier ]; });
    };
    homelab.monitoring.metrics.scrape.vmalert.port = vmalertPort;
  }

    (lib.mkIf (cfg.ntfy != null) {
      homelab.monitoring.alerts.notifier = lib.mkDefault "http://127.0.0.1:${toString alertmanagerPort}${alertmanagerPrefix}";
      homelab.monitoring.metrics.scrape.alertmanager = {
        port = alertmanagerPort;
        path = "${alertmanagerPrefix}/metrics";
      };

      # Its UI on the query port, behind the front door's sign-in: alerts, silences, status. A signed-in user can
      # add and expire silences. Alerts come only from vmalert on loopback, nobody posts one from here.
      services.nginx.virtualHosts.query.locations = {
        "${alertmanagerPrefix}/" = {
          proxyPass = alertmanager;
          extraConfig = "limit_except GET { deny all; }";
        };
        # Only someone the front door signed in changes them, not home's plain access to this port ($grafana_user,
        # grafana.nix).
        "~ ^${alertmanagerPrefix}/api/v2/(silences|silence/[^/]+)$" = {
          proxyPass = alertmanager;
          extraConfig = ''
            if ($request_method != GET) { set $silence_writer $grafana_user; }
            if ($request_method = GET) { set $silence_writer reader; }
            if ($silence_writer = "") { return 403; }
          '';
        };
      };

      services.prometheus.alertmanager = {
        enable = true;
        listenAddress = "127.0.0.1";
        port = alertmanagerPort;
        # The heartbeat topic is next to the alerts topic, on the same server.
        configText = builtins.replaceStrings [ "@url@" "@heartbeatUrl@" "@passwordFile@" ]
          [ cfg.ntfy "${dirOf cfg.ntfy}/heartbeat" passwordFile ]
          (builtins.readFile ./config/alertmanager.yml);
        # Alone, it gossips with peers on every address. The external URL is the site's, its path the prefix for
        # every route (UI, API, /metrics): the query port serves it there.
        extraFlags = [
          "--cluster.listen-address="
          "--web.external-url=${lib.removeSuffix "/" config.homelab.monitoring.grafana.url}${alertmanagerPrefix}/"
        ];
      };

      # amtool, for silences (README.md).
      environment.systemPackages = [ config.services.prometheus.alertmanager.package ];

      # Alertmanager runs as a user of its own made at start, systemd hands it the password.
      sops.secrets.ntfy-password.restartUnits = [ "alertmanager.service" ];
      systemd.services.alertmanager.serviceConfig.LoadCredential =
        [ "ntfy-password:${config.sops.secrets.ntfy-password.path}" ];
    })]);
}
