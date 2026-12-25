{ config, lib, nodes, ... }:

# The collector: VictoriaLogs (every host's journal, default.nix) and VictoriaMetrics (every host's metrics,
# metrics.nix), with Grafana (grafana.nix) and vmalert (alerts.nix) on top. All of them listen on loopback. nginx
# puts only the write paths on the insert port (every sender) and only reads on 9427 (Grafana, the UIs of VictoriaLogs,
# VictoriaMetrics, vmalert and Alertmanager), so senders can add lines and samples but never read, delete or manage them.
# A sender does not choose its name either: nginx has it set from its address (`senders`). Who reaches which port is the
# router's call (README.md). The router itself sends syslog to VictoriaLogs directly, UDP 5514, which only takes it from
# the router's address. The query side is published (homelab.publish) for a front door with sign-in.
let
  cfg = config.homelab.monitoring.collector;
  metrics = "http://127.0.0.1:${toString cfg.metricsPort}";
  inherit (lib) mkOption types;

  # Address to name, every host that has a fixed one.
  senders = lib.listToAttrs (lib.concatLists (lib.mapAttrsToList
    (name: node:
      let address = node.config.homelab.monitoring.address or null; in
      lib.optional (address != null) (lib.nameValuePair address name))
    nodes));

  # What the databases do with each line and sample. The query is all ours: they would obey a sender's arguments too.
  # `hostname` is how the router's syslog names it, a sender has no such field.
  logArgs = "extra_fields=_HOSTNAME=$sender&ignore_fields=hostname";
  insertLogs = path: {
    proxyPass = "http://127.0.0.1:${toString cfg.logsPort}${path}?${logArgs}";
  };
  insertMetrics = path: {
    proxyPass = "${metrics}${path}?$sender_metric_args";
  };
in
{
  imports = [ ./. ../web/publish.nix ./grafana.nix ./alerts.nix ./router.nix ./honeypot.nix ];

  options.homelab.monitoring.collector = {
    enable = lib.mkEnableOption "the collector: VictoriaLogs, VictoriaMetrics, Grafana and vmalert";

    # No disk-usage limits: they would let a sender flood out old data, a full volume stops new data instead.
    logs.retention = mkOption {
      type = types.str;
      default = "90d";
      description = "How long VictoriaLogs keeps log lines, e.g. 90d (its -retentionPeriod). Older lines are deleted.";
    };
    metrics.retention = mkOption {
      type = types.str;
      default = "1y";
      description = "How long VictoriaMetrics keeps samples, e.g. 1y (its -retentionPeriod). Older samples are deleted.";
    };

    memoryPercent = mkOption {
      type = types.ints.between 1 45;
      default = 25;
      description = ''
        How much of the host's memory the caches of VictoriaLogs and of VictoriaMetrics may take, in percent, each
        (their -memory.allowedPercent). Their own default is 60, too much for two on one host.
      '';
    };

    # Its alerts and dashboards come with Ceph's source (monitoring/ceph-mixin), as old as the Ceph the hosts run.
    ceph = lib.mkEnableOption ''
      Ceph's own alerts and dashboards, for hosts that report Ceph (homelab.ceph.metrics)
    '';

    logsPort = mkOption {
      type = types.port;
      default = 9429;
      readOnly = true;
      description = "Port of VictoriaLogs on loopback.";
    };
    metricsPort = mkOption {
      type = types.port;
      default = 8428;
      readOnly = true;
      description = "Port of VictoriaMetrics on loopback.";
    };
    queryPort = mkOption {
      type = types.port;
      default = 9427;
      description = ''
        Port that serves Grafana (/), VictoriaLogs' UI (/select/vmui/), VictoriaMetrics' UI (/metrics/vmui/, with
        vmalert's at /metrics/vmalert/) and Alertmanager's (/alertmanager/).
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    services.victorialogs = {
      enable = true;
      listenAddress = "127.0.0.1:${toString cfg.logsPort}";
      extraOptions = [
        "-retentionPeriod=${cfg.logs.retention}"
        "-memory.allowedPercent=${toString cfg.memoryPercent}"
        "-syslog.listenAddr.udp=:5514"
      ]
      # RFC 3164 lines carry no zone, the router's clock is local time.
      ++ lib.optional (config.time.timeZone != null) "-syslog.timezone=${config.time.timeZone}";
    };

    services.victoriametrics = {
      enable = true;
      listenAddress = "127.0.0.1:${toString cfg.metricsPort}";
      retentionPeriod = cfg.metrics.retention;
      # Grafana reads vmalert's rules and alerts through it (alerts.nix).
      extraOptions = [
        "-vmalert.proxyURL=http://${config.homelab.monitoring.alerts.listenAddress}"
        "-memory.allowedPercent=${toString cfg.memoryPercent}"
        "-relabelConfig=${./config/relabel.yml}"
      ];
    };

    services.nginx = {
      enable = true;
      recommendedProxySettings = true;
      # Only a front door names the user, a header from anyone else is dropped (grafana.nix).
      appendHttpConfig = config.homelab.monitoring.grafana.userMap + ''
        # A sender's name: the host its address belongs to, else the address.
        map $remote_addr $sender {
          default $remote_addr;
          ${lib.concatStrings (lib.mapAttrsToList (address: name: "  ${address} ${name};\n") senders)}
        }
        # The collector's own vmagent also reports the router (router.nix) and the honeypot (honeypot.nix), by name.
        map $remote_addr $sender_metric_args {
          default "extra_label=instance=$sender";
          ${config.homelab.monitoring.address} "";
        }
      '';
      virtualHosts = {
        insert = {
          listen = [{ addr = "0.0.0.0"; port = config.homelab.monitoring.insertPort; }];
          locations = {
            # Only these: the databases take more protocols, and not all of them let the name be set.
            "/".return = "404";
          }
          # journald, OTLP logs (agentgateway, Claude Code).
          // lib.genAttrs' [ "/insert/journald/upload" "/insert/opentelemetry/v1/logs" ]
            (path: lib.nameValuePair "= ${path}" (insertLogs path))
          # vmagent's remote write, OTLP metrics (Claude Code).
          // lib.genAttrs' [ "/api/v1/write" "/opentelemetry/v1/metrics" ]
            (path: lib.nameValuePair "= ${path}" (insertMetrics path));
          extraConfig = builtins.readFile ./config/insert.conf;
        };
        query = {
          listen = [{ addr = "0.0.0.0"; port = cfg.queryPort; }];
          locations = {
            "/select/".proxyPass = "http://127.0.0.1:${toString cfg.logsPort}";
            # VictoriaMetrics' UI, vmui, and only what it reads: queries (it POSTs query_range), labels, series,
            # export, the status pages, its relabeling and WITH tools. Writes, imports, deletes, snapshots and
            # /internal/ stay out. vmui asks its API at /metrics/prometheus/.
            "~ ^/metrics/(vmui/|prometheus/vmui/|(prometheus/)?api/v1/(query|query_range|query_exemplars|labels|label/[^/]+/values|series|series/count|export|metadata|status/(tsdb|top_queries|active_queries|metric_names_stats|buildinfo))$|(prometheus/)?(metric-relabel-debug|expand-with-exprs)$)" = {
              proxyPass = metrics;
              extraConfig = "rewrite ^/metrics(/.*)$ $1 break;";
            };
            # vmalert's own pages and API, through VictoriaMetrics' -vmalert.proxyURL. Read only.
            "~ ^/metrics/(prometheus/)?vmalert/" = {
              proxyPass = metrics;
              extraConfig = ''
                limit_except GET { deny all; }
                rewrite ^/metrics(/.*)$ $1 break;
              '';
            };
            "/metrics/".return = "403";
            "/" = {
              proxyPass = "http://127.0.0.1:${toString config.services.grafana.settings.server.http_port}";
              proxyWebsockets = true;
              extraConfig = builtins.readFile ./config/grafana-location.conf;
            };
          };
          extraConfig = builtins.readFile ./config/query.conf;
        };
      };
    };

    # Their data is on volumes of their own (README.md), mounted by the host.
    systemd.services.victorialogs.unitConfig.RequiresMountsFor = [ "/var/lib/private/victorialogs" ];
    systemd.services.victoriametrics.unitConfig.RequiresMountsFor = [ "/var/lib/private/victoriametrics" ];

    homelab.publish.upstream.port = cfg.queryPort;

    # Their own metrics, for the Monitoring dashboards: ingestion, disk, slow queries.
    homelab.monitoring.metrics.scrape = {
      victoriametrics.port = cfg.metricsPort;
      victorialogs.port = cfg.logsPort;
    };

    # Only on the labs bridge, the router decides who reaches it.
    networking.firewall.allowedTCPPorts = [ cfg.queryPort config.homelab.monitoring.insertPort ];
    # Tunnel peers reach labs' ports too, syslog has no nginx in front: the router only.
    networking.firewall.extraInputRules = "ip saddr ${config.homelab.labs.gateway} udp dport 5514 accept";
  };
}
