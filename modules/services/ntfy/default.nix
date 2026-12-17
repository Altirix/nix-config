{ config, lib, pkgs, ... }:

# An ntfy push server (README.md): ntfy on loopback, a host's homelab.web site in front of it. Nobody gets in
# without an account, and each account reaches only its own topics.
let
  cfg = config.homelab.ntfy;
  hashSecret = user: "ntfy-hash-${user}";

  # The watchdog signs in with a token made on the host (scripts/ntfy-watchdog-token.sh). Its password is a random one
  # that was thrown away after hashing: nobody can sign in with it.
  watchdogHash = "$2y$10$L.UTY5P8nPzIsu65amqpS.AovfojzRb8nNrFfCQsaZuFZW2oPFExi";
  watchdogDir = "/var/lib/ntfy-watchdog-token";
  ntfy = "http://127.0.0.1:${toString cfg.port}";

  tokenScript = pkgs.writeShellApplication {
    name = "ntfy-watchdog-token";
    runtimeInputs = [ config.services.ntfy-sh.package pkgs.coreutils ];
    text = builtins.readFile ./scripts/ntfy-watchdog-token.sh;
  };
  watchdogScript = pkgs.writeShellApplication {
    name = "ntfy-watchdog";
    runtimeInputs = [ pkgs.curl pkgs.coreutils pkgs.findutils ];
    text = builtins.readFile ./scripts/ntfy-watchdog.sh;
  };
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
    watchdog = {
      enable = lib.mkEnableOption ''
        the watchdog: it tells the `alerts` topic when the monitoring VM's heartbeats (topic `heartbeat`, every 5
        minutes) stop, the one alert that can't come from the monitoring VM'';
      silence = lib.mkOption {
        type = lib.types.str;
        default = "15m";
        description = "How long without a heartbeat before the phone is told, as ntfy's `since` (e.g. 15m).";
      };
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
        auth-access = lib.concatLists
          (lib.mapAttrsToList
            (user: topics: lib.mapAttrsToList (topic: perm: "${user}:${topic}:${perm}") topics)
            cfg.users)
        ++ lib.optionals cfg.watchdog.enable [ "watchdog:heartbeat:ro" "watchdog:alerts:wo" ];
        metrics-listen-http = "127.0.0.1:${toString cfg.metricsPort}";
      } // lib.optionalAttrs (cfg.upstream != null) { upstream-base-url = cfg.upstream; };
    };

    # The accounts, with their hashes from the host's secrets.yaml. Single quotes keep the hashes' $ as it is.
    sops.secrets = lib.genAttrs (map hashSecret (lib.attrNames cfg.users)) (_: { restartUnits = [ "ntfy-sh.service" ]; });
    sops.templates."ntfy.env" = {
      content = lib.optionalString (cfg.users != { } || cfg.watchdog.enable) "NTFY_AUTH_USERS='${lib.concatStringsSep ","
        (map (user: "${user}:${config.sops.placeholder.${hashSecret user}}:user") (lib.attrNames cfg.users)
        ++ lib.optional cfg.watchdog.enable "watchdog:${watchdogHash}:user")}'\n";
      restartUnits = [ "ntfy-sh.service" ];
    };

    homelab.monitoring.metrics.scrape.ntfy.port = cfg.metricsPort;

    # The watchdog's token, made before ntfy starts, which reads it from the second env file.
    systemd.services.ntfy-watchdog-token = lib.mkIf cfg.watchdog.enable {
      description = "ntfy watchdog token";
      before = [ "ntfy-sh.service" ];
      requiredBy = [ "ntfy-sh.service" ];
      environment.DIR = watchdogDir;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = lib.getExe tokenScript;
        StateDirectory = "ntfy-watchdog-token";
        StateDirectoryMode = "0700";
      };
    };
    systemd.services.ntfy-sh.serviceConfig.EnvironmentFile = lib.mkIf cfg.watchdog.enable
      (lib.mkForce [ config.sops.templates."ntfy.env".path "${watchdogDir}/env" ]);

    systemd.services.ntfy-watchdog = lib.mkIf cfg.watchdog.enable {
      description = "Tells the phone when the monitoring VM's heartbeats stop";
      after = [ "ntfy-sh.service" ];
      requires = [ "ntfy-sh.service" ];
      environment = {
        NTFY = ntfy;
        SILENCE = cfg.watchdog.silence;
      };
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe watchdogScript;
        DynamicUser = true;
        StateDirectory = "ntfy-watchdog";
        LoadCredential = [ "token:${watchdogDir}/token" ];
      };
    };
    systemd.timers.ntfy-watchdog = lib.mkIf cfg.watchdog.enable {
      wantedBy = [ "timers.target" ];
      # First 20 minutes after the timer starts, at boot or at the deploy that adds it: time for the monitoring VM to
      # send its first heartbeat. OnBootSec would fire at once on a host up longer than that.
      timerConfig = {
        OnActiveSec = "20min";
        OnUnitActiveSec = "5min";
      };
    };
  };
}
