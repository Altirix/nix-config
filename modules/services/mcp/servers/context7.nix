{ config, lib, pkgs, ... }:

# Library docs from context7.com. Its own stateless HTTP transport listens on every address, so no
# mcp-proxy and no /sse. An API key (higher rate limits) is sent per client as a header, not set here.
let
  cfg = config.homelab.mcp.servers.context7;
in
{
  homelab.mcp.servers.context7 = {
    command = lib.mkDefault (lib.getExe pkgs.context7-mcp);
    args = lib.mkDefault [ "--transport" "http" "--port" (toString cfg.port) ];
    transport = lib.mkDefault "http";
    port = lib.mkDefault 8104;
    # Quick calls: the front door gives up on one after 2 minutes.
    timeout = lib.mkDefault "2m";
    # From 4.x its HTTP transport answers 401 to a client without a key or a sign-in at context7.com. Who gets in is
    # the front door's call (its tokens), so clients without a key pass as before.
    environment.MCP_AUTH_ENFORCEMENT = lib.mkDefault "observe";
  };
}
