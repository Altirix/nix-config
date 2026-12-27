{ config, lib, pkgs, homelabPackages, ... }:

# A VM for coding agents of any project (README.md). The agents run on claude.ai and work here through Switchboard: each
# session has its own checkout, sandbox and git branch, and no key. The sessions of all projects share the memory and
# the cores, by what each run needs at the time (scripts/agent-runs.py).
let
  cfg = config.homelab.agentPool;
  inherit (lib) mkOption types;
  gib = 1024 * 1024 * 1024;

  agentRun = pkgs.writers.writePython3Bin "agent-run" { flakeIgnore = [ "E501" "W503" ]; } (builtins.readFile ./scripts/agent-run.py);
  agentShare = pkgs.writers.writePython3Bin "agent-share" { flakeIgnore = [ "E501" "W503" ]; } (builtins.readFile ./scripts/agent-share.py);
  # What the services import (scripts/caller.py).
  caller = pkgs.writeTextDir "caller.py" (builtins.readFile ./scripts/caller.py);
  agentFiles = pkgs.writers.writePython3Bin "agent-files" { flakeIgnore = [ "E501" "W503" ]; } (builtins.readFile ./scripts/agent-files.py);
  agentRuns = pkgs.writers.writePython3Bin "agent-runs" { flakeIgnore = [ "E501" "W503" ]; } (builtins.readFile ./scripts/agent-runs.py);

  # Where sessions reach a service: Switchboard's group of the sessions' units.
  socketOf = path: {
    wantedBy = [ "sockets.target" ];
    socketConfig = {
      ListenStream = path;
      SocketMode = "0660";
      SocketGroup = "switchboard-units";
    };
  };
  sandbox = {
    Restart = "on-failure";
    ProtectSystem = "strict";
    ProtectHome = true;
    PrivateTmp = true;
    PrivateDevices = true;
    PrivateNetwork = true;
    RestrictAddressFamilies = [ "AF_UNIX" ];
    NoNewPrivileges = true;
    CapabilityBoundingSet = "";
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectKernelLogs = true;
    ProtectControlGroups = true;
    ProtectClock = true;
    ProtectHostname = true;
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    LockPersonality = true;
    MemoryDenyWriteExecute = true;
    SystemCallArchitectures = "native";
    SystemCallFilter = [ "@system-service" "~@privileged" "~@resources" ];
    UMask = "0077";
  };
in
{
  imports = [ ../switchboard ];

  options.homelab.agentPool = {
    enable = lib.mkEnableOption "agents' sessions of any project behind this host's Switchboard gateway";

    sessions = {
      total = mkOption {
        type = types.ints.positive;
        default = 8;
        description = "Sessions at the same time, of all projects together. A project can have fewer in the portal.";
      };
      memory = mkOption {
        type = types.ints.positive;
        default = 1;
        description = "GiB for each session, with what it runs without agent-run.";
      };
    };

    runs = {
      memory = mkOption {
        type = types.ints.positive;
        description = ''
          GiB for all runs of agent-run together, of every session. With the sessions' own memory it has to leave the
          VM about 2 GiB.
        '';
      };
      shortReserve = mkOption {
        type = types.ints.positive;
        default = 4;
        description = "The GiB of `runs.memory` that long runs never take, also the most one short run can have.";
      };
      longCores = mkOption {
        type = types.ints.positive;
        description = "Cores for all long runs together. A run takes one, or as many as its --cores says.";
      };
      shortSeconds = mkOption {
        type = types.ints.positive;
        default = 600;
        description = "Time after which a short run goes on with a long run's share of the CPU.";
      };
    };

    files = {
      limit = mkOption {
        type = types.ints.positive;
        default = 50;
        description = "GiB of files that the sessions of one project can share. The least recently used go first.";
      };
      idleDays = mkOption {
        type = types.ints.positive;
        default = 30;
        description = "Days without use after which a shared file is removed, when the project adds another.";
      };
    };

    packages = mkOption {
      type = types.listOf types.package;
      default = [ ];
      description = "Tools on the sessions' PATH, besides the usual shell tools.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [{
      assertion = cfg.runs.shortReserve < cfg.runs.memory;
      message = "agentPool: runs.shortReserve leaves long runs no memory";
    }];

    homelab.switchboard.gateway = {
      enable = true;
      kinds.code = {
        capabilities = [ "workspace" "relay" ];
        workspace = "git";
        projects = true;
        server = {
          command = [
            (lib.getExe homelabPackages.workbench-mcp)
            "{workspace}"
            "--jobs"
            "{home}/jobs"
            "--instructions"
            "${./config/instructions.md}"
          ];
          env = {
            HOME = "{home}";
            PATH = lib.makeBinPath (with pkgs; [
              agentRun
              agentShare
              bash
              coreutils
              curl
              diffutils
              fd
              file
              findutils
              gawk
              git
              gnugrep
              gnumake
              gnused
              gnutar
              gzip
              jq
              procps
              ripgrep
              unzip
              which
              xz
            ] ++ cfg.packages);
            SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
            LANG = "C.UTF-8";
            inherit (config.environment.sessionVariables) NIX_LD NIX_LD_LIBRARY_PATH;
          };
        };
        maxSessions = cfg.sessions.total;
        memoryReserve = cfg.sessions.memory * gib;
        # Switchboard doesn't know of a job that runs between two calls, and an ended session ends its jobs.
        idleTimeout = "12h";
        evictAfterIdle = "2h";
      };
      # Whatever a session runs reaches the internet, and nothing private: not the lab, nor this host's services.
      runnerKinds.code = {
        lan = false;
        memoryMax = "${toString cfg.sessions.memory}G";
      };
    };

    services.switchboard = {
      gateway.settings.memoryBudget = cfg.sessions.total * cfg.sessions.memory * gib;
      runner.slice.memoryMax = "${toString (cfg.sessions.total * cfg.sessions.memory + cfg.runs.memory)}G";
    };
    # A command that takes too much memory dies alone, not the session with its other jobs. Switchboard has no setting for it.
    systemd.settings.Manager.DefaultOOMPolicy = "continue";

    # Compilers and wheels that a repo's own scripts download expect a normal Linux loader.
    programs.nix-ld.enable = true;
    # A build by the nix daemon would run outside the session's limits.
    nix.settings.allowed-users = [ "root" "@wheel" ];

    security.polkit = {
      enable = true;
      extraConfig = builtins.readFile ./config/runs.rules;
    };
    users.users = lib.genAttrs [ "agent-runs" "agent-files" ] (name: { isSystemUser = true; group = name; });
    users.groups = lib.genAttrs [ "agent-runs" "agent-files" ] (_: { });

    systemd.sockets.agent-runs = socketOf "/run/agent-runs.sock" // { description = "Where sessions ask for a run"; };
    systemd.services.agent-runs = {
      description = "Shares memory and cores between the sessions' runs";
      # It counts what sessions hold already when it starts again, but their runs' memory comes back only as each session
      # ends. So a deploy leaves it running.
      restartIfChanged = false;
      environment = {
        PYTHONPATH = "${caller}";
        AGENT_RUNS_SESSION = toString cfg.sessions.memory;
        AGENT_RUNS_MEMORY = toString cfg.runs.memory;
        AGENT_RUNS_RESERVE = toString cfg.runs.shortReserve;
        AGENT_RUNS_LONG_CORES = toString cfg.runs.longCores;
        AGENT_RUNS_SHORT_SECONDS = toString cfg.runs.shortSeconds;
      };
      path = lib.mkForce [ config.systemd.package ];
      serviceConfig = sandbox // {
        ExecStart = lib.getExe agentRuns;
        User = "agent-runs";
        Group = "agent-runs";
      };
    };

    systemd.sockets.agent-files = socketOf "/run/agent-files.sock" // { description = "Where sessions share files"; };
    systemd.services.agent-files = {
      description = "Keeps the files that sessions of a project share";
      environment = {
        PYTHONPATH = "${caller}";
        AGENT_FILES_LIMIT = toString cfg.files.limit;
        AGENT_FILES_IDLE_DAYS = toString cfg.files.idleDays;
      };
      path = lib.mkForce [ config.systemd.package ];
      serviceConfig = sandbox // {
        ExecStart = lib.getExe agentFiles;
        User = "agent-files";
        Group = "agent-files";
        StateDirectory = "agent-files";
        StateDirectoryMode = "0700";
        # What a crash left of a file that was being added.
        ExecStartPre = "${pkgs.coreutils}/bin/rm -rf /var/lib/agent-files/incoming";
        # The page cache of big copies counts too, and goes back first.
        MemoryMax = "1G";
      };
    };
  };
}
