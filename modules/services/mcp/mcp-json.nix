# The repo's .mcp.json, for agents working on it (Claude Code): every MCP endpoint of the edge's mcp site, from
# the hosts in its `from` and its own `mcp`. `nix build .#mcp-json && install -m 644 result .mcp.json`, the lint check
# fails when the two differ.
{ lib, writeText, nodes }:
let
  site = (import ../web/sites.nix { inherit (nodes.ionos-de) config; inherit lib nodes; }).sites.mcp;
  base = "https://${lib.head site.domains}";

  # /kicad/palmremote/mcp -> kicad-palmremote. Claude Code's own memory takes the name `memory`, a server named that
  # in .mcp.json isn't loaded.
  name = path:
    let n = lib.replaceStrings [ "/" ] [ "-" ] (lib.removeSuffix "/mcp" (lib.removePrefix "/" path));
    in if n == "memory" then "lab-memory" else n;

  entry = path: "    \"${name path}\": { \"type\": \"http\", \"url\": \"${base}${path}\" }";
  byName = lib.sort (a: b: name a < name b) site.mcp;
in
writeText "mcp.json" (lib.concatLines [
  "{"
  "  \"mcpServers\": {"
  (lib.concatMapStringsSep ",\n" entry byName)
  "  }"
  "}"
])
