{ config, lib, pkgs, utils, ... }:

# MCP servers, one systemd unit and port each. stdio servers are put behind mcp-proxy, which
# serves streamable HTTP on /mcp and SSE on /sse and shares one server process between all clients.
# There is no auth and no Host check. Every port is open on the VM, who reaches which is the router's call
# (README.md): a firewall on the VM is gone with root on it. Where each server connects to is logged
# (kernel, "mcp-egress <name>:") and goes to the monitoring VM with the journal.
#
# Presets for packaged servers live in servers/, every file there is imported. A preset sets
# defaults and never `enable`, the host turns it on:
#   homelab.mcp.servers.time = { command = lib.mkDefault (lib.getExe pkgs.mcp-server-time); port = lib.mkDefault 8106; };
# Anything else (LoadCredential, ReadWritePaths) goes straight into systemd.services."mcp-<name>".
# Tokens go in a sops template with restartUnits = [ "mcp-<name>.service" ] as `environmentFile`.
let
  cfg = config.homelab.mcp;
  inherit (lib) mkOption types;

  server = types.submodule ({ name, ... }: {
    options = {
      enable = lib.mkEnableOption "this MCP server";

      user = mkOption {
        type = types.strMatching "mcp-[a-z0-9-]+";
        default = "mcp-${name}";
        description = ''
          System user and group of the server, and its state directory /var/lib/<user>. Servers that share state
          share a user (the memory namespaces). The egress log names the user.
        '';
      };

      command = mkOption {
        type = types.str;
        description = "The server's executable.";
      };
      args = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Arguments for `command`.";
      };

      port = mkOption {
        type = types.port;
        description = ''
          TCP port of the server. It is opened in the firewall. For stdio servers, mcp-proxy listens on it.
        '';
      };

      transport = mkOption {
        type = types.enum [ "stdio" "http" ];
        default = "stdio";
        description = ''
          How the server talks MCP. "stdio" runs the command behind mcp-proxy. "http" servers listen on `port`
          themselves, so `args` must point them at that port and at 0.0.0.0.
        '';
      };

      environment = mkOption {
        type = types.attrsOf types.str;
        default = { };
        description = "Environment variables for the server. Put tokens in `environmentFile` instead.";
      };

      environmentFile = mkOption {
        type = types.nullOr types.path;
        default = null;
        description = ''
          File with KEY=value lines for tokens, usually a sops template. It keeps them out of the nix store. Null
          means no file.
        '';
      };

      path = mkOption {
        type = types.listOf types.package;
        default = [ ];
        description = "Extra packages on the server's PATH, for example git or node.";
      };
      localPorts = mkOption {
        type = types.listOf types.port;
        default = [ ];
        description = ''
          Ports on this VM that the server may connect to, for a backend of its own (SearXNG for searxng).
          Otherwise a server only reaches other hosts, never another server or a browser's display on this VM.
        '';
      };
      public = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Publish the server at /<name>/mcp (homelab.publish) for a front door to serve (mcp.peacocks.me). Use it for
          low-risk servers, or for servers whose risky tools `edgeDeny` removes. The router must also let the edge
          in on the server's port.
        '';
      };
      # /mcp/ for a server that redirects /mcp there (Starlette's mounts do), whose redirect would drop the front
      # door's prefix.
      endpoint = mkOption {
        type = types.str;
        default = "/mcp";
        description = "The path where the server itself answers MCP. The front door connects to this path.";
      };
      edgeDeny = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = ''
          Tools that the front door (agentgateway) refuses and removes from the tool list when the server is public.
          Clients that reach the server directly (the LAN) still have them.
        '';
      };
      timeout = mkOption {
        type = types.strMatching "[0-9]+[smh]";
        default = "1h";
        description = ''
          How long the front door waits for an answer, and for each part of a streamed one, when the server is
          public. Long for servers whose tools take long (KiCad, REA), minutes for quick ones.
        '';
      };
      maxBodySize = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "The largest request the front door takes for the server, e.g. \"16m\". null uses the site's.";
      };
      requestsPerMinute = mkOption {
        type = types.nullOr types.ints.positive;
        default = 120;
        description = ''
          Requests each client of the front door may make to the server in a minute (agentgateway, a JSON-RPC error
          past it). null: no limit.
        '';
      };
      profile = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "docs";
        description = ''
          The front door's `mcpAuth` profile that holds the server when it is public (homelab.web): a Switchboard
          scope that opens the profile opens the server. null: no profile, no scope opens it.
        '';
      };
      publishAt = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = ''
          Path where the server is published, for example /time/mcp. Null means
          /<name>/mcp.
        '';
      };
    };
  });

  enabled = lib.filterAttrs (_: s: s.enable) cfg.servers;
  ports = map (s: s.port);
  # The servers' users, each once.
  users = lib.unique (map (s: s.user) (lib.attrValues enabled) ++ cfg.egressUsers);

  presets = lib.attrNames (lib.filterAttrs (name: type: type == "regular" && lib.hasSuffix ".nix" name)
    (builtins.readDir ./servers));

  proxy = [ (lib.getExe pkgs.mcp-proxy) "--host" "0.0.0.0" "--port" ];

  # The ports the kernel hands out, pinned (net.ipv4.ip_local_port_range): servers may reach their own processes on
  # these over loopback (config/egress.nft), so nothing listening here for good may be among them.
  ephemeral = { from = 32768; to = 60999; };
in
{
  imports = [ ../web/publish.nix ] ++ map (name: ./servers/${name}) presets;

  options.homelab.mcp = {
    egressUsers = mkOption {
      type = types.listOf (types.strMatching "mcp-[a-z0-9-]+");
      default = [ ];
      internal = true;
      description = ''
        Users of servers that run outside `servers`, in Switchboard's units (servers/playwright.nix): their
        connections are logged like a server's, and they can't reach this host's ports.
      '';
    };

    servers = mkOption {
      type = types.attrsOf server;
      default = { };
      description = ''
        MCP servers, by name. Each one gets its own systemd unit (mcp-<name>), system user and port. Presets in
        servers/ set defaults, the host sets `enable`.
      '';
    };
  };

  config = lib.mkIf (enabled != { }) {
    assertions = [
      {
        assertion = lib.allUnique (ports (lib.attrValues enabled));
        message = "mcp: every enabled server needs its own port";
      }
      {
        assertion = lib.all (p: p < ephemeral.from || p > ephemeral.to)
          (ports (lib.attrValues enabled) ++ lib.concatMap (s: s.localPorts) (lib.attrValues enabled));
        message = "mcp: servers' ports and localPorts stay out of ${toString ephemeral.from}-${toString ephemeral.to}, the ones the kernel hands out";
      }
    ];

    systemd.services = lib.mapAttrs'
      (name: s: lib.nameValuePair "mcp-${name}" {
        description = "MCP server ${name}";
        wantedBy = [ "multi-user.target" ];
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        inherit (s) path;
        # mcp-proxy only hands the server the environment with --pass-environment.
        environment = { HOME = "/var/lib/${s.user}"; } // s.environment;
        serviceConfig = {
          ExecStart = utils.escapeSystemdExecArgs (if s.transport == "stdio"
          then proxy ++ [ (toString s.port) "--pass-environment" "--" s.command ] ++ s.args
          else [ s.command ] ++ s.args);
          EnvironmentFile = lib.mkIf (s.environmentFile != null) s.environmentFile;
          Restart = "on-failure";
          RestartSec = 5;

          # Each server is its own user (named in the egress log) with a private home for caches and state.
          User = s.user;
          Group = s.user;
          StateDirectory = s.user;
          WorkingDirectory = "/var/lib/${s.user}";
        } // import ./hardening.nix;
      })
      enabled;

    users.users = lib.genAttrs users (user: {
      isSystemUser = true;
      group = user;
    });
    users.groups = lib.genAttrs users (_: { });

    networking.firewall.allowedTCPPorts = ports (lib.attrValues enabled);

    # Where each server connects to (config/egress.nft).
    networking.nftables.tables.mcp-egress = {
      family = "inet";
      content = builtins.replaceStrings [ "@servers@" "@users@" "@backends@" "@ephemeral@" ]
        [
          (lib.concatMapStrings
            (user: builtins.replaceStrings [ "@name@" ] [ (lib.removePrefix "mcp-" user) ] (builtins.readFile ./config/egress-server.nft))
            users)
          (lib.concatMapStringsSep ", " (user: ''"${user}"'') users)
          (
            let local = lib.concatLists (lib.mapAttrsToList (_: s: map (port: ''"${s.user}" . ${toString port}'') s.localPorts) enabled);
            in lib.optionalString (local != [ ]) "elements = { ${lib.concatStringsSep ", " local} }"
          )
          "${toString ephemeral.from}-${toString ephemeral.to}"
        ]
        (builtins.readFile ./config/egress.nft);
    };
    boot.kernel.sysctl."net.ipv4.ip_local_port_range" = "${toString ephemeral.from} ${toString ephemeral.to}";

    # The build's ruleset check has none of these users.
    networking.nftables.preCheckRuleset = ''
      sed 's/"mcp-[a-z0-9-]*"/root/g' -i ruleset.conf
    '';

    homelab.publish.locations = lib.mapAttrs'
      (name: s: lib.nameValuePair (if s.publishAt != null then s.publishAt else "/${name}/mcp") {
        inherit (s) port;
        path = s.endpoint;
        mcp = true;
        deny = s.edgeDeny;
        inherit (s) profile timeout maxBodySize requestsPerMinute;
      })
      (lib.filterAttrs (_: s: s.public) enabled);
  };
}
