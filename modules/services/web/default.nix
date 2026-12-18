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

  # nginx variable holding the path a site's scope-key check sends (config/scope-map.conf).
  scopeUriVar = name: "web_scope_uri_${lib.replaceStrings [ "-" ] [ "_" ] name}";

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
    sites fromProblems authSites keySites authProblems combinedLimits https ssoSites proxyAddress;

  logsUser = ssoSites != { } || keySites != { };
in
{
  imports = [ ./options.nix ./oauth2-proxy.nix ./agentgateway.nix ./probe.nix ];

  config = lib.mkIf cfg.enable {
    assertions = lib.mapAttrsToList
      (name: s: {
        assertion = (s.root == null || s.upstream == null) && (s.https -> s.domains != [ ] && s.address == null)
          && (s.sso != null -> s.https) && (s.sso == null || s.mcpAuth == null)
          && (s.upstreamCertificate != null -> s.upstream != null && lib.hasPrefix "https://" s.upstream && s.domains != [ ]);
        message = "web: site ${name} has both root and upstream, https without domains on every address, sso without https, both sso and mcpAuth, or upstreamCertificate without an https upstream and domains";
      })
      sites ++ lib.mapAttrsToList
      (name: s: {
        assertion = fromProblems name s == [ ];
        message = lib.concatStringsSep "\n" (fromProblems name s);
      })
      cfg.sites ++ lib.mapAttrsToList
      (name: s: {
        assertion = authProblems name s == [ ];
        message = lib.concatStringsSep "\n" (authProblems name s);
      })
      authSites;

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
              # On an mcpAuth site every location goes through agentgateway, which checks the token. So do its
              # combined endpoints, which have no upstream of their own (url null).
              let
                gateway = s.audit && (s.mcpAuth != null || lib.elem prefix s.mcp);
                limits = s.limits.${prefix} or (combinedLimits s).${prefix};
              in
              proxied // {
                # Through agentgateway the path stays as it is, it knows the upstream's.
                proxyPass = if gateway then "http://agentgateway" else "http://${upstreamName name prefix}${(parse url).path}";
                extraConfig = proxied.extraConfig + ssoCheck s
                  + lib.optionalString (keySites ? ${name}) (builtins.readFile ./config/scope-check.conf)
                  + lib.optionalString (s.mcpAuth != null && !keySites ? ${name}) "proxy_set_header X-Switchboard-Scope \"\";\n"
                  + snippet "proxy-location.conf" {
                  inherit prefix;
                  path = if gateway then prefix else (parse url).path;
                  inherit (limits) timeout;
                }
                  + lib.optionalString (limits.maxBodySize != null)
                  "client_max_body_size ${limits.maxBodySize};\n"
                  # The client's name for MCP servers that read it (Switchboard): the signed-in user. agentgateway sets
                  # its own. Cleared everywhere else, so a caller never names itself.
                  + (if s.sso != null && !gateway
                then "proxy_set_header X-MCP-Client $web_user;\n"
                else "proxy_set_header X-MCP-Client \"\";\n");
              })
            (s.locations // lib.mapAttrs (_: _: null) (combinedLimits s))
          // lib.optionalAttrs (s.mcpAuth != null) {
            "/.well-known/oauth-protected-resource/" = proxied // {
              extraConfig = proxied.extraConfig + builtins.readFile ./config/mcp-resource.conf;
            };
          };
          extraConfig = lib.optionalString (s.sso != null || keySites ? ${name}) "access_log ${accessLog} edge_user;\n"
            + lib.optionalString (keySites ? ${name}) (snippet "scope-server.conf" {
            check = s.mcpAuth.scopeKeys.check;
            uri = scopeUriVar name;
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
          # Not the ones that go through agentgateway, it has its own.
          (lib.filterAttrs (prefix: _: !(s.audit && (s.mcpAuth != null || lib.elem prefix s.mcp))) s.locations))
        sites);

      # Access logs go to the journal (SYSLOG_IDENTIFIER=nginx_access) and on to the monitoring VM, not a file. On sso sites
      # they name the signed-in user, on sites with scope keys the scope (agentgateway logs the token's subject).
      commonHttpConfig = builtins.readFile ./config/access-log.conf + ''
        access_log ${accessLog} edge;
      '' + builtins.readFile ./config/upgrade-map.conf
        + lib.optionalString logsUser (builtins.readFile ./config/access-log-user.conf)
        + lib.optionalString (keySites != { }) (builtins.readFile ./config/scope-cache.conf)
        + lib.concatStrings (lib.mapAttrsToList
        (name: s: snippet "scope-map.conf" {
          uri = scopeUriVar name;
          projects = lib.concatStrings (lib.mapAttrsToList
            (prefix: hub: "    \"~^${prefix}(?<web_scope_rest>.*)$\" \"${hub}$web_scope_rest\";\n")
            s.mcpAuth.scopeKeys.projects);
        })
        keySites);
    };

    # The directories files are copied into by hand. A root in the nix store is read-only and needs none.
    systemd.tmpfiles.rules = lib.mapAttrsToList (_: s: "d ${s.root} 0755 admin users -")
      (lib.filterAttrs (_: s: s.root != null && !lib.hasPrefix builtins.storeDir s.root) sites);

    networking.firewall.allowedTCPPorts = [ 80 ] ++ lib.optional https 443;
  };
}
