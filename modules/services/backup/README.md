# backup

Off-host backups with [restic](https://restic.readthedocs.io/) (`homelab.backup`, on top of nixpkgs'
`services.restic.backups`). A VM's disk is in the pool `nvme` of the one hypervisor it runs on (`modules/compute.nix`).
Only the data volumes made in the pool `ceph` are on all three. So a lost hypervisor or NVMe card takes the VM's data
with it, and neither pool helps against a deleted database, a bad migration or ransomware: these are copies
somewhere else, with history.

It's imported on every VM (`modules/virtual.nix`), the edge (`modules/edge.nix`) and the printers (`services/klipper`) and **off on every host**: where
the backups go and who holds the keys is the owner's decision (Turning it on, below).

- **Nightly**, `restic-backups-offsite.service`, at 02:00 plus a random delay of up to 2 hours (`schedule`,
  `randomizedDelay`), a missed night runs at the next boot. Databases are dumped first (Consistency), then one
  snapshot of the host's `paths`.
- **Weekly**, `restic-backups-offsite-maintenance.service`, Sunday 06:00: `forget --prune` keeping 7 daily, 5
  weekly and 12 monthly snapshots (`keep`), then `restic check --read-data-subset=5%`, a different 5% of the data
  read back each week (`maintenance`).
- `restic-offsite` on the host is restic with the repository and its credentials set: `sudo restic-offsite
  snapshots`, `ls latest`, `restore`, `mount`.
- One repository per host, so a host can read and delete only its own backups.

## What each host backs up

The service modules add their own (`homelab.backup.paths`, `postgresql`, `sqlite`, `exclude`), a host only turns
backups on.

| Host | What | How it's consistent |
|---|---|---|
| `partdb` | Part-DB's database `part-db` | `pg_dump` first (`services.postgresqlBackup`). nixpkgs' package keeps Part-DB's attachment directories in the store, there are no files of its own |
| `paperless` | database `paperless`, `/var/lib/paperless` (media/: originals and archived PDFs, data/: index and classifier, consume/), not scratch/ | `pg_dump` first, then the files. A document added between the two is a file without a row, never the reverse |
| `inventree` | database `inventree`, `/var/lib/inventree` (config/ with the secret key, data/: media, plugins) | `pg_dump` first, then the files |
| `balance` | databases `balance` and `finance`, `/var/lib/balance/files` (receipt photos) | `pg_dump` first, then the files |
| `files` | `/srv/files/private`, `/srv/files/public`, `/srv/files/<section>` (the file share) | the files as they are, one being written may be caught halfway |
| a storage server | the files of each share with `offsite` ([shares README](../shares/README.md)). Immich's photos and database are in one ([immich README](../immich/README.md)), so its VM lists nothing | plain files. A service on a share puts its database dump there first, Immich at 01:00 |
| `auth` | `/var/lib/kanidm/backups` | Kanidm's own nightly online backups (22:00, 7 kept), never the live database |
| `vault` | `/var/lib/vaultwarden` (Vaultwarden: accounts, encrypted items, attachments, the key that signs sessions) | `db.sqlite3` copied with SQLite's backup API, then the files |
| `dls` | `/var/lib/private/fastapi-dls` (the root certificate every guest's `license.rootCa` is a copy of, its key) | `db.sqlite` copied with SQLite's backup API |
| `dev` | `/home/code/.t3/userdata` (T3 Code: threads, projects, paired devices) | its two SQLite databases copied with SQLite's backup API |
| `llm` | `/var/lib/private/open-webui` (Open WebUI: accounts, chats, uploads) | `webui.db` copied with SQLite's backup API, then the files |
| `mcp-data` | `/var/lib/mcp-memory` (the memory server's graph), `/var/lib/switchboard-relay` (the relay's deploy keys) | small files, rewritten whole on each change |
| `mcp-sandbox` | `/var/lib/rea/switchboard` (Switchboard's projects, scopes and keys) | listed, but it can't be turned on yet: the router drops all that this VM opens (The router) |
| `silt`, `loam` | `/var/lib/moonraker/config` (`printer.cfg` with its calibration), Moonraker's database (print history, Mainsail's settings). Not the G-code files | `moonraker-sql.db` copied with SQLite's backup API, then the files |
| `ionos-de` | `/var/www` (the static sites, copied over by hand) | static files |

Dumps land in `/var/backup/postgresql/<db>.sql` and `/var/backup/sqlite/<path of the database>`, root's, and stay
there until the next night: the newest copy is on the host too.

Not backed up, on purpose:

- **monitoring** (VictoriaLogs, VictoriaMetrics, Grafana): up to 200 GiB of journal kept 90 days and a year of
  metrics, nothing restored from it would bring a
  service back. And it's in the shared zone, which opens nothing: a way out for its backups is a way out for
  whoever takes the VM, the one host every other host writes to. Lose it and the lab starts logging afresh.
- **rea**: it runs untrusted samples and the router drops every connection it opens. Its projects are on their own
  Ceph volume (`rea-data`), snapshot that with Incus if they matter.
- **The Windows VM and contexthole's dashboard**: this module lists nothing for them. Incus snapshots them
  each night on their own hypervisor ([incus README](../incus/README.md#snapshots)), and can export the Windows VM.
- **mcp-web**: nothing to keep (browser output kept 7 days, SearXNG's secret is made again).
- **github-mirror**: its copies are on a share, which the storage server backs up ([shares](../shares/README.md)).
- **mcp**'s KiCad projects are clones agents push from (the `scratch` project is for trying things), the JLC
  catalog and caches are fetched again.
- **The cache** on ionos-de (`modules/services/cache`): disposable, CI refills it, and a lost token key only means new
  tokens. It's under `/var/lib/atticd`, which no host lists.
- **ACME certificates**, issued again on the next deploy.
- The hypervisors, `talus`, and what is not in a share on a storage server: their config is this repo and their secrets are in sops.

## Consistency

A file copied while a service writes it can be torn. So databases are never backed up live:

- `postgresql = [ "<db>" ]` dumps each with `pg_dump -C` (plain SQL, restic compresses and deduplicates it night to
  night) through nixpkgs' `services.postgresqlBackup`, run only before the backup (no timer of its own).
- `sqlite = [ "<path>" ]` copies each with SQLite's backup API (`scripts/sqlite-dump.sh`, `backup-sqlite.service`),
  a consistent copy while the service keeps writing, and leaves the live files out.
- `before = [ "<unit>" ]` for anything else that needs a dump of its own.

Every dump is required: if one fails, that night's backup doesn't run and the unit fails, rather than sending an
old dump that looks new. Files beside a database are snapshotted just after its dump, close enough for these
services (an orphaned upload at worst).

## Turning it on

### 1. Choose a repository

One restic repository per host, somewhere that isn't the lab: if the house burns down, it's still there.

- **A rest-server you run** (`services.restic.server` on another machine, a VPS or a friend's box) with
  `--private-repos`: each host has its own user and only reaches `/<user>/`. Add `--append-only` (`appendOnly`) and a
  host can add snapshots but never delete them, so a taken host can't wipe its history; then set
  `homelab.backup.maintenance.enable = false` and prune from a trusted machine with the server-side user's
  credentials. Repository `rest:https://backup.example.com/<host>/`, credentials `RESTIC_REST_USERNAME` and
  `RESTIC_REST_PASSWORD`.
- **S3-compatible storage** (Backblaze B2, Wasabi, Hetzner, R2): a bucket, an application key limited to it (and to
  a `<host>/` prefix where the provider allows it). Repository `s3:<endpoint>/<bucket>/<host>`, credentials
  `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY`. Object lock or the bucket's lifecycle rules can stand in for
  append-only.
- **sftp** to a box with ssh: `sftp:backup@host:/backups/<host>`. The key and known_hosts then go in root's ssh
  config, which this module doesn't manage; rest-server or S3 are simpler.

restic encrypts everything with the repository password before it leaves the host, the destination never sees
the data. Lose the password and the backups are gone: keep every host's somewhere outside the lab too. Vaultwarden alone
is not outside: the password that opens its own backup must not be only in it ([vaultwarden README](../vaultwarden/README.md#when-the-lab-is-down)).

### 2. The secrets

Each host's own: its `hosts/<group>/<name>/secrets.yaml` (the flake makes it the host's `sops.defaultSopsFile`), so no
host can decrypt another's password. `auth`, `mcp-data` and `ionos-de` have one. For the others, add a rule to
`.sops.yaml` first, with the host's age key: `paperless`, `inventree`, `monitoring`, `dls` and `mcp-web` are in its
keys already, `partdb` and `balance` aren't:

```sh
ssh admin@partdb.labs.internal cat /etc/ssh/ssh_host_ed25519_key.pub | ssh-to-age
```

```yaml
keys:
  - &host_partdb age1...                     # Part-DB

creation_rules:
  - path_regex: ^hosts[\\/]virtual[\\/]partdb[\\/]secrets\.yaml$
    key_groups:
      - age:
        - *admin_desktop
        - *admin_laptop
        - *host_partdb
```

Then the secrets, `backup-password` always and `backup-environment` for a repository with credentials:

```sh
openssl rand -base64 32                       # the repository password
sops hosts/virtual/partdb/secrets.yaml
```

```yaml
backup-password: <it>
backup-environment: |
  RESTIC_REST_USERNAME=partdb
  RESTIC_REST_PASSWORD=<the rest-server user's password>
```

The lint check (`tests/lint-secrets.sh`) fails on a secrets file without a rule or not encrypted, commit only what
`sops` wrote.

### 3. The host

In the host's `default.nix`:

```nix
homelab.backup = {
  enable = true;
  repository = "rest:https://backup.example.com/partdb/";
  secretsFile = ./secrets.yaml;
  # backup-environment, for a repository with credentials.
  credentials = true;
};
```

### 4. The router

The VMs only get out as their zone allows (`modules/networking/README.md`, Altirix/Mikrotik):

- **apps** (partdb, paperless, inventree, balance) and **agents** (mcp): a destination on the internet goes out like
  any other connection they make. One at home or in the lab is private, it needs a rule from the zone to that
  address and port only, ahead of `labs: nothing private`, e.g. `labs: apps back up`.
- **shared** (auth, dls, vault) opens nothing, not even the internet: it needs `labs: shared backs up`, from `10.100.0.10`,
  `10.100.0.12` and `10.100.0.13` to the destination's address and port, TCP, nothing else, ahead of the zone's drop. That's the
  one way out a taken auth VM would have, so give it an append-only repository (above), and an address that only
  serves backups. With a destination by name, the rule names its address: keep it in step.
- **mcp-sandbox** opens nothing, on purpose. Its backup needs a rule of its own above `labs: mcp-sandbox opens nothing`,
  to one address that only serves backups.
- **monitoring** stays closed, it backs up nothing.
- **ionos-de** is on the internet already.

### 5. Deploy and check

```sh
ssh admin@<host> sudo systemctl start restic-backups-offsite     # the first one makes the repository
ssh admin@<host> sudo restic-offsite snapshots
ssh admin@<host> sudo systemctl start restic-backups-offsite-maintenance
```

A failed night is a failed unit in the journal, which reaches the monitoring VM:
`_SYSTEMD_UNIT:restic-backups-offsite.service error`. vmalert's `SystemdUnitFailed` sends it to the phone.

After each success, the host writes the time to `/var/lib/node-exporter-textfile/restic-<job>.prom`
(`restic_last_success_timestamp_seconds`), and node_exporter sends it with the other metrics. A night that never
runs (timer off, host off, a hung job) is `BackupStale` after 36 hours, a missed prune and check
`BackupMaintenanceStale` after 8 days ([monitoring README](../monitoring/README.md#alerts)). A host with backups on
and no success yet is `BackupNever` after 36 hours (`homelab_backup_enabled`). A host with backups off has neither.

## Restoring

On the host, or a fresh install of it. Deploy a fresh one first, with backups on, so `restic-offsite` and the secrets
are there. `restic-offsite snapshots` lists what there is, `latest` or a snapshot's id picks one.

1. **Stop the service.** It must not write while its files come back, and an open connection keeps its database from
   being dropped.
2. **Get the files back.**

   ```sh
   sudo restic-offsite restore latest --target /                         # every path, in place
   sudo restic-offsite restore latest --target /tmp/r --include /var/lib/paperless   # or one, beside the live one
   ```

3. **Give them to the service's user.** restic restores the user ids of the old machine. NixOS hands most of them out in
   the order it first saw the users, so on a fresh install the same user can have another id and can't read its files.
4. **Load the database** from its dump, below.
5. **Start the service.** A release newer than the backup migrates the database now.

| Host | Stop and start | Give back | Load |
|---|---|---|---|
| `partdb` | `phpfpm-part-db part-db-migrate` | - | PostgreSQL `part-db` |
| `paperless` | `paperless-mcp-user.timer paperless-web paperless-task-queue paperless-scheduler paperless-consumer` | - (its id is fixed) | PostgreSQL `paperless` |
| `balance` | `balance-api balance-worker balance-migrate` | `chown -R balance:balance /var/lib/balance` | PostgreSQL `balance` |
| `balance`, Finance | `finance-api` | - | PostgreSQL `finance`. Its key for the provider keys is in sops, not in the backup |
| `inventree` | `inventree-server inventree-qcluster` | `chown -R inventree:inventree /var/lib/inventree` | PostgreSQL `inventree` |
| `auth` | `kanidm` | `chown -R kanidm:kanidm /var/lib/kanidm` | Kanidm |
| `vault` | `vaultwarden` | `chown -R vaultwarden:vaultwarden /var/lib/vaultwarden` | SQLite |
| `dls` | `fastapi-dls` | - (systemd does it) | SQLite |

The checks `backup` (Part-DB) and `restore-paperless`, `restore-kanidm`, `restore-balance` run these steps, the last
three from a lost machine onto a fresh one. `vaultwarden` runs them for `vault`. The others are not tested.

- **PostgreSQL**: the dump makes the database again, so drop the one there first.

  ```sh
  sudo systemctl stop balance-api balance-worker balance-migrate
  sudo restic-offsite restore latest --target /
  sudo chown -R balance:balance /var/lib/balance
  sudo -u postgres dropdb balance
  sudo -u postgres psql -v ON_ERROR_STOP=1 -d postgres -f /var/backup/postgresql/balance.sql
  sudo systemctl start balance-api balance-worker
  ```

- **SQLite** (dls): copy the dump over the live database and drop its `-wal` and `-shm`. dls is a DynamicUser
  service: copy to `/var/lib/private/fastapi-dls/db.sqlite`, start it, its owner is set again.
- **Vaultwarden** (vault): SQLite too, the commands are in its [README](../vaultwarden/README.md#backups).
- **Kanidm** (auth): its own restore, from one of its online backups. The passwords, passkeys and ids of the people come
  back with it. Pick the newest file from the snapshot: a fresh install makes backups of its own there, at 22:00.

  ```sh
  sudo systemctl stop kanidm
  sudo restic-offsite restore latest --target /
  sudo chown -R kanidm:kanidm /var/lib/kanidm
  sudo ls -l /var/lib/kanidm/backups
  sudo -u kanidm kanidmd database restore -c /etc/kanidm/server.toml /var/lib/kanidm/backups/backup-<newest>.json.gz
  sudo systemctl start kanidm
  ```

  Its TLS key and the clients' secrets are in sops, not in the backup.
- **Plain files** (ionos-de's `/var/www`, mcp-data's memory graph): the restore is all there is, restart the service.

The checks prove the steps, not your repository, and `restic check` only proves that it is whole. So restore one host's
snapshot into `/tmp` now and then.
