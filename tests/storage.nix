self:
{ lib, ... }:

# modules/storage.nix as a storage server runs it, with stand-ins for its network card and disks: the shares' datasets,
# an Incus of its own with the shares in the VMs' profiles and no other directory of the host, snapshots, and a power cut.
{
  name = "storage";

  nodes.machine = { pkgs, ... }: {
    imports = [
      self.inputs.sops-nix.nixosModules.sops
      ../modules/storage.nix
      ../modules/disks/zfs.nix
      ../modules/networking/lan.nix
      ../modules/services/monitoring
      ../modules/system/deploy
      ../modules/system/secrets.nix
      # Only its pools are read, the script makes them.
      { options.disko.devices.zpool = lib.mkOption { default = { tank = { }; fast = { }; }; }; }
    ];

    # The flake's other hosts, as far as this one reads them: `photos` runs here, `elsewhere` in the cluster.
    _module.args.nodes = lib.mkForce {
      photos.config.homelab = {
        labs.address = "10.100.2.200";
        vm = { server = "machine"; cpus = 2; memory = "1GiB"; disk = "2GiB"; };
      };
      elsewhere.config.homelab = {
        labs.address = "10.100.2.201";
        vm.server = null;
      };
    };

    networking.hostId = "8425e349";
    # The test's disks have no entry in by-id, where real ones are looked up.
    boot.zfs.devNodes = "/dev";
    networking.nftables.enable = true;
    # No trunk here, only the uplink's name.
    homelab.lan = {
      enable = false;
      vlans.mgmt.domain = "test";
    };
    boot.kernelModules = [ "dummy" ];
    systemd.services.labs-uplink = {
      wantedBy = [ "incus.service" ];
      before = [ "incus.service" ];
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
      script = "${pkgs.iproute2}/bin/ip link add labs-uplink type dummy";
    };

    homelab.incus.members.storagePools.fast.source = "fast/vm";
    homelab.shares = {
      pool = "tank";
      sets = {
        photos = {
          quota = "200M";
          vms.photos.path = "/srv/photos";
        };
        films = {
          offsite = false;
          vms.photos = { path = "/srv/films"; readOnly = true; };
        };
      };
    };

    users.users.admin.isNormalUser = true;
    virtualisation = {
      emptyDiskImages = [ 1024 1024 1024 ];
      memorySize = 3072;
      cores = 2;
    };
  };

  testScript = builtins.readFile ./storage.py;
}
