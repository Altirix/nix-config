# The second PC (RTX 4060, 32 GB): NixOS on one NVMe, Windows on the other, see modules/desktop/README.md.
{
  # RTX 4060 (Ada), so the open kernel modules.
  homelab.hardware.nvidia.enable = true;

  homelab.desktop.dualBoot.enable = true;
  # Filled in after Windows is installed (modules/desktop/README.md, Mount Windows and the Windows VM).
  homelab.desktop.dualBoot.windows.partitions = { };

  system.stateVersion = "26.11";
}
