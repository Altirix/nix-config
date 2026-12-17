guest:
{ config, lib, ... }:

# Shared by host.nix and guest.nix: the release. nix-packages' vgpu modules (imported by host.nix and guest.nix) build
# the driver. They hold no release and no NVIDIA file, so the lab's release lives here (releases.nix).
let
  cfg = config.homelab.vgpu;
  inherit (lib) mkOption types;
  releases = import ./releases.nix;
in
{
  # homelab.unfree.allow below.
  imports = [ ../../system/unfree.nix ];

  options.homelab.vgpu = {
    enable = lib.mkEnableOption "NVIDIA vGPU ${if guest then "guest" else "host"} driver";

    release = mkOption {
      type = types.enum (lib.attrNames releases);
      default = "19.6";
      description = "vGPU release: a key of releases.nix. The host and its guests must run the same release.";
    };
  };

  config = lib.mkIf cfg.enable {
    hardware.nvidia.vgpu = {
      enable = true;
      release = releases.${cfg.release} // { name = cfg.release; };
    };

    # The drivers, and the GRID zip the host's is built from (requireFile marks what it asks for unfree).
    homelab.unfree.allow = [ "nvidia-vgpu" "NVIDIA-GRID-Linux-KVM" ];
  };
}
