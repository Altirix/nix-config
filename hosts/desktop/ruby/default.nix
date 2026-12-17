# The laptop (Ryzen 5 4600H, 16 GB): NixOS only, see modules/desktop/README.md. Too slow for the games that need
# Windows' anti-cheat, so no dual boot. Its integrated Radeon uses amdgpu, which needs nothing here.
{
  homelab.desktop.laptop.enable = true;

  system.stateVersion = "26.11";
}
