{ config, lib, ... }:

# An ntfy push server (README.md): ntfy on loopback, a host's homelab.web site in front of it. Nobody gets in
# without an account, and each account reaches only its own topics.
let
  cfg = config.homelab.ntfy;
  hashSecret = user: "ntfy-hash-${user}";
in
{
  options.homelab.ntfy = {
    enable = lib.mkEnableOption "an ntfy push server";
    domain = lib.mkOption {
      type = lib.types.str;
      example = "ntfy.example.com";
      description = "Name where phones and senders reach ntfy. The site in front of it answers on this name.";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 2586;
      description = "Port ntfy listens on, on loopback (127.0.0.1) only.";
    };
    metricsPort = lib.mkOption {
      type = lib.types.port;
      default = 9095;
      description = "Port of ntfy's metrics, on loopback, for vmagent.";
    };
    users = lib.mkOption {
      type = lib.types.attrsOf (lib.types.attrsOf (lib.types.enum [ "ro" "wo" "rw" ]));
      default = { };
      example = { phone.alerts = "ro"; alertmanager.alerts = "wo"; };
      description = ''
        Accounts, each with its topics and what it may do there: ro reads, wo publishes, rw both. The bcrypt hash of
        each password is ntfy-hash-<user> in the host's secrets.yaml (`ntfy user hash`). An account that is taken out
        here is deleted at the next start.
      '';
    };
    upstream = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "https://ntfy.sh";
      description = ''
        Server that wakes iPhones, which get no push from a self-hosted server. It gets a hash of the topic and the
        message id, never the message. null: Android only.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    services.ntfy-sh = {
      enable = true;
      environmentFile = config.sops.templates."ntfy.env".path;
      settings = {
        base-url = "https://${cfg.domain}";
        listen-http = "127.0.0.1:${toString cfg.port}";
        # The site in front sets X-Forwarded-For to the client, for the rate limits.
        behind-proxy = true;
        auth-default-access = "deny-all";
        auth-access = lib.concatLists (lib.mapAttrsToList
          (user: topics: lib.mapAttrsToList (topic: perm: "${user}:${topic}:${perm}") topics)
          cfg.users);
        metrics-listen-http = "127.0.0.1:${toString cfg.metricsPort}";
      } // lib.optionalAttrs (cfg.upstream != null) { upstream-base-url = cfg.upstream; };
    };

    # The accounts, with their hashes from the host's secrets.yaml. Single quotes keep the hashes' $ as it is.
    sops.secrets = lib.genAttrs (map hashSecret (lib.attrNames cfg.users)) (_: { restartUnits = [ "ntfy-sh.service" ]; });
    sops.templates."ntfy.env" = {
      content = lib.optionalString (cfg.users != { }) "NTFY_AUTH_USERS='${lib.concatMapStringsSep ","
        (user: "${user}:${config.sops.placeholder.${hashSecret user}}:user") (lib.attrNames cfg.users)}'\n";
      restartUnits = [ "ntfy-sh.service" ];
    };

    homelab.monitoring.metrics.scrape.ntfy.port = cfg.metricsPort;
  };
}
