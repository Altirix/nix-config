{ config, lib, nodes, ... }:

# homelab.web's options, default.nix has what they do.
let
  inherit (lib) mkOption types;
  inherit (import ./sites.nix { inherit config lib nodes; }) ssoClient ssoSites;

  site = types.submodule {
    options = {
      root = mkOption {
        type = types.nullOr types.str;
        default = null;
      };
      # Hosts whose homelab.publish this site serves: their locations, and their upstream, certificate and body
      # size for whatever the site doesn't set itself.
      from = mkOption {
        type = types.listOf types.str;
        default = [ ];
      };
      # e.g. http://10.100.0.20:8080
      upstream = mkOption {
        type = types.nullOr types.str;
        default = null;
      };
      # An https `upstream`'s own (self-signed) certificate, the only one accepted, issued for the site's first
      # domain. null doesn't check it.
      upstreamCertificate = mkOption {
        type = types.nullOr types.path;
        default = null;
      };
      # More path prefixes, each proxied to its own upstream with the prefix swapped for the upstream's path:
      # "/time/mcp" = "http://10.100.1.11:8106/mcp". Unbuffered with long timeouts so streams pass straight
      # through (uploads too), redirects to the upstream's path are pointed back under the prefix.
      locations = mkOption {
        type = types.attrsOf (types.strMatching "http://[^/]+/.*");
        default = { };
      };
      # Clients with a bearer token each, read from <site>-token-<client> in the host's secrets.yaml (hex: nginx
      # matches them case-insensitively). `locations` answer 401 without one, the upstream never sees it and the
      # access log names the client. Drop a client (and its secret) to revoke it, edit the secret to rotate it.
      tokens = mkOption {
        type = types.nullOr (types.listOf types.str);
        default = null;
      };
      # `locations` are an OAuth protected resource (MCP authorization): 401 without an access token from one of
      # `oauth`'s issuers, pointing at /.well-known/oauth-protected-resource/<path> (RFC 9728) for where to get
      # one. oauth2-proxy checks the token, the upstream never sees it and the access log names the user. Ready
      # for MCP to switch to from `tokens`, unused until then.
      oauth = mkOption {
        type = types.bool;
        default = false;
      };
      # Browser sign-in in front of the whole site (`/` and `locations`), for sites without their own login: no
      # session, the browser is sent to the issuer (`oauth.issuer`) and back. Who may sign in is the issuer's call.
      # Only the session cookie counts, bearer tokens don't. The access log names the user.
      # `true` or { title; groups; }: its own OIDC client at `homelab.web.sso.issuer` (ssoClients), named
      # <host>-<site>, signing in members of `groups`. The issuer lists it as `title` (the first domain).
      sso = mkOption {
        type = types.coercedTo types.bool (on: if on then { } else null) (types.nullOr (types.submodule {
          options = {
            title = mkOption {
              type = types.nullOr types.str;
              default = null;
            };
            groups = mkOption {
              type = types.listOf types.str;
              default = [ "web_users" ];
            };
          };
        }));
        default = null;
      };

      # Its MCP endpoints (`mcp`) go through agentgateway on loopback, which logs every call: the tool, its
      # arguments and result, and the client or user. To the logs VM over OTLP (homelab.logs.shipTo), a shorter line
      # without arguments and results to the journal. The rest of the site is proxied as before.
      audit = mkOption {
        type = types.bool;
        default = false;
      };
      # `locations` prefixes that are MCP endpoints (streamable HTTP), with what `from` hosts publish as such.
      mcp = mkOption {
        type = types.listOf types.str;
        default = [ ];
      };
      # MCP endpoints' tools agentgateway refuses and leaves out of the tool list, prefix -> tools, with what `from`
      # hosts publish (`audit` sites).
      mcpDeny = mkOption {
        type = types.attrsOf (types.listOf types.str);
        default = { };
      };

      # nginx's client_max_body_size for the site, e.g. "1g" for `locations` that take uploads.
      maxBodySize = mkOption {
        type = types.nullOr types.str;
        default = null;
      };

      # First is the server name, the rest aliases. Empty answers any name.
      domains = mkOption {
        type = types.listOf types.str;
        default = [ ];
      };
      # ACME certificate for `domains`, plain HTTP redirects to it.
      https = mkOption {
        type = types.bool;
        default = false;
      };

      # Only answer on this address (e.g. the tunnel), null answers on every address.
      address = mkOption {
        type = types.nullOr types.str;
        default = null;
      };
      # Answers requests no other site claims.
      default = mkOption {
        type = types.bool;
        default = false;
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
    };

    # Sign-in for `sso` sites, an oauth2-proxy each with its own client. Every instance seals its cookies with a key
    # of its own derived from oauth2-proxy-cookie-secret in the host's secrets.yaml (32 bytes).
    sso = {
      # A client's issuer without the client, e.g. Kanidm's https://auth.example.com/oauth2/openid/.
      issuer = mkOption { type = types.str; };
      # The clients' secrets, keyed by client (<host>-<site>), shared with the issuer, which sets them.
      secretsFile = mkOption { type = types.path; };
    };

    # The clients `sso` sites sign in with, client -> { title; groups; domain; }, for the issuer to provide.
    ssoClients = mkOption {
      readOnly = true;
      default = lib.mapAttrs' (name: s: lib.nameValuePair (ssoClient name) {
        title = if s.sso.title != null then s.sso.title else lib.head s.domains;
        inherit (s.sso) groups;
        domain = lib.head s.domains;
      }) ssoSites;
    };

    # The client whose access tokens open `oauth` sites. Who gets a token is the issuer's call.
    oauth = {
      # e.g. Kanidm's https://auth.example.com/oauth2/openid/<client>, also where `oauth` sites send clients
      # (RFC 9728) with the scopes they ask for.
      issuer = mkOption { type = types.str; };
      clientId = mkOption { type = types.str; };
      scopes = mkOption {
        type = types.listOf types.str;
        default = [ "openid" ];
      };
      # More clients whose bearer tokens count, issuer -> client id.
      extraIssuers = mkOption {
        type = types.attrsOf types.str;
        default = { };
      };
    };
  };
}
