# Modules

```
default.nix              every host: disko, sops, generic blocks, packages, locale, nix, admin user
packages.nix             `homelabPackages`: what Altirix/nix-packages builds
compute.nix              the three incus + ceph hypervisors: mesh, frr, ceph, incus and their values
compute/                 incus certificates
storage.nix              storage servers: a big pool, an incus of their own for the VMs that use it, not in the cluster
virtual.nix              incus VMs: their hardware, labs values, the front doors' addresses
virtual/                 give-back-cache.sh: a VM hands page cache back to its hypervisor
edge.nix                 public-facing hosts: wireguard, egress NAT, port forwards, static sites, ssh, the cache, ntfy, status, home and look modules, site checks
decoy.nix                a ContextHole trap on a rented server: no tunnel, no logs or metrics to the lab, real ssh on 52022
sbc.nix                  SBCs: shared Wi-Fi secrets, DHCP, SSH, mDNS and storage defaults
printer.nix              printer SBCs: sbc.nix + klipper, moonraker, mainsail
wsl.nix                  NixOS-WSL distros, the deploy box: Windows' hostname, ssh agent, ~/.ssh and .gitconfig, deploy tools
desktop.nix              desktops: Hyprland, Secure Boot, hibernation, not on labs
desktop/                 the desktop blocks: login and session, Hyprland config, dual boot with Windows (swap-to-windows,
                         Windows partitions, the Windows VM and its guards)
system/                  ssh (admin keys in keys/admin/*.pub), secrets, boot (grub across mirrored ESPs),
                         deploy/ (homelab.deploy: where a host is deployed to, the homelab-deploy tool),
                         agents/ (homelab.agents: agent-config hook, skills and delegate-mcp for Claude Code on dev),
                         secure-boot (lanzaboote), hibernate (and what must pass first), unfree (allowed names),
                         tools (what every host gets for work on it)
hardware/                rock5c.nix + rock5c/ (U-Boot + RK3582 unlock patches from Armbian, extlinux, panthor shader mask, AIC8800 wifi)
                         chromebook/ (stock-firmware Depthcharge boot: signed A/B + recovery kernel slots, installer images)
                         tomato.nix + tomato/ (Google Tomato MT8195 board on chromebook/, radio kill-line overlay)
                         firmware-subset.nix (a few blobs out of linux-firmware)
                         nvidia.nix (a local NVIDIA GPU: open modules, Wayland, hibernation)
disks/                   disko.nix (homelab.storage -> disko.devices, LUKS and swap for an ext4 or btrfs root), zfs.nix
networking/              lan (VLAN trunk), mesh, frr, wifi (wpa_supplicant, SSID/PSK from sops),
                         labs (an incus VM's address on VLAN 100, pinned by the hypervisors), labs-mesh (its static address on the overlay),
                         router/ (homelab-router: the hosts' DNS names and edge rules on the router with OpenTofu, its export for agents)
services/                ceph/, incus/ (+ unattended Windows VMs), wireguard/ (+ egress NAT, port forwards),
                         web/ (nginx: static or proxied sites, sites `from` what other hosts publish, optional ACME, Kanidm sign-in,
                         MCP auth with Kanidm tokens or Switchboard scope keys), klipper/ (Klipper, Moonraker and Mainsail, metrics, webcam),
                         vgpu/ (NVIDIA vGPU: host.nix on compute, guest.nix on virtual, releases.nix pins both)
                         agent-host/ (Claude Code Remote Control: a server per repo, a worktree per session, limits for their runs),
                         agent-share/ (big generated files between the agent VMs over NFS, read-only once added),
                         mcp/ (MCP servers for agents, one sandboxed unit each, servers/: presets, REA, KiCad and the playwrights behind Switchboard;
                         what nixpkgs lacks is built in Altirix/nix-packages), sso/ (Kanidm server + the gateway in front of it),
                         switchboard/ (Switchboard: one MCP address per project, a session each, projects in its portal),
                         monitoring/ (journal and metrics from every host, collector.nix: VictoriaLogs,
                         VictoriaMetrics, Grafana, vmalert; probes.nix: site checks; postgres.nix: PostgreSQL metrics;
                         router.nix: the router over SNMP), partdb/ (Part-DB),
                         inventree/ (InvenTree), paperless/ (Paperless-ngx), immich/ (Immich, phone photos on a share),
                         vaultwarden/ (Vaultwarden, passwords),
                         balance/ (Balance, bill splitting: Altirix/nix-packages' module behind the edge),
                         contexthole/ (the dashboard of the trap: Altirix/nix-packages' module, locked down),
                         files/ (the file share: Samba, and dufs for the web, one behind sign-in and one public),
                         firmware/ (a section of it: files by checksum for agents, our releases from recorded differences),
                         finance/ (Finance, investments over time: the same, on Balance's VM),
                         bifrost/ (Bifrost LLM gateway with a virtual key per client), open-webui/ (chat on top of it),
                         code/ (T3 Code and the coding agents),
                         ci-runner/ (GitHub Actions runners),
                         github-mirror/ (a copy of the GitHub repos, read over ssh),
                         cache/ (attic binary cache, CI's, on the edge), ntfy/ (push to the phone, on the edge),
                         status/ (the public status page, Gatus, on the edge),
                         home/ (the start page, Homepage, on the edge, where sign-in lands),
                         look/ (the pixel look of the sign-in page: Altirix/nix-packages' theme, served by the edge),
                         blog/ (the personal site on the edge, its pages synced from Altirix/web without a deploy),
                         vulnerabilities/ (the weekly scan: each host's package list, the public data on the edge, the scan on monitoring),
                         shares/ (directories of a storage server's big pool for its VMs, with snapshots),
                         backup/ (restic to an off-host repository, every service adds its data, off until a host turns it on)
*/config/                real config files (frr.conf, nftables tables, autounattend.xml) with @name@ placeholders
*/scripts/               bootstrap scripts, wrapped with writeShellApplication (shellcheck at build), and the
                         PowerShell that runs inside Windows VMs
```

Details: [networking/README.md](networking/README.md), [system/agents/README.md](system/agents/README.md), [disks/README.md](disks/README.md),
[desktop/README.md](desktop/README.md),
[hardware/chromebook/README.md](hardware/chromebook/README.md), and a README in each of `services/`
[backup](services/backup/README.md), [balance](services/balance/README.md), [bifrost](services/bifrost/README.md), [blog](services/blog/README.md), [cache](services/cache/README.md), [ci-runner](services/ci-runner/README.md), [code](services/code/README.md), [contexthole](services/contexthole/README.md), [files](services/files/README.md), [finance](services/finance/README.md), [firmware](services/firmware/README.md),
[github-mirror](services/github-mirror/README.md), [incus](services/incus/README.md),
[inventree](services/inventree/README.md), [klipper](services/klipper/README.md), [mcp](services/mcp/README.md), [monitoring](services/monitoring/README.md),
[ntfy](services/ntfy/README.md), [vulnerabilities](services/vulnerabilities/README.md), [status](services/status/README.md), [home](services/home/README.md), [immich](services/immich/README.md), [paperless](services/paperless/README.md), [shares](services/shares/README.md), [partdb](services/partdb/README.md), [sso](services/sso/README.md), [switchboard](services/switchboard/README.md), [vaultwarden](services/vaultwarden/README.md).
