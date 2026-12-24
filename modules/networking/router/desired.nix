# What nix-config wants on the router, from every host's own config (settings.nix has the router's side):
#   dns    the name each host is deployed at (homelab.deploy.host) to its address,
#   rules  per front door and host behind it, the ports the front door proxies to there (homelab.web.sites), and
#          per VM and host that it dials, the ports it opens there (homelab.dials).
# Nothing else on the router is named here, so nothing else changes (config/main.tf).
{ lib, nodes, settings }:
let
  configs = lib.mapAttrs (_: node: node.config) nodes;
  bare = address: lib.head (lib.splitString "/" address);

  # The address a host's deploy name stands for: on labs, on mgmt, or its end of the tunnel.
  addressOf = c:
    if c.homelab.labs.address or null != null then c.homelab.labs.address
    else if c.homelab.lan.vlans.mgmt.address or null != null then bare c.homelab.lan.vlans.mgmt.address
    else if c.homelab.wireguard.enable or false then bare (lib.head c.homelab.wireguard.address)
    else null;

  dns = settings.dns.extra // lib.listToAttrs (lib.concatMap
    (c: lib.optional (c.homelab.deploy.host or null != null && addressOf c != null)
      (lib.nameValuePair c.homelab.deploy.host (addressOf c)))
    (lib.attrValues configs));

  # Labs address to host.
  onLabs = lib.listToAttrs (lib.concatLists (lib.mapAttrsToList
    (name: c: lib.optional (c.homelab.labs.address or null != null) (lib.nameValuePair c.homelab.labs.address name))
    configs));

  # "http://10.100.1.11:8106/mcp" as { address; port; }.
  target = url:
    let m = builtins.match "(https?)://([^/:]+)(:([0-9]+))?(/.*)?" url; in
    {
      address = lib.elemAt m 1;
      port = if lib.elemAt m 3 != null then lib.toInt (lib.elemAt m 3) else if lib.head m == "https" then 443 else 80;
    };

  # Everything a front door proxies to on labs: its sites' locations and upstreams, with what their `from` hosts
  # publish filled in. Loopback (a service on the front door itself) is not the router's business.
  targetsOf = c:
    let inherit (import ../../services/web/sites.nix { config = c; inherit lib nodes; }) sites; in
    lib.filter (t: onLabs ? ${t.address}) (lib.concatMap
      (s: map target (lib.attrValues s.locations ++ lib.optional (s.upstream != null) s.upstream))
      (lib.attrValues sites));

  # [ 8102 8104 8106 8107 ] as "8102,8104,8106-8107". RouterOS takes 15 ports or ranges in a rule.
  ranges = name: ports:
    let
      spans = lib.foldl'
        (all: port:
          if all != [ ] && (lib.last all).to + 1 == port
          then lib.init all ++ [{ inherit (lib.last all) from; to = port; }]
          else all ++ [{ from = port; to = port; }])
        [ ]
        (lib.unique (lib.sort lib.lessThan ports));
    in
    lib.throwIf (lib.length spans > 15) "router: ${name} has more than 15 ports or ranges, RouterOS takes 15 in a rule"
      (lib.concatMapStringsSep "," (s: if s.from == s.to then toString s.from else "${toString s.from}-${toString s.to}") spans);

  edges = lib.filterAttrs (_: c: c.homelab.web.enable or false) configs;

  edgeRules = lib.concatMapAttrs
    (edge: c: lib.mapAttrs'
      (address: targets:
        let name = onLabs.${address}; in
        lib.nameValuePair "${edge}-to-${name}" {
          comment = "${settings.owner}: ${settings.edge.comment name}";
          adopt_comment = settings.edge.comment name;
          chain = "forward";
          action = "accept";
          connection_state = "new";
          protocol = "tcp";
          src_address = addressOf c;
          dst_address = address;
          dst_port = ranges "${edge} to ${name}" (map (t: t.port) targets);
          in_interface = settings.edge.interface;
          inherit (settings.edge) before;
        })
      (lib.groupBy (t: t.address) (targetsOf c)))
    edges;

  labsAddress = from: to: name:
    let address = configs.${name}.homelab.labs.address or null; in
    lib.throwIf (address == null) "router: ${from} dials ${to}, and ${name} has no labs address" address;

  vmRules = lib.concatMapAttrs
    (from: c: lib.mapAttrs'
      (to: ports: lib.nameValuePair "${from}-to-${to}" {
        comment = "${settings.owner}: ${settings.vms.comment from to}";
        adopt_comment = settings.vms.comment from to;
        chain = "forward";
        action = "accept";
        connection_state = "new";
        protocol = "tcp";
        src_address = labsAddress from to from;
        dst_address = labsAddress from to to;
        dst_port = ranges "${from} to ${to}" ports;
        inherit (settings.vms) before;
      })
      (c.homelab.dials or { }))
    configs;

  # A front door is no VM on labs, so the two never have the same key.
  rules = edgeRules // vmRules;

  # Where the router's export goes: the host whose `router` MCP server reads it (modules/services/mcp/servers/router.nix).
  readers = lib.filter (c: c.homelab.mcp.servers.router.enable or false) (lib.attrValues configs);
  comments = lib.mapAttrsToList (_: rule: rule.comment) rules;
in
assert lib.assertMsg (lib.allUnique comments) "router: two rules have the same comment, the router could not tell them apart";
assert lib.assertMsg (lib.length readers <= 1) "router: more than one host runs the router MCP server";
{
  # config/main.tf's variables, but the user and password.
  tfvars = {
    hosturl = settings.url;
    inherit (settings) owner;
    inherit dns rules;
  };

  snapshot = lib.optionalAttrs (readers != [ ]) {
    host = (lib.head readers).homelab.deploy.host;
    file = (lib.head readers).homelab.mcp.router.exportFile;
  };
}
