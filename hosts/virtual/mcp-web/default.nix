# MCP servers that take untrusted input from the web (modules/services/mcp/README.md, Where servers run): pages
# and their scripts, any URL, any file. Kept apart from the ones holding tokens and keys (hosts/virtual/mcp), with
# nothing worth taking and no way into the lab, only the internet.
{
  system.stateVersion = "26.05";

  # Headed browsers, a few sessions each with a display of its own, and SearXNG.
  homelab.vm = {
    cpus = 4;
    # SearXNG and fetch, and up to 3 sessions per browser at 1.5G each (servers/playwright.nix).
    memory = "12GiB";
  };

  homelab.mcp.servers = {
    fetch = { enable = true; public = true; };
    searxng = { enable = true; public = true; };
  };

  # The playwrights, behind Switchboard: a browser and a display per session (servers/playwright.nix), the displays
  # in the portal (browser.peacocks.me). Public with the tools reaching past the browser refused at the edge: Node in
  # the server, files off the VM. Agents on the LAN (labs: agents to mcp-web) still have them.
  homelab.mcp.playwright.browsers = [ "chromium" "firefox" ];
}
