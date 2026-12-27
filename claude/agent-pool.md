# Agent pool: what was tested

[modules/services/agent-pool](../modules/services/agent-pool/README.md). Last update: 2026-12-27.

| Tested | Where |
|---|---|
| `tests/agent-pool.nix`, every subtest | emulated VMs, no KVM |

## Things to know

- A run's process must stay in its session's unit. Switchboard freezes the unit while git reads the session's files as the
  gateway's user. A process in a scope of its own would go on, and could swap in a link in the meantime. So `agent-runs`
  raises the unit's limits and moves nothing.
- One OOM kill would stop the whole unit with systemd's default, so the VM sets `DefaultOOMPolicy=continue`.
- Without KVM, build `.#checks.x86_64-linux.agent-pool.driver`, then run `result/bin/nixos-test-driver`.

## Open

- A real session from claude.ai: sign-in, a job of hours, the pull request from the session's branch.
- Switchboard has no sign of a job that runs between two calls, so the idle limits are long (12 h, 2 h when others wait).
- Files that sessions of a project share, such as toolchains and drive images: not built yet.
- `relay.others`: its unit was only built, not run against a gateway.
