self:
{ lib, pkgs, ... }:

# modules/services/files as hosts/virtual/files runs it, behind modules/services/web as the edge runs its sites: one set
# of files over SMB from home and on the web, the public folder for anyone to read and nothing more, and no way to the
# web servers but the front door. The sign-in in front of the private site is modules/services/web's (tests/web.nix).
{
  name = "files";

  nodes = {
    edge = { nodes, ... }: {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/services/monitoring
        ../modules/services/web
      ];
      # As on the real host: modules/packages.nix.
      _module.args.homelabPackages = self.inputs.nix-packages.packages.x86_64-linux;

      # As hosts/edge/ionos-de/services.nix has them, but for the private site's `sso`. ACME can't reach Let's Encrypt
      # here, nginx serves the placeholder certificate it makes first.
      homelab.web = {
        enable = true;
        sites = {
          files = {
            domains = [ "files.test" ];
            https = true;
            from = [ "files" ];
          };
          share = {
            domains = [ "share.test" ];
            https = true;
            upstream = "http://${nodes.files.homelab.labs.address}:${toString nodes.files.homelab.files.publicPort}";
          };
        };
      };
      environment.systemPackages = [ pkgs.curl pkgs.samba ];
    };

    files = { config, nodes, ... }: {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/services/files
        # Only the address from modules/networking/labs.nix, whose routes are for incus, not the test network.
        { options.homelab.labs.address = lib.mkOption { type = lib.types.str; }; }
      ];

      homelab.labs.address = config.networking.primaryIPAddress;
      homelab.files = {
        enable = true;
        trustedProxies = [ nodes.edge.networking.primaryIPAddress ];
        smb = {
          users = [ "altirix" ];
          networks = [ "${nodes.home.networking.primaryIPAddress}/32" ];
        };
      };

      # A volume of its own, as on the real host.
      virtualisation.emptyDiskImages = [ 512 ];
      virtualisation.fileSystems."/srv/files" = {
        device = "/dev/vdb";
        fsType = "ext4";
        autoFormat = true;
        options = [ "nofail" "nodev" "nosuid" "noexec" ];
      };
    };

    # A PC at home.
    home = { nodes, ... }: {
      environment.systemPackages = [ pkgs.curl pkgs.samba ];
      networking.hosts.${nodes.edge.networking.primaryIPAddress} = [ "files.test" "share.test" ];
    };
  };

  # The script reads this value, the rest is in files.py.
  testScript = { nodes, ... }: ''
    address = "${nodes.files.networking.primaryIPAddress}"
  '' + builtins.readFile ./files.py;
}
