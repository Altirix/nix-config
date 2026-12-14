# LiteLLM (modules/services/litellm), one API for the model providers, on labs only. Open WebUI
# (modules/services/open-webui), chat at chat.peacocks.me through the edge, uses it as its only backend.
{ inputs, pkgs, ... }:
{
  system.stateVersion = "26.11";

  # Both only pass requests on, the models run elsewhere.
  homelab.vm = {
    cpus = 2;
    memory = "4GiB";
  };

  homelab.litellm = {
    enable = true;
    secretsFile = ./secrets.yaml;
    providerKeys = [ "OPENROUTER_API_KEY" ];
    # The work zone, where Claude Code runs. Open WebUI on this host is let through anyway.
    allowedClients = [ "10.100.3.0/24" ];
    models = import ./models.nix;
    # agent-config's additions on every request, for the clients that run no agent hook of their own.
    promptHook = {
      enable = true;
      package = inputs.agent-config.packages.${pkgs.stdenv.hostPlatform.system}.enhance-prompt;
    };
  };

  homelab.open-webui = {
    enable = true;
    url = "https://chat.peacocks.me";
    apiKeyFile = ./secrets.yaml;
  };
}
