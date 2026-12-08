# Balance in the lab: handoff

Read `modules/services/balance/README.md` first. This file has what a new session needs and a human does not.

Last update: 2026-12-08.

## Rules from the owner

| Rule | Detail |
|---|---|
| Generic packaging | Altirix/nix-packages has the packages and `services.balance`, with no values of the lab. All values of the lab are here: `modules/services/balance`, `hosts/virtual/balance`, the edge site. |
| Documents | Simplified English, loosely ASD-STE100 (about 80%). Short, direct sentences. No filler. No em dashes. The Balance documents follow it. The older README files do not yet. |
| Notes for Claude | Only in this folder. The README files are for humans. |
| Caddy | The owner chose it on 2026-12-06: Caddy stays on the VM as the file server behind the edge. The other choices were nginx on the VM, or an API that serves the web app. |

## State

| Item | Value |
|---|---|
| VM `balance` | Not installed. Nothing is deployed. |
| DNS, router rule | Not done. The owner does both (README, Set up). |
| nix-packages pin | Commit `e830827` (Balance `3cfc6c5`, nixpkgs 26.11). The weekly lock update moves it. |
| Demo group | On: `services.balance.demo.enable` in `hosts/virtual/balance`. The owner asked for it on 2026-12-08. |
| Migrations | Balance `3cfc6c5` has migration 0009 (the demo group), new since `b959d17`. |
| Secrets | None. The host has no `secrets.yaml` and no key in `.sops.yaml`. Backups need both. |
| Backups | Off, as on each host. `homelab.backup` already lists the database and the photos. |

## Choices that the owner did not confirm

| Choice | Value | To change it |
|---|---|---|
| Name | `balance.peacocks.me` | `hosts/virtual/balance/default.nix` and the edge site |
| Address | `10.100.2.14` | `hosts/virtual/balance/networking.nix` |
| Sign-in at the edge | None | `sso.title` on the edge site. Not tested with the app. |
| Group creation | `operator` | `homelab.balance.groupCreation` |
| Server receipt scan | Off | `services.balance.scan`. Only `anthropic` is left, the Ollama reader is gone upstream. |

## What was tested

The first runs were in a cloud container without KVM. CI then passed on the pull request and on `main` (commit `61ff515`, each check).

| Check | Result |
|---|---|
| `policy`, `lint` | Pass |
| `balance` (VM test, emulation, about 9 minutes) | Pass: the site through the edge, a group link, the live stream, a limit for each client |
| Hosts `balance`, `ionos-de`, `andromeda` | Evaluate |
| `balance` at pin `e830827`, with the demo subtest (2026-12-08, emulation, 8 minutes) | Pass. `lint` and `policy` also pass. CI did not run on it yet. |
| A real deploy, the certificate, the router rule | Not tested |

## How to test in a cloud session

| Step | Command or note |
|---|---|
| Get the other flake inputs | GitHub refuses their tarballs. For each locked input, run `nix flake prefetch "git+https://github.com/<owner>/<repo>?rev=<rev>&shallow=1"`. The hash is the same as in `flake.lock`. |
| Use the cache | Read the public key from a `checks` job log. Add `--option extra-substituters https://cache.peacocks.me/ci --option extra-trusted-public-keys <key>`. Keep signature checks on. |
| Run a VM test without KVM | Add `--option system-features "nixos-test kvm benchmark big-parallel"`. |
| Try a nix-packages change | `--override-input nix-packages path:<checkout> --no-write-lock-file` |
