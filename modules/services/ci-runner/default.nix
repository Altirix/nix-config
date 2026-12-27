{ config, lib, pkgs, ... }:

# A VM that runs GitHub Actions jobs of any repo. It holds no token and asks GitHub for nothing: ci-control
# (../ci-control) logs in over ssh and hands it a runner that is good for one job. After the job its user, files and
# processes are gone. The Nix store stays, which a job can add to but not change, and the folder in which a repo's long
# tests keep their state. README.md.
let
  cfg = config.homelab.ciRunner;
  inherit (lib) mkOption types;
  gib = n: n * 1024 * 1024 * 1024;

  user = "ci-control";
  runDir = "/run/ci-runner";
  keepDir = "/var/lib/ci-runner/keep";

  # What ci-control may do here, as its key's forced command.
  accept = pkgs.writers.writePython3Bin "ci-runner-accept" { doCheck = false; } ./scripts/accept.py;

  # Around a job, as root.
  prepare = pkgs.writeShellApplication {
    name = "ci-job-prepare";
    runtimeInputs = [ pkgs.coreutils config.systemd.package ];
    text = builtins.readFile ./scripts/prepare.sh;
  };
  clean = pkgs.writeShellApplication {
    name = "ci-job-clean";
    runtimeInputs = [ pkgs.coreutils pkgs.util-linux ];
    text = builtins.readFile ./scripts/clean.sh;
  };

  ownCodeOnly = pkgs.writeShellApplication {
    name = "ci-runner-own-code-only";
    runtimeInputs = [ pkgs.jq pkgs.util-linux ];
    text = builtins.readFile ./scripts/own-code-only.sh;
  };
  # The runner takes a hook by its ending, .sh.
  jobStarted = pkgs.writeShellScript "job-started.sh"
    "exec ${lib.getExe ownCodeOnly} ${lib.escapeShellArgs cfg.authors}";
  runJob = pkgs.writeShellApplication {
    name = "ci-job-run";
    text = builtins.readFile ./scripts/run.sh;
  };

  jobUnit = size:
    let long = size == "long"; in
    {
      description = "CI job in %i (${size})";
      # A deploy leaves a running job alone. The next one has the new config.
      restartIfChanged = false;
      stopIfChanged = false;
      # A job that ended badly leaves no failed unit: GitHub shows it, and the name is not used again.
      unitConfig.CollectMode = "inactive-or-failed";

      environment = {
        ACTIONS_RUNNER_HOOK_JOB_STARTED = "${jobStarted}";
      } // lib.optionalAttrs long {
        # The runner gives a job's steps 500, the kernel then picks the largest process with half the memory added.
        PIPELINE_JOB_OOMSCOREADJ = "0";
        # A test that was stopped carries on from here.
        LAB_KEEP = keepDir;
      };
      path = [ pkgs.bashInteractive pkgs.coreutils pkgs.git pkgs.gnutar pkgs.gzip config.nix.package ] ++ cfg.extraPackages;

      serviceConfig = {
        # As root (+): a long test gets its repo's folder.
        ExecStartPre = lib.optional long "+${lib.getExe prepare} %n ${runDir}/%i/repo ${keepDir}";
        ExecStart = "${lib.getExe runJob} ${lib.getExe' cfg.package "Runner.Listener"}";
        ExecStopPost = "+${lib.getExe clean} ${runDir}/%i /var/lib/private/ci-job/%i";
        Restart = "no";
        LoadCredential = [ "jit:${runDir}/%i/jit" "repo:${runDir}/%i/repo" ];

        # A user per job, so one can't read or stop another. Its folder is on the disk, /run is memory.
        DynamicUser = true;
        # Without a name systemd takes the unit's without the part after the @: one user for all short jobs.
        User = "job-%i";
        StateDirectory = "ci-job/%i";
        StateDirectoryMode = "0700";
        WorkingDirectory = "%S/ci-job/%i";

        Slice = "runners.slice";
        MemoryMax = gib cfg.sizes.${size}.limit;
        MemorySwapMax = 0;
        # systemd's default is 100.
        CPUWeight = if long then 20 else 100;
        # Without it the runner goes too when a job runs out of memory, and GitHub only shows that it was lost.
        OOMPolicy = "continue";
        # What a job left running is killed at once when the runner ends.
        KillMode = "mixed";
        KillSignal = "SIGINT";
        # A stop waits for the runner to sign off, not for its job.
        TimeoutStopSec = 60;

        # The lab, on top of the router's rules. The test VMs of a Nix build have networks of their own.
        IPAddressDeny = [ "10.0.0.0/8" "172.16.0.0/12" "192.168.0.0/16" "169.254.0.0/16" "fc00::/7" "fe80::/10" ];

        # As nixpkgs' services.github-runners. Not here because Node or Nix need them: MemoryDenyWriteExecute and
        # ProcSubset.
        CapabilityBoundingSet = "";
        AmbientCapabilities = "";
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateMounts = true;
        PrivateTmp = true;
        PrivateUsers = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        ProtectSystem = "strict";
        RemoveIPC = true;
        RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" "AF_NETLINK" ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallFilter = [
          "~@clock"
          "~@cpu-emulation"
          "~@module"
          "~@mount"
          "~@obsolete"
          "~@raw-io"
          "~@reboot"
          "~capset"
          "~setdomainname"
          "~sethostname"
        ];
        UMask = "0066";
      } // lib.optionalAttrs long {
        ReadWritePaths = [ keepDir ];
      };
    };

  size = { limit, reserve, what }: mkOption {
    default = { };
    description = "The size of ${what}.";
    type = types.submodule {
      options = {
        limit = mkOption {
          type = types.ints.positive;
          default = limit;
          description = ''
            Memory in GiB that one job can use. A job that wants more loses its largest process, so its step fails and
            the other jobs go on. A Nix build runs in the daemon and counts only for `memory`.
          '';
        };
        reserve = mkOption {
          type = types.ints.positive;
          default = reserve;
          description = "Memory in GiB that ci-control counts for one job when it looks for room, or what the job uses if that is more.";
        };
      };
    };
  };
in
{
  options.homelab.ciRunner = {
    enable = lib.mkEnableOption "GitHub Actions jobs, handed out by a ci-control host";

    control = {
      address = mkOption {
        type = types.str;
        description = "Address of the ci-control host, the only one its key works from.";
      };
      key = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "The ci-control host's public ssh key (../ci-control/README.md, Set up). Without it no job starts.";
      };
    };

    authors = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "octocat" ];
      description = "GitHub accounts whose jobs run here. For every other one the runner is killed before its first step.";
    };

    memory = mkOption {
      type = types.ints.positive;
      example = 14;
      description = "Memory in GiB for all jobs and their Nix builds together. Keep it 2 under the VM's.";
    };

    sizes = {
      short = size { limit = 6; reserve = 3; what = "a short job, label `lab`"; };
      long = size { limit = 13; reserve = 7; what = "a long test, label `lab-long`"; };
    };

    package = lib.mkPackageOption pkgs "github-runner" { };

    extraPackages = mkOption {
      type = types.listOf types.package;
      default = with pkgs; [ curl diffutils findutils gawk gh gnugrep gnused jq unzip which xz zstd ];
      defaultText = lib.literalExpression "with pkgs; [ curl diffutils findutils gawk gh gnugrep gnused jq unzip which xz zstd ]";
      description = "Tools on a job's PATH, besides bash, coreutils, git, tar, gzip and nix. A repo's own come from its flake.";
    };
  };

  config = lib.mkIf cfg.enable {
    users.users.${user} = {
      isSystemUser = true;
      group = user;
      description = "ci-control, which starts the jobs";
      # sshd runs the forced command with it.
      shell = pkgs.bashInteractive;
      openssh.authorizedKeys.keys = lib.optional (cfg.control.key != null)
        ''restrict,from="${cfg.control.address}",command="${lib.getExe accept}" ${cfg.control.key}'';
    };
    users.groups.${user} = { };

    security.polkit = {
      enable = true;
      extraConfig = builtins.readFile ./config/jobs.rules;
    };

    systemd.tmpfiles.rules = [
      "d ${runDir} 0700 ${user} ${user} -"
      "d /var/lib/ci-runner 0755 root root -"
      # Only ci-control lists it: the names are those of private repos.
      "d ${keepDir} 0751 root ${user} -"
      # What a repo's long tests did not use for 10 days.
      "e ${keepDir}/* - - - 10d"
    ];

    systemd.slices.runners = {
      description = "All CI jobs of this host and their Nix builds";
      sliceConfig = { MemoryMax = gib cfg.memory; MemorySwapMax = 0; };
    };

    systemd.services = {
      "ci-job-short@" = jobUnit "short";
      "ci-job-long@" = jobUnit "long";
      # What a job builds counts too, or a few VM tests at once take the memory of the whole VM.
      nix-daemon.serviceConfig = { Slice = "runners.slice"; OOMPolicy = "continue"; };
    };

    # NixOS VM tests in jobs: KVM in this VM, on the hypervisors' AMD CPUs.
    boot.kernelModules = [ "kvm-amd" ];

    nix.settings = {
      # A job can't add a cache, so the lab's is here: KiCad comes from it. Nothing built here is deployed or pushed.
      extra-substituters = [ "https://cache.peacocks.me/ci" ];
      extra-trusted-public-keys = [ "ci:0gozQ1SLHPvtLyVHm/a8CGaC/ea0fXuqUkGsnGj2wW4=" ];
      # Builds at the same time. One for each core would be more VM tests than fit in the memory.
      max-jobs = lib.mkDefault (lib.max 1 (cfg.memory / 4));
      # What jobs leave in the store goes when the disk runs low, not only with the weekly collection.
      min-free = 15 * 1024 * 1024 * 1024;
      max-free = 40 * 1024 * 1024 * 1024;
    };
  };
}
