{ lib, pkgs, ... }:

# modules/services/ci-runner with a stand-in for GitHub's API and for the runner's program, whose job looks at what it
# can reach: no runner without the token or for a public repo, a job can't read the token, another repo's files or a
# private address, and the next job finds nothing of the last one. Registering with the real GitHub is not covered.
let
  # What services.github-runners calls. `run` is one job.
  listener = pkgs.writeShellApplication {
    name = "Runner.Listener";
    runtimeInputs = [ pkgs.curl pkgs.procps ];
    text = builtins.readFile ./ci-runner-job.sh;
  };
in
{
  name = "ci-runner";

  nodes.machine = {
    imports = [ ../modules/services/ci-runner ];

    networking.hostName = "ci";
    homelab.ciRunner = {
      enable = true;
      apiUrl = "http://127.0.0.1:8000";
      # The module picks the runner's Node versions with an override.
      package = lib.makeOverridable ({ nodeRuntimes ? [ ] }: listener // { inherit nodeRuntimes; }) { };
      repos = {
        one = "octocat/one";
        two = "octocat/two";
        open = "octocat/open";
      };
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

  testScript = builtins.readFile ./ci-runner.py;
}
