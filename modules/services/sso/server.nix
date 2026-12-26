{ config, lib, pkgs, nodes, ... }:

# Kanidm, the lab's SSO (README.md). A front door (gateway.nix on the edge) serves it at https://<domain> and signs
# browsers in for its `sso` sites, a client each, made from that host's config. Groups, people and OAuth2 clients are
# provisioned from here on every start, credentials are each person's own.
let
  cfg = config.homelab.sso.server;
  inherit (lib) mkOption types;

  # The gateways' sso sites, client -> { title; groups; domain; }.
  siteClients = lib.foldl' (all: host: all // nodes.${host}.config.homelab.web.ssoClients) { } cfg.gateways;
  # The gateways' `mcpAuth` sites, client -> { scopes; group; } (homelab.web.mcpScopes).
  mcpClients = lib.foldl' (all: host: all // nodes.${host}.config.homelab.web.mcpScopes) { } cfg.gateways;
  # The groups sites, apps and MCP clients use, and web_users (sso sites' default) even before one does. Kanidm's
  # module refuses people in any other, a typo fails the build.
  groups = lib.unique ([ "web_users" ] ++ lib.concatMap (c: c.groups) (lib.attrValues siteClients)
    ++ lib.concatMap (a: a.groups ++ lib.concatMap lib.attrNames (lib.attrValues a.claims)) (lib.attrValues cfg.apps)
    ++ map (c: c.group) (lib.attrValues mcpClients));

  # What the scripts need to be idm_admin.
  adminEnv = {
    KANIDM_URL = config.services.kanidm.provision.instanceUrl;
    KANIDM_NAME = "idm_admin";
    # Its own certificate, over loopback, as provisioning does.
    KANIDM_ACCEPT_INVALID_CERTS = "true";
    PASSWORD_FILE = config.sops.secrets.kanidm-idm-admin-password.path;
  };

  noConsentScript = pkgs.writeShellApplication {
    name = "kanidm-no-consent";
    runtimeInputs = [ config.services.kanidm.package pkgs.coreutils ];
    runtimeEnv = adminEnv;
    text = builtins.readFile ./scripts/no-consent.sh;
  };

  scopeMapsScript = pkgs.writeShellApplication {
    name = "kanidm-scope-maps";
    runtimeInputs = [ config.services.kanidm.package pkgs.coreutils pkgs.jq ];
    runtimeEnv = adminEnv // {
      SCOPE_GROUPS = pkgs.writeText "kanidm-scope-groups.json" (builtins.toJSON
        (lib.mapAttrs (_: c: lib.attrNames c.scopeMaps) config.services.kanidm.provision.systems.oauth2));
    };
    text = builtins.readFile ./scripts/scope-maps.sh;
  };
in
{
  imports = [ ../web/publish.nix ../backup ];

  options.homelab.sso.server = {
    enable = lib.mkEnableOption "Kanidm";

    domain = mkOption {
      type = types.str;
      description = ''
        Domain that Kanidm serves at https://<domain>. Never change it once installed. Passkeys and names
        (user@<domain>) are bound to it.
      '';
    };

    gateways = mkOption {
      type = types.listOf types.str;
      description = "The hosts in front of it (gateway.nix). Their `sso` sites get the callbacks of the web client.";
    };

    proxies = mkOption {
      type = types.listOf types.str;
      default = config.homelab.publish.proxies;
      description = ''
        Addresses of the front doors. Their X-Forwarded-For is trusted, so logs and rate limits see the client.
      '';
    };

    certificate = mkOption {
      type = types.path;
      description = ''
        The certificate of the server, the only one the gateways accept. It is a self-signed leaf for `domain`
        (README.md). Its key is kanidm-tls-key in the secrets.yaml of the host. To change them, change both and
        deploy this host and its gateways.
      '';
    };

    secretsFile = mkOption {
      type = types.path;
      description = ''
        sops file with the secrets of the site clients, keyed by client (<gateway>-<site>). This host sets them in
        Kanidm and the gateways read them. The server and its gateways share the file (README.md).
      '';
    };

    people = mkOption {
      type = types.attrsOf (types.submodule ({ name, ... }: {
        options = {
          displayName = mkOption {
            type = types.str;
            description = "The name of the person as Kanidm shows it.";
          };
          mail = mkOption {
            type = types.str;
            default = "${name}@${cfg.domain}";
            defaultText = lib.literalMD "`<name>@<domain>`";
            description = ''
              The address that apps get as the person's email, which some use to tell people apart. Nothing sends mail to
              it, so it does not have to exist. One that is set by hand in Kanidm is replaced by this one.
            '';
          };
          groups = mkOption {
            type = types.listOf types.str;
            default = [ "web_users" ];
            description = ''
              Groups of the person: the groups that the `sso` sites of the gateways, the apps and the MCP clients
              name. What an MCP user opens is set on Switchboard's Scopes page.
            '';
          };
          uuid = mkOption {
            type = types.nullOr (types.strMatching "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}");
            default = null;
            example = "00000000-0000-4000-8000-000000000001";
            description = ''
              The id that Kanidm gave the person, which its tokens carry as `sub` (`kanidm person get <name>` shows it,
              after the first deploy). The gateways name the person by name, not by this id, in the MCP logs and
              metrics (homelab.web.sso.names). null: they show the id.
            '';
          };
        };
      }));
      default = { };
      description = "The people who may sign in, by name.";
    };

    apps = mkOption {
      type = types.attrsOf (types.submodule {
        options = {
          title = mkOption {
            type = types.str;
            description = "The app's name in Kanidm's app list.";
          };
          url = mkOption {
            type = types.str;
            description = "The app's address, e.g. https://app.example.com, with no trailing slash.";
          };
          redirectPath = mkOption {
            type = types.str;
            description = "The path of the app's OpenID Connect callback, e.g. /oauth/callback.";
          };
          extraRedirects = mkOption {
            type = types.listOf types.str;
            default = [ ];
            example = [ "app.example:///callback" ];
            description = "Other callbacks of the app as whole URLs, such as its phone app's own scheme.";
          };
          claims = mkOption {
            type = types.attrsOf (types.attrsOf types.str);
            default = { };
            example = { role.app_admins = "admin"; };
            description = ''
              Claims of the app's own in the ID token, each a group to the value that its members get. A person in more
              than one of a claim's groups gets the values with a space between them.
            '';
          };
          shortUsername = mkOption {
            type = types.bool;
            default = false;
            description = "The person's `preferred_username` is <name>, not <name>@<domain>.";
          };
          groups = mkOption {
            type = types.listOf types.str;
            description = "Groups whose members get `scopes`, so may sign in.";
          };
          scopes = mkOption {
            type = types.listOf types.str;
            default = [ "openid" ];
            description = "Scopes the client may ask for. `groups` puts the person's groups in the ID token.";
          };
          secretsFile = mkOption {
            type = types.path;
            description = ''
              sops file with the client secret under the client's name. This host and the app's host read it, so
              only apps of the same host share a file.
            '';
          };
        };
      });
      default = { };
      description = ''
        Apps that sign people in with OpenID Connect themselves, a client each. The issuer is
        https://<domain>/oauth2/openid/<client>.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    services.kanidm = {
      # Its secret-provisioning patches take idm_admin's password from a file. Pinned to a release: Kanidm only
      # upgrades from the release before, one at a time (README.md, Upgrades).
      package = pkgs.kanidm_1_12.withSecretProvisioning;

      server = {
        enable = true;
        settings = {
          inherit (cfg) domain;
          origin = "https://${cfg.domain}";
          bindaddress = "0.0.0.0:8443";
          # Its module wants it outside the store, it's public all the same.
          tls_chain = "/etc/kanidm/chain.pem";
          tls_key = config.sops.secrets.kanidm-tls-key.path;
          http_client_address_info.x-forward-for = cfg.proxies;
          # /var/lib/kanidm/backups, nightly.
          online_backup.versions = 7;
        };
      };

      provision = {
        enable = true;
        # Set on every start, otherwise provisioning resets it to a random one each time.
        idmAdminPasswordFile = config.sops.secrets.kanidm-idm-admin-password.path;

        groups = lib.genAttrs groups (_: { });

        persons = lib.mapAttrs
          (_: p: {
            inherit (p) displayName groups;
            mailAddresses = [ p.mail ];
          })
          cfg.people;

        # Each sso site's oauth2-proxy on the gateway, the site's tile in Kanidm's app list, with its secret from
        # `secretsFile`.
        systems.oauth2 = lib.mapAttrs
          (client: c: {
            basicSecretFile = config.sops.secrets."kanidm-client-${client}".path;
            displayName = c.title;
            originUrl = "https://${c.domain}/oauth2/callback";
            originLanding = "https://${c.domain}/";
            scopeMaps = lib.genAttrs c.groups (_: [ "openid" "profile" ]);
            # preferred_username "<name>" instead of "<name>@<domain>", it names the user in the gateway's logs.
            preferShortUsername = true;
          })
          siteClients // lib.mapAttrs
          (client: a: {
            basicSecretFile = config.sops.secrets."kanidm-client-${client}".path;
            displayName = a.title;
            originUrl = [ "${a.url}${a.redirectPath}" ] ++ a.extraRedirects;
            originLanding = "${a.url}/";
            scopeMaps = lib.genAttrs a.groups (_: a.scopes);
            preferShortUsername = a.shortUsername;
            claimMaps = lib.mapAttrs
              (_: values: {
                # One value is then plain text, not a list.
                joinType = "ssv";
                valuesByGroup = lib.mapAttrs (_: value: [ value ]) values;
              })
              a.claims;
          })
          cfg.apps // lib.mapAttrs
          (_: c: {
            # Each gateway's `mcpAuth` site: Claude's connectors and Claude Code, with PKCE and no secret, so one
            # client serves both (modules/services/mcp/README.md). A member of the group gets Switchboard's
            # scopes (`sb`, and `sb:<profile>` to hold a token to one profile), and the hub's Scopes page says which projects and profiles each user opens.
            displayName = "MCP";
            public = true;
            enableLocalhostRedirects = true;
            originUrl = [
              "https://claude.ai/api/mcp/auth_callback"
              "https://claude.com/api/mcp/auth_callback"
              "http://localhost/callback"
            ];
            originLanding = "https://claude.ai/";
            scopeMaps.${c.group} = [ "openid" ] ++ c.scopes;
          })
          mcpClients;
      };
    };

    # kanidmd for the commands of the README (upgrade-check, recover-account, database restore): the NixOS module
    # only puts the package on PATH with the client enabled.
    environment.systemPackages = [ config.services.kanidm.package ];

    environment.etc."kanidm/chain.pem".source = cfg.certificate;
    # A new certificate restarts it, as a new key does (sops).
    systemd.services.kanidm.restartTriggers = [ cfg.certificate ];
    # The lab's own sites and apps sign people in without the "Consent to Proceed" page. Provisioning has no option for
    # it, so this runs after it. Kanidm always asks for a public client (MCP). The "-": a failure only brings the page
    # back, sign-in stays up.
    systemd.services.kanidm.serviceConfig.ExecStartPost = lib.mkAfter [
      "-${lib.getExe noConsentScript} ${lib.escapeShellArgs (lib.attrNames (siteClients // cfg.apps))}"
    ];

    # Provisioning adds a client's groups and never takes one away, so a site moved to another group would stay open to
    # the old one. A unit of its own: a failure shows, and sign-in stays up.
    systemd.services.kanidm-scope-maps = {
      description = "Take groups that may no longer sign in from Kanidm's clients";
      wantedBy = [ "kanidm.service" ];
      after = [ "kanidm.service" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe scopeMapsScript;
        User = "kanidm";
        Group = "kanidm";
        RuntimeDirectory = "kanidm-scope-maps";
        RuntimeDirectoryMode = "0700";
      };
    };

    # From the host's secrets.yaml (sops.defaultSopsFile), README.md, and the clients' from `secretsFile`.
    sops.secrets = {
      kanidm-idm-admin-password = {
        owner = "kanidm";
        restartUnits = [ "kanidm.service" ];
      };
      kanidm-tls-key = {
        owner = "kanidm";
        restartUnits = [ "kanidm.service" ];
      };
    } // lib.mapAttrs'
      (client: _: lib.nameValuePair "kanidm-client-${client}" {
        sopsFile = cfg.secretsFile;
        key = client;
        owner = "kanidm";
        restartUnits = [ "kanidm.service" ];
      })
      siteClients // lib.mapAttrs'
      (client: a: lib.nameValuePair "kanidm-client-${client}" {
        sopsFile = a.secretsFile;
        key = client;
        owner = "kanidm";
        restartUnits = [ "kanidm.service" ];
      })
      cfg.apps;

    # Kanidm's own nightly online backups (online_backup above), consistent by design, never its live database.
    # Restored with `kanidmd database restore` (../backup/README.md).
    homelab.backup.paths = [ config.services.kanidm.server.settings.online_backup.path ];

    homelab.publish.upstream = {
      port = 8443;
      https = true;
      inherit (cfg) certificate;
    };

    # Only on the labs bridge, the router lets the gateway in.
    networking.firewall.allowedTCPPorts = [ 8443 ];
  };
}
