# homelab-router (modules/networking/router) with the flake's own hosts, against a stand-in for the router's REST API
# (router.sh): it adds what is missing, adopts what is there, and leaves alone what nix-config does not name. Its ssh
# is a stand-in too, which answers with router-export.rsc as the router sends it: lines that end with CR LF.
{ self, pkgs }:
let
  ssh = pkgs.writeShellScriptBin "ssh" ''
    [[ $* == *"/export hide-sensitive" ]] || exit 1
    sed 's/$/\r/' ${./router-export.rsc}
  '';
in
pkgs.runCommand "router"
{
  nativeBuildInputs = [ (self.packages.x86_64-linux.homelab-router.override { openssh = ssh; }) pkgs.python3 pkgs.curl pkgs.jq ];
  fake = ./router-fake.py;
  fixture = ./router-fixture.json;
}
  (builtins.readFile ./router.sh)
