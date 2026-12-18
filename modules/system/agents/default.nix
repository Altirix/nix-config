{ config, inputs, lib, pkgs, nodes, homelabPackages, ... }:

# Coding agents on a workstation (the WSL distro, modules/wsl.nix): the shared agent-config (instructions, skills,
# prompt additions), delegate-mcp wired to the Bifrost gateway with a key of this client, the narsil-mcp code index
# and the rtk output filter. Setting it up: README.md.
let
  cfg = config.homelab.agents;
  agentConfig = inputs.agent-config;
  enhance = agentConfig.packages.${pkgs.stdenv.hostPlatform.system}.enhance-prompt;
  gateway = nodes.${cfg.gatewayHost}.config;
  json = pkgs.formats.json { };
  narsil = homelabPackages.narsil-mcp;
  # One index per project, kept on disk and shared by every narsil process (delegate-mcp's and Claude Code's).
  narsilArgs = "--git --call-graph --persist";

  # A model the gateway cannot serve fails only at run time, so the build checks each one: its provider exists on
  # `gatewayHost` and a key of that provider lists the model (or "*").
  gatewayModels = lib.filter (m: m != null)
    ([ cfg.delegate.defaultModel cfg.rewrite.model ] ++ cfg.delegate.fallbackModels ++ cfg.delegate.privateModels);
  served = model:
    let
      parts = lib.splitString "/" model;
      provider = gateway.homelab.bifrost.providers.${lib.head parts} or null;
      name = lib.concatStringsSep "/" (lib.tail parts);
    in
    provider != null && lib.any (k: lib.elem "*" k.models || lib.elem name k.models) (provider.keys or [ ]);

  # The wrapper holds the lab's values, the packages stay generic. A missing key file never stops a prompt: the
  # script skips the rewrite without a key.
  enhanceWrapper = pkgs.writeShellApplication {
    name = "enhance-prompt";
    text = lib.optionalString (cfg.rewrite.model != null) ''
      export AGENT_CONFIG_REWRITE_URL=${lib.escapeShellArg cfg.gateway}
      export AGENT_CONFIG_REWRITE_MODEL=${lib.escapeShellArg cfg.rewrite.model}
      if [ -r ${lib.escapeShellArg cfg.keyFile} ]; then
        AGENT_CONFIG_REWRITE_KEY=$(< ${lib.escapeShellArg cfg.keyFile})
        export AGENT_CONFIG_REWRITE_KEY
      fi
    '' + ''
      exec ${lib.getExe enhance} "$@"
    '';
  };

  delegateWrapper = pkgs.writeShellApplication {
    name = "delegate-mcp";
    text = ''
      export DELEGATE_BASE_URL=${lib.escapeShellArg cfg.gateway}
      export DELEGATE_API_KEY_FILE=${lib.escapeShellArg cfg.keyFile}
    '' + lib.optionalString (cfg.delegate.defaultModel != null) ''
      export DELEGATE_DEFAULT_MODEL=${lib.escapeShellArg cfg.delegate.defaultModel}
    '' + lib.optionalString (cfg.delegate.privateModels != [ ]) ''
      export DELEGATE_PRIVATE_MODELS=${lib.escapeShellArg (lib.concatStringsSep "," cfg.delegate.privateModels)}
    '' + lib.optionalString (cfg.delegate.fallbackModels != [ ]) ''
      export DELEGATE_FALLBACK_MODELS=${lib.escapeShellArg (lib.concatStringsSep "," cfg.delegate.fallbackModels)}
    '' + lib.optionalString cfg.codeIndex ''
      export DELEGATE_NARSIL_COMMAND=${lib.escapeShellArg "${lib.getExe narsil} ${narsilArgs}"}
    '' + ''
      exec ${lib.getExe homelabPackages.delegate-mcp} "$@"
    '';
  };

  # Skill name to store path, from agent-config: its own skills and the upstream ones it selects. Plain paths, so
  # no build at evaluation. A new skill shows up with the next `nix flake update agent-config`.
  skills = agentConfig.lib.skills;
in
{
  options.homelab.agents = {
    enable = lib.mkEnableOption "agent-config and delegate-mcp for the coding agents on this machine";
    user = lib.mkOption {
      type = lib.types.str;
      default = config.wsl.defaultUser;
      defaultText = lib.literalExpression "config.wsl.defaultUser";
      description = "User whose ~/.claude gets the skills.";
    };
    gatewayHost = lib.mkOption {
      type = lib.types.str;
      default = "llm";
      description = "Name of the host (modules/services/bifrost) that serves the gateway.";
    };
    gateway = lib.mkOption {
      type = lib.types.str;
      default = "http://${gateway.homelab.labs.address}:${toString gateway.homelab.bifrost.port}/v1";
      defaultText = lib.literalExpression "the labs address and port of `gatewayHost`, with /v1";
      description = "Base URL of the OpenAI-compatible gateway, with /v1. Models are named <provider>/<model>.";
    };
    anthropicBaseUrl = lib.mkOption {
      type = lib.types.str;
      default = "http://${gateway.homelab.labs.address}:${toString gateway.homelab.bifrost.port}/anthropic";
      defaultText = lib.literalExpression "the labs address and port of `gatewayHost`, with /anthropic";
      readOnly = true;
      description = ''
        Value of ANTHROPIC_BASE_URL for Claude Code on this machine (Anthropic API of the gateway). Set it in the
        shell or in ~/.claude/settings.json with ANTHROPIC_AUTH_TOKEN, this module sets neither: the key is a secret.
      '';
    };
    keyFile = lib.mkOption {
      type = lib.types.str;
      default = "/home/${cfg.user}/.config/agents/bifrost-key";
      defaultText = lib.literalExpression ''"/home/''${user}/.config/agents/bifrost-key"'';
      description = ''
        File with this client's gateway key (bifrost-key-<client> in the llm host's secrets, e.g. the workstation's),
        mode 600. The user writes it by hand: this machine has no sops key. delegate-mcp and the prompt rewrite read it at run time, so it never lands in the Nix store.
      '';
    };
    delegate = {
      # Qwen4 35B-A3B: strong for its price at tool use. The fallbacks: a free tier first, then a cheap paid model.
      # Each must be in a key's `models` on the gateway host (the assertion below).
      defaultModel = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = "openrouter/qwen/qwen4-35b-a3b";
        description = "Model delegate-mcp uses when the agent names none. null: the agent must name one.";
      };
      privateModels = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Models that stay in the lab. A `private` delegate call may use only these.";
      };
      fallbackModels = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ "openrouter/z-ai/glm-5.3:free" "openrouter/deepseek/deepseek-v4.1-flash" ];
        description = "Models delegate-mcp tries in order when the chosen one is rate limited or down.";
      };
    };
    codeIndex = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Install narsil-mcp and give delegate-mcp's agent its symbol tools.";
    };
    rtk = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Install rtk and a Claude Code hook that runs shell commands through it, for shorter output.";
    };
    rewrite.model = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Gateway model that rewrites each prompt. null: no rewrite, only the static additions.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = map
      (m: {
        assertion = served m;
        message = "homelab.agents: model ${m} is not served by the gateway on ${cfg.gatewayHost} (homelab.bifrost.providers there).";
      })
      gatewayModels;

    # python3: the scripts of the ui-ux-pro-max skill.
    environment.systemPackages = [ delegateWrapper enhanceWrapper pkgs.python3 ]
      ++ lib.optional cfg.codeIndex narsil
      ++ lib.optional cfg.rtk pkgs.rtk;
    # rtk asks for telemetry consent; this build has no endpoint, and the variable makes the answer no everywhere.
    # rtk looks for its hook only in ~/.claude/settings.json, not in the managed settings below, and otherwise adds
    # "No hook installed, run rtk init -g" to the output of every command it filters.
    environment.variables = lib.mkIf cfg.rtk { RTK_TELEMETRY_DISABLED = "1"; RTK_SUPPRESS_HOOK_WARNING = "1"; };

    # Claude Code reads managed settings and instructions from /etc/claude-code on Linux (its documented system-wide
    # paths: managed-settings.json and CLAUDE.md). Assumption, not checked against a running Claude Code. The user's
    # own settings keep working, managed ones only add the hook.
    # Each skill has a stable path the module owns (/etc/claude-code/skills/<name>, a link into the store), and the
    # user's ~/.claude/skills/<name> links to that. The /etc path never changes on an upgrade, so the plain `L`
    # (create only if missing, never replaces) is enough, and a skill directory or link the user already has is left
    # alone. `L+` would delete it.
    environment.etc = lib.mkMerge ([
      {
        "claude-code/managed-settings.json".source = json.generate "managed-settings.json" {
          hooks = {
            UserPromptSubmit = [{
              hooks = [{
                type = "command";
                command = "${lib.getExe enhanceWrapper} --format claude-hook";
                timeout = 15;
              }];
            }];
          } // lib.optionalAttrs cfg.rtk {
            # rtk rewrites a Bash command to its filtered form (git status to rtk git status); a command it does not
            # know runs as it is.
            PreToolUse = [{
              matcher = "Bash";
              hooks = [{ type = "command"; command = "${lib.getExe pkgs.rtk} hook claude"; }];
            }];
          };
        };
        "claude-code/CLAUDE.md".source = "${agentConfig}/AGENTS.md";
      }
    ] ++ lib.mapAttrsToList (name: path: { "claude-code/skills/${name}".source = path; }) skills);

    # `d` with a `:` mode sets the mode only when it makes the directory. An existing ~/.claude keeps the user's mode,
    # and the owner given is the user's own, so nothing changes there either.
    systemd.tmpfiles.rules = [
      "d /home/${cfg.user}/.claude :0700 ${cfg.user} users - -"
      "d /home/${cfg.user}/.claude/skills :0755 ${cfg.user} users - -"
    ] ++ map (name: "L /home/${cfg.user}/.claude/skills/${name} - - - - /etc/claude-code/skills/${name}")
      (lib.attrNames skills);
  };
}
