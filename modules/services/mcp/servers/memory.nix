# Knowledge graph memory, one graph shared by every client. Without an absolute MEMORY_FILE_PATH
# it writes next to its own code in the nix store. Every change rewrites the whole file in place,
# unlocked: concurrent writes can drop one, and a crash mid-write leaves a line that breaks every
# load. The graph is in /var/lib/mcp-memory, backed up with homelab.backup.
{ config, lib, pkgs, ... }:

{
  imports = [ ../../backup ];

  homelab.mcp.servers.memory = {
    command = lib.mkDefault (lib.getExe pkgs.mcp-server-memory);
    port = lib.mkDefault 8107;
    environment.MEMORY_FILE_PATH = lib.mkDefault "/var/lib/mcp-memory/memory.jsonl";
  };

  # The only state on the MCP VMs kept: KiCad's projects are clones agents push from (scratch is for trying
  # things), the rest are caches and catalogs fetched again.
  homelab.backup.paths = lib.mkIf config.homelab.mcp.servers.memory.enable [ "/var/lib/mcp-memory" ];
}
