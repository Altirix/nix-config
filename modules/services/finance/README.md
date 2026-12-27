# finance

[Finance](https://github.com/Altirix/finance) shows one person's investments over time.

| Item | Value |
|---|---|
| Host | `hosts/virtual/balance`, `10.100.2.14`, apps zone. It shares the VM with Balance, kept apart by [isolate](../isolate/README.md). |
| Address | `https://finance.peacocks.me`, through the edge |
| Edge site | `finance` in `hosts/edge/ionos-de/services.nix` |
| Lab settings | `homelab.finance` (this directory) |
| Packages and module | `services.finance` from [Altirix/nix-packages](https://github.com/Altirix/nix-packages). Its `finance/README.md` has all options. |
| On the VM | The API on `127.0.0.1:8788`, the database `finance` in the PostgreSQL that Balance uses, and a site of the same Caddy |

## Access

People sign in with Kanidm, in the app itself. There is no password and no passkey in the app. The site has no sign-in
at the edge.

| Item | Where |
|---|---|
| Kanidm client | `homelab.sso.server.apps.finance` in `hosts/virtual/auth` |
| Client secret | `finance` in `secrets/balance-sso.yaml`, read by auth and balance |
| Who may sign in | `finance_users`, in `homelab.sso.server.people`. All of them see the same data. |

When Kanidm is down, nobody can sign in. Open sessions continue.

## Set up

1. Point an A record for `finance.peacocks.me` at the VPS.
2. Add the secret of the Kanidm client:

   ```sh
   openssl rand -hex 32
   sops secrets/balance-sso.yaml   # finance: <it>
   ```

3. Add the key that encrypts the provider keys. Keep a copy in a password manager. It is not in the backups.

   ```sh
   openssl rand -base64 32
   sops hosts/virtual/balance/secrets.yaml   # finance-credentials-key: <it>
   ```

4. Deploy `auth`, then `balance`, then `ionos-de`. ACME gets the certificate. The router needs no new rule: the edge
   already reaches port 80 of this VM.
5. Open the address and sign in.

## Prices

Accounts that come from files, and the comparison with an index fund, need daily prices. Finance runs without them.

1. Make a free key at [EODHD](https://eodhd.com).
2. Add it as `finance-eodhd-key` to `hosts/virtual/balance/secrets.yaml`.
3. Set `homelab.finance.prices.enable = true` in `hosts/virtual/balance` and deploy `balance`.

## Outgoing connections

The API connects over https to these services:

- `auth.peacocks.me`, for the sign-in.
- The banks, brokers, exchanges and wallet services that you connect. The
  [README of Finance](https://github.com/Altirix/Finance#connect-a-provider) has their addresses.
- `www.blackrock.com` and `www.vanguard.co.uk`, one time each week, for what is inside your funds.
- `eodhd.com`, with a price key.
- `data-api.ecb.europa.eu`, for the exchange rates when you import a Robinhood file.

The apps zone can already reach the internet.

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
