import json


def bootstrap(preseed):
    machine.succeed(f"echo PRESEED=/etc/{preseed}.json > /run/bootstrap", "systemctl start bootstrap.service")


def instance(name, project):
    return json.loads(machine.succeed(f"incus query '/1.0/instances/{name}?project={project}'"))


def read(name, project):
    return machine.succeed(f"incus exec --project {project} {name} -- /bin/busybox cat /root/state").strip()


machine.wait_for_unit("multi-user.target")
machine.succeed("systemctl start incus.service")

with subtest("every VM of the cluster has a project, and the zones keep apart what they are for"):
    want = {"auth": "internal", "monitoring": "internal", "mcp-sandbox": "agents", "paperless": "web",
            "ci-1": "ci", "contexthole": "trap", "Windows-11": "work"}
    assert {name: PROJECTS.get(name) for name in want} == want, PROJECTS

with subtest("the VMs as they are before the split, all in the default project"):
    bootstrap("before")
    machine.succeed("incus image import /etc/image.tar --alias box", "incus storage volume create nvme logs")
    # dev has a disk of its own size, paperless a data volume.
    before = ("auth", "dev", "paperless", "mcp-sandbox")
    for name in before:
        machine.succeed(f"incus init box {name} -p default -p {name}")
    machine.succeed("incus config device add paperless logs disk pool=nvme source=logs path=/srv")
    for name in ("auth", "paperless"):
        machine.succeed(f"incus start {name}", f"incus exec {name} -- /bin/busybox sh -c 'echo {name} > /root/state'")
    machine.succeed("incus snapshot create mcp-sandbox clean", "incus snapshot create auth before-update")
    before = {name: instance(name, "default") for name in before}

with subtest("a deploy makes the projects and moves nothing"):
    bootstrap("after")
    listed = json.loads(machine.succeed("incus list --all-projects --format json"))
    assert {i["name"]: i["project"] for i in listed} == dict.fromkeys(before, "default"), listed
    assert instance("paperless", "default")["status"] == "Running"

with subtest("each moves to its project with its disk, snapshots, size and address"):
    print(machine.succeed("incus-to-project auth dev paperless mcp-sandbox 2>&1"))
    for name, old in before.items():
        new = instance(name, PROJECTS[name])
        assert new["status"] == old["status"], new
        assert new["profiles"] == old["profiles"], new
        assert new["devices"] == old["devices"], (old["devices"], new["devices"])
        root, was = new["expanded_devices"]["root"], old["expanded_devices"]["root"]
        assert root == was, (was, root)
        assert new["expanded_devices"]["eth0"]["ipv4.address"], new
        # Windows knows its network card by this.
        assert new["config"].get("volatile.eth0.hwaddr") == old["config"].get("volatile.eth0.hwaddr"), new
        machine.fail(f"incus info {name}")
    for name in ("auth", "paperless"):
        assert read(name, PROJECTS[name]) == name

    def snapshots(name):
        out = machine.succeed(f"incus query '/1.0/instances/{name}/snapshots?recursion=1&project={PROJECTS[name]}'")
        return [s["name"] for s in json.loads(out)]

    assert snapshots("mcp-sandbox") == ["clean"] and snapshots("auth") == ["before-update"] and snapshots("paperless") == []
    machine.succeed("incus snapshot restore --project agents mcp-sandbox clean")

with subtest("nothing of the old disks is left"):
    left = machine.succeed("zfs list -H -o name,origin -r tank/vm/containers tank/vm/deleted").splitlines()
    print("\n".join(left))
    names = {line.split("\t")[0].rsplit("/", 1)[1] for line in left if "/containers/" in line}
    assert names == {"internal_auth", "agents_dev", "web_paperless", "agents_mcp-sandbox"}, names
    assert not [line for line in left if "/deleted/containers/" in line], left

with subtest("a second run changes nothing, and a name that this repo does not know is refused"):
    assert "already in internal" in machine.succeed("incus-to-project auth")
    machine.fail("incus-to-project stranger")

with subtest("a VM that can't move starts again where it was"):
    machine.succeed("incus launch box balance -p default -p balance")
    # The GPU is only for the work project.
    machine.succeed("incus config device add balance usb usb vendorid=1234 required=false")
    machine.fail("incus-to-project balance")
    assert instance("balance", "default")["status"] == "Running"
    machine.succeed("incus config device remove balance usb", "incus-to-project balance")

with subtest("a project has its own VMs' pins, and no device or network of another"):
    machine.fail("incus config device add --project agents dev gpu gpu")
    machine.fail("incus config device add --project agents dev etc disk source=/etc path=/mnt")
    machine.fail("incus profile add --project agents dev auth")
    machine.fail("incus config device add --project agents dev mesh nic network=labs-mesh")
    machine.succeed("incus init box Windows-11 --project work -p default -p Windows-11")
    machine.succeed("incus config device add --project work Windows-11 usb usb vendorid=1234 required=false")

with subtest("a VM made in its project without its pin gets it at the next deploy"):
    machine.succeed("incus init box partdb --project web -p default")
    # And one in the wrong project, a profile it can't have, doesn't stop the rest.
    machine.succeed("incus init box dls --project ci -p default")
    bootstrap("after")
    assert instance("dls", "ci")["profiles"] == ["default"]
    assert "partdb" in instance("partdb", "web")["profiles"]

with subtest("the hypervisors' scripts find the VMs in every project"):
    machine.succeed("systemctl start incus-snapshot-metric.service")
    lines = machine.succeed(f"cat {METRICS}").splitlines()
    # mcp-sandbox has no daily snapshot, and the others here are off.
    assert {line.split('"')[1] for line in lines if not line.startswith("#")} == {"auth", "paperless", "balance"}, lines
    # A container has no vsock, so it gets as far as finding it.
    assert "isn't a running VM" in machine.fail("incus-ssh-proxy auth.incus 22 2>&1")
    assert "no instance stranger" in machine.fail("incus-ssh-proxy stranger.incus 22 2>&1")
