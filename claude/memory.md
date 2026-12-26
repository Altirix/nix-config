# Memory of the hypervisors

What was tested for `modules/services/incus/README.md`, Memory. Last update: 2026-12-26.

| Tried | Result |
|---|---|
| `memory` test without KVM | Passes in about 5 minutes |
| `memory.reclaim` of the root cgroup, a quarter of the cache each time | A 100 MiB file that is read every second stays whole until nothing else is left of 1200 MiB that nobody reads. The same with the multi-generational LRU (the default) and without it |
| `damon_reclaim` | Given up. In 6.18 `folio_mark_accessed` returns early with the multi-generational LRU, so DAMON does not see `read()` and takes a file in use for an idle one |

A `systemd-run` unit in a test VM has no coreutils on its `PATH`: a stand-in for a file in use must show that it reads.

`limits.memory.oom_priority` in a profile needs `restricted.containers.lowlevel` and
`restricted.virtual-machines.lowlevel` on `allow` (read in Incus 7.8.0, `internal/server/project/permissions.go`), which
also allow `raw.lxc` and `raw.qemu`. That is why a script sets the scores.

The balloon device reports free pages in Incus 7.8.0 (`driver_qemu_templates.go`). QEMU turns that off for a VM with a
passed through device.

Open:

- Nothing of it ran on a hypervisor yet. After the deploy, compare what each VM's QEMU process holds with what
  `incus list` says.
- No swap on the hypervisors (the owner, 2026-12-26: no zram there).
