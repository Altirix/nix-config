# wireguard

A WireGuard hub through systemd-networkd. It routes between its peers. It can also send peers out to the internet
(egress) and forward public ports to them.

| Item | Value |
|---|---|
| Host | `hosts/edge/ionos-de`. `modules/edge.nix` sets `homelab.wireguard.enable`. |
| Settings | `hosts/edge/ionos-de/networking.nix`: peers, egress and forwards |
| Tunnel address | `10.0.0.1/24`, UDP `51820` |
| Keys | `hosts/edge/ionos-de/secrets.yaml` |
| nftables | `config/`, with `@name@` placeholders |

The VMs read the tunnel addresses of all WireGuard hosts. They trust the `X-Forwarded-*` headers only from these
addresses (`homelab.publish.proxies` in `modules/virtual.nix`).

## Options

| Option | Default | Meaning |
|---|---|---|
| `homelab.wireguard.enable` | `false` | Make the WireGuard interface. `edge.nix` sets `true`. |
| `homelab.wireguard.interface` | `"wg0"` | The interface name. |
| `homelab.wireguard.address` | none | The addresses of this host in the tunnel. |
| `homelab.wireguard.listenPort` | `51820` | The UDP port. The firewall opens it. |
| `homelab.wireguard.mtu` | `1420` | The tunnel MTU, 1280 to 1500. Clients must use the same. |
| `homelab.wireguard.egress` | `false` | Peers can reach the internet, masqueraded behind this host's address. |
| `homelab.wireguard.forwards` | `[ ]` | Public ports sent to a peer, or to a network that a peer routes. |
| `homelab.wireguard.peers` | `{ }` | Name to peer. The name only selects the preshared key secret. |
| `homelab.wireguard.keyFile` | `sops.defaultSopsFile` | The sops file with the keys. |

### Peer

| Option | Default | Meaning |
|---|---|---|
| `publicKey` | none | The public key of the peer. |
| `allowedIPs` | none | The addresses of the peer. They go in the main routing table. |
| `endpoint` | `null` | Where to reach the peer. |
| `persistentKeepalive` | `null` | Keepalive interval, in seconds. |
| `presharedKey` | `false` | Read `wireguard-psk-<peer>` from `keyFile`. |
| `internetOnly` | `false` | The peer reaches the internet (with `egress`), not other peers or the networks they route. |

Never give a peer `0.0.0.0/0`. Each `allowedIPs` entry becomes a route in the main table.

### Forward

| Option | Default | Meaning |
|---|---|---|
| `proto` | none | `"tcp"` or `"udp"`. |
| `port` | none | A port, or a range such as `"27015-27030"`. |
| `to` | none | The address to send to. |
| `toPort` | `null` | The port on `to`. `null` keeps `port`. A range moves one to one, from `toPort`. |
| `masquerade` | `true` | The traffic comes from this host's tunnel address, so replies come back. `false` keeps the client's address. Then `to` must route replies back through the tunnel. |

An assertion stops the build if a forward:

- covers TCP 22 or the WireGuard port,
- shares a port with another forward,
- has a remapped range that goes past port 65535,
- exists while `address` has no IPv4 address. The forwards are IPv4 only.

## Keys

Put the keys in the `secrets.yaml` of the host.

| Key | Holds |
|---|---|
| `wireguard-private-key` | The private key of this host |
| `wireguard-psk-<peer>` | The preshared key of a peer with `presharedKey = true` |

A change to a key restarts `systemd-networkd`.

## Forwarding rules

Forwarding is denied by default. The module allows:

| Traffic | Rule |
|---|---|
| Peer to peer | Always, but not from a peer with `internetOnly` |
| Peer to anywhere | With `egress` |
| Forwarded ports in, and replies | The firewall accepts `ct status dnat` |

Forwards work from the internet and from peers that use the public address. They do not work on the tunnel address.

TCP through the tunnel gets its MSS clamped to `mtu - 40`, in both directions. Path MTU discovery fails where ICMP
is dropped.

## Caveats

- A forward to a VM skips the checks of the web sites. Do not forward to the MCP VMs
  ([mcp/README.md](../mcp/README.md#from-outside)).
- The `to` address of a forward must be in the `allowedIPs` of a peer. Else the host does not send it into the tunnel.
