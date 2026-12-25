{ config, lib, pkgs, ... }:

# GitHub Actions runners for private repos (nixpkgs' services.github-runners), one per repo and VM. A runner takes one
# job, then its files and its processes are gone and it registers again. Only the Nix store stays, which a job can add
# to but not change. Setting it up, and what a workflow has to say: README.md.
let
  cfg = config.homelab.ciRunner;
  inherit (lib) mkOption types;

  userOf = name: "ci-${name}";
  workDirOf = name: "/var/lib/ci-runner/work/${name}";

  privateOnly = pkgs.writeShellApplication {
    name = "ci-runner-private-only";
    runtimeInputs = [ pkgs.curl pkgs.jq ];
    text = builtins.readFile ./scripts/private-only.sh;
  };
in
{
  options.homelab.ciRunner = {
    enable = lib.mkEnableOption "GitHub Actions runners for private repos";

    repos = mkOption {
      type = types.attrsOf (types.strMatching "[A-Za-z0-9-]+/[A-Za-z0-9._-]+");
      default = { };
      example = { site = "octocat/private-site"; };
      description = ''
        Repos that get a runner on this host, as a short name (lower case, at most 20 characters) to `owner/repo`.
        Private ones only: a runner checks before each job and does not start for a public repo.
      '';
    };

    labels = mkOption {
      type = types.listOf types.str;
      default = [ "lab" ];
      description = "Labels of the runners, besides GitHub's own `self-hosted`, `Linux` and `X64`.";
    };

    tokenFile = mkOption {
      type = types.str;
      default = "/var/lib/ci-runner/token";
      description = ''
        File on the host with the fine-grained access token that registers the runners, put there by hand (README.md,
        Set up). Without it no runner starts. Root reads it, a job can't.
      '';
    };

    apiUrl = mkOption {
      type = types.str;
      default = "https://api.github.com";
      description = "GitHub's REST API, which says if a repo is private.";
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
    assertions = [{
      # It ends up in a user name, which has at most 31 characters.
      assertion = lib.all (name: builtins.match "[a-z][a-z0-9-]{0,19}" name != null) (lib.attrNames cfg.repos);
      message = "ciRunner: a name in homelab.ciRunner.repos has lower case letters, digits and dashes, at most 20";
    }];

    services.github-runners = lib.mapAttrs
      (name: repo: {
        enable = true;
        url = "https://github.com/${repo}";
        name = "${config.networking.hostName}-${name}";
        inherit (cfg) package tokenFile extraPackages;
        tokenType = "access";
        extraLabels = cfg.labels;
        ephemeral = true;
        # Its own name, still registered when the VM stopped without taking a job.
        replace = true;
        # A user per repo, so one repo's job can't read another's.
        user = userOf name;
        group = userOf name;
        # On the disk: the default is /run, in memory.
        workDir = workDirOf name;
      })
      cfg.repos;

    users.users = lib.mapAttrs'
      (name: repo: lib.nameValuePair (userOf name) {
        isSystemUser = true;
        group = userOf name;
        description = "CI jobs of ${repo}";
      })
      cfg.repos;
    users.groups = lib.mapAttrs' (name: _: lib.nameValuePair (userOf name) { }) cfg.repos;

    systemd.tmpfiles.rules = [
      "d /var/lib/ci-runner 0755 root root -"
      "d /var/lib/ci-runner/work 0755 root root -"
    ] ++ lib.concatLists (lib.mapAttrsToList
      (name: _: [
        "d ${workDirOf name} 0700 ${userOf name} ${userOf name} -"
        # The runner's own logs, a few files per job.
        "e /var/log/github-runner/${name} - - - 14d"
      ])
      cfg.repos);

    systemd.services = lib.mapAttrs'
      (name: repo: lib.nameValuePair "github-runner-${name}" {
        unitConfig.ConditionPathExists = cfg.tokenFile;
        # GitHub can be away for hours: try again for as long as it takes.
        startLimitIntervalSec = 0;
        serviceConfig = {
          # As root (+), before anything registers.
          ExecStartPre = lib.mkBefore [ "+${lib.getExe privateOnly} ${lib.escapeShellArgs [ cfg.apiUrl repo cfg.tokenFile ]}" ];
          Restart = lib.mkForce "always";
          RestartSec = 15;
          # What a job left running is killed at once when the runner ends.
          KillMode = "mixed";
          # A stop waits for the runner to sign off, not for its job.
          TimeoutStopSec = 60;
          # The lab, on top of the router's rules. The test VMs of a Nix build have networks of their own.
          IPAddressDeny = [ "10.0.0.0/8" "172.16.0.0/12" "192.168.0.0/16" "169.254.0.0/16" "fc00::/7" "fe80::/10" ];
        };
      })
      cfg.repos;

    # NixOS VM tests in jobs: KVM in this VM, on the hypervisors' AMD CPUs.
    boot.kernelModules = [ "kvm-amd" ];

    nix.settings = {
      # A job can't add a cache, so the lab's is here: KiCad comes from it. Nothing built here is deployed or pushed.
      extra-substituters = [ "https://cache.peacocks.me/ci" ];
      extra-trusted-public-keys = [ "ci:0gozQ1SLHPvtLyVHm/a8CGaC/ea0fXuqUkGsnGj2wW4=" ];
      # What jobs leave in the store goes when the disk runs low, not only with the weekly collection.
      min-free = 15 * 1024 * 1024 * 1024;
      max-free = 40 * 1024 * 1024 * 1024;
    };
  };
}
