# The root disk is modules/virtual.nix's.
{
  # REA's projects (/var/lib/rea) on the rea-data volume, which restoring the VM's snapshot leaves alone.
  # Formatted by hand (modules/services/mcp/README.md), REA and nginx won't start without it, nofail so the VM
  # still boots for ssh.
  fileSystems."/var/lib/rea" = {
    device = "/dev/disk/by-label/rea-data";
    fsType = "ext4";
    options = [ "nofail" "nodev" "nosuid" ];
  };
}
