{ config, lib, nodes, ... }:

# homelab.web's options, default.nix has what they do.
let
  inherit (lib) mkOption types;
  inherit (import ./sites.nix { inherit config lib nodes; }) ssoClient ssoSites sites;
  inherit (import ./limits.nix { inherit lib; }) limits;
  web = config.homelab.web;
  outer = config;
  # Another host's config: a system of the flake (nixosConfigurations), or a node of a VM test.
  nodeConfig = n: if nodes.${n} ? extendModules then nodes.${n}.config else nodes.${n};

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
        type = types.nullOr (types.submodule ({ config, ... }: {
          options = {
            issuer = mkOption {
              type = types.str;
              default = "${web.sso.issuer}${config.audience}";
              defaultText = lib.literalExpression ''"''${config.homelab.web.sso.issuer}''${audience}"'';
              example = "https://auth.example.com/oauth2/openid/mcp";
              description = "The OAuth issuer whose access tokens open the site. Clients are sent there (RFC 9728).";
            };
            audience = mkOption {
              type = types.str;
              default = "mcp";
              description = "The `aud` a token must have: the issuer's client id.";
            };
            jwks = mkOption {
              type = types.str;
              default = "${config.issuer}/public_key.jwk";
              defaultText = lib.literalExpression ''"''${issuer}/public_key.jwk"'';
              description = "Where agentgateway gets the issuer's signing keys: a URL, or a path to a file. The default is Kanidm's.";
            };
            scope = mkOption {
              type = types.strMatching "[a-z0-9_:]+";
              default = "sb";
              description = ''
                The OAuth scope that a token must hold, Switchboard's `portal.identity.scope`. The issuer grants it to
                `group`. Which profiles and projects a user opens is set on the hub's Scopes page, not here.
              '';
            };
            group = mkOption {
              type = types.str;
              default = "mcp_users";
              description = "The issuer's group whose members get `scope`.";
            };
            profiles = mkOption {
              type = types.attrsOf (types.submodule ({ name, ... }: {
                options = {
                  description = mkOption {
                    type = types.str;
                    default = name;
                    description = "What the profile's servers do, for Switchboard's Scopes page.";
                  };
                  paths = mkOption {
                    type = types.listOf types.str;
                    default = [ ];
                    example = [ "/searxng/mcp" "/browser-*/mcp" ];
                    description = ''
                      `locations` prefixes of the profile. An item is a prefix, or a pattern where `*` matches any
                      characters, `/` included. Each item must match a location. The locations that `from` hosts
                      publish in the profile are added (`homelab.mcp.servers.<name>.profile`).
                    '';
                  };
                  combined = mkOption {
                    type = types.bool;
                    default = true;
                    description = ''
                      Also serve the profile's MCP endpoints as one, at /<profile>/mcp, with each tool's name after its
                      endpoint's (`searxng_search`). A profile whose locations are not all MCP endpoints sets false.
                    '';
                  };
                  web = mkOption {
                    type = types.bool;
                    default = false;
                    description = "Its tools read untrusted content from the web. Switchboard keeps it from `data`.";
                  };
                  data = mkOption {
                    type = types.bool;
                    default = false;
                    description = "Its tools reach the owner's private data. Switchboard keeps it from `web`.";
                  };
                };
              }));
              default = { };
              description = "Named sets of `locations`. A Switchboard scope opens the profiles that the owner ticks.";
            };
            hub = mkOption {
              type = types.submodule ({ config, ... }:
                let gw = (nodeConfig config.host).homelab.switchboard.gateway; in {
                  options = {
                    host = mkOption {
                      type = types.nullOr types.str;
                      default = null;
                      example = "mcp-sandbox";
                      description = ''
                        The host of the Switchboard gateway (modules/services/switchboard). It gives `check`, `prefix`
                        and `identityFile` (secrets/switchboard-identity.yaml), and the hub takes its `mcpBase` and
                        profiles from this site. null: set the three.
                      '';
                    };
                    check = mkOption {
                      type = types.str;
                      default = "http://${(nodeConfig config.host).homelab.labs.address}:${toString gw.portalPort}/_scope/check";
                      defaultText = lib.literalMD "the portal of `host`";
                      example = "http://192.0.2.12:8402/_scope/check";
                      description = "Switchboard's scope check, on the hub's portal listener.";
                    };
                    prefix = mkOption {
                      type = types.strMatching "/[a-z0-9-]+/";
                      default = if config.host == null then "/sb/" else "${gw.prefix}/";
                      defaultText = lib.literalMD "the `prefix` of `host`'s gateway, else /sb/";
                      description = ''
                        The `locations` prefix of Switchboard's projects, the path of the hub's `portal.mcpBase`. The
                        check sees the same path as the client, and the gateway gets the scope and the user.
                      '';
                    };
                    identityFile = mkOption {
                      type = types.str;
                      default = outer.sops.secrets.switchboard-identity.path;
                      defaultText = lib.literalMD "secrets/switchboard-identity.yaml, with `host`";
                      example = "/run/secrets/switchboard-identity";
                      description = ''
                        The secret of the hub's `portal.identity.tokenFile`, outside the Nix store. agentgateway sends it
                        with a verified token's user, so the hub reads the user.
                      '';
                    };
                  };
                });
              description = "The Switchboard hub that decides each request (0.8).";
            };
          };
        }));
        default = null;
        description = ''
          Who may use an `audit` site's `locations`. Every request goes to the Switchboard hub's check (`hub`), which
          opens a path when a scope of the caller holds it: a project, or a profile. A caller brings an access token from
          `issuer` with `scope` (agentgateway verifies it and sends the user), or a Switchboard scope key
          (`Bearer sbk_...`, which agentgateway sends on). Without either it answers 401, pointing to
          /.well-known/oauth-protected-resource/<path> (RFC 9728). A path that no scope of the caller opens gets 403.
          The upstream never sees the token or the key. null checks nothing.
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
      names = mkOption {
        type = types.attrsOf (types.strMatching "[a-z][a-z0-9_.-]*");
        default = { };
        example = { "00000000-0000-4000-8000-000000000001" = "alice"; };
        description = ''
          A token's `sub` to the person's name, for the `mcpAuth` sites' X-MCP-Client: the name the logs, the metrics
          and the upstream see. A `sub` not here is shown as it is. The hub's check still gets the `sub`.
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

    switchboardProfiles = mkOption {
      readOnly = true;
      default = lib.foldl'
        (all: s: all // lib.mapAttrs
          (n: p: {
            inherit (p) description web data;
            # The combined endpoint too, which opens like the profile's own.
            paths = p.paths ++ lib.optional p.combined "/${n}/mcp";
          })
          s.mcpAuth.profiles)
        { }
        (lib.filter (s: s.mcpAuth != null) (lib.attrValues sites));
      description = ''
        The profiles that Switchboard scopes may open, for Switchboard's `gateway.profiles` on the hub:
        name to { description; paths; web; data; }.
      '';
    };

    mcpScopes = mkOption {
      readOnly = true;
      default = lib.foldl'
        (all: s: all // { ${s.mcpAuth.audience} = { inherit (s.mcpAuth) scope group; }; })
        { }
        (lib.filter (s: s.mcpAuth != null) (lib.attrValues config.homelab.web.sites));
      description = ''
        The scope that `mcpAuth` sites need, client (`audience`) to { scope; group; }. The issuer reads them to grant
        the scope to the group.
      '';
    };
  };
}
