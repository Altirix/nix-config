self:
{ lib, pkgs, ... }:

# modules/services/web as the edge hosts run it, in front of `backend` and reached from `client`: a `from` site serves
# what the backend publishes, an audited `mcpAuth` site lets in what Switchboard's hub opens, for an access token's
# user or a scope key, each only to its own locations, and an sso site sends browsers to sign in instead of proxying
# them. The issuers and the hub are stand-ins on the backend (web-backend.conf), nobody signs in.
let
  issuer = "http://backend:8090/oauth2/openid/mcp";

  # The secrets a host's secrets.yaml would hold, encrypted at build time to a key made then (web-secrets.sh).
  secrets = pkgs.runCommand "web-test-secrets"
    {
      nativeBuildInputs = [ pkgs.age pkgs.sops ];
      plain = builtins.toJSON {
        oauth2-proxy-cookie-secret = builtins.hashString "sha256" "web-test-cookie";
        # The sso site's client secret, keyed by client as homelab.sso.server's secretsFile is.
        edge-app = "web-test-client-secret";
      };
    }
    (builtins.readFile ./web-secrets.sh);

  # A signing key, its JWK set and access tokens, made at build time (web-tokens.py).
  tokens = pkgs.runCommand "web-test-tokens"
    { nativeBuildInputs = [ (pkgs.python3.withPackages (p: [ p.cryptography ])) ]; }
    "python3 ${./web-tokens.py} $out ${issuer}";

  names = [ "pub.test" "app.test" "tools.test" ];

  # The edge's identity secret, shared with the hub. In the store only in this test.
  identity = "web-test-identity-secret-0123456789";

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
          # The first test user by name, the second by its sub.
          names."00000000-0000-4000-8000-000000000001" = "alice";
        };
        sites = {
          pub = {
            domains = [ "pub.test" ];
            from = [ "backend" ];
          };
          # The backend's MCP server through agentgateway, and its files as Switchboard's projects would be. mcpAuth
          # needs https: ACME can't reach Let's Encrypt here, nginx serves the placeholder certificate it makes first.
          tools = {
            domains = [ "tools.test" ];
            https = true;
            from = [ "backend" ];
            audit = true;
            # Kanidm's client `mcp` at homelab.web.sso.issuer, by default. Its keys are a URL, fetched to a file
            # (mcp-jwks). The backend's server puts itself in the profile `clock`.
            mcpAuth = {
              profiles.clock = { };
              # /files/ stands in for Switchboard's projects.
              hub = {
                check = "http://backend:8095/_scope/check";
                prefix = "/files/";
                identityFile = "${pkgs.writeText "identity" identity}";
              };
            };
            # Low, to reach them in the test.
            limits."/time/mcp" = {
              requestsPerMinute = 10;
              maxBodySize = "1k";
            };
          };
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
        profile = "clock";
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
        appendHttpConfig = builtins.replaceStrings [ "@jwks@" "@identity@" ] [ "${tokens}/jwks.json" identity ]
          (builtins.readFile ./web-backend.conf);
      };
      networking.firewall.allowedTCPPorts = [ 8080 8081 8082 8090 8095 ];
    };

    client = { nodes, ... }: {
      environment.systemPackages = [ pkgs.curl ];
      networking.hosts.${nodes.edge.networking.primaryIPAddress} = names;
    };
  };

  testScript = { nodes, ... }: ''
    import json

    client_ip = "${nodes.client.networking.primaryIPAddress}"

    def token(name):
        return client.succeed(f"cat ${tokens}/{name}").strip()

    def get(url, *args):
        """Status, Location and body of one request from the client."""
        flags = " ".join(args)
        out = client.succeed(f"curl -ksS -o /tmp/body -D /tmp/headers -w '%{{http_code}} %{{redirect_url}}' {flags} '{url}'")
        status, _, location = out.partition(" ")
        return int(status), location, client.succeed("cat /tmp/body")

    def bearer(value):
        return f"-H 'Authorization: Bearer {value}'"

    start_all()
    backend.wait_for_unit("nginx.service")
    for port in (8080, 8081, 8082, 8090, 8095):
        backend.wait_for_open_port(port)
    edge.wait_for_unit("nginx.service")
    edge.wait_for_open_port(80)
    edge.wait_for_open_port(443)

    with subtest("from: what the backend publishes, at its address"):
        status, _, body = get("http://pub.test/files/a.txt")
        assert status == 200 and body.strip() == "published location /a.txt authorization=[] scope=[] user=[] identity=[] client=[]", (status, body)
        status, _, body = get("http://pub.test/anything")
        assert status == 200 and body.strip() == "published site /anything", (status, body)

    # An MCP initialize, the first request of every session.
    init = "-H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' --data @${initialize}"
    user, user2 = token("user"), token("user2")
    uid = "00000000-0000-4000-8000-000000000001"

    with subtest("mcpAuth: the issuer's keys are fetched, and agentgateway starts with them"):
        edge.wait_until_succeeds("test -s /var/lib/mcp-jwks/tools.json", timeout=300)
        edge.succeed("cmp <(${pkgs.jq}/bin/jq -S . ${tokens}/jwks.json) /var/lib/mcp-jwks/tools.json")
        edge.wait_for_unit("agentgateway.service")
        backend.wait_for_unit("mcp-time.service")
        backend.wait_for_open_port(${toString nodes.backend.homelab.mcp.servers.time.port})
        client.wait_until_succeeds(f"curl -ksf -o /dev/null {bearer(user)} {init} https://tools.test/time/mcp", timeout=300)

    with subtest("mcpAuth: new signing keys apply without a restart"):
        pid = edge.succeed("systemctl show -p MainPID --value agentgateway").strip()
        keys = "/var/lib/mcp-jwks/tools.json"
        edge.succeed(f"cp {keys} /tmp/keys.json && ${pkgs.jq}/bin/jq '.keys[].kid = \"rotated\"' /tmp/keys.json > {keys}.new && mv {keys}.new {keys}")
        client.wait_until_succeeds(f"test $(curl -ks -o /dev/null -w '%{{http_code}}' {bearer(user)} {init} https://tools.test/time/mcp) = 401", timeout=60)
        edge.succeed(f"cp /tmp/keys.json {keys}.new && mv {keys}.new {keys}")
        client.wait_until_succeeds(f"curl -ksf -o /dev/null {bearer(user)} {init} https://tools.test/time/mcp", timeout=60)
        assert edge.succeed("systemctl show -p MainPID --value agentgateway").strip() == pid

    with subtest("mcpAuth: the identity secret is in agentgateway's config at run time, not in the store"):
        edge.succeed("grep -q ${identity} /run/agentgateway/agentgateway.yaml")
        edge.succeed("test $(stat -c %a /run/agentgateway) = 700")
        edge.fail("grep -q ${identity} $(systemctl show -p ExecStart --value agentgateway | grep -o '/nix/store/[^ ]*agentgateway.yaml')")

    with subtest("mcpAuth: without a token, 401 and where to get one (RFC 9728)"):
        status, _, _ = get("https://tools.test/time/mcp", init)
        assert status == 401, status
        challenge = client.succeed("grep -i '^www-authenticate:' /tmp/headers")
        assert 'resource_metadata="https://tools.test/.well-known/oauth-protected-resource/time/mcp"' in challenge, challenge
        status, _, body = get("https://tools.test/.well-known/oauth-protected-resource/time/mcp")
        meta = json.loads(body)
        assert status == 200 and meta["resource"] == "https://tools.test/time/mcp", (status, meta)
        assert meta["authorization_servers"] == ["${issuer}"] and meta["scopes_supported"] == ["sb"], meta

    with subtest("mcpAuth: the hub opens a user's paths, and nothing else"):
        assert get("https://tools.test/time/mcp", init, bearer(user2))[0] == 200
        assert get("https://tools.test/files/a.txt", bearer(user2))[0] == 403
        assert get("https://tools.test/time/mcp", init, bearer(token("nosb")))[0] == 401
        assert get("https://tools.test/time/mcp", init, bearer(token("other")))[0] == 401
        assert get("https://tools.test/time/mcp", init, bearer(token("expired")))[0] == 401
        assert get("https://tools.test/time/mcp", init, bearer("not-a-token"))[0] == 401
        # A project: the check sees the path as asked, and the upstream gets the scope and the user from it, never
        # the token or the secret.
        status, _, body = get("https://tools.test/files/a.txt", bearer(user))
        assert status == 200, (status, body)
        assert body.strip() == f"published location /a.txt authorization=[] scope=[own] user=[{uid}] identity=[] client=[alice]", body
        backend.succeed("grep -qx /files/a.txt /var/log/nginx/scope.log")

    with subtest("mcpAuth: a profile's combined endpoint, with each tool after its endpoint"):
        status, _, _ = get("https://tools.test/clock/mcp", init, bearer(user))
        assert status == 200, status
        assert get("https://tools.test/clock/mcp", init, bearer(user2))[0] == 403

    with subtest("scope keys: the hub's check opens a key's paths, and names the scope"):
        assert get("https://tools.test/time/mcp", init, bearer("sbk_lab"))[0] == 200
        assert get("https://tools.test/clock/mcp", init, bearer("sbk_lab"))[0] == 200
        assert get("https://tools.test/time/mcp", init, bearer("sbk_none"))[0] == 403
        assert get("https://tools.test/time/mcp", init, bearer("sbk_unknown"))[0] == 401
        status, _, body = get("https://tools.test/files/a.txt", bearer("sbk_lab"))
        assert status == 200, (status, body)
        assert body.strip() == "published location /a.txt authorization=[] scope=[lab] user=[] identity=[] client=[scope:lab]", body

    with subtest("nobody names a scope or a user but the check"):
        forged = ("-H 'X-Switchboard-Scope: lab' -H 'X-MCP-Client: scope:lab' -H 'X-Switchboard-User: someone' "
                  "-H 'X-Switchboard-Identity: ${identity}' -H 'X-Switchboard-Grant: sb'")
        assert get("https://tools.test/time/mcp", init, forged)[0] == 401
        status, _, body = get("https://tools.test/files/a.txt", forged, bearer(user))
        assert status == 200 and f"scope=[own] user=[{uid}] identity=[] client=[alice]" in body, (status, body)
        status, _, body = get("https://tools.test/files/a.txt", forged, bearer("sbk_lab"))
        assert status == 200 and "scope=[lab] user=[] identity=[] client=[scope:lab]" in body, (status, body)

    with subtest("access log: each request, without the query string"):
        get("https://tools.test/files/b.txt?x=1", bearer("sbk_lab"))
        edge.wait_until_succeeds("journalctl -t nginx_access -o cat | grep -qF /files/b.txt")
        lines = edge.succeed("journalctl -t nginx_access -o cat").splitlines()
        hits = [r for r in map(json.loads, lines) if r["site"] == "tools.test" and r["path"] == "/files/b.txt"]
        assert [(r["client"], r["status"]) for r in hits] == [(client_ip, 200)], hits
        assert isinstance(hits[0]["duration"], float) and "x=1" not in json.dumps(hits), hits

    with subtest("agentgateway: its log and metrics name the client"):
        edge.wait_until_succeeds("journalctl -u agentgateway -o cat | grep -q '\"mcp.client\":\"scope:lab\"'")
        # A person by name where homelab.web.sso.names has them, else by the token's sub.
        edge.succeed("journalctl -u agentgateway -o cat | grep -q '\"mcp.client\":\"alice\"'")
        edge.succeed("journalctl -u agentgateway -o cat | grep -q '\"mcp.client\":\"00000000-0000-4000-8000-000000000002\"'")
        edge.succeed("${pkgs.curl}/bin/curl -sS -o /tmp/metrics http://127.0.0.1:15020/metrics")
        edge.succeed("grep -q 'client=\"scope:lab\"' /tmp/metrics")

    with subtest("limits: a client past its requests a minute gets an error, a large body 413"):
        out = [client.succeed(f"curl -ksS {bearer(user)} {init} https://tools.test/time/mcp") for _ in range(12)]
        assert any("rate limit exceeded" in o for o in out), out
        # Another client has a bucket of its own.
        assert "rate limit exceeded" not in client.succeed(f"curl -ksS {bearer('sbk_lab')} {init} https://tools.test/time/mcp")
        client.succeed("head -c 2048 /dev/zero | tr '\\0' x > /tmp/big")
        assert get("https://tools.test/time/mcp", f"{bearer(user)} --data @/tmp/big")[0] == 413
        edge.succeed("grep -q 'proxy_read_timeout 2m;' $(systemctl cat nginx | grep -o '/nix/store/[^ ]*nginx.conf' | head -n 1)")

    with subtest("probe: every audited endpoint lists its tools, and each hub answers, as Prometheus text"):
        edge.succeed("systemctl start mcp-probe.service")
        print(edge.succeed("cat /var/lib/mcp-probe/mcp.prom"))
        edge.succeed(
            "grep -qx 'mcp_probe_up{site=\"tools\",target=\"time\"} 1' /var/lib/mcp-probe/mcp.prom",
            "grep -qx 'mcp_probe_tools{site=\"tools\",target=\"time\"} [1-9][0-9]*' /var/lib/mcp-probe/mcp.prom",
            "grep -q '^mcp_probe_seconds{site=\"tools\",target=\"time\"} ' /var/lib/mcp-probe/mcp.prom",
            "grep -qx 'mcp_probe_hub_up{site=\"tools\",hub=\"backend:8095\"} 1' /var/lib/mcp-probe/mcp.prom",
        )
        edge.succeed("systemctl list-timers mcp-probe.timer | grep -q mcp-probe")
        # Its listener is agentgateway's own, without the sign-in. nginx never sends anything there.
        edge.succeed("journalctl -u agentgateway -o cat | grep -q '\"mcp.client\":\"mcp-probe\"'")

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
        status, location, _ = get("https://app.test/private", bearer(user))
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
