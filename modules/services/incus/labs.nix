# The labs side of a host that runs VMs, shared by the cluster (modules/compute.nix) and a server on its own
# (modules/storage.nix): the NIC every instance gets, and the profile that pins a VM to its address and size.
{ lib, nodes }:
rec {
  # Isolated ports can't reach each other, only the uplink, so instances on labs only ever talk to the router.
  # IP filtering lets an instance send only from the address pinned to it (its profile below). labs has no DHCP in
  # incus, so an instance without a pin can't send IPv4 or IPv6 at all: no instance picks an address, and with it
  # a zone's router rules (Altirix/Mikrotik), for itself.
  nic = {
    name = "eth0";
    network = "labs";
    type = "nic";
    "security.mac_filtering" = "true";
    "security.ipv4_filtering" = "true";
    "security.ipv6_filtering" = "true";
    "security.port_isolation" = "true";
  };

  # For the default profile: a snapshot of the root disk each night, to undo a bad update (README.md, Snapshots). After
  # the backups' database dumps (from 02:00, up to 2 hours late), so it holds fresh ones. A VM opts out with
  # homelab.vm.snapshots.
  snapshots = {
    "snapshots.schedule" = "0 5 * * *";
    # incus-snapshot-metric looks for the prefix (homelab.incus.snapshotPrefix).
    "snapshots.pattern" = "daily-{{ creation_date|date:'2006-01-02' }}";
    "snapshots.expiry" = "7d";
    # Without it, one made by hand gets the 7 days too. It stays until someone deletes it.
    "snapshots.expiry.manual" = "10y";
  };

  # The VMs of this flake that `server` runs (homelab.vm.server, null for the cluster), name to labs address.
  addresses = server: lib.filterAttrs (_: address: address != null) (lib.mapAttrs
    (_: node:
      if node.config.homelab ? vm && node.config.homelab.vm.server == server
      then node.config.homelab.labs.address else null)
    nodes);

  # For homelab.incus.oomPriorities, of the same VMs.
  oomPriorities = server: lib.filterAttrs (_: score: score != 0)
    (lib.mapAttrs (name: _: nodes.${name}.config.homelab.vm.oomPriority or 0) (addresses server));

  # Named after its instance. Its size is from its own config (homelab.vm), instances that aren't hosts here keep theirs.
  profile = pool: name: address:
    let vm = nodes.${name}.config.homelab.vm or { }; in {
      inherit name;
      config = lib.optionalAttrs ((vm.cpus or null) != null) { "limits.cpu" = toString vm.cpus; }
        // lib.optionalAttrs ((vm.memory or null) != null) { "limits.memory" = vm.memory; }
        // lib.optionalAttrs (!(vm.snapshots or true)) { "snapshots.schedule" = "@never"; };
      devices = {
        eth0 = nic // { "ipv4.address" = address; };
      } // lib.optionalAttrs ((vm.disk or null) != null) {
        # The default profile's root, at this size.
        root = { path = "/"; inherit pool; type = "disk"; size = vm.disk; };
      };
    };
}
