# The root disk is modules/virtual.nix's.
{
  # VictoriaLogs' and VictoriaMetrics' data on volumes of their own (modules/services/monitoring/README.md), formatted
  # by hand. nofail so the VM still boots for ssh, neither starts without its volume.
  fileSystems = {
    "/var/lib/private/victorialogs" = {
      device = "/dev/disk/by-label/logs-data";
      fsType = "ext4";
      options = [ "nofail" "nodev" "nosuid" "noexec" ];
    };
    "/var/lib/private/victoriametrics" = {
      device = "/dev/disk/by-label/metrics-data";
      fsType = "ext4";
      options = [ "nofail" "nodev" "nosuid" "noexec" ];
    };
  };
}
