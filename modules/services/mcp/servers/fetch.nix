{ lib, pkgs, ... }:

# Fetches a URL and returns it as markdown, honouring robots.txt.
# From 2.x it refuses private, loopback and link-local addresses unless started with --allow-private-ips. Left
# refused: it is for the open web, and the router decides what else the VM reaches.
{
  homelab.mcp.servers.fetch = {
    command = lib.mkDefault (lib.getExe pkgs.mcp-server-fetch);
    port = lib.mkDefault 8105;
    # Quick calls: the front door gives up on one after 2 minutes.
    timeout = lib.mkDefault "2m";
    # readabilipy strips nav and footers with Readability.js when node is on PATH.
    path = lib.mkDefault [ pkgs.nodejs ];
  };
}
