{ config, lib, ... }:

# LiteLLM, the lab's LLM gateway: one API (Anthropic /v1/messages and OpenAI compatible) in front of the model
# providers, with virtual keys and spend tracking. Claude Code and Open WebUI use it. LiteLLM listens on localhost
# only, nginx publishes it on `port` for the clients in `allowedClients`, streaming friendly.
# Setting it up, the router rules: README.md.
let
  cfg = config.homelab.litellm;
  static = import ./config/settings.nix;
  # LiteLLM and nginx can't share a port on one host (0.0.0.0 covers 127.0.0.1).
  litellm = "http://127.0.0.1:${toString cfg.backendPort}";
  hook = cfg.promptHook;
  hookRoot = "${hook.package}/share/agent-config";
  # sops key of a provider key: ANTHROPIC_API_KEY is anthropic-api-key.
  sopsKey = env: lib.toLower (builtins.replaceStrings [ "_" ] [ "-" ] env);
in
{
  imports = [ ../backup ];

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
        Addresses nginx lets through, besides the host itself. The router decides what reaches the port at all,
        this is the second lock.
      '';
    };
    database.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        A local PostgreSQL for virtual keys and spend tracking, in the backup. Without it the master key is the only
        key.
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
      assertion = hook.rewriteModel == null || cfg.secretsFile != null;
      message = "homelab.litellm.promptHook.rewriteModel needs secretsFile: the rewrite call uses the master key.";
    }];

    services.litellm = {
      enable = true;
      host = "127.0.0.1";
      port = cfg.backendPort;
      settings = lib.recursiveUpdate static ({
        model_list = cfg.models;
        general_settings = lib.optionalAttrs cfg.database.enable {
          # Without it a database error would let every call through unchecked.
          allow_requests_on_db_unavailable = false;
        };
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
      }) // lib.optionalAttrs cfg.database.enable {
        # The socket and the service's own user (peer authentication), no password to keep.
        DATABASE_URL = "postgresql://litellm@localhost/litellm?host=/run/postgresql";
      };
      environmentFile = lib.mkIf (cfg.secretsFile != null) config.sops.templates."litellm-env".path;
    };

    sops.secrets = lib.mkIf (cfg.secretsFile != null) (lib.genAttrs
      ([ "litellm-master-key" ] ++ map sopsKey cfg.providerKeys)
      (_: { sopsFile = cfg.secretsFile; restartUnits = [ "litellm.service" ]; }));

    # systemd reads it as root, the service runs as a dynamic user.
    sops.templates."litellm-env" = lib.mkIf (cfg.secretsFile != null) {
      content = ''
        LITELLM_MASTER_KEY=${config.sops.placeholder.litellm-master-key}
      '' + lib.optionalString (hook.enable && hook.rewriteModel != null) ''
        AGENT_CONFIG_REWRITE_KEY=${config.sops.placeholder.litellm-master-key}
      '' + lib.concatMapStrings (env: "${env}=${config.sops.placeholder.${sopsKey env}}\n") cfg.providerKeys;
      restartUnits = [ "litellm.service" ];
    };

    services.postgresql = lib.mkIf cfg.database.enable {
      enable = true;
      ensureDatabases = [ "litellm" ];
      ensureUsers = [{ name = "litellm"; ensureDBOwnership = true; }];
    };
    systemd.services.litellm = lib.mkIf cfg.database.enable {
      requires = [ "postgresql.service" ];
      after = [ "postgresql.service" ];
    };

    services.nginx = {
      enable = true;
      recommendedProxySettings = true;
      virtualHosts.litellm = {
        listen = [{ addr = "0.0.0.0"; inherit (cfg) port; }];
        locations."/" = {
          proxyPass = litellm;
          extraConfig = builtins.readFile ./config/proxy.conf;
        };
        extraConfig = lib.concatMapStrings (a: "allow ${a};\n") ([ "127.0.0.1" "::1" ] ++ cfg.allowedClients)
          + "deny all;\n";
      };
    };

    # The keys and the spend log. The models and their settings are in this configuration.
    homelab.backup.postgresql = lib.mkIf cfg.database.enable [ "litellm" ];

    # Only on the labs bridge, the router decides who reaches which.
    networking.firewall.allowedTCPPorts = [ cfg.port ];
  };
}
