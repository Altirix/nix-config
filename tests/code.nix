self:
{ lib, pkgs, ... }:

# modules/services/code as hosts/virtual/dev runs it, behind modules/services/web as the edge runs its site: T3 Code
# refuses a browser that has not paired, pairs with a token from `t3 auth pairing create`, and then serves its
# websocket, both through the front door (https, the site's name) and straight on the host's port 80 (the LAN). The
# agent CLIs are on its PATH.
let
  site = "code.test";
  pair = pkgs.writers.writePython3Bin "t3-pair" { libraries = [ pkgs.python3Packages.websockets ]; flakeIgnore = [ "E501" ]; }
    (builtins.readFile ./t3-pair.py);
in
{
  name = "code";

  # The module allows its unfree agents (claude-code, antigravity-cli) with nixpkgs.config (homelab.unfree.allow).
  node.pkgsReadOnly = false;

  nodes = {
    edge = {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/services/monitoring
        ../modules/services/web
      ];
      # As on the real host: modules/packages.nix.
      _module.args.homelabPackages = self.inputs.nix-packages.packages.x86_64-linux;

      # As hosts/edge/ionos-de/services.nix has it, without the sign-in (no Kanidm here). ACME can't reach Let's
      # Encrypt here, nginx serves the placeholder certificate it makes first.
      homelab.web = {
        enable = true;
        sites.code = {
          domains = [ site ];
          https = true;
          from = [ "dev" ];
        };
      };
    };

    dev = { config, ... }: {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/services/code
        # Only the address from modules/networking/labs.nix, whose routes are for incus, not the test network.
        { options.homelab.labs.address = lib.mkOption { type = lib.types.str; }; }
      ];

      homelab.labs.address = config.networking.primaryIPAddress;
      homelab.code.enable = true;

      virtualisation.memorySize = 2048;
      virtualisation.cores = 2;
    };

    client = { nodes, ... }: {
      environment.systemPackages = [ pkgs.curl pkgs.jq pair ];
      networking.hosts.${nodes.edge.networking.primaryIPAddress} = [ site ];
    };
  };

  # The script reads these values, the rest is in code.py.
  testScript = { nodes, ... }: ''
    site = "${site}"
    agents = ${builtins.toJSON (map lib.getExe nodes.dev.homelab.code.agents)}
  '' + builtins.readFile ./code.py;
}
