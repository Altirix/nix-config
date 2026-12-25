# github-mirror

A copy in the lab of every repo that your GitHub account owns, private ones too, for when you can't reach GitHub or the
account. It is a VM that fetches them, not a git server: no web page, no accounts.

| Fact | Value |
|---|---|
| Host | `hosts/virtual/github-mirror`, `10.100.2.21`, apps zone. It runs on the storage server `baikal` |
| Copies | `/srv/github-mirror/<repo>.git`, bare git repos on the share `github-mirror` ([shares](../shares/README.md)) |
| When | Every 6 hours, `github-mirror.service` |
| Which repos | All that the token sees and the account owns, forks and archived ones too. A new repo comes by itself |
| Who reads them | `admin` over ssh. Nothing new on the router but the name |

This repo is public, so no repo's name is in it. The list comes from GitHub at each run.

## What is lost on GitHub stays here

| On GitHub | In the copy |
|---|---|
| A force push | The branch follows. The commits it had stay under `refs/old/<time>/heads/<branch>` |
| A deleted branch, a deleted or moved tag | The same, `refs/old/<time>/heads/...` or `refs/old/<time>/tags/...` |
| A deleted repo | The copy stays as it was |
| A renamed repo | A new copy with the new name. The old one stays |

`refs/old` is never cleaned up. The storage server also takes a snapshot of the share each day, which the VM can't
delete, and puts it in its off-site backup once that is on.

Not copied: issues, pull requests and their comments, releases' files, wikis, Actions secrets, repos of organizations,
and large files in Git LFS. The journal names a repo that uses LFS.

## Set up

It needs the storage server ([Set up a storage server](../shares/README.md#set-up-a-storage-server)), which makes the
share and the VM's profile.

1. Install the VM on it ([hosts/README.md](../../../hosts/README.md#add-a-vm)). The pool is `fast` there, not `ceph`. It
   has no sops secrets, so leave out `--extra-files`.
2. Give it its name on the router:

   ```sh
   homelab-router apply
   ```

3. Make a fine-grained token at <https://github.com/settings/personal-access-tokens/new>:

   | Field | Value |
   |---|---|
   | Resource owner | Your account |
   | Expiration | A year. GitHub mails before it expires |
   | Repository access | All repositories |
   | Repository permissions | "Contents" on "Read-only". "Metadata" comes with it. Nothing else |

4. On `github-mirror`, put the token there and start the first run. The first command waits for you to paste the token,
   then Enter and Ctrl+D:

   ```sh
   sudo install -m 600 /dev/stdin /var/lib/github-mirror/token
   sudo systemctl start --no-block github-mirror
   journalctl -fu github-mirror
   ```

5. The last line says how many repos there are. Compare it with GitHub:

   ```sh
   gh api --paginate 'user/repos?affiliation=owner&per_page=100' --jq '.[].full_name' | wc -l
   ```

A new token goes in the same way.

## Use a copy

From any machine that can log in as `admin`:

```sh
git clone admin@github-mirror.labs.internal:/srv/github-mirror/<repo>.git
```

Put a repo on another server, or back on GitHub, with all its branches and tags:

```sh
git clone --mirror admin@github-mirror.labs.internal:/srv/github-mirror/<repo>.git
cd <repo>.git
git push <new url> 'refs/heads/*:refs/heads/*' 'refs/tags/*:refs/tags/*'
```

Get back what a force push or a deletion took. The first command runs on `github-mirror`, the second in your clone of
the copy:

```sh
git -C /srv/github-mirror/<repo>.git for-each-ref refs/old
git fetch origin refs/old/<time>/heads/<branch>:<branch>-old
```

## When it fails

A failed run tries again after 10 minutes. After three, `SystemdUnitFailed` reaches the phone. One repo that fails does
not stop the others.

| In the journal | Why |
|---|---|
| `is not a mountpoint` | The share is not mounted: look at the VM's devices on the storage server |
| `Failed to set up credentials` | No token on the VM (Set up, step 4) |
| `error: 401` | The token expired |
| `<repo>.git: not on GitHub or not for this token, the copy stays` | Deleted, renamed, or the token covers fewer repos than before. Not a failure, so no alert |

## Security

| What | How |
|---|---|
| The token | It can read the code of every repo and change nothing. Root on the VM reads it, and the unit gets a copy while it runs. It is in no copy |
| The VM | Whoever takes it reads your private repos. It serves nothing but ssh, and home and the tunnel are the only ways in |
| The files | The user `github-mirror` owns them (uid 960, pinned: they outlive the VM). Others on the VM can't read them |

## Tests

`tests/github-mirror.nix`, with a stand-in for GitHub: all pages of the list are copied, a force push, a deleted branch, a
moved tag and a deleted repo lose nothing, one broken repo does not stop the others, and nothing is written without the
share.
