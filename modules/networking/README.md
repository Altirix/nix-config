# Networking

## labs (VLAN 100)

Where incus instances live. labs only reaches the router: instance ports are isolated
(`security.port_isolation`), VMs talk to each other through the router or directly over labs-mesh. The
hypervisors never talk to or route for it (`services/incus/config/instance-isolation.nft`).

Every address is a pinned /32 routed through the router, so the /24 a VM sits in is its trust zone: router
rules name zones, not hosts. Same VLAN, same bridge, a zone is only an address range. The cluster's VMs of a zone share an
Incus project ([incus README](../services/incus/README.md#projects)), a new zone needs one in `zones` (`modules/compute.nix`).

| Range | Zone | For |
|---|---|---|
| `10.100.0.0/24` | shared | the router (`10.100.0.1`), what every VM may reach on its ports, and what must not reach out: auth `.10`, monitoring `.11`, dls `.12`, vault `.13`. They open nothing themselves |
| `10.100.1.0/24` | agents | MCP and agent VMs, untrusted: mcp-data `.11`, mcp-sandbox `.12`, mcp-web `.13` (modules/services/mcp/README.md), dev `.14` (modules/services/code/README.md), fw-ig5236 `.15` (modules/services/agent-host/README.md), agent-store `.16` (modules/services/agent-share/README.md) |
| `10.100.2.0/24` | apps | everything else serving something: partdb `.10`, paperless `.11`, inventree `.12`, balance `.14`, llm `.15`, github-mirror `.21` |
| `10.100.3.0/24` | work | VMs you work in (Windows, vGPU guests, dev boxes), home reaches every port |
| `10.100.4.0/24` | trap | the dashboard of the ContextHole trap: contexthole `.10`. Home reaches it on ssh, it reaches the trap's ssh and its time, monitoring reads its port 9100 (modules/services/contexthole/README.md) |
| `10.100.5.0/24` | | free, planned for a deployment VM |
| `10.100.6.0/24` | ci | GitHub Actions runners: ci-1 `.10`, ci-2 `.11`, ci-public `.12`, ci-3 `.13`. The internet and nothing private, home reaches them on ssh (modules/services/ci-runner/README.md) |
| `10.100.7.0/24`-`10.100.254.0/24` | | free, e.g. Kubernetes nodes |
| `10.100.255.0/24` | | unused: the router's old DHCP pool, nothing on labs can take a lease (below) |

A zone only means something if a VM can't pick its address. Every labs NIC filters what it sends to the address
pinned to its instance (`security.ipv4_filtering`/`ipv6_filtering`, `labsNic` in `modules/compute.nix`), and labs
has no DHCP in incus, so an instance without a pin can't send IPv4 or IPv6 at all. Changing the address inside a
VM, root or not, only cuts it off. The router's DHCP server for VLAN 100 is off, nothing could use it.

Each zone's policy is on the router (Router, below): every VM takes its time from the router
(`networking.timeServers` in `modules/virtual.nix`) and may license against dls; home reaches the work zone on every
port and the rest on ssh, RDP and http; the shared zone opens nothing but its logs and its time (and monitoring's alerts to ntfy on the edge,
`10.0.0.1:443`, and its poll of the honeypot's dashboard), so a taken auth or monitoring VM can't reach the internet, the router, home or another VM (their deploys push the whole closure, no
`--use-substitutes`); no zone reaches anything private except through those holes; the agents zone is the MCP
README's (modules/services/mcp/README.md).

Every VM that needs a network sets `homelab.labs.address` (a /32 with the router on-link). The hypervisors then
pin that IP to the incus instance of the same name (profile `<name>`), the only address it can send from. Deploy
the hypervisors, then the VM (until then it has no network). Instances that aren't hosts of this flake (Windows,
vGPU guests) go in `otherAddresses` in `modules/compute.nix` and set the address themselves.

The router routes VM to VM back out VLAN 100 (no ICMP redirects, and `labs.nix` has the VMs ignore them) and the switch isolates the
hypervisor ports from each other (protected ports), otherwise VMs on different hosts still share L2.

## labs-mesh

A VXLAN overlay across the hypervisors (`homelab.mesh.overlay`), so VMs reach each other directly, past the router
and every rule on it: only for VMs that trust each other, nothing uses it now. The projects do not allow it: a zone
that needs it gets the network and the profile in `modules/compute.nix`. The bridge hands out no addresses so each VM sets a static one in `10.254.0.0/24` (`homelab.labsMesh.address`).

## Router (MikroTik)

The router's config, its policy and its rules live in [Altirix/Mikrotik](https://github.com/Altirix/Mikrotik): the
export, and a patch per change. Every zone's policy is there.

Two parts follow the hosts and are not written by hand: each host's DNS name, and the `nix-config: labs: ` rules, for the edge and between VMs (`homelab.dials`).
`homelab-router apply` puts them on the router, removes the ones that no host asks for, and changes nothing else. It also copies the router's export to the
`mcp-data` VM, where agents read it. See [router/README.md](router/README.md).
