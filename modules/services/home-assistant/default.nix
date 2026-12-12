{ config, lib, pkgs, ... }:

# Home Assistant, published (homelab.publish) for a front door with sign-in (ha.peacocks.me), then Home
# Assistant's own login. Octopus Energy's integration compares what the meter's half-hourly readings would have
# cost on other tariffs. Setting it up, the router rule: README.md.
let
  cfg = config.homelab.home-assistant;
  port = 8123;
  # What the UI editors save, included so they load.
  uiFiles = [ "automations" "scenes" "scripts" ];
in
{
  imports = [ ../web/publish.nix ../backup ];

  options.homelab.home-assistant = {
    enable = lib.mkEnableOption "Home Assistant";
    url = lib.mkOption {
      type = lib.types.str;
      description = ''
        Address where people reach Home Assistant. It uses this for links and callbacks built without a request.
      '';
    };
    trustedProxies = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = config.homelab.publish.proxies;
      description = ''
        Addresses of the front door. Home Assistant believes X-Forwarded-For only from these. It refuses other senders
        of that header.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    services.home-assistant = {
      enable = true;
      customComponents = [ pkgs.home-assistant-custom-components.octopus_energy ];
      # Integrations (Octopus Energy's API key and tariffs among them) are added in the UI, kept in its .storage.
      config = {
        default_config = { };
        homeassistant.external_url = cfg.url;
        # Home Assistant keeps these in its own storage from 2026.8: it reads them from here once, on its first
        # start (an upgrade or a new install), then only the UI changes them (Settings > System > Network) and it
        # shows a repair notice for the YAML. Kept so that first start has the front door's addresses.
        http = {
          server_port = port;
          use_x_forwarded_for = true;
          trusted_proxies = cfg.trustedProxies;
        };
        "automation ui" = "!include automations.yaml";
        "scene ui" = "!include scenes.yaml";
        "script ui" = "!include scripts.yaml";
      };
    };

    # The includes fail to load while their files are missing.
    systemd.tmpfiles.rules = map (f: "f ${config.services.home-assistant.configDir}/${f}.yaml 0644 hass hass") uiFiles;

    homelab.publish.upstream.port = port;

    # Its directory: .storage (integrations, their keys and tokens, users, devices) and the UI's YAML. The recorder's
    # history is copied first, the live database is left out.
    homelab.backup = {
      paths = [ config.services.home-assistant.configDir ];
      sqlite = [ "${config.services.home-assistant.configDir}/home-assistant_v2.db" ];
    };

    # Only on the labs bridge.
    networking.firewall.allowedTCPPorts = [ port ];
  };
}
