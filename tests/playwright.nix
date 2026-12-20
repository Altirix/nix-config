self:
{ lib, pkgs, ... }:

# The browsers as hosts/virtual/mcp-web runs them (servers/playwright.nix): Switchboard's `playwright` kind on a remote
# runner on `web` that dials the gateway on `gw` (mcp-sandbox on the real lab) over TLS. `client` stands in for the
# edge (it is in homelab.publish.proxies), which names the scope of each request. Each MCP session gets its own browser and display on `web`, the display reaches the
# gateway's portal as a WebSocket over the runner's connection, and its X socket is in the session's private /tmp
# only. Who reaches which port is the router's call, not tested here.
let
  page = pkgs.writeTextDir "index.html" "<title>mcp-test</title><p>Hello from client</p>";

  # In place of the sops ones (modules/services/switchboard/README.md, Secrets): the listener's self-signed
  # certificate and key, and the runner's token.
  tls = pkgs.runCommand "switchboard-runners-tls" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    mkdir $out
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 \
      -subj /CN=gw.labs.internal -addext subjectAltName=DNS:gw.labs.internal -keyout $out/key -out $out/cert
  '';
  token = "a-test-runner-token-of-at-least-32-characters";
in
{
  name = "playwright";

  # modules/services/switchboard takes Switchboard's module from the nix-packages input.
  node.specialArgs.inputs = self.inputs;

  defaults = {
    imports = [ self.inputs.sops-nix.nixosModules.sops ../modules/system/secrets.nix ];
    # As on the real host: modules/packages.nix.
    _module.args.homelabPackages = self.inputs.nix-packages.packages.x86_64-linux;
    # As on the real hosts: modules/virtual.nix and modules/default.nix.
    networking.nftables.enable = true;
    users.users.admin.isNormalUser = true;
  };

  nodes = {
    # The gateway and its portal. No kind of its own: the browsers come from `web`.
    gw = { nodes, ... }: {
      imports = [ ../modules/services/switchboard ];
      homelab.switchboard.gateway = {
        enable = true;
        secretsFile = pkgs.writeText "unused" "";
      };
      # curl picks IPv6 for the hosts file's names.
      homelab.publish.proxies = with nodes.client.networking; [ primaryIPAddress primaryIPv6Address ];
      sops.secrets = lib.mkForce { };
      services.switchboard.gateway = {
        runnersCertFile = lib.mkForce "/etc/switchboard-test/cert";
        runnersKeyFile = lib.mkForce "/etc/switchboard-test/key";
        runnerTokenFiles.web = lib.mkForce "/etc/switchboard-test/token";
        identityTokenFile = lib.mkForce "/etc/switchboard-test/identity";
      };
      # Above the free space that /readyz asks for (1 GiB).
      virtualisation.diskSize = 2048;
      environment.etc = {
        "switchboard-test/cert".source = "${tls}/cert";
        "switchboard-test/key".source = "${tls}/key";
        "switchboard-test/token".text = token;
        "switchboard-test/identity".text = "a-test-identity-secret-of-32-characters-or-more";
      };
    };

    web = { nodes, ... }: {
      imports = [ ../modules/services/mcp ];

      homelab.mcp.playwright = {
        enable = true;
        gateway = "gw";
      };
      sops.secrets = lib.mkForce { };
      services.switchboard.runner.remote = {
        tokenFile = lib.mkForce "/etc/switchboard-test/token";
        caFile = lib.mkForce "/etc/switchboard-test/cert";
      };
      environment.etc = {
        "switchboard-test/cert".source = "${tls}/cert";
        "switchboard-test/token".text = token;
      };
      networking.hosts.${nodes.gw.networking.primaryIPAddress} = [ "gw.labs.internal" ];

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
    let gw = nodes.gw.homelab.switchboard.gateway; in
    ''
      import json, shlex

      mcp = "http://gw:${toString gw.port}"
      portal = "http://gw:${toString gw.portalPort}"
      owner = "-H 'X-Forwarded-User: owner'"
      scope = None

      def navigate(path):
          """A session at path that stays open, with the project's scope: the page's text."""
          requests = [["tools/call", {"name": "browser_navigate", "arguments": {"url": "http://client/"}}]]
          headers = json.dumps({"X-Switchboard-Scope": scope})
          out = json.loads(client.succeed(
              f"MCP_CALL_KEEP=1 MCP_CALL_HEADERS={shlex.quote(headers)} mcp-call {mcp}{path} {shlex.quote(json.dumps(requests))}"))
          [r] = out["results"]
          text = "\n".join(c.get("text", "") for c in r["content"])
          assert not r.get("isError"), text
          return text

      start_all()
      client.wait_for_unit("nginx.service")
      gw.wait_for_unit("switchboard-gateway.service")
      gw.wait_for_open_port(${toString gw.port})
      web.wait_for_unit("switchboard-remote-runner.service")

      with subtest("the runner dials the gateway and opens no port"):
          # The runners check of /readyz passes once each runner is connected.
          gw.wait_until_succeeds("curl -sf http://127.0.0.1:${toString gw.port}/readyz", timeout=300)
          print(gw.succeed("curl -s 'http://127.0.0.1:${toString gw.port}/readyz?verbose'"))
          # A session of a remote kind starts once the gateway has probed it through the runner (HTTP 503 before).
          gw.wait_until_succeeds(
              "journalctl -u switchboard-gateway -o cat | grep '\"msg\":\"probe\"' | grep -q '\"kind\":\"playwright\"'",
              timeout=600,
          )
          web.fail("ss -ltnH | grep -v '127.0.0.1\\|\\[::1\\]' | grep -q .")

      with subtest("a project of the playwright kind, and its scope"):
          out = json.loads(client.succeed(
              f"curl -fsS {owner} -H 'X-Portal-Request: 1' -X POST -d '{{\"name\": \"research\", \"kind\": \"playwright\"}}' {portal}/api/v1/projects"))
          print(out)
          scope = out["scope"]["scope"]["name"]

      with subtest("no scope, no session: the gateway requires one"):
          code = client.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' -X POST -H 'Content-Type: application/json' -d '{{}}' {mcp}/research/mcp")
          assert code.strip() == "403", code

      for path in ["/research/mcp", "/research/firefox/mcp"]:
          with subtest(f"{path}: a browser on a display of the session's own"):
              try:
                  text = navigate(path)
                  assert "mcp-test" in text, text
              finally:
                  print(gw.succeed("journalctl -u 'switchboard-*' -o cat | tail -n 40"))
                  print(web.succeed("journalctl -u 'switchboard-*' -o cat | tail -n 60"))

      with subtest("the display in the portal"):
          _, body = client.execute(f"curl -s -w '\\n%{{http_code}}' {owner} {portal}/api/v1/sessions")
          body, _, code = body.rpartition("\n")
          assert code.strip() == "200", f"{code}: {body}"
          live = json.loads(body)
          print(live)
          ids = [s["session"] for s in live if s["kind"] == "playwright"]
          assert ids, live
          display = f"{portal}/gw/views/playwright/{ids[0]}/display"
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

      with subtest("the browsers run on web, not on gw"):
          web.succeed("pgrep -u mcp-playwright -f playwright")
          gw.fail("pgrep -f playwright-mcp")

      with subtest("sessions don't reach the gateway's runners port"):
          web.fail("runuser -u mcp-playwright -- ${pkgs.curl}/bin/curl -sS --max-time 5 -k https://gw.labs.internal:${toString gw.runnersPort}/")
    '';
}
