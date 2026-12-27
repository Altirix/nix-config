{ config, inputs, lib, nodes, pkgs, ... }:

# Switchboard (Altirix/switchboard): one MCP address per project for many agents, each session with its own server
# process, workspace and git branch. Its package and module come from nix-packages (services.switchboard). This is
# the lab's part, README.md:
#
# - `gateway`: on the VM that runs the servers. The runner starts each session, and each of its sidecars, in a
#   transient unit of its own. The edge publishes the MCP listener under `prefix` (every project of every kind),
#   asks the hub's check for each request, and names the client (X-MCP-Client). Projects are data, added in the
#   portal.
# - `relay`: on a VM that reaches GitHub, never on the gateway's. It pulls each saved branch from the gateway, checks
#   it and pushes it with a deploy key that it made itself for the project. One for each gateway (`relay.others`).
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

  # The front doors' sites whose mcpAuth names this host as the hub (modules/services/web), with their host.
  edges = lib.concatMap
    (n:
      let c = nodeConfig n; in
      lib.mapAttrsToList (name: s: { inherit name s; config = c; })
        (lib.filterAttrs (_: s: s.mcpAuth != null && s.mcpAuth.hub.host == hostName)
          (c.homelab.web.sites or { })))
    (lib.attrNames nodes);
  edge = if edges == [ ] then null else lib.head edges;

  # The Kanidm behind that front door (modules/services/sso), whose tokens the hub's check takes.
  kanidm =
    if edge == null || !(edge.config.homelab.sso.gateway.enable or false) then null
    else
      let
        host = edge.config.homelab.sso.gateway.server;
        c = nodeConfig host;
      in
      {
        inherit host;
        inherit (c.homelab.sso.server) domain certificate;
        inherit (c.homelab.publish.upstream) port;
        inherit (c.homelab.labs) address;
      };

  # The names that browsers use for this host's portal: the domains of the front doors' sites in front of it.
  portalNames = lib.unique (lib.concatMap
    (n: lib.concatMap (s: s.domains)
      (lib.filter (s: s.upstream == "http://${config.homelab.labs.address or ""}:${toString gw.portalPort}")
        (lib.attrValues ((nodeConfig n).homelab.web.sites or { }))))
    (lib.attrNames nodes));

  relayPortOf = gateway: (nodeConfig gateway).homelab.switchboard.gateway.relayPort;
  # A further relay's unit, user, state directory and secret.
  otherRelay = gateway: "switchboard-relay-${gateway}";
  relaySettings = gateway: state: {
    gateway = "http://${gateway}.labs.internal:${toString (relayPortOf gateway)}";
    # One key per project, made by the relay: add it to the repo's deploy keys from the project's page.
    deployKeys = true;
    sshCommand = "${lib.getExe pkgs.openssh} -o StrictHostKeyChecking=accept-new"
      + " -o UserKnownHostsFile=/var/lib/${state}/known_hosts";
  };

  ports = [ gw.port gw.portalPort ] ++ lib.optional relay gw.relayPort ++ lib.optional remote gw.runnersPort;
in
{
  imports = [ inputs.nix-packages.nixosModules.switchboard ../web/publish.nix ../backup ../../networking/dials.nix ];

  options.homelab.switchboard = {
    gateway = {
      enable = lib.mkEnableOption "a Switchboard gateway with its runner";

      prefix = mkOption {
        type = types.strMatching "/[a-z0-9-]+";
        default = "/sb";
        description = ''
          The path on the front door for every project and kind of the gateway: <prefix>/<project>/mcp. The hub's
          check sees the same path, so it is also the path of `mcpBase`.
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
        default = if edge == null then null else "https://${lib.head edge.s.domains}${gw.prefix}";
        defaultText = lib.literalMD "https://<domain><prefix> of the front door's site whose `mcpAuth.hub.host` is this host, else null";
        example = "https://mcp.example.com/sb";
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
        description = "The host whose gateway the relay serves. Its relay API is http://<host>.labs.internal:<relayPort>, the port that host's gateway sets.";
      };

      secretsFile = mkOption {
        type = types.path;
        description = "sops file with the secret under `switchboard-relay-<gateway>`, shared with the gateway's VM.";
      };

      others = mkOption {
        type = types.attrsOf (types.submodule {
          options.secretsFile = mkOption {
            type = types.path;
            description = "As `secretsFile` above, for this gateway.";
          };
        });
        default = { };
        description = ''
          More gateways, by their host. A relay serves one, so each gets a relay of its own beside the first, with its own
          user, secret and deploy keys.
        '';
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
              # Every MCP request must carry a scope that holds its project: the edge's check gives one to each key
              # and each signed-in user (modules/services/web, mcpAuth).
              scopes = "required";
              portal = {
                listen = "0.0.0.0:${toString gw.portalPort}";
                # And the host itself, for root's scripts (rea-migrate). The sessions can't reach it (nftables below).
                trustedProxies = config.homelab.publish.proxies ++ [ "127.0.0.1" ];
                host = hostName;
                inherit (gw) publicNames;
              } // lib.optionalAttrs (gw.mcpBase != null) { inherit (gw) mcpBase; }
              // lib.optionalAttrs (kanidm != null) {
                # The check asks Kanidm about each OAuth token (Switchboard 0.9, docs/gateway.md 10.4), straight at its
                # VM: the router lets this host reach that (README.md).
                identity = {
                  inherit (edge.s.mcpAuth) issuer audience scope;
                  introspectionUrl = "https://${kanidm.domain}:${toString kanidm.port}/oauth2/token/introspect";
                };
              };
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

        # The profiles that a scope may open, as the front door defines them: the portal's scope forms tick them.
        services.switchboard.gateway.profiles = lib.mkIf (edge != null) edge.config.homelab.web.switchboardProfiles.${edge.name};

        homelab.publish.locations = {
          "${gw.prefix}/" = {
            inherit (gw) port;
            path = "/";
            # Decompiles, firmware unpacks and board routing take long.
            timeout = "1h";
          };
        };

        # The units' users can't reach the gateway's listeners over loopback, where the edge's check and the router
        # don't apply: Switchboard's own nftables rule (services.switchboard.runner.firewall, on by default).

        # Sessions' work that the relay has not pushed yet, and the samples.
        homelab.backup.paths = [ config.services.switchboard.gateway.settings.stateDir ];

        networking.firewall.allowedTCPPorts = ports;
      }

      (lib.mkIf (kanidm != null) {
        homelab.dials.${kanidm.host} = [ kanidm.port ];
        networking.hosts.${kanidm.address} = [ kanidm.domain ];
        # Its certificate is self-signed.
        systemd.services.switchboard-gateway.environment.SSL_CERT_FILE = "${kanidm.certificate}";
        # The router lets this host reach Kanidm, for the gateway alone: not for what a session runs.
        networking.nftables.tables.switchboard-kanidm = {
          family = "ip";
          content = ''
            chain output {
              type filter hook output priority 0; policy accept;
              ip daddr ${kanidm.address} meta skuid != switchboard reject
            }
          '';
        };
        # The build sandbox, which checks the rules, has no such user.
        networking.nftables.preCheckRuleset = ''
          sed -i 's|meta skuid != switchboard reject|meta skuid != nobody reject|' ruleset.conf
        '';
      })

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

    # The sessions' units have a MemoryMax, which doesn't count swap: without this a session past its cap would fill the
    # VM's zram (modules/virtual.nix) instead of being killed. The slice's limit holds for every unit in it.
    (lib.mkIf (config.services.switchboard.runner.enable || rr.enable) {
      systemd.slices.switchboard.sliceConfig.MemorySwapMax = 0;
    })

    (lib.mkIf cfg.relay.enable (lib.mkMerge [
      {
        services.switchboard.relay = {
          enable = true;
          secretFile = config.sops.secrets.switchboard-relay.path;
          settings = relaySettings cfg.relay.gateway "switchboard-relay";
        };
        homelab.dials.${cfg.relay.gateway} = [ (relayPortOf cfg.relay.gateway) ];

        sops.secrets.switchboard-relay = {
          sopsFile = cfg.relay.secretsFile;
          key = "switchboard-relay-${cfg.relay.gateway}";
          restartUnits = [ "switchboard-relay.service" ];
        };

        # The only copy of each project's deploy key.
        homelab.backup.paths = [ "/var/lib/switchboard-relay" ];
      }

      {
        assertions = [{
          assertion = !cfg.relay.others ? ${cfg.relay.gateway};
          message = "switchboard: relay.others has relay.gateway, which has a relay already";
        }];

        homelab.dials = lib.mapAttrs (g: _: [ (relayPortOf g) ]) cfg.relay.others;
        homelab.backup.paths = map (g: "/var/lib/${otherRelay g}") (lib.attrNames cfg.relay.others);

        sops.secrets = lib.mapAttrs'
          (g: r: lib.nameValuePair (otherRelay g) {
            sopsFile = r.secretsFile;
            key = otherRelay g;
            restartUnits = [ "${otherRelay g}.service" ];
          })
          cfg.relay.others;

        users.users = lib.mapAttrs' (g: _: lib.nameValuePair (otherRelay g) { isSystemUser = true; group = otherRelay g; }) cfg.relay.others;
        users.groups = lib.mapAttrs' (g: _: lib.nameValuePair (otherRelay g) { }) cfg.relay.others;

        # Upstream's unit with another config, user and state directory, so its sandbox is upstream's too.
        systemd.services = lib.mapAttrs'
          (g: _:
            let
              name = otherRelay g;
              first = config.systemd.services.switchboard-relay;
              settings = pkgs.writeText "${name}.json" (builtins.toJSON (relaySettings g name // {
                stateDir = "/var/lib/${name}";
                git = lib.getExe pkgs.git;
                secretFile = "/run/credentials/${name}.service/relay-secret";
              }));
              # Upstream checks the first one's config the same way.
              checked = pkgs.runCommandLocal "${name}-checked.json" { } ''
                ${lib.getExe config.services.switchboard.package} relay -check -config ${settings}
                cp ${settings} $out
              '';
            in
            lib.nameValuePair name {
              description = "Switchboard relay for ${g}";
              inherit (first) wantedBy after wants path;
              serviceConfig = first.serviceConfig // {
                ExecStart = "${lib.getExe config.services.switchboard.package} relay -config ${checked}";
                User = name;
                Group = name;
                StateDirectory = name;
                ReadWritePaths = [ "-/var/lib/${name}" ];
                LoadCredential = [ "relay-secret:${config.sops.secrets.${name}.path}" ];
              };
            })
          cfg.relay.others;
      }
    ]))
  ];
}
