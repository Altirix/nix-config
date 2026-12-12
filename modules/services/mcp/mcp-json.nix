# The repo's .mcp.json, for agents working on it (Claude Code): every MCP endpoint the edge's mcp site publishes, from
# the hosts in its `from`. `nix build .#mcp-json && install -m 644 result .mcp.json`, the lint check fails when the two differ.
{ lib, writeText, nodes }:
let
  site = nodes.ionos-de.config.homelab.web.sites.mcp;
  base = "https://${lib.head site.domains}";

  # /kicad/palmremote/mcp -> kicad-palmremote. Claude Code's own memory takes the name `memory`, a server named that
  # in .mcp.json isn't loaded.
  name = path:
    let n = lib.replaceStrings [ "/" ] [ "-" ] (lib.removeSuffix "/mcp" (lib.removePrefix "/" path));
    in if n == "memory" then "lab-memory" else n;

  paths = lib.concatMap
    (host: lib.attrNames (lib.filterAttrs (_: l: l.mcp) nodes.${host}.config.homelab.publish.locations))
    site.from;

  entry = path: "    \"${name path}\": { \"type\": \"http\", \"url\": \"${base}${path}\" }";
  byName = lib.sort (a: b: name a < name b) paths;
in
writeText "mcp.json" (lib.concatLines [
  "{"
  "  \"mcpServers\": {"
  (lib.concatMapStringsSep ",\n" entry byName)
  "  }"
  "}"
])
