# ci-runner

GitHub Actions jobs in the lab. GitHub's own runners cost minutes for a private repo and stop when a payment fails, and
a public repo's jobs wait in one queue there.

The CI VMs are one pool, one VM on each hypervisor, for every repo of the account. [ci-control](../ci-control/README.md)
sees which jobs wait on GitHub, and starts a runner for each one on the VM with the most room.

| VM | Hypervisor | Address | CPUs | Memory | All jobs together |
|---|---|---|---|---|---|
| `ci-1` | bode | `10.100.6.10` | 8 | 16 GiB | 14 GiB |
| `ci-2` | centaurus | `10.100.6.11` | 12 | 16 GiB | 14 GiB |
| `ci-3` | andromeda | `10.100.6.13` | 8 | 16 GiB | 14 GiB |

| Fact | Value |
|---|---|
| A job | One unit, `ci-job-short@<name>` or `ci-job-long@<name>`. GitHub's runner in it is registered for one job |
| User | A new one for each job, no sudo. After the job its files and processes are gone |
| What stays between jobs | The Nix store. A job can add to it, not change what is there. This is what makes the next job fast. A long test also has the folder `$LAB_KEEP` |
| Tools | Nix with KVM for NixOS VM tests, git, gh, jq and the usual shell tools (`homelab.ciRunner.extraPackages`). The rest comes from the repo's flake |
| Caches | cache.nixos.org and the lab's ([cache](../cache/README.md)), pull only |
| Zone | `10.100.6.0/24`: the internet, logs and time, nothing private. `ci-control` reaches their ssh |

## Short jobs and long tests

| Label | For | Limit per job | Counted per job |
|---|---|---|---|
| `lab` | Everything short | 6 GiB | 3 GiB |
| `lab-long` | Long tests | 13 GiB | 7 GiB |

- ci-control fills a VM by the last column, because most jobs use less than their limit. A job that uses more counts for
  what it uses. A job over its limit loses its largest process, exit code 137.
- One long test at a time runs on each VM. Beside one that uses up to 7 GiB there is room for two short jobs.
- A long test that uses more than 11 GiB leaves no room for a new short job, which then goes to another VM. A short job
  that was already there can be stopped, exit code 137: run it again.
- Of all waiting jobs, those of the repo that holds the least memory go first. A long test that waited 30 minutes gets
  the next free room.
- A Nix build runs in the Nix daemon. It counts for the memory of all jobs together, not for the job's limit.
- When all jobs together use too much, the kernel takes a process of a short job first. Long tests give way to short
  jobs on the CPU, and use all of it when nothing else runs.

## What keeps outside code out

Anyone can open a pull request from a fork of a public repo, and it brings its own workflow. So nothing in a workflow
file keeps a fork's code off a runner, and GitHub advises against self-hosted runners for public repos for that reason.
What holds here:

| Guard | Where | What it does |
|---|---|---|
| No runner | ci-control | Starts a runner only for a job from the repo's own branches, started by an account in `homelab.ciControl.authors`, with the event `push`, `workflow_dispatch`, `schedule` or `pull_request` |
| "Restrict pull requests to collaborators" | The repo's setting on GitHub | Nobody else can open a pull request. ci-control starts nothing for a public repo without it |
| `scripts/own-code-only.sh` | The runner's job started hook, set on the VM | Checks the same as the first guard, before the workflow's first step. It is needed because GitHub gives a waiting runner any job of its repo with the same label |
| `runs-on` in the workflow | The repo | Sends a fork's job to GitHub's runners. This only saves it from waiting for nothing |

The hook kills the runner because failing is not enough: GitHub's runner goes on with the steps that have
`if: always()`, which a fork can write.

What is left:

- The runner unpacks the actions a job names before the hook runs. It runs nothing of them.
- Whoever can push to a repo can run code here. So can a dependency that a branch takes in.
- `main` of the public repos builds on GitHub's runners: deploys take what it pushes to the cache, so it must not come
  from a VM that ran a branch's code.

## What the repos share

Private and public repos use the same VMs. This is what one repo's job can see of another's:

| What | Can a job of another repo see it? |
|---|---|
| Its files, processes, temporary files | No: another user, and gone after the job |
| `$LAB_KEEP` | No: only a long test of the same repo |
| What it built with Nix, and the source that went into a build | Yes. The Nix store is one for all, and everyone can read it. A private repo's source is in it when its flake builds from it |
| Memory and cores | Limited per job and for all together |

So a bad dependency in one repo's job could read private source that another repo built here. Only jobs of your own
branches run, so it takes such a dependency. A hole in the kernel or in Nix would give a job the VM: then it can read
the other jobs that run at that time. The token that could change the repos is not here, but on `ci-control`.

A secret must not go into a Nix build, here or anywhere: it ends up in the store.

## Set up

With ci-control: [ci-control/README.md](../ci-control/README.md#set-up).

## In a workflow

```yaml
runs-on: ${{ vars.LAB_RUNNERS == 'on' && 'lab' || 'ubuntu-24.04' }}
```

A private repo without paid minutes has no GitHub runner to fall back on. It needs no variable: its workflow says
`runs-on: lab`.

A long test says so, with a time limit of its own (GitHub's default is 6 hours, the most is 5 days):

```yaml
runs-on: lab-long
timeout-minutes: 720
```

A long test finds a folder in `$LAB_KEEP` that stays after the job, to carry on from when it was stopped. It belongs to
the repo, on that VM. The next long test of the repo goes to the same VM when it has room, else to another one, where the
folder is empty. Two long tests of a repo never run on one VM at the same time. Files that nothing used for 10 days go.

A public repo also sends a fork's pull request and `main` to GitHub's: see `.github/workflows/checks.yml` and
`release.yml` here. Their `eval` job is always on GitHub's, it needs more memory than a job has here.

| Step | Here |
|---|---|
| `cachix/install-nix-action` | Sees Nix and does nothing. Its `extra_nix_config` is not used |
| `accept-flake-config`, a flake's own `substituters` | Ignored: only the caches above |
| `actions/setup-python`, `pip install` | Not usable: the Python it downloads and the programs in pip's packages are not built for NixOS. Put them in the flake's shell and run `nix develop -c python ...` |
| `sudo`, `apt-get`, "Free disk space" | Fail. Skip them with `if: runner.environment == 'github-hosted'` |
| `npx playwright install` | Its browsers don't start on NixOS. Use `playwright-driver.browsers` from nixpkgs in the flake's shell |
| `container:`, `services:` | Not there, no Docker |

## Deploy while jobs run

A deploy leaves running jobs alone, and the next job has the new config. A new `memory` of all jobs applies at once. A
reboot of the VM or its hypervisor stops its jobs. What runs:

```sh
systemctl list-units 'ci-job-*'
```

## When a job fails here

```sh
journalctl -u 'ci-job-*' -n 50
journalctl -t ci-runner
```

| In the journal | Why |
|---|---|
| `refused a job of` | The hook stopped a job that is not from the repo's own branches or accounts. On GitHub that job fails, the runner "lost communication" |
| `waits for a job of`, and nothing after it | The job was cancelled, or another runner took it. ci-control takes the runner back after 3 minutes |

A job that waits and gets no runner: [ci-control/README.md](../ci-control/README.md#when-a-job-waits).

## Tests

| Check | What |
|---|---|
| `ci-control` | Which job goes where and which one first, and which jobs count as outside code |
| `ci-runner` | Both VMs, with stand-ins for GitHub and for the runner's program: from a waiting job to the clean VM after it, and what a job can reach |

Neither uses the real GitHub.
