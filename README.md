# NixOS Homelab

Flake for the homelab hosts.

- `modules/<category>/` hold the building blocks (system, disks, networking, services).
  Each is inert until enabled through `homelab.*` options and has no site values baked in.
  Real config files live next to them in `config/`, not inside the `.nix` files.
- `modules/default.nix` is what every host gets: the generic blocks plus the baseline config.
- `modules/{compute,storage,virtual,edge,printer,wsl}.nix` compose the blocks for a type of host, import
  the extra blocks it needs and hold the values shared by every host of that type.
- `hosts/` say what is specific to one machine and import one of those type modules.

## Layout

```
flake.nix      discovers hosts/<group>/<name>/default.nix, adds modules/default.nix
modules/       building blocks and host types
hosts/         one directory per machine, grouped by type
installers/    live installer and recovery systems (installers/chromebook: per board)
secrets/       sops files shared by a host type (common.yaml by every host)
docs/          design notes
tests/         NixOS VM tests, flake checks (listed in tests/default.nix)
.github/       CI: every check on pull requests and pushes to main, a weekly flake.lock update pull request
```

| Read | For |
|---|---|
| [modules/hardware/chromebook/README.md](modules/hardware/chromebook/README.md) | Chromebooks on stock firmware: USB installer, install, A/B updates, recovery |
| [hosts/sbc/tomato.md](hosts/sbc/tomato.md) | the Google Tomato board and Colluvium |
| [hosts/README.md](hosts/README.md) | the hosts, adding one, installing a VM |
| [modules/README.md](modules/README.md) | what each module does |
| [modules/networking/README.md](modules/networking/README.md) | labs (VLAN 100), address pinning, labs-mesh, where the router's config lives |
| [modules/services/incus/README.md](modules/services/incus/README.md) | ssh into VMs, Windows VMs, vGPU |
| [modules/services/mcp/README.md](modules/services/mcp/README.md) | MCP servers for agents, presets, who can reach them |
| [modules/services/cache/README.md](modules/services/cache/README.md) | the attic binary cache CI pushes to and pulls from |
| [modules/disks/README.md](modules/disks/README.md) | `homelab.storage`, partition labels |
| [hosts/sbc/rock5c.md](hosts/sbc/rock5c.md) | the ROCK 5C Klipper hosts |
| [docs/scope-usability.md](docs/scope-usability.md) | what host-driven config covers |

## Checks

CI (`.github/workflows/checks.yml`) evaluates every host and builds every check in `tests/default.nix`:

| Check | Covers |
|---|---|
| `policy` | invariants on every host's evaluated config (key-only ssh, firewall, no passwords, unfree off, logs reach a collector, every sops secret's key exists, services the repo defines don't run as root) and what hosts must not share (hostId, labs, labs-mesh and lan addresses, mesh nodeId) |
| `lint` | deadnix, statix (`statix.toml`), shellcheck (`.shellcheckrc`), ruff (`ruff.toml`), actionlint, links between the docs, every sops file covered by `.sops.yaml` and encrypted, no private keys |
| `chromebook`, `chromebook-slots`, `tomato` | Chromebook boot formats, A/B slots, the Tomato board |
| `mcp`, `rea` | the MCP servers and REA in VMs |
| `cache` | the attic cache: its signing key, scoped tokens, public pulls |

Every Monday Dependabot bumps the pinned actions and `.github/workflows/update-flake-lock.yml` opens (or refreshes) a pull request from `update-flake-lock`
updating every input, and runs the checks on it.

Locally, the fast ones first:

```sh
nix flake check --no-build
nix build -L .#checks.x86_64-linux.policy .#checks.x86_64-linux.lint
nix flake check -L
```

## Secrets

```sh
ssh-keyscan -t ed25519 <host> | nix run nixpkgs#ssh-to-age   # add to .sops.yaml keys, groups and a host rule
sops updatekeys secrets/*.yaml hosts/*/*/secrets.yaml
sops hosts/<group>/<name>/secrets.yaml
```

Login is key-only as `admin`, every `modules/system/keys/admin/*.pub` is authorized on every
host and no host builds without one. There is no root or console password.

## Install and deploy

```sh
nix run github:nix-community/nixos-anywhere -- --flake .#<name> root@<ip>
```

Deploy VMs by their labs name, built where you run it and copied over:

```sh
nixos-rebuild switch --flake .#<name> --target-host admin@<name>.labs.internal --sudo
```

The hypervisors build on themselves (`--build-host`), each its own closure:

```sh
for h in andromeda bode centaurus; do
  nixos-rebuild switch --flake .#$h --target-host admin@$h.mgmt.internal --build-host admin@$h.mgmt.internal --sudo
done
```

VMs and the printers install differently, see [hosts/README.md](hosts/README.md) and
[hosts/sbc/rock5c.md](hosts/sbc/rock5c.md).
