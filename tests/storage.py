import json

DATA = "/srv/shares/photos/data"


def ready():
    machine.wait_for_unit("shares.service", timeout=600)
    # Done with its preseed: the profile is the last thing it makes.
    machine.wait_until_succeeds("incus profile show photos", timeout=600)


with subtest("without its disks the host still boots"):
    machine.wait_for_unit("multi-user.target", timeout=900)
    machine.fail("systemctl is-active shares.service")
    machine.fail(f"test -e {DATA}")

with subtest("the shares are datasets of their own"):
    machine.succeed(
        # It would make fast/vm itself, between two of these.
        "systemctl stop incus-bootstrap.service",
        "zpool create -O mountpoint=none tank mirror /dev/vdb /dev/vdc",
        "zpool create -O mountpoint=none fast /dev/vdd",
        "zfs create -o mountpoint=legacy fast/vm",
        "systemctl restart zfs-import-tank.service shares.service",
        "systemctl start incus-bootstrap.service",
    )
    ready()
    for prop, value in {"quota": "200M", "exec": "off", "setuid": "off", "devices": "off", "recordsize": "1M"}.items():
        got = machine.succeed(f"zfs get -H -o value {prop} tank/photos").strip()
        assert got == value, f"{prop} is {got}"
    machine.succeed("systemctl restart shares.service")

with subtest("a VM's profile has its address, its size and its shares, the cluster's VMs have none here"):
    profile = json.loads(machine.succeed("incus query /1.0/profiles/photos"))
    assert profile["config"] == {"limits.cpu": "2", "limits.memory": "1GiB"}, profile
    assert profile["devices"]["eth0"]["ipv4.address"] == "10.100.2.200", profile
    assert profile["devices"]["share-photos"] == {
        "type": "disk", "source": DATA, "path": "/srv/photos", "readonly": "false"
    }, profile
    assert profile["devices"]["share-films"]["readonly"] == "true", profile
    machine.fail("incus profile show elsewhere")
    machine.succeed("incus info | grep -q 'server_clustered: false'")

with subtest("an instance takes the shares and no other directory of the host"):
    # A container: a VM needs KVM inside the test's VM.
    machine.succeed("incus init photos --empty -p default -p photos")
    machine.fail("incus config device add photos etc disk source=/etc path=/mnt/etc")
    machine.succeed("zfs list fast/vm/containers/photos")

with subtest("a deleted file comes back from a snapshot"):
    # The timer may have made today's snapshot already, before the file.
    machine.succeed("systemctl stop sanoid.timer sanoid.service", "zfs list -H -o name -t snapshot tank/photos | xargs -rn1 zfs destroy")
    machine.succeed(f"echo kept > {DATA}/a.jpg", "systemctl start sanoid.service")
    machine.wait_until_succeeds("zfs list -H -o name -t snapshot tank/photos | grep -q _daily", timeout=120)
    machine.succeed(f"rm {DATA}/a.jpg")
    machine.succeed(f"cp /srv/shares/photos/.zfs/snapshot/*_daily/data/a.jpg {DATA}/a.jpg")

with subtest("everything is back after a power cut"):
    # What was just written: Incus made its certificate a moment ago and doesn't sync it. A cut right after the very
    # first start would lose that, not the case here.
    machine.succeed("sync")
    machine.crash()
    machine.start()
    ready()
    machine.succeed(f"grep -qx kept {DATA}/a.jpg", "zpool status -x | grep -q 'all pools are healthy'")
    machine.wait_until_succeeds("incus info photos", timeout=300)
    machine.wait_until_succeeds("test $(systemctl show -P SubState incus-bootstrap.service) = exited", timeout=300)

with subtest("no pool, no directory a VM could start with"):
    machine.succeed("systemctl stop sanoid.timer shares.service", "zpool export tank")
    machine.fail(f"test -e {DATA}")
