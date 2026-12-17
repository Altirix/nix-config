{
  # MCP servers for agents, each on its own port: the ones holding tokens, keys or data, and the low-risk ones. Those
  # taking untrusted web input are on mcp-web (modules/services/mcp/README.md, Where servers run). Presets are in
  # modules/services/mcp/servers/, enable them here. Who reaches which port is the router's call: agents on every
  # port, the edge only on the public ones (mcp.peacocks.me).
  # More memory graphs, each its own file and server at mcp.peacocks.me/memory/<ns>/mcp (servers/memory.nix). The
  # default graph stays at /memory/mcp. Add one to the edge's `docs` profile by its prefix (it has /memory/*).
  # homelab.mcp.memory.namespaces.boards = { port = 8120; public = true; };

  # Switchboard's relay for the rea VM's gateway: rea has no egress, so its sessions' branches reach GitHub from here,
  # through the gate, each project with a deploy key the relay made (modules/services/switchboard).
  homelab.switchboard.relay = {
    enable = true;
    gateway = "rea";
    secretsFile = ../../../secrets/switchboard-rea.yaml;
  };

  homelab.mcp.servers = {
    nixos = { enable = true; public = true; };
    context7 = { enable = true; public = true; };
    time = { enable = true; public = true; };
    memory = { enable = true; public = true; };
    fdfdb = { enable = true; public = true; };
    paperless = { enable = true; public = true; };
    # Parts: JLCPCB/LCSC (no key) and DigiKey. DigiKey's client credentials go in secrets.yaml first
    # (modules/services/mcp/README.md, Parts), the host doesn't build with it on and them missing.
    jlcpcb = { enable = true; public = true; };
    digikey = { enable = false; public = true; };
    # The router's config, read-only: a copy of its export (modules/networking/router/README.md).
    router = { enable = true; public = true; };
  };

  # A KiCad MCP server per project (modules/services/mcp/servers/kicad.nix), at mcp.peacocks.me/kicad/<project>/mcp.
  # One per line of work: agents on different projects never share a server or files. Each starts on its repo's main
  # (something committed first); agents fetch, pull and push themselves, through sockets that hold the project's
  # deploy key away from them (README.md, KiCad).
  # Five KiCad servers, each with its own headless KiCad (a few hundred MB with a board open) and kicad-cli for checks
  # and exports, beside the rest (Incus' default is 1/1GiB).
  homelab.vm = {
    cpus = 4;
    memory = "8GiB";
  };

  # Routing too: differential pairs and length tuning for the boards' display lanes, and KiCadRoutingTools.
  homelab.mcp.kicad.mode = "experimental";
  homelab.mcp.kicad.projects = {
    palmremote = { port = 9200; url = "git@github.com:Altirix/A1990-A2141-PalmRemote.git"; };
    polaris11 = { port = 9201; url = "git@github.com:Altirix/Polaris11.git"; };
    navi14 = { port = 9202; url = "git@github.com:Altirix/Navi14.git"; };
    ewastepod = { port = 9204; url = "git@github.com:Altirix/BADAPPLE-EwastePod.git"; };
    # Shared by any agent for trying things: a source of its own on the VM, main pushable.
    scratch = { port = 9203; protect = [ ]; };
  };

  system.stateVersion = "26.05";
}
