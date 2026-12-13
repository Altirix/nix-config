{ config, lib, pkgs, ... }:

# Paperless-ngx, documents for people and LLMs, published (homelab.publish) for a front door with sign-in
# (docs.peacocks.me). Two ways in, through nginx here: port 80 for the front door, whose sign-in names the user in
# X-Forwarded-User and Paperless trusts it for its web UI (only the `trustedProxies` reach it); `apiPort` for API
# clients with a token of their own (MCP, modules/services/mcp/servers/paperless.nix), that header removed.
# Setting it up, the router rules: README.md.
let
  cfg = config.homelab.paperless;
  paperless = "http://127.0.0.1:${toString config.services.paperless.port}";
  uploads = builtins.replaceStrings [ "@maxBodySize@" ] [ cfg.maxBodySize ] (builtins.readFile ./config/uploads.conf);
in
{
  imports = [ ../web/publish.nix ../backup ];

  options.homelab.paperless = {
    enable = lib.mkEnableOption "Paperless-ngx";
    url = lib.mkOption {
      type = lib.types.str;
      description = "Address where people reach Paperless, e.g. https://docs.example.com, with no trailing slash.";
    };
    trustedProxies = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = config.homelab.publish.proxies;
      description = ''
        Addresses of the front door. Only their X-Forwarded-User header counts. Nginx refuses all other addresses.
      '';
    };
    apiPort = lib.mkOption {
      type = lib.types.port;
      default = 8000;
      description = "Port for API clients with a token of their own. It serves only the API.";
    };
    # Django runs its sync views one at a time per process, so with one a slow request (an upload, a big list)
    # holds up every other, the API's MCP clients included.
    webWorkers = lib.mkOption {
      type = lib.types.ints.positive;
      default = 2;
      description = "Number of web server processes.";
    };
    maxBodySize = lib.mkOption {
      type = lib.types.str;
      default = "200m";
      description = "The largest upload, as an nginx size.";
    };
    mcpTokenFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        sops file with paperless-mcp-token (40 hex characters), shared with the host of the MCP server. This host makes
        and keeps a view-only `mcp` user with that token (scripts/mcp-user.py). null: no mcp user.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    services.paperless = {
      enable = true;
      database.createLocally = true;
      settings = {
        PAPERLESS_URL = cfg.url;
        # The front door signs people in, its user is Paperless' (made on first sign-in, without permissions).
        PAPERLESS_ENABLE_HTTP_REMOTE_USER = true;
        PAPERLESS_HTTP_REMOTE_USER_HEADER_NAME = "HTTP_X_FORWARDED_USER";
        PAPERLESS_LOGOUT_REDIRECT_URL = "/oauth2/sign_out";
        # It's https at the front door, for CSRF checks and links.
        PAPERLESS_PROXY_SSL_HEADER = [ "HTTP_X_FORWARDED_PROTO" "https" ];
        PAPERLESS_OCR_LANGUAGE = "eng";
        # Uploads wait here for the task queue. The module's default /tmp is the task queue's private one, which
        # the web service only shares from its own start: once the queue restarts, uploads land where it can't see
        # them ("Cannot consume /tmp/paperless/...: File not found"). The data directory every service sees.
        PAPERLESS_SCRATCH_DIR = "${config.services.paperless.dataDir}/scratch";
      };
    };

    systemd.services.paperless-web.environment.GRANIAN_WORKERS = toString cfg.webWorkers;
    # OCR takes every core it's given: it waits for the web server and the database instead of the other way round.
    systemd.services.paperless-task-queue.serviceConfig = {
      Nice = 10;
      CPUWeight = 20;
      IOWeight = 20;
    };

    systemd.tmpfiles.settings."10-paperless-scratch"."${config.services.paperless.dataDir}/scratch".d = {
      inherit (config.services.paperless) user;
      group = config.users.users.${config.services.paperless.user}.group;
      mode = "0700";
    };

    services.nginx = {
      enable = true;
      recommendedProxySettings = true;
      virtualHosts = {
        # The front door's, which says who's signed in (and that it's https).
        paperless = {
          listen = [{ addr = "0.0.0.0"; port = 80; }];
          locations."/" = {
            proxyPass = paperless;
            proxyWebsockets = true;
            recommendedProxySettings = false;
            extraConfig = builtins.readFile ../web/config/published-headers.conf;
          };
          extraConfig = lib.concatMapStrings (a: "allow ${a};\n") cfg.trustedProxies + "deny all;\n"
            + uploads;
        };
        # Token clients: only the API.
        paperless-api = {
          listen = [{ addr = "0.0.0.0"; port = cfg.apiPort; }];
          locations."/api/" = {
            proxyPass = paperless;
            extraConfig = builtins.readFile ./config/api.conf;
          };
          locations."/".return = "404";
          extraConfig = uploads;
        };
      };
    };

    sops.secrets.paperless-mcp-token = lib.mkIf (cfg.mcpTokenFile != null) {
      sopsFile = cfg.mcpTokenFile;
      owner = config.services.paperless.user;
      restartUnits = [ "paperless-mcp-user.service" ];
    };

    systemd.services.paperless-mcp-user = lib.mkIf (cfg.mcpTokenFile != null) {
      description = "Paperless' mcp user and its token";
      wantedBy = [ "multi-user.target" ];
      # The scheduler migrates the database first.
      requires = [ "paperless-scheduler.service" ];
      after = [ "paperless-scheduler.service" ];
      path = [ config.services.paperless.manage ];
      serviceConfig = {
        Type = "oneshot";
        User = config.services.paperless.user;
      };
      environment.TOKEN_FILE = config.sops.secrets.paperless-mcp-token.path;
      # Django's shell runs what it's given on stdin.
      script = "paperless-manage shell < ${./scripts/mcp-user.py}";
    };

    systemd.timers.paperless-mcp-user = lib.mkIf (cfg.mcpTokenFile != null) {
      wantedBy = [ "timers.target" ];
      timerConfig.OnUnitActiveSec = "15min";
    };

    homelab.publish = {
      upstream.port = 80;
      inherit (cfg) maxBodySize;
    };

    # The database, dumped first, then the documents (media/: originals and archived PDFs), the search index and
    # the classifier (data/) and anything still waiting in consume/. Uploads in scratch/ are on their way into the
    # task queue, retried by the client if lost.
    homelab.backup = {
      postgresql = [ "paperless" ];
      paths = [ config.services.paperless.dataDir ];
      exclude = [ "${config.services.paperless.dataDir}/scratch" ];
    };

    # Only on the labs bridge, the router decides who reaches which.
    networking.firewall.allowedTCPPorts = [ 80 cfg.apiPort ];
  };
}
