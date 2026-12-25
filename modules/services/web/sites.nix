# What the web modules share: the sites with what their `from` hosts publish filled in, and the names derived from
# them. Imported by default.nix, options.nix, oauth2-proxy.nix, agentgateway.nix and probe.nix.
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
      hosts = publishedBy s;
      upstreams = lib.filter (x: x.p.upstream != null) hosts;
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
        hosts // s.locations;
      upstream = if s.upstream != null then s.upstream else first upstreamUrl upstreams;
      # Whether `upstream` is what a `from` host publishes.
      published = s.upstream == null && upstreams != [ ];
      # The whole site's limits, `limits."/"`.
      siteLimits.timeout = lib.findFirst (v: v != null) "1h"
        ([ (s.limits."/".timeout or null) ] ++ lib.optional published (first (x: x.p.upstream.timeout) upstreams));
      upstreamCertificate =
        if s.upstreamCertificate != null then s.upstreamCertificate
        else first (x: x.p.upstream.certificate) upstreams;
      maxBodySize = lib.findFirst (v: v != null) null ([ s.maxBodySize ] ++ map (x: x.p.maxBodySize) hosts);
      mcp = s.mcp ++ lib.concatMap (x: lib.attrNames (lib.filterAttrs (_: l: l.mcp) x.p.locations)) hosts;
      # Every location's limits: the site's, else what its host publishes, else the defaults.
      limits = lib.mapAttrs
        (prefix: _:
          let
            pub = lib.foldl' (found: x: x.p.locations.${prefix} or found) { } hosts;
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
        hosts // s.mcpDeny;
      # Each profile with the locations that the `from` hosts put in it.
      mcpAuth = if s.mcpAuth == null then null else s.mcpAuth // {
        profiles = lib.mapAttrs (n: p: p // { paths = p.paths ++ lib.attrNames (lib.filterAttrs (_: profile: profile == n) publishedProfiles); })
          s.mcpAuth.profiles;
      };
      # Prefix -> the profile that its host put it in.
      publishedProfiles = lib.foldl'
        (all: x: all // lib.mapAttrs (_: l: l.profile) (lib.filterAttrs (_: l: l.profile or null != null) x.p.locations))
        { }
        hosts;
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
      (lib.attrNames (removeAttrs s.limits (prefixes ++ lib.attrNames s.locations
      ++ lib.optional (s.upstream != null || lib.any (x: x.p.upstream != null) published) "/")))
    ++ lib.optional (!s.locations ? "/" && lib.any (k: s.limits."/".${k} or null != null) [ "maxBodySize" "requestsPerMinute" ])
      "web: site ${name} has a limit for / other than timeout: a whole site has only that one (maxBodySize is the site's own option)";

  # A pattern of `mcpAuth.profiles` matches a prefix: the same string, or `*` for any characters.
  matches = pattern: prefix:
    builtins.match (lib.replaceStrings [ "\\*" ] [ ".*" ] (lib.escapeRegex pattern)) prefix != null;

  authSites = lib.filterAttrs (_: s: s.mcpAuth != null) sites;
  # A profile's own endpoint, all its MCP endpoints as one.
  combinedPrefix = profile: "/${profile}/mcp";
  # An empty one has no endpoint (authProblems names it).
  combinedProfiles = s: lib.filterAttrs (_: p: p.combined && p.paths != [ ]) s.mcpAuth.profiles;
  # A combined profile's members: its MCP endpoints.
  membersOf = s: p: lib.filter (prefix: lib.any (pattern: matches pattern prefix) p.paths) s.mcp;
  # The combined endpoints of a site, prefix -> limits: the longest timeout of the members, and the first rate.
  combinedLimits = s: lib.optionalAttrs (s.mcpAuth != null) (lib.mapAttrs'
    (profile: p:
      let members = membersOf s p; in
      lib.nameValuePair (combinedPrefix profile) {
        timeout = longest (map (prefix: s.limits.${prefix}.timeout) members);
        requestsPerMinute = lib.findFirst (v: v != null) null (map (prefix: s.limits.${prefix}.requestsPerMinute) members);
        maxBodySize = null;
      })
    (combinedProfiles s));

  # The OAuth scopes that a client asks for to open a prefix, as its metadata says: `scope`, and for a prefix of a profile
  # `<scope>:<profile>` too, which holds the token to the Switchboard scope of that name.
  scopesOf = s: prefix:
    let in' = lib.attrNames (lib.filterAttrs (n: p: prefix == combinedPrefix n || lib.any (pattern: matches pattern prefix) p.paths) s.mcpAuth.profiles); in
    [ s.mcpAuth.scope ] ++ map (n: "${s.mcpAuth.scope}:${n}") (lib.take 1 in');

  # What's wrong with a site's `mcpAuth`: an item that matches no location (a typo would quietly reach nothing), a
  # location put in a profile that the site does not have, a profile without locations, a combined profile with a
  # location that is not MCP, a combined endpoint that is also a location, a hub prefix that is no location, or a
  # profile that mixes the web with data.
  authProblems = name: s:
    let a = s.mcpAuth; in
    lib.optional (!s.audit || !s.https) "web: site ${name} has mcpAuth without audit and https"
    ++ lib.mapAttrsToList (prefix: profile: "web: site ${name}'s ${prefix} is published in the profile ${profile}, which the site does not have")
      (lib.filterAttrs (_: profile: !a.profiles ? ${profile}) s.publishedProfiles)
    ++ lib.mapAttrsToList (n: _: "web: site ${name}'s profile ${n} holds no location")
      (lib.filterAttrs (_: p: p.paths == [ ]) a.profiles)
    ++ lib.concatLists (lib.mapAttrsToList
      (n: p: map (pattern: "web: site ${name}'s profile ${n} has ${pattern}, which matches no location")
        (lib.filter (pattern: !lib.any (matches pattern) (lib.attrNames s.locations)) p.paths)
      ++ lib.optionals p.combined (map (prefix: "web: site ${name}'s combined profile ${n} holds ${prefix}, which is not MCP")
        (lib.filter (prefix: lib.any (pattern: matches pattern prefix) p.paths && !lib.elem prefix s.mcp)
          (lib.attrNames s.locations)))
      ++ lib.optional (p.combined && s.locations ? ${combinedPrefix n})
        "web: site ${name}'s combined profile ${n} is also the location ${combinedPrefix n}")
      a.profiles)
    ++ lib.optional (!s.locations ? ${a.hub.prefix}) "web: site ${name}'s mcpAuth.hub.prefix ${a.hub.prefix} is no location"
    ++ lib.mapAttrsToList (n: _: "web: site ${name}'s profile ${n} is both web and data")
      (lib.filterAttrs (_: p: p.web && p.data) a.profiles);
  # The name agentgateway knows the probe by (probe.nix), on its own loopback listener. Kanidm's subs are UUIDs, a
  # person's name is checked against it (agentgateway.nix) and scopes are scope:<name>, so no client takes it.
  probeClient = "mcp-probe";

  https = lib.any (s: s.https) (lib.attrValues sites);
  ssoSites = lib.filterAttrs (_: s: s.sso != null) sites;

  # A timeout as seconds ("2m" -> 120), to pick the longest.
  seconds = t:
    let m = builtins.match "([0-9]+)([smh])" t;
    in lib.toInt (lib.elemAt m 0) * { s = 1; m = 60; h = 3600; }.${lib.elemAt m 1};
  longest = ts: lib.foldl' (a: b: if seconds b > seconds a then b else a) (lib.head ts) ts;

  # agentgateway's routes. On audited sites each MCP endpoint is a route with one target. On mcpAuth sites, every
  # other location is a route too (plain HTTP, Switchboard's projects), and each combined profile a route with the
  # targets of its MCP endpoints. Targets are named after the prefix without /mcp (time, searxng), the
  # log's mcp.tool.target and the prefix of the tools of a combined endpoint.
  targetOf = prefix: lib.replaceStrings [ "/" ] [ "-" ] (lib.removePrefix "/" (lib.removeSuffix "/mcp" prefix));
  routeName = site: prefix: "${site}${lib.replaceStrings [ "/" ] [ "-" ] (lib.removeSuffix "/" prefix)}";
  gatewayRoutes = lib.concatLists (lib.mapAttrsToList
    (site: s:
      let
        endpoint = prefix: {
          name = targetOf prefix;
          url = s.locations.${prefix};
          deny = s.mcpDeny.${prefix} or [ ];
        };
        single = prefix: {
          name = routeName site prefix;
          inherit site prefix;
          mcp = lib.elem prefix s.mcp;
          domain = lib.head s.domains;
          targets = [ (endpoint prefix) ];
          inherit (s.limits.${prefix}) timeout requestsPerMinute;
          probe = lib.elem prefix s.mcp;
          hub = s.mcpAuth.hub or null;
        };
        combined = profile: p: {
          name = routeName site (combinedPrefix profile);
          inherit site;
          prefix = combinedPrefix profile;
          mcp = true;
          domain = lib.head s.domains;
          targets = map endpoint (membersOf s p);
          inherit (lib.getAttr (combinedPrefix profile) (combinedLimits s)) timeout requestsPerMinute;
          probe = false;
          inherit (s.mcpAuth) hub;
        };
      in
      lib.optionals s.audit (
        map single (if s.mcpAuth != null then lib.attrNames s.locations else s.mcp)
        ++ lib.optionals (s.mcpAuth != null) (lib.mapAttrsToList combined (combinedProfiles s))
      ))
    sites);
  gatewayPort = 15100;
  # The probe's own listener, on loopback, without the sign-in: nginx never sends anything there.
  probePort = 15101;

  # oauth2-proxy instances on loopback, one per sso site (its own client and sessions), a port each from 4180.
  proxies = lib.attrNames ssoSites;
  proxyAddress = name: "http://127.0.0.1:${toString (4180 + lib.lists.findFirstIndex (n: n == name) 0 proxies)}";
  proxyUnit = name: "oauth2-proxy-${name}";
  ssoClient = name: "${config.networking.hostName}-${name}";
  # sops' name for a site's client secret here, its key in `sso.secretsFile` is the client.
  ssoSecret = name: "sso-${name}-secret";
}
