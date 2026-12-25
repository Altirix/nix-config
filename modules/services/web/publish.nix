{ lib, ... }:

# What a host serves for a front door to put on the internet: a homelab.web site on the edge names this host in
# `from`, adds its labs address, the name, TLS and who may get in. Service modules fill it in (mcp, rea, logs,
# partdb, sso), the host only decides which of them to publish.
let
  inherit (lib) mkOption types;
  inherit (import ./limits.nix { inherit lib; }) limits;
in
{
  options.homelab.publish = {
    locations = mkOption {
      type = types.attrsOf (types.submodule {
        options = {
          port = mkOption {
            type = types.port;
            description = "Port on this host that the prefix goes to.";
          };
          path = mkOption {
            type = types.str;
            default = "/";
            description = "Path on this host that replaces the prefix.";
          };
          mcp = mkOption {
            type = types.bool;
            default = false;
            description = ''
              The location is an MCP endpoint (streamable HTTP). An audited site (homelab.web) puts it through
              agentgateway.
            '';
          };
          deny = mkOption {
            type = types.listOf types.str;
            default = [ ];
            description = ''
              Tools of the endpoint that agentgateway refuses and leaves out of the tool list (audited sites).
            '';
          };
          profile = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = "The `mcpAuth` profile of the front door's site that holds the location (homelab.web).";
          };
        } // limits;
      });
      default = { };
      description = ''
        Path prefixes to a port and path on this host, e.g. "/time/mcp" = { port = 8106; path = "/mcp"; }.
      '';
    };
    upstream = mkOption {
      type = types.nullOr (types.submodule {
        options = {
          port = mkOption {
            type = types.port;
            description = "Port on this host that serves the whole site.";
          };
          https = mkOption {
            type = types.bool;
            default = false;
            description = "The port serves https.";
          };
          certificate = mkOption {
            type = types.nullOr types.path;
            default = null;
            description = "Own certificate of the upstream when it serves https. null does not check it.";
          };
          inherit (limits) timeout;
        };
      });
      default = null;
      description = ''
        Or the whole site on one port, with its own certificate when it serves https. null publishes no whole site.
        The front door keeps idle connections to it for 30 seconds, so the server on the port must keep them longer.
      '';
    };
    proxies = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = ''
        Addresses of the front doors, as this host sees them. The services behind a front door take X-Forwarded-*
        and the name of the signed-in user from them (their `trustedProxies`, sso's `proxies`). The host type sets
        it (virtual.nix).
      '';
    };
    maxBodySize = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = ''
        The largest request body that the host takes, e.g. "1g" for uploads. null leaves it to the site.
      '';
    };
  };
}
