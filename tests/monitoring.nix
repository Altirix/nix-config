self:
{ lib, pkgs, ... }:

# modules/services/monitoring as hosts/virtual/monitoring runs it, with one host sending to it: its journal and its
# metrics arrive, a sender can only write, vmalert has its rules and Ceph's, Grafana takes its user from a front
# door alone and has every dashboard, the site checks tell up from down, PostgreSQL reports and its exporter
# reads no table, a broken ZFS mirror and disk raise their alerts, what fires reaches the phone's ntfy
# topic, and the MCP server beside the logs reads them and nothing else.
# `sender` stands in for the edge too: it is the one address grafana.proxies trusts, and it runs ntfy
# (modules/services/ntfy) without the site in front.
let
  # The accounts' passwords, and the secrets the hosts' secrets.yaml would hold: the collector's password and
  # ntfy's bcrypt hashes. Encrypted at build time to a key made then (web-secrets.sh).
  passwords = { alertmanager = "monitoring-test-alertmanager"; phone = "monitoring-test-phone"; };
  secrets = pkgs.runCommand "monitoring-test-secrets" { nativeBuildInputs = [ pkgs.age pkgs.sops pkgs.apacheHttpd pkgs.jq ]; } ''
    hash() { htpasswd -bnBC 10 "" "$1" | tr -d ':\n'; }
    plain=$(jq -n --arg am "$(hash ${passwords.alertmanager})" --arg phone "$(hash ${passwords.phone})" \
      '{"ntfy-password": "${passwords.alertmanager}", "ntfy-hash-alertmanager": $am, "ntfy-hash-phone": $phone}')
    ${builtins.readFile ./web-secrets.sh}
  '';
  testSops = {
    imports = [ self.inputs.sops-nix.nixosModules.sops ];
    sops = {
      defaultSopsFile = "${secrets}/secrets.yaml";
      # sops-nix refuses a key in the store, it's copied out before the secrets are set up.
      age.keyFile = "/run/monitoring-test-age-key";
      validateSopsFiles = false;
    };
    system.activationScripts = {
      monitoringTestAgeKey = lib.stringAfter [ "specialfs" ] "install -m 600 ${secrets}/key.txt /run/monitoring-test-age-key";
      setupSecrets.deps = [ "monitoringTestAgeKey" ];
    };
  };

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

  # modules/services/mcp takes Switchboard's module from the nix-packages input.
  node.specialArgs.inputs = self.inputs;

  nodes = {
    collector = { nodes, ... }: {
      imports = [
        labs
        slowScrapes
        testSops
        ../modules/services/monitoring/collector.nix
        # The MCP presets declare options and secrets of theirs, unused with only victorialogs on.
        ../modules/system/secrets.nix
        ../modules/services/mcp
      ];
      # As on the real host: modules/packages.nix, modules/virtual.nix and modules/default.nix.
      _module.args.homelabPackages = self.inputs.nix-packages.packages.x86_64-linux;
      networking.nftables.enable = true;
      homelab.mcp.servers.victorialogs.enable = true;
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
        # Plain HTTP to ntfy on the sender, the edge's site isn't here.
        alerts.ntfy = "http://sender:2586/alerts";
      };
      # VictoriaLogs, VictoriaMetrics, Grafana and vmalert, as the host's homelab.vm.
      virtualisation.memorySize = 2048;
      environment.systemPackages = [ pkgs.curl pkgs.jq ];
    };

    sender = {
      imports = [ labs slowScrapes testSops ../modules/services/monitoring ../modules/services/ntfy ../modules/services/status ];
      homelab.monitoring.shipTo = "collector";
      homelab.ntfy = {
        enable = true;
        domain = "sender";
        users = {
          phone.alerts = "ro";
          alertmanager = {
            alerts = "wo";
            heartbeat = "wo";
          };
        };
        watchdog.enable = true;
      };
      # Disks as a hypervisor's: two for a ZFS mirror that the test breaks, and an NVMe one, which QEMU gives SMART.
      homelab.monitoring.metrics = {
        smart = true;
        smartTypes."nvme-QEMU_NVMe_Ctrl_TESTNVME" = "nvme";
      };
      boot.supportedFilesystems = [ "zfs" ];
      networking.hostId = "8425e349";
      virtualisation = {
        emptyDiskImages = [ 256 256 ];
        qemu.options = [ "-drive if=none,id=nvme,format=raw,file=null-co://,file.size=64M" "-device nvme,drive=nvme,serial=TESTNVME" ];
      };
      # PostgreSQL as partdb, paperless, inventree and balance run it: the exporter comes with it (postgres.nix).
      services.postgresql.enable = true;
      # Site checks as the edge runs them, against ntfy and a port nothing listens on.
      homelab.monitoring.probes = {
        enable = true;
        targets = [ "http://127.0.0.1:2586/v1/health" "http://127.0.0.1:1/" ];
      };
      # The status page as the edge runs it, against the same two.
      homelab.status = {
        enable = true;
        domain = "status.test";
        targets = { ntfy = "http://127.0.0.1:2586/v1/health"; nothing = "http://127.0.0.1:1/"; };
      };
      # On the edge the site in front answers, here ntfy itself.
      services.ntfy-sh.settings.listen-http = lib.mkForce ":2586";
      networking.firewall.allowedTCPPorts = [ 2586 ];
      environment.systemPackages = [
        pkgs.curl
        pkgs.jq
        (pkgs.writers.writePython3Bin "mcp-call" { flakeIgnore = [ "E501" ]; } (builtins.readFile ./mcp-call.py))
      ];
    };
  };

  testScript = ''
    PHONE = "phone:${passwords.phone}"
    ALERTMANAGER = "alertmanager:${passwords.alertmanager}"
    # What agentgateway, Bifrost and the MCP probe wrote in local runs, for the MCP and LLM dashboards.
    FIXTURES = "${./monitoring-fixtures}"
  '' + builtins.readFile ./monitoring.py;
}
