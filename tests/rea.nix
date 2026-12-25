self:
{ lib, pkgs, ... }:

# REA as hosts/virtual/mcp-sandbox runs it (homelab.mcp.rea): Switchboard's gateway and runner, driven from `client`, which
# stands in for the edge (it is in homelab.publish.proxies) and names each request's scope, as the edge's check does. Projects are made and samples uploaded in the portal,
# each MCP session gets its own REA in a unit of its own, and sessions reach neither another project's samples nor
# the gateway over loopback. KiCad has a project there too, with its API server as a sidecar. rea-migrate moves the
# old layout over. No relay: the push is Switchboard's own VM test.
let
  hello = lib.getExe pkgs.hello;
in
{
  name = "rea";

  # modules/services/switchboard takes Switchboard's module from the nix-packages input.
  node.specialArgs.inputs = self.inputs;

  nodes = {
    rea = { nodes, ... }: {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/system/secrets.nix
        ../modules/services/mcp
      ];
      # As on the real host: modules/packages.nix.
      _module.args.homelabPackages = self.inputs.nix-packages.packages.x86_64-linux;

      homelab.mcp.rea = {
        enable = true;
        dynamic = true;
        firmware = true;
        memoryMax = "3G";
      };
      # KiCad shares REA's gateway, as on the real host.
      homelab.mcp.kicad.enable = true;
      # curl picks IPv6 for the hosts file's names.
      homelab.publish.proxies = with nodes.client.networking; [ primaryIPAddress primaryIPv6Address ];
      # A test secret in place of the sops one (secrets/switchboard-mcp-sandbox.yaml).
      homelab.switchboard.gateway.secretsFile = pkgs.writeText "unused" "";
      # The name that `client` uses for the portal.
      homelab.switchboard.gateway.publicNames = [ "rea" ];
      sops.secrets = lib.mkForce { };
      services.switchboard.gateway = {
        relaySecretFile = lib.mkForce "/etc/switchboard-test/relay-secret";
      };
      environment.etc = {
        "switchboard-test/relay-secret".text = "a-test-secret-of-32-characters!!";
      };

      # As on the real host: modules/virtual.nix and modules/default.nix.
      networking.nftables.enable = true;
      users.users.admin.isNormalUser = true;

      # Each session's Ghidra takes a 2G heap, the JVMs are slow without KVM; then a KiCad.
      virtualisation.memorySize = 8192;
      virtualisation.cores = 4;
      virtualisation.diskSize = 4096;
    };

    client = {
      environment.systemPackages = [
        pkgs.curl
        (pkgs.writers.writePython3Bin "mcp-call" { flakeIgnore = [ "E501" ]; } (builtins.readFile ./mcp-call.py))
      ];
    };
  };

  testScript = { nodes, ... }: ''
    import json, shlex

    mcp = "http://rea:${toString nodes.rea.homelab.switchboard.gateway.port}"
    portal = "http://rea:${toString nodes.rea.homelab.switchboard.gateway.portalPort}"
    state = "${nodes.rea.services.switchboard.gateway.settings.stateDir}"
    owner = "-H 'X-Forwarded-User: owner' -H 'X-Portal-Request: 1'"
    # Each project's scope, from the portal: the gateway requires one on each request.
    scopes = {}

    def add_project(name, kind):
        out = json.loads(client.succeed(
            f"curl -fsS {owner} -X POST -d '{{\"name\": \"{name}\", \"kind\": \"{kind}\"}}' {portal}/api/v1/projects"))
        scopes[name] = out["scope"]["scope"]["name"]

    def call(project, calls, keep=False):
        """One session on a project, with its scope: [(tool, arguments)] -> the results' text and isError."""
        requests = [["tools/call", {"name": t, "arguments": a}] for t, a in calls]
        headers = json.dumps({"X-Switchboard-Scope": scopes[project]})
        out = json.loads(client.succeed(
            f"{'MCP_CALL_KEEP=1 ' * keep}MCP_CALL_HEADERS={shlex.quote(headers)} mcp-call {mcp}/{project}/mcp {shlex.quote(json.dumps(requests))}"))
        return [("\n".join(c.get("text", "") for c in r["content"]), r.get("isError", False)) for r in out["results"]]

    def sample(project, name):
        return f"{state}/projects/{project}/samples/{name}"

    start_all()
    rea.wait_for_unit("switchboard-gateway.service")
    rea.wait_for_unit("switchboard-runner.service")
    rea.wait_for_open_port(${toString nodes.rea.homelab.switchboard.gateway.port})
    # A session of a kind starts once the gateway has probed it through the runner (HTTP 503 before).
    for kind in ["rea", "rea-scratch", "kicad"]:
        rea.wait_until_succeeds(
            f"journalctl -u switchboard-gateway -o cat | grep -q '\"level\":\"INFO\",\"msg\":\"probe\",\"kind\":\"{kind}\"'",
            timeout=600,
        )

    with subtest("projects and samples in the portal"):
        for p in ["alpha", "beta"]:
            add_project(p, "rea")
        # The scratch kind is one project of its own, opened by a scope made for it.
        client.succeed(f"curl -fsS {owner} -X POST -d '{{\"name\": \"scratch\", \"members\": [{{\"host\": \"rea\", \"project\": \"rea-scratch\"}}], \"profiles\": []}}' {portal}/api/v1/scopes")
        scopes["rea-scratch"] = "scratch"
        client.succeed(f"curl -fsS {owner} -X PUT --data-binary @${hello} {portal}/api/v1/projects/alpha/samples/hello")
        client.succeed(f"curl -fsS {owner} -X PUT --data-binary @${hello} {portal}/api/v1/projects/beta/samples/hello")
        # Only from the edge, and only with a signed-in user.
        client.fail(f"curl -fsS -X POST -H 'X-Portal-Request: 1' -d '{{\"name\": \"gamma\", \"kind\": \"rea\"}}' {portal}/api/v1/projects")
        rea.fail("runuser -u admin -- ${pkgs.curl}/bin/curl -fsS --max-time 5 -H 'X-Forwarded-User: x' "
                 "http://rea:${toString nodes.rea.homelab.switchboard.gateway.portalPort}/api/v1/projects")

    try:
        with subtest("a session per agent"):
            [(text, err)] = call("alpha", [("open_binary", {"path": sample("alpha", "hello")})])
            assert not err and '"format":"elf"' in text, text
            # A new session starts with nothing open, not the first one's target.
            [(text, err)] = call("alpha", [("binary_session", {})])
            assert not err and '"open":false' in text, text
            [(text, err)] = call("alpha", [("samples_list", {})])
            assert not err and "hello" in text, text

        with subtest("rizin and objdump"):
            [(text, err)] = call("alpha", [("execute_rizin_command", {"path": sample("alpha", "hello"), "command": "aei; aeim; ar"})])
            assert not err and "rip" in text, text
            [(text, err)] = call("alpha", [("inspect_with_objdump", {"path": sample("alpha", "hello"), "operation": "file_headers"})])
            assert not err and "elf64" in text, text

        with subtest("no scope, or another project's, gets 403"):
            for scope in ["", f"-H 'X-Switchboard-Scope: {scopes['beta']}'"]:
                code = client.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' -X POST {scope} -H 'Content-Type: application/json' -d '{{}}' {mcp}/alpha/mcp")
                assert code.strip() == "403", code

        with subtest("projects can't see each other"):
            [(text, err)] = call("alpha", [("open_binary", {"path": sample("beta", "hello")})])
            assert err, text
            [(text, err)] = call("beta", [("open_binary", {"path": sample("beta", "hello")})])
            assert not err, text

        with subtest("scratch kind"):
            [(text, err)] = call("rea-scratch", [("binary_session", {})])
            assert not err, text

        with subtest("kicad: a project made in the portal, its files, a shell and KiCad's API"):
            add_project("board", "kicad")
            # The session stays open: its end waits minutes for a relay to push its work, and there is none here.
            out = call("board", [
                ("file_write", {"path": "notes.md", "content": "first\n"}),
                ("file_read", {"path": "notes.md"}),
                ("file_read", {"path": "../../../etc/passwd"}),
                ("shell_run", {"command": "kicad-cli version && ngspice -v >/dev/null && echo shell-ok"}),
                # KiCad's API needs an open board, the new project's.
                ("kicad_create_new_project", {"path": ".", "name": "demo"}),
                ("kicad_ipc", {"command": "GetVersion"}),
            ], keep=True)
            for text, _ in out:
                print(f"kicad: {text[:300]!r}")
            assert [err for _, err in out] == [False, False, True, False, False, False], out
            assert "first" in out[1][0] and "shell-ok" in out[3][0] and '"major": 10' in out[5][0], out
    finally:
        print(rea.succeed("journalctl -u 'switchboard-*' -u 'run-*' -o cat | tail -n 60"))

    with subtest("sessions don't reach the gateway over loopback"):
        for port in [${lib.concatMapStringsSep ", " toString (with nodes.rea.homelab.switchboard.gateway; [ port relayPort portalPort ])}]:
            rea.fail(f"runuser -u ${nodes.rea.services.switchboard.runner.user} -- ${pkgs.curl}/bin/curl -sS --max-time 5 http://127.0.0.1:{port}/")

    with subtest("rea-migrate"):
        rea.succeed(
            "mkdir -p /var/lib/rea/old1/samples /var/lib/rea/old1/shared/evidence",
            "cp ${hello} /var/lib/rea/old1/samples/hello",
            "echo note > /var/lib/rea/old1/shared/evidence/n.md",
        )
        rea.succeed("rea-migrate old1=https://github.com/example/old1 >&2")
        rea.succeed(f"cmp ${hello} {sample('old1', 'hello')}")
        rea.succeed("test -s /var/lib/rea/legacy/old1/shared/evidence/n.md && test ! -e /var/lib/rea/old1")
        out = client.succeed(f"curl -fsS {owner} {portal}/api/v1/projects")
        assert '"repo":"https://github.com/example/old1"' in out, out
        # Again: nothing left to move, nothing breaks.
        rea.succeed("rea-migrate >&2")
  '';
}
