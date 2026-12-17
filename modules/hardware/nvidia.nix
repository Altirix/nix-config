{ config, lib, pkgs, ... }:

# The NVIDIA driver for a desktop GPU: the open kernel modules (Turing and newer), Wayland, and video memory kept over
# suspend and hibernation.
let
  cfg = config.homelab.hardware.nvidia;
in
{
  options.homelab.hardware.nvidia = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Use the NVIDIA driver for a local GPU. Not for vGPU (modules/services/vgpu).";
    };
    open = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Use the open kernel modules. Turing (RTX 20) and newer only, older GPUs need false.";
    };
  };

  config = lib.mkIf cfg.enable {
    homelab.unfree.allow = [ "nvidia-x11" "nvidia-settings" "nvidia-persistenced" ];

    services.xserver.videoDrivers = [ "nvidia" ];

    hardware.graphics = {
      enable = true;
      # 32-bit games (Steam, Proton).
      enable32Bit = true;
      # The VA-API driver LIBVA_DRIVER_NAME below names.
      extraPackages = [ pkgs.nvidia-vaapi-driver ];
    };

    hardware.nvidia = {
      inherit (cfg) open;
      package = config.boot.kernelPackages.nvidiaPackages.stable;
      modesetting.enable = true;
      # Saves video memory to disk on suspend and hibernation. Without it the desktop comes back broken.
      powerManagement.enable = true;
      nvidiaSettings = true;
    };

    # Hardware video decode and the NVIDIA GLX for Wayland sessions and Electron apps.
    environment.sessionVariables = {
      LIBVA_DRIVER_NAME = "nvidia";
      NVD_BACKEND = "direct";
      __GLX_VENDOR_LIBRARY_NAME = "nvidia";
      ELECTRON_OZONE_PLATFORM_HINT = "auto";
    };
  };
}
