# T3 Code and the coding agents (modules/services/code), at code.peacocks.me through the edge and on the LAN. The
# agents delegate to Bifrost on llm with this host's gateway key (modules/system/agents).
{ nodes, ... }:

{
  system.stateVersion = "26.11";

  # Several agents at once, each in its own worktree, with their builds, tests and language servers.
  homelab.vm = {
    cpus = 8;
    memory = "16GiB";
    disk = "64GiB";
  };

  homelab.code.enable = true;

  homelab.agents = {
    enable = true;
    user = "code";
  };
  homelab.dials.llm = [ nodes.llm.config.homelab.bifrost.port ];
}
