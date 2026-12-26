# Memory of the hypervisors

What was tested for `modules/services/incus/README.md`, Memory. Last update: 2026-12-26.

| Tried | Result |
|---|---|
| `memory` test without KVM | Passes in about 5 minutes |
| `damon_reclaim` with its default quota (10 ms per second), without KVM | A 1.2 GB file nobody reads: 200 MB of it dropped in 90 seconds, slower and slower. With 500 ms: 530 MB more in 20 seconds |
| `damon_reclaim` with 100 ms | About 800 of the 1200 MiB dropped in 90 seconds, the 100 MiB in use all kept |

`damon_reclaim` looks at a page twice, `min_age` apart: it marks it the first time, and drops it the second time if
nobody read it. So a file leaves after one to two times `min_age`.

`limits.memory.oom_priority` in a profile needs `restricted.containers.lowlevel` and
`restricted.virtual-machines.lowlevel` on `allow` (read in Incus 7.8.0, `internal/server/project/permissions.go`), which
also allow `raw.lxc` and `raw.qemu`. That is why a script sets the scores.

The balloon device reports free pages in Incus 7.8.0 (`driver_qemu_templates.go`). QEMU turns that off for a VM with a
passed through device.

Open:

- Nothing of it ran on a hypervisor yet. After the deploy, compare what each VM's QEMU process holds with what
  `incus list` says.
- No swap on the hypervisors (the owner, 2026-12-26: no zram there).
