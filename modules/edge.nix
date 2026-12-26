{ config, lib, ... }:

# Public-facing hosts outside the lab: a WireGuard tunnel home with NAT and port forwards, web sites in front.
let
  inherit (config) homelab;
  # Units that only ever talk to this host and the internet. What they face is the internet, and the tunnel leads into
  # the lab, so they get no way there. nginx, agentgateway, the start page and vmagent do reach the lab, by design.
  internetOnly = lib.optional homelab.cache.enable "atticd"
    ++ lib.optional homelab.ntfy.enable "ntfy-sh"
    ++ lib.optional (homelab.ntfy.enable && homelab.ntfy.watchdog.enable) "ntfy-watchdog"
    ++ lib.optional homelab.vulnerabilities.feeds.enable "vulnerability-data"
    ++ lib.optional homelab.status.enable "gatus"
    ++ lib.optionals homelab.blog.enable [ "caddy" "blog-sync" ]
    ++ lib.optional homelab.monitoring.probes.enable "prometheus-blackbox-exporter"
    # They reach the issuer by its public name.
    ++ lib.optionals homelab.web.enable (map (name: "oauth2-proxy-${name}")
    (lib.attrNames (lib.filterAttrs (_: s: s.sso != null) homelab.web.sites)));
in
{
  imports = [
    ./services/wireguard
    ./services/web
    ./services/sso/gateway.nix
    ./services/cache
    ./services/ntfy
    ./services/vulnerabilities/feeds.nix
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

  # Every private network, whichever of them the tunnel routes.
  systemd.services = lib.genAttrs internetOnly (_: {
    serviceConfig.IPAddressDeny = [ "10.0.0.0/8" "172.16.0.0/12" "192.168.0.0/16" "fc00::/7" ];
  });

  # Compressed swap in memory, as on the VMs (virtual.nix).
  zramSwap.enable = true;

  networking.nftables.enable = true;
  networking.firewall.enable = true;
  networking.useNetworkd = true;

  # The static sites, copied over by hand (hosts/edge/ionos-de/services.nix). The rest is in this repo, sops or
  # disposable: ACME certificates are issued again and the cache (services/cache) refills.
  homelab.backup.paths = [ "/var/www" ];

  # Key-only (system/ssh.nix), reachable from anywhere.
  networking.firewall.allowedTCPPorts = [ 22 ];

}
