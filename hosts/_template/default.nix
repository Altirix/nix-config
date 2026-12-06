# Copy to hosts/<group>/<name>/, the directory name becomes the hostname.
# Add a secrets.yaml (with a .sops.yaml rule) if the host has its own secrets.
#
# Defaults to an incus VM, whose hardware modules/virtual.nix describes. Other hardware imports its host type and a
# hardware-configuration.nix (`nixos-generate-config --show-hardware-config`). modules/compute.nix is only for the
# hypervisors in hosts/compute/.
{ ... }:

{
  imports = [
    ../../../modules/virtual.nix # adjust ../ to the host's depth
    ./storage.nix
    ./networking.nix
  ];

  system.stateVersion = "26.11";
}
