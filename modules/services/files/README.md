# files

The lab's file share, on `hosts/virtual/files` (`10.100.2.16`, apps zone). One set of files, three ways in:

| Way | Address | Who | Can |
|---|---|---|---|
| SMB | `\\files.labs.internal\files` | `homelab.files.smb.users`, each with a password of their own, from HomeNet and the admin tunnel | read and write everything |
| Web | `https://files.peacocks.me` | Kanidm sign-in, members of `files_users` | read and write everything |
| Public web | `https://share.peacocks.me` | anyone | read `public/` |

The share has two folders of its own, which nobody can rename or delete through it, and one more for each
[section](#sections):

| Folder | Who sees it |
|---|---|
| `private/` | those who sign in |
| `public/` | everyone on the internet, with a list of what is there. Put a file here to share it: `public/a.zip` is `https://share.peacocks.me/a.zip` |
| `<section>/` | those who sign in over SMB. Never on `files.peacocks.me` or `share.peacocks.me` |

## How it keeps the two apart

| Part | What it does |
|---|---|
| `files-private.service` | [dufs](https://github.com/sigoden/dufs) on port 5000, everything, read and write. It asks for no sign-in: the edge does, and the firewall lets only the edge reach the port. |
| `files-public.service` | A second dufs on port 5001, read only, as a user of its own. Its file system holds nothing but `public/`, so a bug in it can't show the rest. |
| `samba-smbd.service` | SMB 3 only, always signed, encrypted when the client can. No guests. |

The edge gives the two web servers a domain each. A page in `public/` runs in the visitor's browser on
`share.peacocks.me`, where there is no session to use.

Kanidm can't check SMB passwords, so those are Samba's own, set by hand on the VM. They are in no repo.

## Sections

A section is a folder with a group, a size limit and rules of its own. To add one, put it in
`hosts/virtual/files/default.nix` and deploy `files`:

```nix
homelab.files.sections.manuals = { id = 971; size = 20; };
```

| Section | `id` | Size | What |
|---|---|---|---|
| `firmware` | 970 | 100 GiB | [firmware README](../firmware/README.md). Its module declares it. Also on the internet at `firmware.peacocks.me`, with a key |

- **Defaults:** home and the VPN only, everyone on SMB can write, in the host's backup, no internet address and no key.
- **`id`** is on the files and on the quota. Never change one or use it again.
- **`size`** is in GiB. All sizes and `homelab.files.size` (for `private` and `public` together) must fit on the volume, then
  no section can fill another. A [bigger volume](#more-space) comes first.
- **`folders`** splits a section into folders that SMB may write to, only read, or not see, for a service that works in it.
- **On the internet** only with the owner's yes for that section, with a server, a key and a name of its own,
  `<section>.peacocks.me`. A cloud environment adds a key by host name, so two sections can't share one.

A section can move to a storage server later, as a directory of `homelab.shares` mounted at the same place.

## Router (MikroTik)

| Rule | From |
|---|---|
| `nix-config: labs: edge to files` (5000 to 5002) | `homelab-router apply` makes it ([router README](../../networking/router/README.md)) |
| `labs: home to files`, `labs: admin to files` (445) | Altirix/Mikrotik, a patch pasted by hand |

SMB is never forwarded from the internet, and the edge can't reach it.

## Set up

1. Point A records for `files.peacocks.me`, `share.peacocks.me` and `firmware.peacocks.me` at the VPS. Do this before the edge is deployed, or
   its certificates fail.
2. Give the sign-in client its secret (sso [Set up](../sso/README.md#set-up), step 3):

   ```sh
   sops set secrets/sso.yaml '["ionos-de-files"]' "\"$(openssl rand -base64 32 | tr -- '+/' '-_')\""
   ```

3. Deploy the hypervisors so they pin `10.100.2.16`, then install the VM
   ([hosts/README.md](../../../hosts/README.md#add-a-vm)) and run `homelab-router apply`.
4. Give it the data volume. Nothing serves without it. It is in the pool `ceph`, so it survives a lost hypervisor, and
   Incus keeps a snapshot of each of the last 14 days:

   ```sh
   incus storage volume create ceph files-data --type=block size=200GiB snapshots.schedule=@daily snapshots.expiry=14d
   incus config device add files data disk pool=ceph source=files-data
   ssh admin@files.labs.internal lsblk                      # the new, empty disk, e.g. sdb
   ssh admin@files.labs.internal sudo mkfs.ext4 -m 0 -O quota,project -E quotatype=prjquota -L files-data /dev/sdb
   ssh admin@files.labs.internal sudo systemctl start files-private files-public samba-smbd nginx
   ```

5. Set your SMB password:

   ```sh
   ssh -t admin@files.labs.internal sudo smbpasswd -a altirix
   ```

6. Paste the router's patch (Altirix/Mikrotik), then deploy `auth` (it makes the client) and `ionos-de`.
7. Connect it as a drive on Windows, it asks for the password:

   ```powershell
   net use F: \\files.labs.internal\files /user:altirix /persistent:yes
   ```

## Add a person

For the web, add `files_users` to their groups in `hosts/virtual/auth/default.nix`. For SMB, add the name to
`homelab.files.smb.users`, deploy `files`, and set a password (step 5). Both see and change every file.

## More space

Ceph keeps three copies, so 1 GiB here is 3 GiB of disk. Check `sudo ceph df` on a hypervisor first. A volume only
grows:

```sh
incus storage volume set ceph files-data size=400GiB
ssh admin@files.labs.internal sudo resize2fs /dev/disk/by-label/files-data
```

Then raise `homelab.files.size` or a section's `size` and deploy `files`.

## Backups

`private/`, `public/` and the sections are in `homelab.backup.paths`, off-host once the host turns backups on
([backup README](../backup/README.md)). Until then the daily snapshots are the only history. They are on the same Ceph
cluster: they help against a deleted file, not against a lost cluster.

To get a file back from a snapshot, copy the snapshot to a volume of its own and look at it on the VM:

```sh
incus storage volume snapshot list ceph files-data
incus storage volume copy ceph/files-data/<snapshot> ceph/files-restore
incus config device add files restore disk pool=ceph source=files-restore
ssh admin@files.labs.internal lsblk                      # the new disk, e.g. sdc
ssh admin@files.labs.internal 'sudo mount -o ro /dev/sdc /mnt && ls /mnt/private'
```
