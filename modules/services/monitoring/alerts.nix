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

  # Ceph's own rules (monitoring/ceph-mixin), without the groups for what the lab doesn't run (cephadm, CephFS,
  # NVMe-oF, RBD mirroring, the hardware module) and `nodes`, which config/alerts.yml covers for every host.
  cephRules = pkgs.runCommand "ceph-alerts.yml" { nativeBuildInputs = [ pkgs.yq-go ]; } ''
    yq '.groups |= map(select(.name | test("^(nodes|cephadm|hardware|mds|nvmeof|rbdmirror)$") | not))' \
      ${pkgs.ceph.src}/monitoring/ceph-mixin/prometheus_alerts.yml > $out
  '';
  ruleFiles = [ ./config/alerts.yml ] ++ lib.optional collector.ceph cephRules;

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
        "rule" = map (i: "${rules}/${toString i}.yml") (lib.range 1 (lib.length ruleFiles));
      } // (if cfg.notifier == null then { "notifier.blackhole" = true; } else { "notifier.url" = [ cfg.notifier ]; });
    };
  };
}
