# agent-host

Agent sessions that run on a VM here and are steered from claude.ai, with Claude Code's
[Remote Control](https://code.claude.com/docs/en/remote-control). `hosts/virtual/fw-ig5236` (`10.100.1.15`, agents zone)
uses it for the IG5236 firmware. The VM only connects out, so nothing is published.

| Fact | Value |
| --- | --- |
| User | `agent`, no sudo. Its sign-ins, clones and worktrees are in `/home/agent` |
| Server | `agent-host-<repo>.service`, one per repo. It serves up to `sessions` sessions at the same time |
| Session | Its own worktree and branch from the latest default branch, in `<clone>/.claude/worktrees` |
| Restart | On its own after a crash, a reboot or a long network outage. A deploy leaves it running |
| Network | The internet. The user can't open a connection to a private address (nftables, and the router's zone rules) |

This repo is public, so the names in `homelab.agentHost.repos` are too.

## One clone

Nobody clones or switches branches. `agent-tidy-<repo>.timer` runs every 10 minutes:

- It fetches, and moves the clone's default branch forward. It never merges or resets work of somebody else.
- It removes a worktree when its commits are merged on GitHub, nothing in it is uncommitted or untracked, no process uses
  it, and no file changed for `idleDays` (3) days. Gitignored files in it go too.
- It keeps all others and says why: `journalctl -u agent-tidy-<repo> -n 20`. A branch that GitHub merged with "squash"
  counts as not merged, remove such a worktree by hand.

## Runs

Sessions start simulations, test suites and big builds with `agent-run`. Each session is told so when it starts.

```sh
agent-run --mem 4G -- make test
agent-run --long --mem 12G -- python3 soak.py
agent-run --list
```

| Rule | Value on fw-ig5236 |
| --- | --- |
| A run over its `--mem` is killed, alone | 4G if not given |
| A short run goes before long ones | 50 times the CPU share |
| A short run that takes longer than `shortSeconds` goes on with a long run's share | 10 minutes |
| Long runs never take the last `shortReserve` of the memory | 6G of 22G |
| Long runs at the same time | 7 |
| What does not fit waits, first come first served | |
| What a session runs without `agent-run` shares the server's memory | 8G |

A short run that became long keeps its memory, so it can hold a part of the reserve until it ends.

Files for other sessions go on the share: [agent-share](../agent-share/README.md).

## Set up

1. Install the VM ([hosts/README.md](../../../hosts/README.md#add-a-vm)), then run `homelab-router apply`. It has no sops
   secrets, so leave out `--extra-files`.
2. Make a fine-grained token at <https://github.com/settings/personal-access-tokens/new>: "Only select repositories" with
   this one repo, and "Contents", "Pull requests" and "Issues" on "Read and write", "Actions" on "Read-only".
3. On the VM, as `agent`:

   ```sh
   sudo -iu agent
   gh auth login --hostname github.com --git-protocol https --with-token   # paste the token, Enter, Ctrl+D
   gh repo clone Altirix/REA-IG5236 ig5236
   git config --global user.name "<name>" && git config --global user.email "<email>"
   claude auth login
   cd ~/ig5236 && claude   # accept the trust question, then /exit
   sh tools/match/fetch_toolchain.sh
   if [ -f tools/core_emu/unicorn_patch/build.py ]; then python3 tools/core_emu/unicorn_patch/build.py; fi   # a faster simulator
   exit
   ```

4. Start it: `sudo systemctl start agent-tidy-ig5236 agent-host-ig5236`. From then on it starts with the VM.

A new version of Claude Code comes with a deploy, and is used after `sudo systemctl restart agent-host-<repo>`. The
sessions come back after it, what they were running does not.
