{ config, lib, ... }:

# Open WebUI, the chat for people, published (homelab.publish) for a front door with sign-in (chat.example.com). The
# front door names the signed-in user in X-Forwarded-User and Open WebUI trusts it (trusted header auth), only the
# `trustedProxies` reach it. Bifrost on this host is its only model backend. Setting it up: README.md.
let
  cfg = config.homelab.open-webui;
  # The service has a DynamicUser: its StateDirectory is really here, /var/lib/open-webui is a symlink to it.
  stateDir = "/var/lib/private/open-webui";
  key = cfg.apiKeySecret;
  fill = file: builtins.replaceStrings [ "@emailDomain@" ] [ cfg.emailDomain ] (builtins.readFile ./config/${file});
in
{
  imports = [ ../web/publish.nix ../backup ];

  options.homelab.open-webui = {
    enable = lib.mkEnableOption "Open WebUI";
    url = lib.mkOption {
      type = lib.types.str;
      description = "Address where people reach Open WebUI, e.g. https://chat.example.com, with no trailing slash.";
    };
    trustedProxies = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = config.homelab.publish.proxies;
      description = ''
        Addresses of the front door. Only their X-Forwarded-User header counts. Nginx refuses all other addresses.
      '';
    };
    emailDomain = lib.mkOption {
      type = lib.types.str;
      default = "chat.invalid";
      description = ''
        The front door sends no email, Open WebUI needs one per user. Nginx makes it: <user>@<emailDomain>, and none
        when the front door named no user (Open WebUI then refuses the request). Never used to send mail. Changing it makes new accounts, the old ones keep their chats.
      '';
    };
    openaiBaseUrl = lib.mkOption {
      type = lib.types.str;
      default = "http://127.0.0.1:4000/v1";
      description = "OpenAI compatible API of the models, the Bifrost gateway on this host.";
    };
    apiKeyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        sops file with the secret `apiKeySecret`, the key it sends to `openaiBaseUrl` (this client's gateway key,
        see modules/services/bifrost). null: no key.
      '';
    };
    apiKeySecret = lib.mkOption {
      type = lib.types.str;
      default = "open-webui-bifrost-key";
      example = "bifrost-key-open-webui";
      description = "Name of the secret in `apiKeyFile` that holds the gateway key (a Bifrost virtual key, sk-bf-...).";
    };
    ollamaBaseUrl = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "http://127.0.0.1:11434";
      description = "Address of an Ollama server. null turns the Ollama backend off.";
    };
    # The front door already decides who gets in (members of one group), so a new user may use the chat at once.
    # "pending" would make an admin approve every one. The first user is always admin.
    defaultUserRole = lib.mkOption {
      type = lib.types.enum [ "pending" "user" "admin" ];
      default = "user";
      description = "Role of a user at first sign-in. The very first user is admin whatever this says.";
    };
  };

  config = lib.mkIf cfg.enable {
    # Its license (openWebUI, branding clause) is unfree, nothing else on the host is.
    nixpkgs.config.allowUnfreePredicate = pkg: lib.getName pkg == "open-webui";

    services.open-webui = {
      enable = true;
      # Behind nginx on this host only.
      host = "127.0.0.1";
      environmentFile = lib.mkIf (cfg.apiKeyFile != null) config.sops.templates.open-webui-env.path;
      environment = {
        SCARF_NO_ANALYTICS = "True";
        DO_NOT_TRACK = "True";
        ANONYMIZED_TELEMETRY = "False";

        WEBUI_URL = cfg.url;
        # The front door signs people in: Open WebUI makes the user on their first request, from the headers.
        # That path ignores ENABLE_SIGNUP, so the sign-up and login forms can go.
        WEBUI_AUTH_TRUSTED_EMAIL_HEADER = "X-Forwarded-Email";
        WEBUI_AUTH_TRUSTED_NAME_HEADER = "X-Forwarded-User";
        ENABLE_LOGIN_FORM = "False";
        ENABLE_SIGNUP = "False";
        DEFAULT_USER_ROLE = cfg.defaultUserRole;
        # The environment wins on every start, not only the first (Open WebUI keeps these in its database
        # otherwise, and a change here would never arrive).
        ENABLE_PERSISTENT_CONFIG = "False";

        # Each user's chats and connections are their own, admins included (checked against 0.13.3's source).
        # Admins cannot open or export other users' chats, or see their private workspace items.
        ENABLE_ADMIN_CHAT_ACCESS = "False";
        ENABLE_ADMIN_EXPORT = "False";
        BYPASS_ADMIN_ACCESS_CONTROL = "False";
        ENABLE_COMMUNITY_SHARING = "False";
        # A user may add connections of their own (Settings, Connections): the key is kept in that user's settings
        # and their browser calls the endpoint, so it must be reachable from the browser and allow its origin (CORS).
        # The shared connection below stays for everyone.
        ENABLE_DIRECT_CONNECTIONS = "True";

        ENABLE_OPENAI_API = "True";
        OPENAI_API_BASE_URL = cfg.openaiBaseUrl;
        ENABLE_OLLAMA_API = if cfg.ollamaBaseUrl == null then "False" else "True";
      } // lib.optionalAttrs (cfg.ollamaBaseUrl != null) {
        OLLAMA_BASE_URL = cfg.ollamaBaseUrl;
      };
    };

    sops.secrets.${key} = lib.mkIf (cfg.apiKeyFile != null) {
      sopsFile = cfg.apiKeyFile;
    };
    sops.templates.open-webui-env = lib.mkIf (cfg.apiKeyFile != null) {
      content = "OPENAI_API_KEY=${config.sops.placeholder.${key}}\n";
      restartUnits = [ "open-webui.service" ];
    };

    services.nginx = {
      enable = true;
      recommendedProxySettings = true;
      commonHttpConfig = fill "email-map.conf";
      virtualHosts.open-webui = {
        listen = [{ addr = "0.0.0.0"; port = 80; }];
        locations."/" = {
          proxyPass = "http://127.0.0.1:${toString config.services.open-webui.port}";
          proxyWebsockets = true;
          recommendedProxySettings = false;
          extraConfig = builtins.readFile ../web/config/published-headers.conf + fill "published-headers.conf"
            + builtins.readFile ./config/proxy.conf;
        };
        extraConfig = lib.concatMapStrings (a: "allow ${a};\n") cfg.trustedProxies + "deny all;\n";
      };
    };

    homelab.publish.upstream.port = 80;

    # Chats, users and uploads: webui.db is dumped first, the rest is copied as it is. The model and embedding
    # caches download again.
    homelab.backup = {
      paths = [ stateDir ];
      sqlite = [ "${stateDir}/data/webui.db" ];
      exclude = [ "${stateDir}/hf_home" "${stateDir}/transformers_home" "${stateDir}/static" ];
    };

    # Only on the labs bridge, the router decides who reaches which.
    networking.firewall.allowedTCPPorts = [ 80 ];
  };
}
