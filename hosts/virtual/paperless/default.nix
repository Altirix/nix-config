# Paperless-ngx (modules/services/paperless), at docs.peacocks.me through the edge.
{
  system.stateVersion = "26.05";

  # OCR is CPU-bound.
  homelab.vm = {
    cpus = 4;
    memory = "4GiB";
  };

  homelab.paperless = {
    enable = true;
    url = "https://docs.peacocks.me";
    # Shared with the mcp-data VM, its Paperless MCP server uses it.
    mcpTokenFile = ../../../secrets/paperless.yaml;
  };
}
