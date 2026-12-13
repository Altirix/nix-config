{ config, lib, pkgs, ... }:

# vmalert on the collector: it checks the rules in config/alerts.yml against VictoriaMetrics every minute and writes
# their state back (the ALERTS series). Grafana shows the rules and what fires (Alerting, through VictoriaMetrics'
# -vmalert.proxyURL). The collector has no way out, so by default nothing is sent anywhere: set `notifier` to an
# Alertmanager it can reach.
let
  cfg = config.homelab.monitoring.alerts;
  collector = config.homelab.monitoring.collector;
  vmalert = config.services.vmalert.package;
  metrics = "http://127.0.0.1:${toString collector.metricsPort}";

  # Checked at build, a rule vmalert would refuse never deploys.
  rules = pkgs.runCommand "alerts.yml" { } ''
    ${vmalert}/bin/vmalert -dryRun -rule=${./config/alerts.yml}
    cp ${./config/alerts.yml} $out
  '';
in
{
  options.homelab.monitoring.alerts = {
    notifier = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "http://alertmanager.example.com:9093";
      description = ''
        Alertmanager that vmalert sends firing alerts to. null sends them nowhere, they only show in Grafana.
      '';
    };

    listenAddress = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1:8880";
      readOnly = true;
      description = "Address of vmalert's API on loopback, for VictoriaMetrics' -vmalert.proxyURL.";
    };
  };

  config = lib.mkIf collector.enable {
    services.vmalert.instances."" = {
      enable = true;
      settings = {
        "datasource.url" = metrics;
        # The state of each alert as ALERTS series, read back after a restart so a firing alert keeps its start time.
        "remoteWrite.url" = metrics;
        "remoteRead.url" = metrics;
        "httpListenAddr" = cfg.listenAddress;
        "external.url" = config.homelab.monitoring.grafana.url;
        "rule" = [ rules ];
      } // (if cfg.notifier == null then { "notifier.blackhole" = true; } else { "notifier.url" = [ cfg.notifier ]; });
    };
  };
}
