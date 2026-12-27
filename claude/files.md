# File share and its firmware section: handoff

Read `modules/services/files/README.md` and `modules/services/firmware/README.md` first. This file has what a new session
needs and a human does not.

Last update: 2026-12-26.

## State

| Item | Value |
|---|---|
| Host `files` | Not installed. It waits for the owner's secret `ionos-de-files` and three DNS records |
| 200 GiB volume, 80 GiB for `private` and `public`, 100 GiB for firmware | Our starting values, not measured |
| Firmware specification | Written in another project of the owner. It has the formats `store/1` and `release/1`, and the agents' client `fw` |

## Where the firmware section differs from its specification

| Specification | Here | Why |
|---|---|---|
| `https://files.peacocks.me/firmware/...` | `https://firmware.peacocks.me/...` | `files.peacocks.me` is the site behind sign-in. A cloud environment adds the key to every request to a host name |
| Key, token and repository names in sops | On the VM by hand, as `github-mirror` has its token | No admin device needed to change a key, no private name in this public repo, and a deploy does not wait for them |
| `ingest.py` takes a file by its mtime | By its ctime | Windows keeps a file's old mtime while it copies |
| A daily copy on a second host | The volume's daily snapshot, and `homelab.backup.paths` | Waits for the backup machine. Snapshots are in the same Ceph cluster |

The controller project's Claude ran the scripts of this section outside NixOS with real files: 1,088 vendor files found
again by hash, 126 builds published with the right bytes. Its five findings are fixed: a repository without
`firmware/files.json`, two repositories for one controller, steps not tried when the result was in the store, a vendor
file as our build, and an entry nested too deep. The agents' client `fw` is not in this repo, only the part of it that
applies steps (`scripts/release.py`).

`ingest.py` also stores a file again when its record exists and the file is gone, and flushes the copy to disk before it
deletes the one in the inbox. The prototype deleted the inbox file in the first case.

## What was tested

| Test | Result |
|---|---|
| `checks.x86_64-linux.files`, `checks.x86_64-linux.firmware` | Both without KVM, 4 to 7 minutes each, with invented files and a stand-in for GitHub |

Not tested: Windows as the SMB client (Linux' `smbclient` was used), the real edge and address, GitHub itself, a cloud
agent with the key, real vendor packages and a first fill of over a thousand of them.

## Pitfalls

- A test can't use an `autoFormat` disk here: project quotas are made with `mkfs` options.
- `files` is in every section's group, for SMB. `files-private` also runs as `files`, so it hides the sections with
  `InaccessiblePaths`. A new service must not run as `files`.
