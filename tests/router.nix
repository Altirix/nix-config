# homelab-router (modules/networking/router) with the flake's own hosts, against a stand-in for the router's REST API
# (router.sh): it adds what is missing, adopts what is there, and leaves alone what nix-config does not name.
{ self, pkgs }:
pkgs.runCommand "router"
{
  nativeBuildInputs = [ self.packages.x86_64-linux.homelab-router pkgs.python3 pkgs.curl pkgs.jq ];
  fake = ./router-fake.py;
  fixture = ./router-fixture.json;
}
  (builtins.readFile ./router.sh)
