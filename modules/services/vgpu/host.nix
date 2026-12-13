{ config, lib, inputs, ... }:

# NVIDIA vGPU host driver (nix-packages' vgpu-host module). The card stays with the host, incus VMs take a mediated
# slice with `incus config device add <vm> gpu gpu gputype=mdev mdev=nvidia-<id>` (`incus info --resources` lists the
# ids).
# The GRID KVM zip isn't publicly downloadable, add it to the store of the machine that builds (as root, once per
# release: the system keeps it from then on):
#   nix-store --add-fixed sha256 NVIDIA-GRID-Linux-KVM-<host>-<guest>-<windows>.zip
{
  imports = [
    inputs.nix-packages.nixosModules.vgpu-host
    (import ./common.nix false)
  ];

  config = lib.mkIf config.homelab.vgpu.enable {
    # The GRID zip is added to the store by hand (README.md, Host), CI can't fetch it.
    homelab.ci.build = false;

    boot.kernelParams = [ "iommu=pt" ];

    # The card's load, memory, temperature, power and clocks through nvidia-smi, with the host's metrics
    # (services/monitoring). The guests' slices count in the card's totals.
    services.prometheus.exporters.nvidia-gpu = {
      enable = true;
      listenAddress = "127.0.0.1";
    };
    homelab.monitoring.metrics.scrape.gpu.port = config.services.prometheus.exporters.nvidia-gpu.port;
  };
}
