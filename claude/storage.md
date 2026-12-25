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
| `baikal` with made-up ids and a share for a VM | Evaluates, system and disko script |
| The hypervisors' Incus profiles before and after `labs.nix` | The same |

## Open

- No VM has used a share yet. The test uses an empty container, as a VM needs KVM inside the test's VM. In a VM,
  `incus-agent` mounts the share after boot, not a unit of ours. The first service on a share must not start without it
  (`AssertPathIsMountPoint`), or it writes to the VM's own disk.
- Files on a share have the numeric owner that the VM gives them. Pin the uid of the service that owns them.
