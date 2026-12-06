{ ... }:

{
  imports = [
    ../../../modules/compute.nix
    ./hardware-configuration.nix
    ./storage.nix
    ./networking.nix
  ];

  system.stateVersion = "26.05";
}
