import json
import re

url = f"https://{site}"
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
    assert ana.succeed(f"curl -sS -o /dev/null -w '%{{http_code}}' http://{site}/").strip() == "301"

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


def within(unit, user, command):
    """The command as `user` in the unit's cgroup, so under its limits on ports and addresses."""
    cgroup = balance.succeed(f"systemctl show --value -p ControlGroup {unit}").strip()
    return f"sh -c 'echo $$ > /sys/fs/cgroup{cgroup}/cgroup.procs && exec setpriv --reuid {user} --regid {user} --clear-groups {command}'"


with subtest("Finance runs beside it, and Caddy tells them apart"):
    balance.wait_for_unit("finance-api.service", timeout=1800)
    balance.succeed("curl -fsS -H 'Host: finance.test' http://127.0.0.1/v1/healthz | grep -qF '\"ok\":true'")

with subtest("an app reaches its own port on loopback and no other"):
    for user, own, other in [("balance", 8787, 8788), ("finance", 8788, 8787)]:
        balance.succeed(f"setpriv --reuid {user} --clear-groups nc -z -w 5 127.0.0.1 {own}")
        for closed in (other, 80):
            balance.succeed(f"nc -z -w 5 127.0.0.1 {closed}")
            balance.fail(f"setpriv --reuid {user} --clear-groups nc -z -w 5 127.0.0.1 {closed}")
    # Caddy's admin port, and PostgreSQL's, are closed to everyone.
    balance.fail("nc -z -w 5 127.0.0.1 2019")
    balance.fail("nc -z -w 5 127.0.0.1 5432")

with subtest("an app connects to its own database only"):
    for user, other in [("balance", "finance"), ("finance", "balance")]:
        balance.succeed(f"sudo -u {user} psql -d {user} -c 'select 1'")
        for closed in (other, "postgres", "template1"):
            refused = balance.fail(f"sudo -u {user} psql -d {closed} -c 'select 1' 2>&1")
            assert "permission denied for database" in refused, refused
        limit = balance.succeed(f"sudo -u postgres psql -tAc \"select rolconnlimit from pg_roles where rolname = '{user}'\"")
        assert limit.strip() == "30", limit

with subtest("only the unit that uses a key gets it"):
    keys = "/run/credentials/{}.service/anthropic-api-key"
    balance.succeed("test -s " + keys.format("balance-api"))
    balance.fail("test -e " + keys.format("balance-worker"))
    for user in ("balance", "finance"):
        for secret in ("balance-anthropic-api-key", "finance-credentials-key"):
            balance.fail(f"sudo -u {user} cat /run/secrets/{secret}")

with subtest("an app can't take the port of one that is down, or reach a private address"):
    edge_address = edge.succeed("ip -4 -o addr show eth1 | awk '{ print $4 }' | cut -d/ -f1").split()[0]
    balance.succeed(f"nc -z -w 5 {edge_address} 443")
    balance.fail(within("balance-api", "balance", f"nc -z -w 5 {edge_address} 443"))
    balance.succeed("systemctl stop finance-api.service")
    listen = "timeout 3 nc -l 127.0.0.1 {}"
    # timeout's 124: it listened until the end.
    balance.succeed(f"{listen.format(8788)}; test $? = 124")
    for unit in ("balance-api", "balance-worker"):
        balance.succeed(within(unit, "balance", listen.format(8788)) + "; test $? = 1")
    balance.succeed("systemctl start finance-api.service", timeout=1800)

with subtest("the units of an app share a memory limit"):
    for app, limit in [("balance", 1024**3), ("finance", 768 * 1024**2)]:
        path = f"/sys/fs/cgroup/system.slice/system-{app}.slice"
        assert int(balance.succeed(f"cat {path}/memory.max")) == limit
        balance.succeed(f"grep -q . {path}/{app}-api.service/cgroup.procs")
    print(balance.succeed("systemd-analyze security --no-pager | grep -E 'UNIT|balance|finance|caddy|postgresql'; cat /sys/fs/cgroup/system.slice/system-*.slice/memory.peak"))
