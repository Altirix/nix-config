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


start_all()
host.wait_for_unit("multi-user.target")
vm.wait_for_unit("multi-user.target")

with subtest("the hypervisors' config names the VMs' scores"):
    scores = {name: score for name, _, score in (entry.partition("=") for entry in PRIORITIES.split())}
    assert scores["ci-1"] == "500" and scores["auth"] == "-300" and scores["mcp-sandbox"] == "200", scores
    assert "balance" not in scores, scores

with subtest("each running VM gets its score, nothing else does"):
    host.succeed("mkdir -p /run/incus/{ci,auth,other,stale}")
    for name, size in (("ci", 300), ("auth", 100), ("other", 150)):
        host.succeed(f"systemd-run --unit=vm-{name} -p Type=exec $(readlink -f $(which qemu-system-x86_64)) {size}")
        host.succeed(f"systemctl show -P MainPID vm-{name} > /run/incus/{name}/qemu.pid")
    host.succeed("systemd-run --unit=not-a-vm -p Type=exec sleep 100000")
    host.succeed("systemctl show -P MainPID not-a-vm > /run/incus/stale/qemu.pid")
    host.succeed("systemctl start incus-oom-priority")
    for name, score in (("ci", "500"), ("auth", "-300"), ("other", "0"), ("stale", "0")):
        got = host.succeed(f"cat /proc/$(cat /run/incus/{name}/qemu.pid)/oom_score_adj").strip()
        assert got == score, (name, got)
    host.succeed("journalctl -u incus-oom-priority | grep 'ci: 500'")
    host.fail("journalctl -u incus-oom-priority | grep 'Finished'")

with subtest("a VM hands the page cache nobody reads back to the host, not the files in use"):
    vm.succeed("grep -qx Y /sys/module/damon_reclaim/parameters/enabled")
    vm.succeed("grep -qx 600000000 /sys/module/damon_reclaim/parameters/min_age")
    # 20 seconds for the test, not 10 minutes.
    vm.succeed("cd /sys/module/damon_reclaim/parameters && echo 20000000 > min_age && echo Y > commit_inputs")
    vm.succeed("dd if=/dev/zero of=/root/hot bs=1M count=100 && dd if=/dev/zero of=/root/cold bs=1M count=1200 && sync")
    vm.succeed("cat /root/cold /root/hot > /dev/null")
    vm.succeed("systemd-run --unit=reader sh -c 'while :; do cat /root/hot > /dev/null; sleep 1; done'")
    full = held("vm")
    print(f"with the cache full the VM holds {full} MiB")
    assert full > 1200, full

    def given_back(_):
        now = held("vm")
        print(f"the VM holds {now} MiB, cached: {vm.succeed('grep ^Cached: /proc/meminfo').strip()}")
        return now < full - 500

    retry(given_back, 300)
    # Not every page: 20 seconds are few looks at each. More of it than of the other file stays.
    hot, cold = (int(vm.succeed(f"fincore --bytes --noheadings --output RES /root/{name}")) >> 20 for name in ("hot", "cold"))
    print(f"still cached: {hot} of 100 MiB in use, {cold} of 1200 MiB that nobody reads")
    assert hot > 30 and hot / 100 > cold / 1200, (hot, cold)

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
