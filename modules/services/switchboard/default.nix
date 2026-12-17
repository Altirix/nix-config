{ config, inputs, lib, pkgs, ... }:

# Switchboard (Altirix/switchboard): one MCP address per project for many agents, each session with its own server
# process, workspace and git branch. Its package and module come from nix-packages (services.switchboard). This is
# the lab's part, README.md:
#
# - `gateway`: on the VM that runs the servers. The runner starts each session in a transient unit of its own. The
#   edge publishes the MCP listener under `prefix` and names the client (X-MCP-Client). Projects are data, added in
#   the portal.
# - `relay`: on a VM that reaches GitHub, never on the gateway's. It pulls each saved branch from the gateway, checks
#   it and pushes it with a deploy key that it made itself for the project.
let
  cfg = config.homelab.switchboard;
  inherit (lib) mkOption types;
  hostName = config.networking.hostName;
in
{
  imports = [ inputs.nix-packages.nixosModules.switchboard ../web/publish.nix ../backup ];

  options.homelab.switchboard = {
    gateway = {
      enable = lib.mkEnableOption "a Switchboard gateway with its runner";

      prefix = mkOption {
        type = types.strMatching "/[a-z0-9-]+";
        example = "/rea";
        description = "Path on the front door: <prefix>/<project>/mcp, and <prefix>/<kind>/mcp for a kind with no projects.";
      };

      port = mkOption {
        type = types.port;
        default = 8400;
        description = "The MCP listener.";
      };

      relayPort = mkOption {
        type = types.port;
        default = 8401;
        description = "The relay API. Only the relay's VM may reach it (the router).";
      };

      portalPort = mkOption {
        type = types.port;
        default = 8402;
        description = "The portal. Only the front door may reach it.";
      };

      relaySecretsFile = mkOption {
        type = types.path;
        description = "sops file with the relay's secret under `switchboard-relay-<host>`, shared with the relay's VM.";
      };

      kinds = mkOption {
        type = types.attrsOf types.attrs;
        default = { };
        description = "The kinds, as in Switchboard's docs/gateway.md, section 3.";
      };

      runnerKinds = mkOption {
        type = types.attrsOf types.attrs;
        default = { };
        description = "Each kind's unit limits (memoryMax, tasksMax), as in Switchboard's docs/nixos.md, section 4.";
      };
    };

    relay = {
      enable = lib.mkEnableOption "the Switchboard relay";

      gateway = mkOption {
        type = types.str;
        example = "rea";
        description = "The host whose gateway the relay serves. Its relay API is http://<host>.labs.internal:<relayPort>.";
      };

      relayPort = mkOption {
        type = types.port;
        default = 8401;
        description = "The gateway's relay API port.";
      };

      secretsFile = mkOption {
        type = types.path;
        description = "sops file with the secret under `switchboard-relay-<gateway>`, shared with the gateway's VM.";
      };
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.gateway.enable {
      services.switchboard = {
        gateway = {
          enable = true;
          # mkDefault: a VM test puts its own file in, without sops.
          relaySecretFile = lib.mkDefault config.sops.secrets.switchboard-relay.path;
          settings = {
            listen = "0.0.0.0:${toString cfg.gateway.port}";
            # Only the front door names the client: from anywhere else, the gateway ignores X-MCP-Client.
            trustedProxies = config.homelab.publish.proxies;
            relay.listen = "0.0.0.0:${toString cfg.gateway.relayPort}";
            portal = {
              listen = "0.0.0.0:${toString cfg.gateway.portalPort}";
              # And the host itself, for root's scripts (rea-migrate). The sessions can't reach it (nftables below).
              trustedProxies = config.homelab.publish.proxies ++ [ "127.0.0.1" ];
              host = hostName;
            };
            inherit (cfg.gateway) kinds;
          };
        };
        # Each session in its own unit: it sees only its own folder, not the relay's secret or other sessions.
        runner = {
          enable = true;
          kinds = cfg.gateway.runnerKinds;
        };
      };

      sops.secrets.switchboard-relay = {
        sopsFile = cfg.gateway.relaySecretsFile;
        key = "switchboard-relay-${hostName}";
        restartUnits = [ "switchboard-gateway.service" ];
      };

      # Every project and kind under the prefix, as Switchboard serves them. Not through agentgateway: projects
      # come and go without a deploy, and Switchboard audits each call itself.
      homelab.publish.locations."${cfg.gateway.prefix}/" = {
        inherit (cfg.gateway) port;
        path = "/";
        # Decompiles and firmware unpacks take long.
        timeout = "1h";
      };

      # The sessions run as the runner's user: they must not reach the gateway's listeners over loopback, where the
      # edge's token check and the router don't apply.
      networking.nftables.tables.switchboard-local = {
        family = "inet";
        content = ''
          chain output {
            type filter hook output priority 0; policy accept;
            meta skuid "${config.services.switchboard.runner.user}" tcp dport { ${lib.concatMapStringsSep ", " toString
              [ cfg.gateway.port cfg.gateway.relayPort cfg.gateway.portalPort ]} } reject
          }
        '';
      };
      # The build's ruleset check has no such user.
      networking.nftables.preCheckRuleset = ''
        sed 's/"${config.services.switchboard.runner.user}"/root/g' -i ruleset.conf
      '';

      # Sessions' work that the relay has not pushed yet, and the samples.
      homelab.backup.paths = [ config.services.switchboard.gateway.settings.stateDir ];

      networking.firewall.allowedTCPPorts = [ cfg.gateway.port cfg.gateway.relayPort cfg.gateway.portalPort ];
    })

    (lib.mkIf cfg.relay.enable {
      services.switchboard.relay = {
        enable = true;
        secretFile = config.sops.secrets.switchboard-relay.path;
        settings = {
          gateway = "http://${cfg.relay.gateway}.labs.internal:${toString cfg.relay.relayPort}";
          # One key per project, made by the relay: add it to the repo's deploy keys from the project's page.
          deployKeys = true;
          sshCommand = "${lib.getExe pkgs.openssh} -o StrictHostKeyChecking=accept-new"
            + " -o UserKnownHostsFile=/var/lib/switchboard-relay/known_hosts";
        };
      };

      sops.secrets.switchboard-relay = {
        sopsFile = cfg.relay.secretsFile;
        key = "switchboard-relay-${cfg.relay.gateway}";
        restartUnits = [ "switchboard-relay.service" ];
      };

      # The only copy of each project's deploy key.
      homelab.backup.paths = [ "/var/lib/switchboard-relay" ];
    })
  ];
}
