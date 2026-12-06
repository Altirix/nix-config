{ config, lib, ... }:

# Part-DB, electronic parts inventory, published (homelab.publish) for a front door with sign-in (parts.peacocks.me),
# then Part-DB's own login. Setting it up, the router rule: README.md.
let
  cfg = config.homelab.partdb;
in
{
  imports = [ ../web/publish.nix ../backup ];

  options.homelab.partdb = {
    enable = lib.mkEnableOption "Part-DB";
    # Where it's reached, for links in emails and URLs built without a request.
    url = lib.mkOption { type = lib.types.str; };
    # The front door's address: its X-Forwarded-* say https and the client's address (session cookies are Secure).
    trustedProxies = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = config.homelab.publish.proxies;
    };
  };

  config = lib.mkIf cfg.enable {
    services.part-db = {
      enable = true;
      enableNginx = true;
      enablePostgresql = true;
      virtualHost = "partdb";
      settings = {
        DEFAULT_URI = cfg.url;
        TRUSTED_PROXIES = lib.concatStringsSep "," cfg.trustedProxies;
      };
      # A worker stuck on a lock is killed instead of holding the pool forever.
      poolConfig."request_terminate_timeout" = "60s";
    };

    homelab.publish.upstream.port = 80;

    # Its data is the database: nixpkgs' package keeps attachments' directories in the store, nothing to add.
    homelab.backup.postgresql = [ "part-db" ];

    # Only on the labs bridge.
    networking.firewall.allowedTCPPorts = [ 80 ];
  };
}
