# IONOS VPS, replaces the Ubuntu WireGuard + nginx box. Tunnel home, egress NAT, static sites.
{
  # Needs its secrets in secrets.yaml and its domains pointed here, see the file.
  imports = [ ./services.nix ];

  system.stateVersion = "26.05";
}
