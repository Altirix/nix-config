{ config, inputs, lib, ... }:

# Balance, bill splitting without accounts (Altirix/balance): its packages and its module, services.balance, come
# from Altirix/nix-packages. Published (homelab.publish) for a front door, which holds the name and the certificate.
# Caddy here is only the file server behind it: the web app with its headers and cache rules, /v1 to the API, as
# Balance's own Caddyfile has them. No sign-in in front and none of its own, a group opens with its link. Setting it
# up, the router rule: README.md.
let
  cfg = config.homelab.balance;
in
{
  imports = [ inputs.nix-packages.nixosModules.balance ../web/publish.nix ../backup ../isolate ];

  options.homelab.balance = {
    enable = lib.mkEnableOption "Balance";
    url = lib.mkOption {
      type = lib.types.str;
      description = ''
        Address where people reach Balance, e.g. https://balance.example.com, with no trailing slash. Caddy answers
        for this name. The join links that `balance-admin groups create` prints start with it.
      '';
    };
    # The API limits each client by the address in X-Forwarded-For.
    trustedProxies = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = config.homelab.publish.proxies;
      description = "Addresses of the front door. Only their X-Forwarded-For header counts.";
    };
    # `operator` as default: the site has no sign-in to keep strangers from filling it.
    groupCreation = lib.mkOption {
      type = lib.types.enum [ "operator" "open" ];
      default = "operator";
      description = ''
        Who can make groups. `operator`: only `balance-admin groups create` on the host. `open`: each person who
        reaches the site.
      '';
    };
    sso = {
      enable = lib.mkEnableOption "accounts, with sign-in through the lab's Kanidm (homelab.sso.server.apps.balance)";
      issuer = lib.mkOption {
        type = lib.types.str;
        description = "Kanidm's issuer for the client: https://<sso domain>/oauth2/openid/balance.";
      };
      secretsFile = lib.mkOption {
        type = lib.types.path;
        description = "sops file with the client secret under `balance`, shared with the Kanidm host.";
      };
    };
    scan = {
      enable = lib.mkEnableOption ''
        the server receipt scan with the Claude API. The photos leave the lab. The key is `balance-anthropic-api-key`
        in the host's secrets.yaml, from the `Balance` workspace of the Claude Console
      '';
      model = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "The model. null: Balance's default.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    services.balance = {
      enable = true;
      domain = lib.removePrefix "https://" cfg.url;
      inherit (cfg) groupCreation trustedProxies;
      # The front door serves https, plain HTTP from it to here.
      https = false;
      # The front door, then Caddy: the API takes the client's address from the second entry from the right.
      trustedProxyHops = 2;
      scan = lib.mkIf cfg.scan.enable {
        provider = "anthropic";
        anthropic = {
          apiKeyFile = config.sops.secrets.balance-anthropic-api-key.path;
          inherit (cfg.scan) model;
        };
      };
    };

    services.balance.accounts = lib.mkIf cfg.sso.enable {
      enable = true;
      sso = {
        enable = true;
        inherit (cfg.sso) issuer;
        clientSecretFile = config.sops.secrets.balance-sso-secret.path;
        name = "Kanidm";
      };
    };
    sops.secrets.balance-sso-secret = lib.mkIf cfg.sso.enable {
      sopsFile = cfg.sso.secretsFile;
      key = "balance";
    };

    sops.secrets.balance-anthropic-api-key = lib.mkIf cfg.scan.enable { };

    homelab.isolate.balance = {
      users = [ config.services.balance.user "${config.services.balance.user}-migrate" ];
      api = "balance-api";
      inherit (config.services.balance.listen) port;
      units = [ "balance-worker" "balance-migrate" "balance-backup-migrate" ];
      memory = "1G";
    };
    # The keys of the scan and the sign-in are for the API. nix-packages' module gives them to all three.
    systemd.services = lib.genAttrs [ "balance-worker" "balance-migrate" ] (_: {
      serviceConfig.LoadCredential = lib.mkForce [ ];
    });

    homelab.publish = {
      upstream.port = 80;
      # A receipt scan's photos, the largest body Caddy takes (on that route, 3 MB on the rest of /v1).
      maxBodySize = "21m";
    };

    # The database, dumped first, then the attachment files (receipt photos): a row without its file shows as not
    # found in the app.
    homelab.backup = {
      postgresql = [ config.services.balance.database.name ];
      paths = [ config.services.balance.storage.path ];
    };

    # Only on the labs bridge, the router lets the front door in.
    networking.firewall.allowedTCPPorts = [ 80 ];
  };
}
