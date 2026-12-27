{ config, inputs, lib, ... }:

# Finance, one person's investments over time (Altirix/finance): its packages and its module, services.finance, come from
# Altirix/nix-packages. Published for a front door as Balance is, and on the same VM: Caddy tells the two apart by name, and
# ../isolate keeps them apart.
# People sign in with the lab's Kanidm, in the app itself. Setting it up: README.md.
let
  cfg = config.homelab.finance;
in
{
  imports = [ inputs.nix-packages.nixosModules.finance ../web/publish.nix ../backup ../isolate ];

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
    sso = {
      domain = lib.mkOption {
        type = lib.types.str;
        description = "Kanidm's domain, e.g. auth.example.com. The client there is homelab.sso.server.apps.finance.";
      };
      groups = lib.mkOption {
        type = lib.types.nonEmptyListOf lib.types.str;
        default = [ "finance_users" ];
        description = "Kanidm groups that may sign in. All of them see the same data.";
      };
      secretsFile = lib.mkOption {
        type = lib.types.path;
        description = "sops file with the client secret under `finance`, shared with the Kanidm host.";
      };
    };
    prices.enable = lib.mkEnableOption ''
      prices from EODHD, for the benchmark and for accounts kept from files. The key is `finance-eodhd-key` in the host's secrets.yaml
    '';
  };

  config = lib.mkIf cfg.enable {
    services.finance = {
      enable = true;
      domain = lib.removePrefix "https://" cfg.url;
      inherit (cfg) trustedProxies;
      # The front door serves https, plain HTTP from it to here.
      https = false;
      sso = {
        issuer = "https://${cfg.sso.domain}/oauth2/openid/finance";
        clientSecretFile = config.sops.secrets.finance-sso-secret.path;
        name = "Kanidm";
        # As Kanidm's `groups` claim names them.
        allowedGroups = map (group: "${group}@${cfg.sso.domain}") cfg.sso.groups;
      };
      credentialsKeyFile = config.sops.secrets.finance-credentials-key.path;
      eodhdKeyFile = lib.mkIf cfg.prices.enable config.sops.secrets.finance-eodhd-key.path;
    };

    sops.secrets.finance-sso-secret = {
      sopsFile = cfg.sso.secretsFile;
      key = "finance";
      # The API reads its secrets when it starts.
      restartUnits = [ "finance-api.service" ];
    };
    # Encrypts the provider keys in the database. Never in a backup: README.md.
    sops.secrets.finance-credentials-key.restartUnits = [ "finance-api.service" ];
    sops.secrets.finance-eodhd-key = lib.mkIf cfg.prices.enable { restartUnits = [ "finance-api.service" ]; };

    homelab.publish = {
      upstream.port = 80;
      # An import's files, the largest body the API takes. Balance's is larger, on a host with both.
      maxBodySize = lib.mkDefault "6m";
    };

    homelab.backup.postgresql = [ "finance" ];

    homelab.isolate.finance = {
      users = [ "finance" ];
      api = "finance-api";
      inherit (config.services.finance) port;
      units = [ "finance-backup" "finance-backup-release" ];
      memory = "768M";
    };

    # Only on the labs bridge, the router lets the front door in.
    networking.firewall.allowedTCPPorts = [ 80 ];
  };
}
