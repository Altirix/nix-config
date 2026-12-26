# The root disk is modules/virtual.nix's.
{
  # The files, on a volume of their own (modules/services/files/README.md), formatted by hand. nofail so the VM still
  # boots for ssh, nothing serves without the volume.
  fileSystems."/srv/files" = {
    device = "/dev/disk/by-label/files-data";
    fsType = "ext4";
    options = [ "nofail" "prjquota" "nodev" "nosuid" "noexec" ];
  };
}
