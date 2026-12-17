# homelab-router (modules/networking/router) with the flake's own hosts, against a stand-in for the router's REST API
# (router.sh): it adds what is missing, adopts what is there, and leaves alone what nix-config does not name. Its ssh
# is a stand-in too (router-ssh.sh), which answers with router-export.rsc.
{ self, pkgs }:
let
  ssh = pkgs.writeShellScriptBin "ssh" (builtins.readFile ./router-ssh.sh);
  tool = self.packages.x86_64-linux.homelab-router.override { openssh = ssh; };
in
pkgs.runCommand "router"
{
  nativeBuildInputs = [ tool pkgs.python3 pkgs.curl pkgs.jq pkgs.age pkgs.sops ];
  # The tool as it is after the host dls leaves nix-config.
  withoutDls = pkgs.lib.getExe (tool.override (old: { nodes = removeAttrs old.nodes [ "dls" ]; }));
  routerExport = ./router-export.rsc;
  fake = ./router-fake.py;
  fixture = ./router-fixture.json;
}
  (builtins.readFile ./router.sh)
