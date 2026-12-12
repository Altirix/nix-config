# ceph

A Ceph cluster on the three hypervisors. Each one runs a mon, a mgr, and an OSD on each of its ceph disks. Incus
keeps the VM disks in it (the `ceph` storage pool, [incus/README.md](../incus/README.md)).

| Item | Value |
|---|---|
| Hosts | `andromeda`, `bode`, `centaurus` (`hosts/compute`) |
| Enabled by | `modules/compute.nix`, with the cluster values |
| Disks | `homelab.storage.ceph.disks` in `hosts/compute/<host>/storage.nix` ([disks/README.md](../../disks/README.md)) |
| Network | The mesh. Daemons bind to the host's mesh loopback address (`homelab.mesh.routerIp`). |
| Keyrings | `ceph-mon-keyring` and `ceph-admin-keyring` in `secrets/compute.yaml` |
| Admin keyring on the host | `/etc/ceph/ceph.client.admin.keyring` |

## Options

| Option | Default | Meaning |
|---|---|---|
| `homelab.ceph.enable` | `false` | Run a mon, a mgr and this host's OSDs. `compute.nix` sets `true`. |
| `homelab.ceph.fsid` | none | The cluster id. Set in `compute.nix`. |
| `homelab.ceph.monitors` | none | Every mon in the cluster, name to address. `compute.nix` uses the mesh addresses. |
| `homelab.ceph.publicNetwork` | none | The ceph public network. `compute.nix` uses the mesh network. |
| `homelab.ceph.clusterNetwork` | `publicNetwork` | The ceph cluster network. |
| `homelab.ceph.address` | `null` | The address the daemons bind to. `null` lets ceph pick one. |
| `homelab.ceph.osdDevices` | `homelab.storage.ceph.devices` | One OSD for each device. |
| `homelab.ceph.osdIdBase` | none | The first OSD id. `compute.nix` sets `nodeId * 10`. |
| `homelab.ceph.keyringFile` | `homelab.secrets.groupFile` | The sops file with the two keyrings. |

Each host must be in `monitors`. An assertion stops the build if it is not.

## OSD ids

An OSD id is `osdIdBase` plus the position of its disk in the list.

| Host | nodeId | OSDs |
|---|---|---|
| andromeda | 1 | `osd.10`, `osd.11` |
| bode | 2 | `osd.20`, `osd.21` |
| centaurus | 3 | `osd.30`, `osd.31` |

Only add a disk at the end of `homelab.storage.ceph.disks`. Do not change the order. A host can have 10 OSDs at
most. More would use the ids of the next host.

## Keyrings

Put both keyrings in `secrets/compute.yaml`. All hypervisors read this file.

| Key | Holds |
|---|---|
| `ceph-mon-keyring` | The `[mon.]` keyring |
| `ceph-admin-keyring` | The `[client.admin]` keyring, and nothing else |

The first mon start puts both keys in the auth database. Incus gives qemu the first key in the admin keyring file.
A `[mon.]` entry above `[client.admin]` breaks the VMs on ceph.

## Bootstrap

The daemons do not start until they have a keyring. Bootstrap units make the keyrings, then start the daemons.

| Unit | What it does |
|---|---|
| `ceph-mon-<host>-bootstrap` | Makes the mon store from the monmap and the two keyrings. Runs one time. |
| `ceph-mgr-<host>-bootstrap` | Makes the mgr keyring when the mons have quorum. |
| `ceph-osd-<id>-bootstrap` | Makes the OSD on its partition with `ceph-volume lvm create` when the mons have quorum. |
| `ceph-osd-activate` | Rebuilds the OSD directories at each boot. They are on tmpfs. |

A bootstrap unit tries again each 15 seconds until it works. It does not block a switch. With three mons, quorum
needs two. On a new cluster, the mgrs and OSDs come up after the second hypervisor is up.

`ceph-osd-activate` does not restart on a switch. A restart under live OSDs mounts their directories again.

## LVM

LVM only reads the OSD partitions (`devices/global_filter` in `/etc/lvm/lvm.conf`). It never activates volume groups
inside the guest disks.

## Deploys

Deploy one hypervisor at a time (`homelab.deploy.alone` in `compute.nix`). Two mons down lose quorum. Check the
cluster before the next deploy ([README.md](../../../README.md)):

```sh
ceph -s
```
