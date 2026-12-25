{ config, lib, pkgs, ... }:

# Grafana on the collector, at `/` of the query port: dashboards and Explore for VictoriaMetrics and VictoriaLogs, and
# vmalert's alerts (alerts.nix). Its users are the front door's: the front door signs people in and names them in
# X-Forwarded-User, nginx passes that name on only from `proxies` (userMap), and Grafana makes the user at the first
# visit. Grafana has no login form and no admin user of its own. Datasources and dashboards are provisioned from here.
let
  cfg = config.homelab.monitoring.grafana;
  collector = config.homelab.monitoring.collector;
  inherit (lib) mkOption types;

  # rfmoz/grafana-dashboards, the dashboard grafana.com has as 1860. A new revision: change rev and hash.
  nodeExporterFull = pkgs.fetchFromGitHub {
    owner = "rfmoz";
    repo = "grafana-dashboards";
    rev = "379822b9c49a10a3d42c3eec5ed8e6b24271c7bc";
    hash = "sha256-FV7NiNXiPBMBGh/ptqxgOP6v1ADxArb2T6R2GaMOnZg=";
  };
  # The ones for what this lab runs: a cluster with RBD, no CephFS, RGW or NVMe-oF.
  cephDashboards = [
    "ceph-cluster"
    "ceph-cluster-advanced"
    "osds-overview"
    "osd-device-details"
    "pool-overview"
    "pool-detail"
    "rbd-overview"
    "rbd-details"
    "hosts-overview"
    "host-details"
  ];
  # A dashboard made for import from a project's source: its Prometheus input becomes VictoriaMetrics, and `filter`
  # (jq) drops what doesn't apply here.
  imported = src: dest: filter: ''
    sed 's/''${DS_PROMETHEUS}/victoriametrics/g' ${src} | jq 'del(.__inputs, .__requires)${filter}' > ${dest}
  '';
  victoriametricsDashboards = "${pkgs.victoriametrics.src}/dashboards";
  # Their `job` choice looks for upstream's version strings (victoria-metrics-..., vmagent-...). nixpkgs builds them
  # with the bare version (1.157.0), so no job is found and every panel stays empty. This names our job in its place.
  jobIs = job: ''
    (.templating.list[] | select(.name == "job")) |= (
      (.query.query, .definition) |= sub("version=~\"[^\"]*\""; "job=\"${job}\""))'';
  stackDashboard = src: name: job: imported src "$out/Monitoring/${name}.json" " | ${jobIs job}";

  # A directory per Grafana folder.
  dashboards = pkgs.runCommand "grafana-dashboards" { nativeBuildInputs = [ pkgs.jq ]; } (''
    mkdir -p $out/Homelab $out/Monitoring
    cp ${./config/dashboards}/*.json $out/Homelab/
    cp ${nodeExporterFull}/prometheus/node-exporter-full.json $out/Homelab/
    # postgres_exporter's own, from the source of the exporter the hosts run (postgres.nix).
    cp ${pkgs.prometheus-postgres-exporter.src}/postgres_mixin/dashboards/postgres-overview.json $out/Homelab/
    # nvidia_gpu_exporter's own, from the source of the exporter the vGPU host runs (services/vgpu).
    cp ${pkgs.prometheus-nvidia-gpu-exporter.src}/docs/grafana/dashboard.json $out/Homelab/nvidia-gpu.json
    # Incus's own, made for import: its Prometheus source becomes VictoriaMetrics, its Loki log panels go (the
    # hypervisors' journals are in VictoriaLogs).
    ${imported "${pkgs.incus.src}/grafana/incus.json" "$out/Homelab/incus.json"
      '' | .panels |= map(select(.type != "logs" and .title != "Loki logs"))''}
    # The monitoring stack's own, from the source of what runs: the collector, vmalert, every host's vmagent, ntfy.
    ${stackDashboard "${victoriametricsDashboards}/victoriametrics.json" "victoriametrics" "victoriametrics"}
    ${stackDashboard "${victoriametricsDashboards}/vmagent.json" "vmagent" "vmagent"}
    ${stackDashboard "${victoriametricsDashboards}/vmalert.json" "vmalert" "vmalert"}
    ${stackDashboard "${pkgs.victorialogs.src}/dashboards/victorialogs.json" "victorialogs" "victorialogs"}
    ${imported "${pkgs.ntfy-sh.src}/examples/grafana-dashboard/ntfy-grafana.json" "$out/Monitoring/ntfy.json" ""}
  '' + lib.optionalString collector.ceph ''
    mkdir -p $out/Ceph
    ${lib.concatMapStrings (d: ''
      cp ${pkgs.ceph.src}/monitoring/ceph-mixin/dashboards_out/${d}.json $out/Ceph/
    '') cephDashboards}
  '');

  # Made once on the host (scripts/grafana-secret-key.sh), it never leaves it.
  secretKey = "${config.services.grafana.dataDir}/secret-key";
  secretKeyScript = pkgs.writeShellApplication {
    name = "grafana-secret-key";
    runtimeInputs = [ pkgs.coreutils ];
    runtimeEnv.KEY_FILE = secretKey;
    text = builtins.readFile ./scripts/grafana-secret-key.sh;
  };
in
{
  options.homelab.monitoring.grafana = {
    url = mkOption {
      type = types.str;
      example = "https://monitoring.example.com/";
      description = "Address where people reach Grafana. It uses this for links and redirects.";
    };

    role = mkOption {
      type = types.enum [ "Viewer" "Editor" "Admin" ];
      default = "Editor";
      description = ''
        Role in Grafana of every user that the front door signs in. Editor can use Explore and save dashboards.
        Provisioned dashboards and datasources stay as this repository has them.
      '';
    };

    proxies = mkOption {
      type = types.listOf types.str;
      default = config.homelab.publish.proxies;
      defaultText = lib.literalExpression "config.homelab.publish.proxies";
      description = ''
        Addresses of the front doors. Only their X-Forwarded-User names a user. A request from any other address gets
        no user, and Grafana shows nothing.
      '';
    };

    userMap = mkOption {
      type = types.lines;
      readOnly = true;
      default = ''
        map $remote_addr $grafana_user {
            default "";
        ${lib.concatMapStrings (p: "    \"${p}\" $http_x_forwarded_user;\n") cfg.proxies}}
      '';
      description = "nginx map from the client address to the Grafana user (collector.nix, grafana-location.conf).";
    };
  };

  config = lib.mkIf collector.enable {
    services.grafana = {
      enable = true;
      # A plugin list replaces what Grafana installs itself. From Grafana 13
      # the Prometheus datasource is a plugin, and VictoriaMetrics uses it.
      declarativePlugins = with pkgs.grafanaPlugins; [
        prometheus
        victoriametrics-logs-datasource
      ];

      settings = {
        server = {
          http_addr = "127.0.0.1";
          http_port = 3000;
          root_url = cfg.url;
        };

        security = {
          secret_key = "$__file{${secretKey}}";
          disable_initial_admin_creation = true;
          cookie_secure = true;
        };

        # nginx sets X-WEBAUTH-USER from the front door's X-Forwarded-User (grafana-location.conf), only on loopback.
        "auth.proxy" = {
          enabled = true;
          header_name = "X-WEBAUTH-USER";
          header_property = "username";
          auto_sign_up = true;
          whitelist = "127.0.0.1";
        };
        auth = {
          disable_login_form = true;
          disable_signout_menu = true;
        };
        "auth.basic".enabled = false;
        users = {
          allow_sign_up = false;
          auto_assign_org_role = cfg.role;
        };

        # The collector has no way out, these only fill the journal with failed requests.
        analytics = {
          reporting_enabled = false;
          check_for_updates = false;
          check_for_plugin_updates = false;
          feedback_links_enabled = false;
        };
        news.news_feed_enabled = false;
        plugins.preinstall_disabled = true;
      };

      provision = {
        enable = true;
        datasources.settings.datasources = [
          {
            name = "VictoriaMetrics";
            uid = "victoriametrics";
            type = "prometheus";
            access = "proxy";
            url = "http://127.0.0.1:${toString collector.metricsPort}";
            isDefault = true;
            jsonData = {
              httpMethod = "POST";
              # $__rate_interval spans at least one scrape.
              timeInterval = config.homelab.monitoring.metrics.interval;
            };
          }
          {
            name = "VictoriaLogs";
            uid = "victorialogs";
            type = "victoriametrics-logs-datasource";
            access = "proxy";
            url = "http://127.0.0.1:${toString collector.logsPort}";
          }
        ];
        dashboards.settings.providers = [{
          name = "homelab";
          # Changes made in Grafana are not saved over the files.
          allowUiUpdates = false;
          options = {
            path = dashboards;
            foldersFromFilesStructure = true;
          };
        }];
      };
    };

    systemd.services.grafana.serviceConfig.ExecStartPre = lib.mkAfter [ (lib.getExe secretKeyScript) ];
  };
}
