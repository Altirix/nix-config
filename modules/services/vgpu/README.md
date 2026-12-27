# vgpu

NVIDIA vGPU drivers, built by the `vgpu-host` and `vgpu-guest` modules of
[nix-packages](https://github.com/Altirix/nix-packages/tree/main/vgpu). Those modules have the build only. The release
and the zip are the lab's, here. The host keeps the card. Incus VMs get
a mediated slice of it. FastAPI-DLS on `hosts/virtual/dls` (`10.100.0.12`) licenses the guests.

| File | Imported by | Does |
|---|---|---|
| `host.nix` | `modules/compute.nix` | The host driver. Adds `iommu=pt`. |
| `guest.nix` | `modules/virtual.nix` | The GRID guest driver and its license token. |
| `common.nix` | both | `homelab.vgpu.enable` and `release`. Gives the release to nix-packages' module and allows the unfree driver. |
| `releases.nix` | `common.nix` | The releases the lab can run: versions and file hashes. |

| Where | State |
|---|---|
| `andromeda` | Host driver on (`hosts/compute/andromeda`), Tesla T4 |
| `bode`, `centaurus` | Imported, off |
| VMs in this flake | Imported, off. No VM enables it now. |
| Windows guests | Set up by hand ([incus/README.md](../incus/README.md#vgpu)) |

## Options

| Option | Default | Meaning |
|---|---|---|
| `homelab.vgpu.enable` | `false` | Install the host driver (`host.nix`) or the guest driver (`guest.nix`). |
| `homelab.vgpu.release` | `"19.6"` | A key of `releases.nix`. |
| `homelab.vgpu.license.server` | `null` | Guest only. The FastAPI-DLS address. `null` leaves the guest unlicensed and throttled. |
| `homelab.vgpu.license.rootCa` | `null` | Guest only. The DLS root certificate. Guests on 18.x and later need it. |

The host and its guests must run the same release.

## Host

The GRID KVM zip is not a public download. Add it to the store of the machine that builds. Compute hosts build on
themselves (`buildOnTarget`), so add it on the hypervisor. Do this as root, one time for each release:

```sh
nix-store --add-fixed sha256 NVIDIA-GRID-Linux-KVM-<host>-<guest>-<windows>.zip
```

For a release in `releases.nix`, the system keeps the zip as a dependency. The weekly garbage collection does not
delete it.

To give a VM a slice:

1. Get the mdev type ids:

   ```sh
   incus info --resources
   ```

2. Add the slice to the VM:

   ```sh
   incus config device add --project work <vm> gpu gpu gputype=mdev mdev=nvidia-<id>
   ```

### Metrics

The host runs nvidia_gpu_exporter on loopback (`nvidia-smi`), and vmagent sends it with the other metrics (job
`gpu`): use, memory, temperature, power and clocks of the card. Grafana's NVIDIA GPU dashboard shows them, and
`GpuHot` fires above 85 °C ([monitoring README](../monitoring/README.md)).

## Guest

| Setting | Value |
|---|---|
| `license.server` | The `listen.ip` of dls: `10.100.0.12` |
| `license.rootCa` | A copy of `/var/lib/fastapi-dls/cert/my_root_certificate.pem` from dls |
| Router rule | `labs: dls in` (Altirix/Mikrotik) |

`nvidia-dls-token` gets the client token one time, into `/etc/nvidia/ClientConfigToken`. `nvidia-gridd` renews the
lease with it. To get a new token, delete the `.tok` file and restart `nvidia-dls-token`.

DLS has a self-signed certificate. The token download does not check it (`curl --insecure`).

## Add a release

1. Add an entry to `releases.nix` with the `host`, `guest` and `windows` driver versions.
2. Get `zipHash` from the host zip:

   ```sh
   nix hash file --type sha256 <zip>
   ```

3. Get `guestHash` from the guest driver:

   ```sh
   nix store prefetch-file https://storage.googleapis.com/nvidia-drivers-us-public/GRID/vGPU<release>/NVIDIA-Linux-x86_64-<guest>-grid.run
   ```

4. Set `homelab.vgpu.release` on the host and its guests.

A host build stops with an assertion if `zipHash` is not set. The kernel module fixes and the build itself are in
nix-packages (`vgpu/README.md` there).
