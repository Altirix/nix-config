# Vaultwarden (modules/services/vaultwarden), at vault.peacocks.me through the edge, public like Bitwarden's own server.
{
  system.stateVersion = "26.11";

  homelab.vaultwarden = {
    enable = true;
    url = "https://vault.peacocks.me";
  };
}
