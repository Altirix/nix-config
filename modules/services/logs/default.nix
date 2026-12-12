{ config, lib, nodes, ... }:

# Every host ships its journal to the collector (collector.nix) with systemd-journal-upload, resuming where it left
# off after an outage. Anything worth keeping logs to the journal (nginx's access log goes there over syslog).
let
  cfg = config.homelab.logs;
in
{
  options.homelab.logs.shipTo = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    description = ''
      Name of the host that runs the log collector. This host ships its journal there. null: ship nothing.
    '';
  };

  config = lib.mkIf (cfg.shipTo != null) {
    services.journald.upload = {
      enable = true;
      settings.Upload.URL = "http://${nodes.${cfg.shipTo}.config.homelab.labs.address}:9428/insert/journald";
    };
  };
}
