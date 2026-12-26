self:
{ lib, pkgs, ... }:

# modules/services/firmware as hosts/virtual/files runs it, behind modules/services/web as the edge has its site, with
# invented files: from the inbox to the index and to whoever has a key, and our builds from recorded differences. Beside
# it a second section by configuration alone, which the firmware services can't see and the internet can't reach.
{
  name = "firmware";

  # The module allows 7zz with rar (homelab.unfree.allow).
  node.pkgsReadOnly = false;

  nodes = {
    edge = { nodes, ... }: {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/services/monitoring
        ../modules/services/web
      ];
      # As on the real host: modules/packages.nix.
      _module.args.homelabPackages = self.inputs.nix-packages.packages.x86_64-linux;

      # As in hosts/edge/ionos-de/services.nix.
      homelab.web = {
        enable = true;
        sites.firmware = {
          domains = [ "firmware.test" ];
          https = true;
          upstream = "http://${nodes.files.homelab.labs.address}:${toString nodes.files.homelab.firmware.port}";
        };
      };
    };

    files = { config, nodes, ... }: {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/system/unfree.nix
        ../modules/services/monitoring
        ../modules/services/files
        ../modules/services/firmware
        # Only the address from modules/networking/labs.nix, whose routes are for incus, not the test network.
        { options.homelab.labs.address = lib.mkOption { type = lib.types.str; }; }
      ];
      _module.args.homelabPackages = self.inputs.nix-packages.packages.x86_64-linux;

      homelab.labs.address = config.networking.primaryIPAddress;
      # For its textfile directory.
      homelab.monitoring.metrics.enable = true;
      homelab.files = {
        enable = true;
        trustedProxies = [ nodes.edge.networking.primaryIPAddress ];
        size = 1;
        sections.manuals = { id = 971; size = 1; };
        smb = {
          users = [ "altirix" ];
          networks = [ "${nodes.home.networking.primaryIPAddress}/32" ];
        };
      };
      homelab.firmware = {
        enable = true;
        size = 1;
        settle = 20;
        gitUrl = "http://127.0.0.1:8000/git";
      };
      # The test starts them.
      systemd.timers = lib.genAttrs [ "firmware-ingest" "firmware-publish" "firmware-refused" ] (_: { enable = false; });

      # A volume of its own, made as the README says. Sparse, and larger than the sections, so a full one is its quota.
      virtualisation.emptyDiskImages = [ 4096 ];
      virtualisation.fileSystems."/srv/files" = {
        device = "/dev/disk/by-label/files-data";
        fsType = "ext4";
        options = [ "nofail" "prjquota" "nodev" "nosuid" "noexec" ];
      };
      systemd.services.make-volume = {
        wantedBy = [ "srv-files.mount" ];
        before = [ "srv-files.mount" ];
        unitConfig.DefaultDependencies = false;
        serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
        path = [ pkgs.e2fsprogs ];
        script = "mkfs.ext4 -q -m 0 -O quota,project -E quotatype=prjquota -L files-data /dev/vdb";
      };

      # GitHub.
      environment.systemPackages = [ pkgs.git ];
      systemd.services.github = {
        wantedBy = [ "multi-user.target" ];
        path = [ pkgs.git ];
        serviceConfig.ExecStart = "${lib.getExe pkgs.python3} ${./github-mirror-api.py} /srv/github/octocat";
      };
    };

    # A PC at home, and an agent on the internet.
    home = { nodes, ... }: {
      environment.systemPackages = [ pkgs.curl pkgs.samba pkgs._7zz ];
      networking.hosts.${nodes.edge.networking.primaryIPAddress} = [ "firmware.test" ];
    };
  };

  # The script reads this value, the rest is in firmware.py.
  testScript = { nodes, ... }: ''
    address = "${nodes.files.networking.primaryIPAddress}"
  '' + builtins.readFile ./firmware.py;
}
