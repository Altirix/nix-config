# Not built without a default.nix (modules/services/shares/README.md, Set up a storage server).
let
  hdds = [ "hdd1" "hdd2" "hdd3" "hdd4" "hdd5" "hdd6" "hdd7" "hdd8" ];
in
{
  homelab.storage = {
    # The names in /dev/disk/by-id. Replace each FILL-IN before the install.
    disks = {
      # Motherboard SATA.
      boot1 = "ata-FILL-IN-boot1"; # 200GB
      boot2 = "ata-FILL-IN-boot2"; # 200GB
      # SAS HBA (9305).
      ssd1 = "wwn-FILL-IN-ssd1"; # 1.92TB
      ssd2 = "wwn-FILL-IN-ssd2"; # 1.92TB
      ssd3 = "wwn-FILL-IN-ssd3"; # 800GB
      ssd4 = "wwn-FILL-IN-ssd4"; # 800GB
      ssd5 = "wwn-FILL-IN-ssd5"; # 800GB
      ssd6 = "wwn-FILL-IN-ssd6"; # 800GB
      ssd7 = "wwn-FILL-IN-ssd7"; # 800GB
      ssd8 = "wwn-FILL-IN-ssd8"; # 800GB
      hdd1 = "wwn-FILL-IN-hdd1"; # 6TB
      hdd2 = "wwn-FILL-IN-hdd2"; # 6TB
      hdd3 = "wwn-FILL-IN-hdd3"; # 6TB
      hdd4 = "wwn-FILL-IN-hdd4"; # 6TB
      hdd5 = "wwn-FILL-IN-hdd5"; # 6TB
      hdd6 = "wwn-FILL-IN-hdd6"; # 6TB
      hdd7 = "wwn-FILL-IN-hdd7"; # 6TB
      hdd8 = "wwn-FILL-IN-hdd8"; # 6TB
    };

    # Durable for one disk lost.
    boot = {
      disks = [ "boot1" "boot2" ];
      filesystem = "zfs";
    };

    pools = {
      # Durable for any two disks lost: a 6TB disk takes most of a day to rebuild, under load on the others.
      tank.vdevs = [{ mode = "raidz2"; members = hdds; }];

      # The VMs' disks and databases. Durable for one disk lost in each pair.
      fast = {
        vdevs = [
          { mode = "mirror"; members = [ "ssd1" "ssd2" ]; }
          { mode = "mirror"; members = [ "ssd3" "ssd4" ]; }
          { mode = "mirror"; members = [ "ssd5" "ssd6" ]; }
          { mode = "mirror"; members = [ "ssd7" "ssd8" ]; }
        ];
        rootFsOptions.dnodesize = "auto";
        datasets.vm = {
          mountpoint = "/mnt/vm";
          mountOptions = [ "nofail" ];
          options.recordsize = "16K";
        };
      };
    };
  };

  # Incus takes over this dataset.
  homelab.incus.members.storagePools.fast.source = "fast/vm";

  # Of 64 GiB. The rest is for the VMs.
  homelab.zfs.arcMax = 24 * 1024 * 1024 * 1024;

  # Shares are added with the VMs that use them.
  homelab.shares = {
    pool = "tank";
    sets.github-mirror = {
      vms.github-mirror.path = "/srv/github-mirror";
      quota = "500G";
    };
    sets.photos = {
      vms.immich.path = "/srv/photos";
      quota = "8T";
    };
  };
}
