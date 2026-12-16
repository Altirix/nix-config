# NixOS's NVMe: an ESP, then LUKS with LVM inside, swap for hibernation and a btrfs root. The Windows NVMe is not
# listed, disko never touches it.
{
  homelab.storage = {
    # Set the real id before the install: ls -l /dev/disk/by-id/ on the installer.
    disks.nixos = "nvme-REPLACE-WITH-THE-NIXOS-DRIVE-ID";
    boot = {
      disks = [ "nixos" ];
      filesystem = "btrfs";
      luks.enable = true;
      # At least the size of RAM (64 GB), the hibernation image goes here.
      swapSize = "64G";
      btrfs.subvolumes = {
        "@root".mountpoint = "/";
        "@nix".mountpoint = "/nix";
        "@var".mountpoint = "/var";
        "@home".mountpoint = "/home";
      };
    };
  };
}
