start_all()
trap.wait_for_unit("chhp.service")
trap.wait_for_open_port(52022)
for port in [22, 23, 80, 443, 5432, 8080]:
    trap.wait_for_open_port(port)
other.wait_for_open_port(80)
dashboard.wait_for_unit("chhp-pull.service")
dashboard.wait_for_open_port(9090)

with subtest("a visit to the trap reaches the dashboard"):
    other.succeed(f"curl -s --max-time 20 http://{trap_ip}/.env")
    token = dashboard.succeed("chhp token").strip()
    state = f"curl -sf -H 'Authorization: Bearer {token}' http://127.0.0.1:9090/api/state"
    dashboard.wait_until_succeeds("grep -q . /var/lib/chhp-copy/events.jsonl", timeout=60)
    dashboard.wait_until_succeeds(f"{state} | grep '\"link_down\": \"\"'", timeout=60)

with subtest("the dashboard is not on the trap, nor open to others"):
    trap.fail("systemctl cat chhp-panel")
    other.fail(f"curl -s --max-time 5 http://{dashboard_ip}:9090/")
    other.fail(f"curl -s --max-time 5 http://{trap_ip}:9090/")

with subtest("the monitoring VM may read four numbers, and nobody else any"):
    numbers = f"curl -sf --max-time 10 http://{dashboard_ip}:9100/metrics"
    other.wait_until_succeeds(f"{numbers} | grep -E '^contexthole_pulse_timestamp_seconds 1.*e'", timeout=150)
    assert other.succeed(f"{numbers} | grep -c '^contexthole_'").strip() == "4"
    trap.fail(numbers)

with subtest("the dashboard's machine reaches the trap's SSH and nothing else, root included"):
    dashboard.succeed(f"timeout 10 bash -c 'echo > /dev/tcp/{trap_ip}/52022'")
    dashboard.fail(f"curl -s --max-time 5 http://{trap_ip}/")
    dashboard.fail(f"curl -s --max-time 5 http://{other_ip}/")

with subtest("only its own admin key opens the trap, and lends no way out"):
    trap.fail(f"grep -rF '{shared_key.split()[1]}' /etc/ssh/authorized_keys.d/")
    login = f"ssh -n -i /etc/admin-key -p 52022 -o BatchMode=yes -o StrictHostKeyChecking=no admin@{trap_ip}"
    assert other.succeed(f"{login} sudo id -u").strip() == "0"
    other.fail(f"timeout 10 {login} -W {dashboard_ip}:22")

# The cloud's address for metadata and time, on the machine next to the trap.
cloud = "169.254.169.254"
other.succeed(f"ip address add {cloud}/32 dev eth1")
other.succeed("systemd-run --unit clock socat -u UDP-RECV:123 OPEN:/tmp/clock,creat,append")
trap.succeed(f"ip route replace {cloud} dev eth1")
targets = [f"http://{other_ip}/", f"http://{cloud}/"]

with subtest("somebody who runs code as the trap's user gets no further"):
    as_trap = "runuser -u chhp --"
    for target in targets:
        trap.fail(f"{as_trap} curl -s --max-time 5 {target}")
    trap.fail(f"{as_trap} dmesg")
    trap.fail(f"{as_trap} sudo -n true")
    trap.fail(f"{as_trap} nix-store --store daemon --add /etc/hostname")

with subtest("root starts no connection either, while the firewall stands"):
    for target in targets:
        trap.fail(f"curl -s --max-time 5 {target}")
    trap.fail(f"ping -c 1 -W 5 {other_ip}")
    trap.fail(f"echo root > /dev/udp/{cloud}/123")
    # The user of systemd-timesyncd, which test VMs do not run.
    trap.succeed(f"setpriv --reuid=154 --clear-groups bash -c 'echo clock > /dev/udp/{cloud}/123'")
    other.wait_until_succeeds("grep -a clock /tmp/clock", timeout=20)
    other.fail("grep -a root /tmp/clock")

with subtest("the kernel takes no new code, and nothing names this repo"):
    trap.wait_until_succeeds("grep -x 1 /proc/sys/kernel/modules_disabled", timeout=400)
    assert trap.succeed("cat /proc/sys/kernel/kexec_load_disabled").strip() == "1"
    trap.fail("nixos-version --configuration-revision")

with subtest("nothing that runs on the trap says what it is"):
    seen = trap.succeed("ps axww -o user,args; systemctl list-units --all; getent passwd; getent group; ls -a /var/lib /run; nft list ruleset; sshd -T").lower()
    for word in ["contexthole", "honeypot", "altirix", "decoy"]:
        lines = [line for line in seen.splitlines() if word in line]
        assert not lines, lines

with subtest("when memory runs out the trap is killed first, and SSH never"):
    trap.succeed("grep zram /proc/swaps")
    score = "cat /proc/$(systemctl show -P MainPID {}.service)/oom_score_adj"
    assert int(trap.succeed(score.format("chhp"))) == 500
    assert int(trap.succeed(score.format("sshd"))) == -1000

# Not a wish but a fact to keep in mind, and the proof that the tests above were stopped by the firewall.
with subtest("root can take the server's own firewall down, so the provider's has to hold"):
    trap.succeed("nft delete table inet chhp-machine")
    for target in targets:
        trap.succeed(f"curl -s --max-time 10 {target} -o /dev/null")
