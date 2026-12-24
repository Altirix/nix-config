{ config, inputs, lib, nodes, pkgs, ... }:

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
# - `remoteRunner`: on another VM, which dials the gateway and runs some of its kinds there (the playwrights on
#   mcp-web). The kinds are set on the runner's host; the gateway takes them from it (`nodes`), so one gateway and
#   one portal serve every kind.
let
  cfg = config.homelab.switchboard;
  gw = cfg.gateway;
  inherit (lib) mkOption types;
  hostName = config.networking.hostName;
  # A relay serves the gateway when a kind pushes.
  relay = lib.any (k: lib.elem "relay" (k.capabilities or [ ])) (lib.attrValues gw.kinds);
  rr = cfg.remoteRunner;

  # Another host's config: a system of the flake (nixosConfigurations), or a node of a VM test.
  nodeConfig = n: if nodes.${n} ? extendModules then nodes.${n}.config else nodes.${n};

  # The remote runners that dial this host's gateway, by name, with their kinds.
  runners = lib.listToAttrs (lib.concatMap
    (n:
      let r = (nodeConfig n).homelab.switchboard.remoteRunner or { enable = false; }; in
      lib.optional (r.enable && r.gateway == hostName) (lib.nameValuePair r.name r))
    (lib.attrNames nodes));
  remote = runners != { };
  remoteKinds = lib.foldl' (a: r: a // r.kinds) { } (lib.attrValues runners);

  # The names that browsers use for this host's portal: the domains of the front doors' sites in front of it.
  portalNames = lib.unique (lib.concatMap
    (n: lib.concatMap (s: s.domains)
      (lib.filter (s: s.upstream == "http://${config.homelab.labs.address or ""}:${toString gw.portalPort}")
        (lib.attrValues ((nodeConfig n).homelab.web.sites or { }))))
    (lib.attrNames nodes));

  ports = [ gw.port gw.portalPort ] ++ lib.optional relay gw.relayPort ++ lib.optional remote gw.runnersPort;
in
{
  imports = [ inputs.nix-packages.nixosModules.switchboard ../web/publish.nix ../backup ../../networking/dials.nix ];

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

      publicNames = mkOption {
        type = types.listOf types.str;
        default = portalNames;
        defaultText = lib.literalMD "the domains of the sites whose `upstream` is this host's portal";
        example = [ "portal.example.com" ];
        description = "The host names that browsers use for the portal. It answers 421 to any other name, but not to an address.";
      };

      mcpBase = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "https://mcp.example.com/rea";
        description = "The address that the portal shows for projects: <mcpBase>/<project>/mcp.";
      };

      secretsFile = mkOption {
        type = types.nullOr types.path;
        default = null;
        description = ''
          sops file with the gateway's secrets, shared with the relay's VM: `switchboard-relay-<host>` when a kind
          has the `relay` capability, and `switchboard-runners-key` and `switchboard-runners-cert` when a remote
          runner names this host.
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

      runnersPort = mkOption {
        type = types.port;
        default = 8403;
        description = "The TLS listener that remote runners dial. Only their VMs may reach it (the router).";
      };
    };

    remoteRunner = {
      enable = lib.mkEnableOption "a Switchboard remote runner, which runs some kinds of another VM's gateway";

      gateway = mkOption {
        type = types.str;
        example = "mcp-sandbox";
        description = "The host whose gateway the runner dials, at <host>.labs.internal:<runnersPort>.";
      };

      name = mkOption {
        type = types.strMatching "[a-z0-9-]+";
        default = hostName;
        defaultText = lib.literalExpression "config.networking.hostName";
        description = "The runner's name in the gateway's config and the portal.";
      };

      kinds = mkOption {
        type = types.attrsOf (types.submodule {
          options = {
            gateway = mkOption {
              type = types.attrs;
              description = "The kind as the gateway has it: capabilities, view, times. No server or sidecars.";
            };
            runner = mkOption {
              type = types.attrs;
              description = "The kind as the runner has it: user, memoryMax, server, sidecars, sharedTmp.";
            };
            endpoint = mkOption {
              type = types.nullOr types.attrs;
              default = null;
              description = "The gateway's `endpoints.<kind>` for it: a kind with no projects, at /<kind>/mcp.";
            };
          };
        });
        default = { };
        description = "The kinds that run here, as in Switchboard's docs/gateway.md, section 16.";
      };
    };

    relay = {
      enable = lib.mkEnableOption "the Switchboard relay";

      gateway = mkOption {
        type = types.str;
        example = "mcp-sandbox";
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
          assertion = (relay || remote) -> gw.secretsFile != null;
          message = "switchboard: a relay or a remote runner needs homelab.switchboard.gateway.secretsFile";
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
                inherit (gw) publicNames;
              } // lib.optionalAttrs (gw.mcpBase != null) { inherit (gw) mcpBase; };
              kinds = gw.kinds // lib.mapAttrs (_: k: k.gateway) remoteKinds;
            };
          };
          # Each session and each sidecar in its own unit: it sees only its own folder, not the relay's secret or
          # other sessions.
          runner = {
            # Only for kinds of its own: a gateway whose kinds all run on remote runners has no local one (0.7
            # refuses a runner without kinds).
            enable = gw.kinds != { };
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
          (gw.endpoints // lib.mapAttrs (_: k: { deny = [ ]; timeout = "1h"; } // k.endpoint)
            (lib.filterAttrs (_: k: k.endpoint != null) remoteKinds));

        # The units' users can't reach the gateway's listeners over loopback, where the edge's check and the router
        # don't apply: Switchboard's own nftables rule (services.switchboard.runner.firewall, on by default).

        # Sessions' work that the relay has not pushed yet, and the samples.
        homelab.backup.paths = [ config.services.switchboard.gateway.settings.stateDir ];

        networking.firewall.allowedTCPPorts = ports;
      }

      (lib.mkIf remote {
        services.switchboard.gateway = {
          # mkDefault: a VM test puts its own files in, without sops.
          runnersCertFile = lib.mkDefault config.sops.secrets.switchboard-runners-cert.path;
          runnersKeyFile = lib.mkDefault config.sops.secrets.switchboard-runners-key.path;
          runnerTokenFiles = lib.mapAttrs (n: _: lib.mkDefault config.sops.secrets."switchboard-runner-${n}".path) runners;
          settings.runners = {
            listen = "0.0.0.0:${toString gw.runnersPort}";
            remote = lib.mapAttrs (_: r: { kinds = lib.attrNames r.kinds; }) runners;
          };
        };

        sops.secrets = {
          switchboard-runners-cert = {
            sopsFile = gw.secretsFile;
            restartUnits = [ "switchboard-gateway.service" ];
          };
          switchboard-runners-key = {
            sopsFile = gw.secretsFile;
            restartUnits = [ "switchboard-gateway.service" ];
          };
        } // lib.mapAttrs'
          (n: _: lib.nameValuePair "switchboard-runner-${n}" {
            sopsFile = ../../../secrets + "/switchboard-runner-${n}.yaml";
            restartUnits = [ "switchboard-gateway.service" ];
          })
          runners;
      })

      (lib.mkIf relay {
        services.switchboard.gateway = {
          # mkDefault: a VM test puts its own file in, without sops.
          relaySecretFile = lib.mkDefault config.sops.secrets.switchboard-relay.path;
          settings.relay.listen = "0.0.0.0:${toString gw.relayPort}";
        };

        sops.secrets.switchboard-relay = {
          sopsFile = gw.secretsFile;
          key = "switchboard-relay-${hostName}";
          restartUnits = [ "switchboard-gateway.service" ];
        };
      })
    ]))

    (lib.mkIf rr.enable (
      let g = (nodeConfig rr.gateway).homelab.switchboard.gateway; in
      {
        services.switchboard.runner.remote = {
          enable = true;
          gateway = "https://${rr.gateway}.labs.internal:${toString g.runnersPort}";
          inherit (rr) name;
          # mkDefault: a VM test puts its own file in, without sops.
          tokenFile = lib.mkDefault config.sops.secrets.switchboard-runner.path;
          # The gateway's own certificate, self-signed for <gateway>.labs.internal, is the only CA.
          caFile = lib.mkDefault config.sops.secrets.switchboard-runners-cert.path;
          kinds = lib.mapAttrs (_: k: k.runner) rr.kinds;
        };
        homelab.dials.${rr.gateway} = [ g.runnersPort ];

        sops.secrets = {
          switchboard-runner = {
            sopsFile = ../../../secrets + "/switchboard-runner-${rr.name}.yaml";
            key = "switchboard-runner-${rr.name}";
            restartUnits = [ "switchboard-remote-runner.service" ];
          };
          switchboard-runners-cert = {
            sopsFile = ../../../secrets + "/switchboard-runner-${rr.name}.yaml";
            restartUnits = [ "switchboard-remote-runner.service" ];
          };
        };
      }
    ))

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
      homelab.dials.${cfg.relay.gateway} = [ cfg.relay.relayPort ];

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
