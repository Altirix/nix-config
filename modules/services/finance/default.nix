{ config, inputs, lib, ... }:

# Finance, one person's investments over time (Altirix/finance): its packages and its module, services.finance, come from
# Altirix/nix-packages. Published for a front door as Balance is, and on the same VM: Caddy tells the two apart by name.
# Unlike Balance it is private, so its site has Kanidm sign-in in front of the app's own password. Setting it up:
# README.md.
let
  cfg = config.homelab.finance;
in
{
  imports = [ inputs.nix-packages.nixosModules.finance ../web/publish.nix ../backup ];

  options.homelab.finance = {
    enable = lib.mkEnableOption "Finance";
    url = lib.mkOption {
      type = lib.types.str;
      description = "Address where the browser opens Finance, e.g. https://finance.example.com, with no trailing slash.";
    };
    trustedProxies = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = config.homelab.publish.proxies;
      description = "Addresses of the front door. Only their X-Forwarded-For header counts.";
    };
    prices.enable = lib.mkEnableOption ''
      daily prices from EODHD for accounts kept from files. The key is `finance-eodhd-key` in the host's secrets.yaml
    '';
  };

  config = lib.mkIf cfg.enable {
    services.finance = {
      enable = true;
      domain = lib.removePrefix "https://" cfg.url;
      inherit (cfg) trustedProxies;
      # The front door serves https, plain HTTP from it to here.
      https = false;
      credentialsKeyFile = config.sops.secrets.finance-credentials-key.path;
      eodhdKeyFile = lib.mkIf cfg.prices.enable config.sops.secrets.finance-eodhd-key.path;
    };

    # Encrypts the provider keys in the database. Never in a backup: README.md.
    sops.secrets.finance-credentials-key = { };
    sops.secrets.finance-eodhd-key = lib.mkIf cfg.prices.enable { };

    homelab.publish = {
      upstream.port = 80;
      # An import's files, the largest body the API takes. Balance's is larger, on a host with both.
      maxBodySize = lib.mkDefault "6m";
    };

    homelab.backup.postgresql = [ "finance" ];

    # Only on the labs bridge, the router lets the front door in.
    networking.firewall.allowedTCPPorts = [ 80 ];
  };
}
