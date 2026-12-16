# Bifrost (modules/services/bifrost), one API for the model providers, on labs only. Open WebUI
# (modules/services/open-webui), chat at chat.peacocks.me through the edge, uses it as its only backend.
{
  system.stateVersion = "26.11";

  # Both only pass requests on, the models run elsewhere.
  homelab.vm = {
    cpus = 2;
    memory = "4GiB";
  };

  homelab.bifrost = {
    enable = true;
    secretsFile = ./secrets.yaml;
    providerKeys = [ "OPENROUTER_API_KEY" ];
    # One virtual key each (bifrost-key-<name> in secrets.yaml). Open WebUI on this host needs one too. Caps per
    # client are `budget` and `rateLimit` (the README, Budgets and rate limits), none yet.
    clients = {
      # The chat is for everyone signed in: OpenRouter only, never the subscription passthrough below.
      open-webui.providers = [ "openrouter" ];
      # Claude Code on the workstation: OpenRouter, and its own Claude subscription through `anthropic`.
      workstation.providers = [ "openrouter" "anthropic" ];
    };
    # The work zone, where Claude Code runs. Open WebUI on this host is let through anyway (127.0.0.1).
    # TODO(owner): list the workstation's real source address here (the WSL distro's address as the gateway sees it,
    # after the router/NAT). Until then its requests are refused (403) even with a valid key.
    allowedClients = [ "10.100.3.0/24" ];
    # Starting set, change freely: cheap models to take load off a Claude subscription. Clients ask for
    # openrouter/<model>, Claude Code maps its tiers to these with ANTHROPIC_DEFAULT_{OPUS,SONNET,HAIKU}_MODEL.
    providers.openrouter.keys = [{
      name = "default";
      value = "env.OPENROUTER_API_KEY";
      models = [ "qwen/qwen3-coder" "deepseek/deepseek-chat" "z-ai/glm-4.6" ];
    }];
    # No key of the lab: Bifrost passes Claude Code's own subscription login on to Anthropic (Authorization with an
    # sk-ant-oat token, from Claude Code, for a Claude model). Anthropic allows this for the user's own unmodified
    # Claude Code. Any other request to it has no credential and fails. Only `workstation` may use it.
    providers.anthropic.keys = [ ];
  };

  homelab.open-webui = {
    enable = true;
    url = "https://chat.peacocks.me";
    apiKeyFile = ./secrets.yaml;
    # Its own gateway key, the same secret Bifrost checks (clients above).
    apiKeySecret = "bifrost-key-open-webui";
  };
}
