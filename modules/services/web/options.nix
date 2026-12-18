{ config, lib, nodes, ... }:

# homelab.web's options, default.nix has what they do.
let
  inherit (lib) mkOption types;
  inherit (import ./sites.nix { inherit config lib nodes; }) ssoClient ssoSites;
  inherit (import ./limits.nix { inherit lib; }) limits;

  site = types.submodule {
    options = {
      root = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Directory to serve files from. nix does not manage its files. null serves no files.";
      };
      from = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = ''
          Hosts whose `homelab.publish` this site serves. The site gets their locations. It also gets their upstream,
          certificate and body size where it does not set its own.
        '';
      };
      upstream = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "URL to proxy `/` to, e.g. http://10.100.0.20:8080. null does not proxy `/`.";
      };
      upstreamCertificate = mkOption {
        type = types.nullOr types.path;
        default = null;
        description = ''
          The own (self-signed) certificate of an https `upstream`, issued for the first domain of the site. It is the
          only certificate accepted. null does not check the certificate.
        '';
      };
      locations = mkOption {
        type = types.attrsOf (types.strMatching "http://[^/]+/.*");
        default = { };
        description = ''
          More path prefixes, each proxied to its own upstream. The prefix is replaced by the path of the upstream,
          e.g. "/time/mcp" = "http://10.100.1.11:8106/mcp". They are not buffered and have long timeouts, so streams
          and uploads pass straight through. Redirects to the path of the upstream go back under the prefix.
        '';
      };
      mcpAuth = mkOption {
        type = types.nullOr (types.submodule {
          options = {
            issuer = mkOption {
              type = types.str;
              example = "https://auth.example.com/oauth2/openid/mcp";
              description = "The OAuth issuer whose access tokens open the site. Clients are sent there (RFC 9728).";
            };
            audience = mkOption {
              type = types.str;
              example = "mcp";
              description = "The `aud` a token must have: the issuer's client id.";
            };
            jwks = mkOption {
              type = types.str;
              example = "https://auth.example.com/oauth2/openid/mcp/public_key.jwk";
              description = "Where agentgateway gets the issuer's signing keys: a URL, or a path to a file.";
            };
            profiles = mkOption {
              type = types.attrsOf (types.submodule {
                options = {
                  scope = mkOption {
                    type = types.strMatching "[a-z0-9_]+:[a-z0-9_]+";
                    example = "mcp:web";
                    description = "The OAuth scope that opens the profile. The issuer grants it to a group.";
                  };
                  paths = mkOption {
                    type = types.listOf types.str;
                    example = [ "/fetch/mcp" "/browser-*/mcp" ];
                    description = ''
                      `locations` prefixes of the profile. An item is a prefix, or a pattern where `*` matches any
                      characters, `/` included. Each item must match a location.
                    '';
                  };
                  combined = mkOption {
                    type = types.bool;
                    default = true;
                    description = ''
                      Also serve the profile's MCP endpoints as one, at /<profile>/mcp, with each tool's name after its
                      endpoint's (`fetch_fetch`). A profile whose locations are not all MCP endpoints sets false.
                    '';
                  };
                };
              });
              default = { };
              description = "Named sets of `locations`, each opened by its own scope.";
            };
            keys = mkOption {
              type = types.attrsOf (types.listOf types.str);
              default = { };
              example = { cloud = [ "web" "docs" ]; };
              description = ''
                Clients with a static key instead of a token, client to profiles. The key is <site>-token-<client> in
                the secrets.yaml of the host, 64 hex. Only its SHA-256 reaches agentgateway, at start. For clients
                that cannot sign in (agents in the cloud). Remove a client and its secret to revoke it.
              '';
            };
          };
        });
        default = null;
        description = ''
          OAuth for an `audit` site's `locations` (MCP authorization), checked by agentgateway. A request needs an
          access token from `issuer` with the scope of a profile that holds the location, or a key from `keys`.
          Without one it answers 401, pointing to /.well-known/oauth-protected-resource/<path> (RFC 9728). With the
          wrong scope it answers 403. The upstream never sees the token. agentgateway names the user (the token's
          `sub`) or the key's client to the upstream in X-MCP-Client, and in its log. null checks nothing.
        '';
      };
      sso = mkOption {
        type = types.coercedTo types.bool (on: if on then { } else null) (types.nullOr (types.submodule {
          options = {
            title = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Name that the issuer shows for the client. null uses the first domain of the site.";
            };
            groups = mkOption {
              type = types.listOf types.str;
              default = [ "web_users" ];
              description = "Groups whose members may sign in.";
            };
          };
        }));
        default = null;
        description = ''
          Browser sign-in in front of the whole site (`/` and `locations`), for sites without their own login. Without
          a session, the browser goes to the issuer and back. The issuer decides who may sign in. Only the session
          cookie counts, bearer tokens do not. The access log names the user. Set `true` or { title; groups; }. The
          site gets its own OIDC client <host>-<site> at `homelab.web.sso.issuer` (`ssoClients`). null turns it off.
        '';
      };

      audit = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Send the MCP endpoints (`mcp`) through agentgateway on loopback, which logs every call. The log has the tool,
          its arguments and result, and the client or user. It goes to the monitoring VM over OTLP (homelab.monitoring.shipTo).
          The journal gets a shorter line without arguments and results. The rest of the site is proxied as before.
        '';
      };
      mcp = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = ''
          `locations` prefixes that are MCP endpoints (streamable HTTP). The MCP prefixes that `from` hosts publish
          are added.
        '';
      };
      mcpDeny = mkOption {
        type = types.attrsOf (types.listOf types.str);
        default = { };
        description = ''
          Tools that agentgateway refuses and leaves out of the tool list, MCP prefix to tools (`audit` sites). What
          `from` hosts publish is added.
        '';
      };

      limits = mkOption {
        type = types.attrsOf (types.submodule { options = limits; });
        default = { };
        example = { "/fetch/mcp".timeout = "1m"; };
        description = ''
          Limits of single `locations`, prefix to { timeout; maxBodySize; requestsPerMinute; }. They take the place
          of what the `from` hosts publish for the prefix.
        '';
      };

      maxBodySize = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = ''
          nginx client_max_body_size for the site, e.g. "1g" for `locations` that take uploads. null uses the value
          that the `from` hosts publish, if any.
        '';
      };

      domains = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Names of the site. The first is the server name, the rest are aliases. Empty answers any name.";
      };
      https = mkOption {
        type = types.bool;
        default = false;
        description = "Get an ACME certificate for `domains`. Plain HTTP redirects to HTTPS.";
      };

      address = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Only answer on this address, e.g. the tunnel. null answers on every address.";
      };
      default = mkOption {
        type = types.bool;
        default = false;
        description = "Answer requests that no other site claims.";
      };
    };
  };
in
{
  options.homelab.web = {
    enable = lib.mkEnableOption "nginx sites";

    sites = mkOption {
      type = types.attrsOf site;
      default = { };
      description = "The nginx sites, by name.";
    };

    # Sign-in for `sso` sites, an oauth2-proxy each with its own client. Every instance seals its cookies with a key
    # of its own derived from oauth2-proxy-cookie-secret in the host's secrets.yaml (32 bytes).
    sso = {
      issuer = mkOption {
        type = types.str;
        description = ''
          Issuer of the `sso` clients without the client part, e.g. Kanidm's https://auth.example.com/oauth2/openid/.
        '';
      };
      secretsFile = mkOption {
        type = types.path;
        description = ''
          File with the secrets of the clients, keyed by client (<host>-<site>). It is shared with the issuer, which
          sets the secrets.
        '';
      };
    };

    ssoClients = mkOption {
      readOnly = true;
      default = lib.mapAttrs'
        (name: s: lib.nameValuePair (ssoClient name) {
          title = if s.sso.title != null then s.sso.title else lib.head s.domains;
          inherit (s.sso) groups;
          domain = lib.head s.domains;
        })
        ssoSites;
      description = ''
        The clients that `sso` sites sign in with, client to { title; groups; domain; }. The issuer reads them to
        provide the clients.
      '';
    };

    mcpScopes = mkOption {
      readOnly = true;
      default = lib.foldl'
        (all: s: lib.recursiveUpdate all {
          ${s.mcpAuth.audience} = lib.mapAttrs (_: p: p.scope) s.mcpAuth.profiles;
        })
        { }
        (lib.filter (s: s.mcpAuth != null) (lib.attrValues config.homelab.web.sites));
      description = ''
        The scopes that `mcpAuth` sites need, client (`audience`) to profile to scope. The issuer reads them to grant
        each scope to the profile's group.
      '';
    };
  };
}
