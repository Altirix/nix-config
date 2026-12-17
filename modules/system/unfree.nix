{ config, lib, ... }:

# Unfree packages by name. Every block that needs one adds its name here, never a predicate of its own (the policy
# check): allowUnfreePredicate takes one definition only, and the flake's lib.unfree lists these names so CI keeps
# them out of the public cache (.github/scripts/cache-push.sh). allowUnfree stays off (the policy check too).
let
  cfg = config.homelab.unfree;
in
{
  options.homelab.unfree.allow = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    description = ''
      Package names (`lib.getName`) this host may install although they are unfree. Empty sets no predicate, so a
      block may still set `nixpkgs.config.allowUnfreePredicate` itself.
    '';
    example = [ "nvidia-x11" "steam" ];
  };

  config = lib.mkIf (cfg.allow != [ ]) {
    nixpkgs.config.allowUnfreePredicate = pkg: lib.elem (lib.getName pkg) cfg.allow;
  };
}
