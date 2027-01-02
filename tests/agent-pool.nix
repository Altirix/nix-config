self:
{ lib, pkgs, ... }:

# modules/services/agent-pool, driven from `client`, which stands in for the edge as in rea.nix: agents of two projects
# work in their own checkouts, share the memory for runs, and reach neither each other nor the lab. No relay: the push is
# Switchboard's own VM test.
{
  name = "agent-pool";
  # modules/services/switchboard takes Switchboard's module from the nix-packages input.
  node.specialArgs.inputs = self.inputs;

  nodes = {
    machine = { nodes, ... }: {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/system/secrets.nix
        ../modules/services/agent-pool
      ];
      # As on the real host: modules/packages.nix.
      _module.args.homelabPackages = self.inputs.nix-packages.packages.x86_64-linux;

      homelab.agentPool = {
        enable = true;
        # The ones that the test leaves open: one of alpha, two of alpha2, five of beta.
        sessions.total = 8;
        runs = { memory = 3; shortReserve = 1; longCores = 2; shortSeconds = 8; };
        internet.hosts = [ "mirror.example" "inside.example" ];
        files.limit = 1;
        packages = [ pkgs.python3 ];
      };

      networking.hosts."203.0.113.5" = [ "mirror.example" "other.example" ];
      networking.hosts.${nodes.client.networking.primaryIPAddress} = [ "inside.example" ];

      homelab.publish.proxies = with nodes.client.networking; [ primaryIPAddress primaryIPv6Address ];
      # A test secret in place of the sops one.
      homelab.switchboard.gateway = {
        secretsFile = pkgs.writeText "unused" "";
        publicNames = [ "machine" ];
      };
      sops.secrets = lib.mkForce { };
      services.switchboard.gateway.relaySecretFile = lib.mkForce "/etc/switchboard-test/relay-secret";
      environment.etc."switchboard-test/relay-secret".text = "a-test-secret-of-32-characters!!";

      # As on the real host: modules/virtual.nix.
      networking.nftables.enable = true;
      # The test framework panics on any OOM kill, here one is the point.
      boot.kernel.sysctl."vm.panic_on_oom" = lib.mkForce 0;
      virtualisation.memorySize = 4096;
      virtualisation.cores = 2;
      virtualisation.diskSize = 8192;
    };

    client = {
      environment.systemPackages = [
        pkgs.curl
        (pkgs.writers.writePython3Bin "mcp-call" { flakeIgnore = [ "E501" ]; } (builtins.readFile ./mcp-call.py))
      ];
      networking.firewall.allowedTCPPorts = [ 80 ];
      services.nginx = { enable = true; virtualHosts.client = { }; };
    };
  };

  testScript = { nodes, ... }: ''
    MCP = "http://machine:${toString nodes.machine.homelab.switchboard.gateway.port}"
    PORTAL = "http://machine:${toString nodes.machine.homelab.switchboard.gateway.portalPort}"
    STATE = "${nodes.machine.services.switchboard.gateway.settings.stateDir}"
    CLIENT_ADDRESS = "${nodes.client.networking.primaryIPAddress}"
    NIX = "${nodes.machine.nix.package}/bin/nix"
    USER = "${nodes.machine.services.switchboard.runner.kinds.code.user or "switchboard-web"}"
  '' + builtins.readFile ./agent-pool.py;
}
