# The deployment page (modules/services/deploy-page), at deploy.peacocks.me through the edge. It holds a key to every host
# that it deploys, so nothing else runs here.
{
  system.stateVersion = "26.11";

  # It evaluates the flake and builds every VM's system.
  homelab.vm = {
    cpus = 4;
    memory = "8GiB";
    disk = "64GiB";
  };

  homelab.deployPage = {
    enable = true;
    url = "https://deploy.peacocks.me";
  };
}
