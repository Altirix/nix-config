# finance

[Finance](https://github.com/Altirix/finance) shows one person's investments over time.

| Item | Value |
|---|---|
| Host | `hosts/virtual/balance`, `10.100.2.14`, apps zone. It shares the VM with Balance. |
| Address | `https://finance.peacocks.me`, through the edge |
| Edge site | `finance` in `hosts/edge/ionos-de/services.nix` |
| Lab settings | `homelab.finance` (this directory) |
| Packages and module | `services.finance` from [Altirix/nix-packages](https://github.com/Altirix/nix-packages). Its `finance/README.md` has all options. |
| On the VM | The API on `127.0.0.1:8788`, the database `finance` in the PostgreSQL that Balance uses, and a site of the same Caddy |

## Access

There are two sign-ins. Kanidm at the edge lets in `web_users`. Then the app asks for its own password.

When the Kanidm session ends while the app is open, the app says that it cannot reach the server. Load the page again to
sign in.

## Set up

1. Point an A record for `finance.peacocks.me` at the VPS.
2. Add the secret of the edge's Kanidm client:

   ```sh
   openssl rand -base64 32 | tr -- '+/' '-_'
   sops secrets/sso.yaml   # ionos-de-finance: <it>
   ```

3. Add the key that encrypts the provider keys. Keep a copy in a password manager. It is not in the backups.

   ```sh
   openssl rand -base64 32
   sops hosts/virtual/balance/secrets.yaml   # finance-credentials-key: <it>
   ```

4. Deploy `auth`, then `balance`, then `ionos-de`. ACME gets the certificate. The router needs no new rule: the edge
   already reaches port 80 of this VM.
5. On `balance`, set the password of the app:

   ```sh
   sudo finance-set-password
   ```

## Prices

Accounts that come from files need daily prices. Make a free key at [EODHD](https://eodhd.com), add it as
`finance-eodhd-key` to `hosts/virtual/balance/secrets.yaml`, set `homelab.finance.prices.enable = true`, and deploy
`balance`.

## Outgoing connections

The API reads `live.trading212.com`, `api.snaptrade.com`, `api.kraken.com`, `api.binance.com` and `eodhd.com`. The apps
zone can already reach the internet.

## Backups

| Backup | State |
|---|---|
| A dump on the VM, each night and before a new release, kept for 14 days in `/var/backup/finance` | On |
| Off the VM, with `homelab.backup` ([backup/README.md](../backup/README.md)) | Off until the host turns it on. It then takes the database `finance` too. |

The dumps on the VM help after a wrong delete or a bad update. They do not help when the VM is lost.

To put a dump back, on `balance`:

```sh
sudo ls /var/backup/finance
sudo finance-restore /var/backup/finance/<file>
```

The command keeps the database that it replaces as `finance_replaced`, until the next restore.
