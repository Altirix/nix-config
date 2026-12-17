self:
{ lib, pkgs, ... }:

# modules/services/balance as hosts/virtual/balance runs it, behind modules/services/web as the edge runs its site:
# the web app and the API through the front door, a group made by the operator opened with its link, the live stream
# passed on as it comes, the public demo group open to a stranger, and the API limiting each client by its own address,
# two proxies away.
let
  site = "balance.test";
in
{
  name = "balance";

  # modules/services/balance takes Balance's module from the nix-packages input.
  node.specialArgs.inputs = self.inputs;

  nodes = {
    edge = {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/services/monitoring
        ../modules/services/web
      ];
      # As on the real host: modules/packages.nix.
      _module.args.homelabPackages = self.inputs.nix-packages.packages.x86_64-linux;

      # As hosts/edge/ionos-de/services.nix has it. ACME can't reach Let's Encrypt here, nginx serves the placeholder
      # certificate it makes first.
      homelab.web = {
        enable = true;
        sites.balance = {
          domains = [ site ];
          https = true;
          from = [ "balance" ];
        };
      };
    };

    balance = { config, nodes, ... }: {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/services/balance
        # Only the address from modules/networking/labs.nix, whose routes are for incus, not the test network.
        { options.homelab.labs.address = lib.mkOption { type = lib.types.str; }; }
      ];

      homelab.labs.address = config.networking.primaryIPAddress;
      homelab.balance = {
        enable = true;
        url = "https://${site}";
        trustedProxies = [ nodes.edge.networking.primaryIPAddress ];
      };

      services.balance = {
        # As on the real host.
        demo.enable = true;
        # The test network has no internet, the worker would ask for exchange rates.
        rates.enable = false;
      };

      # Without KVM, initdb and the API's start outlast their timeouts.
      systemd.services.postgresql.serviceConfig.TimeoutStartSec = "15min";
      systemd.services.balance-api.serviceConfig.TimeoutStartSec = lib.mkForce "15min";

      virtualisation.memorySize = 2048;
      virtualisation.cores = 2;
    };

    # Two people, each at an address of their own.
    ana = { nodes, ... }: {
      environment.systemPackages = [ pkgs.curl pkgs.jq ];
      networking.hosts.${nodes.edge.networking.primaryIPAddress} = [ site ];
    };
    ben = { nodes, ... }: {
      environment.systemPackages = [ pkgs.curl ];
      networking.hosts.${nodes.edge.networking.primaryIPAddress} = [ site ];
    };
  };

  # The script reads this value, the rest is in balance.py.
  testScript = ''
    site = "${site}"
  '' + builtins.readFile ./balance.py;
}
