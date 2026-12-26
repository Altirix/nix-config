# ci-runner

GitHub Actions runners in the lab. GitHub's own cost minutes for a private repo and stop when a payment fails, and a
public repo's jobs wait in one queue there.

| VM | Address | For | Runners |
|---|---|---|---|
| `ci-1`, `ci-2`, `ci-3` | `10.100.6.10`, `.11`, `.13` | The private repos | One per repo on each, and four for long tests (below) |
| `ci-public` | `10.100.6.12` | nix-config and nix-packages, their own branches only | Four and two |

| Fact | Value |
|---|---|
| Runner | nixpkgs' `services.github-runners`, one unit each: `github-runner-<name>`, numbered when a repo has several |
| A job | Takes a runner for itself. After it the runner's files and processes are gone, and it registers again |
| What stays between jobs | The Nix store. A job can add to it, not change what is there. This is what makes the next job fast. A long test also has the folder `$LAB_KEEP` |
| Memory | A limit per job, and one for all jobs of a VM together. Over it the largest process is killed, exit code 137 |
| User | `ci-<name>`, one per runner, no sudo |
| Tools | Nix with KVM for NixOS VM tests, git, gh, jq and the usual shell tools (`homelab.ciRunner.extraPackages`). The rest comes from the repo's flake |
| Caches | cache.nixos.org and the lab's ([cache](../cache/README.md)), pull only |
| Zone | `10.100.6.0/24`: the internet, logs and time, nothing private. Nothing new on the router but the names |

## Private repos: short jobs and long tests

A runner belongs to one repo, GitHub has none for a whole personal account. So each repo has its own on each VM. The
long simulator tests of the firmware repos have separate runners with their own label, so a short job never waits behind
one:

| Label | For | Limit per job | At once |
|---|---|---|---|
| `lab` | Everything short | 4 GB for the firmware repos, 6 GB for the others | Three per repo, one on each VM |
| `lab-long` | Long tests | 10 GB, rea-sm2262en 6 GB | rea-ig5236 two, rea-ys9205 one, rea-sm2262en one |

| VM | Hypervisor | CPUs | Memory | All jobs together | Long tests |
|---|---|---|---|---|---|
| `ci-1` | bode | 8 | 16 GiB | 14 GB | rea-ig5236 |
| `ci-2` | centaurus | 12 | 24 GiB | 22 GB | rea-ig5236, rea-ys9205 |
| `ci-3` | andromeda | 8 | 12 GiB | 10 GB | rea-sm2262en |

The long tests of a VM always fit in it together. Short jobs beside them can be too many: then the kernel takes a short
one first. Long tests give way to short jobs on the CPU, and use all of it when nothing else runs.

This repo is public, so the names in `homelab.ciRunner.repos` are too.

## Public repos

Anyone can open a pull request from a fork, and it brings its own workflow. So nothing in a workflow file keeps a
fork's code off a runner, and GitHub advises against self-hosted runners for public repos for that reason. What
holds here:

| Guard | Where | What it does |
|---|---|---|
| `scripts/own-code-only.sh` | The runner's job started hook, set on the VM | Runs before the workflow's first step and reads the event GitHub sent. Passes `push`, `workflow_dispatch`, `schedule`, and a pull request whose branch is in the repo itself. For all else it kills the runner |
| "Require approval for all external contributors" | The repo's setting on GitHub | An outsider's run does not start before you approve it. A runner checks the setting before each job and does not start without it |
| `runs-on` in the workflow | The repo | Sends a fork's job to GitHub's runners. This only saves it from being refused |

The hook kills the runner because failing is not enough: GitHub's runner goes on with the steps that have
`if: always()`, which a fork can write.

What is left:

- The runner unpacks the actions a job names before the hook runs. It runs nothing of them, but a hole in the runner
  itself would be open to a fork's job that you approved.
- Whoever can push to the repo can run code here. So can a dependency that a branch takes in, such as one from
  Dependabot.
- `main` builds on GitHub's runners: deploys take what it pushes to the cache, so it must not come from a VM that ran a
  branch's code.

## Security

| What | How |
|---|---|
| The token | It can change settings of the repos it is for (GitHub has no smaller right that registers a runner). Root on the VM reads it, a job can't |
| A job's own `GITHUB_TOKEN` | Comes from GitHub for that job, with the workflow's `permissions` |
| The lab | The router drops what a CI VM opens to anything private, and the unit refuses private addresses too |
| Private and public | Never on one VM: a runner does not start for a repo of the other kind |
| Results | Nothing built here is deployed or pushed to the cache |

A hole in the kernel or Nix would give a job the token. The one on `ci-public` is for nix-config, and with it someone
could give themselves write access to what the lab deploys. So use a token of its own for each kind, and look at what a
deploy brings.

Before you change a repo from private to public or back, remove it from `homelab.ciRunner.repos` and deploy: a runner
that already waits for a job does not ask again.

## Set up

1. The repos are in `hosts/virtual/ci-1/private-repos.nix`, for all three VMs, and `hosts/virtual/ci-public/default.nix`.
   To add one, merge a line there:

   ```nix
   homelab.ciRunner.repos.site.repo = "octocat/private-site";
   ```

2. For each public repo, make every outsider's run wait for you:

   ```sh
   gh api -X PUT repos/Altirix/nix-config/actions/permissions/fork-pr-contributor-approval -f approval_policy=all_external_contributors
   gh api -X PUT repos/Altirix/nix-packages/actions/permissions/fork-pr-contributor-approval -f approval_policy=all_external_contributors
   ```

3. Deploy the hypervisors, which make the VMs' pin profiles, then install the VMs
   ([hosts/README.md](../../../hosts/README.md#add-a-vm)). They have no sops secrets, so leave out `--extra-files`.
   `ci-1`, `ci-2` and `ci-3` have the size of what is free on their hypervisor. `ci-public` takes 32 GiB, which does not
   fit beside `ci-2` on centaurus: find it another place, or make one of them smaller, before you create it.

   ```sh
   incus init ci-1 --empty --vm -p default -p ci-1 --target bode
   incus init ci-2 --empty --vm -p default -p ci-2 --target centaurus
   incus init ci-3 --empty --vm -p default -p ci-3 --target andromeda
   incus init ci-public --empty --vm -p default -p ci-public --target <hypervisor>
   ```

4. Give them their names on the router:

   ```sh
   homelab-router apply
   ```

5. Make two fine-grained tokens at <https://github.com/settings/personal-access-tokens/new>, one for the private repos
   and one for the public ones: "Only select repositories" with the repos from step 1, and the repository permission
   "Administration" on "Read and write". Nothing else.

6. Put its token on each VM, and start the runners. The first command waits for you to paste the token, then Enter and
   Ctrl+D. On `ci-1`, `ci-2` and `ci-3`:

   ```sh
   sudo install -m 600 /dev/stdin /var/lib/ci-runner/token
   sudo systemctl start github-runner-{control-deck,deploy-page,rea-ig5236,rea-ys9205,rea-sm2262en}
   ```

   Then the runners for long tests:

   ```sh
   sudo systemctl start github-runner-rea-ig5236-long                 # ci-1
   sudo systemctl start github-runner-rea-{ig5236,ys9205}-long        # ci-2
   sudo systemctl start github-runner-rea-sm2262en-long               # ci-3
   ```

   On `ci-public`:

   ```sh
   sudo install -m 600 /dev/stdin /var/lib/ci-runner/token
   sudo systemctl start github-runner-nix-config-{1..4} github-runner-nix-packages-{1..2}
   ```

7. Check that the runners are there:

   ```sh
   gh api repos/Altirix/nix-config/actions/runners --jq '.runners[] | [.name, .status] | @tsv'
   ```

8. Send the repo's jobs to them:

   ```sh
   gh api -X POST repos/Altirix/nix-config/actions/variables -f name=LAB_RUNNERS -f value=on
   ```

   Turn it off when the VM is down: a job for `lab` waits up to a day, it does not go to GitHub's runners.

   ```sh
   gh api -X PATCH repos/Altirix/nix-config/actions/variables/LAB_RUNNERS -f value=off
   ```

A private repo without paid minutes has no GitHub runner to fall back on. It needs no variable: its workflow says
`runs-on: lab`.

A new token goes in the same way, the next job's registration uses it. GitHub mails before one expires. A repo added
later has to be added to the token too.

## In a workflow

For a private repo, with the variable from step 8:

```yaml
runs-on: ${{ vars.LAB_RUNNERS == 'on' && 'lab' || 'ubuntu-24.04' }}
```

A long test says so, with a time limit of its own (GitHub's default is 6 hours, the most is 5 days):

```yaml
runs-on: lab-long
timeout-minutes: 720
```

What a job builds with Nix runs in the Nix daemon, outside the memory limits.

A long test finds a folder in `$LAB_KEEP` that stays after the job, to carry on from when it was stopped. It belongs to
that repo's `lab-long` runner on that VM: a rerun on another VM does not see it. Files that nothing used for 10 days go.

A public repo also sends a fork's pull request and `main` to GitHub's: see `.github/workflows/checks.yml` and
`release.yml` here.

| Step | Here |
|---|---|
| `cachix/install-nix-action` | Sees Nix and does nothing. Its `extra_nix_config` is not used |
| `accept-flake-config`, a flake's own `substituters` | Ignored: only the caches above |
| `actions/setup-python`, `pip install` | Not usable: the Python it downloads and the programs in pip's packages are not built for NixOS. Put them in the flake's shell and run `nix develop -c python ...` |
| `sudo`, `apt-get`, "Free disk space" | Fail. Skip them with `if: runner.environment == 'github-hosted'` |
| `npx playwright install` | Its browsers don't start on NixOS. Use `playwright-driver.browsers` from nixpkgs in the flake's shell |
| `container:`, `services:` | Not there, no Docker |

## Deploy while jobs run

A deploy does not stop a job and does not wait for one. Each runner changes when it is safe for it:

| Runner | What a switch does |
|---|---|
| Idle | Starts again with the new config at once (`ci-runner-refresh.service`) |
| Has a job | Goes on with the old config until the job ends, then starts with the new one. For a long test that can take days |

What still reaches a running job:

- New memory limits and CPU weights apply at once. A limit below what the job uses can kill its largest process.
- A runner that is no longer in the config is stopped, with its job. That is so for a repo taken out, and when `runners`
  goes from one to more, which gives them other names.
- A reboot of the VM or its hypervisor stops every job. A long test can go on from `$LAB_KEEP`.

Before one of those, look which runners have a job:

```sh
ps -C Runner.Worker -o user:32,lstart
```

After a switch, this names the runners that still have the old config:

```sh
journalctl -u ci-runner-refresh -n 20
```

## When a runner is missing

```sh
systemctl status 'github-runner-*'
journalctl -u 'github-runner-*' -n 50
journalctl -t ci-runner
```

| In the journal | Why |
|---|---|
| A condition that was not met | No token on the VM (Set up, step 6) |
| `is not private`, `is not public` | The repo is of the other kind |
| `without approval` | The setting of step 2 is missing |
| `refused a job of` | The hook stopped a job that is not from the repo's own branches. On GitHub that job fails, the runner "lost communication" |
| `error: 401` | The token expired |
| `error: 404` | The token is not for this repo, or the name is wrong |

A runner that fails tries again every 15 seconds and never counts as failed, so no alert tells of an expired token.

## Tests

`tests/ci-runner.nix`, with a stand-in for GitHub and for the runner's program: no runner without a token, for a repo of
the other kind, or for a public one that runs outsiders' code without approval. No step of a fork's job runs, those
with `if: always()` included. A job reads neither the token nor another repo's files and reaches no private address,
and the next job finds nothing of the last one. A switch during a job leaves the job and its Nix build alone.
