# The lab's logs, metrics and alerts (modules/services/monitoring), at monitoring.peacocks.me through the edge.
{
  system.stateVersion = "26.05";

  # VictoriaLogs, VictoriaMetrics, Grafana and vmalert: more than the Incus default of 1 GiB.
  homelab.vm = {
    cpus = 2;
    memory = "4GiB";
  };

  homelab.monitoring = {
    collector = {
      enable = true;
      # The hypervisors report it (modules/compute.nix).
      ceph = true;
    };
    grafana.url = "https://monitoring.peacocks.me/";
  };
}
