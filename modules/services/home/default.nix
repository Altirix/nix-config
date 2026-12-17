{ config, lib, ... }:

# A start page (README.md): Homepage on loopback with a tile for each https site of homelab.web on this host, and a
# homelab.web site in front of it. Links only, no widgets: it asks no service for anything.
let
  cfg = config.homelab.home;
  inherit (lib) mkOption types;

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
        example = "grafana.png";
        description = "A Homepage icon: a dashboard-icons name, mdi-<name>, si-<name> or a URL. null shows none.";
      };
      links = mkOption {
        type = types.attrsOf types.str;
        default = { };
        example = { "VictoriaLogs" = "select/vmui/"; };
        description = ''
          More pages of the same service, a name to a path under `url` or a whole URL. A tile with links gets a group
          of its own, the tile first.
        '';
      };
    };
  });

  shown = lib.filterAttrs (_: t: t.enable) cfg.tiles;
  # A Homepage service entry: { <title> = { href; ... }; }.
  entry = t: href: {
    ${t.title} = { inherit href; } // lib.optionalAttrs (t.description != "") { inherit (t) description; }
      // lib.optionalAttrs (t.icon != null) { inherit (t) icon; };
  };
  linkUrl = t: path: if lib.hasInfix "://" path then path else "${lib.removeSuffix "/" t.url}/${path}";
  byTitle = lib.sort (a: b: a.title < b.title) (lib.attrValues shown);
  plain = lib.filter (t: t.links == { }) byTitle;
  grouped = lib.filter (t: t.links != { }) byTitle;
  group = t: {
    ${t.title} = [ (entry t t.url) ]
      ++ lib.mapAttrsToList (title: path: entry { inherit title; description = ""; icon = null; } (linkUrl t path)) t.links;
  };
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
    tiles = mkOption {
      type = types.attrsOf tile;
      default = { };
      description = ''
        The page's tiles. Each https site in `homelab.web.sites` but the page's own gets one, named as there, titled
        by its `sso.title` and going to `https://<first domain>/`. Set a tile's fields to change it, `enable = false`
        to hide it, or a new name to add one.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    homelab.home.tiles = lib.mapAttrs
      (name: s: {
        title = lib.mkDefault (if s.sso != null && s.sso.title != null then s.sso.title else name);
        url = lib.mkDefault "https://${lib.head s.domains}/";
      })
      sites;

    services.homepage-dashboard = {
      enable = true;
      listenPort = cfg.port;
      allowedHosts = cfg.domain;
      settings = lib.importJSON ./config/settings.json // { inherit (cfg) title; };
      services =
        lib.optional (plain != [ ]) { Sites = map (t: entry t t.url) plain; }
        ++ map group grouped;
    };

    # Next.js listens on every address unless told otherwise. Only the site in front reaches it.
    systemd.services.homepage-dashboard.environment.HOSTNAME = "127.0.0.1";
  };
}
