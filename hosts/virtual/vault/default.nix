# Vaultwarden (modules/services/vaultwarden), at vault.peacocks.me through the edge, public like Bitwarden's own server.
{
  system.stateVersion = "26.11";

  # Passwords are needed most when something else is down.
  homelab.vm.oomPriority = -300;

  homelab.vaultwarden = {
    enable = true;
    url = "https://vault.peacocks.me";
  };
}
