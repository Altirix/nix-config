{ config, lib, ... }:

# LiteLLM, the lab's LLM gateway: one API (Anthropic /v1/messages and OpenAI compatible) in front of the model
# providers. Claude Code and Open WebUI use it. LiteLLM listens on localhost only and has one master key, no database
# (its virtual keys need Prisma, which the nixpkgs package lacks). nginx publishes it on `port` and checks a bearer
# token per client (`clients`), the way the edge checks MCP tokens, so a client can be named in the log and revoked
# alone. Setting it up, the router rules: README.md.
let
  cfg = config.homelab.litellm;
  static = import ./config/settings.nix;
  # LiteLLM and nginx can't share a port on one host (0.0.0.0 covers 127.0.0.1).
  litellm = "http://127.0.0.1:${toString cfg.backendPort}";
  hook = cfg.promptHook;
  hookRoot = "${hook.package}/share/agent-config";
  # sops key of a provider key: ANTHROPIC_API_KEY is anthropic-api-key.
  sopsKey = env: lib.toLower (builtins.replaceStrings [ "_" ] [ "-" ] env);

  tokenSecret = client: "litellm-token-${client}";
  # Same value as the edge's access log: the journal (SYSLOG_IDENTIFIER=nginx_access), on to the logs VM.
  accessLog = "syslog:server=unix:/dev/log,tag=nginx_access,nohostname";
  # One line per token, in the form nginx's map wants. Hex tokens only: map matching ignores case.
  tokenLines = prefix: lib.concatMapStrings
    (client: ''"${prefix}${config.sops.placeholder.${tokenSecret client}}" ${client};'' + "\n")
    cfg.clients;
  # The templates are rendered at activation and read by nginx, never the Nix store.
  tokenTemplate = prefix: {
    content = tokenLines prefix;
    owner = "nginx";
    reloadUnits = [ "nginx.service" ];
  };
in
{
  options.homelab.litellm = {
    enable = lib.mkEnableOption "the LiteLLM gateway";
    port = lib.mkOption {
      type = lib.types.port;
      default = 4000;
      description = "Port clients use, served by nginx on every address of the host.";
    };
    backendPort = lib.mkOption {
      type = lib.types.port;
      default = 4001;
      description = "Port LiteLLM itself listens on, on localhost only.";
    };
    models = lib.mkOption {
      type = lib.types.listOf lib.types.attrs;
      default = [ ];
      example = [
        {
          model_name = "claude-sonnet";
          litellm_params = {
            model = "anthropic/claude-sonnet-4-5";
            api_key = "os.environ/ANTHROPIC_API_KEY";
          };
        }
      ];
      description = ''
        Entries of LiteLLM's model_list. Name provider keys as os.environ/<NAME> and list <NAME> in `providerKeys`,
        so no key lands in the Nix store.
      '';
    };
    secretsFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      example = lib.literalExpression "./secrets.yaml";
      description = ''
        sops file with litellm-master-key (it starts with sk-) and one key per entry of `providerKeys`. null: LiteLLM
        gets no master key and no provider keys, so it serves nobody.
      '';
    };
    providerKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "ANTHROPIC_API_KEY" ];
      description = ''
        Environment variables LiteLLM reads provider keys from. Each is in `secretsFile` under its lower case name
        with dashes, e.g. anthropic-api-key.
      '';
    };
    allowedClients = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "192.0.2.10" "192.0.2.0/28" ];
      description = ''
        Addresses nginx lets through, besides the host itself (127.0.0.1, for Open WebUI). The router decides what
        reaches the port at all, this is the second lock. A client needs its address here and a token in `clients`.
      '';
    };
    clients = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "workstation" "open-webui" ];
      description = ''
        Clients that may use the gateway, one token each. The token is litellm-token-<client> in `secretsFile`
        (`openssl rand -hex 32`, hex because nginx matches tokens without regard to case). A client sends it as
        `Authorization: Bearer <token>` or `x-api-key: <token>`. nginx swaps it for the master key, and the access log
        names the client. Remove a name to revoke it. Open WebUI on the host needs one too.
      '';
    };
    promptHook = {
      enable = lib.mkEnableOption "the agent-config prompt hook on the gateway (adds the shared additions to the last user message)";
      package = lib.mkOption {
        type = lib.types.package;
        description = "agent-config's enhance-prompt package. It holds the hook under share/agent-config/adapters/litellm.";
      };
      rewriteModel = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "deepseek";
        description = ''
          A model_name of this gateway that rewrites each prompt. null: only the static additions. The rewrite call goes
          to LiteLLM itself with the master key and a skip header, so the hook does not run on it.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [{
      assertion = cfg.clients == [ ] || cfg.secretsFile != null;
      message = "homelab.litellm.clients need secretsFile: each token is litellm-token-<client> in it.";
    }
      {
        assertion = hook.rewriteModel == null || cfg.secretsFile != null;
        message = "homelab.litellm.promptHook.rewriteModel needs secretsFile: the rewrite call uses the master key.";
      }];

    services.litellm = {
      enable = true;
      host = "127.0.0.1";
      port = cfg.backendPort;
      settings = lib.recursiveUpdate static ({
        model_list = cfg.models;
      } // lib.optionalAttrs hook.enable {
        # A dotted path: LiteLLM looks for agent_config_hook.py next to config.yaml (the store, never there), then
        # imports it by name, which PYTHONPATH below answers.
        litellm_settings.callbacks = [ "agent_config_hook.proxy_handler_instance" ];
      });
      # Replaces the module's default, so its opt-outs are repeated.
      environment = {
        SCARF_NO_ANALYTICS = "True";
        DO_NOT_TRACK = "True";
        ANONYMIZED_TELEMETRY = "False";
        LITELLM_TELEMETRY = "False";
        # Use the price list in the package, don't fetch it at start.
        LITELLM_LOCAL_MODEL_COST_MAP = "True";
      } // lib.optionalAttrs hook.enable ({
        PYTHONPATH = "${hookRoot}/adapters/litellm";
        AGENT_CONFIG_DIR = hookRoot;
      } // lib.optionalAttrs (hook.rewriteModel != null) {
        # Straight to LiteLLM, not through nginx. The key is in the environment file.
        AGENT_CONFIG_REWRITE_URL = "${litellm}/v1";
        AGENT_CONFIG_REWRITE_MODEL = hook.rewriteModel;
      });
      environmentFile = lib.mkIf (cfg.secretsFile != null) config.sops.templates."litellm-env".path;
    };

    sops.secrets = lib.mkIf (cfg.secretsFile != null) (lib.genAttrs
      ([ "litellm-master-key" ] ++ map sopsKey cfg.providerKeys)
      (_: { sopsFile = cfg.secretsFile; restartUnits = [ "litellm.service" ]; })
    // lib.genAttrs (map tokenSecret cfg.clients) (_: { sopsFile = cfg.secretsFile; }));

    # systemd reads it as root, the service runs as a dynamic user.
    sops.templates."litellm-env" = lib.mkIf (cfg.secretsFile != null) {
      content = ''
        LITELLM_MASTER_KEY=${config.sops.placeholder.litellm-master-key}
      '' + lib.optionalString (hook.enable && hook.rewriteModel != null) ''
        AGENT_CONFIG_REWRITE_KEY=${config.sops.placeholder.litellm-master-key}
      '' + lib.concatMapStrings (env: "${env}=${config.sops.placeholder.${sopsKey env}}\n") cfg.providerKeys;
      restartUnits = [ "litellm.service" ];
    };

    # The client's token in, the master key out. Two maps, one for each header a client may use, then one name.
    sops.templates."litellm-tokens-bearer" = lib.mkIf (cfg.secretsFile != null) (tokenTemplate "Bearer ");
    sops.templates."litellm-tokens-key" = lib.mkIf (cfg.secretsFile != null) (tokenTemplate "");
    # Included by the location: the master key goes to LiteLLM, the client's own header does not.
    sops.templates."litellm-upstream-auth" = lib.mkIf (cfg.secretsFile != null) {
      content = ''
        proxy_set_header Authorization "Bearer ${config.sops.placeholder.litellm-master-key}";
        proxy_set_header x-api-key "";
      '';
      owner = "nginx";
      mode = "0400";
      reloadUnits = [ "nginx.service" ];
    };

    services.nginx = {
      enable = true;
      recommendedProxySettings = true;
      # A "Bearer <64 hex>" key is past the 64 byte default bucket, nginx refuses to start.
      mapHashBucketSize = 128;
      commonHttpConfig = lib.optionalString (cfg.secretsFile != null) ''
        map $http_authorization $litellm_client_bearer {
            default "";
            include ${config.sops.templates."litellm-tokens-bearer".path};
        }
        map $http_x_api_key $litellm_client_key {
            default "";
            include ${config.sops.templates."litellm-tokens-key".path};
        }
        # The Bearer token wins when a client sends both.
        map $litellm_client_bearer $litellm_client {
            "" $litellm_client_key;
            default $litellm_client_bearer;
        }
        log_format litellm_client '$remote_addr $litellm_client [$time_local] "$request" $status $body_bytes_sent $request_time';
      '';
      virtualHosts.litellm = {
        listen = [{ addr = "0.0.0.0"; inherit (cfg) port; }];
        locations."/" = {
          proxyPass = litellm;
          # Without a secretsFile no client has a token, nobody gets in.
          extraConfig = builtins.readFile ./config/proxy.conf
            + (if cfg.secretsFile == null then "return 401;\n" else ''
            if ($litellm_client = "") {
                return 401;
            }
            include ${config.sops.templates."litellm-upstream-auth".path};
          '');
        };
        extraConfig = "access_log ${accessLog} litellm_client;\n"
          + lib.concatMapStrings (a: "allow ${a};\n") ([ "127.0.0.1" ] ++ cfg.allowedClients)
          + "deny all;\n";
      };
    };

    # Only on the labs bridge, the router decides who reaches which.
    networking.firewall.allowedTCPPorts = [ cfg.port ];
  };
}
