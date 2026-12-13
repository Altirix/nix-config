{ lib, pkgs, ... }:

# modules/services/monitoring as hosts/virtual/monitoring runs it, with one host sending to it: its journal and its
# metrics arrive, a sender can only write, vmalert has its rules and Ceph's, and Grafana takes its user from a front
# door alone and has every dashboard.
# `sender` stands in for the edge too: it is the one address grafana.proxies trusts.
let
  # Only the options of modules/networking/labs.nix, whose routes are for incus, not the test network.
  # Without KVM the VMs are emulated, and node_exporter can take longer than vmagent's 10 s default.
  slowScrapes = { services.vmagent.prometheusConfig.global.scrape_timeout = "50s"; };

  labs = { config, ... }: {
    options.homelab.labs = {
      address = lib.mkOption { type = lib.types.str; };
      gateway = lib.mkOption { type = lib.types.str; };
    };
    config.homelab.labs = {
      address = config.networking.primaryIPAddress;
      gateway = "192.0.2.1";
    };
  };
in
{
  name = "monitoring";

  nodes = {
    collector = { nodes, ... }: {
      imports = [ labs slowScrapes ../modules/services/monitoring/collector.nix ];
      homelab.monitoring = {
        shipTo = "collector";
        collector = {
          enable = true;
          ceph = true;
        };
        grafana = {
          url = "http://collector:9427/";
          proxies = [ nodes.sender.networking.primaryIPAddress ];
        };
      };
      # VictoriaLogs, VictoriaMetrics, Grafana and vmalert, as the host's homelab.vm.
      virtualisation.memorySize = 2048;
      environment.systemPackages = [ pkgs.curl pkgs.jq ];
    };

    sender = {
      imports = [ labs slowScrapes ../modules/services/monitoring ];
      homelab.monitoring.shipTo = "collector";
      environment.systemPackages = [ pkgs.curl pkgs.jq ];
    };
  };

  testScript = builtins.readFile ./monitoring.py;
}
