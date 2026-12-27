import json
import shlex

GIB = 1 << 30
OWNER = "-H 'X-Forwarded-User: owner' -H 'X-Portal-Request: 1'"
scopes = {}


def add_project(name):
    out = json.loads(client.succeed(
        f"curl -fsS {OWNER} -X POST -d '{{\"name\": \"{name}\", \"kind\": \"code\"}}' {PORTAL}/api/v1/projects"))
    scopes[name] = out["scope"]["scope"]["name"]


def session(project, calls):
    """One session: [(tool, arguments)] -> each result's text and isError. It stays open: its end waits for a relay."""
    requests = [["tools/call", {"name": t, "arguments": a}] for t, a in calls]
    headers = json.dumps({"X-Switchboard-Scope": scopes[project]})
    out = json.loads(client.succeed(
        f"MCP_CALL_KEEP=1 MCP_CALL_HEADERS={shlex.quote(headers)} mcp-call {MCP}/{project}/mcp {shlex.quote(json.dumps(requests))}"))
    results = [("\n".join(c.get("text", "") for c in r["content"]), r.get("isError", False)) for r in out["results"]]
    for (_, arguments), (text, _) in zip(calls, results, strict=True):
        print(f"{project}: {arguments}\n{text}")
    return results


def shell(command, timeout=60):
    return ("shell_run", {"command": command, "timeout": timeout})


def show(unit, name):
    return machine.succeed(f"systemctl show -P {name} -- {unit}").strip()


def unit_of(project):
    """The project's one session."""
    listed = machine.succeed("systemctl list-units --plain --no-legend 'switchboard-*.service' | cut -d' ' -f1").split()
    units = [u for u in listed if f"SWITCHBOARD_PROJECT={project} " in show(u, "Environment") + " " and "probe" not in u]
    assert len(units) == 1, units
    return units[0]


start_all()
client.wait_for_unit("nginx.service")
machine.wait_for_unit("switchboard-gateway.service")
machine.wait_for_unit("switchboard-runner.service")
machine.wait_until_succeeds(
    "journalctl -u switchboard-gateway -o cat | grep -q '\"level\":\"INFO\",\"msg\":\"probe\",\"kind\":\"code\"'", timeout=600)
# The proxy takes no private address. Not in the nodes' config: that would also put it in their hosts files, and the
# client would call the portal from an address it doesn't trust.
machine.succeed("ip address add 203.0.113.4/24 dev eth1")
client.succeed("ip address add 203.0.113.5/24 dev eth1")
for p in ["alpha", "alpha2", "beta"]:
    add_project(p)

try:
    with subtest("an agent works in its checkout, and holds a long run"):
        hold = "agent-run --long --mem 2G -- sleep"
        out = session("alpha", [
            ("file_write", {"path": "src/a.txt", "content": "from alpha\n"}),
            shell("cat src/a.txt; agent-run --mem 512M -- sh -c 'echo ran; exit 7'"),
            ("job_start", {"command": f"{hold} 100001; {hold} 100002"}),
            ("job_status", {"job": 1, "wait": 5}),
        ])
        assert out[1][0].startswith("from alpha\nran\n") and "exit code 7" in out[1][0]
        assert "job 1: running" in out[3][0]
        alpha = unit_of("alpha")

    with subtest("its unit has the run's memory on top of its own, and a long run's share"):
        assert show(alpha, "MemoryMax") == str(3 * GIB)
        assert show(alpha, "CPUWeight") == "20"
        # The run is in the unit that Switchboard freezes and stops.
        pid = machine.succeed("pgrep -xf 'sleep 100001'").strip()
        assert alpha in machine.succeed(f"cat /proc/{pid}/cgroup")

    with subtest("another project's runs fit around it"):
        eat = "python3 -c 'b = bytearray(1900 << 20)'"
        out = session("beta", [
            shell("agent-run --list"),
            shell("timeout 6 agent-run --long --mem 1G -- echo too-early"),
            shell("agent-run --mem 1G -- echo short-goes"),
            shell("agent-run --mem 2G -- true"),
            shell("agent-run --mem 512M -- sh -c 'sleep 11; echo still-here'"),
            shell(f"agent-run --mem 512M -- {eat}"),
            shell("agent-run --mem 512M -- sh -c 'agent-run --mem 1G -- echo nested'"),
            shell("agent-run --mem 512M -- sh -c 'sleep 100003 & echo left'; pgrep -xf 'sleep 100003' || echo none-left"),
            shell("echo the session lives"),
        ])
        beta = unit_of("beta")
        assert "alpha" in out[0][0] and "2.0G" in out[0][0] and "sleep" not in out[0][0]
        assert "waiting" in out[1][0] and "too-early" not in out[1][0]
        assert "short-goes" in out[2][0]
        assert "at most 1.0G" in out[3][0]
        assert "goes on as a long run" in out[4][0] and "still-here" in out[4][0]
        assert "was killed" in out[5][0]
        assert "nested" in out[6][0]
        assert "none-left" in out[7][0]
        assert "the session lives" in out[8][0]
        machine.wait_until_succeeds(f"test $(systemctl show -P MemoryMax {beta}) = {GIB}")
        assert show(alpha, "ActiveState") == "active"

    with subtest("a session reaches the other project, the lab and this host's services at no point"):
        out = session("beta", [
            shell(f"ls {STATE}/projects/alpha"),
            shell(f"curl -sS --noproxy '*' --max-time 5 http://{CLIENT_ADDRESS}/"),
            shell(f"curl -sS --noproxy '*' --max-time 5 {PORTAL}/"),
            shell("pgrep -f 100001"),
            shell(f"{NIX} --extra-experimental-features nix-command store info --store daemon"),
            shell("systemctl --version || echo no-systemctl"),
        ])
        for text, _ in out[:5]:
            assert "exit code 0" not in text, text
        assert "alpha" not in out[0][0].replace("projects/alpha", ""), out[0][0]
        client.succeed(f"curl -fsS --max-time 5 http://{CLIENT_ADDRESS}/ -o /dev/null")

    with subtest("a session reaches the package hosts, and nothing else outside"):
        out = session("alpha2", [
            shell("curl -fsS --max-time 20 http://mirror.example/ -o /dev/null"),
            shell("curl -fsS --max-time 20 http://other.example/"),
            shell("curl -fsS --max-time 20 http://203.0.113.5/"),
            shell(f"curl -fsS --max-time 20 http://{CLIENT_ADDRESS}/"),
            # An allowed name, with a private address.
            shell("curl -fsS --max-time 20 http://inside.example/"),
            shell("curl -sS --noproxy '*' --max-time 5 http://mirror.example/"),
            shell("curl -sS --max-time 20 https://mirror.example:80/"),
            shell("python3 -c 'import socket; s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.sendto(b\"x\", (\"203.0.113.5\", 53))'"),
            shell("ls /run/nscd/socket"),
        ])
        assert "exit code 0" in out[0][0]
        for text, _ in out[1:]:
            assert "exit code 0" not in text, text

    with subtest("sessions of one project share files, others don't see them"):
        out = session("beta", [
            shell("mkdir -p tools/bin && echo compiler > tools/bin/cc && ln -s cc tools/bin/gcc && agent-share put tools"),
            shell("truncate -s 3G image && printf end >> image && agent-share put image drive.img && rm image"),
            shell("agent-share put tools"),
            shell("agent-share put tools ../escape; agent-share put tools/bin/cc .hidden"),
            shell("head -c 1100M /dev/urandom > big; agent-run --mem 512M -- agent-share put big", 200),
        ])
        assert "shared as tools.tar" in out[0][0] and "shared as drive.img" in out[1][0]
        assert "never changes" in out[2][0]
        assert out[3][0].count("a name has letters") == 2
        assert "over the 1.0G" in out[4][0]
        out = session("beta", [
            shell("agent-share get tools.tar && cat tools/bin/gcc"),
            shell("agent-share get drive.img && stat -c '%s %b' drive.img && tail -c 3 drive.img"),
            shell("head -c 600M /dev/urandom > one && agent-share put one && agent-share get tools.tar && sleep 1 && "
                  "agent-share get drive.img && head -c 600M /dev/urandom > two && agent-share put two && agent-share list", 200),
            shell("ls /var/lib/agent-files"),
        ])
        assert out[0][0].startswith("compiler\n")
        size, blocks = out[1][0].split()[:2]
        assert size == str(3 * GIB + 3) and int(blocks) < 10000 and "\nend\n" in out[1][0]
        # The one used last stays, the one not used goes.
        assert "drive.img" in out[2][0] and "two" in out[2][0] and "  one" not in out[2][0], out[2][0]
        assert "exit code 0" not in out[3][0]
        out = session("alpha2", [shell("agent-share list; agent-share get drive.img")])
        assert "0.00G of 1G" in out[0][0] and "shares no drive.img" in out[0][0]

    with subtest("the scheduler may change a session's limits, and nothing else"):
        run = "runuser -u agent-runs -- systemctl --no-ask-password"
        machine.succeed(f"{run} set-property --runtime {alpha} CPUWeight=20")
        for refused in ["set-property --runtime switchboard-gateway.service CPUWeight=20",
                        "set-property --runtime sshd.service CPUWeight=20", f"stop {alpha}", "restart nginx.service"]:
            machine.fail(f"{run} {refused}")
        assert show(alpha, "ActiveState") == "active"
        # Its socket is for the sessions, and it knows them by their unit.
        ask = "python3 -c \"import socket; s = socket.socket(socket.AF_UNIX); s.connect('/run/agent-runs.sock'); s.sendall(b'{}\\n'); print(s.recv(200))\""
        python = machine.succeed("dirname $(tr '\\0' '\\n' < /proc/$(systemctl show -P MainPID agent-runs)/cmdline | head -1)").strip()
        machine.fail(f"PATH=$PATH:{python} runuser -u nobody -- {python}/{ask}")
        assert "only a Switchboard session" in machine.succeed(
            f"systemd-run --pipe --quiet -p User={USER} -p Group=switchboard-units {python}/{ask}")

    with subtest("a run's end gives its memory to the next"):
        machine.succeed("pkill -xf 'sleep 100001'")
        machine.wait_until_succeeds("pgrep -xf 'sleep 100002'")
        assert show(alpha, "MemoryMax") == str(3 * GIB)

    with subtest("a new scheduler still counts what a session has"):
        machine.succeed("systemctl restart agent-runs")
        machine.succeed("pgrep -xf 'sleep 100002'")
        out = session("beta", [shell("timeout 8 agent-run --long --mem 1G -- echo too-early")])
        assert "waiting" in out[0][0] and "too-early" not in out[0][0]
        machine.succeed(f"systemctl stop {alpha}")
        machine.fail("pgrep -xf 'sleep 100002'")
finally:
    print(machine.succeed("journalctl -u agent-runs -u 'switchboard-*' -u polkit -o cat | tail -n 80"))
