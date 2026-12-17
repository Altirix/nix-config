{ config, inputs, lib, pkgs, ... }:

# Secure Boot with lanzaboote: systemd-boot and signed unified kernel images. The keys are made on the first boot and
# enrolled by systemd-boot on the next one, the firmware must be in Setup Mode for that (modules/desktop/README.md).
let
  cfg = config.homelab.boot.secureBoot;
in
{
  imports = [ inputs.lanzaboote.nixosModules.lanzaboote ];

  options.homelab.boot.secureBoot.enable = lib.mkOption {
    type = lib.types.bool;
    default = false;
    description = ''
      Boot through lanzaboote in place of systemd-boot. The Secure Boot keys are made on the first boot and enrolled
      with Microsoft's keys, so Windows and the GPU's option ROM still start.
    '';
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = !config.homelab.boot.grubMirror.enable;
        message = "secure-boot: lanzaboote is systemd-boot, it can't install to mirrored ESPs or BIOS (homelab.boot.grubMirror)";
      }
    ];

    # lanzaboote installs systemd-boot itself.
    boot.loader.systemd-boot.enable = lib.mkForce false;
    boot.loader.efi.canTouchEfiVariables = true;

    boot.lanzaboote = {
      enable = true;
      pkiBundle = "/var/lib/sbctl";
      autoGenerateKeys.enable = true;
      autoEnrollKeys = {
        enable = true;
        # Windows' boot manager and the option ROMs of GPUs and NICs are signed by Microsoft. Without them the
        # firmware refuses those.
        includeMicrosoftKeys = true;
      };
    };

    # `sbctl status` shows if Secure Boot is on and the keys enrolled.
    environment.systemPackages = [ pkgs.sbctl ];
  };
}
