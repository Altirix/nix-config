{ config, lib, pkgs, ... }:

# A copy of every repo that a GitHub account owns, for when the account is out of reach (README.md). Plain bare git
# repos, read over ssh. There is no server. What is deleted or force-pushed on GitHub stays in the copy.
let
  cfg = config.homelab.githubMirror;
  inherit (lib) mkOption types;
  user = "github-mirror";

  mirrorRepo = pkgs.writeShellApplication {
    name = "github-mirror-repo";
    runtimeInputs = [ pkgs.git pkgs.coreutils pkgs.gnused ];
    text = builtins.readFile ./scripts/mirror-repo.sh;
  };
  mirror = pkgs.writeShellApplication {
    name = "github-mirror";
    runtimeInputs = [ mirrorRepo pkgs.curl pkgs.jq pkgs.coreutils ];
    text = builtins.readFile ./scripts/mirror.sh;
  };
in
{
  options.homelab.githubMirror = {
    enable = lib.mkEnableOption "a copy of every repo of a GitHub account";

    path = mkOption {
      type = types.str;
      default = "/srv/github-mirror";
      description = "Where the copies are, a mount of its own (homelab.shares). Nothing is copied while it is not mounted.";
    };

    tokenFile = mkOption {
      type = types.str;
      default = "/var/lib/github-mirror/token";
      description = ''
        File on the host with a read-only fine-grained access token of the account, put there by hand (README.md, Set
        up). It decides which repos are copied.
      '';
    };

    schedule = mkOption {
      type = types.str;
      default = "*-*-* 00/6:00:00";
      description = "When to copy (systemd OnCalendar).";
    };

    apiUrl = mkOption {
      type = types.str;
      default = "https://api.github.com";
      description = "GitHub's REST API, which lists the repos.";
    };
    gitUrl = mkOption {
      type = types.str;
      default = "https://github.com";
      description = "Where `<owner>/<repo>.git` is fetched from, with the token.";
    };
  };

  config = lib.mkIf cfg.enable {
    users.users.${user} = {
      isSystemUser = true;
      group = user;
      # The owner of the files on the share, which outlive this VM.
      uid = 960;
    };
    users.groups.${user} = {
      gid = 960;
      # Reads the copies over ssh.
      members = [ "admin" ];
    };

    programs.git = {
      enable = true;
      # git refuses another user's repos otherwise.
      config.safe.directory = "${cfg.path}/*";
    };

    systemd.tmpfiles.rules = [ "d /var/lib/github-mirror 0700 root root -" ];

    systemd.services.github-mirror = {
      description = "Copy of the GitHub repos";
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      startAt = cfg.schedule;
      # Three tries, then the unit has failed and the phone hears of it (SystemdUnitFailed).
      startLimitIntervalSec = 3 * 3600;
      startLimitBurst = 3;
      environment = {
        GIT_TERMINAL_PROMPT = "0";
        # In the unit, which ends when the script does.
        GIT_CONFIG_COUNT = "2";
        GIT_CONFIG_KEY_0 = "gc.autoDetach";
        GIT_CONFIG_VALUE_0 = "false";
        GIT_CONFIG_KEY_1 = "maintenance.autoDetach";
        GIT_CONFIG_VALUE_1 = "false";
      };
      serviceConfig = {
        Type = "oneshot";
        User = user;
        Group = user;
        # As root and outside the unit's own mounts (+). Without the share this would fill the VM's disk.
        ExecStartPre = [
          "+${pkgs.util-linux}/bin/mountpoint ${cfg.path}"
          "+${pkgs.coreutils}/bin/install -d -m 0750 -o ${user} -g ${user} ${cfg.path}"
        ];
        ExecStart = lib.escapeShellArgs [ (lib.getExe mirror) cfg.apiUrl cfg.gitUrl cfg.path ];
        LoadCredential = "token:${cfg.tokenFile}";
        Restart = "on-failure";
        RestartSec = "10min";
        # The first run copies everything.
        TimeoutStartSec = "12h";
        UMask = "0027";

        ReadWritePaths = [ "-${cfg.path}" ];
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        NoNewPrivileges = true;
        CapabilityBoundingSet = "";
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
        RestrictSUIDSGID = true;
        LockPersonality = true;
      };
    };
    systemd.timers.github-mirror.timerConfig = {
      RandomizedDelaySec = "30min";
      Persistent = true;
    };
  };
}
