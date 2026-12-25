{ config, lib, ... }:

# Public-facing hosts outside the lab: a WireGuard tunnel home with NAT and port forwards, web sites in front.
{
  imports = [
    ./services/wireguard
    ./services/web
    ./services/sso/gateway.nix
    ./services/cache
    ./services/ntfy
    ./services/status
    ./services/home
    ./services/look
    ./services/blog
    ./services/backup
  ];

  homelab = {
    wireguard.enable = lib.mkDefault true;

    web.enable = lib.mkDefault true;

    # Its https sites, checked from here (services/monitoring/probes.nix).
    monitoring.probes.enable = lib.mkDefault true;
  };

  networking.nftables.enable = true;
  networking.firewall.enable = true;
  networking.useNetworkd = true;

  # The static sites, copied over by hand (hosts/edge/ionos-de/services.nix). The rest is in this repo, sops or
  # disposable: ACME certificates are issued again and the cache (services/cache) refills.
  homelab.backup.paths = [ "/var/www" ];

  # Key-only (system/ssh.nix), reachable from anywhere.
  networking.firewall.allowedTCPPorts = [ 22 ];

}
