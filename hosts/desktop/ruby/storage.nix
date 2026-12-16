# The layout is modules/desktop.nix. Set the real id before the install: ls -l /dev/disk/by-id/ on the installer.
{
  homelab.storage = {
    disks.nixos = "nvme-REPLACE-WITH-THE-NIXOS-DRIVE-ID";
    # 16 GB of RAM.
    boot.swapSize = "16G";
  };
}
