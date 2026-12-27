# Hosts

Every `hosts/<group>/<name>/default.nix` is a host. A host with an empty `default.nix` is a placeholder and not built.

`flake.nix` gives each host these modules. The host's `default.nix` does not import them.

| Module | From |
|---|---|
| `modules/default.nix` | every host |
| `modules/<group>.nix` | the group directory: `compute`, `storage`, `decoy`, `edge`, `virtual`, `sbc`, `wsl`, `desktop` |
| `hardware-configuration.nix`, `storage.nix`, `networking.nix` | the host directory, if the file exists |
| `secrets.yaml` | the host directory, if the file exists (`sops.defaultSopsFile`) |

```
_template/                 a VM, copy this for a new host
compute/<name>/            the three incus + ceph hypervisors
  default.nix              host-only settings
  storage.nix              disks, boot, ceph disks, zpools
  networking.nix           trunk interface, VLAN ids/addresses, mesh links/nodeId
  hardware-configuration.nix
(decoy)                    the ContextHole trap on a rented server is in a private flake, not here (see modules/services/contexthole/README.md)
edge/ionos-de/             public-facing VPS
  networking.nix           wireguard interface + peers, port forwards
  services.nix             web sites: static ones, and the lab services it fronts (`from`): the SSO gateway
                           (auth.peacocks.me), mcp.peacocks.me (Kanidm or scope keys), home, monitoring, parts, inventree, docs,
                           chat, code and switchboard (Kanidm sign-in), finance.peacocks.me (its own Kanidm sign-in),
                           vault.peacocks.me (its own accounts),
                           balance.peacocks.me (its groups' own links), status.peacocks.me (public),
                           cache.peacocks.me (attic, modules/services/cache/README.md), ntfy.peacocks.me (alerts,
                           modules/services/ntfy/README.md)
  secrets.yaml             its own secrets (auth, balance, llm, mcp-data and monitoring have one too, the hypervisors and SBCs share secrets/)
sbc/{silt,loam}/           Klipper on ROCK 5C Lites, see sbc/rock5c.md
sbc/talus/                 headless MT8195 Tomato, USB installer -> eMMC (see sbc/tomato.md)
virtual/auth/              Kanidm, SSO at auth.peacocks.me via the edge (see modules/services/sso/README.md)
virtual/balance/           Balance, bill splitting without accounts (balance.peacocks.me, no sign-in in front, see modules/services/balance/README.md), and
                           Finance, investments (finance.peacocks.me, its own Kanidm sign-in, see modules/services/finance/README.md)
virtual/{ci-1,ci-2}/       GitHub Actions runners for private repos, on two hypervisors (see modules/services/ci-runner/README.md)
virtual/ci-public/         the same for the public repos, their own branches only
virtual/contexthole/       the dashboard of the ContextHole trap, closed in both directions (see modules/services/contexthole/README.md)
virtual/dev/               T3 Code and the coding agents (code.peacocks.me, behind Kanidm sign-in, see modules/services/code/README.md)
virtual/dls/               FastAPI-DLS, licenses vGPU guests over labs (shared zone)
virtual/files/             the file share: SMB from home, files.peacocks.me (behind Kanidm sign-in), share.peacocks.me (its public folder,
                           for anyone), firmware.peacocks.me (its firmware section, with a key), see
                           modules/services/files/README.md and modules/services/firmware/README.md
virtual/fw-ig5236/         agent sessions for the IG5236 firmware, steered from claude.ai (see modules/services/agent-host/README.md)
virtual/agent-store/       the share for what the agent VMs generate (see modules/services/agent-share/README.md)
virtual/github-mirror/     a copy of the GitHub repos, on the storage server (see modules/services/github-mirror/README.md)
virtual/inventree/         InvenTree, parts inventory next to Part-DB to compare (inventree.peacocks.me, behind Kanidm sign-in)
virtual/llm/               Bifrost gateway for Claude Code and other clients (labs only), Open WebUI chat (chat.peacocks.me, behind Kanidm sign-in)
virtual/monitoring/        logs, metrics, Grafana and alerts of every host (monitoring.peacocks.me, see modules/services/monitoring/README.md)
virtual/mcp-data/          MCP servers for agents holding tokens or data, and Switchboard's relay (labs, via the edge, see modules/services/mcp/README.md)
virtual/mcp-sandbox/       Switchboard's gateway and portal; REA and KiCad per project and session, no egress, reset from a snapshot
virtual/mcp-web/           MCP servers that read the open web: searxng, and the browsers (Switchboard's playwright kind) as a remote runner
virtual/paperless/         Paperless-ngx, documents for people and LLMs (docs.peacocks.me, behind Kanidm sign-in)
virtual/partdb/            Part-DB, electronic parts inventory (parts.peacocks.me, behind Kanidm sign-in)
virtual/vault/             Vaultwarden, passwords (vault.peacocks.me, no sign-in in front, see modules/services/vaultwarden/README.md)
wsl/wsl/                   NixOS-WSL distro on Windows (modules/wsl.nix), see Install a WSL distro below
storage/baikal/            the storage server, not installed yet: it has no default.nix (see modules/services/shares/README.md)
desktop/onyx/              the main PC (RTX 3080)
desktop/quartz/            the second PC (RTX 4060)
desktop/ruby/              the laptop (Ryzen 5 4600H)
                           onyx and quartz dual boot Windows from their own NVMe, ruby is NixOS only.
                           The desktops share modules/desktop.nix: Hyprland, Secure Boot, LUKS, hibernation (see
                           modules/desktop/README.md). Not deployed by homelab-deploy, rebuild each on itself
```

## Names

| Group | Theme | Hosts |
|---|---|---|
| `compute` | galaxies | andromeda, bode, centaurus |
| `sbc` | soil | silt, loam, talus |
| `storage` | lakes | baikal |
| `virtual` | the service they run | auth, monitoring, mcp-web ... |
| `desktop` | stones and minerals, one for each letter | onyx (RTX 3080 PC), quartz (RTX 4060 PC), ruby (Ryzen 5 4600H laptop) |

Free stone names for new clients: agate, beryl, cobalt, diamond, emerald, flint, garnet, halite, iolite, jade, kyanite,
lapis, mica, nickel, pyrite, spinel, topaz, umber, vesuvian, wolfram, xenotime, yooperlite, zircon.

The template is for a VM (`modules/virtual.nix`: one ext4 disk, a pinned labs address). `modules/compute.nix`
is only for the three hypervisors; their `storage.nix`/`networking.nix` show zfs
roots, ceph disks, VLAN trunks and the mesh.

## Add a VM

```sh
cp -r hosts/_template hosts/virtual/<name>
```

`modules/virtual.nix` describes an Incus VM's hardware and root disk, so a VM needs no `hardware-configuration.nix`
or `storage.nix`. Add a `storage.nix` only for data volumes (see `virtual/monitoring/`).

Pick its address in a zone ([modules/networking/README.md](../modules/networking/README.md)) and set it in
`networking.nix`, then deploy the hypervisors (`homelab-deploy switch <hypervisor>`, one per run). They make its pin profile; an instance without a pin can't send
anything on labs. They only add pins to instances that already exist, so create it with the profile, booting the
installer ISO (import it once, under its own name per build):

```sh
incus storage volume import ceph <installer>.iso <installer> --type=iso
incus init <name> --empty --vm -p default -p <name>
incus config device add <name> install disk pool=ceph source=<installer> boot.priority=10
incus start <name>
```

Install it from the hypervisor it runs on, over vsock: the installer has no network (labs has no DHCP), so this is
the one place `<name>.incus` is the way in, afterwards it's `<name>.labs.internal` (see
[modules/services/incus/README.md](../modules/services/incus/README.md)). The stock installer has no key: set a root
password from its console first (`incus console <name> --type=vga`, `sudo passwd root`). Everything comes from the
hypervisor over vsock, the installer downloads nothing; with 1 GiB, give it zram so what's copied fits:

```sh
ssh root@<name>.incus 'modprobe zram && zramctl /dev/zram0 --size 2G --algorithm zstd && mkswap /dev/zram0 && swapon /dev/zram0 && mount -o remount,size=2G /nix/.rw-store'
nixos-anywhere --flake .#<name> --target-host root@<name>.incus --no-substitute-on-destination \
  --extra-files <dir with etc/ssh/ssh_host_ed25519_key>
```

Then detach the ISO, so it boots its own disk:

```sh
incus config device remove <name> install
```

The router gives it that name, and lets the edge reach the ports it publishes, after
([modules/networking/router/README.md](../modules/networking/router/README.md)):

```sh
homelab-router apply
```

From then on it deploys like every VM, at `<name>.labs.internal` (README.md, Install and deploy):

```sh
homelab-deploy switch <name>
```

A VM lost with its hypervisor: [docs/dead-hypervisor.md](../docs/dead-hypervisor.md).

## Install a WSL distro

`modules/wsl.nix` is a NixOS-WSL distro: Windows owns the kernel, disks and network, so there is no
hardware-configuration.nix, storage.nix or labs address, and it ships no logs. The default user is `admin`.
It's where deploys run from, with `homelab-deploy`, `nixos-rebuild`, `nixos-anywhere`, `sops` and `age`.

It takes the Windows host's identity, `homelab.wsl.windowsUser` names the account:

- hostname: none of its own, WSL uses the Windows computer name. The flake output is still the directory name, so
  rebuild with `#wsl`, not a bare `--flake .`.
- ssh: keys stay in Windows' OpenSSH agent, WSL's ssh asks it (`wsl.ssh-agent`, wsl2-ssh-agent). `~/.ssh` is a link
  to `C:\Users\<user>\.ssh`, so `config` and `known_hosts` are shared and each key's `.pub` picks it in the agent.
  `IdentityFile` and `Include` paths need to be `~/.ssh/...`, not `C:\...`, and a `ProxyCommand` running a `.exe`
  only works on Windows. The Windows drives mount as `admin`'s at 0755, ssh refuses a config others can write.
- git: `C:\Users\<user>\.gitconfig` is included (name, email, aliases), then checkouts are LF
  (`core.autocrlf=input`), ssh remotes go through the agent and https ones through Git for Windows' credential
  manager. Keep the checkout you deploy from in WSL (`~/nix-config`): a flake on `/mnt/c` is slow to copy into the
  store, and the drives' 0755 makes git there see every file as changed.

The agent has to be running with the keys in it, from an admin PowerShell on Windows:

```powershell
Set-Service ssh-agent -StartupType Automatic
Start-Service ssh-agent
ssh-add
```

The agent keeps the keys, also after a reboot, so ssh and `homelab-deploy` don't ask for a passphrase again. For a key
that sops uses (README.md, Secrets), WSL keeps an unlocked copy in memory after the first passphrase. WSL stops 15
seconds after its last shell and loses it, unless `C:\Users\<user>\.wslconfig` says to run until Windows restarts:

```ini
[general]
instanceIdleTimeout=-1

[wsl2]
vmIdleTimeout=-1
```

Import the stock NixOS-WSL image ([releases](https://github.com/nix-community/NixOS-WSL/releases)) and switch it
to this flake from inside the distro. Keep `system.stateVersion` at the image's own, check it first:

```sh
grep stateVersion /etc/nixos/configuration.nix
nix-shell -p git --run 'git clone https://github.com/Altirix/nix-config ~/nix-config'
sudo nixos-rebuild boot --flake ~/nix-config#wsl
```

The stock image's user is `nixos`, changing it only takes after WSL starts the distro as root once, and the drive
mount options only after WSL shuts down. From Windows:

```powershell
wsl --shutdown
wsl -d NixOS --user root exit
wsl --shutdown
```

After that, `wsl -d NixOS` opens as `admin`, update it like any host with `sudo nixos-rebuild switch --flake ~/nix-config#wsl`.
