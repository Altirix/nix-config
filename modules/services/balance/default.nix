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
  imports = [ inputs.nix-packages.nixosModules.balance ../web/publish.nix ../backup ];

  options.homelab.balance = {
    enable = lib.mkEnableOption "Balance";
    # Where people reach it, e.g. https://balance.example.com (no trailing slash): the name Caddy answers for and
    # the start of the join links `balance-admin groups create` prints.
    url = lib.mkOption { type = lib.types.str; };
    # The front door's addresses, the only ones whose X-Forwarded-For counts: the API limits each client by the
    # address in it.
    trustedProxies = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = config.homelab.publish.proxies;
    };
    # Who makes groups. `operator`: only `balance-admin groups create` on the host, the site has no sign-in to keep
    # strangers from filling it. `open`: anyone who reaches the site.
    groupCreation = lib.mkOption {
      type = lib.types.enum [ "operator" "open" ];
      default = "operator";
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
    };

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
