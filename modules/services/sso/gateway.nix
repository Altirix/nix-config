{ config, lib, nodes, ... }:

# The front door to an SSO server (server.nix on `server`): serves it at https://<domain> over the tunnel, accepting
# only its own certificate, and signs browsers in for this host's `sso` sites (modules/services/web), each with a
# client of its own. Sites attach by setting `sso`, the server makes their clients from this host's config.
let
  cfg = config.homelab.sso.gateway;
  server = nodes.${cfg.server}.config;
  inherit (server.homelab.sso.server) domain;
  # Named after the server, out of the way of the host's own sites.
  site = "sso-${cfg.server}";
in
{
  options.homelab.sso.gateway = {
    enable = lib.mkEnableOption "the front door to an SSO server";
    server = lib.mkOption {
      type = lib.types.str;
      description = "The host that runs the SSO server.";
    };
    landing = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = if config.homelab.home.enable or false then "https://${config.homelab.home.domain}/" else null;
      defaultText = lib.literalMD "this host's start page (`homelab.home`) when it has one, else null";
      description = ''
        Where a browser goes once it is signed in, in place of Kanidm's own list of apps (`/ui/apps`). Its profile and
        the sign-ins of the sites are as before. null keeps the list.
      '';
    };
    look = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Kanidm's pages in the lab's pixel look (modules/services/look), in place of its own.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [{
      assertion = lib.elem config.networking.hostName server.homelab.sso.server.gateways;
      message = "sso: ${cfg.server}'s homelab.sso.server.gateways doesn't list ${config.networking.hostName}, its sites would get no clients";
    }];

    homelab.web.sites.${site} = {
      domains = [ domain ];
      https = true;
      from = [ cfg.server ];
    };

    homelab.look.sites = lib.optional cfg.look site;

    services.nginx.virtualHosts.${site} = {
      # The second is the switch for a plain background, which nginx writes into Kanidm's pages, so they must not come
      # compressed.
      extraConfig = builtins.readFile ./config/well-known.conf
        + lib.optionalString cfg.look "include ${config.homelab.look.package}/nginx/kanidm.conf;\n";
      locations."/".extraConfig = lib.mkIf cfg.look ''
        proxy_set_header Accept-Encoding "";
      '';
      # Kanidm sends a browser to its list of apps after signing in, and when it opens the sign-in page signed in. A
      # page load is redirected, a click in Kanidm's own pages (htmx) is told where to go.
      locations."= /ui/apps".extraConfig = lib.mkIf (cfg.landing != null) ''
        if ($http_hx_request) {
          add_header HX-Redirect ${cfg.landing} always;
          return 204;
        }
        return 302 ${cfg.landing};
      '';
      # The stylesheet Kanidm loads last, empty in its package and at a path fixed when it is built.
      locations."= /pkg/override.css" = lib.mkIf cfg.look {
        alias = "${config.homelab.look.package}/share/pixel-theme/kanidm.css";
        extraConfig = "expires 5m;";
      };
    };

    homelab.web.sso = {
      issuer = "https://${domain}/oauth2/openid/";
      inherit (server.homelab.sso.server) secretsFile;
      # The people whose Kanidm id is set, for the MCP logs.
      names = lib.mapAttrs' (name: p: lib.nameValuePair p.uuid name)
        (lib.filterAttrs (_: p: p.uuid != null) server.homelab.sso.server.people);
    };

    # oauth2-proxy reads the issuer through this host's own nginx, not out and back in.
    networking.hosts."127.0.0.1" = [ domain ];
  };
}
