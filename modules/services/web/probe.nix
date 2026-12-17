{ config, lib, pkgs, nodes, ... }:

# A timer that opens a session on every audited MCP endpoint through agentgateway's loopback and lists its tools
# (scripts/mcp-probe.py). Results are Prometheus text in the state directory, and in node_exporter's textfile
# directory where the monitoring module has one. agentgateway knows it as the client `mcp-probe` (sites.nix
# probeClient), which every route lets in.
let
  cfg = config.homelab.web.probe;
  inherit (import ./sites.nix { inherit config lib nodes; }) gatewayRoutes gatewayPort matches;

  targets = lib.filter (r: !lib.any (pattern: matches pattern r.prefix) cfg.exclude) gatewayRoutes;
  targetsFile = pkgs.writeText "mcp-probe-targets.json"
    (builtins.toJSON (map (r: { inherit (r) site target prefix; }) targets));

  probe = pkgs.writers.writePython3Bin "mcp-probe" { flakeIgnore = [ "E501" ]; } (builtins.readFile ./scripts/mcp-probe.py);
  state = "/var/lib/mcp-probe/mcp.prom";
  # Hosts without the monitoring module keep the file in the state directory only.
  textfileDir = config.homelab.monitoring.metrics.textfileDir or null;
in
{
  options.homelab.web.probe = {
    enable = lib.mkEnableOption "the MCP probe of the `audit` sites' endpoints";
    interval = lib.mkOption {
      type = lib.types.str;
      default = "5min";
      description = "How often the probe runs, a systemd time span.";
    };
    exclude = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "/rea/*/cli/mcp" ];
      description = "MCP prefixes not to probe. `*` matches any characters, as in `profiles`.";
    };
  };

  config = lib.mkIf (config.homelab.web.enable && cfg.enable && gatewayRoutes != [ ]) {
    systemd.services.mcp-probe = {
      description = "Probe of the audited MCP endpoints";
      after = [ "agentgateway.service" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${lib.getExe probe} http://127.0.0.1:${toString gatewayPort} ${targetsFile} ${state}";
        # As root (+): the textfile directory is root's. Whole, then renamed, so node_exporter never reads half.
        ExecStartPost = lib.optionals (textfileDir != null) [
          "+${pkgs.coreutils}/bin/install -m 644 ${state} ${textfileDir}/.mcp-probe.prom.tmp"
          "+${pkgs.coreutils}/bin/mv ${textfileDir}/.mcp-probe.prom.tmp ${textfileDir}/mcp-probe.prom"
        ];
        DynamicUser = true;
        StateDirectory = "mcp-probe";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateDevices = true;
        NoNewPrivileges = true;
        CapabilityBoundingSet = "";
        RestrictAddressFamilies = [ "AF_INET" "AF_INET6" ];
        # Every session it opens ends at once, a run takes seconds. A hung endpoint times out in the script.
        TimeoutStartSec = "5min";
      };
    };
    systemd.timers.mcp-probe = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "2min";
        OnUnitActiveSec = cfg.interval;
      };
    };
  };
}
