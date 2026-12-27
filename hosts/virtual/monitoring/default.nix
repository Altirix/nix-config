# The lab's logs, metrics and alerts (modules/services/monitoring), at monitoring.peacocks.me through the edge.
{ lib, nodes, ... }:

let
  edge = nodes.ionos-de.config;
  tunnelAddress = lib.head (lib.splitString "/" (lib.head edge.homelab.wireguard.address));
in
{
  system.stateVersion = "26.05";

  # VictoriaLogs, VictoriaMetrics, Grafana and vmalert: more than the Incus default of 1 GiB.
  homelab.vm = {
    cpus = 2;
    memory = "4GiB";
    # It has to tell that memory ran out.
    oomPriority = -300;
  };

  homelab.monitoring = {
    collector = {
      enable = true;
      # The hypervisors report it (modules/compute.nix).
      ceph = true;
    };
    grafana.url = "https://monitoring.peacocks.me/";
    # The router over SNMPv3 (router rule `labs: monitoring polls router`), passwords in secrets.yaml.
    router.enable = true;
    # The honeypot's dashboard VM, for alerts (the router rule comes from `dials` below).
    honeypot.address = nodes.contexthole.config.homelab.labs.address;
    # To the phone through ntfy on the edge (modules/services/ntfy), password in secrets.yaml.
    alerts.ntfy = "https://${edge.homelab.ntfy.domain}/alerts";
  };

  # Every Monday, every host's packages against the known vulnerabilities (modules/services/vulnerabilities). The data
  # comes from the edge, on the site this VM reaches for alerts.
  homelab.vulnerabilities.scan = {
    enable = true;
    data = "https://${edge.homelab.ntfy.domain}/vulnerability-data";
  };

  homelab.dials.contexthole = [ 9100 ];

  # The logs for agents, read-only (modules/services/mcp/servers/victorialogs.nix), at mcp.peacocks.me/victorialogs/mcp.
  # Not `public`: this host publishes a whole site, the edge names this one endpoint itself (its services.nix).
  homelab.mcp.servers.victorialogs.enable = true;

  # The VM has no DNS and no way out: it reaches ntfy at the edge's tunnel address, the one router rule
  # `labs: monitoring to ntfy` allows. The name stays, so the certificate checks.
  networking.hosts.${tunnelAddress} = [ edge.homelab.ntfy.domain ];
}
