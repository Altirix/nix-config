{ config, lib, pkgs, nodes, homelabPackages, ... }:

# agentgateway in front of the audited sites' MCP endpoints: it logs every tool call and refuses the denied tools.
# nginx's locations for them proxy to it (default.nix).
let
  cfg = config.homelab.web;
  inherit (import ./sites.nix { inherit config lib nodes; }) authSites gatewayRoutes gatewayPort probePort probeClient;
  statsPort = 15020;

  # The issuers' signing keys. A URL is fetched to a file here (mcp-jwks below), so agentgateway starts without the
  # issuer, and the build can check the config against a stub.
  jwksDir = "/var/lib/mcp-jwks";
  jwksUrls = lib.mapAttrs (_: s: s.mcpAuth.jwks) (lib.filterAttrs (_: s: !lib.hasPrefix "/" s.mcpAuth.jwks) authSites);
  jwksFile = site: jwks: if lib.hasPrefix "/" jwks then jwks else "${jwksDir}/${site}.json";

  # Who a request is, for the rate limits, which run before the hub's check: the token's subject, or the scope key
  # itself (a key that the check refuses gets no further). Logs and metrics read X-MCP-Client, which every route sets.
  identity = ''default(jwt.sub, default(request.headers["authorization"], ""))'';
  client = ''default(request.headers["x-mcp-client"], "")'';
  scopeHeader = "x-switchboard-scope";
  userHeader = "x-switchboard-user";
  # What only the edge sends the hub's check, never a client.
  checkOnly = [ "x-switchboard-identity" "x-switchboard-grant" ];
  wellKnown = "/.well-known/oauth-protected-resource";

  # A prefix ending in / is a tree (Switchboard's projects), anything else one endpoint.
  pathMatch = prefix: if lib.hasSuffix "/" prefix then { pathPrefix = prefix; } else { exact = prefix; };

  # What every route of an endpoint shares: its timeout, its upstreams, its denied tools and its rate limit.
  common = r: lib.foldl' lib.recursiveUpdate
    {
      # The route's own timeout (`limits`): 1h for tool calls that take as long as they take (a schematic render,
      # REA's decompiles), minutes for quick ones. Its own default cuts them off at 10s. Same as nginx in front.
      policies.timeout = {
        requestTimeout = r.timeout;
        backendRequestTimeout = r.timeout;
        responseIdleTimeout = r.timeout;
      };
      backends =
        if r.mcp then [{ mcp.targets = map (t: { inherit (t) name; mcp.host = t.url; }) r.targets; }]
        else
          let m = builtins.match "http://([^/]+)(/.*)" (lib.head r.targets).url; in
          [{ host = lib.elemAt m 0; }];
    }
    [
      (lib.optionalAttrs (!r.mcp) {
        # Plain HTTP (Switchboard's projects): the prefix becomes the upstream's path.
        policies.urlRewrite.path.prefix = lib.elemAt (builtins.match "http://[^/]+(/.*)" (lib.head r.targets).url) 0;
      })
      (lib.optionalAttrs (lib.any (t: t.deny != [ ]) r.targets) {
        # Every tool but these: agentgateway refuses them and leaves them out of tools/list.
        # One rule: a tool passes when any rule matches.
        policies.mcpAuthorization.rules = [
          (lib.concatMapStringsSep " && "
            (t: ''!(mcp.tool.target == "${t.name}" && mcp.tool.name in ${builtins.toJSON t.deny})'')
            (lib.filter (t: t.deny != [ ]) r.targets))
        ];
      })
      (lib.optionalAttrs (r.requestsPerMinute != null) {
        # A bucket per client for this route. Past it, a JSON-RPC error with HTTP 200.
        policies.localRateLimit = [{
          maxTokens = r.requestsPerMinute;
          tokensPerFill = r.requestsPerMinute;
          fillInterval = "60s";
          key = identity;
        }];
      })
    ];

  # The hub's check (mcpAuth.hub.check), as agentgateway's extAuthz wants it: host:port and the path.
  hubOf = url: let m = builtins.match "http://([^/]+)(/.*)" url; in { host = lib.elemAt m 0; path = lib.elemAt m 1; };
  # The identity secret goes in at start (agentgateway below), never in the store: the config holds this in its place.
  identityPlaceholder = site: "@identity-${site}@";
  # The hub's check (Switchboard 0.8, its docs/gateway.md, section 10.4). agentgateway sends it the request's
  # Authorization and only these headers, so a client's own copies don't reach it. On a 200 the scope and the user from
  # the check take the place of a client's own: not removed below, agentgateway would remove the check's too.
  extAuthz = r: headers: {
    inherit (hubOf r.auth.hub.check) host;
    protocol.http = {
      path = builtins.toJSON (hubOf r.auth.hub.check).path;
      addRequestHeaders = { x-original-uri = "request.path"; } // headers;
      includeResponseHeaders = [ scopeHeader userHeader ];
    };
  };

  # An endpoint's routes. Without `mcpAuth`, one that names nobody. With it, one for a Switchboard scope key
  # (`Bearer sbk_...`) and one for an access token, and the hub's check decides both: 200 opens the path, 401 and 403
  # are the answer. For a token, agentgateway first checks its signature (401 with where to get one), then sends the
  # check the token's user and scopes, and the secret that tells the hub to believe them. The hub also decides the
  # profile servers, so the scope rule (no web with data or git) holds for each request. The upstream sees neither
  # credential, only X-MCP-Client, and the scope and the user from the check.
  routesOf = r:
    if r.auth == null then [
      (lib.recursiveUpdate (common r) {
        inherit (r) name;
        gateways = "mcp";
        matches = [{ path = pathMatch r.prefix; }];
        policies.transformations.request.remove = [ "x-mcp-client" scopeHeader userHeader ] ++ checkOnly;
      })
    ] else [
      (lib.recursiveUpdate (common r) {
        name = "${r.name}-key";
        gateways = "mcp";
        matches = [{ path = pathMatch r.prefix; headers = [{ name = "authorization"; value.regex = "Bearer sbk_.*"; }]; }];
        policies = {
          extAuthz = extAuthz r { };
          transformations.request = {
            # A key has no user, whatever the client or the check sends.
            remove = [ "authorization" userHeader ] ++ checkOnly;
            set.x-mcp-client = ''"scope:" + request.headers["${scopeHeader}"]'';
          };
        };
      })
      (lib.recursiveUpdate (common r) {
        inherit (r) name;
        gateways = "mcp";
        # The RFC 9728 metadata too: agentgateway answers it from the route's mcpAuthentication.
        matches = [{ path = pathMatch r.prefix; } { path = pathMatch "${wellKnown}${r.prefix}"; }];
        policies = {
          mcpAuthentication = {
            inherit (r.auth) issuer;
            audiences = [ r.auth.audience ];
            jwks.file = jwksFile r.site r.auth.jwks;
            # `resource` is left out: agentgateway gives the URL the client asked for, as RFC 9728 wants.
            resourceMetadata = {
              scopes_supported = [ r.auth.scope ];
              bearer_methods_supported = [ "header" ];
            };
          };
          extAuthz = extAuthz r {
            x-switchboard-identity = builtins.toJSON (identityPlaceholder r.site);
            x-switchboard-user = "jwt.sub";
            x-switchboard-grant = "jwt.scope";
          };
          transformations.request = {
            remove = [ "authorization" ] ++ checkOnly;
            set.x-mcp-client = "jwt.sub";
          };
        };
      })
    ];

  gatewayConfig = {
    config = {
      adminAddr = "off";
      readinessAddr = "off";
      # Its Prometheus metrics, scraped by vmagent (modules/services/monitoring).
      statsAddr = "127.0.0.1:${toString statsPort}";
      # Every series names the client. The values are the lab's users and scopes, and the probe: a short list.
      metrics.fields.add.client = client;
      logging.format = "json";
    };
    # MCP messages are buffered whole to read them, results run to megabytes (REA's decompiles, browser screenshots).
    frontendPolicies.http.maxBufferSize = 64 * 1024 * 1024;
    frontendPolicies.accessLog = {
      add."mcp.client" = client;
    } // lib.optionalAttrs (config.homelab.monitoring.insertUrl != null) {
      otlp = {
        host = lib.removePrefix "http://" config.homelab.monitoring.insertUrl;
        protocol = "http";
        path = "/insert/opentelemetry/v1/logs";
        fields.add = {
          "mcp.client" = client;
          "mcp.arguments" = "mcp.tool.arguments";
          "mcp.result" = "mcp.tool.result";
          "mcp.error" = "mcp.tool.error";
        };
      };
    };
    # Loopback only. nginx sends everything to `mcp`, and nothing reaches an endpoint behind it without the check.
    # The probe has `probe`, which nginx never uses.
    gateways = {
      mcp = {
        port = gatewayPort;
        bindAddress = "127.0.0.1";
        protocol = "HTTP";
      };
      probe = {
        port = probePort;
        bindAddress = "127.0.0.1";
        protocol = "HTTP";
      };
    };
    routes = lib.concatMap routesOf gatewayRoutes
      ++ map
      (r: lib.recursiveUpdate (common r) {
        name = "${r.name}-probe";
        gateways = "probe";
        matches = [{ path = pathMatch r.prefix; }];
        policies.transformations.request.set.x-mcp-client = ''"${probeClient}"'';
      })
      (lib.filter (r: r.probe) gatewayRoutes);
  };
  inherit (homelabPackages) agentgateway;
  # Checked by agentgateway itself at build, a config it would refuse never deploys. The fetched keys aren't there
  # yet: the check reads a stub in their place.
  gatewayConfigFile = pkgs.runCommand "agentgateway.yaml"
    {
      config = (pkgs.formats.yaml { }).generate "agentgateway-unchecked.yaml" gatewayConfig;
    } ''
    sed 's|${jwksDir}/[^ ]*\.json|${./config/jwks-stub.json}|g' "$config" > checked.yaml
    ${lib.getExe agentgateway} --validate-only -f checked.yaml
    cp "$config" $out
  '';

  # agentgateway with the identity secrets in its config, written at start (scripts/agentgateway-start.sh).
  start = pkgs.writeShellApplication {
    name = "agentgateway-start";
    runtimeInputs = [ pkgs.coreutils pkgs.gnused ];
    text = builtins.readFile ./scripts/agentgateway-start.sh;
  };

  fetchJwks = pkgs.writeShellApplication {
    name = "mcp-jwks";
    runtimeInputs = [ pkgs.curl pkgs.jq pkgs.coreutils pkgs.diffutils ];
    text = builtins.readFile ./scripts/mcp-jwks.sh;
  };
in
{
  config = lib.mkIf (cfg.enable && gatewayRoutes != [ ]) {
    services.nginx.upstreams.agentgateway = {
      servers."127.0.0.1:${toString gatewayPort}" = { };
      extraConfig = "keepalive 8;";
    };

    # Requests, tool calls and errors per route, next to the host's own metrics.
    homelab.monitoring.metrics.scrape.agentgateway.port = statsPort;

    # The issuers' keys: at boot, then hourly. A failed fetch keeps the last keys. New keys restart agentgateway
    # (mcp-jwks.path), which reads them only at start.
    systemd.services.mcp-jwks = lib.mkIf (jwksUrls != { }) {
      description = "The MCP issuers' signing keys, for agentgateway";
      startLimitIntervalSec = 0;
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.mapAttrsToList (site: url: "${lib.getExe fetchJwks} ${url} ${jwksDir}/${site}.json") jwksUrls;
        # Without any keys yet (the first boot, the issuer down), again until it has them.
        Restart = "on-failure";
        RestartSec = 30;
        # Not a DynamicUser: its state would be under /var/lib/private, which agentgateway's own user can't read.
        # Root without capabilities, writing only there.
        CapabilityBoundingSet = "";
        PrivateDevices = true;
        PrivateTmp = true;
        StateDirectory = "mcp-jwks";
        StateDirectoryMode = "0755";
        UMask = "0022";
        ProtectSystem = "strict";
        ProtectHome = true;
        NoNewPrivileges = true;
        # AF_UNIX for name lookups (nscd).
        RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_INET6" ];
      };
    };
    systemd.timers.mcp-jwks = lib.mkIf (jwksUrls != { }) {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "0";
        OnUnitActiveSec = "1h";
      };
    };
    systemd.paths.mcp-jwks = lib.mkIf (jwksUrls != { }) {
      wantedBy = [ "multi-user.target" ];
      pathConfig = {
        PathChanged = map (site: "${jwksDir}/${site}.json") (lib.attrNames jwksUrls);
        Unit = "agentgateway-restart.service";
      };
    };
    systemd.services.agentgateway-restart = lib.mkIf (jwksUrls != { }) {
      description = "Restart agentgateway for new signing keys";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${pkgs.systemd}/bin/systemctl try-restart agentgateway.service";
      };
    };

    # The identity secret of a hub named by its host (mcpAuth.hub.host).
    sops.secrets.switchboard-identity = lib.mkIf (lib.any (s: s.mcpAuth.hub.host != null) (lib.attrValues authSites))
      (import ../switchboard/identity.nix // { restartUnits = [ "agentgateway.service" ]; });

    systemd.services.agentgateway = {
      description = "agentgateway, the audited sites' MCP endpoints";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ] ++ lib.optional (jwksUrls != { }) "mcp-jwks.service";
      after = [ "network-online.target" ] ++ lib.optional (jwksUrls != { }) "mcp-jwks.service";
      serviceConfig = {
        ExecStart = "${lib.getExe start} ${lib.getExe agentgateway} ${gatewayConfigFile} ${lib.concatStringsSep " " (lib.attrNames authSites)}";
        # Each mcpAuth site's identity secret, which only this unit reads.
        LoadCredential = lib.mapAttrsToList (site: s: "identity-${site}:${s.mcpAuth.hub.identityFile}") authSites;
        RuntimeDirectory = "agentgateway";
        RuntimeDirectoryMode = "0700";
        DynamicUser = true;
        Restart = "always";
        RestartSec = 5;
      };
    };
  };
}
