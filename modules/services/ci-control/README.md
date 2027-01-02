# ci-control

Hands GitHub's waiting jobs to the CI VMs ([ci-runner](../ci-runner/README.md)). GitHub has no runner for a whole
personal account, only for one repo. So this service gets a new one for each job, for every repo that its token is for.

| Fact | Value |
|---|---|
| Host | `hosts/virtual/ci-control`, `10.100.6.12`, 1 CPU and 1 GiB |
| Which repos | All that the token is for. A new repo needs no change here, only on the token |
| Every 15 seconds | Asks GitHub for the waiting jobs, and the CI VMs for what they run |
| A new repo | A repo without a push in the last day that never used the lab is asked about every 5 minutes |
| For each waiting job | Gets a just-in-time config from GitHub, a registration for one job, and starts a runner with it over ssh |
| From outside | Nothing reaches it. It asks GitHub, there is no webhook |
| When it is down | New jobs wait, up to a day. Running jobs go on |

It keeps nothing that matters: after a restart the VMs say what runs. The rules for who goes first are in the
[ci-runner README](../ci-runner/README.md#short-jobs-and-long-tests).

An answer from GitHub that did not change does not count for its limit of 5000 calls an hour. With under 1000 calls left
it asks every 2 minutes.

## Security

| What | How |
|---|---|
| The token | It has admin rights on the repos, because GitHub has no smaller right that registers a runner. That is why it is on a VM of its own, where no job runs. The service gets it as a systemd credential, only root reads the file |
| Its ssh key | On a CI VM it can list, start and stop jobs, and nothing else (`accept.py`, its forced command). It works from this VM's address only |
| What a CI VM gets | A registration for one job of one repo |
| A CI VM that is taken over | Can't reach this VM: the router lets the CI zone open nothing private |
| The CI VMs' host keys | Noted at the first connection. After a new install of one, see [When a job waits](#when-a-job-waits) |

## Set up

Before it, deploy the hypervisors, which make the VMs' pin profiles.

1. For each public repo, let only collaborators open pull requests. Without it the repo gets no runner:

   ```sh
   gh api -X PATCH repos/Altirix/nix-config -f pull_request_creation_policy=collaborators_only
   gh api -X PATCH repos/Altirix/nix-packages -f pull_request_creation_policy=collaborators_only
   ```

   On the web it is under Settings, General, Features, Pull requests.

2. Install `ci-control` ([hosts/README.md](../../../hosts/README.md#add-a-vm)). It has no sops secrets, so leave out
   `--extra-files`. Then give the VMs their names and `ci-control` its way to them on the router:

   ```sh
   incus init ci-control --project ci --empty --vm -p default -p ci-control
   ```

   ```sh
   homelab-router apply
   ```

3. On `ci-control`, show its ssh key:

   ```sh
   sudo cat /var/lib/ci-control-token/id.pub
   ```

   Save the line as `hosts/virtual/ci-control/id.pub` and merge it. It is a public key.

4. Install the CI VMs, one on each hypervisor, also without `--extra-files`:

   ```sh
   incus init ci-1 --project ci --empty --vm -p default -p ci-1 --target bode
   incus init ci-2 --project ci --empty --vm -p default -p ci-2 --target centaurus
   incus init ci-3 --project ci --empty --vm -p default -p ci-3 --target andromeda
   ```

5. Make a fine-grained token at <https://github.com/settings/personal-access-tokens/new>:

   | Field | Value |
   |---|---|
   | Resource owner | Your account |
   | Expiration | A year. GitHub mails before it expires |
   | Repository access | "Only select repositories", with each repo that may use the lab. Or all of them |
   | Repository permissions | "Actions" on "Read-only", "Administration" on "Read and write". "Metadata" comes with it. Nothing else |

6. On `ci-control`, put it there. The first command waits for you to paste the token, then Enter and Ctrl+D:

   ```sh
   sudo install -m 600 /dev/stdin /var/lib/ci-control-token/token
   sudo systemctl restart ci-control
   journalctl -fu ci-control
   ```

   It says `ready` for each CI VM.

7. Send a repo's jobs to the lab:

   ```sh
   gh api -X POST repos/Altirix/nix-config/actions/variables -f name=LAB_RUNNERS -f value=on
   ```

   Turn it off when the lab is down: a job for `lab` waits up to a day, it does not go to GitHub's runners.

   ```sh
   gh api -X PATCH repos/Altirix/nix-config/actions/variables/LAB_RUNNERS -f value=off
   ```

A new token goes in with step 6. To add a repo, add it to the token, and do step 1 if it is public.

## When a job waits

On `ci-control`:

```sh
journalctl -u ci-control -n 50
```

| In the journal | Why |
|---|---|
| Nothing at all | No token (Set up, step 6) |
| `no answer` | The CI VM is down, does not know the key (step 3), or the router's rule is missing (step 2). It says what ssh said |
| `no answer: ... HOST IDENTIFICATION HAS CHANGED` | The CI VM was installed again. `sudo rm /var/lib/private/ci-control/known_hosts` |
| `it is public and anyone can open a pull request` | Step 1 is missing. It looks again after an hour, or after `sudo systemctl restart ci-control` |
| `the token is not for it` | Add the repo to the token, then as above |
| `not from its own branches or accounts` | Outside code, or an account that is not in `homelab.ciControl.authors` |
| `GitHub: 401` | The token expired |

Nothing there about a job that waits: all VMs are full, or its labels are not just `lab` or `lab-long`.
