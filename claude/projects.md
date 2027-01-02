# Incus projects: handoff

What was tested for `modules/services/incus/README.md`, Projects. Last update: 2026-12-27.

| Tried or read (Incus 7.8.0) | Result |
|---|---|
| `projects` test without KVM | Passes in about 8 minutes. Containers stand in for the VMs |
| Restricted project without profiles of its own | Refused: "Projects without their own profiles cannot be restricted" |
| Move of a running instance | Needs a stop, but for a live move to another member (`instance_post.go`), which our VMs can't do |
| Move on ZFS without snapshots | A clone: the old disk stays in `deleted/` for as long as the new one lives (`driver_zfs_volumes.go`). With a snapshot it is a full copy, so `incus-to-project` makes one first |
| Move of a VM whose pin sets the disk's size | Incus writes the root disk into the instance, and it would hide `homelab.vm.disk`. The script takes it out |
| Paths outside the `default` project | `<project>_<name>`: `/run/incus/`, the ZFS datasets |

Open:

- No real VM moved yet, and the test has no cluster. Move an unimportant VM first.
- The pins in the `default` project are left from before. Nothing removes them, they do no harm. Once all VMs moved, `default` can lose its
  GPU and USB devices in `modules/compute.nix`.
