{ config, inputs, lib, pkgs, ... }:

# The personal site (Altirix/web, README.md): static files that a timer takes from the branch GitHub Actions builds
# them on, and Caddy on loopback in front of them, for a homelab.web site. New content needs no deploy. Only the web
# server's settings, the site's own Caddyfile with its security headers, are pinned here, by the flake input `web`.
let
  cfg = config.homelab.blog;
  state = "/var/lib/blog";

  sync = pkgs.writeShellApplication {
    name = "blog-sync";
    runtimeInputs = [ pkgs.git pkgs.gnutar ];
    text = builtins.readFile ./scripts/blog-sync.sh;
  };
in
{
  options.homelab.blog = {
    enable = lib.mkEnableOption "the personal site, synced from its git repository";
    repository = lib.mkOption {
      type = lib.types.str;
      example = "https://github.com/example/web";
      description = "Git URL that the built site is taken from, readable without signing in.";
    };
    branch = lib.mkOption {
      type = lib.types.str;
      default = "built";
      description = "The branch with the built files.";
    };
    interval = lib.mkOption {
      type = lib.types.str;
      default = "1min";
      description = "How often to look for a new build, a systemd time span.";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 8086;
      description = "Port Caddy listens on, on loopback (127.0.0.1) only.";
    };
  };

  config = lib.mkIf cfg.enable {
    services.caddy = {
      enable = true;
      # No admin port, so a change of the config restarts Caddy.
      enableReload = false;
      globalConfig = ''
        default_bind 127.0.0.1
        admin off
      '';
      extraConfig = "import ${inputs.web}/config/Caddyfile";
    };
    # What config/Caddyfile takes from its environment.
    systemd.services.caddy.environment = {
      SITE_ADDRESS = "http://:${toString cfg.port}";
      WEB_ROOT = "${state}/current";
    };

    users.users.blog = {
      isSystemUser = true;
      group = "blog";
    };
    users.groups.blog = { };

    systemd.services.blog-sync = {
      description = "Newest build of the personal site";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      environment.HOME = "%T";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${lib.getExe sync} ${lib.escapeShellArgs [ cfg.repository cfg.branch ]}";
        # Not DynamicUser: its state directory is closed to others, and Caddy reads this one.
        User = "blog";
        Group = "blog";
        StateDirectory = "blog";
        StateDirectoryMode = "0755";
        UMask = "0022";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        NoNewPrivileges = true;
        CapabilityBoundingSet = "";
        RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
        TimeoutStartSec = "5min";
      };
    };
    systemd.timers.blog-sync = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        # From the timer's own start, so the first deploy takes the site too, not only a boot.
        OnActiveSec = "5s";
        OnUnitInactiveSec = cfg.interval;
      };
    };
  };
}
