{ lib, pkgs, ... }:

# modules/services/ci-control and ci-runner with stand-ins for GitHub and for the runner's program: a waiting job gets a
# runner on the CI VM, of any repo. Outside code gets none, and is stopped before its first step when GitHub gives it to
# a runner that was there for another job. A job reaches nothing private and finds nothing of the last one. A deploy
# leaves it running. The real GitHub is not covered.
let
  keys = import (pkgs.path + "/nixos/tests/ssh-keys.nix") pkgs;

  listener = pkgs.writeShellApplication {
    name = "Runner.Listener";
    runtimeInputs = with pkgs; [ curl findutils gnugrep jq procps systemd ];
    text = builtins.readFile ./ci-runner-job.sh;
  };
in
{
  name = "ci-runner";

  nodes = {
    control = { nodes, ... }: {
      imports = [ ../modules/services/ci-control ];
      homelab.ciControl = {
        enable = true;
        apiUrl = "http://ci:8000";
        authors = [ "octocat" ];
        shortReserve = 1;
        vms.ci = {
          address = nodes.ci.networking.primaryIPAddress;
          inherit (nodes.ci.homelab.ciRunner) memory;
          reserve = lib.mapAttrs (_: size: size.reserve) nodes.ci.homelab.ciRunner.sizes;
        };
      };
      environment.etc.test-key = { source = keys.snakeOilEd25519PrivateKey; mode = "0600"; };
    };

    ci = { nodes, ... }: {
      imports = [ ../modules/services/ci-runner ];
      virtualisation.memorySize = 3072;
      # The test driver makes a machine stop when one of its jobs runs out of memory.
      boot.kernel.sysctl."vm.panic_on_oom" = lib.mkForce 0;
      homelab.ciRunner = {
        enable = true;
        authors = [ "octocat" ];
        control = {
          address = nodes.control.networking.primaryIPAddress;
          key = keys.snakeOilEd25519PublicKey;
        };
        memory = 2;
        sizes = {
          short = { limit = 1; reserve = 1; };
          long = { limit = 1; reserve = 1; };
        };
        package = listener;
      };
      # Less than the 400 MB that a job tries.
      systemd.services."ci-job-short@".serviceConfig.MemoryMax = lib.mkForce "300M";

      # A deploy that changes the jobs and the Nix daemon.
      specialisation.changed.configuration = {
        homelab.ciRunner.extraPackages = [ pkgs.hello ];
        nix.settings.max-jobs = 7;
      };

      services.openssh.enable = true;
      # A private address that answers, so a refused connection is the sandbox's doing.
      networking = {
        firewall.allowedTCPPorts = [ 8000 ];
        interfaces.lo.ipv4.addresses = [{ address = "10.99.0.1"; prefixLength = 32; }];
      };
      systemd.services.api = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = "${lib.getExe pkgs.python3} ${./ci-runner-api.py}";
      };

      nix.settings = {
        experimental-features = [ "nix-command" "flakes" ];
        # The test's disk is smaller than what the module keeps free.
        min-free = lib.mkForce 0;
      };
    };
  };

  testScript = builtins.readFile ./ci-runner.py;
}
