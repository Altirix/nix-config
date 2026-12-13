{ config, ... }:

# Storage nodes, HDD pools are described per host in storage.nix.
{
  # Their own disks (modules/services/monitoring).
  homelab.monitoring.metrics.smart = true;

  # Hosts on a VLAN trunk should use homelab.lan admin VLANs instead.
  networking.firewall.allowedTCPPorts = [ 22 ];
}
