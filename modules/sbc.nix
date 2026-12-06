{ lib, ... }:

# Shared SBC defaults. Board hardware (including its root filesystem) and optional
# services are selected by each host.
{
  homelab.secrets.groupFile = ../secrets/sbc.yaml;
  homelab.wifi.enable = lib.mkDefault true;

  networking.useDHCP = true;
  # Plain LAN, no admin VLAN.
  networking.firewall.allowedTCPPorts = [ 22 ];
  # Reachable as <hostname>.local.
  services.avahi = {
    enable = true;
    nssmdns4 = true;
    settings.publish = {
      disable-publishing = false;
      publish-addresses = true;
    };
  };
}
