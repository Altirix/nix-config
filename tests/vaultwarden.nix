self:
{ lib, pkgs, ... }:

# modules/services/vaultwarden as hosts/virtual/vault runs it, behind modules/services/web as the edge runs its site: a
# device on the site's `allow` list gets in and a stranger does not, only the edge reaches the port, an account needs an
# invitation, and an item comes back with the restore in the module's README. The device speaks the apps' API with made
# up ciphertext, the server never looks inside it.
let
  site = "vault.test";
  repository = "/srv/restic";
in
{
  name = "vaultwarden";

  nodes = {
    edge = { nodes, ... }: {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/services/monitoring
        ../modules/services/web
      ];
      # As on the real host: modules/packages.nix.
      _module.args.homelabPackages = self.inputs.nix-packages.packages.x86_64-linux;

      # ACME can't reach Let's Encrypt here, nginx serves the placeholder certificate it makes first.
      homelab.web = {
        enable = true;
        sites.vault = {
          domains = [ site ];
          https = true;
          from = [ "vault" ];
          allow = [ "${nodes.device.networking.primaryIPAddress}/32" ];
        };
      };
    };

    vault = { config, nodes, ... }: {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/services/monitoring
        ../modules/services/vaultwarden
        # Only the address from modules/networking/labs.nix, whose routes are for incus, not the test network.
        { options.homelab.labs.address = lib.mkOption { type = lib.types.str; }; }
      ];

      homelab.labs.address = config.networking.primaryIPAddress;
      homelab.vaultwarden = {
        enable = true;
        url = "https://${site}";
        trustedProxies = [ nodes.edge.networking.primaryIPAddress ];
      };
      homelab.backup = {
        enable = true;
        inherit repository;
        # sops on the hosts.
        passwordFile = "${pkgs.writeText "backup-password" "test-backup-password"}";
      };
      environment.systemPackages = [ pkgs.sqlite ];
    };

    device = { nodes, ... }: {
      environment.systemPackages = [ pkgs.curl ];
      networking.hosts.${nodes.edge.networking.primaryIPAddress} = [ site ];
    };
    stranger = { nodes, ... }: {
      environment.systemPackages = [ pkgs.curl ];
      networking.hosts.${nodes.edge.networking.primaryIPAddress} = [ site ];
    };
  };

  # The script reads this value, the rest is in vaultwarden.py.
  testScript = ''
    site = "${site}"
  '' + builtins.readFile ./vaultwarden.py;
}
