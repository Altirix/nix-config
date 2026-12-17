{ config, lib, pkgs, ... }:

# Bifrost, the lab's LLM gateway: one API (Anthropic /v1/messages and OpenAI compatible) in front of the model
# providers. Claude Code and Open WebUI use it. Bifrost listens on localhost only, nginx publishes the inference
# paths on `port` and nothing else (no admin UI, no management API, no metrics: vmagent reads those on localhost). Bifrost itself checks a virtual key
# per client (`clients`), so a client can be capped (budget, rate limit) and revoked alone. The config is in Nix and
# wins on every start (source_of_truth). Setting it up, the router rules: README.md.
let
  cfg = config.homelab.bifrost;
  bifrost = "http://127.0.0.1:${toString cfg.backendPort}";
  # sops key of a provider key: ANTHROPIC_API_KEY is anthropic-api-key.
  sopsKey = env: lib.toLower (builtins.replaceStrings [ "_" ] [ "-" ] env);

  keySecret = client: "bifrost-key-${client}";
  keyEnv = client: "BIFROST_KEY_${lib.toUpper (builtins.replaceStrings [ "-" ] [ "_" ] client)}";
  clientNames = lib.attrNames cfg.clients;

  # Bifrost reads these at start, the lab asks nothing from getbifrost.ai: an empty price list (a file:// URL is
  # allowed) instead of the download at start and every 24 hours, no MCP catalog download.
  emptyJson = pkgs.writeText "bifrost-empty.json" "{}\n";

  virtualKey = name: c: {
    id = "vk-${name}";
    inherit name;
    description = "homelab.bifrost.clients.${name}";
    # Never the key itself: the unit reads it from the environment file.
    value = "env.${keyEnv name}";
    is_active = true;
    # Deny by default: only the providers this client may use, and the models it may use at each.
    provider_configs = map
      (provider: { inherit provider; allowed_models = c.models; key_ids = [ "*" ]; })
      (if c.providers == null then lib.attrNames cfg.providers else c.providers);
  } // lib.optionalAttrs (c.rateLimit != null) { rate_limit_id = "rl-${name}"; };

  budget = name: c: {
    id = "budget-${name}";
    max_limit = c.budget.limit;
    reset_duration = c.budget.duration;
    virtual_key_id = "vk-${name}";
  };

  rateLimit = name: c: { id = "rl-${name}"; }
    // lib.optionalAttrs (c.rateLimit.requests != null) {
    request_max_limit = c.rateLimit.requests;
    request_reset_duration = c.rateLimit.duration;
  } // lib.optionalAttrs (c.rateLimit.tokens != null) {
    token_max_limit = c.rateLimit.tokens;
    token_reset_duration = c.rateLimit.duration;
  };

  withBudget = lib.filterAttrs (_: c: c.budget != null) cfg.clients;
  withRateLimit = lib.filterAttrs (_: c: c.rateLimit != null) cfg.clients;

  settings = lib.recursiveUpdate
    {
      "$schema" = "https://www.getbifrost.ai/schema";
      # The file wins on every start: a client removed here is removed from the database, a changed limit is applied.
      # Spend and request counters are kept, they are not in the file.
      source_of_truth = "config.json";
      # The admin UI and /api are locked until a setup token is sent (X-Bifrost-Setup-Token, or typed into the UI),
      # and nginx never forwards them. Without it the UI cannot be used at all, even on the host.
      setup_token = "env.BIFROST_SETUP_TOKEN";
      client = {
        # A request without a valid virtual key is refused (401). The default is already true, the lab says it.
        enforce_auth_on_inference = true;
        # No x-bf-direct-key, no provider key from the client.
        allow_direct_keys = false;
        # Prometheus /metrics without the setup token, for vmagent on this host. Bifrost listens on localhost only and
        # nginx forwards inference paths alone, so nothing off the host reaches it. Inference still needs a key.
        whitelisted_routes = [ "/metrics" ];
        # The log keeps who asked what model and what it cost, never the prompt or the reply.
        enable_logging = true;
        disable_content_logging = true;
        log_retention_days = cfg.logRetentionDays;
      };
      framework.pricing = {
        pricing_url = "file://${emptyJson}";
        model_parameters_url = "file://${emptyJson}";
        mcp_library_sync_interval = 0;
      };
      # SQLite in the state directory. Counters (budgets, rate limits) and the request log live there.
      config_store = { enabled = true; type = "sqlite"; config.path = "${cfg.stateDir}/config.db"; };
      logs_store = { enabled = true; type = "sqlite"; config.path = "${cfg.stateDir}/logs.db"; };
      # Built-in plugins: telemetry is the local Prometheus /metrics endpoint (requests, tokens, cost, refusals per
      # virtual key). Without a push gateway it sends nothing out. maxim, otel and semantic_cache send data out and
      # are off unless listed here, so they stay unlisted.
      plugins = [{ name = "telemetry"; enabled = true; config.metrics_enabled = true; }];
      inherit (cfg) providers;
      governance = {
        virtual_keys = lib.mapAttrsToList virtualKey cfg.clients;
        budgets = lib.mapAttrsToList budget withBudget;
        rate_limits = lib.mapAttrsToList rateLimit withRateLimit;
      };
    }
    cfg.extraSettings;

  # Provider keys the settings name as env.NAME must be in `providerKeys`, or the unit starts without them.
  referenced = lib.unique (map lib.head
    (builtins.filter builtins.isList (builtins.split ''"env\.([A-Za-z0-9_]+)"'' (builtins.toJSON cfg.providers))));

  # The access log is the journal (SYSLOG_IDENTIFIER=nginx_access), on to the monitoring VM. The client is named in
  # Bifrost's own log, nginx does not see the key's owner.
  accessLog = "syslog:server=unix:/dev/log,tag=nginx_access,nohostname";
  inference = {
    proxyPass = bifrost;
    extraConfig = builtins.readFile ./config/proxy.conf;
  };
  # What clients need and nothing else (admin UI, /api, /metrics, MCP, files and batches stay on the host):
  #   /v1/...           OpenAI compatible, models as provider/model (openrouter/qwen/qwen3-coder)
  #   /anthropic/v1/... Anthropic API, for Claude Code (ANTHROPIC_BASE_URL=http://host:port/anthropic)
  #   /openai/v1/...    OpenAI API through the OpenAI integration
  # Exact routes only: no batches, files or stored responses, which would spend the lab's keys on more than a call.
  paths = "chat/completions|completions|responses|embeddings|messages|messages/count_tokens|models";
in
{
  options.homelab.bifrost = {
    enable = lib.mkEnableOption "the Bifrost gateway";
    port = lib.mkOption {
      type = lib.types.port;
      default = 4000;
      description = "Port clients use, served by nginx on every address of the host.";
    };
    backendPort = lib.mkOption {
      type = lib.types.port;
      default = 4001;
      description = "Port Bifrost itself listens on, on localhost only. Its admin UI is here.";
    };
    stateDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/bifrost";
      description = "Where Bifrost keeps its databases (counters, request log). A direct child of /var/lib.";
    };
    providers = lib.mkOption {
      type = lib.types.attrsOf lib.types.attrs;
      default = { };
      example = lib.literalExpression ''
        {
          anthropic.keys = [{ name = "default"; value = "env.ANTHROPIC_API_KEY"; models = [ "*" ]; }];
          openrouter.keys = [{ name = "default"; value = "env.OPENROUTER_API_KEY"; models = [ "qwen/qwen3-coder" ]; }];
          # Any server with an OpenAI compatible API, here at 192.0.2.20.
          local = {
            keys = [{ name = "none"; value = "unused"; models = [ "*" ]; }];
            network_config.base_url = "http://192.0.2.20:8000";
            custom_provider_config.base_provider_type = "openai";
          };
        }
      '';
      description = ''
        The `providers` section of Bifrost's config.json: provider name to its settings. Clients ask for a model as
        `<provider>/<model>`. The `models` of a key are the models it may serve ("*" for all), so list them here to
        keep a client from using any other. Name provider keys as `env.<NAME>` and list <NAME> in `providerKeys`, so
        no key lands in the Nix store (config.json is world readable there).
      '';
    };
    extraSettings = lib.mkOption {
      type = lib.types.attrs;
      default = { };
      description = "More of config.json, merged over what this module writes (recursively). A list replaces the module's list whole: `plugins` here drops the module's telemetry setting.";
    };
    secretsFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      example = lib.literalExpression "./secrets.yaml";
      description = ''
        sops file with bifrost-setup-token (`openssl rand -hex 32`, the password of the admin UI), one key per entry
        of `providerKeys` and one virtual key per client (bifrost-key-<client>). null: Bifrost gets no keys, so it
        serves nobody and has no admin UI.
      '';
    };
    providerKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "ANTHROPIC_API_KEY" ];
      description = ''
        Environment variables Bifrost reads provider keys from. Each is in `secretsFile` under its lower case name
        with dashes, e.g. anthropic-api-key.
      '';
    };
    allowedClients = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "192.0.2.10" "192.0.2.0/28" ];
      description = ''
        Addresses nginx lets through, besides the host itself (127.0.0.1, for Open WebUI). The router decides what
        reaches the port at all, this is the second lock. A client needs its address here and a virtual key in `clients`.
      '';
    };
    clients = lib.mkOption {
      type = lib.types.coercedTo (lib.types.listOf lib.types.str)
        (names: lib.genAttrs names (_: { }))
        (lib.types.attrsOf (lib.types.submodule {
          options = {
            providers = lib.mkOption {
              type = lib.types.nullOr (lib.types.listOf lib.types.str);
              default = null;
              example = [ "openrouter" ];
              description = ''
                Providers of this host this client may use. null: all of them. A provider not listed is refused for
                this client's key, e.g. one that only passes a Claude Code subscription login on.
              '';
            };
            models = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ "*" ];
              example = [ "qwen/qwen3-coder" "regex:deepseek/.*" ];
              description = ''
                Models this client may use, at every provider of this host. "*" is all, a "regex:" entry is an RE2
                pattern on the whole model name. An empty list allows none.
              '';
            };
            budget = lib.mkOption {
              default = null;
              description = ''
                Spend cap in US dollars for this client, as the provider reports it. null: no cap. Counts only what
                a provider reports as cost (OpenRouter does), a provider that reports none counts as free here, use
                `rateLimit` for it.
              '';
              type = lib.types.nullOr (lib.types.submodule {
                options = {
                  limit = lib.mkOption {
                    type = lib.types.float;
                    example = 20.0;
                    description = "Dollars per `duration`.";
                  };
                  duration = lib.mkOption {
                    type = lib.types.str;
                    default = "1M";
                    example = "1d";
                    description = "When the count starts again: 30s, 5m, 1h, 1d, 1w, 1M or 1Y.";
                  };
                };
              });
            };
            rateLimit = lib.mkOption {
              default = null;
              description = "Request and token caps for this client. null: no cap.";
              type = lib.types.nullOr (lib.types.submodule {
                options = {
                  requests = lib.mkOption {
                    type = lib.types.nullOr lib.types.ints.positive;
                    default = null;
                    example = 600;
                    description = "Requests per `duration`. null: no request cap.";
                  };
                  tokens = lib.mkOption {
                    type = lib.types.nullOr lib.types.ints.positive;
                    default = null;
                    example = 1000000;
                    description = "Tokens (input and output) per `duration`. null: no token cap.";
                  };
                  duration = lib.mkOption {
                    type = lib.types.str;
                    default = "1h";
                    example = "1m";
                    description = "When the count starts again: 30s, 5m, 1h, 1d, 1w, 1M or 1Y.";
                  };
                };
              });
            };
          };
        }));
      default = { };
      example = lib.literalExpression ''
        {
          open-webui = { };
          workstation = {
            budget.limit = 20.0;
            rateLimit = { requests = 600; tokens = 2000000; };
          };
        }
      '';
      description = ''
        Clients that may use the gateway, one virtual key each. The key is bifrost-key-<client> in `secretsFile`
        (sk-bf- and `openssl rand -hex 32`). A client sends it as `Authorization: Bearer <key>` or
        `x-api-key: <key>`. A list of names works too: no cap, every model. Remove a client to revoke its key. Open
        WebUI on the host needs one too.
      '';
    };
    logRetentionDays = lib.mkOption {
      type = lib.types.ints.positive;
      default = 7;
      description = "Days Bifrost keeps its request log (client, model, tokens, cost, no content).";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.clients == { } || cfg.secretsFile != null;
        message = "homelab.bifrost.clients need secretsFile: each key is bifrost-key-<client> in it.";
      }
      {
        assertion = lib.all (n: builtins.match "[a-z][a-z0-9-]*" n != null) clientNames;
        message = "homelab.bifrost.clients: a name is lower case letters, digits and dashes, and starts with a letter.";
      }
      {
        assertion = lib.subtractLists cfg.providerKeys referenced == [ ];
        message = "homelab.bifrost.providers name env.${lib.concatStringsSep ", env." (lib.subtractLists cfg.providerKeys referenced)} which `providerKeys` does not list.";
      }
      {
        assertion = lib.all (c: c.providers == null || lib.subtractLists (lib.attrNames cfg.providers) c.providers == [ ])
          (lib.attrValues cfg.clients);
        message = "homelab.bifrost.clients.<name>.providers names a provider that homelab.bifrost.providers does not have.";
      }
    ];

    services.bifrost = {
      enable = true;
      host = "127.0.0.1";
      port = cfg.backendPort;
      inherit (cfg) stateDir;
      inherit settings;
      environmentFile = lib.mkIf (cfg.secretsFile != null) config.sops.templates."bifrost-env".path;
    };

    # Requests, tokens, cost and refusals (402 budget, 429 rate limit) per virtual key, on the LLM dashboard.
    homelab.monitoring.metrics.scrape.bifrost.port = cfg.backendPort;

    # The committed secrets start as placeholders of the right length (README, Set up), which would be known keys.
    # Refuse to start until they are replaced. As root (+): the file is root's.
    systemd.services.bifrost.serviceConfig.ExecStartPre = lib.mkIf (cfg.secretsFile != null) [
      ("+" + pkgs.writeShellScript "bifrost-no-placeholders" ''
        if ${pkgs.gnugrep}/bin/grep -Eq '=(CHANGE_ME|(sk-bf-)?0{32,})' ${config.sops.templates."bifrost-env".path}; then
          echo "bifrost: placeholder secrets in ${toString cfg.secretsFile}, replace them first (README, Set up)" >&2
          exit 1
        fi
      '')
    ];

    sops.secrets = lib.mkIf (cfg.secretsFile != null) (lib.genAttrs
      ([ "bifrost-setup-token" ] ++ map sopsKey cfg.providerKeys ++ map keySecret clientNames)
      (_: { sopsFile = cfg.secretsFile; restartUnits = [ "bifrost.service" ]; }));

    # systemd reads it as root, the service runs as a dynamic user.
    sops.templates."bifrost-env" = lib.mkIf (cfg.secretsFile != null) {
      content = "BIFROST_SETUP_TOKEN=${config.sops.placeholder.bifrost-setup-token}\n"
        + lib.concatMapStrings (env: "${env}=${config.sops.placeholder.${sopsKey env}}\n") cfg.providerKeys
        + lib.concatMapStrings (c: "${keyEnv c}=${config.sops.placeholder.${keySecret c}}\n") clientNames;
      restartUnits = [ "bifrost.service" ];
    };

    services.nginx = {
      enable = true;
      recommendedProxySettings = true;
      commonHttpConfig = ''
        log_format bifrost '$remote_addr [$time_local] "$request" $status $body_bytes_sent $request_time';
      '';
      virtualHosts.bifrost = {
        listen = [{ addr = "0.0.0.0"; inherit (cfg) port; }];
        locations = {
          "~ ^/v1/(${paths})$" = inference;
          "~ ^/(anthropic|openai)/(v1/)?(${paths})$" = inference;
          # Everything else, nginx answers itself.
          "/".return = "404";
        };
        # nginx would match //v1/models after merging slashes but pass the unmerged path on, which Bifrost answers
        # with its admin page.
        extraConfig = "merge_slashes off;\naccess_log ${accessLog} bifrost;\n"
          + lib.concatMapStrings (a: "allow ${a};\n") ([ "127.0.0.1" ] ++ cfg.allowedClients)
          + "deny all;\n";
      };
    };

    # Only on the labs bridge, the router decides who reaches which.
    networking.firewall.allowedTCPPorts = [ cfg.port ];
  };
}
