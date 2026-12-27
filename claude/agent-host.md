# Agent VMs: what was tested

`fw-ig5236` and `agent-store` ([agent-host](../modules/services/agent-host/README.md),
[agent-share](../modules/services/agent-share/README.md)). Last update: 2026-12-26.

| Tested | Where |
|---|---|
| `tests/agent-host.nix`, `tests/agent-share.nix`: every subtest, also `--cores` and two projects on one VM | emulated VMs, no KVM, with a stand-in for Claude Code |
| REA-IG5236 `make -C rebuild/loader check` with this nixpkgs' arm binutils: identical to the vendor's | cloud container |
| REA-IG5236 `tools/tests/test_core_emu.py` with this nixpkgs' python and unicorn 2.1.4 | cloud container |
| REA-IG5236 `tools/core_emu/unicorn_patch/build.py` (its pull request 104) with this nixpkgs' cmake and gcc | cloud container |

Without KVM, run the driver itself: `nix build .#checks.x86_64-linux.agent-share.driver`, then
`result/bin/nixos-test-driver`. The part with the server gone takes minutes, NFS waits.

## Open

- A real sign-in: `claude remote-control` as the service starts it, the trust question, the SessionStart hook in a session
  that claude.ai starts, and sessions coming back after a restart.
- The xPack GCC 9.3.1 through nix-ld on the VM.
- The sizes: `homelab.vm` of both hosts, `runs`, and the share's limit are guesses until the hypervisors' cores and memory
  are known.
- A second kind of project on a VM: only tested with stand-in repos.
- REA-YS9205 and REA-SM2262EN get a VM each after the trial.
