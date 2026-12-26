{ lib, pkgs, ... }:

# modules/services/ci-runner with a stand-in for GitHub's API and for the runner's program, whose job looks at what it
# can reach. No runner without the token, for a repo of the wrong kind, or for a public one that runs outsiders'
# code without approval. A job can't read the token, another repo's files or a private address, and the next job finds
# nothing of the last one. A fork's job is stopped before its first step. A switch leaves a running job and its Nix build
# alone, and an idle runner takes the new config at once. Registering with the real GitHub is not covered.
let
  # The program that the runner starts for a job. This one's job builds with Nix when the test says so.
  worker = pkgs.writeShellApplication {
    name = "Runner.Worker";
    text = builtins.readFile ./ci-runner-slow-job.sh;
  };

  # What services.github-runners calls. `run` is one job.
  listener = pkgs.writeShellApplication {
    name = "Runner.Listener";
    runtimeInputs = [ pkgs.curl pkgs.procps pkgs.gnugrep worker ];
    text = builtins.readFile ./ci-runner-job.sh;
  };

  common = {
    imports = [ ../modules/services/ci-runner ];

    homelab.ciRunner = {
      enable = true;
      apiUrl = "http://127.0.0.1:8000";
      # The module picks the runner's Node versions with an override.
      package = lib.makeOverridable ({ nodeRuntimes ? [ ] }: listener // { inherit nodeRuntimes; }) { };
    };

    # A private address that answers, so a refused connection is the sandbox's doing.
    networking.interfaces.lo.ipv4.addresses = [{ address = "10.99.0.1"; prefixLength = 32; }];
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
in
{
  name = "ci-runner";

  nodes = {
    private = {
      imports = [ common ];
      virtualisation.memorySize = 2048;
      # The test driver makes a machine stop when one of its jobs runs out of memory.
      boot.kernel.sysctl."vm.panic_on_oom" = lib.mkForce 0;
      homelab.ciRunner = {
        memory = "1536M";
        repos = {
          one = { repo = "octocat/one"; memory = "300M"; long = "1G"; };
          two.repo = "octocat/two";
          wrong.repo = "octocat/open-mine";
          idle.repo = "octocat/idle";
          slow = { repo = "octocat/slow"; memory = "400M"; };
        };
      };

      # Test VMs leave switch-to-configuration out. They boot the kernel directly, so there is no bootloader to install.
      system.switch.enable = true;
      boot.loader.grub.enable = false;
      # What the test deploys: it changes every runner, and Nix's daemon.
      specialisation.next.configuration = {
        homelab.ciRunner = {
          labels = [ "lab" "next" ];
          repos.slow.memory = lib.mkForce "500M";
        };
        nix.settings.keep-going = true;
      };
    };

    public = {
      imports = [ common ];
      homelab.ciRunner = {
        public = true;
        repos = {
          mine = { repo = "octocat/open-mine"; runners = 2; };
          fork.repo = "octocat/open-fork";
          target.repo = "octocat/open-target";
          lax.repo = "octocat/open-lax";
          wrong.repo = "octocat/one";
        };
      };
    };
  };

  testScript = builtins.readFile ./ci-runner.py;
}
