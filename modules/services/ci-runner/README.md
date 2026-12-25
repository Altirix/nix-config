# ci-runner

GitHub Actions runners in the lab. GitHub's own cost minutes for a private repo and stop when a payment fails, and a
public repo's jobs wait in one queue there.

| VM | Address | For | Runners |
|---|---|---|---|
| `ci-1`, `ci-2`, `ci-3` | `10.100.6.10`, `.11`, `.13` | The private repos | One per repo on each |
| `ci-public` | `10.100.6.12` | nix-config and nix-packages, their own branches only | Four and two |

| Fact | Value |
|---|---|
| Runner | nixpkgs' `services.github-runners`, one unit each: `github-runner-<name>`, numbered when a repo has several |
| A job | Takes a runner for itself. After it the runner's files and processes are gone, and it registers again |
| What stays between jobs | The Nix store. A job can add to it, not change what is there. This is what makes the next job fast |
| Memory | A repo with `homelab.ciRunner.repos.<name>.memory` has a limit per job. A job over it gets its largest process killed, exit code 137 |
| User | `ci-<name>`, one per runner, no sudo |
| Tools | Nix with KVM for NixOS VM tests, git, gh, jq and the usual shell tools (`homelab.ciRunner.extraPackages`). The rest comes from the repo's flake |
| Caches | cache.nixos.org and the lab's ([cache](../cache/README.md)), pull only |
| Zone | `10.100.6.0/24`: the internet, logs and time, nothing private. Nothing new on the router but the names |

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

1. The repos are in `hosts/virtual/ci-1/default.nix` (`ci-2` and `ci-3` use the same list) and `hosts/virtual/ci-public/default.nix`.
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
   Put `ci-1`, `ci-2` and `ci-3` on a hypervisor each:

   ```sh
   incus init ci-1 --empty --vm -p default -p ci-1 --target bode
   incus init ci-2 --empty --vm -p default -p ci-2 --target centaurus
   incus init ci-3 --empty --vm -p default -p ci-3 --target andromeda
   incus init ci-public --empty --vm -p default -p ci-public --target centaurus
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
and the next job finds nothing of the last one.
