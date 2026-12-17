_:

# REA with dynamic analysis: it runs the samples it's given, so it's alone on its own VM and its root is reset
# from a snapshot after use (modules/services/mcp/README.md). Root in the VM is assumed lost, so nothing in here
# contains it: the router drops every connection it opens and only lets the edge in on 8400 (MCP) and
# 8402 (portal), and the mcp VM's relay on 8401. The only
# REA: one per agent session, behind Switchboard, its state under /var/lib/rea on its own volume (storage.nix), so
# resets keep it.
{
  homelab.mcp.rea = {
    enable = true;
    dynamic = true;
    firmware = true;
    # 24G VM: a dozen sessions with Ghidra open at 1G (~1.5G each with the JVM's overhead).
    ghidraHeap = "1G";
    memoryMax = "3G";
  };

  # Its only secret: the relay's, shared with the mcp VM, where the relay runs (modules/services/switchboard). The
  # sessions can't read it (the runner), root can. Samples run here.
  homelab.switchboard.gateway.relaySecretsFile = ../../../secrets/switchboard-rea.yaml;

  # Its journal goes to the monitoring VM like every host's, the one connection the router lets it open
  # (`labs: rea ships logs`, Altirix/Mikrotik): add that rule before deploying, or the upload fails
  # (and a clean snapshot taken then keeps failing).

  system.stateVersion = "26.05";
}
