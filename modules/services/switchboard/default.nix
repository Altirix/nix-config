{ config, inputs, lib, pkgs, ... }:

# Switchboard (Altirix/switchboard): one MCP address per project for many agents, each session with its own server
# process, workspace and git branch. Its package and module come from nix-packages (services.switchboard). This is
# the lab's part, README.md:
#
# - `gateway`: on the VM that runs the servers. The runner starts each session, and each of its sidecars, in a
#   transient unit of its own. The edge publishes the MCP listener under each of `prefixes` (projects) and at each
#   of `endpoints` (kinds with no projects, through agentgateway), and names the client (X-MCP-Client). Projects are
#   data, added in the portal.
# - `relay`: on a VM that reaches GitHub, never on the gateway's. It pulls each saved branch from the gateway, checks
#   it and pushes it with a deploy key that it made itself for the project.
let
  cfg = config.homelab.switchboard;
  gw = cfg.gateway;
  inherit (lib) mkOption types;
  hostName = config.networking.hostName;
  relay = gw.relaySecretsFile != null;
  ports = [ gw.port gw.portalPort ] ++ lib.optional relay gw.relayPort;
in
{
  imports = [ inputs.nix-packages.nixosModules.switchboard ../web/publish.nix ../backup ];

  options.homelab.switchboard = {
    gateway = {
      enable = lib.mkEnableOption "a Switchboard gateway with its runner";

      prefixes = mkOption {
        type = types.listOf (types.strMatching "/[a-z0-9-]+");
        default = [ ];
        example = [ "/rea" ];
        description = ''
          Paths on the front door for the gateway's projects: <prefix>/<project>/mcp. Each one reaches every project
          of the gateway, so the edge's profiles keep clients apart only by prefix.
        '';
      };

      endpoints = mkOption {
        type = types.attrsOf (types.submodule {
          options.deny = mkOption {
            type = types.listOf types.str;
            default = [ ];
            description = "Tools that the edge refuses and leaves out of the tool list (agentgateway).";
          };
          options.timeout = mkOption {
            type = types.str;
            default = "1h";
            description = "The edge's timeout for one request. Keep it above the kind's callTimeout.";
          };
        });
        default = { };
        example = { playwright-chromium.deny = [ "browser_run_code" ]; };
        description = ''
          Kinds with no projects, by name, published at /<kind>/mcp through agentgateway, which audits each call and
          refuses the `deny` tools.
        '';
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

      mcpBase = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "https://mcp.example.com/rea";
        description = "The address that the portal shows for projects: <mcpBase>/<project>/mcp.";
      };

      relaySecretsFile = mkOption {
        type = types.nullOr types.path;
        default = null;
        description = ''
          sops file with the relay's secret under `switchboard-relay-<host>`, shared with the relay's VM. Null for a
          gateway with no relay: no kind of it may then have the `relay` capability.
        '';
      };

      kinds = mkOption {
        type = types.attrsOf types.attrs;
        default = { };
        description = "The kinds, as in Switchboard's docs/gateway.md, section 3.";
      };

      runnerKinds = mkOption {
        type = types.attrsOf types.attrs;
        default = { };
        description = "Each kind's unit caps (memoryMax, tasksMax), as in Switchboard's docs/nixos.md, section 4.";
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
    (lib.mkIf gw.enable (lib.mkMerge [
      {
        assertions = [{
          assertion = relay || lib.all (k: !lib.elem "relay" (k.capabilities or [ ])) (lib.attrValues gw.kinds);
          message = "switchboard: a kind with the relay capability needs homelab.switchboard.gateway.relaySecretsFile";
        }];

        services.switchboard = {
          gateway = {
            enable = true;
            settings = {
              listen = "0.0.0.0:${toString gw.port}";
              # Only the front door names the client: from anywhere else, the gateway ignores X-MCP-Client.
              trustedProxies = config.homelab.publish.proxies;
              portal = {
                listen = "0.0.0.0:${toString gw.portalPort}";
                # And the host itself, for root's scripts (rea-migrate). The sessions can't reach it (nftables below).
                trustedProxies = config.homelab.publish.proxies ++ [ "127.0.0.1" ];
                host = hostName;
              } // lib.optionalAttrs (gw.mcpBase != null) { inherit (gw) mcpBase; };
              inherit (gw) kinds;
            };
          };
          # Each session and each sidecar in its own unit: it sees only its own folder, not the relay's secret or
          # other sessions.
          runner = {
            enable = true;
            kinds = gw.runnerKinds;
          };
        };

        homelab.publish.locations = lib.listToAttrs
          (map
            (prefix: lib.nameValuePair "${prefix}/" {
              inherit (gw) port;
              path = "/";
              # Decompiles, firmware unpacks and board routing take long.
              timeout = "1h";
            })
            gw.prefixes)
        # Not through agentgateway: projects come and go without a deploy, and Switchboard audits each call itself.
        // lib.mapAttrs'
          (kind: e: lib.nameValuePair "/${kind}/mcp" {
            inherit (gw) port;
            path = "/${kind}/mcp";
            mcp = true;
            inherit (e) deny timeout;
            # As the other MCP servers (homelab.mcp.servers.<name>.requestsPerMinute).
            requestsPerMinute = 120;
          })
          gw.endpoints;

        # The sessions run as the runner's user: they must not reach the gateway's listeners over loopback, where the
        # edge's token check and the router don't apply.
        networking.nftables.tables.switchboard-local = {
          family = "inet";
          content = ''
            chain output {
              type filter hook output priority 0; policy accept;
              meta skuid "${config.services.switchboard.runner.user}" tcp dport { ${lib.concatMapStringsSep ", " toString ports} } reject
            }
          '';
        };
        # The build's ruleset check has no such user.
        networking.nftables.preCheckRuleset = ''
          sed 's/"${config.services.switchboard.runner.user}"/root/g' -i ruleset.conf
        '';

        # Sessions' work that the relay has not pushed yet, and the samples.
        homelab.backup.paths = [ config.services.switchboard.gateway.settings.stateDir ];

        networking.firewall.allowedTCPPorts = ports;
      }

      (lib.mkIf relay {
        services.switchboard.gateway = {
          # mkDefault: a VM test puts its own file in, without sops.
          relaySecretFile = lib.mkDefault config.sops.secrets.switchboard-relay.path;
          settings.relay.listen = "0.0.0.0:${toString gw.relayPort}";
        };

        sops.secrets.switchboard-relay = {
          sopsFile = gw.relaySecretsFile;
          key = "switchboard-relay-${hostName}";
          restartUnits = [ "switchboard-gateway.service" ];
        };
      })
    ]))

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
