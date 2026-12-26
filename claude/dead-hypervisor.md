# Dead hypervisor guide

Notes on `docs/dead-hypervisor.md`. Last update: 2026-12-25.

Nothing in it ran on the lab or in a VM. The steps were read out of these sources, at the versions in `flake.lock`:

| Claim | Read in |
|---|---|
| A member with the same name can't join, `cluster remove --force` drops its instances from the database | Incus 7.8.0, `cmd/incusd/api_cluster.go`, `internal/server/db/node.go` (`ClearNode`) |
| Joining needs an empty dataset as `source` | `internal/server/storage/drivers/driver_zfs.go` |
| In a cluster, `incus admin recover` scans the pools that the cluster has, local ones too, but adds no local pool | `cmd/incusd/api_internal_recover.go` |
| A copy with the same pinned address is only refused on the same member | `internal/server/device/nic_bridged.go` (`checkAddressConflict`) |
| `--osd-id` needs an id that is destroyed or not there | ceph-volume 20.2.4, `util/prepare.py` (`osd_id_available`) |
| `--disko-mode format` imports a pool that exists and makes only missing datasets, `mount` formats nothing, the default wipes | disko's `lib/types/{gpt,zpool,zfs_fs}.nix`, nixos-anywhere 1.14.0 |

Open:

- `incus-bootstrap.sh` lets the seed (andromeda) run the preseed of a new cluster when no peer
  listens on 8443, for example before the mesh is up. With a peer that listens but gives no token it stops. Incus makes
  the pools `nvme` and `bulk`, then refuses `ceph` (`driver_ceph.go`, `Create`: its placeholder volume is there), before
  it turns clustering on (`client/incus_server.go`, `ApplyServerPreseed`). So no second cluster, but a half-made Incus.
- Try a dead member in a VM test: three Incus members without Ceph, one wiped and joined again, `incus admin recover`.
- When off-site backups are on, take out the warning in "What is lost", the standby copies, and go over "Each VM".
