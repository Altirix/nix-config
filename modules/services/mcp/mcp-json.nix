# The repo's .mcp.json and .mcp.web.json, for agents (Claude Code): each combined profile endpoint of the edge's mcp
# site, /<profile>/mcp, which holds all the profile's servers. One sign-in, or one scope key, for each. The profiles
# that read the web are in a file of their own, so a session has either them or the private ones (README.md, Two
# configs). The lint check fails when a file differs from what this makes.
{ lib, linkFarm, writeText, nodes }:
let
  site = (import ../web/sites.nix { inherit (nodes.ionos-de) config; inherit lib nodes; }).sites.mcp;
  base = "https://${lib.head site.domains}";

  profilesOf = web: lib.attrNames (lib.filterAttrs (_: p: p.combined && p.web == web) site.mcpAuth.profiles);

  entry = profile: "    \"${profile}\": { \"type\": \"http\", \"url\": \"${base}/${profile}/mcp\" }";

  file = name: profiles: writeText name (lib.concatLines [
    "{"
    "  \"mcpServers\": {"
    (lib.concatMapStringsSep ",\n" entry (lib.sort (a: b: a < b) profiles))
    "  }"
    "}"
  ]);
in
linkFarm "mcp-json" {
  ".mcp.json" = file "mcp.json" (profilesOf false);
  ".mcp.web.json" = file "mcp.web.json" (profilesOf true);
}
