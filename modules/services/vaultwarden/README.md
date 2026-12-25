# vaultwarden

[Vaultwarden](https://github.com/dani-garcia/vaultwarden) keeps passwords, passkeys and TOTP codes for the Bitwarden apps
(browser, desktop, phone).

| Item | Value |
|---|---|
| Host | `hosts/virtual/vault`, `10.100.0.13`, shared zone: the router lets it open nothing, not even to the internet |
| Address | `https://vault.peacocks.me`, through the edge, for the owner's devices only |
| Edge site | `vault` in `hosts/edge/ionos-de/services.nix` |
| Data | `/var/lib/vaultwarden`: `db.sqlite3`, `attachments/`, `rsa_key.pem` |
| Secrets in sops | None |

## Who gets in

| Layer | What it does |
|---|---|
| The edge's `allow` list | Only the devices that are peers of the edge's tunnel (`internetOnly` in `hosts/edge/ionos-de/networking.nix`) get an answer. All others get a 403, lab VMs too. WireGuard ties each address to the device's key |
| The VM's firewall | Only the edge reaches port 8000 |
| Vaultwarden | The master password, and a second factor for each account that sets one up |

- The device's tunnel must be on to sign in, to sync and to save. Without it, the apps show their last copy
  ([When the lab is down](#when-the-lab-is-down)).
- The tunnel must carry the traffic to the edge's public address: `0.0.0.0/0` in the device's `AllowedIPs`, as for
  internet access.
- At home it is the same: without the device's own tunnel the answer is a 403.
- There is no Kanidm sign-in. The apps can't pass a sign-in page in front, and the passwords must open when Kanidm is
  down.
- The name `vault.peacocks.me` is public, it is in the certificate logs.

The edge ends the TLS. It sees what the apps send: items that the app encrypted, and a hash of the master password. It
also delivers the web vault's JavaScript, so someone who has taken the edge or this VM could change that page to
steal the master password. The apps bring their own code. Use the apps day to day, and the web vault only for what they
can't do.

To add a device, give it a peer with `internetOnly = true` on the edge. To let everyone in, for example for a person
without a tunnel, take `allow` out of the site. Then the login page is on the internet: a second factor on every
account comes first.

## What is off

| Off | Why |
|---|---|
| Signups | An account needs an invitation from `vaultwarden-invite` |
| The admin page | It has no token, so it does not exist. The settings are in `default.nix` |
| Password hints | There is no mail server. A hint would show to anyone who types the address |
| Sends | They are links for people without an account, who can't reach the site |
| Site icons from the server | The server would ask the internet for the icon of every site in the vault |
| Mail | No second factor by mail, use an authenticator app or a security key. No mail about a new device |
| Phone push | It needs an account at Bitwarden. The phone gets changes when it syncs: when the app opens, or by hand |

## Set up

1. Point an A record for `vault.peacocks.me` at the VPS.
2. Deploy the hypervisors, one per run, then install the VM ([hosts/README.md](../../../hosts/README.md#add-a-vm)). It
   has no secrets, so no `--extra-files`.
3. Run `homelab-router apply` for the VM's name and the rule `nix-config: labs: edge to vault`.
4. Deploy `ionos-de`. ACME gets the certificate.
5. Invite your address, on `vault`:

   ```sh
   sudo vaultwarden-invite <email address>
   ```

6. On a device with its tunnel on, open `https://vault.peacocks.me/#/signup` and make the account with that address. No
   mail is sent. The master password can't be reset by anyone: write it down on paper.
7. In the web vault, Settings, Security: turn on two-step login, and write its recovery code on the same paper.
8. In each app, choose "self-hosted" on the sign-in page and set the server URL to `https://vault.peacocks.me`.
9. Make the first export ([When the lab is down](#when-the-lab-is-down)).

## When the lab is down

A signed-in app has a copy of the vault. It unlocks and fills passwords without the lab, the tunnel or Kanidm. It can't
save changes until it reaches the server again.

A copy is lost when the app signs out, and a new device has none. So:

- Set the vault timeout action to **Lock**, not **Log out**, on every device.
- Keep at least two devices signed in.
- Keep an export outside the lab. In the web vault or an app: Export vault, format `.json (Encrypted)`, type
  **Password protected**. The other type, account restricted, only opens in the same account. Attachments are not in it.
  Make a new one now and then, and after you save something you can't lose.
- Keep these on paper or in another place that is not the vault, because you need them to bring the vault back: the
  master password, the two-step recovery code, the export's password, the backup's password (`backup-password`), and
  the sops key of an admin device.

To read an export with no server at all, import it into another password manager that takes Bitwarden's
password-protected format, or into a free account at bitwarden.com.

## Backups

`homelab.backup` ([backup/README.md](../backup/README.md)) takes the database and the files. It is off until there is an
off-site repository. Until then the export is the only copy outside the lab.

To restore, on `vault` or a fresh install of it:

```sh
sudo systemctl stop vaultwarden
sudo restic-offsite restore latest --target /
sudo rm -f /var/lib/vaultwarden/db.sqlite3-wal /var/lib/vaultwarden/db.sqlite3-shm
sudo install -m 600 /var/backup/sqlite/var/lib/vaultwarden/db.sqlite3 /var/lib/vaultwarden/db.sqlite3
sudo chown -R vaultwarden:vaultwarden /var/lib/vaultwarden
sudo systemctl start vaultwarden
```

`tests/vaultwarden.nix` runs these steps.

## Updates

It comes from nixpkgs, with the weekly `flake.lock` update. Merge and deploy those soon: security fixes for Vaultwarden
come that way. The apps update by themselves, and a new app can need a newer server.
