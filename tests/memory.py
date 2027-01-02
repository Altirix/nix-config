# ruff: noqa: F821
import os
from pathlib import Path


def held(name):
    """MiB of host memory that the machine's QEMU process holds."""
    for proc in Path("/proc").iterdir():
        if not proc.name.isdigit():
            continue
        try:
            command = (proc / "cmdline").read_bytes().split(b"\0")
            status = (proc / "status").read_text()
        except OSError:
            continue
        if b"qemu" in os.path.basename(command[0]) and name.encode() in command:
            return int(status.split("VmRSS:")[1].split()[0]) // 1024
    raise AssertionError(f"no QEMU process for {name}")


def cached(name):
    """MiB of the file that vm's page cache holds."""
    return int(vm.succeed(f"fincore --bytes --noheadings --output RES /root/{name}")) >> 20


start_all()
host.wait_for_unit("multi-user.target")
vm.wait_for_unit("multi-user.target")

with subtest("the hypervisors' config names the VMs' scores"):
    scores = {name: score for name, _, score in (entry.partition("=") for entry in PRIORITIES.split())}
    assert scores["ci-1"] == "500" and scores["auth"] == "-300" and scores["mcp-sandbox"] == "200", scores
    assert "balance" not in scores, scores

with subtest("each running VM gets its score, nothing else does"):
    host.succeed("mkdir -p /run/incus/{ci,internal_auth,other,stale}")
    # auth is in a project, its directory says so.
    paths = {"auth": "internal_auth"}
    for name, size in (("ci", 300), ("auth", 100), ("other", 150)):
        host.succeed(f"systemd-run --unit=vm-{name} -p Type=exec $(readlink -f $(which qemu-system-x86_64)) {size}")
        host.succeed(f"systemctl show -P MainPID vm-{name} > /run/incus/{paths.get(name, name)}/qemu.pid")
    host.succeed("systemd-run --unit=not-a-vm -p Type=exec sleep 100000")
    host.succeed("systemctl show -P MainPID not-a-vm > /run/incus/stale/qemu.pid")
    host.succeed("systemctl start incus-oom-priority")
    for name, score in (("ci", "500"), ("auth", "-300"), ("other", "0"), ("stale", "0")):
        got = host.succeed(f"cat /proc/$(cat /run/incus/{paths.get(name, name)}/qemu.pid)/oom_score_adj").strip()
        assert got == score, (name, got)
    host.succeed("journalctl -u incus-oom-priority | grep 'ci: 500'")
    host.fail("journalctl -u incus-oom-priority | grep 'Finished'")

with subtest("a VM hands its page cache back to the host, the files in use last"):
    vm.succeed("dd if=/dev/zero of=/root/hot bs=1M count=100 && dd if=/dev/zero of=/root/cold bs=1M count=1200 && sync")
    vm.succeed("cat /root/cold /root/hot > /dev/null")
    vm.succeed("systemctl start reader")
    vm.wait_until_succeeds("test -e /run/read")
    vm.succeed("sleep 5")
    full = held("vm")
    before = cached("cold")
    print(f"with the cache full the VM holds {full} MiB, {before} MiB of it the file that nobody reads")
    assert before > 800, before
    # The timer's next hour.
    for _ in range(6):
        vm.succeed("systemctl start give-back-cache", "sleep 3")
        print(f"still cached: {cached('hot')} MiB in use, {cached('cold')} MiB that nobody reads")
    assert cached("hot") > 90 and cached("cold") < before / 3, (cached("hot"), cached("cold"))
    # The balloon device reports free memory every few seconds.
    retry(lambda _: held("vm") < full - 500, 120)
    print(f"now the VM holds {held('vm')} MiB")

with subtest("a small cache is left alone"):
    vm.succeed("systemctl stop reader", "rm /root/hot /root/cold", "sync")
    small = int(vm.succeed("awk '/^(Active|Inactive)\\(file\\):/ { kib += $2 } END { print kib }' /proc/meminfo"))
    assert small < 256 * 1024, small
    scanned = vm.succeed("grep '^pgsteal_proactive' /proc/vmstat")
    vm.succeed("systemctl start give-back-cache")
    assert vm.succeed("grep '^pgsteal_proactive' /proc/vmstat") == scanned

with subtest("out of memory, the VM with the highest score goes, and Ceph and the others stay"):
    osd = host.succeed("systemctl show -P MainPID osd").strip()
    assert host.succeed(f"cat /proc/{osd}/oom_score_adj").strip() == "-900"
    # Another VM grows past what is left, by less than ci holds (MemAvailable is a low guess).
    free = int(host.succeed("awk '/MemAvailable/ { print int($2 / 1024) }' /proc/meminfo"))
    host.succeed(f"systemd-run --unit=vm-grows -p Type=exec $(readlink -f $(which qemu-system-x86_64)) {free + 150}")
    host.wait_until_succeeds("journalctl -k | grep -i 'out of memory: killed process'", timeout=120)
    host.wait_until_fails("systemctl is-active vm-ci", timeout=60)
    for unit in ("vm-auth", "vm-other", "vm-grows", "osd"):
        host.succeed(f"systemctl is-active {unit}")
