{ config, lib, pkgs, nodes, homelabPackages, ... }:

# agentgateway in front of the audited sites' MCP endpoints: it logs every tool call and refuses the denied tools.
# nginx's locations for them proxy to it (default.nix).
let
  cfg = config.homelab.web;
  inherit (import ./sites.nix { inherit config lib nodes; }) gatewayRoutes gatewayPort probePort probeClient;
  # The user that the hub's check names (a token's `sub`) as the logs, the metrics and the upstream name it: the
  # person's name where it is known (homelab.web.sso.names), else the `sub`. A key has no user, but a scope.
  names = cfg.sso.names;
  user = ''default(request.headers["${userHeader}"], "")'';
  userName = if names == { } then user else "default(${builtins.toJSON names}[${user}], ${user})";
  callerName = ''${user} == "" ? "scope:" + request.headers["${scopeHeader}"] : ${userName}'';
  statsPort = 15020;

  # Who a request is, for the rate limits, which run before the hub's check: its credential, a token or a scope key (one
  # that the check refuses gets no further). Logs and metrics read X-MCP-Client, which every route sets.
  credential = ''default(request.headers["authorization"], "")'';
  client = ''default(request.headers["x-mcp-client"], "")'';
  scopeHeader = "x-switchboard-scope";
  userHeader = "x-switchboard-user";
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
          key = credential;
        }];
      })
    ];

  # The hub's check (mcpAuth.hub.check), as agentgateway's extAuthz wants it: host:port and the path.
  hubOf = url: let m = builtins.match "http://([^/]+)(/.*)" url; in { host = lib.elemAt m 0; path = lib.elemAt m 1; };
  # An endpoint's route. With `mcpAuth`, the hub's check (Switchboard 0.9, its docs/gateway.md, section 10.4) decides
  # each request: 200 opens the path, any other answer is the client's. agentgateway sends it the path and the request's
  # Authorization, nothing else of the client's: the hub knows its scope keys, and asks the issuer about a token. It
  # also decides the profile servers, so the scope rule (no web with data or git) holds for each request. On a 200 the
  # scope and the user from the check take the place of a client's own (the user is empty for a key): not removed
  # below, agentgateway would remove the check's too. The upstream sees no credential, only X-MCP-Client, the scope
  # and the user. Without `mcpAuth`, a route names nobody.
  routeOf = r: lib.recursiveUpdate (common r) {
    inherit (r) name;
    gateways = "mcp";
    matches = [{ path = pathMatch r.prefix; }];
    policies =
      if r.hub == null then {
        transformations.request.remove = [ "x-mcp-client" scopeHeader userHeader ];
      } else {
        extAuthz = {
          inherit (hubOf r.hub.check) host;
          protocol.http = {
            path = builtins.toJSON (hubOf r.hub.check).path;
            addRequestHeaders.x-original-uri = "request.path";
            includeResponseHeaders = [ scopeHeader userHeader ];
          };
        };
        transformations.request = {
          remove = [ "authorization" ];
          set.x-mcp-client = callerName;
        };
      };
  };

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
    routes = map routeOf gatewayRoutes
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
  # Checked by agentgateway itself at build, a config it would refuse never deploys.
  gatewayConfigFile = pkgs.runCommand "agentgateway.yaml"
    {
      config = (pkgs.formats.yaml { }).generate "agentgateway-unchecked.yaml" gatewayConfig;
    } ''
    ${lib.getExe agentgateway} --validate-only -f "$config"
    cp "$config" $out
  '';

in
{
  config = lib.mkIf (cfg.enable && gatewayRoutes != [ ]) {
    assertions = [{
      assertion = !lib.elem probeClient (lib.attrValues names);
      message = "web: homelab.web.sso.names gives someone the probe's name, ${probeClient}";
    }];

    services.nginx.upstreams.agentgateway = {
      servers."127.0.0.1:${toString gatewayPort}" = { };
      extraConfig = "keepalive 8;";
    };

    # Requests, tool calls and errors per route, next to the host's own metrics.
    homelab.monitoring.metrics.scrape.agentgateway.port = statsPort;

    systemd.services.agentgateway = {
      description = "agentgateway, the audited sites' MCP endpoints";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      serviceConfig = {
        ExecStart = "${lib.getExe agentgateway} -f ${gatewayConfigFile}";
        DynamicUser = true;
        Restart = "always";
        RestartSec = 5;
      };
    };
  };
}
