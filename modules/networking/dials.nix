{ lib, ... }:

# What a VM opens on other labs hosts. A service that needs it says so here, and `homelab-router apply` makes the rule on
# the router from it (router/desired.nix). Labs drops all other traffic between VMs.
{
  options.homelab.dials = lib.mkOption {
    type = lib.types.attrsOf (lib.types.listOf lib.types.port);
    default = { };
    example = { mcp-sandbox = [ 8401 ]; };
    description = "TCP ports that this host opens on other hosts of the flake, by host name. Both need a labs address.";
  };
}
