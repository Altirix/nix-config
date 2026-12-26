{ config, lib, pkgs, ... }:

# Immich, photos and videos from people's phones, published (homelab.publish) for a front door. The app and the web page
# sign people in with the lab's Kanidm, so the site has no sign-in at the front door: the phone app could not pass one.
# The originals are on a mount of their own, a storage server's share. Setting it up: README.md.
let
  cfg = config.homelab.immich;
  immich = config.services.immich;

  mediaReady = pkgs.writeShellApplication {
    name = "immich-media-ready";
    runtimeInputs = [ pkgs.coreutils pkgs.util-linux ];
    text = builtins.readFile ./scripts/media-ready.sh;
  };
in
{
  imports = [ ../web/publish.nix ];

  options.homelab.immich = {
    enable = lib.mkEnableOption "Immich";
    url = lib.mkOption {
      type = lib.types.str;
      description = "Address where people reach Immich, e.g. https://photos.example.com, with no trailing slash.";
    };
    media = lib.mkOption {
      type = lib.types.str;
      example = "/srv/photos";
      description = ''
        Mount point that holds the photos, the videos, what Immich makes from them, and its nightly database dumps. It
        must be a mount, such as a share (homelab.shares): Immich does not start before it is there.
      '';
    };
    uid = lib.mkOption {
      type = lib.types.ints.positive;
      default = 350;
      description = ''
        User and group id of Immich. The files on a share carry it, so it must stay the same when the VM is installed
        again.
      '';
    };
    trustedProxies = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = config.homelab.publish.proxies;
      description = "Addresses of the front door. Only their X-Forwarded-For header counts.";
    };
    maxBodySize = lib.mkOption {
      type = lib.types.str;
      default = "50g";
      description = "The largest photo or video, as an nginx size.";
    };
    sso = {
      issuer = lib.mkOption {
        type = lib.types.str;
        description = ''
          Issuer of the Kanidm client, e.g. https://auth.example.com/oauth2/openid/immich. The client there is
          homelab.sso.server.apps.immich (README.md).
        '';
      };
      secretsFile = lib.mkOption {
        type = lib.types.path;
        description = "sops file with the client secret under `immich`, shared with the Kanidm host.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    services.immich = {
      enable = true;
      host = "127.0.0.1";
      mediaLocation = cfg.media;
      environment = {
        # nginx below, which passes on the client's address. Immich trusts every private address by default.
        IMMICH_TRUSTED_PROXIES = "127.0.0.1";
        # A new Immich lets the first visitor make themselves its admin, or load a database. Here Kanidm says who is one.
        IMMICH_ALLOW_SETUP = "false";
      };
      # All settings are here, the settings page in Immich is read only.
      settings = {
        server.externalDomain = cfg.url;
        passwordLogin.enabled = false;
        oauth = {
          enabled = true;
          autoLaunch = true;
          autoRegister = true;
          buttonText = "Sign in";
          issuerUrl = cfg.sso.issuer;
          clientId = "immich";
          clientSecret._secret = config.sops.secrets.immich-sso-secret.path;
          scope = "openid email profile";
          # Kanidm's.
          signingAlgorithm = "ES256";
          # A claim of the Kanidm client, by group.
          roleClaim = "immich_role";
        };
        # Files by person and date, so they are of use without Immich too.
        storageTemplate = {
          enabled = true;
          template = "{{y}}/{{y}}-{{MM}}-{{dd}}/{{filename}}";
        };
        # Beside the photos, so one copy of the share has both. Before the storage server's nightly backup.
        backup.database = {
          enabled = true;
          cronExpression = "0 1 * * *";
          keepLastAmount = 14;
        };
        machineLearning.enabled = immich.machine-learning.enable;
      };
    };

    users.users.${immich.user}.uid = cfg.uid;
    users.groups.${immich.group}.gid = cfg.uid;

    systemd.services = {
      immich-media = {
        description = "Wait for Immich's media directory";
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = lib.escapeShellArgs [ (lib.getExe mediaReady) cfg.media immich.user immich.group ];
          # Then it is a failed unit, which reaches the phone.
          TimeoutStartSec = "10min";
        };
      };
      immich-server = {
        requires = [ "immich-media.service" ];
        after = [ "immich-media.service" ];
        # At each later start too: without the mount, photos would land on the VM's own disk.
        unitConfig.AssertPathIsMountPoint = cfg.media;
      };
      # Faces and search take every core they get: they wait for the web server and the database.
      immich-machine-learning.serviceConfig = {
        Nice = 10;
        CPUWeight = 20;
      };
    };

    services.nginx = {
      enable = true;
      virtualHosts.immich = {
        default = true;
        listen = [{ addr = "0.0.0.0"; port = 80; }];
        locations."/" = {
          proxyPass = "http://127.0.0.1:${toString immich.port}";
          proxyWebsockets = true;
          recommendedProxySettings = false;
        };
        extraConfig = lib.concatMapStrings (a: "set_real_ip_from ${a};\n") cfg.trustedProxies
          + builtins.replaceStrings [ "@maxBodySize@" ] [ cfg.maxBodySize ] (builtins.readFile ./config/site.conf);
      };
    };

    sops.secrets.immich-sso-secret = {
      sopsFile = cfg.sso.secretsFile;
      key = "immich";
      restartUnits = [ "immich-server.service" ];
    };

    homelab.publish = {
      upstream.port = 80;
      inherit (cfg) maxBodySize;
    };

    # Only on the labs bridge, the router decides who reaches it.
    networking.firewall.allowedTCPPorts = [ 80 ];
  };
}
