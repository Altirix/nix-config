# balance

[Balance](https://github.com/Altirix/balance) is a bill splitting app without accounts.

| Item | Value |
|---|---|
| Host | `hosts/virtual/balance`, `10.100.2.14`, apps zone |
| Address | `https://balance.peacocks.me`, through the edge |
| Edge site | `balance` in `hosts/edge/ionos-de/services.nix` |
| Lab settings | `homelab.balance` (this directory) |
| Packages and module | `services.balance` from [Altirix/nix-packages](https://github.com/Altirix/nix-packages). Its `balance/README.md` has all options. |
| On the VM | The API, the worker, PostgreSQL, and Caddy. Receipt photos are in `/var/lib/balance/files`. |

## Access

Balance has no accounts, so this site has no Kanidm sign-in at the edge. A group link opens a group. A group can also
have a PIN. People without an account in the lab can use it.

The site is on the internet. `homelab.balance.groupCreation` sets who makes groups:

| Value | Effect |
|---|---|
| `"operator"` (default) | Only `balance-admin groups create` on the VM makes a group. A stranger can make nothing. |
| `"open"` | Each person who reaches the site can make groups. The rate limits and quotas of Balance apply. |

## Demo group

`services.balance.demo.enable` is on in `hosts/virtual/balance`. The start page shows "Try the demo".

| Topic | Detail |
|---|---|
| Who can use it | Each person who reaches the site. They can read the demo group and change it. |
| Contents | Sample data. The worker replaces the group every 6 hours. Each reset makes a new group and link. |
| First demo group | The first visitor makes it, or the worker at its next tick. |
| Refused | Photo uploads, the server receipt scan, a PIN, a new link, imports, payment details. |
| Other groups | The demo group has its own smaller quota. It does not count against the group cap. |

A visitor can type any text into the demo group. To replace it at once:

```sh
ssh admin@balance.labs.internal sudo balance-admin demo reset
```

To turn the demo off, set the option to `false` and deploy. Then delete the old demo group:

```sh
ssh admin@balance.labs.internal sudo balance-admin demo remove --yes
```

## Request path

```
browser --https--> edge nginx --http, labs--> Caddy :80 --> API 127.0.0.1:8787
```

| Hop | What it does |
|---|---|
| Edge nginx | Holds the name and the certificate. Puts the client address in `X-Forwarded-For`. |
| Caddy | Serves the web app with the headers, cache rules, and body limits of the Balance Caddyfile. Sends `/v1` to the API. Keeps `X-Forwarded-For` only from the edge (`homelab.balance.trustedProxies`). |
| API | Limits each client by its address. Reads the second address from the right (`trustedProxyHops = 2`). |

Caddy serves plain HTTP and gets no certificate. `tests/balance.nix` tests this path.

## Router (MikroTik)

The router needs `nix-config: labs: edge to balance` (port 80). `homelab-router apply` makes the rule ([modules/networking/router/README.md](../../networking/router/README.md)).

The worker gets exchange rates from `api.frankfurter.dev` one time each day. The apps zone can already reach it.

## Set up

1. Point an A record for `balance.peacocks.me` at the VPS.
2. Deploy the hypervisors. Install the VM ([hosts/README.md](../../../hosts/README.md#add-a-vm)). Run `homelab-router apply`.
3. Deploy `ionos-de`. ACME gets the certificate.
4. Make a group. The first `--member` is the creator. The command prints the group link one time:

   ```sh
   ssh admin@balance.labs.internal sudo balance-admin groups create --name "Flat 3" --currency GBP --member Ana --member Ben
   ```

5. Open the link on your device. Send the link to the other members.

`balance-admin groups list` and `balance-admin stats` show what the server holds. They do not show the contents of a
group.

## Accounts and SSO

Accounts are on. People sign in with Kanidm or with Balance's own passkeys. Only members of `balance_users` may
sign in with Kanidm.

| Item | Where |
|---|---|
| Kanidm client | `homelab.sso.server.apps.balance` in `hosts/virtual/auth` |
| Client secret | `balance` in `secrets/balance-sso.yaml`, read by auth and balance |
| Who may sign in | `balance_users`, in `homelab.sso.server.people` |

Deploy `auth` first, then `balance`. Never change `https://balance.peacocks.me`: passkeys are bound to it.

## Receipt scan

The server scan is on. It uses the Claude API, so receipt photos leave the lab. Without the scan, the app reads
receipts on the device.

| Item | Where |
|---|---|
| Switch | `homelab.balance.scan.enable`. `scan.model` picks the model, Balance's default when null. |
| Key | `balance-anthropic-api-key` in `hosts/virtual/balance/secrets.yaml` |
| Spend and rate limits | The `Balance` workspace of the Claude Console. Auto-reload of credits stays off. |
| Scans per group and per hour | Balance's `limits.json` (`scan` section), defaults |

To make or replace the key:

1. Create a key in the `Balance` workspace of the Claude Console.
2. Put it in the host's secrets:

   ```sh
   sops hosts/virtual/balance/secrets.yaml
   ```

3. Deploy `balance`. Delete the old key in the Console.

## Backups

`homelab.backup` takes the database `balance` and the receipt photos ([backup/README.md](../backup/README.md)). It is
off until the host turns it on. The steps to restore them are [there](../backup/README.md#restoring).

## Updates

A new Balance commit comes to nix-packages first. The weekly lock update brings it here.

The migrations run before the API starts. They only go forward. An older Balance does not start on a database that a
newer one migrated. A rollback thus needs the dump from before the update. This includes the rollback of
`homelab-deploy`.

Before an update that has new migrations, `balance-backup-migrate` dumps the database to `/var/backup/balance` on the
host. If the dump fails, the update continues. "Upgrades and rollbacks" in the
[README of the module](https://github.com/Altirix/nix-packages/blob/main/balance/README.md#upgrades-and-rollbacks) tells
how to put a dump back.
