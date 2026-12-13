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
      tokens = mkOption {
        type = types.nullOr (types.either (types.listOf types.str) (types.attrsOf (types.listOf types.str)));
        default = null;
        example = { laptop = [ "docs" ]; agent = [ "web" "docs" ]; };
        description = ''
          Clients with a bearer token each, read from <site>-token-<client> in the secrets.yaml of the host. Tokens
          are hex, because nginx matches them case-insensitively. `locations` answer 401 without a token. The upstream
          never sees the token, and the access log names the client. Remove a client and its secret to revoke it.
          Edit the secret to rotate it. null checks no tokens.

          A list of clients gives each client every location. An attribute set gives each client the locations of
          its `profiles`, by name: other locations answer 403. On `audit` sites agentgateway also refuses them.
        '';
      };
      profiles = mkOption {
        type = types.attrsOf (types.listOf types.str);
        default = { };
        example = { web = [ "/fetch/mcp" "/playwright-*/mcp" ]; };
        description = ''
          Named groups of `locations` prefixes, for `tokens` clients. An item is a prefix, or a pattern where `*`
          matches any characters, `/` included. Each item must match a location.
        '';
      };
      oauth = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Make `locations` an OAuth protected resource (MCP authorization). Without an access token from one of the
          `oauth` issuers, they answer 401. The 401 points to /.well-known/oauth-protected-resource/<path> (RFC 9728),
          which tells where to get a token. oauth2-proxy checks the token. The upstream never sees it, and the access
          log names the user. It is ready for MCP to use instead of `tokens`, but not used yet.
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

    oauth = {
      issuer = mkOption {
        type = types.str;
        description = ''
          Issuer of the `oauth` client, e.g. Kanidm's https://auth.example.com/oauth2/openid/<client>. `oauth` sites
          also send clients there (RFC 9728), with the scopes to ask for.
        '';
      };
      clientId = mkOption {
        type = types.str;
        description = "The client whose access tokens open `oauth` sites. The issuer decides who gets a token.";
      };
      scopes = mkOption {
        type = types.listOf types.str;
        default = [ "openid" ];
        description = "Scopes that `oauth` sites tell clients to ask for.";
      };
      extraIssuers = mkOption {
        type = types.attrsOf types.str;
        default = { };
        description = "More clients whose bearer tokens count, issuer to client id.";
      };
    };
  };
}
