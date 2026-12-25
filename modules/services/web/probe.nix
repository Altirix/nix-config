{ config, lib, pkgs, nodes, ... }:

# A timer that opens a session on every audited MCP endpoint through agentgateway's loopback and lists its tools, and
# asks each `mcpAuth` site's hub about a request without a key, which it must answer 401 (scripts/mcp-probe.py). Every
# request to such a site needs the hub: with the hub down, the whole site is down. Results are Prometheus text in the
# state directory, and in node_exporter's textfile directory where the monitoring module has one. It uses agentgateway's own loopback listener for it, without the
# sign-in, where agentgateway names it `mcp-probe` (sites.nix probeClient). nginx never sends anything there.
let
  cfg = config.homelab.web.probe;
  inherit (import ./sites.nix { inherit config lib nodes; }) gatewayRoutes probePort matches authSites;

  # Its own user, for config/probe-port.nft.
  user = "mcp-probe";

  targets = lib.filter (r: r.probe && !lib.any (pattern: matches pattern r.prefix) cfg.exclude) gatewayRoutes;
  # Each mcpAuth site's hub, by its host, else by the check's host and port.
  hubs = lib.mapAttrsToList
    (site: s: {
      inherit site;
      inherit (s.mcpAuth.hub) check;
      hub =
        if s.mcpAuth.hub.host != null then s.mcpAuth.hub.host
        else lib.head (builtins.match "http://([^/]+)/.*" s.mcpAuth.hub.check);
    })
    authSites;
  targetsFile = pkgs.writeText "mcp-probe-targets.json" (builtins.toJSON {
    endpoints = map (r: { inherit (r) site prefix; target = (lib.head r.targets).name; }) targets;
    inherit hubs;
  });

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
      example = [ "/sb/*/cli/mcp" ];
      description = "MCP prefixes not to probe. `*` matches any characters, as in `profiles`.";
    };
  };

  config = lib.mkIf (config.homelab.web.enable && cfg.enable && (targets != [ ] || hubs != [ ])) {
    systemd.services.mcp-probe = {
      description = "Probe of the audited MCP endpoints and their hubs";
      after = [ "agentgateway.service" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${lib.getExe probe} http://127.0.0.1:${toString probePort} ${targetsFile} ${state}";
        # As root (+): the textfile directory is root's. Whole, then renamed, so node_exporter never reads half.
        ExecStartPost = lib.optionals (textfileDir != null) [
          "+${pkgs.coreutils}/bin/install -m 644 ${state} ${textfileDir}/.mcp-probe.prom.tmp"
          "+${pkgs.coreutils}/bin/mv ${textfileDir}/.mcp-probe.prom.tmp ${textfileDir}/mcp-probe.prom"
        ];
        User = user;
        Group = user;
        StateDirectory = "mcp-probe";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateDevices = true;
        NoNewPrivileges = true;
        CapabilityBoundingSet = "";
        RestrictAddressFamilies = [ "AF_INET" "AF_INET6" ];
        PrivateTmp = true;
        RemoveIPC = true;
        RestrictSUIDSGID = true;
        # Every session it opens ends at once, a run takes seconds. A hung endpoint times out in the script.
        TimeoutStartSec = "5min";
      };
    };
    users.users.${user} = {
      isSystemUser = true;
      group = user;
    };
    users.groups.${user} = { };

    networking.nftables.tables.mcp-probe = {
      family = "inet";
      content = builtins.replaceStrings [ "@port@" "@user@" ] [ (toString probePort) user ]
        (builtins.readFile ./config/probe-port.nft);
    };
    # The build's ruleset check doesn't have the user.
    networking.nftables.preCheckRuleset = ''
      sed 's/"${user}"/root/g' -i ruleset.conf
    '';

    systemd.timers.mcp-probe = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "2min";
        OnUnitActiveSec = cfg.interval;
      };
    };
  };
}
