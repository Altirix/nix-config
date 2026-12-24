self:
{ lib, pkgs, ... }:

# modules/services/web as the edge hosts run it, in front of `backend` and reached from `client`: a tokens site lets
# only its clients through and names them, a `from` site serves what the backend publishes, an audited site with
# profiles lets each client reach only its own locations (nginx and agentgateway both), and an sso site sends
# browsers to sign in instead of proxying them. The issuer is a stand-in (web-backend.conf), nobody signs in.
let
  # Tokens are 64 hex, like the real ones.
  token = client: builtins.hashString "sha256" "web-test-${client}";

  # The secrets a host's secrets.yaml would hold, encrypted at build time to a key made then (web-secrets.sh).
  secrets = pkgs.runCommand "web-test-secrets"
    {
      nativeBuildInputs = [ pkgs.age pkgs.sops ];
      plain = builtins.toJSON {
        api-token-laptop = token "laptop";
        api-token-phone = token "phone";
        tools-token-laptop = token "laptop";
        tools-token-phone = token "phone";
        oauth2-proxy-cookie-secret = builtins.hashString "sha256" "web-test-cookie";
        # The sso site's client secret, keyed by client as homelab.sso.server's secretsFile is.
        edge-app = "web-test-client-secret";
      };
    }
    (builtins.readFile ./web-secrets.sh);

  names = [ "api.test" "pub.test" "app.test" "tools.test" ];

  initialize = pkgs.writeText "initialize.json" (builtins.toJSON {
    jsonrpc = "2.0";
    id = 1;
    method = "initialize";
    params = {
      protocolVersion = "2025-06-18";
      capabilities = { };
      clientInfo = { name = "curl"; version = "0"; };
    };
  });
in
{
  name = "web";

  # modules/services/mcp takes Switchboard's module (REA) from the nix-packages input.
  node.specialArgs.inputs = self.inputs;

  nodes = {
    edge = { nodes, ... }: {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/services/monitoring
        ../modules/services/web
      ];
      # As on the real host: modules/packages.nix.
      _module.args.homelabPackages = self.inputs.nix-packages.packages.x86_64-linux;

      sops = {
        defaultSopsFile = "${secrets}/secrets.yaml";
        # sops-nix refuses a key in the store, it's copied out before the secrets are set up.
        age.keyFile = "/run/web-test-age-key";
        # The file is built, not in the source, so it can't be read at evaluation.
        validateSopsFiles = false;
      };
      system.activationScripts = {
        webTestAgeKey = lib.stringAfter [ "specialfs" ] "install -m 600 ${secrets}/key.txt /run/web-test-age-key";
        setupSecrets.deps = [ "webTestAgeKey" ];
      };

      homelab.web = {
        enable = true;
        probe.enable = true;
        sso = {
          issuer = "http://backend:8090/oauth2/openid/";
          secretsFile = "${secrets}/secrets.yaml";
        };
        sites = {
          api = {
            domains = [ "api.test" ];
            tokens = [ "laptop" "phone" ];
            locations."/echo/" = "http://${nodes.backend.networking.primaryIPAddress}:8080/";
          };
          pub = {
            domains = [ "pub.test" ];
            from = [ "backend" ];
          };
          # The backend's MCP server through agentgateway, and its files: each client only its profile's.
          tools = {
            domains = [ "tools.test" ];
            from = [ "backend" ];
            audit = true;
            profiles = {
              time = [ "/time/*" ];
              files = [ "/files/" ];
            };
            tokens = {
              laptop = [ "time" ];
              phone = [ "files" ];
            };
            # Low, to reach them in the test.
            limits."/time/mcp" = {
              requestsPerMinute = 10;
              maxBodySize = "1k";
            };
          };
          # sso needs https: ACME can't reach Let's Encrypt here, nginx serves the placeholder certificate it makes first.
          app = {
            domains = [ "app.test" ];
            https = true;
            sso = true;
            upstream = "http://${nodes.backend.networking.primaryIPAddress}:8080";
          };
        };
      };
    };

    backend = { config, ... }: {
      imports = [
        # The mcp module's presets declare sops secrets and backups, unused here.
        self.inputs.sops-nix.nixosModules.sops
        ../modules/system/secrets.nix
        ../modules/services/mcp
        # Only the address from modules/networking/labs.nix, whose routes are for incus, not the test network.
        { options.homelab.labs.address = lib.mkOption { type = lib.types.str; }; }
      ];
      _module.args.homelabPackages = self.inputs.nix-packages.packages.x86_64-linux;
      networking.nftables.enable = true;
      users.users.admin.isNormalUser = true;

      # Published at /time/mcp, an MCP endpoint for the audited site.
      homelab.mcp.servers.time = {
        enable = true;
        public = true;
      };

      homelab.labs.address = config.networking.primaryIPAddress;
      homelab.publish = {
        locations."/files/" = {
          port = 8081;
          path = "/";
        };
        upstream.port = 8082;
      };

      services.nginx = {
        enable = true;
        appendHttpConfig = builtins.readFile ./web-backend.conf;
      };
      networking.firewall.allowedTCPPorts = [ 8080 8081 8082 8090 ];
    };

    client = { nodes, ... }: {
      environment.systemPackages = [ pkgs.curl ];
      networking.hosts.${nodes.edge.networking.primaryIPAddress} = names;
    };
  };

  testScript = { nodes, ... }: ''
    import json

    laptop = "${token "laptop"}"
    phone = "${token "phone"}"
    client_ip = "${nodes.client.networking.primaryIPAddress}"

    def get(url, *args):
        """Status, Location and body of one request from the client."""
        flags = " ".join(args)
        out = client.succeed(f"curl -ksS -o /tmp/body -w '%{{http_code}} %{{redirect_url}}' {flags} '{url}'")
        status, _, location = out.partition(" ")
        return int(status), location, client.succeed("cat /tmp/body")

    start_all()
    backend.wait_for_unit("nginx.service")
    for port in (8080, 8081, 8082, 8090):
        backend.wait_for_open_port(port)
    edge.wait_for_unit("nginx.service")
    edge.wait_for_open_port(80)
    edge.wait_for_open_port(443)

    with subtest("tokens: no token, no upstream"):
        assert get("http://api.test/echo/hello")[0] == 401
        assert get("http://api.test/echo/hello", "-H 'Authorization: Bearer nope'")[0] == 401
        # The right token without its scheme is no token either.
        assert get("http://api.test/echo/hello", f"-H 'Authorization: {laptop}'")[0] == 401
        backend.fail("grep -q /hello /var/log/nginx/backend.log")

    with subtest("tokens: a client's token reaches the backend, which never sees it"):
        status, _, body = get("http://api.test/echo/hello?x=1", f"-H 'Authorization: Bearer {laptop}'")
        assert status == 200, (status, body)
        assert body.strip() == "direct /hello?x=1 authorization=[] user=[]", body
        assert get("http://api.test/echo/other", f"-H 'Authorization: Bearer {phone}'")[0] == 200

    with subtest("tokens: the access log names the client, in JSON, without the query string"):
        def access(path):
            """The access log's requests to `path` on api.test, each line a JSON object (access-log.conf)."""
            lines = edge.succeed("journalctl -t nginx_access -o cat").splitlines()
            return [r for r in map(json.loads, lines) if r["site"] == "api.test" and r["path"] == path]

        edge.wait_until_succeeds("journalctl -t nginx_access -o cat | grep -qF /echo/other")
        ok = [r for r in access("/echo/hello") if r["status"] == 200]
        assert [(r["client"], r["user"], r["method"]) for r in ok] == [(client_ip, "laptop", "GET")], ok
        assert isinstance(ok[0]["duration"], float) and "x=1" not in json.dumps(ok), ok
        assert [r["user"] for r in access("/echo/other")] == ["phone"]
        # The refused requests name nobody.
        refused = [r for r in access("/echo/hello") if r["status"] != 200]
        assert len(refused) == 3 and all(r["status"] == 401 and r["user"] == "" for r in refused), refused

    with subtest("from: what the backend publishes, at its address"):
        status, _, body = get("http://pub.test/files/a.txt")
        assert status == 200 and body.strip() == "published location /a.txt", (status, body)
        status, _, body = get("http://pub.test/anything")
        assert status == 200 and body.strip() == "published site /anything", (status, body)

    # An MCP initialize, the first request of every session.
    init = "-H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' --data @${initialize}"

    with subtest("profiles: each client reaches only its own locations"):
        edge.wait_for_unit("agentgateway.service")
        backend.wait_for_unit("mcp-time.service")
        backend.wait_for_open_port(${toString nodes.backend.homelab.mcp.servers.time.port})
        client.wait_until_succeeds(f"curl -sf -o /dev/null -H 'Authorization: Bearer {laptop}' {init} http://tools.test/time/mcp", timeout=300)
        assert get("http://tools.test/time/mcp", init, f"-H 'Authorization: Bearer {phone}'")[0] == 403
        assert get("http://tools.test/time/mcp", init)[0] == 401
        assert get("http://tools.test/files/a.txt", f"-H 'Authorization: Bearer {phone}'")[0] == 200
        assert get("http://tools.test/files/a.txt", f"-H 'Authorization: Bearer {laptop}'")[0] == 403

    with subtest("profiles: agentgateway refuses a client nginx should have stopped"):
        def gateway(user):
            return edge.succeed(f"${pkgs.curl}/bin/curl -sS -o /dev/null -w '%{{http_code}}' {user} {init} http://127.0.0.1:15100/time/mcp")
        assert gateway("-H 'X-Web-User: laptop'") == "200"
        assert gateway("-H 'X-Web-User: phone'") == "403", gateway("-H 'X-Web-User: phone'")
        assert gateway("") == "403", gateway("")

    with subtest("limits: a client past its requests a minute gets an error, a large body 413"):
        out = [edge.succeed(f"${pkgs.curl}/bin/curl -sS -H 'X-Web-User: laptop' {init} http://127.0.0.1:15100/time/mcp")
               for _ in range(12)]
        assert any("rate limit exceeded" in o for o in out), out
        client.succeed("head -c 2048 /dev/zero | tr '\\0' x > /tmp/big")
        assert get("http://tools.test/time/mcp", f"-H 'Authorization: Bearer {laptop}' --data @/tmp/big")[0] == 413
        edge.succeed("grep -q 'proxy_read_timeout 2m;' $(systemctl cat nginx | grep -o '/nix/store/[^ ]*nginx.conf' | head -n 1)")

    with subtest("probe: every audited endpoint lists its tools, as Prometheus text"):
        edge.succeed("systemctl start mcp-probe.service")
        print(edge.succeed("cat /var/lib/mcp-probe/mcp.prom"))
        edge.succeed(
            "grep -qx 'mcp_probe_up{site=\"tools\",target=\"time\"} 1' /var/lib/mcp-probe/mcp.prom",
            "grep -qx 'mcp_probe_tools{site=\"tools\",target=\"time\"} [1-9][0-9]*' /var/lib/mcp-probe/mcp.prom",
            "grep -q '^mcp_probe_seconds{site=\"tools\",target=\"time\"} ' /var/lib/mcp-probe/mcp.prom",
        )
        edge.succeed("systemctl list-timers mcp-probe.timer | grep -q mcp-probe")

    with subtest("sso: plain HTTP goes to https"):
        status, location, _ = get("http://app.test/private")
        assert status == 301 and location == "https://app.test/private", (status, location)

    with subtest("sso: no session, sent to sign in and not proxied"):
        # oauth2-proxy exits until the issuer answers, and restarts.
        edge.wait_for_unit("oauth2-proxy-app.service")
        client.wait_until_succeeds("curl -ksS -o /dev/null -w '%{http_code}' https://app.test/private | grep -qx 302", timeout=300)
        status, location, _ = get("https://app.test/private")
        assert (status, location) == (302, "https://app.test/oauth2/start?rd=/private"), (status, location)
        # A bearer token never stands in for a session.
        status, location, _ = get("https://app.test/private", f"-H 'Authorization: Bearer {laptop}'")
        assert status == 302 and "/oauth2/start" in location, (status, location)
        backend.fail("grep -q /private /var/log/nginx/backend.log")

    with subtest("sso: sign-in goes to the issuer with the site's own client"):
        status, location, _ = get("https://app.test/oauth2/start?rd=/private")
        assert status == 302, (status, location)
        assert location.startswith("http://backend:8090/oauth2/openid/edge-app/authorize?"), location
        assert "client_id=edge-app" in location, location
        assert "redirect_uri=https%3A%2F%2Fapp.test%2Foauth2%2Fcallback" in location, location
        assert "code_challenge_method=S256" in location, location
  '';
}
