{ config, lib, ... }:

# Site checks from outside the lab: the blackbox exporter on loopback fetches each target the way a visitor does,
# through public DNS and TLS, and vmagent sends the results on with the host's metrics. The edge checks its own
# https sites (README.md, Site checks).
let
  cfg = config.homelab.monitoring.probes;
  port = config.services.prometheus.exporters.blackbox.port;

  # Every https site of homelab.web on this host, at its first domain.
  sites = lib.filterAttrs (_: s: s.https && s.domains != [ ]) (config.homelab.web.sites or { });
in
{
  options.homelab.monitoring.probes = {
    enable = lib.mkEnableOption "site checks with the blackbox exporter";
    targets = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = lib.mapAttrsToList (_: s: "https://${lib.head s.domains}/") sites;
      defaultText = lib.literalMD "`https://<first domain>/` of each https site in `homelab.web.sites`";
      description = ''
        URLs to fetch every scrape interval. Each series gets target=<URL>. A URL passes if it answers within 10 s,
        over valid TLS for https, with 2xx, a redirect (not followed), 401, 403 or 404 (config/blackbox.yml).
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    services.prometheus.exporters.blackbox = {
      enable = true;
      listenAddress = "127.0.0.1";
      configFile = ./config/blackbox.yml;
    };

    homelab.monitoring.metrics = {
      # The exporter's own health, ExporterDown covers it.
      scrape.blackbox.port = port;
      extraScrapeConfigs = [{
        job_name = "probe";
        metrics_path = "/probe";
        params.module = [ "site" ];
        static_configs = [{
          inherit (cfg) targets;
          labels.instance = config.networking.hostName;
        }];
        # The target becomes the exporter's ?target= and the series' target label, the exporter is scraped.
        relabel_configs = [
          { source_labels = [ "__address__" ]; target_label = "__param_target"; }
          { source_labels = [ "__param_target" ]; target_label = "target"; }
          { target_label = "__address__"; replacement = "127.0.0.1:${toString port}"; }
        ];
      }];
    };
  };
}
