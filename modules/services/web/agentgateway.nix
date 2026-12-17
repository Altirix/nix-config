{ config, lib, pkgs, nodes, homelabPackages, ... }:

# agentgateway in front of the audited sites' MCP endpoints: it logs every tool call and refuses the denied tools.
# nginx's locations for them proxy to it (default.nix).
let
  cfg = config.homelab.web;
  inherit (import ./sites.nix { inherit config lib nodes; }) gatewayRoutes gatewayPort;
  statsPort = 15020;

  gatewayConfig = {
    config = {
      adminAddr = "off";
      readinessAddr = "off";
      # Its Prometheus metrics, scraped by vmagent (modules/services/monitoring).
      statsAddr = "127.0.0.1:${toString statsPort}";
      # Every series names the client, as nginx put it in X-Web-User (token client or signed-in user, `mcp-probe` for
      # the probe). The values are the lab's clients, a short list.
      metrics.fields.add.client = ''request.headers["x-web-user"]'';
      logging.format = "json";
    };
    # MCP messages are buffered whole to read them, results run to megabytes (REA's decompiles, browser screenshots).
    frontendPolicies.http.maxBufferSize = 64 * 1024 * 1024;
    # nginx names the client (token-check.conf) or user in X-Web-User, nothing else sets it.
    frontendPolicies.accessLog = {
      add."web.user" = ''request.headers["x-web-user"]'';
    } // lib.optionalAttrs (config.homelab.monitoring.insertUrl != null) {
      otlp = {
        host = lib.removePrefix "http://" config.homelab.monitoring.insertUrl;
        protocol = "http";
        path = "/insert/opentelemetry/v1/logs";
        fields.add = {
          "web.user" = ''request.headers["x-web-user"]'';
          "mcp.arguments" = "mcp.tool.arguments";
          "mcp.result" = "mcp.tool.result";
          "mcp.error" = "mcp.tool.error";
        };
      };
    };
    # Loopback only, for nginx: nothing reaches the endpoints behind it without nginx's token check, whatever the
    # firewall allows.
    gateways.mcp = {
      port = gatewayPort;
      bindAddress = "127.0.0.1";
      protocol = "HTTP";
    };
    routes = map
      (r: lib.foldl' lib.recursiveUpdate
        {
          inherit (r) name;
          gateways = "mcp";
          matches = [{ path.pathPrefix = r.prefix; }];
          # The route's own timeout (`limits`): 1h for tool calls that take as long as they take (a schematic render,
          # REA's decompiles), minutes for quick ones. Its own default cuts them off at 10s. Same as nginx in front.
          policies.timeout = {
            requestTimeout = r.timeout;
            backendRequestTimeout = r.timeout;
            responseIdleTimeout = r.timeout;
          };
          backends = [{ mcp.targets = [{ name = r.target; mcp.host = r.url; }]; }];
        }
        [
          (lib.optionalAttrs (r.deny != [ ]) {
            # Every tool but these: agentgateway refuses them and leaves them out of tools/list.
            policies.mcpAuthorization.rules = [ "!(mcp.tool.name in ${builtins.toJSON r.deny})" ];
          })
          (lib.optionalAttrs (r.requestsPerMinute != null) {
            # A bucket per client (nginx's X-Web-User) for this route. Past it, a JSON-RPC error with HTTP 200.
            policies.localRateLimit = [{
              maxTokens = r.requestsPerMinute;
              tokensPerFill = r.requestsPerMinute;
              fillInterval = "60s";
              key = ''request.headers["x-web-user"]'';
            }];
          })
          (lib.optionalAttrs (r.clients != null) {
            # Only the token clients whose profiles reach the route, as nginx named them (403 otherwise). nginx
            # checked first: this holds if its map ever lets more through. No header, no match: refused.
            policies.authorization.rules = [ ''request.headers["x-web-user"] in ${builtins.toJSON r.clients}'' ];
          })
        ])
      gatewayRoutes;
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
