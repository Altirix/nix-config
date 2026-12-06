{ ... }:

# Part-DB (modules/services/partdb), at parts.peacocks.me through the edge.
{
  imports = [
    ../../../modules/virtual.nix
    ./storage.nix
    ./networking.nix
  ];

  system.stateVersion = "26.05";

  homelab.partdb = {
    enable = true;
    url = "https://parts.peacocks.me/";
  };
}
