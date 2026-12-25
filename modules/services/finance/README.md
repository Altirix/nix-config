# finance

[Finance](https://github.com/Altirix/finance) shows one person's investments over time.

| Item | Value |
|---|---|
| Host | `hosts/virtual/finance`, `10.100.2.17`, apps zone. Nothing else runs on it. |
| Address | `https://finance.peacocks.me`, through the edge |
| Edge site | `finance` in `hosts/edge/ionos-de/services.nix` |
| Lab settings | `homelab.finance` (this directory) |
| Packages and module | `services.finance` from [Altirix/nix-packages](https://github.com/Altirix/nix-packages). Its `finance/README.md` has all options. |
| On the VM | The API on `127.0.0.1:8788`, the database `finance` in PostgreSQL, and Caddy on port 80 |

## Access

People sign in with Kanidm, in the app itself. There is no password and no passkey in the app. The site has no sign-in
at the edge.

| Item | Where |
|---|---|
| Kanidm client | `homelab.sso.server.apps.finance` in `hosts/virtual/auth` |
| Client secret | `finance` in `secrets/finance-sso.yaml`, read by auth and finance |
| Who may sign in | `finance_users`, in `homelab.sso.server.people`. All of them see the same data. |

When Kanidm is down, nobody can sign in. Open sessions continue.

## Set up

1. Point an A record for `finance.peacocks.me` at the VPS.
2. Add the secret of the Kanidm client:

   ```sh
   openssl rand -hex 32
   sops secrets/finance-sso.yaml   # finance: <it>
   ```

3. Add the key that encrypts the provider keys. Keep a copy in a password manager. It is not in the backups.

   ```sh
   openssl rand -base64 32
   sops hosts/virtual/finance/secrets.yaml   # finance-credentials-key: <it>
   ```

4. Deploy the hypervisors. Install the VM ([hosts/README.md](../../../hosts/README.md#add-a-vm)). Run
   `homelab-router apply`: it makes the VM's name and the rule `nix-config: labs: edge to finance` (port 80).
5. Deploy `auth`, then `ionos-de`. ACME gets the certificate.
6. Open the address and sign in.

## Prices

Accounts that come from files, and the comparison with an index fund, need daily prices. Finance runs without them.

1. Make a free key at [EODHD](https://eodhd.com).
2. Add it as `finance-eodhd-key` to `hosts/virtual/finance/secrets.yaml`.
3. Set `homelab.finance.prices.enable = true` in `hosts/virtual/finance` and deploy `finance`.

## Outgoing connections

The API connects over https to these services:

- `auth.peacocks.me`, for the sign-in.
- The banks, brokers, exchanges and wallet services that you connect. The
  [README of Finance](https://github.com/Altirix/Finance#connect-a-provider) has their addresses.
- `www.blackrock.com` and `www.vanguard.co.uk`, one time each week, for what is inside your funds.
- `eodhd.com`, with a price key.

The apps zone can already reach the internet.

## Backups

| Backup | State |
|---|---|
| A dump on the VM, each night and before a new release, kept for 14 days in `/var/backup/finance` | On |
| Off the VM, with `homelab.backup` ([backup/README.md](../backup/README.md)) | Off until the host turns it on. It then takes the database `finance`. |

The dumps on the VM help after a wrong delete or a bad update. They do not help when the VM is lost.

To put a dump back, on `finance`:

```sh
sudo ls /var/backup/finance
sudo finance-restore /var/backup/finance/<file>
```

The command keeps the database that it replaces as `finance_replaced`, until the next restore.

## Move from the balance VM

Finance ran on the VM `balance` before. These steps move its data one time. Finance is down from step 3 to step 6.
Until step 8, `balance` keeps the old database and all its dumps.

Do not deploy `auth`, `ionos-de` or `balance` before their step. Run the commands without a host in the WSL box, in
`~/nix-config` on an up to date `main`.

1. Deploy the hypervisors, one at a time, with `sudo ceph -s` on andromeda between them. Install the VM `finance`
   ([hosts/README.md](../../../hosts/README.md#add-a-vm)). Its host key is made already, in `~/finance-host` in the
   WSL box: that is the directory for `--extra-files`. With another key the VM cannot read its secrets. Then:

   ```sh
   homelab-router apply
   ssh admin@finance.labs.internal systemctl is-active finance-api
   ```

   It must say `active`. The app is empty at this time. Delete the copy of the key: `rm -r ~/finance-host`.
2. Look at the old app, and write down a few numbers to compare: how many accounts, the total, the last date.
3. Stop the old app and make the last dump. On `balance`:

   ```sh
   sudo systemctl stop finance-api
   sudo systemctl start finance-backup
   sudo ls -l /var/backup/finance
   ```

   The newest file must have the time of now.
4. Copy that dump. It has the investments in plain text, so it goes straight from one VM to the other:

   ```sh
   dump=$(ssh admin@balance.labs.internal 'sudo ls /var/backup/finance' | grep '\.dump$' | sort | tail -1); echo "$dump"
   ssh admin@balance.labs.internal "sudo cat /var/backup/finance/$dump" | ssh admin@finance.labs.internal 'sudo install -m 600 /dev/stdin /root/move.dump'
   ssh admin@balance.labs.internal "sudo sha256sum /var/backup/finance/$dump"
   ssh admin@finance.labs.internal 'sudo sha256sum /root/move.dump'
   ```

   Both sums must be the same. Then put it back on `finance`:

   ```sh
   sudo finance-restore /root/move.dump
   systemctl is-active finance-api
   ```

5. Point the sign-in and the site at the new VM:

   ```sh
   homelab-deploy switch auth ionos-de
   ```

6. Open `https://finance.peacocks.me` and sign in. Compare the numbers of step 2. Refresh one connected provider: it
   works only if the key that encrypts the provider keys came along.
7. Take the app off `balance`. This does not delete its data:

   ```sh
   homelab-deploy switch balance
   ```

8. After a week or more without trouble, and with a dump in `/var/backup/finance` on `finance`, delete the old data. On
   `balance`:

   ```sh
   sudo -u postgres dropdb --if-exists finance_replaced
   sudo -u postgres dropdb finance
   sudo -u postgres dropuser finance
   sudo rm -r /var/backup/finance
   ```

   On `finance`:

   ```sh
   sudo rm /root/move.dump
   ```

   Then delete this section.

To go back before step 8, deploy the commit from before the move. What was entered on the new VM since step 5 stays there
and is missing in the old app:

```sh
git switch --detach <the commit before the move>
homelab-deploy switch auth ionos-de balance
git switch main
```

On `balance`, the app starts with the deploy, or with this command:

```sh
sudo systemctl start finance-api
```
