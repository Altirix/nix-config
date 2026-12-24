# This host's sites: static ones from the old box (copy /var/www/<site>/public over after install), and the lab's
# services it fronts (`from`). Each service's README has its secrets and router rules, every domain's A record points
# here before the first deploy (ACME).
{ config, lib, nodes, ... }:

let
  monitoring = nodes.monitoring.config;
  victorialogs = monitoring.homelab.mcp.servers.victorialogs;
  # A host's Switchboard portal (modules/services/switchboard), for an sso site.
  portal = host:
    let c = nodes.${host}.config; in
    {
      upstream = "http://${c.homelab.labs.address}:${toString c.homelab.switchboard.gateway.portalPort}";
      maxBodySize = c.homelab.publish.maxBodySize;
    };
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
      chat.description = "Open WebUI";
      code.description = "T3 Code, coding agents";
      finance.description = "Investments";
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
      from = [ "mcp-data" "mcp-web" "mcp-sandbox" ];
      # The logs' server on the monitoring VM. Named here rather than through `from`, which would bring Grafana, that
      # VM's own site, along.
      locations."/victorialogs/mcp" = "http://${monitoring.homelab.labs.address}:${toString victorialogs.port}${victorialogs.endpoint}";
      mcp = [ "/victorialogs/mcp" ];
      limits."/victorialogs/mcp" = { inherit (victorialogs) timeout requestsPerMinute; };
      audit = true;
      # What each client's token reaches (modules/services/web/README.md, Profiles). No profile mixes tools that read
      # the web with tools that push to git: a page an agent reads must not steer a push.
      profiles = {
        web = [ "/context7/mcp" "/fetch/mcp" "/searxng/mcp" "/playwright-chromium/mcp" "/playwright-firefox/mcp" ];
        hw = [ "/kicad/*" "/jlcpcb/mcp" "/fdfdb/mcp" ]
          ++ lib.optional nodes.mcp-data.config.homelab.mcp.servers.digikey.enable "/digikey/mcp";
        rea = [ "/rea/*" ];
        docs = [ "/nixos/mcp" "/time/mcp" "/paperless/mcp" "/memory/*" ];
        # Every log of the lab, other clients' tool calls with arguments and results among them.
        logs = [ "/victorialogs/mcp" ];
      };
      tokens = {
        cloud = [ "web" "hw" "rea" "docs" "logs" ];
        # A narrower client, boards and parts without the web. Its secret mcp-token-bench goes in first.
        # bench = [ "hw" "docs" ];
      };
    };

    # modules/services/switchboard: the portal, to add projects, upload samples, see sessions and open a browser's
    # display (modules/services/mcp/README.md, Solving a challenge). Named here rather
    # than published by rea, whose publications are the token-checked MCP site's. The portal trusts the edge's
    # X-Forwarded-User, which the sign-in sets.
    switchboard = portal "mcp-sandbox" // {
      domains = [ "switchboard.peacocks.me" ];
      https = true;
      # Projects, samples and drains: the owner only.
      sso = { title = "Switchboard"; groups = [ "switchboard_admins" ]; };
    };

    # modules/services/balance. No sign-in in front: it has no accounts, a group opens with its link, for people who
    # aren't in Kanidm too.
    balance = {
      domains = [ "balance.peacocks.me" ];
      https = true;
      from = [ "balance" ];
    };

    # modules/services/finance, on Balance's VM. The app asks for Kanidm sign-in itself.
    finance = {
      domains = [ "finance.peacocks.me" ];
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

    # modules/services/code: T3 Code on dev. Its own pairing as well, behind the sign-in.
    code = {
      domains = [ "code.peacocks.me" ];
      https = true;
      from = [ "dev" ];
      sso.title = "Code";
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
