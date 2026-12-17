guest:
{ config, lib, pkgs, ... }:

# Shared by host.nix and guest.nix: the release and the driver built for it.
let
  cfg = config.homelab.vgpu;
  inherit (lib) mkOption types;
  nvidiaPackages = config.boot.kernelPackages.nvidiaPackages;
  releases = import ./releases.nix;
  r = releases.${cfg.release} or null;

  zipFilename = if r != null then "NVIDIA-GRID-Linux-KVM-${r.host}-${r.guest}-${r.windows}.zip" else null;
  # The host zip the driver is built from, the same store path as the build's own: added by hand (host.nix), so the
  # system keeps it (extraDependencies) or the weekly GC deletes it and the next build stops for it.
  zip = pkgs.requireFile {
    name = zipFilename;
    hash = r.zipSha256;
    url = "https://www.nvidia.com/object/vGPU-software-driver.html";
  };

  # Headless, so no settings or persistenced.
  fromRelease = nvidiaPackages.mkVgpuDriver {
    version = r.host;
    guestVersion = r.guest;
    sha256 = r.zipSha256;
    inherit (r) guestSha256;
    openSha256 = null;
    gridVersion = cfg.release;
    generalVersion = r.guest;
    useSettings = false;
    usePersistenced = false;
    inherit zipFilename;
    vgpuPatcher = null;
    postPatch = lib.optionalString (!guest) hostKernelFixes;
    postInstall = signModules;
  };

  # nixpkgs signs each kernel module with kmodigest, and the module set (aggregateModules) reads a `<module>.ko.cer`
  # for every external module. vgpu4nixos copies the .ko files itself and writes no certificate, so the system build
  # stops at `cat: misc/nvidia.ko.cer: No such file or directory`. Sign them here, after nuke-refs, as kbuild's
  # modules_install does.
  signModules = ''
    for m in "$bin"/lib/modules/*/misc/*.ko; do
      ${lib.getExe pkgs.buildPackages.kmodigest} "$m"
    done
  '';

  # Linux 6.12.120 backported half of 6.17's irqbypass rework: `producer.token` became `eventfd`, and
  # irq_bypass_register_producer takes (producer, eventfd). The driver knows only the old call and 6.17's
  # (producer, eventfd, irq), so without `token` and without the 6.17 form it now passes the eventfd. `producer.irq`
  # is still set by the driver in that case. --replace-fail stops the build when a release changes these lines:
  # check then whether the driver handles the two-argument form itself, and drop this.
  hostKernelFixes = ''
    substituteInPlace kernel/nvidia-vgpu-vfio/nvidia-vgpu-vfio.c --replace-fail \
      '#else
        ret = irq_bypass_register_producer(&vgpu_dev->intr_info.msix[vector].producer);' \
      '#elif !defined(NV_IRQ_BYPASS_PRODUCER_HAS_TOKEN)
        ret = irq_bypass_register_producer(&vgpu_dev->intr_info.msix[vector].producer, trigger);
    #else
        ret = irq_bypass_register_producer(&vgpu_dev->intr_info.msix[vector].producer);'
  '';
  packaged = "${if guest then "grid" else "vgpu"}_${lib.replaceStrings [ "." ] [ "_" ] cfg.release}";
  driver = if r != null then fromRelease else nvidiaPackages.${packaged};
in
{
  options.homelab.vgpu = {
    enable = lib.mkEnableOption "NVIDIA vGPU ${if guest then "guest" else "host"} driver";

    release = mkOption {
      type = types.str;
      default = "19.6";
      description = ''
        vGPU release: a key of releases.nix, or a release that vgpu4nixos packages (16.2 to 18.4). The host and its
        guests must run the same release.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = guest || r == null || r.zipSha256 != null;
        message = "vgpu: set zipSha256 for ${cfg.release} in modules/services/vgpu/releases.nix (`nix hash file --type sha256 <zip>`)";
      }
    ];

    # vGPU releases target the RHEL 10 kernel, so stay on the LTS that matches it.
    boot.kernelPackages = lib.mkDefault pkgs.linuxPackages_6_12;

    # vgpu4nixos keeps the kernel modules in `bin`, nixpkgs' nvidia module (guests) looks for them in `mod`.
    hardware.nvidia.package = driver // { mod = driver.bin; };

    # The drivers, and the GRID zip they are built from (NVIDIA-GRID-..., requireFile marks what it asks for unfree).
    nixpkgs.config.allowUnfreePredicate = pkg: lib.hasPrefix "nvidia" (lib.toLower (lib.getName pkg));

    system.extraDependencies = lib.optional (!guest && r != null && r.zipSha256 != null) zip;
  };
}
