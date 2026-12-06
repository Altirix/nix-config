# NixOS 26.11: handoff

This file has what a new session needs for the move to NixOS 26.11. Last update: 2026-12-06.

## State

| Item | Value |
|---|---|
| nix-config | On `nixos-26.11` (commit `dd3cfca` of nixpkgs, 2026-12-03). All checks pass in CI. |
| nix-packages | Still on `nixos-26.05`. The port is open (below). |
| Mixed releases | The hosts use the packages that nix-packages built on 26.05. The `mcp`, `rea` and `balance` checks pass with that. |
| Other flake inputs | Not moved. The weekly lock update moves them. |
| Deploys | None. No host runs 26.11 yet. |

## Open: port nix-packages to 26.11

The owner gave this task to the next session. `nix flake check --no-build` in nix-packages fails on 26.11 in two places.

| Failure | Where | What changed in nixpkgs |
|---|---|---|
| `unexpected argument 'openjdk21'` | `rea/ghidra.nix`, `ghidra-bin.override { openjdk21 = openjdk25; }` | `ghidra-bin` is 12.2 and takes `openjdk25` itself. The override of the JDK, the version and the source is probably not necessary. The ARCompact part stays. |
| `without required argument "pnpm_10_latest"` | `balance/pnpm-deps.nix`, `balance/server.nix`, `balance/web.nix` | The attribute is gone. nixpkgs has `pnpm_10`, `pnpm_11`, `pnpm_12`. Another pnpm can change the hash of the pnpm store (`balance/default.nix` tells how to get the new one). |

Steps:

1. In nix-packages, set `nixos-26.11` in `flake.nix` and move the lock (Lock file, below).
2. Fix the two failures. Run `nix flake check --no-build` until it passes.
3. Start its `checks` workflow on the branch. It builds each package (KiCad and Ghidra take long without the cache).
4. Keep `system.stateVersion = "26.05"` in `balance/checks.nix`. The `balance` VM has that value, so it keeps PostgreSQL 17.
5. In nix-config, move the nix-packages pin to the new commit and run the checks. `mcp`, `rea` and `balance` test what the packages do.
6. Then update the comment on the `nix-packages` input in `flake.nix` if it changed.

## Lock file in a cloud session

`nix flake update` fails in the container (GitHub's API refuses repositories that are not attached).

| Step | Command or note |
|---|---|
| Get the commit | `nix flake prefetch --json "git+https://github.com/nixos/nixpkgs?ref=refs/heads/nixos-26.11&shallow=1"` |
| Write the lock | In `flake.lock`, set `rev`, `narHash` (the `hash` from the step before) and `lastModified` of the input's node, and `original.ref`. |
| Check | `nix flake metadata` must accept the lock. The `eval` job in CI fetches the tarball and checks the hash. |

## What 26.11 changed here

| Area | Change |
|---|---|
| nginx | 1.30.8. HTTP/2 is on again. |
| vGPU | `requireFile` marks the GRID zip unfree. The unfree rule in `modules/services/vgpu/common.nix` lets it through. |
| avahi | The publish options have new names (`modules/sbc.nix`). |
| Part-DB | 2.20. The module makes its share directory, the workaround is gone. |
| Paperless | 3.5. The override that skipped a test is gone. The package builds with its tests. |
| Home Assistant | 2026.11. It reads the `http` settings from YAML one time, then keeps them in its storage. |
| context7 | 4.7. It refuses clients without a key unless `MCP_AUTH_ENFORCEMENT=observe` (set in the preset). |
| fetch | 2.5. It refuses private addresses unless `--allow-private-ips` (only the `mcp` check sets it). |
| vgpu4nixos | Prints warnings (nested `nativeBuildInputs`, `xorg.*` names). Its pin is the head of its repository. |

## Not tested

| Item | Why |
|---|---|
| Kanidm 1.11 to 1.12 on `auth` | No check runs Kanidm. Run `kanidmd domain upgrade-check` on `auth` before the deploy. |
| Paperless 2.20 to 3.5, Home Assistant, InvenTree 1.3 to 1.7 on their data | No check runs them. Snapshot each VM before the deploy, backups are off. |
| The vGPU driver build on `andromeda` | It needs the GRID zip, which only the hypervisor has. |
| A deploy of a host | Not done. |
