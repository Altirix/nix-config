# ci-runner

GitHub Actions runners on the VMs `ci-1` (`10.100.6.10`) and `ci-2` (`10.100.6.11`), for private repos. GitHub's own
runners cost minutes there and stop when a payment fails. Each VM has one runner per repo, so a repo gets two jobs at
once.

| Fact | Value |
|---|---|
| Runner | nixpkgs' `services.github-runners`, one unit per repo: `github-runner-<name>` |
| A job | Takes a runner for itself. After it the runner's files and processes are gone, and it registers again |
| What stays between jobs | The Nix store. A job can add to it, not change what is there. This is what makes the next job fast |
| User | `ci-<name>`, one per repo, no sudo |
| Tools | Nix with KVM for NixOS VM tests, git, gh, jq and the usual shell tools (`homelab.ciRunner.extraPackages`). The rest comes from the repo's flake |
| Caches | cache.nixos.org and the lab's ([cache](../cache/README.md)), pull only |
| Zone | `10.100.6.0/24`: the internet, logs and time, nothing private. Nothing new on the router but the names |

## Which repos

Private ones only. A public repo's pull requests can come from anyone and change the workflow, so a runner there
would run a stranger's code in the lab. GitHub's own runners are free for public repos.

A runner asks GitHub before each job and does not start for a repo that is not private. Before you make a repo public,
remove it from `homelab.ciRunner.repos` and deploy: a runner that already waits for a job does not ask again.

This repo is public, so the names in `repos` are too.

## Security

| What | How |
|---|---|
| The token | It can change settings of the repos it is for (GitHub has no smaller right that registers a runner). Root on the VM reads it, a job can't |
| A job's own `GITHUB_TOKEN` | Comes from GitHub for that job, with the workflow's `permissions` |
| The lab | The router drops what a CI VM opens to anything private, and the unit refuses private addresses too |
| Results | Nothing built here is deployed or pushed to the cache |

Whoever can push to one of the repos can run code on the VMs, and a hole in the kernel or Nix would give them the
token. So the token is only for repos that run here.

## Set up

1. The repos are in `hosts/virtual/ci-1/default.nix` (`ci-2` uses the same list). To add one, merge a line there:

   ```nix
   homelab.ciRunner.repos.site = "octocat/private-site";
   ```

2. Deploy the hypervisors, which make the VMs' pin profiles, then install both VMs
   ([hosts/README.md](../../../hosts/README.md#add-a-vm)). They have no sops secrets, so leave out `--extra-files`.
   Put them on two hypervisors:

   ```sh
   incus init ci-1 --empty --vm -p default -p ci-1 --target bode
   incus init ci-2 --empty --vm -p default -p ci-2 --target centaurus
   ```

3. Give them their names on the router:

   ```sh
   homelab-router apply
   ```

4. Make a fine-grained token at <https://github.com/settings/personal-access-tokens/new>: "Only select repositories"
   with the repos from step 1, and the repository permission "Administration" on "Read and write". Nothing else.

5. Put it on each VM, and start the runners. The second command waits for you to paste the token, then Enter and
   Ctrl+D:

   ```sh
   ssh admin@ci-1.labs.internal
   sudo install -m 600 /dev/stdin /var/lib/ci-runner/token
   sudo systemctl start github-runner-control-deck github-runner-deploy-page
   ```

6. Check that each repo has both runners:

   ```sh
   gh api repos/Altirix/deploy-page/actions/runners --jq '.runners[] | [.name, .status] | @tsv'
   gh api repos/Altirix/BADAPPLE-Magic-Control-Deck/actions/runners --jq '.runners[] | [.name, .status] | @tsv'
   ```

A new token goes in the same way, the next job's registration uses it. GitHub mails before one expires. A repo added
later has to be added to the token too.

## In a workflow

```yaml
jobs:
  test:
    runs-on: [self-hosted, lab]
```

| Step | Here |
|---|---|
| `cachix/install-nix-action` | Sees Nix and does nothing. Its `extra_nix_config` is not used |
| `accept-flake-config`, a flake's own `substituters` | Ignored: only the caches above |
| `sudo`, `apt-get`, "Free disk space" | Fail. Skip them with `if: runner.environment == 'github-hosted'` |
| `npx playwright install` | Its browsers don't start on NixOS. Use `playwright-driver.browsers` from nixpkgs in the flake's shell |
| `container:`, `services:` | Not there, no Docker |

A job for `lab` waits up to a day when both VMs are off, it does not go to GitHub's runners.

## When a runner is missing

```sh
systemctl status 'github-runner-*'
journalctl -u github-runner-deploy-page -n 50
```

| In the journal | Why |
|---|---|
| `Condition check resulted in ... being skipped` | No token on the VM (Set up, step 5) |
| `is not private, no runner for it` | The repo is public |
| `error: 401` | The token expired |
| `error: 404` | The token is not for this repo, or the name is wrong |

A runner that fails tries again every 15 seconds and never counts as failed, so no alert tells of an expired token.

## Tests

`tests/ci-runner.nix`, with a stand-in for GitHub: no runner without a token or for a public repo, a job reads neither the
token nor another repo's files and reaches no private address, and the next job finds nothing of the last one.
