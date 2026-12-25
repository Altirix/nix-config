self:
{ lib, pkgs, ... }@args:

# modules/services/vulnerabilities on the two nodes of the monitoring test: both hosts list their packages, `sender`
# downloads the public data as the edge does (from itself, vulnerabilities.py makes the files) and serves it, and the
# scan on `collector` tells the phone's ntfy topic what is urgent, and nothing else.
let
  monitoring = import ./monitoring.nix self args;
  # What the scan doesn't use only slows the test down.
  only = {
    services.vmagent.enable = lib.mkForce false;
    services.grafana.enable = lib.mkForce false;
    services.vmalert.instances."".enable = lib.mkForce false;
  };
in
{
  name = "vulnerabilities";

  node.specialArgs.inputs = self.inputs;

  nodes = {
    collector = { nodes, ... }: {
      imports = [ monitoring.nodes.collector only ../modules/services/vulnerabilities ../modules/services/vulnerabilities/scan.nix ];
      homelab.vulnerabilities.scan = {
        enable = true;
        data = "http://${nodes.sender.networking.primaryIPAddress}/vulnerability-data";
        ignore.CVE-2026-0005 = "a false alarm";
      };
    };

    sender = { config, nodes, ... }: {
      imports = [ monitoring.nodes.sender only ../modules/services/vulnerabilities ../modules/services/vulnerabilities/feeds.nix ];
      homelab.vulnerabilities.feeds = {
        enable = true;
        site = "edge";
        allow = [ nodes.collector.networking.primaryIPAddress ];
        years = 2;
        nvd = "http://127.0.0.1:8081";
        kev = "http://127.0.0.1:8081/kev.json";
        kernel = "http://127.0.0.1:8081/kernel.zip";
        epss = "http://127.0.0.1:8081/epss-%F.csv.gz";
      };
      services.postgresql.enable = lib.mkForce false;
      services.nginx = {
        enable = true;
        virtualHosts.edge.default = true;
        virtualHosts.sources = {
          listen = [{ addr = "127.0.0.1"; port = 8081; }];
          root = "/srv/sources";
        };
      };
      networking.firewall.allowedTCPPorts = [ config.services.nginx.defaultHTTPListenPort ];
      environment.systemPackages = [ pkgs.xz pkgs.zip ];
    };
  };

  testScript = ''
    PHONE = "phone:monitoring-test-phone"
  '' + builtins.readFile ./vulnerabilities.py;
}
