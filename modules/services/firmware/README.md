# firmware

Firmware as a section of the [file share](../files/README.md), on `hosts/virtual/files`. It keeps every vendor file once,
under its SHA-256, gives files to agents that have a read key, and makes our own firmware. The repositories keep only
checksums and the differences to vendor files. No code from a repository runs here.

| Way | Address | Who | Can |
|---|---|---|---|
| SMB | `\\files.labs.internal\files\firmware\inbox` | the share's people, from home and the VPN | drop new files |
| SMB | `\\files.labs.internal\files\firmware\released` | the same | read finished firmware |
| Web | `https://firmware.peacocks.me/index.json` | who has the read key | read the list of all files |
| Web | `https://firmware.peacocks.me/sha256/<64 digits>` | the same | read one file |

Each request needs the header `Authorization: Bearer <key>`. Without a key the answer is 401, anything but these two
addresses is 404. There is no list of folders and no upload. `inbox` and `released` are not on the web.

## Folders

```
firmware/inbox/<controller>/...                  drop new files here, the first folder names the controller
firmware/released/<controller>/<release>/latest/ finished firmware and its README.txt
firmware/released/<controller>/<release>/older/  earlier and withdrawn versions
firmware/store/sha256/<64 digits>                every file, never changed. SMB does not show the store
firmware/store/index.json                        what the web gives out as the list
firmware/store/files.json                        the record behind the list, never given out
```

## Jobs

Each is a user of its own, and sees nothing of the share but its folders.

| Unit | When | Does | Network | Writes to |
|---|---|---|---|---|
| `firmware-ingest` | every 5 minutes | moves files from the inbox to the store once they rest for 2 minutes, lists what is in archives, writes the index | none | inbox, store |
| `firmware-fetch` | before each publish | gets the default branch of each repository with `git archive` | yes | its own copies |
| `firmware-publish` | every 15 minutes | makes our firmware from vendor files and recorded differences, puts it in `released` | none | store, released |
| `firmware-verify` | Sunday 04:00 | reads every file and compares its checksum | none | nothing |
| `nginx` | always | checks the key, gives out the index and files | from the edge only | nothing |

`publish` reads `firmware/files.json` and `firmware/releases/<id>.json` (format `release/1`) of each repository. What it
does depends on the `state` in there:

| `state` | Result |
|---|---|
| `test` | the file is made for the store, so agents can fetch it. Not in `released` |
| `released` | also in `released/.../latest`, the version before it goes to `older`. Refused while the changes or the test evidence are empty |
| `withdrawn` | `latest` moves to `older/WITHDRAWN-...`, with the reason in its README.txt |

Before a version is published, its steps are applied to the vendor files, also when the result is in the store already. A
file that came through the inbox, or that is in the repository's `firmware/files.json`, is a vendor file and is refused as
our build. So don't drop our own builds in the inbox.

A drive's set can hold vendor files too. Such an entry has `"vendor": true` and no steps, and README.txt names it as an
unchanged vendor file. It must have come through the inbox, or be in a package that did. File names have up to 200
characters.

A wrong checksum, a missing vendor file or a malformed entry fails that release only. Its old version stays, the others go
on, and the unit ends as failed, which reaches the phone. So do `FirmwarePublishStale` (no run without an error for 24
hours) and `FirmwareKeyRefused` (many requests without a valid key).

## Set up

First the [file share](../files/README.md#set-up). The section needs its volume with quotas.

1. Point an A record for `firmware.peacocks.me` at the VPS, before the edge is deployed.
2. Make a GitHub token: fine-grained, only the firmware repositories, only Contents: read. Put it on `files` by hand. This
   repo is public, so the names of the repositories stay out of it too. On `files`:

   ```sh
   sudo install -m 600 /dev/stdin /var/lib/firmware-config/token          # paste the token, Enter, Ctrl+D
   sudo install -m 600 /dev/stdin /var/lib/firmware-config/repositories   # one "<owner>/<name> <controller>" per line, Ctrl+D
   sudo systemctl start firmware-publish
   journalctl -u firmware-fetch -u firmware-publish -n 30
   ```

   A repository publishes only for the controllers after its name, in small letters. A controller belongs to one
   repository: two would replace each other's releases. A repository can be on the list before it has a
   `firmware/files.json`, nothing happens with it until then.

3. Make a key (below) and copy vendor files into the inbox. Files that belong to no controller go into `inbox/other`.

## Read key

The key is made on `files` and is only there. Two can be valid at once, so that it is changed without a gap. On `files`:

```sh
sudo firmware-key new        # prints a new key once. The one before it still works
sudo firmware-key drop-old   # when nobody uses the one before it any more
sudo firmware-key list
```

- **Cloud agents** never see it. Enter it at claude.ai: Project settings, Environment, the environment's gear, Network
  secrets. Type Bearer, header `Authorization`, prefix `Bearer`, allowed website `firmware.peacocks.me`. Every project that
  uses this environment then has access.
- **Our own VMs and runners** read it from a file that only root and the agent's user can open.

If a key got out, run `new` and `drop-old` one after the other.

## When something is wrong

| Want | On `files` |
|---|---|
| why a release was refused | `journalctl -u firmware-publish -n 50`, lines with `FAILED` |
| who downloaded what | `journalctl -t firmware_access -n 50` |
| correct the `nand` or `source` of a file | edit `/srv/files/firmware/store/files.json`, the next `firmware-ingest` writes the index |
| check all files now | `sudo systemctl start firmware-verify` |

The section is in `homelab.backup.paths`. The rest is in the share's [Backups](../files/README.md#backups).
