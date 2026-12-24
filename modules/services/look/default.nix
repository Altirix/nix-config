{ config, lib, homelabPackages, ... }:

# The pixel look of the lab's web pages (README.md): Altirix/nix-packages' pixel-theme, served at /look/ on the sites
# that use it. nginx picks a random background and crab.
let
  cfg = config.homelab.look;
in
{
  options.homelab.look = {
    package = lib.mkOption {
      type = lib.types.package;
      default = homelabPackages.pixel-theme;
      defaultText = lib.literalExpression "homelabPackages.pixel-theme";
      description = "The theme: its files in share/pixel-theme, its nginx configuration in nginx/.";
    };
    sites = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "home" ];
      description = ''
        nginx virtual hosts that serve the theme at `/look/`, a site of `homelab.web.sites` by its name. Anyone who
        reaches the site gets these files, also on a site with `sso`.
      '';
    };
  };

  config = lib.mkIf (cfg.sites != [ ]) {
    services.nginx = {
      commonHttpConfig = "include ${cfg.package}/nginx/http.conf;\n";
      virtualHosts = lib.genAttrs cfg.sites (_: {
        extraConfig = "include ${cfg.package}/nginx/server.conf;\n";
      });
    };
  };
}
