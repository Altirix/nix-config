# Copy to hosts/<group>/<name>/. The directory name is the hostname, the group its type: flake.nix imports
# modules/<group>.nix and the host's hardware-configuration.nix, storage.nix and networking.nix when they exist.
# Add a secrets.yaml (with a .sops.yaml rule) if the host has its own secrets.
#
# For an Incus VM (hosts/virtual/), modules/virtual.nix describes the hardware and the root disk. Other hardware
# adds a hardware-configuration.nix (`nixos-generate-config --show-hardware-config`) and a storage.nix.
{
  system.stateVersion = "26.11";
}
