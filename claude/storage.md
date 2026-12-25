# Storage server: handoff

Read `modules/services/shares/README.md` first. This file has what a new session needs and a human does not.

Last update: 2026-12-25.

## State

| Item | Value |
|---|---|
| `baikal` | Not installed. It has no `default.nix` on purpose, so the flake skips it: the disk ids and the network card's name are missing. The name is Claude's choice (lakes), the owner may change it before the install |
| `10.90.0.20` | Free in the flake and outside the router's DHCP pool. Not checked against what is on the network |
| Hardware, from the owner | Ryzen 5700X, 64 GB ECC, SAS HBA 9305, 4 SATA ports on the motherboard, 1 GbE, 8x 6 TB HDD, 6x 800 GB and 2x 1.92 TB SAS SSD, 2x 960 GB and 2x 200 GB SATA SSD ("I think") |
| The two 960 GB SATA SSDs | Not used here: they are the size of the cluster's Ceph disks, which have no spare |

## What was tested

| Test | Result |
|---|---|
| `checks.x86_64-linux.storage` | The host type in a VM without KVM, about 6 minutes: datasets, Incus on its own, the project's limit to the shares, a snapshot, a power cut, a missing pool |
| `checks.x86_64-linux.immich` | A service on a mount that comes late, with Kanidm and the edge, about 17 minutes without KVM. Face and search models are not in it: they come from the internet |
| `baikal` with made-up ids and a share for a VM | Evaluates, system and disko script |
| The hypervisors' Incus profiles before and after `labs.nix` | The same |

## Open

- No VM has used a share yet. The test uses an empty container, as a VM needs KVM inside the test's VM. In a VM,
  `incus-agent` mounts the share after boot, not a unit of ours. A service on a share must not start without it, or it
  writes to the VM's own disk: `modules/services/immich` waits for the mount in a unit of its own. Its test mounts a disk
  late, in place of the agent.
- Files on a share have the numeric owner that the VM gives them. Pin the uid of the service that owns them.
- `github-mirror` is the first VM with a share. It was not installed. Its unit checks that the share is a mount point in
  an `ExecStartPre` and not with `AssertPathIsMountPoint`: a failed assert does not make a unit failed, so no alert. On
  the server, check that the VM may change the owner of the share's directory (`install -d -o`).
