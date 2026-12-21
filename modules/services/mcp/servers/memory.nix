# Knowledge graph memory. Without an absolute MEMORY_FILE_PATH it writes next to its own code in the nix store.
# Every change rewrites the whole file in place, unlocked: concurrent writes can drop one, and a crash mid-write
# leaves a line that breaks every load. The graphs are in /var/lib/mcp-memory, backed up with homelab.backup.
#
# `memory` is the default graph, memory.jsonl at /memory/mcp. Each of `namespaces` is a graph of its own: its own
# server (memory-<ns>), port and file (<ns>.jsonl), at /memory/<ns>/mcp. One graph for each line of work keeps
# agents from writing over each other's, and a broken file breaks only its own graph. They all run as mcp-memory,
# which owns the directory.
{ config, lib, pkgs, ... }:

let
  cfg = config.homelab.mcp.memory;
  inherit (lib) mkOption types;
  dir = "/var/lib/mcp-memory";
in
{
  imports = [ ../../backup ];

  options.homelab.mcp.memory.namespaces = mkOption {
    type = types.attrsOf (types.submodule {
      options = {
        port = mkOption {
          type = types.port;
          description = "TCP port of the namespace's server.";
        };
        public = mkOption {
          type = types.bool;
          default = false;
          description = "Publish it at /memory/<ns>/mcp for the front door, as `public` does for a server.";
        };
      };
    });
    default = { };
    example = { boards = { port = 8120; public = true; }; };
    description = ''
      Memory graphs besides the default one, by name. Each runs as the server memory-<ns> with the file
      ${dir}/<ns>.jsonl.
    '';
  };

  config = {
    homelab.mcp.servers = {
      memory = {
        command = lib.mkDefault (lib.getExe pkgs.mcp-server-memory);
        port = lib.mkDefault 8107;
        environment.MEMORY_FILE_PATH = lib.mkDefault "${dir}/memory.jsonl";
      };
    } // lib.mapAttrs'
      (ns: n: lib.nameValuePair "memory-${ns}" {
        enable = true;
        command = lib.mkDefault (lib.getExe pkgs.mcp-server-memory);
        inherit (n) port public;
        # In the default graph's profile.
        inherit (config.homelab.mcp.servers.memory) profile;
        publishAt = "/memory/${ns}/mcp";
        # The default graph's user and directory, so the backup and the owner stay one.
        user = "mcp-memory";
        environment.MEMORY_FILE_PATH = "${dir}/${ns}.jsonl";
      })
      cfg.namespaces;

    # The only state on the MCP VMs kept: KiCad's projects are clones agents push from (scratch is for trying
    # things), the rest are caches and catalogs fetched again.
    homelab.backup.paths = lib.mkIf (config.homelab.mcp.servers.memory.enable || cfg.namespaces != { }) [ dir ];
  };
}
