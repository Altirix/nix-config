{ ... }:

# Balance (modules/services/balance), at balance.peacocks.me through the edge.
{
  imports = [
    ../../../modules/virtual.nix
    ./hardware-configuration.nix
    ./storage.nix
    ./networking.nix
  ];

  system.stateVersion = "26.05";

  # The API and the worker (Node), PostgreSQL and Caddy.
  homelab.vm = {
    cpus = 2;
    memory = "2GiB";
  };

  homelab.balance = {
    enable = true;
    url = "https://balance.peacocks.me";
    # The edge's tunnel address.
    trustedProxies = [ "10.0.0.1" ];
  };
}
