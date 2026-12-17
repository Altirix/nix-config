# Bifrost (modules/services/bifrost), one API for the model providers, on labs only. Open WebUI
# (modules/services/open-webui), chat at chat.peacocks.me through the edge, uses it as its only backend.
{ nodes, ... }:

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
      # The chat is for everyone signed in: OpenRouter only.
      open-webui.providers = [ "openrouter" ];
      # Agents on the workstation: their worker models. A subscription CLI goes to its vendor directly, not here.
      # TODO(owner): a Claude Code passthrough (providers.anthropic with no keys) failed a local test with Bifrost
      # 2.3.2. Add "anthropic" here and that provider only after it works.
      workstation.providers = [ "openrouter" ];
      # The agents on dev (modules/services/code).
      dev.providers = [ "openrouter" ];
    };
    # The work zone, where Claude Code runs. Open WebUI on this host is let through anyway (127.0.0.1).
    # TODO(owner): list the workstation's real source address here (the WSL distro's address as the gateway sees it,
    # after the router/NAT). Until then its requests are refused (403) even with a valid key.
    allowedClients = [ "10.100.3.0/24" nodes.dev.config.homelab.labs.address ];
    # Starting set, change freely: cheap models to take load off a Claude subscription. Clients ask for
    # openrouter/<model>, Claude Code maps its tiers to these with ANTHROPIC_DEFAULT_{OPUS,SONNET,HAIKU}_MODEL.
    providers.openrouter.keys = [{
      name = "default";
      value = "env.OPENROUTER_API_KEY";
      models = [ "qwen/qwen3-coder" "deepseek/deepseek-chat" "z-ai/glm-4.6" ];
    }];
  };

  homelab.open-webui = {
    enable = true;
    url = "https://chat.peacocks.me";
    apiKeyFile = ./secrets.yaml;
    # Its own gateway key, the same secret Bifrost checks (clients above).
    apiKeySecret = "bifrost-key-open-webui";
  };
}
