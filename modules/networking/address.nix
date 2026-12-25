# The address the rest of the lab knows a host by, from its config: on labs, on mgmt, or its end of the tunnel. null: it
# has none that is fixed.
{ lib }:
c:
let bare = address: lib.head (lib.splitString "/" address); in
if c.homelab.labs.address or null != null then c.homelab.labs.address
else if c.homelab.lan.vlans.mgmt.address or null != null then bare c.homelab.lan.vlans.mgmt.address
else if c.homelab.wireguard.enable or false then bare (lib.head c.homelab.wireguard.address)
else null
