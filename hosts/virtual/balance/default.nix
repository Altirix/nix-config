{ ... }:

# Balance (modules/services/balance), at balance.peacocks.me through the edge.
{
  imports = [
    ../../../modules/virtual.nix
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
  };

  # One public group with sample data, "Try the demo" on the start page: anyone can open it and change it, the worker
  # replaces it every 6 hours. Only the operator makes the other groups.
  services.balance.demo.enable = true;
}
