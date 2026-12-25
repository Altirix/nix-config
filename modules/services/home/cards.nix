{ lib, cfg, nodes }:

# The start page's cards about the lab (default.nix), as Homepage service entries. The numbers are MetricsQL on the
# collector's VictoriaMetrics, the alerts come from its Alertmanager. A count that finds nothing reads 0 only while its
# source reports (`orZero`): without data a block shows "-", never a false 0.
let
  inherit (cfg) metricsUrl dashboardsUrl;
  refreshInterval = 60000;

  orZero = query: source: "${query} or 0 * count(${source})";
  # `format` is Homepage's, null shows the number as it is.
  block = label: query: format: { inherit label query; } // lib.optionalAttrs (format != null) { inherit format; };
  percent = { type = "percent"; };
  # One card with up to four numbers, leading to the Grafana dashboard with the uid `board`. `highlight` colours a block by its value.
  numbers = title: { board, metrics, highlight ? { } }: {
    ${title} = {
      href = "${dashboardsUrl}d/${board}";
      widget = {
        type = "prometheusmetric";
        url = "${metricsUrl}/metrics";
        inherit refreshInterval metrics highlight;
      };
    };
  };
  # One card with a line for each series: its label `name`, then the value.
  list = title: { board, query, suffix }: {
    ${title} = {
      href = "${dashboardsUrl}d/${board}";
      widget = {
        type = "customapi";
        url = "${metricsUrl}/metrics/api/v1/query?query=${lib.escapeURL query}";
        inherit refreshInterval;
        display = "dynamic-list";
        mappings = {
          items = "data.result";
          name = "metric.name";
          label = "value.1";
          format = "number";
          inherit suffix;
        };
      };
    };
  };

  over = level: value: { inherit level value; when = "gte"; };
  # Red from 1 up, green at 0.
  none = { numeric = [ (over "danger" 1) { level = "good"; when = "eq"; value = 0; } ]; valueOnly = true; };
  full = warn: danger: { numeric = [ (over "danger" danger) (over "warn" warn) ]; valueOnly = true; };

  # As the Hosts dashboard counts them. A host that is off goes quiet, for a day it counts as silent.
  lastSeen = ''lag(up{job="node"}[1d])'';
  # The same filesystems as the DiskFull alert.
  used = ''1 - node_filesystem_avail_bytes{fstype!~"tmpfs|ramfs|squashfs|overlay|nsfs|fuse.*"} / node_filesystem_size_bytes'';
in
{
  now = [
    (numbers "Right now" {
      board = "homelab-hosts";
      metrics = [
        (block "Hosts up" "count(${lastSeen} <= 300)" null)
        (block "Silent" (orZero "count(${lastSeen} > 300)" lastSeen) null)
        (block "Sites down" (orZero ''count(probe_success{job="probe"} == 0)'' ''probe_success{job="probe"}'') null)
        (block "Failed" (orZero ''count(node_systemd_unit_state{state="failed"} == 1)'' ''node_systemd_unit_state{state="failed"}'') null)
      ];
      highlight = lib.genAttrs [ "Silent" "Sites down" "Failed" ] (_: none);
    })
    {
      # Alertmanager and not the ALERTS series: it has the summaries, and leaves out what is silenced.
      "Alerts" = {
        id = "alerts";
        href = "${dashboardsUrl}alertmanager/";
        widget = {
          type = "customapi";
          url = "${metricsUrl}/alertmanager/api/v2/alerts?active=true&silenced=false&inhibited=false&filter=${lib.escapeURL ''alertname!="Watchdog"''}";
          inherit refreshInterval;
          display = "dynamic-list";
          mappings = {
            name = "annotations.summary";
            label = "startsAt";
            format = "relativeDate";
            style = "narrow";
            limit = 6;
          };
        };
      };
    }
  ];

  machines = map
    (host: numbers host {
      board = "homelab-hosts?var-instance=${host}";
      metrics = [
        (block "CPU" ''100 * (1 - avg(rate(node_cpu_seconds_total{mode="idle",instance="${host}"}[5m])))'' percent)
        (block "Memory" ''100 * (1 - node_memory_MemAvailable_bytes{instance="${host}"} / node_memory_MemTotal_bytes)'' percent)
      ]
      ++ lib.optional (nodes.${host}.config.homelab.incus.metrics or false)
        (block "VMs" ''count(count by (project, name) (incus_memory_MemTotal_bytes{instance="${host}"}))'' null)
      ++ [ (block "Up" ''time() - node_boot_time_seconds{instance="${host}"}'' { type = "duration"; }) ];
      highlight = {
        CPU = full 80 95;
        Memory = full 85 95;
      };
    })
    cfg.machines;

  storage =
    # Not the health word: the lab leaves a HEALTH_WARN on purpose (its key types), so it would always be amber.
    lib.optional (nodes.${cfg.metricsFrom}.config.homelab.monitoring.collector.ceph or false)
      (numbers "Ceph" {
        board = "edtb0oxdq"; # Ceph's own Cluster dashboard
        metrics = [
          (block "Used" "100 * max(ceph_cluster_total_used_raw_bytes / ceph_cluster_total_bytes)" percent)
          (block "Raw free" "max(ceph_cluster_total_bytes - ceph_cluster_total_used_raw_bytes)" { type = "bytes"; })
          (block "OSDs down" (orZero "count(ceph_osd_up == 0)" "ceph_osd_up") null)
          (block "Bad PGs" "max(sum by (instance) (ceph_pg_total) - sum by (instance) (ceph_pg_clean))" null)
        ];
        highlight = {
          Used = full 70 85;
          "OSDs down" = none;
          "Bad PGs" = { numeric = [ (over "warn" 1) { level = "good"; when = "eq"; value = 0; } ]; valueOnly = true; };
        };
      })
    ++ [
      (list "Fullest disks" {
        board = "homelab-hosts";
        query = ''sort_desc(topk(5, label_join(topk by (instance) (1, 100 * (${used})), "name", " ", "instance", "mountpoint")))'';
        suffix = "%";
      })
      (list "Oldest backups" {
        board = "homelab-hosts";
        query = ''sort_desc(topk(5, label_join((time() - restic_last_success_timestamp_seconds{restic_job="offsite"}) / 3600, "name", "", "instance")))'';
        suffix = "h ago";
      })
    ];
}
