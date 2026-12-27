# MCP servers that take untrusted input from the web (modules/services/mcp/README.md, Where servers run): pages
# and their scripts, any URL, any file. Kept apart from the ones holding tokens and keys (hosts/virtual/mcp-data), with
# nothing worth taking and no way into the lab, only the internet.
{
  # Headed browsers, a few sessions each with a display of its own, SearXNG and fetch.
  homelab.vm = {
    cpus = 4;
    # SearXNG and fetch, and a few browser sessions at 1.5G each (servers/playwright.nix).
    memory = "12GiB";
    # Its sessions can start again.
    oomPriority = 200;
  };

  homelab.mcp.servers = {
    # Library docs: text from the internet, so it is kept from the tokens and keys on mcp-data.
    context7 = { enable = true; public = true; profile = "web"; };
    fetch = { enable = true; public = true; profile = "web"; };
    # fetch reads the pages: searxng's own page reader is refused at the edge, so agents have one way to read a page.
    searxng = { enable = true; public = true; profile = "web"; edgeDeny = [ "web_url_read" ]; };
  };

  # The browsers: Switchboard's `playwright` kind, a browser and a display per session (servers/playwright.nix). This
  # VM is a remote runner of mcp-sandbox's Switchboard: it dials mcp-sandbox (`nix-config: labs: mcp-web to
  # mcp-sandbox`), and the sessions and their displays are in mcp-sandbox's portal (switchboard.peacocks.me). What reaches past the
  # browser is refused for every client.
  homelab.mcp.playwright = {
    enable = true;
    gateway = "mcp-sandbox";
  };

  # Its only secret: the runner's token, shared with rea (modules/services/switchboard/README.md, Secrets).

  system.stateVersion = "26.05";
}
