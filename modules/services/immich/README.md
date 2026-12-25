# immich

[Immich](https://immich.app) keeps the photos and videos of people's phones, with an app that uploads them by itself, and
finds them again by date, place, face or what is in them.

| Part | Where |
|---|---|
| Host | `hosts/virtual/immich`, `10.100.2.30`, apps zone, on the storage server `baikal` |
| Address | `https://photos.peacocks.me`, the site `immich` in `hosts/edge/ionos-de/services.nix` |
| Photos, videos, thumbnails, database dumps | `/srv/photos`, the share `photos` of the storage server, on its hard disks. It may use 8 TB |
| Database (PostgreSQL), search and face models | The VM's own disk, on SSDs |
| Way in | Port 80 (nginx), published for the edge |
| Sign-in | Kanidm, in Immich itself. The site has no sign-in at the edge, because the phone app could not pass it |

Files are named by person and date (`library/<name>/2026/2026-07-04/<file>`), so they are of use without Immich too.

## What keeps the photos safe

| Risk | What helps |
|---|---|
| The share is not mounted | Immich waits up to 10 minutes for it at boot and does not start without it. `immich-media.service` then fails, which reaches the phone |
| A photo deleted by mistake | Immich's trash for 30 days, then the snapshots of the share: 14 days and 3 months |
| A broken database or a bad update | Immich dumps its database each night at 01:00 to `backups/` on the share, and keeps 14 |
| Two dead hard disks | The pool (raidz2) |
| Fire, theft, a third dead disk, a taken storage server | **Nothing yet** |

**The photos are only on the storage server until its off-site backup is on.** The share is in that backup by default
(`offsite`), with the database dumps, so there is nothing to add here. The backup itself, `homelab.backup` on the
storage server, needs a machine outside the lab ([backup README](../backup/README.md#turning-it-on)). Until then, do not
delete photos from a phone because they are in Immich.

## Settings

All settings are in `services.immich.settings` ([list](https://docs.immich.app/install/config-file)). The settings
page in Immich is read only.

| Setting | Why |
|---|---|
| Password sign-in is off | Kanidm is the only way in |
| `IMMICH_ALLOW_SETUP=false` | A new Immich lets its first visitor become the admin, or load a database. Here a group in Kanidm says who the admin is |
| No graphics card | Videos are converted on the CPU. With a card in the storage server: `services.immich.accelerationDevices` and `ffmpeg.accel` |

At its first start, and after some updates, Immich first imports the names of the world's towns. Photos wait for that.

Immich connects to `auth.<domain>` for the sign-in, and to `huggingface.co` for the models, once for each. The map in a
browser or in the app loads its tiles from `tiles.immich.cloud`.

## Set up

The storage server runs first ([shares README](../shares/README.md#set-up-a-storage-server)).

1. Point an A record for `photos.peacocks.me` at the VPS.
2. Make the VM's host key and the secret of its Kanidm client, on the WSL box:

   ```sh
   mkdir -p ~/immich-host/etc/ssh
   ssh-keygen -q -t ed25519 -N "" -C root@immich -f ~/immich-host/etc/ssh/ssh_host_ed25519_key
   age=$(nix run nixpkgs#ssh-to-age -- -i ~/immich-host/etc/ssh/ssh_host_ed25519_key.pub)
   sed -i "s/IMMICH_VM_AGE_KEY/$age/" .sops.yaml
   printf 'immich: "%s"\n' "$(openssl rand -hex 32)" |
     sops encrypt --input-type yaml --output-type yaml --filename-override secrets/immich.yaml /dev/stdin > ~/immich-host/immich.yaml
   mv ~/immich-host/immich.yaml secrets/immich.yaml
   git add .sops.yaml secrets/immich.yaml
   ```

3. Deploy `baikal`. It makes the share and the VM's profile.
4. Install the VM on `baikal` ([hosts/README.md](../../../hosts/README.md#add-a-vm)), with the pool `fast` for `ceph` and
   `--extra-files ~/immich-host`. Then delete `~/immich-host`.
5. Run `homelab-router apply`, then deploy `auth` and `ionos-de`.
6. Open the address and sign in, as a member of `immich_admins` the first time.
7. In the phone app, the server is `https://photos.peacocks.me`. Sign in, then choose the albums to back up.

## The Kanidm client

On the SSO server:

```nix
homelab.sso.server.apps.immich = {
  title = "Photos";
  url = "https://photos.example.com";
  redirectPath = "/auth/login";
  # The phone app.
  extraRedirects = [ "app.immich:///oauth-callback" ];
  groups = [ "immich_users" ];
  scopes = [ "openid" "email" "profile" ];
  claims.immich_role.immich_admins = "admin";
  shortUsername = true;
  secretsFile = ../../../secrets/immich.yaml;
};
```

| Group | Gets |
|---|---|
| `immich_users` | May sign in. The account is made the first time, with a library of its own |
| `immich_admins` | Is an admin too. The first one to sign in must be in it. Taking someone out later does not end it: take it away in Immich too |

Someone who loses `immich_users` cannot sign in again, but stays signed in where they are. End their sessions in Immich,
Administration, Users.

## At home

The app can go straight to the VM at home, and not through the edge and back: in the app, Settings, Networking, Automatic
URL switching, local address `http://immich.labs.internal`. The router lets home reach port 80 of the apps zone. It is
plain http, so do this only on a Wi-Fi network that you trust.

## Restore the database

From a dump on the share, on the VM. This puts back what Immich knew that night. Photos that came later are on the disk
but not in Immich, so upload them again.

```sh
sudo ls -t /srv/photos/backups
sudo systemctl stop immich-server
sudo -u postgres dropdb immich
sudo systemctl restart postgresql-setup
sudo gunzip -c /srv/photos/backups/<dump>.sql.gz \
  | sed "s/SELECT pg_catalog.set_config('search_path', '', false);/SELECT pg_catalog.set_config('search_path', 'public, pg_catalog', true);/" \
  | sudo -u postgres psql -d immich --single-transaction -v ON_ERROR_STOP=1
sudo systemctl start immich-server
```

A lost VM: install it again, then the same. The photos did not go with it. `homelab.immich.uid` must be as before.

A lost share: put its files back first, from a snapshot ([shares README](../shares/README.md#get-a-file-back)) or the
off-site backup, then the database if it is lost too.

When Kanidm was installed again, each person has a new id there and Immich refuses them ("OAuth authentication failed").
This makes Immich find them by their address again:

```sh
sudo -u postgres psql -d immich -c "UPDATE \"user\" SET \"oauthId\" = NULL"
```
