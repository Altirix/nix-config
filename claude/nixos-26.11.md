# NixOS 26.11: handoff

This file has what a new session needs for the move to NixOS 26.11. Last update: 2026-12-06.

## State

| Item | Value |
|---|---|
| nix-config | On `nixos-26.11` (commit `dd3cfca` of nixpkgs, 2026-12-03). All checks pass in CI. |
| nix-packages | On `nixos-26.11`, the same nixpkgs commit. The pin here is commit `a3f57ff`. |
| Other flake inputs | Not moved. The weekly lock update moves them. |
| Deploys | None. No host runs 26.11 yet. |

## nix-packages on 26.11

| Item | Detail |
|---|---|
| Ghidra | nixpkgs has 12.2 on Java 25. `rea/ghidra.nix` only adds the ARCompact module now. |
| kicad-python | nixpkgs checks a Python version against the wheel. The version is now `0.10.0.dev0-unstable-2026-11-27`. |
| MCP SDK | nixpkgs has the Python `mcp` 2.3.0. `mcp/fdfdb-mcp.py` uses `MCPServer` (`FastMCP` is gone). kicad-mcp-pro uses nixpkgs' SDK, not its own. |
| Checks | The nix-packages checks only build. The fdfdb break showed only in the `mcp` test here. |
| Balance | `pnpm_10` replaces `pnpm_10_latest`. The hash of the pnpm store did not change. |
| Balance commit | `b959d17`, the head of upstream's `main` on 2026-12-06. |
| `balance/checks.nix` | Keeps `system.stateVersion = "26.05"`. The `balance` VM has that value, so it keeps PostgreSQL 17. |
| Merge order | Merge the nix-packages branch first (a merge commit, not a squash). The pin must be a commit of its `main`. |

## Lock file in a cloud session

`nix flake update` fails in the container (GitHub's API refuses repositories that are not attached).

| Step | Command or note |
|---|---|
| Get the commit | `nix flake prefetch --json "git+https://github.com/nixos/nixpkgs?ref=refs/heads/nixos-26.11&shallow=1"` |
| Write the lock | In `flake.lock`, set `rev`, `narHash` (the `hash` from the step before) and `lastModified` of the input's node, and `original.ref`. |
| Check | `nix flake metadata` must accept the lock. The `eval` job in CI fetches the tarball and checks the hash. |
| An input of an attached repository | `nix flake lock --override-input nix-packages github:Altirix/nix-packages/<rev>` works. It keeps `original`. |
| A fetch in the build sandbox | Add `--option extra-sandbox-paths /root/.ccr/ca-bundle.crt`. The proxy of the session signs TLS again, and the sandbox does not have its CA. |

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
| Kanidm 1.11 to 1.12 on `auth` | No check runs Kanidm. Run the upgrade check on `auth` before the deploy. `kanidmd` is on PATH only after this deploy. Before it: `sudo /proc/$(systemctl show kanidm -p MainPID --value)/exe domain upgrade-check -c /etc/kanidm/server.toml`. |
| Paperless 2.20 to 3.5, Home Assistant, InvenTree 1.3 to 1.7 on their data | No check runs them. Snapshot each VM before the deploy, backups are off. |
| The vGPU driver build on `andromeda` | It needs the GRID zip, which only the hypervisor has. |
| A deploy of a host | Not done. |
