self:
{ lib, pkgs, ... }:

# Every MCP server hosts/virtual/mcp-data and mcp-web enable, run by the real module on one VM, each initialized and its
# tools listed over streamable HTTP from `client`. Who reaches which port is the router's call, not tested here.
# The VMs have no internet, so tools are only called where they stay on the test network.
let
  servers = host: lib.filterAttrs (_: s: s.enable) self.nixosConfigurations.${host}.config.homelab.mcp.servers;
  enabled = lib.attrNames (servers "mcp-data" // servers "mcp-web");
  # And a memory namespace of the test's own, beside the default graph.
  checked = enabled ++ lib.optional (lib.elem "memory" enabled) "memory-t";

  # Servers whose keys are the host's sops secrets, which the test VM can't decrypt: stand-ins instead. They start
  # and list their tools without reaching their API (no internet here).
  standIns = lib.filterAttrs (name: _: lib.elem name enabled) {
    paperless = {
      PAPERLESS_URL = "http://192.0.2.1:8000";
      PAPERLESS_PUBLIC_URL = "https://paperless.example";
      PAPERLESS_API_KEY = "test";
    };
    digikey = {
      DIGIKEY_CLIENT_ID = "test";
      DIGIKEY_CLIENT_SECRET = "test";
    };
  };

  # A tool each server must list.
  tools = {
    nixos = "nix";
    context7 = "resolve-library-id";
    fetch = "fetch";
    time = "get_current_time";
    memory = "read_graph";
    memory-t = "read_graph";
    searxng = "searxng_web_search";
    # Its catalog can't be downloaded here, the server still starts and lists its tools.
    jlcpcb = "jlcpcb_search_components";
    fdfdb = "search_part_number";
    paperless = "search_documents";
    digikey = "search_products";
    router = "export_info";
  };

  page = pkgs.writeTextDir "index.html" "<html><head><title>mcp-test</title></head><body><h1>Hello from client</h1></body></html>";
in
{
  name = "mcp";

  # modules/services/mcp takes Switchboard's module from the nix-packages input.
  node.specialArgs.inputs = self.inputs;

  nodes = {
    mcp = {
      # The paperless preset declares sops secrets, sops itself stays unused with them off.
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/system/secrets.nix
        ../modules/services/mcp
      ];
      # As on the real host: modules/packages.nix.
      _module.args.homelabPackages = self.inputs.nix-packages.packages.x86_64-linux;

      homelab.mcp.servers = lib.genAttrs enabled (_: { enable = true; }) // {
        # The page it fetches is on the test network, a private address the server refuses by default.
        fetch = { enable = true; args = [ "--allow-private-ips" ]; };
      } // lib.mapAttrs
        (_: env: {
          enable = true;
          environment = lib.mkForce env;
          environmentFile = lib.mkForce null;
        })
        standIns;
      # The stand-ins' presets declare their sops secrets and templates, from files the test doesn't have.
      sops.secrets = lib.mkForce { };
      sops.templates = lib.mkForce { };
      homelab.mcp.memory.namespaces = lib.optionalAttrs (lib.elem "memory" enabled) { t.port = 8130; };

      # As on the real host: modules/virtual.nix and modules/default.nix.
      networking.nftables.enable = true;
      time.timeZone = "Europe/London";
      users.users.admin.isNormalUser = true;

      virtualisation.memorySize = 4096;
      virtualisation.cores = 4;
      virtualisation.diskSize = 4096;
    };

    # The agent, and a web page for the tools that fetch.
    client = {
      environment.systemPackages = [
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
    ''
      import json, shlex

      servers = json.loads(${builtins.toJSON (builtins.toJSON (lib.genAttrs checked (name: {
        port = nodes.mcp.homelab.mcp.servers.${name}.port;
        tool = tools.${name};
      })))})

      # Tool calls that stay on the test network: (tool, arguments, text the result must contain).
      calls = {
          "time": [("get_current_time", {"timezone": "Europe/London"}, "Europe/London")],
          "memory": [
              ("create_entities", {"entities": [{"name": "nixos-test", "entityType": "test",
                                                 "observations": ["written by the VM test"]}]}, "nixos-test"),
              ("read_graph", {}, "written by the VM test"),
          ],
          "memory-t": [
              ("create_entities", {"entities": [{"name": "namespace-test", "entityType": "test",
                                                 "observations": ["in namespace t"]}]}, "namespace-test"),
              # Its own graph: the default one's entity isn't there.
              ("read_graph", {}, "in namespace t"),
          ],
          "fetch": [("fetch", {"url": "http://client/"}, "Hello from client")],
          "fdfdb": [
              ("search_part_number", {"part_number": "MT29F512G08EEHAF"}, "2CA40832A100"),
              ("search_flash_id", {"flash_id": "2C A4 08 32 A1 00"}, "MT29F512G08EEHAF"),
          ],
          # The export `homelab-router snapshot` would copy there, written below.
          "router": [
              ("export_info", {}, "/ip dns static"),
              ("export_search", {"pattern": "test\\.example"}, "192.0.2.1"),
          ],
          # Its own SearXNG on loopback answers, with every engine it can ask.
          "searxng": [("searxng_instance_info", {}, '"available": true')],
      }

      def session(name, requests, retry=False):
          cmd = f"mcp-call http://mcp:{servers[name]['port']}/mcp {shlex.quote(json.dumps(requests))}"
          return json.loads(client.wait_until_succeeds(cmd, timeout=900) if retry else client.succeed(cmd))

      def check(name):
          mcp.wait_for_unit(f"mcp-{name}.service", timeout=900)
          mcp.wait_for_open_port(servers[name]["port"], timeout=900)

          out = session(name, [["tools/list", {}]], retry=True)
          tools = [t["name"] for t in out["results"][0]["tools"]]
          print(f"{name}: {out['serverInfo']}, {len(tools)} tools")
          assert out["serverInfo"].get("name"), out["serverInfo"]
          assert servers[name]["tool"] in tools, tools

          if name in calls:
              out = session(name, [["tools/call", {"name": t, "arguments": a}] for t, a, _ in calls[name]])
              for (tool, _, expect), result in zip(calls[name], out["results"]):
                  text = "\n".join(c.get("text", "") for c in result["content"])
                  print(f"{name} {tool}: {text[:300]!r}")
                  assert not result.get("isError") and expect in text, f"{name} {tool}: {text}"

      start_all()
      client.wait_for_unit("nginx.service")
      client.wait_for_open_port(80)

      # The router's export, as admin leaves it there over ssh.
      mcp.wait_until_succeeds("test -d /var/lib/router-export")
      mcp.succeed("runuser -u admin -- sh -c 'printf \"# test\\n/ip dns static\\nadd address=192.0.2.1 name=test.example\\n\" > /var/lib/router-export/router.rsc'")

      for name in servers:
          with subtest(name):
              try:
                  check(name)
              finally:
                  print(mcp.succeed(f"journalctl -u mcp-{name} -o cat | tail -n 40"))

      with subtest("no server opens another over loopback"):
          curl = "${pkgs.curl}/bin/curl -sS --max-time 5 -o /dev/null"
          target = f"http://127.0.0.1:{servers['fetch']['port']}/mcp"
          mcp.fail(f"runuser -u mcp-time -- {curl} {target}")
          mcp.fail(f"runuser -u mcp-time -- {curl} http://mcp:{servers['fetch']['port']}/mcp")
          # Anyone else on the VM still does (it's the router that keeps others out).
          mcp.succeed(f"{curl} {target}")

      with subtest("servers reach nothing else here, bar their own backend"):
          searx = "http://127.0.0.1:${toString nodes.mcp.homelab.mcp.searxng.port}/"
          mcp.succeed(f"runuser -u mcp-searxng -- {curl} {searx}")
          mcp.fail(f"runuser -u mcp-time -- {curl} {searx}")

      if "memory" in servers:
          with subtest("memory graphs in the state dir, one file each"):
              mcp.succeed(
                  "grep -q nixos-test /var/lib/mcp-memory/memory.jsonl",
                  "grep -q namespace-test /var/lib/mcp-memory/t.jsonl",
                  "! grep -q namespace-test /var/lib/mcp-memory/memory.jsonl",
                  "! grep -q nixos-test /var/lib/mcp-memory/t.jsonl",
                  "test $(stat -c %U /var/lib/mcp-memory/t.jsonl) = mcp-memory",
              )
    '';
}
