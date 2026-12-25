# agent-share

A share for the big files that agents generate and can make again: simulated drive images, save points, logs of long
runs. `hosts/virtual/fw-store` (`10.100.1.16`, agents zone) serves it, the firmware VMs
([agent-host](../agent-host/README.md)) use it. What can't be made again, such as vendor firmware, belongs in its repo.

```sh
agent-share put STORE.bin ymtc-x2-9060-3fjll.bin
agent-share put savepoints/ gc-under-load      # a directory becomes gc-under-load.tar.zst
agent-share list
```

| Rule | How |
| --- | --- |
| A finished file can't be changed, not by the VM that added it either | The keeper (`agent-store.service`) copies it out of the project's incoming directory. The rest is exported read-only |
| A VM adds files for its own project only, and reads those of all | One writable export per project, for one pinned address |
| A name is never replaced | `put` fails if it exists |
| A file that nobody read for `unusedDays` (30) days goes | Checked every hour |
| A project has a size limit, 150G for ig5236 | At the limit its least recently used files go, but none used in the last two days. With no room left, `put` fails |
| Nothing is backed up | |

Save points are Python pickles: loading one runs code from it. Sessions are told to load only those of their own project.

Paths on a VM: `/mnt/share/files/<project>/<name>`. A program that writes to its image needs a copy of it.

## Set up

1. Deploy the hypervisors, then install the VM ([hosts/README.md](../../../hosts/README.md#add-a-vm)). It has no sops
   secrets, so leave out `--extra-files`.
2. Run `homelab-router apply`: it makes the rule `nix-config: labs: fw-ig5236 to fw-store` (2049).
3. Deploy the firmware VMs. They mount the share at first use, and work without it.

For another project, add it to `homelab.agentShare.server.projects` in `hosts/virtual/fw-store`, and grow the disk
(`homelab.vm.disk`) to more than the limits together.

What it added, refused and removed: `journalctl -u agent-store` on fw-store.
