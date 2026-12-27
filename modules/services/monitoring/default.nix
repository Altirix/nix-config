{ config, lib, nodes, ... }:

# Every host sends its journal and its metrics to the collector (collector.nix). systemd-journal-upload resumes where
# it left off after an outage. vmagent scrapes the exporters on loopback (metrics.nix) and keeps what it can't send
# on disk until the collector is back. Both go to the collector's insert port, which takes writes and nothing else.
let
  cfg = config.homelab.monitoring;
in
{
  imports = [ ./metrics.nix ./disks.nix ./probes.nix ./postgres.nix ];

  options.homelab.monitoring = {
    shipTo = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Name of the host that runs the collector. This host sends its journal and its metrics there. null: send
        nothing.
      '';
    };

    address = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = import ../../networking/address.nix { inherit lib; } config;
      defaultText = lib.literalMD "the host's labs address, its mgmt address or its end of the tunnel";
      example = "10.10.0.20";
      description = ''
        Address this host sends from. The collector names what comes from it after this host, whatever name it claims
        (collector.nix). Set it on a host with a fixed DHCP lease. null: the address itself is the name.
      '';
    };

    insertUrl = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      readOnly = true;
      default =
        if cfg.shipTo == null then null
        else "http://${nodes.${cfg.shipTo}.config.homelab.labs.address}:${toString cfg.insertPort}";
      defaultText = lib.literalExpression ''"http://<shipTo's labs address>:''${insertPort}"'';
      description = ''
        Base URL of the insert port of the collector, from `shipTo`. Modules that send their own logs or metrics
        (agentgateway's OTLP) add their path to it. null when `shipTo` is null.
      '';
    };

    insertPort = lib.mkOption {
      type = lib.types.port;
      default = 9428;
      description = "Port on the collector that takes logs and metrics.";
    };
  };

  config = lib.mkIf (cfg.shipTo != null) {
    services.journald.upload = {
      enable = true;
      settings.Upload.URL = "${cfg.insertUrl}/insert/journald";
    };
  };
}
