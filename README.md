# NixOS Homelab

Flake for the homelab hosts.

- `modules/<category>/` hold the building blocks (system, disks, networking, services).
  Each is inert until enabled through `homelab.*` options and has no site values baked in.
  Real config files live next to them in `config/`, not inside the `.nix` files.
- `modules/default.nix` is what every host gets: the generic blocks plus the baseline config.
- `modules/{compute,storage,virtual,edge,printer,wsl}.nix` compose the blocks for a type of host, import
  the extra blocks it needs and hold the values shared by every host of that type.
- `hosts/` say what is specific to one machine and import one of those type modules.
- Packages nixpkgs lacks (KiCad master, REA and Ghidra, MCP servers) are built and cached in
  [Altirix/nix-packages](https://github.com/Altirix/nix-packages), a flake input (`modules/packages.nix`). Balance
  comes from there whole, packages and NixOS module (`modules/services/balance`).

## Layout

```
flake.nix      discovers hosts/<group>/<name>/default.nix, adds modules/default.nix
modules/       building blocks and host types
hosts/         one directory per machine, grouped by type
installers/    live installer and recovery systems (installers/chromebook: per board)
secrets/       sops files shared by a host type (compute.yaml, sbc.yaml) or by two hosts (paperless.yaml, sso.yaml),
               and the router's REST user for the deploy box (router.yaml)
docs/          the dead hypervisor guide, design notes
tests/         NixOS VM tests, flake checks (listed in tests/default.nix)
CLAUDE.md      the rules for AI assistant sessions
claude/        their working notes, not for humans
.github/       CI: every check on pull requests and pushes to main, a weekly flake.lock update pull request
```

| Read | For |
|---|---|
| [modules/hardware/chromebook/README.md](modules/hardware/chromebook/README.md) | Chromebooks on stock firmware: USB installer, install, A/B updates, recovery |
| [hosts/sbc/tomato.md](hosts/sbc/tomato.md) | the Google Tomato board and Talus |
| [hosts/README.md](hosts/README.md) | the hosts, adding one, installing a VM |
| [modules/README.md](modules/README.md) | what each module does |
| [modules/networking/README.md](modules/networking/README.md) | labs (VLAN 100), address pinning, labs-mesh, where the router's config lives |
| [modules/networking/router/README.md](modules/networking/router/README.md) | `homelab-router`: the hosts' names and rules on the router, its export for agents |
| [modules/services/incus/README.md](modules/services/incus/README.md) | ssh into VMs, Windows VMs, vGPU |
| [modules/services/mcp/README.md](modules/services/mcp/README.md) | MCP servers for agents, presets, who can reach them |
| [modules/services/sso/README.md](modules/services/sso/README.md) | Kanidm: the server, sign-in in front of a site, people and groups |
| [modules/services/monitoring/README.md](modules/services/monitoring/README.md) | logs, metrics, Grafana and alerts: what each host sends, how to read it |
| [modules/services/balance/README.md](modules/services/balance/README.md) | Balance: set up, values, backups |
| [modules/services/contexthole/README.md](modules/services/contexthole/README.md) | ContextHole: the trap on its own server, the dashboard VM, setting both up |
| [modules/services/finance/README.md](modules/services/finance/README.md) | Finance: set up, backups, restore |
| [modules/services/partdb/README.md](modules/services/partdb/README.md) | Part-DB |
| [modules/services/inventree/README.md](modules/services/inventree/README.md) | InvenTree |
| [modules/services/bifrost/README.md](modules/services/bifrost/README.md) | Bifrost, one API for every model provider |
| [modules/system/agents/README.md](modules/system/agents/README.md) | Claude Code on dev: agent-config hook, skills, delegate-mcp |
| [modules/services/open-webui/README.md](modules/services/open-webui/README.md) | Open WebUI, chat in the browser |
| [modules/services/ci-control/README.md](modules/services/ci-control/README.md) | hands GitHub's waiting jobs to the CI VMs: its token, set up, why a job waits |
| [modules/services/ci-runner/README.md](modules/services/ci-runner/README.md) | the CI VMs, one pool for all repos: job sizes, what keeps outside code out, what repos share, what a workflow says |
| [modules/services/agent-pool/README.md](modules/services/agent-pool/README.md) | VMs where agents of any project work: a checkout per session, no key, memory and cores shared between their runs |
| [modules/services/github-mirror/README.md](modules/services/github-mirror/README.md) | the copy of the GitHub repos: what it keeps, setting it up, getting a repo back |
| [modules/services/code/README.md](modules/services/code/README.md) | T3 Code and the coding agents on dev |
| [modules/services/vaultwarden/README.md](modules/services/vaultwarden/README.md) | Vaultwarden, passwords: what protects it, set up, what works when the lab is down |
| [modules/services/klipper/README.md](modules/services/klipper/README.md) | the printers: Klipper, Moonraker and Mainsail, webcam, alerts, deploying around a print |
| [modules/services/paperless/README.md](modules/services/paperless/README.md) | Paperless-ngx, its API for the MCP server |
| [modules/services/immich/README.md](modules/services/immich/README.md) | Immich, phone photos: what keeps them safe, its Kanidm client, restoring |
| [modules/services/cache/README.md](modules/services/cache/README.md) | the attic binary cache CI pushes to and pulls from |
| [modules/services/status/README.md](modules/services/status/README.md) | the public status page: what it shows, how to leave a site out |
| [modules/services/home/README.md](modules/services/home/README.md) | the start page: the lab's health, its tiles and links, where sign-in lands |
| [modules/services/look/README.md](modules/services/look/README.md) | the pixel look of the sign-in and start pages: random backgrounds and crabs, where they come from |
| [modules/services/blog/README.md](modules/services/blog/README.md) | the personal site: how a push to Altirix/web reaches it, making it public |
| [modules/services/ntfy/README.md](modules/services/ntfy/README.md) | ntfy: the lab's alerts on the phone, and the watchdog for when they stop |
| [modules/services/vulnerabilities/README.md](modules/services/vulnerabilities/README.md) | the weekly scan for known vulnerabilities: what reaches the phone, false alarms, what it can't see |
| [modules/services/backup/README.md](modules/services/backup/README.md) | off-host backups: what each host keeps, turning them on, restoring |
| [docs/dead-hypervisor.md](docs/dead-hypervisor.md) | a hypervisor that died: what is lost, rebuilding it, bringing its VMs back, what to do before |
| [modules/services/shares/README.md](modules/services/shares/README.md) | the storage server: setting it up, its shares, snapshots, disks |
| [modules/disks/README.md](modules/disks/README.md) | `homelab.storage`, partition labels |
| [modules/desktop/README.md](modules/desktop/README.md) | the main PC: install, Secure Boot, switching between NixOS and Windows, the Windows VM |
| [hosts/sbc/rock5c.md](hosts/sbc/rock5c.md) | the ROCK 5C Klipper hosts |
| [docs/scope-usability.md](docs/scope-usability.md) | what host-driven config covers |

## Checks

CI has two workflows. Both end in a job named `checks-passed`, which fails when any other job fails.

| Workflow | Runs on | Does | Time |
|---|---|---|---|
| `checks.yml` | each pull request | evaluates every host and check, builds the checks in `.github/ci.json` `quick`, and runs the tests that the pull request changes | a few minutes, and a few more for each test |
| `release.yml` | each push to `main`; by hand on a branch | builds every check in `tests/default.nix` and each host's system, each in its own job. On `main` it pushes what built to the cache | under an hour from the cache |

A pull request runs a check of `tests/default.nix` when that check's derivation differs from the one on `main`: a module
it imports, a package in it or the test itself changed. A change of nixpkgs in `flake.lock` changes all of them, about an
hour. Host builds are not part of it: one that fails, fails on `main`. To run everything before a merge, start `release.yml` on the branch:

```bash
gh workflow run release.yml --ref <branch>
```

The flake.lock pull request starts `release.yml` itself.

With the Actions variable `LAB_RUNNERS` on `on`, pull requests from this repo's branches and runs on a branch use the lab's
runners ([ci-runner](modules/services/ci-runner/README.md)). A fork's pull request, `main` and the job `eval` always use GitHub's.

A run on a branch pulls from the cache and pushes nothing to it. A failed push is a warning, the job keeps the result
of its build.

In `release.yml`, an aarch64 host builds on an arm runner. A host with `homelab.ci.build = false` is not built
(andromeda: its vGPU zip is added by hand). Each host's job summary shows what changed in its system against `main`
before the push, or on a branch against where it left `main`.

`.github/ci.json`:

| Key | Holds |
|---|---|
| `quick` | the checks every pull request builds. Keep them to a few minutes. |
| `freeDisk.checks`, `freeDisk.hosts` | the jobs that outgrow the runner's free disk: closures with KiCad or Ghidra (built from source), and systems over about 5 GiB unpacked (the desktops, wsl). Only these jobs delete the runner's preinstalled tools, which takes two to three minutes. Add a job here when it runs out of disk. |

| Check | Covers |
|---|---|
| `policy` | invariants on every host's evaluated config (key-only ssh, firewall, no passwords, unfree off, logs and metrics reach a collector, every sops secret's key exists, services the repo defines don't run as root) and what hosts must not share (hostId, labs, labs-mesh and lan addresses, mesh nodeId) |
| `lint` | nixpkgs-fmt (`nix fmt`), deadnix, statix (`statix.toml`), nixf-diagnose (unused arguments), shellcheck (`.shellcheckrc`), shfmt (`.editorconfig`), ruff (`ruff.toml`), actionlint, zizmor, links between the docs, a README in each service module, every sops file covered by `.sops.yaml` and encrypted, no private keys, keys and tokens of a valid length (`tests/secret-formats.toml`), `.mcp.json` and `.mcp.web.json` as `nix build .#mcp-json` makes them |
| `chromebook`, `chromebook-slots`, `tomato` | Chromebook boot formats, A/B slots, the Tomato board |
| `mcp`, `rea`, `playwright` | the MCP servers, REA and KiCad, and the playwrights on a remote runner, in VMs |
| `cache` | the attic cache: its signing key, scoped tokens, public pulls |
| `web` | the edge's front door: MCP auth (Kanidm tokens, scope keys), `from` sites, sign-in in front of `sso` sites, the access log as JSON without query strings |
| `sso` | Kanidm behind the edge: people sign in on its pages to a site, an app and MCP, without a consent page but for MCP, someone outside the group is refused, and so is a group that the config no longer names |
| `immich` | Immich behind Kanidm and the edge: it waits for its media mount and never runs without it, only a group signs in and only a group is admin, a stranger can't set it up, a photo reaches the mount, the database comes back from its dump |
| `home` | the start page: a tile for each https site, those turned off left out, links grouped, the dots tell up from down, the cards read the collector, only through its site; Kanidm's app list sends the browser home, its other pages pass through; both it and the sign-in page get the pixel look, a random background and crab, and a switch for a plain one |
| `deploy` | `homelab-deploy`: a healthy switch is kept, a failing unit or a host cut off is rolled back, a host locked by another deploy is left alone |
| `router` | `homelab-router` against a stand-in for the router: it adds what is missing, adopts what is there, leaves the rest alone |
| `monitoring` | a host's journal and metrics reach the collector, a sender can only write and is named by its address, vmalert's rules, Grafana's user only from a front door, the other UIs read only and silences only from a front door's user, its datasources and dashboards, the Edge traffic queries read access lines, site checks tell up from down, PostgreSQL reports and its exporter reads no table, a broken ZFS mirror and a disk without SMART raise their alerts, alerts reach ntfy and only the phone reads them, the heartbeat stops and the watchdog tells the phone, the status page shows up and down, each MCP and LLM panel and the MCP alerts read what agentgateway, Bifrost and the probe write |
| `agent-pool` | agents of two projects work in their own checkouts, `agent-run` gives each session the memory of its runs and lets short ones go first, a run over its memory dies alone, a session reaches no other project, no private address and not the nix daemon, the scheduler can change nothing but a session's limits |
| `vulnerabilities` | the weekly scan: hosts list their packages, the edge serves the public data to the collector alone, the phone hears of what is urgent and of hosts without a list, not of other software with the same name, patched or ignored CVEs |
| `code` | T3 Code as dev runs it: a browser that is not paired gets nothing, a pairing token opens its websocket through the front door and on the LAN, the agents are on the `PATH` |
| `contexthole` | the ContextHole trap and its dashboard: a visit arrives, the dashboard's machine reaches the trap's ssh and nothing else, only the monitoring VM reads its numbers, a break-in on the trap reaches no other machine |
| `klipper` | a printer with Klipper's Linux build as its board: Mainsail works from a trusted network and refuses others, a switch is refused during a print, each query of the Printers dashboard and both printer alerts read the metrics, the webcam starts when someone looks |
| `backup` | Part-DB backed up to a rest-server on another node, its data destroyed, restored as the backup README says, each success recorded for monitoring |
| `memory` | VMs with more memory than their hypervisor has: a VM hands page cache back to the host, the files in use last; when the host runs out, the VM with the highest OOM score goes, and Ceph's daemons and the others stay |
| `snapshots` | the VMs' nightly snapshots in Incus on ZFS, with the hypervisors' own profiles: made, named and pruned, one made by hand and `mcp-sandbox`'s reset left alone, restored as the incus README says, reported for monitoring |
| `restore-paperless`, `restore-kanidm`, `restore-balance` | the service backed up, its machine lost, and restored onto a fresh install as the backup README says: documents, passwords and ids of people, groups and receipts are back, and still there after a reboot |
| `vaultwarden` | Vaultwarden behind the edge's site: only the edge reaches its port, no account without an invitation and each one good once, a saved item comes back after a restore as its README says |
| `storage` | a storage server: the shares' datasets and snapshots, an Incus of its own that gives a VM its shares and no other directory, a power cut, a missing pool |
| `ci-control` | which CI job goes to which VM and which goes first, which jobs count as outside code |
| `ci-runner` | the CI controller and a CI VM against a stand-in for GitHub: a waiting job of any repo gets a runner, a fork's job gets none and is stopped before its first step if it meets one, a job reaches nothing private, the next one starts clean, a deploy leaves it running |
| `github-mirror` | the copy of the GitHub repos against a stand-in for GitHub: a force push, a deleted branch or repo loses nothing, one broken repo does not stop the others, nothing is written without the share |
| `balance` | Balance behind the edge's site: the web app and API through it, a group opened with its link, the live stream, each client limited by its own address; Finance beside it: neither reaches the other's database, port or keys, nor Caddy's admin port or a private address |

Every Monday Dependabot bumps the pinned actions (releases at least a week old) and `.github/workflows/update-flake-lock.yml` opens (or refreshes) a pull request from `update-flake-lock`
updating every input, and runs the checks on it.

Locally, the fast ones first:

```sh
nix flake check --no-build
nix build -L .#checks.x86_64-linux.policy .#checks.x86_64-linux.lint
nix flake check -L
```

## Secrets

```sh
ssh-keyscan -t ed25519 <host> | nix run nixpkgs#ssh-to-age   # add to .sops.yaml keys, groups and a host rule
sops updatekeys secrets/*.yaml hosts/*/*/secrets.yaml
sops hosts/<group>/<name>/secrets.yaml
```

Login is key-only as `admin`, every `modules/system/keys/admin/*.pub` is authorized on every
host and no host builds without one. There is no root or console password.

The admin devices are `desktop` and `laptop`. Each has an ssh key and a certificate for the Incus UI
(`modules/compute/incus-ui-*.crt`). For sops:

| Device | Key in `.sops.yaml` | Where sops finds it |
|---|---|---|
| `desktop` | An age key | `%APPDATA%\sops\age\keys.txt` in Windows, WSL's `SOPS_AGE_KEY_FILE` points at it (set by hand) |
| `laptop` | Its ssh key, the line in `laptop.pub` | `~/.ssh/id_ed25519`, sops' default, so nothing to set. It reads the file, not the ssh agent. A passphrase is asked for once, until WSL stops (`modules/wsl/scripts/sops-ssh-key.sh`) |

To remove a lost device, from another admin device:

1. Remove its WireGuard peer on the router (Altirix/Mikrotik, Admin tunnel).
2. Delete its `.pub`, its `.crt` with the line in `modules/compute.nix`, and its lines in `.sops.yaml`.
3. Run `sops updatekeys` as above, commit, and deploy every host.
4. Remove its certificate on a hypervisor, a deploy only adds them: `incus config trust list`, then
   `incus config trust remove <fingerprint>`.
5. Replace the value of every secret it could read. The old files stay in git's history, and its key still opens them.

## Install and deploy

```sh
nix run github:nix-community/nixos-anywhere -- --flake .#<name> root@<ip>
```

Deploy from the checkout with `homelab-deploy` (on the WSL box, elsewhere `nix run .#homelab-deploy --`). It
builds, switches, checks the host and rolls it back when the switch breaks it:

```sh
homelab-deploy switch auth monitoring     # one at a time, in this order, the first failure stops the rest
homelab-deploy switch andromeda           # a hypervisor goes on its own, see below
homelab-deploy status                     # what every host runs against origin/main (fetched first)
homelab-deploy status --rev HEAD --no-fetch
```

Launchpad, the deployment page, does the same from a browser, and tries branches out on a host for a while
([modules/services/launchpad/README.md](modules/services/launchpad/README.md)).

Where a host is reached and built comes from its config (`homelab.deploy`, modules/system/deploy): VMs at
`<name>.labs.internal`, built here and copied over; the hypervisors at `<name>.mgmt.internal`, each building its own
closure. ionos-de is at `ionos.wg` (the router's DNS, through the
tunnel). Hosts the flake has no address for (wsl, the SBCs, the chromebook installers) aren't deployed or
reported by it until their `homelab.deploy.host` is set; use `nixos-rebuild` for them.

A switch:

1. builds every named host's closure first, so a config that doesn't build touches no host,
2. arms a timer on the host that switches back to what was running unless the deploy confirms within
   `rollbackAfter` (300 s, hypervisors 900 s), so a host the switch cuts off (network, ssh) comes back on its own,
3. switches in a transient unit, which finishes even if ssh drops,
4. waits for systemd's jobs to finish (`settleTimeout`, 120 s, hypervisors 300 s) and a few seconds more, then
   compares the failed units with those failed before the switch,
5. if nothing new failed, cancels the timer. Otherwise it prints the new failures with their journal, switches
   back at once and exits non-zero.

Before step 2 it locks every host of the run, and for a hypervisor the other hypervisors too. Another deploy, from this
box or another one, then stops and says who has the host. The lock is `/run/homelab-deploy.lock` on the host. It goes
when the run ends, by itself some time after a run that was killed, and with:

```sh
homelab-deploy unlock <name>.labs.internal
```

Units already failed before the switch are reported but don't fail it, so a deploy can fix them. A rollback leaves
the failed generation in the boot menu, not as the default. Exit codes: 0 healthy, 1 failed and back on the
previous generation or nothing changed (`status`: a host isn't on the revision or is unreachable), 2 failed and the rollback isn't
confirmed (unreachable after `rollbackAfter` plus 3 minutes: go to its console), 64 usage.

The hypervisors carry ceph's mons and every VM, so the tool only deploys them one per run (`homelab.deploy.alone`):
check `ceph -s` before the next, ceph recovering isn't a failed unit. A failed one is rolled back like any host, and
that rollback restarts ceph and incus once more. `--keep-failed` reports failed units but keeps the new generation
(exit 1), for when switching back would hurt more than the failure; a host the switch cuts off still rolls itself
back.

`status` reads `nixos-version --configuration-revision` over ssh: up to date, behind or ahead of the revision by
some commits, diverged, dirty (built from an uncommitted tree), or unreachable with ssh's reason.

The hosts' public keys are in `modules/system/deploy/host-keys.json` (`homelab.deploy.hostKey`). A host that is in it
must have that key. For another one the box keeps the key that it meets first, and refuses it when it changes. Add the
hosts that this box knows, and look at the change before you commit it:

```sh
homelab-deploy host-keys > /tmp/host-keys.json
mv /tmp/host-keys.json modules/system/deploy/host-keys.json && git diff modules/system/deploy
```

A host that you install again has a new key: change its line too.

`nixos-rebuild` works as before, without the checks:

```sh
nixos-rebuild switch --flake .#<name> --target-host admin@<name>.labs.internal --sudo
nixos-rebuild switch --flake .#<h> --target-host admin@<h>.mgmt.internal --build-host admin@<h>.mgmt.internal --sudo
```

VMs and the printers install differently, see [hosts/README.md](hosts/README.md) and
[hosts/sbc/rock5c.md](hosts/sbc/rock5c.md).

