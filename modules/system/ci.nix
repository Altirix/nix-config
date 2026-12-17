{ lib, ... }:

# What CI does with a host (.github/workflows/release.yml).
{
  options.homelab.ci.build = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = ''
      Build the host's system in CI, push it to the lab's cache and show what a pull request changes in it. Off for a
      host whose build needs a file CI can't fetch.
    '';
  };
}
