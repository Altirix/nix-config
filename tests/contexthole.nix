self:
{ pkgs, lib, ... }:

# modules/decoy.nix as the trap and modules/services/contexthole as its dashboard: the log arrives, and neither machine
# reaches more than it should.
let
  keys = import (pkgs.path + "/nixos/tests/ssh-keys.nix") pkgs;
  common = [
    self.inputs.sops-nix.nixosModules.sops
    ../modules/services/monitoring
    ../modules/system/ci.nix
  ];
in
{
  name = "contexthole";

  node.specialArgs.inputs = self.inputs;

  nodes = {
    trap = {
      imports = common ++ [ ../modules/decoy.nix ];
      environment.etc.host-key = { source = keys.snakeOilPrivateKey; mode = "0600"; };
      services.openssh = {
        enable = true;
        hostKeys = [{ path = "/etc/host-key"; type = "ecdsa"; }];
      };
      services.contexthole = {
        maxDelay = "0s";
        send.keys = [ keys.snakeOilEd25519PublicKey ];
      };
    };

    dashboard = { nodes, ... }: {
      imports = common ++ [ ../modules/services/contexthole ];
      environment.etc.pull-key = { source = keys.snakeOilEd25519PrivateKey; mode = "0600"; };
      homelab.contexthole = {
        enable = true;
        trap = {
          address = nodes.trap.networking.primaryIPAddress;
          hostKey = keys.snakeOilPublicKey;
        };
      };
      sops.secrets = lib.mkForce { };
      services.contexthole.pull.keyFile = "/etc/pull-key";
      networking.timeServers = [ "192.0.2.1" ];
    };

    # Another machine next to them.
    other = {
      networking.firewall.enable = false;
      services.nginx = { enable = true; virtualHosts.default = { }; };
    };
  };

  testScript = { nodes, ... }: ''
    trap_ip = "${nodes.trap.networking.primaryIPAddress}"
    other_ip = "${nodes.other.networking.primaryIPAddress}"
    dashboard_ip = "${nodes.dashboard.networking.primaryIPAddress}"
  '' + builtins.readFile ./contexthole.py;
}
