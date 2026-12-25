{ lib, pkgs, ... }:

# modules/services/agent-host with a stand-in for Claude Code: the server starts once the clone and the sign-in are
# there and comes back when it dies, agent-run keeps its limits and lets short runs go first, agent-tidy removes merged
# worktrees and nothing else, a new worktree gets the shared directories, and the user can't reach private addresses.
{
  name = "agent-host";
  node.pkgsReadOnly = false;

  nodes = {
    machine = {
      imports = [ ../modules/services/agent-host ];
      nixpkgs.overlays = [
        (_: prev: {
          claude-code = prev.writeShellScriptBin "claude" ''echo "$@" > ~/args; echo start >> ~/starts; exec sleep infinity'';
        })
      ];
      homelab.agentHost = {
        enable = true;
        repos.site.repo = "octocat/site";
        sharedDirs = [ ".cache/toolchains" ];
        sessionsMemory = "300M";
        runs = { memory = "600M"; shortReserve = "200M"; long = 2; shortSeconds = 8; };
      };
      # The test framework panics on any OOM kill, here one is the point.
      boot.kernel.sysctl."vm.panic_on_oom" = lib.mkForce 0;
      virtualisation.memorySize = 1536;
      virtualisation.cores = 2;
    };
    other = {
      networking.firewall.allowedTCPPorts = [ 80 ];
      services.nginx = { enable = true; virtualHosts.other = { }; };
    };
  };

  testScript = builtins.readFile ./agent-host.py;
}
