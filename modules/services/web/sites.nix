# What the web modules share: the sites with what their `from` hosts publish filled in, and the names derived from
# them. Imported by default.nix, oauth2-proxy.nix and agentgateway.nix.
{ config, lib, nodes }:
let
  cfg = config.homelab.web;
in
rec {
  # A site's `from` hosts: their labs address and what they publish (hosts without the options have neither).
  publishedBy = s: map
    (host: {
      inherit host;
      address = nodes.${host}.config.homelab.labs.address or null;
      p = nodes.${host}.config.homelab.publish or { locations = { }; upstream = null; maxBodySize = null; };
    })
    s.from;

  # A site with what its `from` hosts publish filled in, at their labs address.
  resolve = s:
    let
      published = publishedBy s;
      upstreams = lib.filter (x: x.p.upstream != null) published;
      upstreamUrl = x:
        let u = x.p.upstream; in
        "${if u.https then "https" else "http"}://${x.address}${lib.optionalString (u.port != (if u.https then 443 else 80)) ":${toString u.port}"}";
      first = f: list: if list == [ ] then null else f (lib.head list);
    in
    s // rec {
      locations = lib.foldl'
        (all: x: all // lib.mapAttrs (_: l: "http://${x.address}:${toString l.port}${l.path}")
          x.p.locations)
        { }
        published // s.locations;
      upstream = if s.upstream != null then s.upstream else first upstreamUrl upstreams;
      upstreamCertificate =
        if s.upstreamCertificate != null then s.upstreamCertificate
        else first (x: x.p.upstream.certificate) upstreams;
      maxBodySize = lib.findFirst (v: v != null) null ([ s.maxBodySize ] ++ map (x: x.p.maxBodySize) published);
      mcp = s.mcp ++ lib.concatMap (x: lib.attrNames (lib.filterAttrs (_: l: l.mcp) x.p.locations)) published;
      # Every location's limits: the site's, else what its host publishes, else the defaults.
      limits = lib.mapAttrs
        (prefix: _:
          let
            pub = lib.foldl' (found: x: x.p.locations.${prefix} or found) { } published;
            pick = key: default: lib.findFirst (v: v != null) default [ (s.limits.${prefix}.${key} or null) (pub.${key} or null) ];
          in
          {
            timeout = pick "timeout" "1h";
            maxBodySize = pick "maxBodySize" null;
            requestsPerMinute = pick "requestsPerMinute" null;
          })
        locations;
      mcpDeny = lib.foldl'
        (all: x: all // lib.mapAttrs (_: l: l.deny)
          (lib.filterAttrs (_: l: l.mcp && l.deny != [ ]) x.p.locations))
        { }
        published // s.mcpDeny;
    };
  sites = lib.mapAttrs (_: resolve) cfg.sites;

  # What's wrong with a site's `from`: a host without a labs address or that publishes nothing, a prefix two of them
  # publish, more than one whole site, or body sizes they disagree on.
  fromProblems = name: s:
    let
      published = publishedBy s;
      prefixes = lib.concatMap (x: lib.attrNames x.p.locations) published;
    in
    map (x: "web: site ${name} takes from ${x.host}, which has no homelab.labs.address")
      (lib.filter (x: x.address == null) published)
    ++ map (x: "web: site ${name} takes from ${x.host}, which publishes nothing")
      (lib.filter (x: x.p.locations == { } && x.p.upstream == null) published)
    ++ map (pre: "web: site ${name}'s hosts all publish ${pre}")
      (lib.unique (lib.filter (pre: lib.count (q: q == pre) prefixes > 1) prefixes))
    ++ lib.optional (lib.length (lib.filter (x: x.p.upstream != null) published) > 1)
      "web: site ${name}'s hosts each publish a whole site"
    ++ lib.optional (lib.length (lib.unique (lib.filter (v: v != null) (map (x: x.p.maxBodySize) published))) > 1)
      "web: site ${name}'s hosts disagree on maxBodySize"
    ++ map (pre: "web: site ${name} has limits for ${pre}, which is none of its locations")
      (lib.attrNames (removeAttrs s.limits (prefixes ++ lib.attrNames s.locations)));

  tokenSites = lib.filterAttrs (_: s: s.tokens != null) sites;
  tokenSecret = name: client: "${name}-token-${client}";
  tokenClients = s: if lib.isList s.tokens then s.tokens else lib.attrNames s.tokens;
  # Sites whose clients reach only their `profiles`.
  scoped = s: lib.isAttrs s.tokens;

  # A `profiles` item matches a prefix: the same string, or `*` for any characters.
  matches = pattern: prefix:
    builtins.match (lib.replaceStrings [ "\\*" ] [ ".*" ] (lib.escapeRegex pattern)) prefix != null;
  # The clients of a tokens site that reach one of its locations: all of a list, else those with a profile that
  # matches it.
  reaching = s: prefix:
    if lib.isList s.tokens then s.tokens
    else
      lib.attrNames (lib.filterAttrs
        (_: names: lib.any (n: lib.any (pattern: matches pattern prefix) (s.profiles.${n} or [ ])) names)
        s.tokens);

  # What's wrong with a site's `tokens` and `profiles`: a client named like the probe, a profile no client may
  # have, or an item that matches no location (a typo would quietly reach nothing).
  tokenProblems = name: s:
    lib.optional (lib.elem probeClient (tokenClients s)) "web: site ${name} has a client named ${probeClient}, the probe's"
    ++ lib.optionals (scoped s) (
      map (n: "web: site ${name} gives a client the profile ${n}, which it does not define")
        (lib.unique (lib.filter (n: !(s.profiles ? ${n})) (lib.concatLists (lib.attrValues s.tokens))))
      ++ lib.concatLists (lib.mapAttrsToList
        (n: patterns: map (pattern: "web: site ${name}'s profile ${n} has ${pattern}, which matches no location")
          (lib.filter (pattern: !lib.any (matches pattern) (lib.attrNames s.locations)) patterns))
        s.profiles)
    );
  # The name agentgateway knows the probe by (probe.nix), from loopback. No token client may take it.
  probeClient = "mcp-probe";

  https = lib.any (s: s.https) (lib.attrValues sites);
  oauth = lib.any (s: s.oauth) (lib.attrValues sites);
  ssoSites = lib.filterAttrs (_: s: s.sso != null) sites;
  tokens = tokenSites != { };

  # agentgateway's routes: each audited site's MCP endpoints, one target each.
  # Targets are named after the prefix without /mcp (time, rea-default-cli), the log's mcp.tool.target.
  gatewayRoutes = lib.concatLists (lib.mapAttrsToList
    (site: s: map
      (prefix: {
        name = "${site}${lib.replaceStrings [ "/" ] [ "-" ] (lib.removeSuffix "/" prefix)}";
        target = lib.replaceStrings [ "/" ] [ "-" ] (lib.removePrefix "/" (lib.removeSuffix "/mcp" prefix));
        inherit site prefix;
        url = s.locations.${prefix};
        deny = s.mcpDeny.${prefix} or [ ];
        inherit (s.limits.${prefix}) timeout requestsPerMinute;
        # Who agentgateway lets through, by nginx's X-Web-User: null for anyone (sites without tokens).
        clients = if s.tokens == null then null else reaching s prefix ++ lib.optional cfg.probe.enable probeClient;
      })
      (lib.optionals s.audit s.mcp))
    sites);
  gatewayPort = 15100;

  # oauth2-proxy instances on loopback, one per sso site (its own client and sessions) and one checking the bearer
  # tokens of oauth sites, a port each from 4180.
  proxies = lib.attrNames ssoSites ++ lib.optional oauth "oauth";
  proxyAddress = name: "http://127.0.0.1:${toString (4180 + lib.lists.findFirstIndex (n: n == name) 0 proxies)}";
  proxyUnit = name: "oauth2-proxy-${name}";
  ssoClient = name: "${config.networking.hostName}-${name}";
  # sops' name for a site's client secret here, its key in `sso.secretsFile` is the client.
  ssoSecret = name: "sso-${name}-secret";
}
