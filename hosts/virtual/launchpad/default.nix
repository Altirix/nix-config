# The deployment page (modules/services/launchpad), at launchpad.peacocks.me through the edge. It holds a key to every host
# that it deploys, so nothing else runs here.
{
  system.stateVersion = "26.11";

  # It evaluates the flake and builds every VM's system.
  homelab.vm = {
    cpus = 4;
    memory = "8GiB";
    disk = "64GiB";
  };

  homelab.launchpad = {
    enable = true;
    url = "https://launchpad.peacocks.me";
  };
}
