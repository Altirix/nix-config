{ ... }:

{
  imports = [
    ../../../modules/compute.nix
    ./hardware-configuration.nix
    ./storage.nix
    ./networking.nix
  ];

  system.stateVersion = "26.05";

  # Tesla T4, shared with incus VMs as vGPU slices. Defaults to 19.6, the newest release FastAPI-DLS supports.
  homelab.vgpu.enable = true;
}
