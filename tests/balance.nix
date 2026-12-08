self:
{ lib, pkgs, ... }:

# modules/services/balance as hosts/virtual/balance runs it, behind modules/services/web as the edge runs its site:
# the web app and the API through the front door, a group made by the operator opened with its link, the live stream
# passed on as it comes, the public demo group open to a stranger, and the API limiting each client by its own address,
# two proxies away.
let
  site = "balance.test";
in
{
  name = "balance";

  # modules/services/balance takes Balance's module from the nix-packages input.
  node.specialArgs.inputs = self.inputs;

  nodes = {
    edge = {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/services/logs
        ../modules/services/web
      ];
      # As on the real host: modules/packages.nix.
      _module.args.homelabPackages = self.inputs.nix-packages.packages.x86_64-linux;

      # As hosts/edge/ionos-de/services.nix has it. ACME can't reach Let's Encrypt here, nginx serves the placeholder
      # certificate it makes first.
      homelab.web = {
        enable = true;
        sites.balance = {
          domains = [ site ];
          https = true;
          from = [ "balance" ];
        };
      };
    };

    balance = { config, nodes, ... }: {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/services/balance
        # Only the address from modules/networking/labs.nix, whose routes are for incus, not the test network.
        { options.homelab.labs.address = lib.mkOption { type = lib.types.str; }; }
      ];

      homelab.labs.address = config.networking.primaryIPAddress;
      homelab.balance = {
        enable = true;
        url = "https://${site}";
        trustedProxies = [ nodes.edge.networking.primaryIPAddress ];
      };

      services.balance = {
        # As on the real host.
        demo.enable = true;
        # The test network has no internet, the worker would ask for exchange rates.
        rates.enable = false;
      };

      # Without KVM, initdb and the API's start outlast their timeouts.
      systemd.services.postgresql.serviceConfig.TimeoutStartSec = "15min";
      systemd.services.balance-api.serviceConfig.TimeoutStartSec = lib.mkForce "15min";

      virtualisation.memorySize = 2048;
      virtualisation.cores = 2;
    };

    # Two people, each at an address of their own.
    ana = { nodes, ... }: {
      environment.systemPackages = [ pkgs.curl pkgs.jq ];
      networking.hosts.${nodes.edge.networking.primaryIPAddress} = [ site ];
    };
    ben = { nodes, ... }: {
      environment.systemPackages = [ pkgs.curl ];
      networking.hosts.${nodes.edge.networking.primaryIPAddress} = [ site ];
    };
  };

  testScript = ''
    import json
    import re

    url = "https://${site}"
    # Shaped like a group's token, belonging to none.
    stranger = "-H 'Authorization: Bearer AAAAAAAAAAAAAAAAAAAAAA'"

    def status(node, path, *args):
        flags = " ".join(args)
        return node.succeed(f"curl -ksS -o /dev/null -w '%{{http_code}}' {flags} '{url}{path}'").strip()

    start_all()
    balance.wait_for_unit("balance-api.service", timeout=1800)
    balance.wait_for_unit("balance-worker.service")
    balance.wait_for_unit("caddy.service")
    edge.wait_for_unit("nginx.service")
    edge.wait_for_open_port(443)

    with subtest("the web app and the API through the front door"):
        ana.wait_until_succeeds(f"curl -fksS {url}/v1/healthz | jq -e '.status == \"ok\"'", timeout=300)
        headers = ana.succeed(f"curl -fksS -D - -o /dev/null {url}/")
        # Caddy's headers, as Balance's Caddyfile has them, reach the browser.
        assert "default-src 'none'" in headers, headers
        assert re.search(r"(?im)^cache-control: no-cache", headers), headers
        # Plain HTTP goes to https.
        assert ana.succeed("curl -sS -o /dev/null -w '%{http_code}' http://${site}/").strip() == "301"

    with subtest("only the operator makes groups"):
        ana.succeed(f"curl -fksS {url}/v1/instance | jq -e '.group_creation == \"operator\"'")
        assert status(ana, "/v1/groups", "-X POST", stranger, "-H 'Content-Type: application/json'", "--data '{}'") == "403"

    with subtest("a group from balance-admin opens with its link"):
        out = balance.succeed("balance-admin groups create --name Flat --currency GBP --member Ana --member Ben")
        # The link is the site's, not this host's.
        m = re.search(re.escape(url) + r"/g#t=([^&\s]+)&g=([0-9a-f-]+)", out)
        assert m, out
        token, group = m.group(1), m.group(2)
        member = f"-H 'Authorization: Bearer {token}'"
        ana.succeed(f"curl -fksS {member} {url}/v1/groups/{group} | jq -e '.name == \"Flat\"'")
        balance.succeed("test -d /var/lib/balance/files")

    with subtest("the live stream comes through as it's sent"):
        # It stays open: its first lines have to arrive long before the 20 s are up, nothing may wait for a buffer.
        stream = ana.succeed(f"curl -ksS -N --max-time 20 {member} {url}/v1/groups/{group}/stream || test $? = 28")
        assert "event: ready" in stream and "event: head" in stream, stream

    with subtest("the demo group opens for a stranger"):
        ana.succeed(f"curl -fksS {url}/v1/instance | jq -e '.demo == true'")
        # No token to ask for it: the start page's "Try the demo" does the same.
        demo_group, demo_token = ana.succeed(f"curl -fksS {url}/v1/demo | jq -er '.group_id, .token'").split()
        visitor = f"-H 'Authorization: Bearer {demo_token}'"
        ana.succeed(f"curl -fksS {visitor} {url}/v1/groups/{demo_group} | jq -e '.demo.reset_hours == 6'")
        # The operator's tool sees the same group.
        shown = json.loads(balance.succeed("balance-admin demo status --json"))
        assert (shown["demo_group"], shown["group_id"]) == ("on", demo_group), shown

    with subtest("each client is limited by its own address"):
        # 20 failed sign-ins in 15 minutes for one address (limits.json, authFailure), then 429. If the API saw the
        # edge's address, or Caddy's, for everyone, Ben would be shut out with Ana.
        codes = [status(ana, f"/v1/groups/{group}", stranger) for _ in range(21)]
        assert codes == ["401"] * 20 + ["429"], codes
        assert status(ben, f"/v1/groups/{group}", stranger) == "401"
        # A member at Ben's address still gets in.
        assert status(ben, f"/v1/groups/{group}", member) == "200"

    with subtest("what the backup takes is there"):
        # The operator's group, and the demo group beside it.
        balance.succeed("sudo -u postgres psql -At -d balance -c 'select count(*) from groups where not demo' | grep -qx 1")
  '';
}
