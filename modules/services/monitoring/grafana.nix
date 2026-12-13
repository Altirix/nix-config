{ config, lib, pkgs, ... }:

# Grafana on the collector, at `/` of the query port: dashboards and Explore for VictoriaMetrics and VictoriaLogs, and
# vmalert's alerts (alerts.nix). Its users are the front door's: the front door signs people in and names them in
# X-Forwarded-User, nginx passes that name on only from `proxies` (userMap), and Grafana makes the user at the first
# visit. Grafana has no login form and no admin user of its own. Datasources and dashboards are provisioned from here.
let
  cfg = config.homelab.monitoring.grafana;
  collector = config.homelab.monitoring.collector;
  inherit (lib) mkOption types;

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
      declarativePlugins = [ pkgs.grafanaPlugins.victoriametrics-logs-datasource ];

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
          options.path = ./config/dashboards;
        }];
      };
    };

    systemd.services.grafana.serviceConfig.ExecStartPre = lib.mkAfter [ (lib.getExe secretKeyScript) ];
  };
}
