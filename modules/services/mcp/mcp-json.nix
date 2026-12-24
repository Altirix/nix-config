# The repo's .mcp.json, for agents working on it (Claude Code): each combined profile endpoint of the edge's mcp site,
# /<profile>/mcp, which holds all the profile's servers. One sign-in, or one scope key, for each.
# `nix build .#mcp-json && install -m 644 result .mcp.json`, the lint check fails when the two differ.
{ lib, writeText, nodes }:
let
  site = (import ../web/sites.nix { inherit (nodes.ionos-de) config; inherit lib nodes; }).sites.mcp;
  base = "https://${lib.head site.domains}";

  profiles = lib.attrNames (lib.filterAttrs (_: p: p.combined) site.mcpAuth.profiles);

  entry = profile: "    \"${profile}\": { \"type\": \"http\", \"url\": \"${base}/${profile}/mcp\" }";
in
writeText "mcp.json" (lib.concatLines [
  "{"
  "  \"mcpServers\": {"
  (lib.concatMapStringsSep ",\n" entry (lib.sort (a: b: a < b) profiles))
  "  }"
  "}"
])
