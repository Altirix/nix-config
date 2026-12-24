# The dashboard of the ContextHole trap (modules/services/contexthole). It waits for the trap's address, which never
# goes in this repo.
{ nodes, ... }:
{
  system.stateVersion = "26.11";

  homelab.contexthole = {
    enable = true;
    # Its alerts go to the phone from there.
    statusReader = nodes.monitoring.config.homelab.labs.address;
  };
}
