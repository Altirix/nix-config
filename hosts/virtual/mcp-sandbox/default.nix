_:

# REA with dynamic analysis, and KiCad, behind Switchboard: a server per agent session. REA runs the samples it's
# given, so it's alone on its own VM and its root is reset from a snapshot after use (modules/services/mcp/README.md).
# Root in the VM is assumed lost, so nothing in here contains it: the router drops every connection it opens (but to the
# monitoring VM's logs, and to Kanidm for the hub's sign-in check) and only
# lets the edge in on 8400 (MCP) and 8402 (portal), the mcp-data VM's relay on 8401 and mcp-web's runner on 8403.
# Switchboard's state lives under /var/lib/rea on its own volume (storage.nix), so resets keep it. Its gateway and
# portal are the lab's only ones: the playwrights run on mcp-web, which dials in (a remote runner).
{
  homelab.mcp.rea = {
    enable = true;
    dynamic = true;
    firmware = true;
    # Ghidra open at 1G is ~1.5G a session with the JVM's overhead.
    ghidraHeap = "1G";
    memoryMax = "3G";
  };

  # KiCad projects too (servers/kicad.nix), with routing: differential pairs and length
  # tuning for the boards' display lanes, and KiCadRoutingTools.
  homelab.mcp.kicad = {
    enable = true;
    mode = "experimental";
  };

  # REA's sessions at 3G and KiCad's at 6G, a few of each at once.
  homelab.vm.memory = "32GiB";
  # Its sessions can start again.
  homelab.vm.oomPriority = 200;

  # Its reset goes back to the `clean` snapshot, which ZFS refuses once there is a newer one.
  homelab.vm.snapshots = false;

  # Its only secrets: the relay's, shared with the mcp-data VM, where the relay runs, and the key of the runners' listener
  # (modules/services/switchboard). The sessions can't read them (the runner), root can. Samples run here.
  homelab.switchboard.gateway.secretsFile = ../../../secrets/switchboard-mcp-sandbox.yaml;

  # Its journal goes to the monitoring VM like every host's, which the router lets it reach
  # (`labs: mcp-sandbox ships logs`, Altirix/Mikrotik): add that rule before deploying, or the upload fails
  # (and a clean snapshot taken then keeps failing).

  system.stateVersion = "26.05";
}
