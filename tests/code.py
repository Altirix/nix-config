import re

url = f"https://{site}"
ws_upgrade = ("-H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' "
              "-H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ=='")

def token():
    out = dev.succeed("sudo -u code t3 auth pairing create --base-dir /home/code/.t3")
    m = re.search(r"^Token: (\S+)$", out, re.M)
    assert m, out
    return m.group(1)

start_all()
dev.wait_for_unit("t3code.service")
dev.wait_for_open_port(3773, timeout=300)
dev.wait_for_unit("nginx.service")
edge.wait_for_unit("nginx.service")
edge.wait_for_open_port(443)

with subtest("T3 Code listens on 127.0.0.1 only, nginx on port 80"):
    dev.succeed("ss -Htln 'sport = :3773' | grep -q '127.0.0.1:3773'")
    dev.fail("ss -Htln 'sport = :3773' | grep -v '127.0.0.1:3773' | grep -q .")

with subtest("a browser that has not paired gets nothing"):
    client.wait_until_succeeds(f"curl -fksS {url}/api/auth/session | jq -e '.authenticated == false'", timeout=300)
    code = client.succeed(f"curl -ksS -o /dev/null -w '%{{http_code}}' {ws_upgrade} '{url}/ws?clientSurface=web'")
    assert code.strip() == "401", code
    # A made-up token pairs nothing.
    client.fail(f"t3-pair {url} AAAAAAAAAAAA")

with subtest("a pairing token opens the websocket through the front door"):
    environment = client.succeed(f"t3-pair {url} {token()}").strip()
    assert re.fullmatch(r"[0-9a-f-]{36}", environment), environment
    # A token works once.
    used = token()
    client.succeed(f"t3-pair {url} {used}")
    client.fail(f"t3-pair {url} {used}")

with subtest("and straight on the host, as from the LAN"):
    client.succeed(f"t3-pair http://{dev.name} {token()}")

with subtest("the agents are on the PATH, run as the unprivileged user"):
    for agent in agents:
        name = agent.rsplit("/", 1)[1]
        dev.succeed(f"sudo -u code bash -lc 'command -v {name}'")
        # The service starts them, so they are on its PATH too.
        dev.succeed(f"grep -q {agent.rsplit('/bin/', 1)[0]} /proc/$(systemctl show t3code -p MainPID --value)/environ")
    for tool in ["git", "gh"]:
        dev.succeed(f"sudo -u code bash -lc 'command -v {tool}'")
    dev.succeed("test \"$(systemctl show t3code -p User --value)\" = code")
    dev.fail("sudo -u code sudo -n true")
