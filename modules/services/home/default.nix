{ config, lib, pkgs, nodes, ... }:

# A start page (README.md): Homepage on loopback with a tile for each https site of homelab.web on this host, and a
# homelab.web site in front of it. With `metricsFrom` it also shows how the lab is doing, read from the collector's
# query port (modules/services/monitoring), which needs no credentials and only reads.
let
  cfg = config.homelab.home;
  inherit (lib) mkOption types;
  lab = cfg.metricsFrom != null;
  web = import ../web/sites.nix { inherit config lib nodes; };
  cards = import ./cards.nix { inherit lib cfg nodes; };

  # Every https site of homelab.web on this host, at its first domain, but the start page's own.
  sites = lib.filterAttrs (_: s: s.https && s.domains != [ ] && !(lib.elem cfg.domain s.domains))
    (config.homelab.web.sites or { });

  tile = types.submodule ({ name, ... }: {
    options = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = "Show the tile.";
      };
      title = mkOption {
        type = types.str;
        default = name;
        description = "Name on the tile.";
      };
      url = mkOption {
        type = types.str;
        description = "Where the tile goes.";
      };
      description = mkOption {
        type = types.str;
        default = "";
        description = "A line under the title.";
      };
      icon = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "/icons/grafana.svg";
        description = ''
          `/icons/<name>` for one of config/icons.json, which this host serves, or a Homepage icon (`grafana.png`,
          `mdi-<name>`, a URL), which the browser fetches from a public CDN. null shows none.
        '';
      };
      group = mkOption {
        type = types.str;
        default = "Apps";
        description = "Heading the tile is under. A tile with `links` has its own.";
      };
      check = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "http://127.0.0.1:8080/";
        description = ''
          URL that Homepage asks for the tile's dot: green up to status 403, else red. null shows no dot. A site's
          tile asks the site, or the service behind it when a sign-in is in front.
        '';
      };
      links = mkOption {
        type = types.attrsOf (types.either types.str (types.submodule {
          options = {
            path = mkOption {
              type = types.str;
              description = "A path under the tile's `url`, or a whole URL.";
            };
            icon = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "As the tile's `icon`.";
            };
          };
        }));
        default = { };
        example = { "VictoriaLogs" = "select/vmui/"; };
        description = ''
          More pages of the same service: a name to a path under `url` or a whole URL, or to both a `path` and an
          `icon`. A tile with links gets a group of its own, the tile first.
        '';
      };
    };
  });

  shown = lib.filterAttrs (_: t: t.enable) cfg.tiles;
  # A Homepage service entry: { <title> = { href; ... }; }. The id lets config/custom.css put tiles two to a row on a phone.
  entry = t: href: {
    ${t.title} = {
      inherit href;
      id = "tile-${lib.toLower (lib.replaceStrings [ " " ] [ "-" ] t.title)}";
    } // lib.optionalAttrs (t.description != "") { inherit (t) description; }
    // lib.optionalAttrs (t.icon != null) { inherit (t) icon; }
    // lib.optionalAttrs (t.check != null) { siteMonitor = t.check; };
  };
  linkUrl = t: path: if lib.hasInfix "://" path then path else "${lib.removeSuffix "/" t.url}/${path}";
  linkEntry = t: title: l:
    let link = if lib.isString l then { path = l; icon = null; } else l; in
    entry { inherit title; inherit (link) icon; description = ""; check = null; } (linkUrl t link.path);
  byTitle = lib.sort (a: b: a.title < b.title) (lib.attrValues shown);
  plain = lib.groupBy (t: t.group) (lib.filter (t: t.links == { }) byTitle);
  grouped = lib.filter (t: t.links != { }) byTitle;
  # A heading for each group, then one for each tile with links.
  tileGroups =
    lib.mapAttrsToList (name: tiles: { inherit name; entries = map (t: entry t t.url) tiles; }) plain
    ++ map (t: { name = t.title; entries = [ (entry t t.url) ] ++ lib.mapAttrsToList (linkEntry t) t.links; }) grouped;
  apps = lib.partition (g: g.name == "Apps") tileGroups;

  row = columns: { style = "row"; inherit columns; };
  tiles = map (g: g // { layout = row 4; });
  # What needs a look first, then the apps, the lab in more detail, and the other tiles.
  groups =
    lib.optional lab { name = "Lab"; entries = cards.now; layout = row 2 // { header = false; }; }
    ++ tiles apps.right
    ++ lib.optional (lab && cfg.machines != [ ]) { name = "Machines"; entries = cards.machines; layout = row 3; }
    ++ lib.optional lab { name = "Storage"; entries = cards.storage; layout = row 3; }
    ++ tiles apps.wrong;

  # Homepage serves /icons from its own package, which nixpkgs fills with every dashboard icon or none. Only ours.
  icons = lib.mapAttrs (_: pkgs.fetchurl) (lib.importJSON ./config/icons.json);
  package = pkgs.runCommand "homepage-with-icons"
    {
      nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
      inherit (pkgs.homepage-dashboard) meta;
    } ''
    mkdir -p $out/bin $out/share
    cp -r ${pkgs.homepage-dashboard}/share/homepage $out/share/homepage
    chmod u+w $out/share/homepage/public
    mkdir $out/share/homepage/public/icons
    ${lib.concatStrings (lib.mapAttrsToList (name: src: "cp ${src} $out/share/homepage/public/icons/${name}\n") icons)}
    makeWrapper ${lib.getExe pkgs.nodejs} $out/bin/homepage --add-flags $out/share/homepage/server.js
  '';
in
{
  options.homelab.home = {
    enable = lib.mkEnableOption "a start page with Homepage";
    domain = mkOption {
      type = types.str;
      example = "home.example.com";
      description = "Name of the site in front of the start page.";
    };
    title = mkOption {
      type = types.str;
      default = "Home";
      description = "Title of the page.";
    };
    port = mkOption {
      type = types.port;
      default = 8082;
      description = "Port Homepage listens on, on loopback (127.0.0.1) only.";
    };
    look = lib.mkEnableOption "the lab's pixel look (modules/services/look) in place of Homepage's own";
    metricsFrom = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "monitoring";
      description = ''
        Name of the host that runs the collector (`homelab.monitoring.collector`), to show the lab's health, firing
        alerts, machines and storage. null shows only the tiles.
      '';
    };
    metricsUrl = mkOption {
      type = types.str;
      default = "http://${nodes.${cfg.metricsFrom}.config.homelab.labs.address}:${toString nodes.${cfg.metricsFrom}.config.homelab.monitoring.collector.queryPort}";
      defaultText = lib.literalMD "the query port of `metricsFrom`";
      description = "Base URL of the collector's query port, which Homepage reads.";
    };
    dashboardsUrl = mkOption {
      type = types.str;
      default = nodes.${cfg.metricsFrom}.config.homelab.monitoring.grafana.url;
      defaultText = lib.literalMD "the Grafana site of `metricsFrom`";
      description = "Where the cards lead: the Grafana site, with a trailing slash.";
    };
    machines = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Hosts that get a card with their CPU, memory, instances and uptime (`metricsFrom`).";
    };
    tiles = mkOption {
      type = types.attrsOf tile;
      default = { };
      description = ''
        The page's tiles. Each https site in `homelab.web.sites` but the page's own gets one, named as there, titled
        by its `sso.title`, going to `https://<first domain>/`, with a dot for whether it works. Set a tile's fields to change it, `enable = false`
        to hide it, or a new name to add one.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # On the site in front.
    homelab.look.sites = lib.mkIf cfg.look
      (lib.attrNames (lib.filterAttrs (_: s: lib.elem cfg.domain s.domains) config.homelab.web.sites));

    homelab.home.tiles = lib.mapAttrs
      (name: s: {
        title = lib.mkDefault (if s.sso != null && s.sso.title != null then s.sso.title else name);
        url = lib.mkDefault "https://${lib.head s.domains}/";
        # As a visitor. A site with a sign-in or an `allow` list answers this host even when what's behind it is down, so
        # there the service itself.
        check = lib.mkDefault (
          let to = web.sites.${name}; in
          if s.sso == null && s.allow == null then "https://${lib.head s.domains}/"
          else if to.upstream != null then "${lib.removeSuffix "/" to.upstream}/"
          else to.locations."/" or null
        );
      })
      sites;

    services.homepage-dashboard = {
      enable = true;
      inherit package;
      listenPort = cfg.port;
      allowedHosts = cfg.domain;
      settings = lib.importJSON ./config/settings.json // {
        inherit (cfg) title;
        layout = map (g: { ${g.name} = g.layout; }) groups;
      };
      # An @import only counts at the top.
      customCSS = lib.optionalString cfg.look "@import url(/look/homepage.css);\n" + builtins.readFile ./config/custom.css;
      customJS = lib.mkIf cfg.look (builtins.readFile ./config/look.js);
      services = map (g: { ${g.name} = g.entries; }) groups;
    };

    # Next.js listens on every address unless told otherwise. Only the site in front reaches it.
    systemd.services.homepage-dashboard.environment.HOSTNAME = "127.0.0.1";
  };
}
