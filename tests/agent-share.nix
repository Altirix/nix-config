{ lib, pkgs, ... }:

# modules/services/agent-share with two clients: each adds files for its own projects (the second has two) and reads those
# of all, a file on the share can't be changed by anyone, and old files go by age and by the project's limit. The first
# client is an agent host, whose firewall must let the mount through and nothing else.
let
  client = projects: { nodes, ... }: {
    imports = [ ../modules/services/agent-share ];
    homelab.agentShare.client = {
      enable = true;
      server = "store";
      address = nodes.store.networking.primaryIPAddress;
      inherit projects;
    };
  };
in
{
  name = "agent-share";
  node.pkgsReadOnly = false;

  nodes = {
    store = { nodes, ... }: {
      imports = [ ../modules/services/agent-share ];
      homelab.agentShare.server = {
        enable = true;
        projects.one = { address = nodes.one.networking.primaryIPAddress; limit = "100M"; };
        projects.two = { address = nodes.two.networking.primaryIPAddress; limit = "100M"; };
        projects.three = { address = nodes.two.networking.primaryIPAddress; limit = "100M"; };
      };
    };
    one = {
      imports = [ (client [ "one" ]) ../modules/services/agent-host ];
      nixpkgs.overlays = [ (_: prev: { claude-code = prev.writeShellScriptBin "claude" "exec sleep infinity"; }) ];
      homelab.agentHost = { enable = true; runs = { memory = "400M"; shortReserve = "200M"; longCores = 1; }; };
    };
    two = {
      imports = [ (client [ "two" "three" ]) ];
      users.users.agent = { isNormalUser = true; uid = lib.mkForce 1500; };
      environment.systemPackages = [ pkgs.git ];
    };
  };

  testScript = builtins.readFile ./agent-share.py;
}
