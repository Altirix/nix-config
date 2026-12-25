# Vaultwarden (modules/services/vaultwarden), at vault.peacocks.me through the edge, for the owner's devices only.
{
  system.stateVersion = "26.11";

  homelab.vaultwarden = {
    enable = true;
    url = "https://vault.peacocks.me";
  };
}
