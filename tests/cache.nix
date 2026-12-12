{ lib, pkgs, ... }:

# modules/services/cache as ionos-de runs it, without the site in front: the signing key is made once and kept,
# a scoped token pushes, a public cache serves anyone, a pull-only token can't push.
let
  # Not on cache.nixos.org, so attic doesn't skip it as upstream's.
  payload = pkgs.writeText "cache-test-payload" "pushed by the cache test";
  hash = lib.head (lib.splitString "-" (lib.removePrefix "/nix/store/" "${payload}"));
in
{
  name = "cache";

  nodes.machine = {
    imports = [ ../modules/services/cache ];

    homelab.cache = {
      enable = true;
      domain = "cache.test";
    };
    # Reached directly here, not as the site's name.
    services.atticd.settings = {
      api-endpoint = lib.mkForce "http://127.0.0.1:8080/";
      allowed-hosts = lib.mkForce [ ];
    };

    environment.systemPackages = [ pkgs.attic-client pkgs.curl ];
    system.extraDependencies = [ payload ];
  };

  # The script reads these values, the rest is in cache.py.
  testScript = ''
    payload = "${payload}"
    hash = "${hash}"
  '' + builtins.readFile ./cache.py;
}
