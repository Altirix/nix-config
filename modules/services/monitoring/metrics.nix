{ config, lib, ... }:

# A host's metrics: node_exporter (and smartctl_exporter on hosts with disks of their own) on loopback, scraped by
# vmagent, which pushes them to the collector's insert port (default.nix). Push, not pull: the collector is in a zone
# that opens nothing (modules/networking/README.md), and a host it can't reach still reports. Service modules add
# their own exporters to `scrape`.
let
  cfg = config.homelab.monitoring;
  inherit (lib) mkOption types;
  host = config.networking.hostName;

  nodePort = config.services.prometheus.exporters.node.port;
  smartPort = config.services.prometheus.exporters.smartctl.port;
  vmagentPort = 8429;
in
{
  options.homelab.monitoring.metrics = {
    enable = mkOption {
      type = types.bool;
      default = true;
      description = "Send this host's metrics to the collector (`shipTo`). Without `shipTo`, nothing is sent.";
    };

    interval = mkOption {
      type = types.str;
      default = "60s";
      description = "How often vmagent scrapes the exporters, e.g. 60s.";
    };

    smart = mkOption {
      type = types.bool;
      default = false;
      description = "Report the SMART health of the host's own disks (smartctl_exporter). Not for VMs or SD cards.";
    };

    smartTypes = mkOption {
      type = types.attrsOf types.str;
      default = { };
      example = { "usb-JMicron_Generic_0123456789-0:0" = "sntjmicron"; };
      description = ''
        Disks that answer SMART only with a device type (smartctl -d), such as an NVMe disk in a USB case: name in
        /dev/disk/by-id to type. smartctl finds the others itself.
      '';
    };

    textfileDir = mkOption {
      type = types.nullOr types.str;
      # Made whenever metrics are on, with or without `shipTo`: a job's file waits there for node_exporter.
      default = if cfg.metrics.enable then "/var/lib/node-exporter-textfile" else null;
      defaultText = lib.literalMD "`/var/lib/node-exporter-textfile`, or null with `metrics.enable` off";
      readOnly = true;
      description = ''
        Directory of node_exporter's textfile collector. A job writes <name>.prom here (whole, then renamed) to report
        a value, such as when a backup last finished. null with `metrics.enable` off.
      '';
    };

    scrape = mkOption {
      type = types.attrsOf (types.submodule {
        options = {
          port = mkOption {
            type = types.port;
            description = "Port on 127.0.0.1 that serves the metrics.";
          };
          path = mkOption {
            type = types.str;
            default = "/metrics";
            description = "Path of the metrics.";
          };
          params = mkOption {
            type = types.attrsOf (types.listOf types.str);
            default = { };
            description = "Query parameters of the scrape, for an exporter that asks another service for its metrics.";
          };
          labels = mkOption {
            type = types.attrsOf types.str;
            default = { };
            description = "More labels for every series of the job.";
          };
          honorLabels = mkOption {
            type = types.bool;
            default = false;
            description = "Keep the exporter's own `instance` and other labels where they clash with the job's.";
          };
          metricRelabel = mkOption {
            type = types.listOf (types.attrsOf types.anything);
            default = [ ];
            description = "Prometheus metric_relabel_configs, for example to drop series that nobody reads.";
          };
        };
      });
      default = { };
      description = ''
        Exporters on this host that vmagent scrapes, job name to port and path. The series get the label
        instance=<hostname>. Service modules add their exporters here.
      '';
    };

    extraScrapeConfigs = mkOption {
      type = types.listOf (types.attrsOf types.anything);
      default = [ ];
      description = ''
        Whole Prometheus scrape_configs, for jobs that `scrape` can't describe, such as the probes (probes.nix).
        Give their series instance=<hostname> too.
      '';
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.metrics.enable {
      systemd.tmpfiles.rules = [ "d ${cfg.metrics.textfileDir} 0755 root root -" ];
    })
    (lib.mkIf (cfg.shipTo != null && cfg.metrics.enable) {
      services.prometheus.exporters.node = {
        enable = true;
        listenAddress = "127.0.0.1";
        # Failed units are the lab's main signal (alerts.yml).
        enabledCollectors = [ "systemd" ];
        extraFlags = [
          "--collector.textfile.directory=${cfg.metrics.textfileDir}"
          # A unit that systemd keeps starting again never shows as failed.
          "--collector.systemd.enable-restarts-metrics"
        ];
      };

      services.prometheus.exporters.smartctl = lib.mkIf cfg.metrics.smart {
        enable = true;
        listenAddress = "127.0.0.1";
        # Named disks alone turn its own search off.
        devices = lib.mapAttrsToList (id: type: "/dev/disk/by-id/${id};${type}") cfg.metrics.smartTypes;
        extraFlags = [ "--smartctl.scan" ];
      };

      homelab.monitoring.metrics.scrape = {
        node = {
          port = nodePort;
          # A unit has five state series, only active and failed are read (dashboards, alerts.yml).
          metricRelabel = [{
            source_labels = [ "__name__" "state" ];
            regex = "node_systemd_unit_state;(activating|deactivating|inactive)";
            action = "drop";
          }];
        };
        smartctl = lib.mkIf cfg.metrics.smart { port = smartPort; };
        # Its own: what it scrapes, what it holds back while the collector is away (the vmagent dashboard).
        vmagent.port = vmagentPort;
      };

      services.vmagent = {
        enable = true;
        remoteWrite.url = "${cfg.insertUrl}/api/v1/write";
        extraArgs = [
          "-httpListenAddr=127.0.0.1:${toString vmagentPort}"
          # What it keeps while the collector is away, so a long outage can't fill a small disk.
          "-remoteWrite.maxDiskUsagePerURL=1GB"
        ];
        prometheusConfig = {
          global.scrape_interval = cfg.metrics.interval;
          scrape_configs = lib.mapAttrsToList
            (job: t: {
              job_name = job;
              metrics_path = t.path;
              static_configs = [{
                targets = [ "127.0.0.1:${toString t.port}" ];
                labels = { instance = host; } // t.labels;
              }];
              honor_labels = t.honorLabels;
            } // lib.optionalAttrs (t.params != { }) { inherit (t) params; }
            // lib.optionalAttrs (t.metricRelabel != [ ]) { metric_relabel_configs = t.metricRelabel; })
            cfg.metrics.scrape ++ cfg.metrics.extraScrapeConfigs;
        };
      };
    })
  ];
}
