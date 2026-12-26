def agent(command):
    return f"su - agent -c '{command}'"


start_all()
machine.wait_for_unit("user@1500.service")
other.wait_for_unit("nginx.service")

with subtest("no server before the set-up"):
    machine.fail("systemctl is-active agent-host-site.service")
    machine.succeed("test ! -e /home/agent/starts")

machine.succeed(agent("""
  set -e
  git config --global user.name a; git config --global user.email a@b; git config --global init.defaultBranch main
  git init -q first; cd first
  printf ".cache/\\n.claude/worktrees/\\n" > .gitignore; git add .; git commit -qm one
  cd; git clone -q --bare first origin.git; git clone -q origin.git site; cd site
  mkdir -p .cache/toolchains .claude; touch .cache/toolchains/gcc
  mkdir -p ~/.claude; echo {} > ~/.claude/.credentials.json
"""))

with subtest("the server starts, and comes back"):
    machine.succeed("systemctl start agent-host-site.service")
    machine.wait_until_succeeds("grep -q -- '--spawn worktree --capacity 4' /home/agent/args")
    machine.succeed("systemctl kill -s KILL agent-host-site.service")
    machine.wait_until_succeeds("test $(wc -l < /home/agent/starts) = 2", timeout=120)

with subtest("agent-run passes the exit code on, and refuses what can't fit"):
    machine.succeed(agent("agent-run --mem 100M -- true"))
    assert machine.execute(agent("agent-run --mem 100M -- sh -c \"exit 7\""))[0] == 7
    machine.fail(agent("agent-run --mem 300M -- true"))

with subtest("a run over its limit is killed, alone"):
    out = machine.fail(agent("agent-run --mem 50M -- python3 -c \"x = bytearray(150 << 20)\" 2>&1"))
    assert "over its limit" in out, out
    machine.succeed("systemctl is-active agent-host-site.service")

with subtest("long runs leave room for a short one, and the next long one waits"):
    for n in (1, 2):
        machine.succeed(agent(f"agent-run --long --mem 200M -- sleep 100{n} >/dev/null 2>&1 &"))
        machine.wait_until_succeeds(agent("agent-run --list") + f" | grep -q 'long.*sleep 100{n}'")
    machine.succeed(agent("agent-run --long --mem 200M -- touch third >/dev/null 2>&1 &"))
    machine.succeed(agent("timeout 60 agent-run --mem 200M -- true"))
    machine.succeed("test ! -e /home/agent/third")
    print(machine.succeed(agent("agent-run --list")))
    machine.succeed("pkill -u agent -f 'sleep 1001'")
    machine.wait_until_succeeds("test -e /home/agent/third")

with subtest("a long run waits until its cores are free"):
    machine.fail(agent("agent-run --long --cores 3 --mem 50M -- true"))
    machine.succeed(agent("agent-run --long --cores 2 --mem 50M -- touch wide >/dev/null 2>&1 &"))
    machine.sleep(5)
    machine.succeed("test ! -e /home/agent/wide")
    machine.succeed("pkill -u agent -f 'sleep 1002'")
    machine.wait_until_succeeds("test -e /home/agent/wide")
    machine.succeed(agent("agent-run --long --cores 2 --mem 50M -- sleep 1004 >/dev/null 2>&1 &"))
    machine.wait_until_succeeds(agent("agent-run --list") + " | grep -q 'long.* 2  sleep 1004'")
    machine.succeed("pkill -u agent -f 'sleep 1004'")

with subtest("a short run past its time becomes a long one and goes on"):
    machine.succeed(agent("agent-run --mem 100M -- sleep 1003 >/dev/null 2>&1 &"))
    machine.wait_until_succeeds(agent("agent-run --list") + " | grep -q 'short.*sleep 1003'")
    machine.wait_until_succeeds(agent("agent-run --list") + " | grep -q 'long.*sleep 1003'")

with subtest("a killed agent-run leaves nothing behind"):
    machine.succeed("pkill -KILL -u agent -f 'agent-run.py.*sleep 1003'")
    machine.wait_until_fails("pgrep -u agent -f 'sleep 1003'")

with subtest("a new worktree gets the shared directories and the notes"):
    machine.succeed(agent("cd site && for t in merged ahead dirty fresh; do git worktree add -q -b $t .claude/worktrees/$t; done"))
    hook = machine.succeed("grep -o '/nix/store/[^\"]*agent-session-start' /etc/claude-code/managed-settings.json").strip()
    out = machine.succeed(f"echo '{{\"cwd\": \"/home/agent/site/.claude/worktrees/merged\"}}' | su - agent -c {hook}")
    assert "agent-run --long" in out, out
    machine.succeed("test -e /home/agent/site/.claude/worktrees/merged/.cache/toolchains/gcc")

with subtest("only a merged, clean and idle worktree is removed, and the clone follows main"):
    machine.succeed(agent("""
      set -e
      cd site/.claude/worktrees
      (cd ahead; git commit -q --allow-empty -m ahead)
      (cd merged; git commit -q --allow-empty -m work; git push -q origin merged:main)
      touch dirty/new
      git -C ~/site worktree lock --reason "claude session merged (pid 1 start 1)" merged
      find merged ahead dirty -exec touch -h -d "9 days ago" {} +
    """))
    out = machine.succeed("systemctl start agent-tidy-site.service; journalctl -u agent-tidy-site.service -o cat")
    print(out)
    trees = machine.succeed("ls /home/agent/site/.claude/worktrees").split()
    assert trees == ["ahead", "dirty", "fresh"], trees
    # The toolchain behind the link is still there.
    machine.succeed("test -e /home/agent/site/.cache/toolchains/gcc")
    machine.succeed(agent("cd site && test $(git rev-parse main) = $(git -C ../origin.git rev-parse main)"))
    machine.fail(agent("git -C site rev-parse -q --verify merged"))

with subtest("the user can't reach private addresses, the host can"):
    machine.succeed("curl -4 -sf --max-time 20 http://other/ >/dev/null")
    machine.fail(agent("curl -4 -sf --max-time 20 http://other/"))
