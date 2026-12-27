# CI pool

`modules/services/ci-control` and `modules/services/ci-runner`. How it works and how to set it up is in their READMEs.

## Tested

- The checks `ci-control` and `ci-runner` (stand-ins for GitHub and for the runner's program).
- The real runner, 2.338.2, reads the just-in-time config the way `run.sh` gives it, drops the variable and puts its
  files in `RUNNER_ROOT`. Tried with a made-up config, so it stopped at the key.
- GitHub answers 304 to the lists of runs that ci-control asks for, and `pull_request_creation_policy` is in its answer
  for a repo.

## Open

- Never tried: registering with the real GitHub, KVM in a CI VM, the hook in the real runner.
- Which repos `/user/repos` lists for a fine-grained token. If it also lists public repos that the token is not for,
  ci-control finds out when a job there waits for `lab`, and says so.
- GitHub's docs say that a 304 does not count for the hourly limit. If it did, ci-control would ask less often near
  the limit.
- The reserve per job (3 and 7 GiB) is a guess. Look at the units' peak memory after a week:
  `journalctl -u 'ci-job-*' | grep 'memory peak'`.

## Not chosen

- A runner per repo on each VM, as before: every repo by name in this public repo, idle memory per repo, and the token
  on each VM.
- GitHub's scale sets (`actions/scaleset`): long polling in place of asking every 15 seconds, but a public preview, one
  set per repo and label, and one more Go program to keep up to date.
- Webhooks: GitHub would have to reach the lab.
