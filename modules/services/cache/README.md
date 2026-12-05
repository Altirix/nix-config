# cache

An [attic](https://github.com/zhaofengli/attic) binary cache on `hosts/edge/ionos-de` at `https://cache.peacocks.me`
(`homelab.cache`, the `cache` site in `hosts/edge/ionos-de/services.nix`). CI pushes what it builds to the `ci` cache
and pulls from it (`.github/workflows/checks.yml`), and so does Altirix/nix-packages' CI, so KiCad, Ghidra and REA are
built once there and this repo's checks pull them.

- attic signs every path it serves with the cache's own key, and checks its own tokens. A public cache needs no
  token to pull, pushing always does. The site in front only adds TLS.
- Paths nobody pushed or fetched for `homelab.cache.retention` (2 weeks) are collected every 12 hours. That and the
  disk are all that bound it: check `df -h /` on ionos-de and lower it if the cache crowds the disk.
- The key tokens are signed with is made on ionos-de the first time (`/var/lib/atticd-token-key/env`) and never
  leaves it. Lost, issue new tokens. The cache itself is disposable, CI refills it.

## Set up

Point `cache.peacocks.me`'s A record at ionos-de, then deploy it (ACME needs the name first). On ionos-de, a
short-lived token to make the cache:

```sh
sudo atticd-atticadm make-token --sub admin --validity 1d --create-cache ci --pull ci --push ci
```

Anywhere with the client (`nix shell nixpkgs#attic-client`), with that token:

```sh
attic login lab https://cache.peacocks.me/ <token>
attic cache create lab:ci --public
attic cache info lab:ci
```

`attic cache info` prints the public key. Then CI's token, on ionos-de:

```sh
sudo atticd-atticadm make-token --sub github-ci --validity 1y --pull ci --push ci
```

The token is the `ATTIC_TOKEN` secret, the key the `ATTIC_PUBLIC_KEY` variable:

```sh
gh secret set ATTIC_TOKEN --repo Altirix/nix-config
gh variable set ATTIC_PUBLIC_KEY --repo Altirix/nix-config --body '<public key>'
```

Without the variable CI builds without the cache, without the secret it doesn't push (forks and Dependabot never
have it). A token can't be revoked, only outlive its `--validity`: to cut one off, delete the key file on ionos-de
and restart `atticd`, which invalidates every token.

## Using it from a host

Nothing does yet. A host that should pull from it adds:

```nix
nix.settings.extra-substituters = [ "https://cache.peacocks.me/ci" ];
nix.settings.extra-trusted-public-keys = [ "<public key>" ];
```
