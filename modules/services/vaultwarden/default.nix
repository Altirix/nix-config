{ config, lib, pkgs, ... }:

# Vaultwarden, the server for the Bitwarden apps, published (homelab.publish) for a front door. It has its own accounts
# and no Kanidm sign-in: passwords must open when Kanidm is down, and the apps can't pass a sign-in page in front.
# Setting it up, who gets in, what works offline: README.md.
let
  cfg = config.homelab.vaultwarden;
  dataDir = "/var/lib/vaultwarden";
  database = "${dataDir}/db.sqlite3";

  invite = pkgs.writeShellApplication {
    name = "vaultwarden-invite";
    runtimeInputs = [ pkgs.sqlite pkgs.util-linux ];
    runtimeEnv.DATABASE = database;
    text = builtins.readFile ./scripts/vaultwarden-invite.sh;
  };
in
{
  imports = [ ../web/publish.nix ../backup ];

  options.homelab.vaultwarden = {
    enable = lib.mkEnableOption "Vaultwarden";
    url = lib.mkOption {
      type = lib.types.str;
      example = "https://vault.example.com";
      description = "Address where the apps and the browser reach Vaultwarden, with no trailing slash. Passkeys are tied to it.";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 8000;
      description = "Port that Vaultwarden listens on, for the front door only.";
    };
    trustedProxies = lib.mkOption {
      type = lib.types.nonEmptyListOf lib.types.str;
      default = config.homelab.publish.proxies;
      defaultText = lib.literalExpression "config.homelab.publish.proxies";
      description = ''
        IPv4 addresses of the front door. Only they reach the port, and only their X-Real-IP header counts, for the
        login limit of each client.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    services.vaultwarden = {
      enable = true;
      config = {
        DOMAIN = cfg.url;
        ROCKET_ADDRESS = "0.0.0.0";
        ROCKET_PORT = cfg.port;
        # The front door reuses an idle connection for 30 seconds. Rocket's own 5 would close it under a request.
        ROCKET_KEEP_ALIVE = 75;
        IP_HEADER = "X-Real-IP";
        IP_HEADER_TRUSTED_PROXIES = lib.concatStringsSep "," cfg.trustedProxies;

        # An account needs an invitation, which only vaultwarden-invite on this host makes. No ADMIN_TOKEN: without one
        # there is no admin page.
        SIGNUPS_ALLOWED = false;
        INVITATIONS_ALLOWED = true;
        # No mail server here, so a hint could only show on the page, to anyone who types the address.
        PASSWORD_HINTS_ALLOWED = false;
        # A Send is a link for people without an account.
        SENDS_ALLOWED = false;
        # Else the server fetches the icon of every site in the vault from the internet.
        DISABLE_ICON_DOWNLOAD = true;
      };
    };

    environment.systemPackages = [ invite ];

    homelab.publish = {
      upstream.port = cfg.port;
      # An attachment, the largest that the apps send is 500 MB.
      maxBodySize = "525m";
    };

    # Its health page, asked on this host: the front door's own check can't get past its `allow` list.
    homelab.monitoring.probes = {
      enable = true;
      targets = [ "http://127.0.0.1:${toString cfg.port}/alive" ];
    };

    # The attachments and the key that signs sessions are files next to the database.
    homelab.backup = {
      paths = [ dataDir ];
      exclude = [ "${dataDir}/tmp" ];
      sqlite = [ database ];
    };

    # Not every machine that the router lets reach labs, for the login limit's sake too.
    networking.nftables.enable = true;
    networking.firewall.extraInputRules = ''
      ip saddr { ${lib.concatStringsSep ", " cfg.trustedProxies} } tcp dport ${toString cfg.port} accept
    '';
  };
}
