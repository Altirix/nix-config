# The share for what the firmware VMs generate: drive images, save points, long logs (modules/services/agent-share).
{ nodes, ... }:

{
  system.stateVersion = "26.11";

  homelab.vm = {
    cpus = 2;
    memory = "4GiB";
    # More than the limits below together: files arrive before old ones go.
    disk = "250GiB";
  };

  homelab.agentShare.server = {
    enable = true;
    projects.ig5236 = {
      inherit (nodes.fw-ig5236.config.homelab.labs) address;
      limit = "150G";
    };
  };
}
