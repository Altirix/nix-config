# cache

An [attic](https://github.com/zhaofengli/attic) binary cache on `hosts/edge/ionos-de` at `https://cache.peacocks.me`
(`homelab.cache`, the `cache` site in `hosts/edge/ionos-de/services.nix`). CI pushes what it builds to the `ci` cache
and pulls from it (`.github/workflows/release.yml`, which pushes from `main` only), and so does Altirix/nix-packages'
CI, so KiCad, Ghidra and REA are built once there and this repo's checks pull them.

- Unfree packages are not pushed: the cache is public, and their licenses do not allow sharing them. The push leaves
  out every package named in the flake's `lib.unfree` (`homelab.unfree.allow`), and its download.
- attic signs every path it serves with the cache's own key, and checks its own tokens. A public cache needs no
  token to pull, pushing always does. The site in front only adds TLS.
- Paths nobody pushed or fetched for `homelab.cache.retention` (2 weeks) are collected every 12 hours. That and the
  disk are all that bound it: check `df -h /` on ionos-de and lower it if the cache crowds the disk.
- The key tokens are signed with is made on ionos-de the first time (`/var/lib/atticd-token-key/env`) and never
  leaves it. Lost, issue new tokens. The cache itself is disposable, CI refills it.

## Set up

Point `cache.peacocks.me`'s A record at ionos-de, then deploy it (ACME needs the name first). On ionos-de, a
short-lived token to make the cache. `atticd-atticadm` runs as `atticd` and first changes to the current directory,
so run it from `/` (from your home it warns that it can't, and still works):

```sh
cd /
sudo atticd-atticadm make-token --sub admin --validity 1d --create-cache ci --pull ci --push ci
```

Anywhere with the client (`nix shell nixpkgs#attic-client`), with that token:

```sh
attic login lab https://cache.peacocks.me/ <token>
attic cache create lab:ci --public
attic cache info lab:ci
```

`attic cache info` prints the public key. Then a token for each repo whose CI pushes, this one and
Altirix/nix-packages, on ionos-de (`--sub` names the repo in atticd's log):

```sh
sudo atticd-atticadm make-token --sub github-nix-config --validity 1y --pull ci --push ci
sudo atticd-atticadm make-token --sub github-nix-packages --validity 1y --pull ci --push ci
```

Each token is the `ATTIC_TOKEN` secret of its repo's `cache` environment, which only opens for `main`: a workflow
changed on a branch can't read it. `gh secret set` prompts for the token. The key is both repos' `ATTIC_PUBLIC_KEY`
variable:

```sh
gh api -X PUT repos/Altirix/nix-config/environments/cache -F 'deployment_branch_policy[protected_branches]=false' -F 'deployment_branch_policy[custom_branch_policies]=true'
gh api -X POST repos/Altirix/nix-config/environments/cache/deployment-branch-policies -f name=main -f type=branch
gh secret set ATTIC_TOKEN --env cache --repo Altirix/nix-config
gh api -X PUT repos/Altirix/nix-packages/environments/cache -F 'deployment_branch_policy[protected_branches]=false' -F 'deployment_branch_policy[custom_branch_policies]=true'
gh api -X POST repos/Altirix/nix-packages/environments/cache/deployment-branch-policies -f name=main -f type=branch
gh secret set ATTIC_TOKEN --env cache --repo Altirix/nix-packages
gh variable set ATTIC_PUBLIC_KEY --repo Altirix/nix-config --body '<public key>'
gh variable set ATTIC_PUBLIC_KEY --repo Altirix/nix-packages --body '<public key>'
```

Without the variable CI builds without the cache, without the secret it doesn't push (forks, Dependabot and
branches never have it). A token can't be revoked, only outlive its `--validity`: to cut one off, delete the key
file on ionos-de and restart `atticd`, which invalidates every token.

## Using it from a host

Lab hosts don't, and shouldn't: the cache signs with a key that lives on ionos-de, so whoever takes over
the edge could serve any host that trusts it whatever they like. A lab-side cache with its own key is the place for
hosts to pull from.

The WSL box does (`modules/wsl.nix`), so a deploy fetches KiCad, Ghidra and REA and doesn't build them. It builds
what the lab hosts run, so the same holds one step removed: a taken edge could hand it a tampered build, which the
next deploy puts on a host. Another machine that only builds (a workstation running `homelab-deploy`) adds the same:

```nix
nix.settings.extra-substituters = [ "https://cache.peacocks.me/ci" ];
nix.settings.extra-trusted-public-keys = [ "<public key>" ];
```

Until the WSL box is rebuilt with these, pass them for one deploy:
`homelab-deploy switch <host> -- --option extra-substituters https://cache.peacocks.me/ci --option extra-trusted-public-keys '<public key>'`.
