{ config, lib, nodes, ... }:

# nginx sites, each either serves files from `root` or proxies to an `upstream` (usually across the tunnel),
# with neither `/` is a 404 and only `locations` answer. A site can instead take what other hosts publish (`from`,
# publish.nix), the way a forward names its peer: they say what they serve, the site says where and who gets in.
# Files in `root` aren't managed by nix, they're copied in (rsync as admin).
let
  cfg = config.homelab.web;

  # http://10.100.1.11:8106/mcp -> { server = "10.100.1.11:8106"; path = "/mcp"; }, for upstream blocks with keepalive.
  parse = url:
    let m = builtins.match "http://([^/]+)(/.*)" url;
    in { server = lib.elemAt m 0; path = lib.elemAt m 1; };
  upstreamName = name: prefix: "${name}${lib.replaceStrings [ "/" "." ] [ "_" "_" ] (lib.removeSuffix "/" prefix)}";

  # The journal, as SYSLOG_IDENTIFIER=nginx_access, in the format of config/access-log.conf.
  accessLog = "syslog:server=unix:/dev/log,tag=nginx_access,nohostname";

  # nginx variable holding the client a site's token belongs to, and whether its profiles reach the location.
  clientVar = name: "web_client_${lib.replaceStrings [ "-" ] [ "_" ] name}";
  scopeVar = name: "web_scope_${lib.replaceStrings [ "-" ] [ "_" ] name}";

  # config/<file> with @name@ placeholders filled in.
  snippet = file: vars: builtins.replaceStrings (map (n: "@${n}@") (lib.attrNames vars)) (lib.attrValues vars)
    (builtins.readFile ./config/${file});

  ssoCheck = s: lib.optionalString (s.sso != null) (builtins.readFile ./config/sso-check.conf);

  # What every proxied location carries in place of nixpkgs' recommended headers (the http-level rest of
  # recommendedProxySettings, HTTP/1.1 to upstreams and timeouts, still applies).
  proxied = {
    recommendedProxySettings = false;
    extraConfig = builtins.readFile ./config/proxy-headers.conf;
  };

  inherit (import ./sites.nix { inherit config lib nodes; })
    sites fromProblems tokenSites tokenSecret tokenClients tokenProblems scoped reaching https oauth ssoSites tokens
    proxies proxyAddress;

  logsUser = oauth || ssoSites != { } || tokens;
in
{
  imports = [ ./options.nix ./oauth2-proxy.nix ./agentgateway.nix ./probe.nix ];

  config = lib.mkIf cfg.enable {
    assertions = lib.mapAttrsToList
      (name: s: {
        assertion = (s.root == null || s.upstream == null) && (s.https -> s.domains != [ ] && s.address == null)
          && (s.oauth || s.sso != null -> s.https) && lib.count lib.id [ s.oauth (s.sso != null) (s.tokens != null) ] <= 1
          && (s.upstreamCertificate != null -> s.upstream != null && lib.hasPrefix "https://" s.upstream && s.domains != [ ]);
        message = "web: site ${name} has both root and upstream, https without domains on every address, oauth or sso without https, more than one of tokens/oauth/sso, or upstreamCertificate without an https upstream and domains";
      })
      sites ++ [{
      assertion = lib.allUnique proxies;
      message = "web: an sso site named oauth clashes with the oauth sites' oauth2-proxy";
    }] ++ lib.mapAttrsToList
      (name: s: {
        assertion = fromProblems name s == [ ];
        message = lib.concatStringsSep "\n" (fromProblems name s);
      })
      cfg.sites ++ lib.mapAttrsToList
      (name: s: {
        assertion = tokenProblems name s == [ ];
        message = lib.concatStringsSep "\n" (tokenProblems name s);
      })
      tokenSites;

    # No account email: Let's Encrypt no longer sends expiry mail, and it would end up in the nix store.
    security.acme.acceptTerms = lib.mkIf https true;

    services.nginx = {
      enable = true;
      recommendedOptimisation = true;
      recommendedGzipSettings = true;
      recommendedTlsSettings = true;
      recommendedProxySettings = true;

      virtualHosts = lib.mapAttrs
        (name: s: {
          inherit (s) root default;
          serverName = if s.domains == [ ] then "_" else lib.head s.domains;
          serverAliases = lib.drop 1 s.domains;
          listen = lib.optional (s.address != null) {
            addr = s.address;
            port = 80;
          };
          enableACME = s.https;
          forceSSL = s.https;
          locations = {
            "/" =
              if s.upstream != null then proxied // {
                proxyPass = s.upstream;
                proxyWebsockets = true;
                # Uploads stream through to the upstream as they arrive, instead of landing here whole first.
                extraConfig = proxied.extraConfig + "proxy_request_buffering off;\n" + ssoCheck s
                  + lib.optionalString (s.upstreamCertificate != null)
                  (snippet "upstream-tls.conf" { certificate = "${s.upstreamCertificate}"; domain = lib.head s.domains; });
              } else if s.root != null then {
                tryFiles = "$uri $uri/ =404";
                extraConfig = ssoCheck s;
              } else {
                return = "404";
              };
          } // lib.mapAttrs
            (prefix: url:
              let gateway = s.audit && lib.elem prefix s.mcp; in proxied // {
                # Through agentgateway the path stays as it is, it knows the upstream's.
                proxyPass = if gateway then "http://agentgateway" else "http://${upstreamName name prefix}${(parse url).path}";
                extraConfig = proxied.extraConfig + ssoCheck s
                  + lib.optionalString (s.tokens != null) (snippet "token-check.conf" { client = clientVar name; })
                  + lib.optionalString (scoped s) (snippet "token-scope.conf" { inherit prefix; scope = scopeVar name; })
                  + lib.optionalString s.oauth (snippet "oauth-check.conf" { inherit prefix; })
                  + snippet "proxy-location.conf" {
                  inherit prefix;
                  path = if gateway then prefix else (parse url).path;
                  inherit (s.limits.${prefix}) timeout;
                }
                  + lib.optionalString (s.limits.${prefix}.maxBodySize != null)
                  "client_max_body_size ${s.limits.${prefix}.maxBodySize};\n"
                  # Sites without tokens, oauth or sso have no $web_user, nor anyone to name.
                  + lib.optionalString (gateway && (s.tokens != null || s.oauth || s.sso != null))
                  "proxy_set_header X-Web-User $web_user;\n"
                  # The client's name for MCP servers that read it (Switchboard), from its token or sign-in. Cleared
                  # where nobody signs in, so a caller never names itself.
                  + (if s.tokens != null || s.oauth || s.sso != null
                  then "proxy_set_header X-MCP-Client $web_user;\n"
                  else "proxy_set_header X-MCP-Client \"\";\n");
              })
            s.locations
          // lib.optionalAttrs s.oauth (lib.mapAttrs'
            (prefix: _:
              lib.nameValuePair "= /.well-known/oauth-protected-resource${prefix}" {
                extraConfig = snippet "oauth-resource.conf" {
                  json = builtins.toJSON {
                    resource = "https://${lib.head s.domains}${prefix}";
                    authorization_servers = [ cfg.oauth.issuer ];
                    scopes_supported = cfg.oauth.scopes;
                    bearer_methods_supported = [ "header" ];
                  };
                };
              })
            s.locations);
          extraConfig = lib.optionalString (s.oauth || s.sso != null || s.tokens != null) "access_log ${accessLog} edge_user;\n"
            + lib.optionalString s.oauth (snippet "oauth-server.conf" {
            proxy = proxyAddress "oauth";
            domain = lib.head s.domains;
            scopes = lib.concatStringsSep " " cfg.oauth.scopes;
          })
            + lib.optionalString (s.sso != null) (snippet "sso-server.conf" { proxy = proxyAddress name; })
            + lib.optionalString (s.maxBodySize != null) "client_max_body_size ${s.maxBodySize};\n";
        })
        sites;

      upstreams = lib.mkMerge (lib.mapAttrsToList
        (name: s: lib.mapAttrs'
          (prefix: url:
            lib.nameValuePair (upstreamName name prefix) {
              servers.${(parse url).server} = { };
              extraConfig = "keepalive 8;";
            })
          s.locations)
        sites);

      # Access logs go to the journal (SYSLOG_IDENTIFIER=nginx_access) and on to the monitoring VM, not a file. On tokens,
      # oauth and sso sites they name the client or user (the token's client, its sub, the session's username).
      commonHttpConfig = builtins.readFile ./config/access-log.conf + ''
        access_log ${accessLog} edge;
      '' + builtins.readFile ./config/upgrade-map.conf
        + lib.optionalString logsUser (builtins.readFile ./config/access-log-user.conf)
        + lib.concatStrings (lib.mapAttrsToList
        (name: _:
          snippet "token-map.conf" { client = clientVar name; tokens = config.sops.templates."${name}-tokens".path; })
        tokenSites)
        + lib.concatStrings (lib.mapAttrsToList
        (name: s: snippet "token-scope-map.conf" {
          client = clientVar name;
          scope = scopeVar name;
          allowed = lib.concatStrings (lib.concatMap
            (prefix: map (client: "    \"${client} ${prefix}\" 1;\n") (reaching s prefix))
            (lib.attrNames s.locations));
        })
        (lib.filterAttrs (_: s: scoped s && s.locations != { }) tokenSites));

      # A "Bearer <64 hex>" key is past the 64 byte default bucket, nginx refuses to start.
      mapHashBucketSize = lib.mkIf tokens 128;
    };

    # From the host's secrets.yaml (sops.defaultSopsFile), only this host can read them.
    sops.secrets = lib.mkMerge (lib.mapAttrsToList
      (name: s:
        lib.genAttrs (map (tokenSecret name) (tokenClients s)) (key: { inherit key; }))
      tokenSites);

    sops.templates = lib.mapAttrs'
      (name: s: lib.nameValuePair "${name}-tokens" {
        content = lib.concatMapStrings
          (client: ''
            "Bearer ${config.sops.placeholder.${tokenSecret name client}}" ${client};
          '')
          (tokenClients s);
        owner = "nginx";
        reloadUnits = [ "nginx.service" ];
      })
      tokenSites;

    # The directories files are copied into by hand. A root in the nix store is read-only and needs none.
    systemd.tmpfiles.rules = lib.mapAttrsToList (_: s: "d ${s.root} 0755 admin users -")
      (lib.filterAttrs (_: s: s.root != null && !lib.hasPrefix builtins.storeDir s.root) sites);

    networking.firewall.allowedTCPPorts = [ 80 ] ++ lib.optional https 443;
  };
}
