# agent-share

A share for the big files that agents generate and can make again: disk images, save points, datasets, logs of long
runs. `hosts/virtual/agent-store` (`10.100.1.16`, agents zone) serves it, the agent VMs
([agent-host](../agent-host/README.md)) use it. What can't be made again belongs in its repo.

```sh
agent-share put STORE.bin ymtc-x2-9060-3fjll.bin
agent-share put savepoints/ gc-under-load      # a directory becomes gc-under-load.tar.zst
agent-share list
```

| Rule | How |
| --- | --- |
| A finished file can't be changed, not by the VM that added it either | The keeper (`agent-store.service`) copies it out of the project's incoming directory. The rest is exported read-only |
| A VM adds files for its own projects only, and reads those of all | One writable export per project, for one pinned address |
| With several projects on a VM, `put` takes the one whose clone or worktree it is run in | The clone has the project's name |
| A name is never replaced | `put` fails if it exists |
| A file that nobody read for `unusedDays` (30) days goes | Checked every hour |
| A project has a size limit, 150G for ig5236 | At the limit its least recently used files go, but none used in the last two days. With no room left, `put` fails |
| Nothing is backed up | |

Some files run code when they are loaded, such as save points that are Python pickles. Sessions are told to load only
those of their own project.

Paths on a VM: `/mnt/share/files/<project>/<name>`. A program that writes to its image needs a copy of it.

## Set up

1. Deploy the hypervisors, then install the VM ([hosts/README.md](../../../hosts/README.md#add-a-vm)). It has no sops
   secrets, so leave out `--extra-files`.
2. Run `homelab-router apply`: it makes the rule `nix-config: labs: fw-ig5236 to agent-store` (2049).
3. Deploy the agent VMs. They mount the share at first use, and work without it.

## Another project

1. Add it to `homelab.agentShare.server.projects` in `hosts/virtual/agent-store`, with the address of its VM, and grow the
   disk (`homelab.vm.disk`) to more than the limits together.
2. Add its name to `homelab.agentShare.client.projects` on that VM. With several there, use the names of the clones.

What it added, refused and removed: `journalctl -u agent-store` on agent-store.
