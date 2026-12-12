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
    url = lib.mkOption {
      type = lib.types.str;
      description = ''
        Address where people reach Part-DB. It uses this for links in emails and URLs built without a request.
      '';
    };
    # Session cookies are Secure, so Part-DB must know that the request came over https.
    trustedProxies = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = config.homelab.publish.proxies;
      description = ''
        Addresses of the front door. Part-DB trusts their X-Forwarded-* headers for https and for the address of the
        client.
      '';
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
