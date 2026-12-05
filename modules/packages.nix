{ inputs, pkgs, ... }:

# The packages built in Altirix/nix-packages (KiCad master, REA and Ghidra, MCP servers, agentgateway), as the module
# argument `homelabPackages`. That repo's CI builds them against its own nixpkgs and pushes them to the attic cache, so
# they're used as built there, not rebuilt against this repo's nixpkgs. Tests that import a module on its own set
# `_module.args.homelabPackages` themselves.
{
  _module.args.homelabPackages = inputs.nix-packages.packages.${pkgs.stdenv.hostPlatform.system};
}
