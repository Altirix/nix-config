FILES = "/srv/share/files"


def agent(command):
    return f"su - agent -c '{command}'"


start_all()
store.wait_for_unit("nfs-server.service")
store.wait_for_unit("agent-store.service")
for machine in (one, two):
    machine.wait_for_unit("multi-user.target")

with subtest("a file and a directory arrive, and every VM reads them"):
    one.succeed(agent("head -c 30M /dev/urandom > image; mkdir points; echo state > points/a"))
    assert one.succeed(agent("agent-share put image a.bin")).strip() == "/mnt/share/files/one/a.bin"
    one.succeed(agent("agent-share put points"))
    want = one.succeed("sha256sum < /home/agent/image")
    two.wait_until_succeeds("test -e /mnt/share/files/one/a.bin")
    assert two.succeed(agent("sha256sum < /mnt/share/files/one/a.bin")) == want
    two.succeed(agent("tar --zstd -xOf /mnt/share/files/one/points.tar.zst ./a | grep -q state"))
    print(two.succeed(agent("agent-share list")))

with subtest("nobody changes a file or takes its name"):
    for machine in (one, two):
        for command in ("echo x >> {0}", "rm -f {0}", "chmod u+w {0}", "mv {0} {0}.old"):
            path = "/mnt/share/files/one/a.bin"
            machine.fail(agent(command.format(path)))
            # Root on a client can't either.
            machine.fail(command.format(path))
    one.fail(agent("agent-share put image a.bin"))
    one.succeed(agent("echo other > /mnt/share/incoming/one/a.bin"))
    one.wait_until_fails("test -e /mnt/share/incoming/one/a.bin")
    assert store.succeed(f"sha256sum < {FILES}/one/a.bin") == want

with subtest("a VM can't add to another's project, a link on the way in is not followed"):
    two.succeed("mkdir /mnt/x")
    address = one.succeed("getent ahostsv4 store").split()[0]
    two.fail(f"mount -t nfs -o nfsvers=4.2,soft,timeo=50,retry=0 {address}:/srv/share/incoming/one /mnt/x")
    two.succeed(agent("mkdir /mnt/share/incoming/two/folder; ln -s /etc/passwd /mnt/share/incoming/two/link"))
    two.wait_until_fails("test -L /mnt/share/incoming/two/link")
    store.fail(f"test -e {FILES}/two/link")
    store.succeed("systemctl is-active agent-store.service")

with subtest("with two projects on a VM, the clone decides whose part a file goes to"):
    two.succeed(agent("""
      set -e
      git config --global user.name a; git config --global user.email a@b
      echo note > note
      for p in two three; do git init -q $p; git -C $p commit -q --allow-empty -m one; done
      git -C three worktree add -q -b work .claude/worktrees/work
    """))
    assert two.succeed(agent("cd two && agent-share put ~/note")).strip() == "/mnt/share/files/two/note"
    assert two.succeed(agent("cd three/.claude/worktrees/work && agent-share put ~/note")).strip() == "/mnt/share/files/three/note"
    out = two.fail(agent("agent-share put note 2>&1"))
    assert "clone or worktree of two or three" in out, out

with subtest("at the limit the least recently used file goes, never one in use"):
    one.succeed(agent("agent-share put image b.bin"), agent("agent-share put image c.bin"))
    # 90M of 100M, all new: no room.
    one.fail(agent("agent-share put image d.bin"))
    store.succeed(f"touch -d '9 days ago' {FILES}/one/a.bin {FILES}/one/b.bin", f"touch -d '10 days ago' {FILES}/one/b.bin")
    # A read over the network counts as a use.
    two.succeed("echo 3 > /proc/sys/vm/drop_caches", agent("cat /mnt/share/files/one/b.bin > /dev/null"))
    one.succeed(agent("agent-share put image d.bin"))
    left = store.succeed(f"ls {FILES}/one").split()
    assert left == ["b.bin", "c.bin", "d.bin", "points.tar.zst"], left

with subtest("a file nobody used for a month goes"):
    store.succeed(f"touch -d '31 days ago' {FILES}/one/c.bin", "systemctl restart agent-store.service")
    store.wait_until_fails(f"test -e {FILES}/one/c.bin")
    store.succeed(f"test -e {FILES}/one/d.bin")

with subtest("the agent host's user reaches the share only through the mount"):
    one.fail(agent(f"timeout 10 bash -c \"</dev/tcp/{address}/2049\""))
    one.succeed(f"timeout 10 bash -c '</dev/tcp/{address}/2049'")

with subtest("without the server a client gets an error, not a hang"):
    store.crash()
    one.succeed("echo 3 > /proc/sys/vm/drop_caches")
    # 124 is timeout's: it hung.
    assert one.execute("timeout -k 5 240 cat /mnt/share/files/one/d.bin > /dev/null")[0] not in (0, 124, 137)
    assert one.execute(agent("timeout -k 5 240 agent-share put image z.bin"))[0] not in (0, 124, 137)
