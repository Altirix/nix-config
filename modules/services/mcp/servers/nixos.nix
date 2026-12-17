{ lib, pkgs, ... }:

# Searches NixOS/home-manager/darwin options, nixpkgs packages and versions, noogle and nix.dev.
{
  homelab.mcp.servers.nixos = {
    command = lib.mkDefault (lib.getExe pkgs.mcp-nixos);
    port = lib.mkDefault 8102;
    # Quick calls: the front door gives up on one after 2 minutes.
    timeout = lib.mkDefault "2m";
    # The FastMCP banner also checks PyPI for updates on start.
    environment.FASTMCP_SHOW_SERVER_BANNER = lib.mkDefault "false";
  };
}
