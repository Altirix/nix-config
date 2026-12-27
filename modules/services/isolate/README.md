# isolate

Keeps web apps apart that share a VM, its Caddy and its PostgreSQL. `hosts/virtual/balance` has two: Balance, which is
open to the internet, and Finance, which holds the keys of banks and brokers.

An app's module says what belongs to it (`homelab.isolate.<app>`): its users, its units, its port and its memory.

| What | How they are kept apart | Where |
|---|---|---|
| Files | A system user for each app, closed directories, the system read-only | `services.<app>` in nix-packages |
| Processes | An app sees only its own, has no capabilities and a system call filter | nix-packages |
| Secrets | Files of root. systemd hands each unit only the ones that it uses | the app's module |
| Databases | A role for each app, by its system user. No role connects to another's database, or to PostgreSQL's own. No TCP port | nix-packages, here |
| Ports on loopback | Only Caddy, root and the app reach the app's port. The app reaches no other port, also not Caddy | nix-packages, here |
| A port of an app that is down | A unit binds its own port only, so no neighbour can take it | here |
| Caddy | No admin port, a sandbox, one capability | here |
| The lab | An app reaches the internet, and no private address | here, and the router |
| Memory, processes | A limit for all units of an app together | here |
| Database connections | A limit for each role, below what the server takes | here |

## What stays shared

- **The kernel.** A bug in it that an app can use opens the whole VM. Only a VM for each app stops that.
- **Caddy and PostgreSQL.** They serve both apps, so a bug in one of them that an app or a visitor can use reaches both.
- **The disk and the CPU.** The CPU is shared evenly. An app can fill the disk up to its own quotas.

## Look at it

On the VM:

```sh
systemd-cgtop -1 -m system.slice
systemd-analyze security balance-api finance-api caddy
sudo nft list table inet isolate
```
