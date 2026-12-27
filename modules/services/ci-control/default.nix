{ config, lib, pkgs, ... }:

# Hands GitHub's waiting jobs to the CI VMs (../ci-runner), of every repo its token is for. It asks GitHub, so nothing
# has to reach the lab from outside. For each job it gets a runner that is good for one job, and starts it over ssh on
# the VM with the most room. The token stays here: it could change every one of those repos. README.md.
let
  cfg = config.homelab.ciControl;
  inherit (lib) mkOption types;

  settings = (pkgs.formats.json { }).generate "ci-control.json" {
    inherit (cfg) apiUrl authors vms shortReserve;
    ssh = lib.getExe pkgs.openssh;
  };
in
{
  options.homelab.ciControl = {
    enable = lib.mkEnableOption "the controller of the CI VMs";

    vms = mkOption {
      default = { };
      description = "The CI VMs by name, from their homelab.ciRunner.";
      type = types.attrsOf (types.submodule {
        options = {
          address = mkOption {
            type = types.str;
            description = "Address of the VM. Its port 22 has to be in homelab.dials.";
          };
          memory = mkOption {
            type = types.ints.positive;
            description = "Memory in GiB for all its jobs (homelab.ciRunner.memory).";
          };
          reserve = mkOption {
            type = types.attrsOf types.ints.positive;
            description = "Memory in GiB counted for one job of each size (homelab.ciRunner.sizes).";
          };
        };
      });
    };

    authors = mkOption {
      type = types.listOf types.str;
      example = [ "octocat" ];
      description = "GitHub accounts whose jobs get a runner.";
    };

    shortReserve = mkOption {
      type = types.ints.unsigned;
      default = 3;
      description = "Memory in GiB of each VM that long tests never take, so a short job finds room.";
    };

    tokenFile = mkOption {
      type = types.str;
      default = "/var/lib/ci-control-token/token";
      description = ''
        File on the host with the fine-grained access token, put there by hand (README.md, Set up). It decides which
        repos are served. Nothing starts without it.
      '';
    };

    apiUrl = mkOption {
      type = types.str;
      default = "https://api.github.com";
      description = "GitHub's REST API.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.tmpfiles.rules = [ "d ${dirOf cfg.tokenFile} 0700 root root -" ];

    # The ssh key is there before the token, for Set up.
    systemd.services.ci-control-key = {
      description = "ssh key of ci-control";
      wantedBy = [ "multi-user.target" ];
      path = [ pkgs.openssh ];
      unitConfig.ConditionPathExists = "!${dirOf cfg.tokenFile}/id";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = ''${lib.getExe' pkgs.openssh "ssh-keygen"} -q -t ed25519 -N "" -C ci-control -f ${dirOf cfg.tokenFile}/id'';
      };
    };

    systemd.services.ci-control = {
      description = "Hands GitHub's waiting jobs to the CI VMs";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" "ci-control-key.service" ];
      unitConfig.ConditionPathExists = cfg.tokenFile;
      # GitHub can be away for hours: try again for as long as it takes.
      startLimitIntervalSec = 0;
      environment.PYTHONUNBUFFERED = "1";
      serviceConfig = {
        ExecStart = "${lib.getExe pkgs.python3} ${./scripts/ci-control.py} ${settings}";
        Restart = "always";
        RestartSec = 15;
        LoadCredential = [ "token:${cfg.tokenFile}" "id:${dirOf cfg.tokenFile}/id" ];
        DynamicUser = true;
        # The CI VMs' host keys, and which repos use the lab.
        StateDirectory = "ci-control";
        StateDirectoryMode = "0700";
        # ssh connections that stay open.
        RuntimeDirectory = "ci-control";
        RuntimeDirectoryMode = "0700";

        CapabilityBoundingSet = "";
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        PrivateDevices = true;
        PrivateUsers = true;
        ProcSubset = "pid";
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [ "@system-service" "~@privileged" ];
        UMask = "0077";
      };
    };
  };
}
