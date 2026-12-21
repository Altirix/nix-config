# The secret that the edge sends the hub's check with a verified user (Switchboard 0.8, its docs/gateway.md 10.4):
# one file, shared by the hub (default.nix) and the edge (modules/services/web, mcpAuth.hub.host). The key is
# `switchboard-identity`.
{
  sopsFile = ../../../secrets/switchboard-identity.yaml;
}
