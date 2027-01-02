{ config, lib, ... }:

# Web apps that share a VM, its Caddy and its PostgreSQL, kept apart: what a broken one could still do to its neighbours
# beyond its own sandbox (README.md). An app's module names its units and its port here (balance, finance).
let
  cfg = config.homelab.isolate;
  inherit (lib) mkOption types;

  sliceOf = name: "system-${name}";
  perApp = f: lib.mkMerge (lib.mapAttrsToList f cfg);
  roles = lib.concatLists (lib.mapAttrsToList (_: a: map (role: { inherit role; inherit (a) databaseConnections; }) a.users) cfg);
in
{
  options.homelab.isolate = mkOption {
    type = types.attrsOf (types.submodule {
      options = {
        users = mkOption {
          type = types.nonEmptyListOf types.str;
          description = "The system users of the app, who are its PostgreSQL roles too.";
        };
        api = mkOption {
          type = types.str;
          description = "The unit that listens on `port`, without .service.";
        };
        port = mkOption {
          type = types.port;
          description = "The loopback port that Caddy reaches the app on.";
        };
        units = mkOption {
          type = types.listOf types.str;
          default = [ ];
          description = "The app's other units, without .service. They listen on no port.";
        };
        memory = mkOption {
          type = types.str;
          example = "1G";
          description = "The most memory all units of the app hold together. Past it, the kernel stops one of them, not a neighbour.";
        };
        databaseConnections = mkOption {
          type = types.ints.positive;
          default = 30;
          description = "Connections to PostgreSQL that each of `users` may hold. The server takes 100 from all together.";
        };
      };
    });
    default = { };
    description = "The apps of this host to keep apart, by name.";
  };

  config = lib.mkIf (cfg != { }) {
    systemd.slices = perApp (name: a: {
      ${sliceOf name} = {
        description = "All units of ${name}";
        sliceConfig = {
          MemoryMax = a.memory;
          MemorySwapMax = "256M";
          TasksMax = 256;
        };
      };
    });

    systemd.services = lib.mkMerge [
      (perApp (name: a: lib.genAttrs ([ a.api ] ++ a.units) (unit: {
        serviceConfig = {
          Slice = "${sliceOf name}.slice";
          # An app only needs the internet: Kanidm is there too, through the edge.
          IPAddressDeny = [ "10.0.0.0/8" "172.16.0.0/12" "192.168.0.0/16" "169.254.0.0/16" "fc00::/7" "fe80::/10" ];
          # Not the port of a neighbour that is down: Caddy would send it that one's visitors.
          SocketBindDeny = "any";
          SocketBindAllow = lib.mkIf (unit == a.api) "tcp:${toString a.port}";
          InaccessiblePaths = [ "-/run/dbus" ];
        };
      })))
      {
        postgresql-setup.script = lib.mkAfter ''
          # Every role may connect to these two and make temporary tables there.
          psql -tAc 'REVOKE CONNECT, TEMPORARY ON DATABASE postgres, template1 FROM PUBLIC'
          ${lib.concatMapStrings (r: ''
            psql -tAc 'ALTER ROLE "${r.role}" CONNECTION LIMIT ${toString r.databaseConnections}'
            psql -tAc "ALTER ROLE \"${r.role}\" SET temp_file_limit = '1GB'"
          '') roles}
        '';

        # It passes every app's visitors on, so it gets a sandbox as strict as theirs. One capability, for port 80.
        caddy.serviceConfig = import ../mcp/hardening.nix // {
          AmbientCapabilities = "CAP_NET_BIND_SERVICE";
          CapabilityBoundingSet = lib.mkForce "CAP_NET_BIND_SERVICE";
          UMask = "0077";
          SystemCallFilter = [ "@system-service" "~@privileged" ];
          SystemCallErrorNumber = "EPERM";
        };
      }
    ];

    # Its admin port takes a new config from any process of the host, without a password. A change of the config
    # restarts Caddy instead.
    services.caddy = {
      enableReload = false;
      globalConfig = "admin off";
    };

    # Only the socket, where the system user says who connects.
    services.postgresql.settings.listen_addresses = lib.mkForce "";

    # On loopback, an app opens connections to its own port only (its start asks if it is up): not to a neighbour, also
    # not through Caddy, and not to the exporters.
    networking.nftables = {
      tables.isolate = {
        family = "inet";
        content = ''
          chain output {
            type filter hook output priority filter; policy accept;
            ${lib.concatStringsSep "\n  " (lib.mapAttrsToList (_: a:
              let from = ''oifname "lo" meta skuid { ${lib.concatMapStringsSep ", " (u: ''"${u}"'') a.users} }''; in ''
                ${from} meta l4proto udp reject
                ${from} tcp dport != ${toString a.port} tcp flags & (fin | syn | rst | ack) == syn reject with tcp reset
              '') cfg)}
          }
        '';
      };
      # The build checks the rules where these users do not exist.
      preCheckRuleset = ''
        sed -i -E 's/meta skuid \{[^}]*\}/meta skuid 0/' ruleset.conf
      '';
    };
    assertions = [{
      assertion = config.networking.nftables.enable && config.networking.firewall.enable;
      message = "homelab.isolate needs networking.nftables and networking.firewall";
    }];
  };
}
