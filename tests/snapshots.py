import json


def snapshots(name):
    listed = json.loads(machine.succeed(f"incus query '/1.0/instances/{name}/snapshots?recursion=1'"))
    return {s["name"] for s in listed}


def night(date):
    # A minute before 05:00: incus looks at its schedules once a minute.
    machine.succeed(f"date -s '{date} 04:59:00'")
    machine.wait_until_succeeds(f"incus query /1.0/instances/web/snapshots/daily-{date}", timeout=240)


def write(name, text):
    machine.succeed(f"incus exec {name} -- /bin/busybox sh -c 'echo {text} > /root/state && /bin/busybox sync'")


def read(name):
    return machine.wait_until_succeeds(f"incus exec {name} -- /bin/busybox cat /root/state", timeout=60).strip()


def metrics():
    machine.succeed("systemctl start incus-snapshot-metric.service")
    lines = machine.succeed(f"cat {METRICS}").splitlines()
    return {line.split('"')[1]: int(line.split()[-1]) for line in lines if not line.startswith("#")}


machine.wait_for_unit("multi-user.target")
machine.succeed("systemctl start incus.service incus-preseed.service")
machine.succeed("date -s '2027-03-01 12:00:00'")
machine.succeed("incus image import /etc/image.tar --alias box")
for name, profiles in (("web", "-p default"), ("off", "-p default"), ("mcp-sandbox", "-p default -p mcp-sandbox")):
    machine.succeed(f"incus launch box {name} {profiles}")
machine.succeed("incus stop --force off")

with subtest("a VM without a snapshot counts from its start, and the excluded and stopped ones are left out"):
    before = metrics()
    assert set(before) == {"web"}, before
    now = int(machine.succeed("date +%s"))
    assert 0 <= now - before["web"] < 3600, (now, before)

with subtest("each night makes a snapshot of the running VMs"):
    write("web", "good")
    write("mcp-sandbox", "clean")
    machine.succeed("incus snapshot create mcp-sandbox clean")
    night("2027-03-02")
    write("web", "updated")
    machine.succeed("incus snapshot create web before-update")
    night("2027-03-03")
    assert snapshots("web") == {"daily-2027-03-02", "before-update", "daily-2027-03-03"}, snapshots("web")
    assert snapshots("off") == set(), snapshots("off")
    assert snapshots("mcp-sandbox") == {"clean"}, snapshots("mcp-sandbox")

with subtest("the newest snapshot is reported"):
    after = metrics()
    assert set(after) == {"web"}, after
    # 05:00 on 2027-03-03, UTC. Incus may be a few seconds early.
    assert abs(after["web"] - 1804050000) < 300, after

with subtest("mcp-sandbox's reset still works"):
    write("mcp-sandbox", "sample")
    machine.succeed("incus snapshot restore mcp-sandbox clean")
    assert read("mcp-sandbox") == "clean"

with subtest("restoring the newest snapshot"):
    write("web", "broken")
    machine.succeed("incus snapshot restore web daily-2027-03-03 --diskonly")
    assert read("web") == "updated"

with subtest("an older one needs the newer ones gone, as the README says"):
    machine.fail("incus snapshot restore web daily-2027-03-02 --diskonly")
    assert read("web") == "updated"
    machine.succeed("incus storage volume set nvme container/web zfs.remove_snapshots=true")
    machine.succeed("incus snapshot restore web daily-2027-03-02 --diskonly")
    machine.succeed("incus storage volume unset nvme container/web zfs.remove_snapshots")
    assert read("web") == "good"
    assert snapshots("web") == {"daily-2027-03-02"}, snapshots("web")

with subtest("a daily one goes after 7 days, one made by hand stays"):
    machine.succeed("incus snapshot create web by-hand")
    night("2027-03-10")
    machine.wait_until_fails("incus query /1.0/instances/web/snapshots/daily-2027-03-02", timeout=180)
    assert snapshots("web") == {"by-hand", "daily-2027-03-10"}, snapshots("web")
    assert snapshots("mcp-sandbox") == {"clean"}, snapshots("mcp-sandbox")
