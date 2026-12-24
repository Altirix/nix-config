{ config, lib, ... }:

# The honeypot's dashboard VM (services/contexthole) can't push: it may start no connection but the one to the trap. So
# the collector asks it, for a few numbers. The rules are in config/alerts.yml (honeypot).
let
  cfg = config.homelab.monitoring.honeypot;
  metrics = [
    "contexthole_pulse_timestamp_seconds"
    "contexthole_link_timestamp_seconds"
    "contexthole_log_replaced_timestamp_seconds"
    "contexthole_hostkey_changed"
  ];
in
{
  options.homelab.monitoring.honeypot.address = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    example = "10.100.4.10";
    description = "Address of the honeypot's dashboard VM, to alert when the honeypot stops or its log is tampered with. null: not asked.";
  };

  config = lib.mkIf (config.homelab.monitoring.collector.enable && cfg.address != null) {
    homelab.monitoring.metrics.extraScrapeConfigs = [{
      job_name = "contexthole";
      # What it answers comes from a machine that reads what attackers wrote: these numbers and no more.
      sample_limit = 20;
      static_configs = [{
        targets = [ "${cfg.address}:9100" ];
        labels.instance = "contexthole";
      }];
      metric_relabel_configs = [
        { source_labels = [ "__name__" ]; regex = lib.concatStringsSep "|" metrics; action = "keep"; }
        { regex = "__name__|instance|job"; action = "labelkeep"; }
      ];
    }];
  };
}
