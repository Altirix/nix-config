# This host's sites: static ones from the old box (copy /var/www/<site>/public over after install), and the lab's
# services it fronts (`from`). Each service's README has its secrets and router rules, every domain's A record points
# here before the first deploy (ACME).
{ config, lib, nodes, ... }:

let
  mcpWeb = nodes.mcp-web.config;
  # A playwright's noVNC view on mcp-web (modules/services/mcp/servers/playwright.nix).
  view = browser: "http://${mcpWeb.homelab.labs.address}:${toString mcpWeb.homelab.mcp.playwright.${browser}.viewPort}/";
in
{
  # auth.peacocks.me, and sign-in for the `sso` sites (modules/services/sso).
  homelab.sso.gateway = {
    enable = true;
    server = "auth";
  };

  # modules/services/cache, the site below.
  homelab.cache = {
    enable = true;
    domain = "cache.peacocks.me";
  };

  # Every 5 minutes, each audited MCP endpoint lists its tools (modules/services/web/README.md, Probe).
  homelab.web.probe.enable = true;

  # modules/services/ntfy, the site below: the monitoring VM's alerts, read on the phone.
  homelab.ntfy = {
    enable = true;
    domain = "ntfy.peacocks.me";
    users = {
      phone.alerts = "ro";
      alertmanager = {
        alerts = "wo";
        heartbeat = "wo";
      };
    };
    # Tells the phone when the monitoring VM's heartbeats stop.
    watchdog.enable = true;
  };

  # modules/services/status, the site below: every https site's up or down, for anyone.
  homelab.status = {
    enable = true;
    domain = "status.peacocks.me";
  };

  # modules/services/home, the site below: a tile for each https site. Signing in at auth.peacocks.me lands there.
  homelab.home = {
    enable = true;
    domain = "home.peacocks.me";
    tiles = {
      # Kanidm's own pages: the account, its passkeys and password.
      sso-auth = {
        title = "Account";
        description = "Kanidm: passkeys, password";
        url = "https://auth.peacocks.me/ui/profile";
      };
      balance = {
        title = "Balance";
        description = "Bill splitting";
      };
      browser.description = "The MCP playwrights' screens";
      chat.description = "Open WebUI";
      inventree.description = "Parts and stock";
      ntfy.description = "Phone alerts";
      paperless.description = "Documents";
      partdb.description = "Parts";
      status = {
        title = "Status";
        description = "Up or down, public";
      };
      monitoring.description = "Grafana";
      monitoring.links = {
        VictoriaLogs = "select/vmui/";
        VictoriaMetrics = "metrics/vmui/";
        vmalert = "metrics/vmalert/";
        Alertmanager = "alertmanager/";
      };
      # Bearer tokens only, nothing for a browser.
      mcp.enable = false;
      cache.enable = false;
    };
  };

  homelab.web.sites = {
    blog = {
      root = "/var/www/blog/public";
      # upstream = "http://10.100.0.20";   # once the blog runs in the lab
      # domains = [ "example.com" "www.example.com" ];
      # https = true;
      default = true;
    };
    # Only reachable through the tunnel.
    blog-staging = {
      root = "/var/www/blog-staging/public";
      address = "10.0.0.1";
    };

    # MCP servers and REA, a bearer token per client (modules/services/mcp/README.md). No wireguard forward to either.
    # Every call is audited.
    mcp = {
      domains = [ "mcp.peacocks.me" ];
      https = true;
      from = [ "mcp" "mcp-web" "rea" ];
      audit = true;
      # What each client's token reaches (modules/services/web/README.md, Profiles). No profile mixes tools that read
      # the web with tools that push to git: a page an agent reads must not steer a push.
      profiles = {
        web = [ "/fetch/mcp" "/searxng/mcp" "/playwright-chromium/mcp" "/playwright-firefox/mcp" ];
        hw = [ "/kicad/*" "/jlcpcb/mcp" "/fdfdb/mcp" ]
          ++ lib.optional nodes.mcp.config.homelab.mcp.servers.digikey.enable "/digikey/mcp";
        rea = [ "/rea/*" ];
        docs = [ "/nixos/mcp" "/context7/mcp" "/time/mcp" "/paperless/mcp" "/memory/*" ];
      };
      tokens = {
        cloud = [ "web" "hw" "rea" "docs" ];
        # A narrower client, boards and parts without the web. Its secret mcp-token-bench goes in first.
        # bench = [ "hw" "docs" ];
      };
    };

    # The playwrights' displays (modules/services/mcp/README.md, Solving a challenge), signed in through Kanidm: they
    # drive the browsers with no password of their own. Named here rather than published by mcp-web, whose
    # publications are the token-checked MCP site's.
    browser = {
      domains = [ "browser.peacocks.me" ];
      https = true;
      sso.title = "Browsers";
      # A page linking to both views (browser/index.html), behind the sign-in like the views.
      root = "${./browser}";
      locations = {
        "/chromium/" = view "chromium";
        "/firefox/" = view "firefox";
      };
    };

    # modules/services/switchboard: REA's portal, to add projects, upload samples and see sessions. Named here rather
    # than published by rea, whose publications are the token-checked MCP site's. The portal trusts the edge's
    # X-Forwarded-User, which the sign-in sets.
    switchboard =
      let rea = nodes.rea.config; in
      {
        domains = [ "switchboard.peacocks.me" ];
        https = true;
        # Projects, samples and drains: the owner only.
        sso = { title = "Switchboard"; groups = [ "switchboard_admins" ]; };
        upstream = "http://${rea.homelab.labs.address}:${toString rea.homelab.switchboard.gateway.portalPort}";
        maxBodySize = rea.homelab.publish.maxBodySize;
      };

    # modules/services/balance. No sign-in in front: it has no accounts, a group opens with its link, for people who
    # aren't in Kanidm too.
    balance = {
      domains = [ "balance.peacocks.me" ];
      https = true;
      from = [ "balance" ];
    };

    # modules/services/monitoring: Grafana, and the UIs of VictoriaLogs (/select/vmui/), VictoriaMetrics (/metrics/vmui/),
    # vmalert (/metrics/vmalert/) and Alertmanager (/alertmanager/).
    monitoring = {
      domains = [ "monitoring.peacocks.me" ];
      https = true;
      from = [ "monitoring" ];
      sso.title = "Monitoring";
    };

    # modules/services/inventree, next to Part-DB to compare.
    inventree = {
      domains = [ "inventree.peacocks.me" ];
      https = true;
      from = [ "inventree" ];
      sso.title = "InvenTree";
    };

    # modules/services/paperless
    paperless = {
      domains = [ "docs.peacocks.me" ];
      https = true;
      from = [ "paperless" ];
      sso.title = "Paperless";
    };

    # modules/services/open-webui. Signed in here, Open WebUI takes the user from the headers. Bifrost on the same VM
    # stays on labs, its clients bring keys.
    chat = {
      domains = [ "chat.peacocks.me" ];
      https = true;
      from = [ "llm" ];
      sso.title = "Chat";
    };

    # modules/services/partdb
    partdb = {
      domains = [ "parts.peacocks.me" ];
      https = true;
      from = [ "partdb" ];
      sso.title = "Part-DB";
    };

    # modules/services/cache. attic checks its own tokens, pulls from a public cache need none. Uploads are whole
    # NARs, no size limit.
    cache = {
      domains = [ config.homelab.cache.domain ];
      https = true;
      upstream = "http://127.0.0.1:${toString config.homelab.cache.port}";
      maxBodySize = "0";
    };

    # modules/services/ntfy. ntfy checks its own accounts. `/` as a location: unbuffered with long timeouts, so the
    # phone's open subscription passes straight through.
    # modules/services/status. No sign-in: the page is public and read-only.
    status = {
      domains = [ config.homelab.status.domain ];
      https = true;
      locations."/" = "http://127.0.0.1:${toString config.homelab.status.port}/";
    };

    # modules/services/home
    home = {
      domains = [ config.homelab.home.domain ];
      https = true;
      sso.title = "Home";
      upstream = "http://127.0.0.1:${toString config.homelab.home.port}";
    };

    ntfy = {
      domains = [ config.homelab.ntfy.domain ];
      https = true;
      locations."/" = "http://127.0.0.1:${toString config.homelab.ntfy.port}/";
    };
  };
}
