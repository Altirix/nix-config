{ config, lib, ... }:

# A trunk port carrying tagged VLANs, nothing untagged.
let
  cfg = config.homelab.lan;
  inherit (lib) mkOption types;

  vlan = types.submodule {
    options = {
      id = mkOption {
        type = types.ints.between 1 4094;
        description = "VLAN tag. Each VLAN needs its own id.";
      };

      address = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = ''
          Static host address on this VLAN in CIDR form. null: the VLAN is a bridge uplink only, the host never talks
          on it.
        '';
      };
      gateway = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Default gateway on this VLAN. null: no route.";
      };
      dns = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Name servers to use on this VLAN.";
      };
      domain = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Search domain for this VLAN. null: none.";
      };

      admin = mkOption {
        type = types.bool;
        default = false;
        description = "Open SSH and admin UIs on this VLAN. They are only reachable on admin VLANs.";
      };
    };
  };

  vlanNetwork = name: v:
    if v.address == null then {
      matchConfig.Name = name;
      networkConfig = {
        LinkLocalAddressing = "no";
        # Without this networkd pulls the uplink back out of the incus bridge on every (re)configure.
        KeepMaster = true;
      };
    } else {
      matchConfig.Name = name;
      address = [ v.address ];
      inherit (v) dns;
      networkConfig.DHCP = "no";
    }
    // lib.optionalAttrs (v.gateway != null) { routes = [{ Gateway = v.gateway; }]; }
    // lib.optionalAttrs (v.domain != null) { domains = [ v.domain ]; };
in
{
  options.homelab.lan = {
    enable = lib.mkEnableOption "VLAN trunk networking";

    interface = mkOption {
      type = types.str;
      description = "Physical trunk interface that carries the tagged VLANs.";
    };

    vlans = mkOption {
      type = types.attrsOf vlan;
      default = { };
      description = "Tagged VLANs on the trunk, keyed by interface name. IFNAMSIZ caps the names at 15 chars.";
    };

    adminInterfaces = mkOption {
      type = types.listOf types.str;
      readOnly = true;
      default = lib.attrNames (lib.filterAttrs (_: v: v.admin) cfg.vlans);
      description = "Read only. Names of the VLAN interfaces with admin set. The firewall opens SSH on them.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = lib.allUnique (lib.mapAttrsToList (_: v: v.id) cfg.vlans);
        message = "lan: every VLAN needs its own id";
      }
      {
        assertion = lib.all (name: lib.stringLength name <= 15) (lib.attrNames cfg.vlans);
        message = "lan: VLAN interface names are capped at 15 chars";
      }
    ];

    networking.nftables.enable = true;
    networking.firewall.enable = true;

    networking.useDHCP = false;
    networking.useNetworkd = true;
    systemd.network.enable = true;

    systemd.network.netdevs = lib.mapAttrs
      (name: v: {
        netdevConfig = {
          Kind = "vlan";
          Name = name;
        };
        vlanConfig.Id = v.id;
      })
      cfg.vlans;

    systemd.network.networks = lib.mapAttrs vlanNetwork cfg.vlans // {
      "lan" = {
        matchConfig.Name = cfg.interface;
        networkConfig = {
          DHCP = "no";
          LinkLocalAddressing = "no";
        };
        vlan = lib.attrNames cfg.vlans;
      };
    };

    networking.firewall.interfaces = lib.genAttrs cfg.adminInterfaces (_: {
      allowedTCPPorts = [ 22 ];
    });
  };
}
