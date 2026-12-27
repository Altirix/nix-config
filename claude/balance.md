# Balance in the lab: handoff

Read `modules/services/balance/README.md` first. This file has what a new session needs and a human does not.
How to test in a cloud session: `cloud-session.md`.

Last update: 2026-12-27.

## Rules from the owner

| Rule | Detail |
|---|---|
| Generic packaging | Altirix/nix-packages has the packages and `services.balance`, with no values of the lab. All values of the lab are here: `modules/services/balance`, `hosts/virtual/balance`, the edge site. |
| Documents | Simplified English, loosely ASD-STE100 (about 80%). Short, direct sentences. No filler. No em dashes. The Balance documents follow it. The older README files do not yet. |
| Notes for Claude | Only in this folder. The README files are for humans. |
| Caddy | The owner chose it on 2026-12-06: Caddy stays on the VM as the file server behind the edge. The other choices were nginx on the VM, or an API that serves the web app. |
| Demo group | The owner asked for it on 2026-12-08. |
| Finance | The owner decided on 2026-12-27: it stays on this VM, and the two apps are kept apart as far as is reasonable, each with the least rights it needs (`modules/services/isolate`). Do not propose a VM for it again. |

## State

| Item | Value |
|---|---|
| VM `balance` | Installed, with Finance on it. `homelab-deploy status` shows if it is behind `main`. |
| Version | nix-packages' `balance/default.nix`, at the commit in `flake.lock`. The weekly lock update moves it. |
| Sign-in | Kanidm (`balance_users`) and Balance's own passkeys. The edge has no sign-in in front. |
| Group creation | `operator`, the default of `homelab.balance.groupCreation` |
| Server receipt scan | On, with the Claude API |
| Secrets | `hosts/virtual/balance/secrets.yaml`, and `secrets/balance-sso.yaml` with auth |
| Backups | Off, as on each host. `homelab.backup` already lists the databases and the photos. |
| Dump before a migration | `balance-backup-migrate` (nix-packages' module). Look at that unit after a deploy that has new migrations. |

## What the `balance` check covers

The site through the edge, a group opened with its link, the live stream, the demo group, a limit for each client.
Finance runs beside it, with keys made for the test: neither app reaches the other's port, database or keys, Caddy's
admin port, PostgreSQL by TCP or a private address, and neither can take the other's port. It does not cover the Kanidm
sign-in, the receipt scan, Finance's calls to banks and brokers, or a real certificate.
