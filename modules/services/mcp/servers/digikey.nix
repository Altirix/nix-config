{ config, lib, pkgs, homelabPackages, ... }:

# DigiKey's Product Information v4 API (nix-packages mcp/digikey-mcp.nix): search, details, quantity pricing, substitutes and
# media, in `site`'s currency. Only reads: the app's client credentials (2-legged OAuth) reach no orders or account.
# Make an app at developer.digikey.com (Production, Product Information v4) and put its Client ID and Secret in the
# host's sops file as digikey-client-id and digikey-client-secret; the host doesn't build without them.
let
  cfg = config.homelab.mcp.digikey;
  enable = config.homelab.mcp.servers.digikey.enable;
in
{
  options.homelab.mcp.digikey = {
    site = lib.mkOption {
      type = lib.types.str;
      default = "UK";
      description = "The DigiKey site that prices and stock come from.";
    };
    currency = lib.mkOption {
      type = lib.types.str;
      default = "GBP";
      description = "The currency of the prices.";
    };
  };

  config = {
    homelab.mcp.servers.digikey = {
      command = lib.mkDefault (lib.getExe homelabPackages.digikey-mcp);
      port = lib.mkDefault 8117;
      environment = {
        DIGIKEY_LOCALE_SITE = cfg.site;
        DIGIKEY_LOCALE_CURRENCY = cfg.currency;
      };
      environmentFile = lib.mkIf enable (lib.mkDefault config.sops.templates."mcp-digikey.env".path);
    };

    sops = lib.mkIf enable {
      secrets."digikey-client-id" = { };
      secrets."digikey-client-secret" = { };

      templates."mcp-digikey.env" = {
        content = ''
          DIGIKEY_CLIENT_ID=${config.sops.placeholder."digikey-client-id"}
          DIGIKEY_CLIENT_SECRET=${config.sops.placeholder."digikey-client-secret"}
        '';
        restartUnits = [ "mcp-digikey.service" ];
      };
    };
  };
}
