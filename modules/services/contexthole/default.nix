{ config, inputs, lib, ... }:

# The dashboard of a ContextHole trap that runs outside the lab (modules/decoy.nix). It copies the trap's log over SSH
# and the trap never connects in. The log is text that attackers wrote, so this machine reaches the trap and the
# router's clock and nothing else. Its own firewall says so here, the router says so for the zone: README.md.
let
  cfg = config.homelab.contexthole;
  pull = config.services.contexthole.pull;
  ready = cfg.trap.address != null;
in
{
  imports = [ inputs.nix-packages.nixosModules.contexthole ];

  options.homelab.contexthole = {
    enable = lib.mkEnableOption "the dashboard of a ContextHole trap on another machine";
    trap = {
      address = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = ''
          Public IP address of the trap. This repo is public, so the value never goes in it (README.md, Private
          values). null: the machine is locked down and the dashboard does not run yet.
        '';
      };
      hostKey = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Public host key of the trap's real SSH server. No other key is accepted. As private as the address.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [{
      assertion = ready == (cfg.trap.hostKey != null);
      message = "homelab.contexthole.trap needs both address and hostKey, or neither";
    }];

    services.contexthole = lib.mkIf ready {
      enable = true;
      # Loopback: people look at it through an SSH tunnel.
      dashboardListen = "127.0.0.1:9090";
      pull = {
        inherit (cfg.trap) address hostKey;
        # A default, so that the test can bring a key without sops.
        keyFile = lib.mkDefault config.sops.secrets.contexthole-pull-key.path;
      };
    };
    sops.secrets = lib.mkIf ready { contexthole-pull-key = { }; };

    # Nothing it holds goes to other machines of the lab.
    homelab.monitoring.shipTo = null;
    # CI pushes what it builds to a public cache, and the system holds the trap's address.
    homelab.ci.build = false;

    networking.nftables.enable = true;
    networking.nftables.tables.contexthole-machine = {
      family = "inet";
      content = ''
        chain output {
          type filter hook output priority filter; policy drop;
          oifname "lo" accept
          ct state established,related accept
          meta l4proto ipv6-icmp accept
          ${lib.concatMapStringsSep "\n    " (server: "ip daddr ${server} udp dport 123 accept") config.networking.timeServers}
          ${lib.optionalString ready "${if lib.hasInfix ":" cfg.trap.address then "ip6" else "ip"} daddr ${cfg.trap.address} tcp dport ${toString pull.port} accept"}
        }
      '';
    };
  };
}
