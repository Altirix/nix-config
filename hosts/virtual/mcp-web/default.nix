# MCP servers that take untrusted input from the web (modules/services/mcp/README.md, Where servers run): pages
# and their scripts, any URL, any file. Kept apart from the ones holding tokens and keys (hosts/virtual/mcp-data), with
# nothing worth taking and no way into the lab, only the internet.
{
  # Headed browsers, a few sessions each with a display of its own, and SearXNG.
  homelab.vm = {
    cpus = 4;
    # SearXNG and fetch, and up to 3 sessions per browser at 1.5G each (servers/playwright.nix).
    memory = "12GiB";
  };

  homelab.mcp.servers = {
    # Library docs: text from the internet, so it is kept from the tokens and keys on mcp-data.
    context7 = { enable = true; public = true; };
    fetch = { enable = true; public = true; };
    searxng = { enable = true; public = true; };
  };

  # The playwrights: a browser and a display per session (servers/playwright.nix). This VM is a remote runner of
  # mcp-sandbox's Switchboard: it dials mcp-sandbox (`nix-config: labs: mcp-web to mcp-sandbox`), and the sessions and their displays are in
  # mcp-sandbox's portal (switchboard.peacocks.me). What reaches past the browser is refused for every client.
  homelab.mcp.playwright = {
    gateway = "mcp-sandbox";
    browsers = [ "chromium" "firefox" ];
  };

  # Its only secret: the runner's token, shared with rea (modules/services/switchboard/README.md, Secrets).

  system.stateVersion = "26.05";
}
