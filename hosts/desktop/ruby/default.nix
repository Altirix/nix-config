# The laptop (Ryzen 5 4600H, 16 GB): NixOS on one NVMe, Windows on the other, see modules/desktop/README.md. Its
# integrated Radeon uses amdgpu, which needs nothing here.
{
  homelab.desktop.laptop.enable = true;

  homelab.desktop.dualBoot.enable = true;
  # Filled in after Windows is installed (modules/desktop/README.md, Mount Windows and the Windows VM).
  homelab.desktop.dualBoot.windows.partitions = { };

  system.stateVersion = "26.11";
}
