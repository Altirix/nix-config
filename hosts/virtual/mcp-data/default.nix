{ nodes, ... }:

{
  # MCP servers for agents, each on its own port: the ones holding tokens, keys or data, and the low-risk ones. Those
  # taking untrusted web input are on mcp-web (modules/services/mcp/README.md, Where servers run). Presets are in
  # modules/services/mcp/servers/, enable them here. Who reaches which port is the router's call: agents on every
  # port, the edge only on the public ones (mcp.peacocks.me).
  # More memory graphs, each its own file and server at mcp.peacocks.me/memory/<ns>/mcp (servers/memory.nix). The
  # default graph stays at /memory/mcp. Each is in the default graph's profile.
  # homelab.mcp.memory.namespaces.boards = { port = 8120; public = true; };

  # Switchboard's relay for the mcp-sandbox VM's gateway: mcp-sandbox has no egress, so its sessions' branches reach GitHub from here,
  # through the gate, each project with a deploy key the relay made (modules/services/switchboard).
  homelab.switchboard.relay = {
    enable = true;
    gateway = "mcp-sandbox";
    secretsFile = ../../../secrets/switchboard-mcp-sandbox.yaml;
    # The agent VM's repos, with deploy keys of their own.
    others.agent-1.secretsFile = ../../../secrets/switchboard-agent-1.yaml;
  };

  # `profile`: the edge's profile that opens the server (hosts/edge/ionos-de/services.nix, mcpAuth).
  homelab.mcp.servers = {
    # It reads the NixOS wiki, which anyone can edit: with the web's tools, not the private ones.
    nixos = { enable = true; public = true; profile = "web"; };
    time = { enable = true; public = true; profile = "docs"; };
    memory = { enable = true; public = true; profile = "docs"; };
    paperless = { enable = true; public = true; profile = "docs"; };
    fdfdb = { enable = true; public = true; profile = "hw"; };
    # Parts: JLCPCB/LCSC (no key) and DigiKey. DigiKey's client credentials go in secrets.yaml first
    # (modules/services/mcp/README.md, Parts), the host doesn't build with it on and them missing.
    jlcpcb = { enable = true; public = true; profile = "hw"; };
    digikey = { enable = false; public = true; profile = "hw"; };
    # The router's config, read-only: a copy of its export without secrets (modules/networking/router/README.md).
    router = { enable = true; public = true; profile = "lab"; };
  };

  # The paperless server reads its API port (modules/services/mcp/servers/paperless.nix).
  homelab.dials.paperless = [ nodes.paperless.config.homelab.paperless.apiPort ];

  # KiCad moved to mcp-sandbox's Switchboard (hosts/virtual/mcp-sandbox). The relay below pushes its sessions' branches.
  homelab.vm = {
    cpus = 4;
    memory = "8GiB";
  };

  system.stateVersion = "26.05";
}
