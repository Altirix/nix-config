self:
{ lib, pkgs, ... }:

# modules/services/klipper as a printer runs it, with Klipper's own Linux build as the printer's microcontroller:
# Klipper gets ready and prints. Mainsail and Planar work through nginx for a trusted network and for nobody else, a
# switch is refused while a print runs, the metrics reach a collector (`desk`, a plain VictoriaMetrics), where the
# printer alerts and the Printers dashboard read them.
let
  firmware = pkgs.klipper-firmware.override {
    mcu = "linux";
    # A file of the repo: the package reads it during the evaluation.
    firmwareConfig = ./klipper-linux.config;
  };

  labs = { config, ... }: {
    options.homelab.labs.address = lib.mkOption { type = lib.types.str; };
    config.homelab.labs.address = config.networking.primaryIPAddress;
  };

  rules = pkgs.runCommand "printer-rules.json" { nativeBuildInputs = [ pkgs.yq-go ]; } ''
    yq -o json '[.groups[] | select(.name == "printers") | .rules[]]' \
      ${../modules/services/monitoring/config/alerts.yml} > $out
  '';
in
{
  name = "klipper";

  node.specialArgs.inputs = self.inputs;

  nodes = {
    printer = { config, nodes, pkgs, ... }: {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        labs
        ../modules/services/monitoring
        ../modules/services/klipper
      ];
      homelab.monitoring.shipTo = "desk";
      homelab.monitoring.metrics.interval = "15s";
      homelab.klipper = {
        enable = true;
        printerConfig = ./klipper-printer.cfg;
        # Not `desk`'s second address, the stranger.
        trustedClients = [ nodes.desk.networking.primaryIPAddress ];
        planar = {
          enable = true;
          printers = [
            { host = "printer"; name = "Test printer"; }
            { host = "other"; name = "Other printer"; }
          ];
        };
        # There is no camera: ustreamer then serves a picture that says so.
        webcam = {
          enable = true;
          device = "/dev/video0";
        };
      };

      systemd.services.klipper-mcu = {
        wantedBy = [ "klipper.service" ];
        before = [ "klipper.service" ];
        serviceConfig = {
          ExecStart = "${firmware}/klipper.elf -I /run/klipper-mcu/tty";
          RuntimeDirectory = "klipper-mcu";
          User = "moonraker";
          Restart = "always";
        };
      };

      environment.systemPackages = [ pkgs.curl pkgs.jq ];
      environment.etc.pre-switch-checks.source = config.system.preSwitchChecksScript;
      virtualisation = {
        memorySize = 2048;
        # Without KVM, Klipper and its microcontroller each need a core to keep their timing.
        cores = 2;
      };
    };

    desk = {
      imports = [ labs ];
      # trustedClients names its IPv4 address.
      networking.enableIPv6 = false;
      services.victoriametrics = {
        enable = true;
        listenAddress = ":9428";
      };
      networking.firewall.allowedTCPPorts = [ 9428 ];
      environment.systemPackages = [ pkgs.jq ];
    };
  };

  testScript = { nodes, ... }: ''
    STRANGER = "${lib.concatStringsSep "." (lib.init (lib.splitString "." nodes.desk.networking.primaryIPAddress) ++ [ "77" ])}"
    RULES = "${rules}"
    DASHBOARD = "${../modules/services/monitoring/config/dashboards/printers.json}"
  '' + builtins.readFile ./klipper.py;
}
