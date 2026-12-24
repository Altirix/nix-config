start_all()
trap.wait_for_unit("contexthole.service")
trap.wait_for_open_port(52022)
for port in [22, 23, 80, 443, 5432, 8080]:
    trap.wait_for_open_port(port)
other.wait_for_open_port(80)
dashboard.wait_for_unit("contexthole-pull.service")
dashboard.wait_for_open_port(9090)

with subtest("a visit to the trap reaches the dashboard"):
    other.succeed(f"curl -s --max-time 20 http://{trap_ip}/.env")
    token = dashboard.succeed("contexthole token").strip()
    state = f"curl -sf -H 'Authorization: Bearer {token}' http://127.0.0.1:9090/api/state"
    dashboard.wait_until_succeeds("grep -q . /var/lib/contexthole-copy/events.jsonl", timeout=60)
    dashboard.wait_until_succeeds(f"{state} | grep '\"link_down\": \"\"'", timeout=60)

with subtest("the dashboard is not on the trap, nor open to others"):
    trap.fail("systemctl cat contexthole-panel")
    other.fail(f"curl -s --max-time 5 http://{dashboard_ip}:9090/")
    other.fail(f"curl -s --max-time 5 http://{trap_ip}:9090/")

with subtest("the dashboard's machine reaches the trap's SSH and nothing else, root included"):
    dashboard.succeed(f"timeout 10 bash -c 'echo > /dev/tcp/{trap_ip}/52022'")
    dashboard.fail(f"curl -s --max-time 5 http://{trap_ip}/")
    dashboard.fail(f"curl -s --max-time 5 http://{other_ip}/")

with subtest("the trap starts no connection"):
    trap.succeed(f"curl -s --max-time 10 http://{other_ip}/ -o /dev/null")
    trap.fail(f"runuser -u contexthole -- curl -s --max-time 5 http://{other_ip}/")
    trap.fail("nixos-version --configuration-revision")
