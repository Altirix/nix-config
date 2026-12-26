{ config, lib, pkgs, ... }:

# Claude Code Remote Control servers: agent sessions that run on this host and are steered from claude.ai, one server
# per repo and one git worktree per session. The host only connects out. Setting it up: README.md.
let
  cfg = config.homelab.agentHost;
  inherit (lib) mkOption types;
  home = config.users.users.${cfg.user}.home;
  uid = toString cfg.uid;
  cloneOf = name: "${home}/${name}";
  runtimeDir = "/run/user/${uid}";

  agentRun = pkgs.writeShellApplication {
    name = "agent-run";
    runtimeInputs = [ pkgs.python3 config.systemd.package ];
    text = ''
      export AGENT_RUN_MEMORY=${cfg.runs.memory} AGENT_RUN_RESERVE=${cfg.runs.shortReserve}
      export AGENT_RUN_LONG_CORES=${toString cfg.runs.longCores} AGENT_RUN_SHORT_SECONDS=${toString cfg.runs.shortSeconds}
      export AGENT_RUN_MAX_SECONDS=${toString cfg.runs.maxSeconds}
      export XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
      exec python3 ${./scripts/agent-run.py} "$@"
    '';
  };
  agentTidy = pkgs.writeShellApplication {
    name = "agent-tidy";
    runtimeInputs = with pkgs; [ git gh findutils gnused coreutils ];
    text = builtins.readFile ./scripts/agent-tidy.sh;
  };

  notes = pkgs.writeText "agent-host-notes" (''
    This machine is shared by several agent sessions. Run everything heavy through agent-run: builds, test suites, simulations, data jobs.
      agent-run --mem 4G -- <command>          under ${toString (cfg.runs.shortSeconds / 60)} minutes, goes before long runs
      agent-run --long --mem 12G -- <command>  anything longer
      agent-run --long --cores 4 --mem 8G -- <command>  a long run that keeps 4 cores busy
      agent-run --list                         what runs now
    A run over its --mem is killed. Runs that do not fit wait for their turn.
    Short or not, a run that uses several cores says how many with --cores.
    Work on your own branch, merge origin's default branch into it often, and push it: only pushed work is safe.
  '' + cfg.notes);
  sessionStart = pkgs.writeShellApplication {
    name = "agent-session-start";
    runtimeInputs = with pkgs; [ git jq coreutils ];
    text = ''
      AGENT_SHARED_DIRS=${lib.escapeShellArg (lib.concatStringsSep " " cfg.sharedDirs)}
      AGENT_NOTES=${notes}
    '' + builtins.readFile ./scripts/session-start.sh;
  };

  size = types.strMatching "[1-9][0-9]*[MG]";
in
{
  imports = [ ../../system/unfree.nix ];

  options.homelab.agentHost = {
    enable = lib.mkEnableOption "Claude Code Remote Control servers";
    user = mkOption {
      type = types.str;
      default = "agent";
      description = "User that runs the servers, their sessions and their runs. It is made here, with no sudo.";
    };
    uid = mkOption {
      type = types.ints.between 1000 59999;
      default = 1500;
      description = "Its uid. Fixed, because the limits of its runs are set on user-<uid>.slice.";
    };
    repos = mkOption {
      type = types.attrsOf (types.submodule {
        options = {
          repo = mkOption {
            type = types.strMatching "[A-Za-z0-9-]+/[A-Za-z0-9._-]+";
            description = "The repo on GitHub, as `owner/repo`. Cloned by hand into the user's home (README.md, Set up).";
          };
          sessions = mkOption {
            type = types.ints.between 1 32;
            default = 4;
            description = "Sessions at the same time, each in its own worktree.";
          };
        };
      });
      default = { };
      example = { site = { repo = "octocat/site"; sessions = 2; }; };
      description = "Repos that get a server, by the name of the clone in the user's home.";
    };
    sharedDirs = mkOption {
      type = types.listOf (types.strMatching "[A-Za-z0-9._/-]+");
      default = [ ];
      example = [ ".cache/toolchains" ];
      description = "Gitignored directories of the clone that each new worktree gets a link to, such as toolchains.";
    };
    sessionsMemory = mkOption {
      type = size;
      default = "8G";
      description = "Memory of one server with all its sessions, and of what they run without agent-run.";
    };
    runs = {
      memory = mkOption {
        type = size;
        description = "Memory for all runs of agent-run together.";
      };
      shortReserve = mkOption {
        type = size;
        default = "4G";
        description = "The part of `runs.memory` that long runs never take, also the most one short run can have.";
      };
      longCores = mkOption {
        # Below 50, agent-run tells long runs from short ones by their CPU weight.
        type = types.ints.between 1 49;
        description = "Cores for all long runs together. A run takes one, or as many as its --cores says.";
      };
      shortSeconds = mkOption {
        type = types.ints.positive;
        default = 600;
        description = "Time after which a short run goes on with a long run's share of the CPU.";
      };
      maxSeconds = mkOption {
        type = types.ints.positive;
        default = 86400;
        description = "Time after which any run is stopped.";
      };
    };
    idleDays = mkOption {
      type = types.ints.positive;
      default = 3;
      description = "Days without a change before a merged worktree is removed.";
    };
    notes = mkOption {
      type = types.lines;
      default = "";
      description = "More that each session is told when it starts.";
    };
    packages = mkOption {
      type = types.listOf types.package;
      default = [ ];
      description = "Tools on the sessions' PATH, besides git, gh, nix and the usual shell tools.";
    };
  };

  config = lib.mkIf cfg.enable {
    homelab.unfree.allow = [ "claude-code" ];

    users.users.${cfg.user} = {
      isNormalUser = true;
      inherit (cfg) uid;
      description = "Agent sessions";
      # Its systemd runs from boot: the runs are scopes in it.
      linger = true;
    };

    environment.systemPackages = [ pkgs.claude-code agentRun agentTidy ]
      ++ (with pkgs; [ git gh ripgrep fd jq gnumake file unzip xz ]) ++ cfg.packages;

    # Compilers and wheels downloaded by a repo's own scripts expect a normal Linux loader.
    programs.nix-ld.enable = true;

    # gh holds the token. Not `gh auth setup-git`: that writes a store path, which goes away with an update.
    programs.git = {
      enable = true;
      config.credential."https://github.com".helper = "!gh auth git-credential";
    };

    environment.etc."claude-code/managed-settings.json".source = (pkgs.formats.json { }).generate "managed-settings.json" {
      hooks.SessionStart = [{
        hooks = [{ type = "command"; command = lib.getExe sessionStart; timeout = 30; }];
      }];
    };

    systemd.services = lib.concatMapAttrs
      (name: r: {
        "agent-host-${name}" = {
          description = "Claude Code Remote Control for ${r.repo}";
          wantedBy = [ "multi-user.target" ];
          wants = [ "network-online.target" "user@${uid}.service" ];
          after = [ "network-online.target" "user@${uid}.service" ];
          # Nothing to do before the sign-in and the clone (README.md, Set up).
          unitConfig.ConditionPathExists = [ "${home}/.claude/.credentials.json" "${cloneOf name}/.git" ];
          # A deploy never stops the sessions. A new version is used after a restart by hand.
          restartIfChanged = false;
          stopIfChanged = false;
          startLimitIntervalSec = 0;
          environment = {
            HOME = home;
            XDG_RUNTIME_DIR = runtimeDir;
            DBUS_SESSION_BUS_ADDRESS = "unix:path=${runtimeDir}/bus";
            inherit (config.environment.sessionVariables) NIX_LD NIX_LD_LIBRARY_PATH;
          };
          # The same PATH as a login of the user.
          path = lib.mkForce [ "/run/wrappers" "/run/current-system/sw" ];
          serviceConfig = {
            User = cfg.user;
            Group = "users";
            WorkingDirectory = cloneOf name;
            ExecStart = "${lib.getExe pkgs.claude-code} remote-control --name ${config.networking.hostName}-${name}"
              + " --spawn worktree --capacity ${toString r.sessions} --permission-mode auto";
            # It exits after about 10 minutes without a network.
            Restart = "always";
            RestartSec = 30;
            MemoryMax = cfg.sessionsMemory;
            # One command that takes too much memory dies alone, not the server with every session.
            OOMPolicy = "continue";
          };
        };
        "agent-tidy-${name}" = {
          description = "Update the clone of ${r.repo} and remove merged worktrees";
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          unitConfig.ConditionPathExists = "${cloneOf name}/.git";
          environment.HOME = home;
          serviceConfig = {
            Type = "oneshot";
            User = cfg.user;
            Group = "users";
            ExecStart = "${lib.getExe agentTidy} ${cloneOf name} ${toString cfg.idleDays}";
          };
        };
      })
      cfg.repos;

    # Often: a new worktree starts from the last fetched default branch, and Claude Code itself fetches once a day.
    systemd.timers = lib.mapAttrs'
      (name: _: lib.nameValuePair "agent-tidy-${name}" {
        wantedBy = [ "timers.target" ];
        timerConfig = { OnBootSec = "2min"; OnUnitInactiveSec = "10min"; };
      })
      cfg.repos;

    systemd.slices."user-${uid}" = {
      overrideStrategy = "asDropin";
      sliceConfig.MemoryMax = cfg.runs.memory;
    };

    # The lab and the home network, on top of the router's rules: whatever a session runs reaches the internet only.
    networking.nftables.enable = true;
    networking.nftables.tables.agent-host = {
      family = "inet";
      content = ''
        chain output {
          type filter hook output priority filter; policy accept;
          meta skuid ${uid} ip daddr { 10.0.0.0/8, 100.64.0.0/10, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16 } reject
          meta skuid ${uid} ip6 daddr { fc00::/7, fe80::/10 } reject
        }
      '';
    };
  };
}
