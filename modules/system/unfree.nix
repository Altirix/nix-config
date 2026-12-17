{ config, lib, ... }:

# Unfree packages by name, for hosts where more than one block needs some (the desktops: the NVIDIA driver and Steam).
# allowUnfreePredicate takes one definition only, so blocks add names here instead. allowUnfree stays off (the
# policy check).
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
