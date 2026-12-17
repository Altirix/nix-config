{ config, lib, pkgs, ... }:

# The router's metrics over SNMP (README.md, Router metrics): snmp_exporter on the collector's loopback polls it every
# minute with a read-only SNMPv3 user. Interfaces (traffic, errors, state), CPU, uptime, and MikroTik's own: health
# sensors, DHCP leases, connection tracking.
let
  cfg = config.homelab.monitoring.router;
  collector = config.homelab.monitoring.collector;
  port = config.services.prometheus.exporters.snmp.port;
  modules = [ "if_mib" "system" "hrDevice" "mikrotik" ];

  # The bundled modules it needs, and our user in place of the bundled public communities.
  snmpConfig = pkgs.runCommand "snmp.yml" { nativeBuildInputs = [ pkgs.yq-go ]; } ''
    yq eval-all 'select(fileIndex == 0) * select(fileIndex == 1)
      | .modules |= with_entries(select(.key | test("^(${lib.concatStringsSep "|" modules})$")))
      | .auths = {"router": .auths.router}' \
      ${pkgs.prometheus-snmp-exporter.src}/snmp.yml ${./config/snmp-auth.yml} > $out
  '';
in
{
  options.homelab.monitoring.router = {
    enable = lib.mkEnableOption "the router's metrics over SNMPv3";
    address = lib.mkOption {
      type = lib.types.str;
      default = config.homelab.labs.gateway;
      defaultText = lib.literalExpression "config.homelab.labs.gateway";
      description = "Address of the router to poll, UDP 161.";
    };
  };

  config = lib.mkIf (collector.enable && cfg.enable) {
    services.prometheus.exporters.snmp = {
      enable = true;
      listenAddress = "127.0.0.1";
      configurationPath = snmpConfig;
      environmentFile = config.sops.templates."snmp.env".path;
    };

    sops.secrets = lib.genAttrs [ "snmp-auth-password" "snmp-priv-password" ]
      (_: { restartUnits = [ "prometheus-snmp-exporter.service" ]; });
    sops.templates."snmp.env" = {
      content = ''
        SNMP_AUTH_PASSWORD=${config.sops.placeholder.snmp-auth-password}
        SNMP_PRIV_PASSWORD=${config.sops.placeholder.snmp-priv-password}
      '';
      restartUnits = [ "prometheus-snmp-exporter.service" ];
    };

    homelab.monitoring.metrics.extraScrapeConfigs = [{
      job_name = "router";
      metrics_path = "/snmp";
      params = {
        module = [ (lib.concatStringsSep "," modules) ];
        auth = [ "router" ];
      };
      # A walk of the whole MikroTik tree takes a few seconds.
      scrape_timeout = "30s";
      static_configs = [{
        targets = [ cfg.address ];
        labels.instance = "router";
      }];
      relabel_configs = [
        { source_labels = [ "__address__" ]; target_label = "__param_target"; }
        { target_label = "__address__"; replacement = "127.0.0.1:${toString port}"; }
      ];
    }];
  };
}
