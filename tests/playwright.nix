self:
{ lib, pkgs, ... }:

# The playwrights as hosts/virtual/mcp-web runs them (servers/playwright.nix): Switchboard's gateway and runner,
# driven from `client`, which stands in for the edge (it is in homelab.publish.proxies). Each MCP session gets its
# own browser and display, the display reaches the portal's noVNC as a WebSocket, and its X socket is in the
# session's private /tmp only. Who reaches which port is the router's call, not tested here.
let
  page = pkgs.writeTextDir "index.html" "<title>mcp-test</title><p>Hello from client</p>";
in
{
  name = "playwright";

  # modules/services/switchboard takes Switchboard's module from the nix-packages input.
  node.specialArgs.inputs = self.inputs;

  nodes = {
    web = { nodes, ... }: {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/system/secrets.nix
        ../modules/services/mcp
      ];
      # As on the real host: modules/packages.nix.
      _module.args.homelabPackages = self.inputs.nix-packages.packages.x86_64-linux;

      homelab.mcp.playwright.browsers = [ "chromium" "firefox" ];
      homelab.publish.proxies = [ nodes.client.networking.primaryIPAddress ];

      # As on the real host: modules/virtual.nix and modules/default.nix.
      networking.nftables.enable = true;
      users.users.admin.isNormalUser = true;

      # Two browsers and their displays; slow without KVM.
      virtualisation.memorySize = 6144;
      virtualisation.cores = 4;
      virtualisation.diskSize = 4096;
    };

    # The agent and the owner, and a web page for the browsers.
    client = {
      environment.systemPackages = [
        pkgs.curl
        (pkgs.writers.writePython3Bin "mcp-call" { flakeIgnore = [ "E501" ]; } (builtins.readFile ./mcp-call.py))
      ];
      services.nginx = {
        enable = true;
        virtualHosts.default.root = page;
      };
      networking.firewall.allowedTCPPorts = [ 80 ];
    };
  };

  testScript = { nodes, ... }:
    let gw = nodes.web.homelab.switchboard.gateway; in
    ''
      import json, shlex

      mcp = "http://web:${toString gw.port}"
      portal = "http://web:${toString gw.portalPort}"
      owner = "-H 'X-Forwarded-User: owner'"

      def navigate(kind):
          """A session on kind that stays open: the page's text."""
          requests = [["tools/call", {"name": "browser_navigate", "arguments": {"url": "http://client/"}}]]
          out = json.loads(client.succeed(f"MCP_CALL_KEEP=1 mcp-call {mcp}/{kind}/mcp {shlex.quote(json.dumps(requests))}"))
          [r] = out["results"]
          text = "\n".join(c.get("text", "") for c in r["content"])
          assert not r.get("isError"), text
          return text

      start_all()
      client.wait_for_unit("nginx.service")
      web.wait_for_unit("switchboard-gateway.service")
      web.wait_for_unit("switchboard-runner.service")
      web.wait_for_open_port(${toString gw.port})

      for kind in ["playwright-chromium", "playwright-firefox"]:
          with subtest(f"{kind}: a browser on a display of the session's own"):
              try:
                  text = navigate(kind)
                  assert "mcp-test" in text, text
              finally:
                  print(web.succeed("journalctl -u 'switchboard-*' -o cat | tail -n 60"))

      with subtest("the display in the portal"):
          live = json.loads(client.succeed(f"curl -sf {owner} {portal}/api/v1/sessions"))
          print(live)
          ids = [s["session"] for s in live if s["kind"] == "playwright-chromium"]
          assert ids, live
          display = f"{portal}/web/views/playwright-chromium/{ids[0]}/display"
          client.succeed(f"curl -sf {owner} -o /tmp/vnc.html {display}/vnc.html", "grep -q noVNC /tmp/vnc.html")
          upgrade = (f"curl -s --http1.1 -i -N --max-time 5 {owner} -H 'Origin: {portal}' -H 'Connection: Upgrade' "
                     f"-H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' "
                     f"{display}/websockify")
          out = client.execute(upgrade)[1]
          assert "101" in out.splitlines()[0], out
          # Not from another site.
          out = client.execute(upgrade.replace(f"Origin: {portal}", "Origin: http://evil.example"))[1]
          assert "101" not in out.splitlines()[0], out

      with subtest("X only on the session's own socket"):
          # No abstract socket and no TCP for another session or user to open.
          web.fail("grep -q '@/tmp/.X11-unix/' /proc/net/unix")
          web.fail("ss -ltn | grep -q ':60[0-9][0-9] '")
          web.fail("test -e /tmp/.X11-unix/X1")

      with subtest("sessions don't reach the gateway over loopback"):
          for port in [${lib.concatMapStringsSep ", " toString [ gw.port gw.portalPort ]}]:
              web.fail(f"runuser -u mcp-playwright-chromium -- ${pkgs.curl}/bin/curl -sS --max-time 5 http://127.0.0.1:{port}/")
    '';
}
