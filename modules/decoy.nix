{ config, inputs, lib, ... }:

# A ContextHole trap on a rented server of its own. It expects to be attacked and to be taken over one day, so it is on
# no tunnel, sends nothing to the lab, and holds no secret and no address of the lab. The lab fetches its log
# (services/contexthole).
{
  imports = [ inputs.nix-packages.nixosModules.contexthole ];

  config = {
    assertions = [{
      assertion = config.services.contexthole.send.keys != [ ];
      message = "decoy: set services.contexthole.send.keys to the dashboard's public key, or the dashboard runs on the trap";
    }];

    services.contexthole = {
      enable = true;
      openFirewall = true;
      listen = lib.mkDefault [ ":80" ":8080" ];
      tls.listen = lib.mkDefault [ ":443" ];
      ssh.listen = lib.mkDefault [ ":22" ];
      telnet.listen = lib.mkDefault [ ":23" ];
      postgres.listen = lib.mkDefault [ ":5432" ];
    };

    # The trap has port 22, the real SSH server moves away.
    services.openssh.ports = [ 52022 ];

    homelab.monitoring.shipTo = null;
    # CI pushes what it builds to a public cache, and the system holds the trap's name.
    homelab.ci.build = false;
    # The revision would name this repo to whoever takes the server over.
    system.configurationRevision = lib.mkForce null;

    networking = {
      useDHCP = lib.mkDefault true;
      nftables.enable = true;
      firewall = {
        enable = true;
        allowedTCPPorts = [ 52022 ];
      };
    };
  };
}
