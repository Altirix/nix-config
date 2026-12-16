# The main PC (RTX 3080, 64 GB): NixOS on one NVMe, Windows on the other, see modules/desktop/README.md.
{ lib, ... }:
{
  # RTX 3080 (Ampere), so the open kernel modules.
  homelab.hardware.nvidia.enable = true;

  homelab.desktop.dualBoot.enable = true;
  # Filled in after Windows is installed (modules/desktop/README.md, Mount Windows and the Windows VM).
  homelab.desktop.dualBoot.windows.partitions = { };

  # The login password, from secrets.yaml once it exists (modules/desktop/README.md, Install).
  homelab.desktop.passwordSecret = lib.mkIf (builtins.pathExists ./secrets.yaml) "user-password";

  system.stateVersion = "26.11";
}
