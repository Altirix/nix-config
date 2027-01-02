self:
{ pkgs, lib, ... }:

# modules/decoy.nix as the trap and modules/services/contexthole as its dashboard: the log arrives, and neither machine
# reaches more than it should, also with somebody on the trap.
let
  keys = import (pkgs.path + "/nixos/tests/ssh-keys.nix") pkgs;
  common = [
    self.inputs.sops-nix.nixosModules.sops
    ../modules/services/monitoring
    ../modules/system/ci.nix
    ../modules/system/tools.nix
  ];
in
{
  name = "contexthole";

  node.specialArgs.inputs = self.inputs;

  nodes = {
    trap = {
      imports = common ++ [ ../modules/decoy.nix ../modules/system/ssh.nix ];
      users.users.admin = { isNormalUser = true; extraGroups = [ "wheel" ]; };
      security.sudo.wheelNeedsPassword = false;
      homelab.decoy.adminKeys = [ keys.snakeOilPublicKey ];
      # The smallest server it has to run on, and curl for the test.
      virtualisation.memorySize = 1024;
      environment.systemPackages = [ pkgs.curl ];
      environment.etc.host-key = { source = keys.snakeOilPrivateKey; mode = "0600"; };
      services.openssh.hostKeys = [{ path = "/etc/host-key"; type = "ecdsa"; }];
      services.contexthole = {
        maxDelay = "0s";
        send.keys = [ keys.snakeOilEd25519PublicKey ];
      };
    };

    dashboard = { nodes, ... }: {
      imports = common ++ [ ../modules/services/contexthole ../modules/system/deploy ];
      environment.etc.pull-key = { source = keys.snakeOilEd25519PrivateKey; mode = "0600"; };
      homelab.contexthole = {
        enable = true;
        statusReader = nodes.other.networking.primaryIPAddress;
        trap = {
          address = nodes.trap.networking.primaryIPAddress;
          hostKey = keys.snakeOilPublicKey;
        };
      };
      sops.secrets = lib.mkForce { };
      services.contexthole.pull.keyFile = "/etc/pull-key";
      networking.timeServers = [ "192.0.2.1" ];
    };

    # Another machine next to them. It also has the address where a cloud keeps its metadata and its clock.
    other = { pkgs, ... }: {
      environment.etc.admin-key = { source = keys.snakeOilPrivateKey; mode = "0600"; };
      environment.systemPackages = [ pkgs.socat ];
      networking.firewall.enable = false;
      services.nginx = { enable = true; virtualHosts.default = { }; };
    };
  };

  testScript = { nodes, ... }: ''
    trap_ip = "${nodes.trap.networking.primaryIPAddress}"
    other_ip = "${nodes.other.networking.primaryIPAddress}"
    dashboard_ip = "${nodes.dashboard.networking.primaryIPAddress}"
    shared_key = "${lib.head (lib.splitString "\n" (builtins.readFile ../modules/system/keys/admin/desktop.pub))}"
  '' + builtins.readFile ./contexthole.py;
}
