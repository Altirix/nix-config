# This host's sites: static ones from the old box (copy /var/www/<site>/public over after install), and the lab's
# services it fronts (`from`). Each service's README has its secrets and router rules, every domain's A record points
# here before the first deploy (ACME).
{ config, nodes, ... }:

let
  monitoring = nodes.monitoring.config;
  files = nodes.files.config.homelab;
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

  # modules/services/vulnerabilities: the public data for the monitoring VM's weekly scan, on the site that VM reaches for
  # its alerts. The router masquerades what it sends into the tunnel, so the VM comes from the router's end of it.
  homelab.vulnerabilities.feeds = {
    enable = true;
    site = "ntfy";
    allow = config.homelab.wireguard.peers.router.allowedIPs;
  };

  # modules/services/status, the site below: every https site's up or down, for anyone.
  homelab.status = {
    enable = true;
    domain = "status.peacocks.me";
  };

  # modules/services/home, the site below: how the lab is doing and a tile for each https site. Signing in at
  # auth.peacocks.me lands there.
  homelab.home = {
    enable = true;
    domain = "home.peacocks.me";
    # The same pixel look as the sign-in page.
    look = true;
    # Read through the router rule that Grafana's site has already.
    metricsFrom = "monitoring";
    machines = [ "andromeda" "bode" "centaurus" ];
    tiles = {
      # Kanidm's own pages: the account, its passkeys and password.
      sso-auth = {
        title = "Account";
        description = "Passkeys, password";
        icon = "/icons/kanidm.svg";
        group = "Tools";
        url = "https://auth.peacocks.me/ui/profile";
      };
      balance = {
        title = "Balance";
        description = "Bill splitting";
        icon = "/icons/mdi-scale-balance.svg";
      };
      chat = { description = "Open WebUI"; icon = "/icons/open-webui.svg"; };
      code = { description = "Coding agents"; icon = "/icons/code.svg"; };
      files = { description = "All files"; icon = "/icons/mdi-folder-network.svg"; };
      share = { title = "Share"; description = "Public files"; icon = "/icons/mdi-folder-open.svg"; };
      finance = { title = "Finance"; description = "Investments"; icon = "/icons/mdi-chart-line.svg"; };
      inventree = { description = "Parts and stock"; icon = "/icons/inventree.svg"; };
      ntfy = { description = "Phone alerts"; icon = "/icons/ntfy.svg"; group = "Tools"; };
      paperless = { description = "Documents"; icon = "/icons/paperless-ngx.svg"; };
      partdb = { description = "Parts"; icon = "/icons/part-db.svg"; };
      switchboard = { description = "Agent projects"; icon = "/icons/mdi-transit-connection-variant.svg"; group = "Tools"; };
      vault = {
        title = "Vault";
        description = "Passwords";
        icon = "/icons/vaultwarden.svg";
      };
      status = {
        title = "Status";
        description = "Up or down, public";
        icon = "/icons/gatus.svg";
        group = "Tools";
      };
      monitoring = {
        description = "Grafana";
        icon = "/icons/grafana.svg";
        links = {
          VictoriaLogs = { path = "select/vmui/"; icon = "/icons/mdi-text-search.svg"; };
          VictoriaMetrics = { path = "metrics/vmui/"; icon = "/icons/victoriametrics.svg"; };
          vmalert = { path = "metrics/vmalert/"; icon = "/icons/mdi-bell-cog.svg"; };
          Alertmanager = { path = "alertmanager/"; icon = "/icons/alertmanager.svg"; };
        };
      };
      # Bearer tokens only, nothing for a browser.
      mcp.enable = false;
      firmware.enable = false;
      cache.enable = false;
    };
  };

  # modules/services/blog, the blog-staging site below: Altirix/web, a push there is on the site minutes later.
  homelab.blog = {
    enable = true;
    repository = "https://github.com/Altirix/web";
  };

  homelab.web.sites = {
    blog = {
      root = "/var/www/blog/public";
      # upstream = "http://10.100.0.20";   # once the blog runs in the lab
      # domains = [ "example.com" "www.example.com" ];
      # https = true;
      default = true;
    };
    # modules/services/blog, a dummy for now. Only reachable through the tunnel.
    blog-staging = {
      upstream = "http://127.0.0.1:${toString config.homelab.blog.port}";
      address = "10.0.0.1";
    };

    # MCP servers and Switchboard's projects (modules/services/mcp/README.md). No wireguard forward to any. Every call
    # is audited, and every request is decided by Switchboard's hub on mcp-sandbox: a client signs in with Kanidm (a
    # member of mcp_users gets the scope `sb`), or brings a scope key that the portal made. The portal's Scopes page
    # says which projects and profiles each user or key opens.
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
      mcpAuth = {
        # Kanidm's client `mcp` (homelab.sso.gateway), and the hub's check and prefix.
        hub.host = "mcp-sandbox";
        # The servers outside Switchboard, by what they reach (modules/services/web/README.md, Profiles). Each server
        # names its profile where it runs (hosts/virtual/mcp-data, mcp-web). The hub keeps a scope from mixing tools
        # that read the web with tools that reach private data or push to git: a page an agent reads must not steer
        # either. The browsers are Switchboard's `playwright` kind, marked `web` there.
        profiles = {
          web = {
            description = "Web search, pages, library and NixOS docs";
            web = true;
          };
          hw = {
            description = "Parts: JLCPCB, the footprint database, DigiKey";
            data = true;
          };
          docs = {
            description = "Time, Paperless, memory";
            data = true;
          };
          # Its own profile: a scope opens the lab's config only when it asks for it.
          lab = {
            description = "The router's config, read-only";
            data = true;
          };
          # Its own too: every log of the lab, other clients' tool calls with arguments and results among them. Its
          # server is a location of this site (above), so its profile is named here.
          logs = {
            description = "Every log of the lab, read-only";
            data = true;
            paths = [ "/victorialogs/mcp" ];
          };
        };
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
      # Every host's logs, and Grafana as an editor.
      sso = { title = "Monitoring"; groups = [ "monitoring_users" ]; };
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
      # A shell on dev, with the agents' accounts.
      sso = { title = "Code"; groups = [ "code_users" ]; };
    };

    # modules/services/files: every file, to read, upload and delete. The server behind it asks for no sign-in itself,
    # so never take `sso` away here.
    files = {
      domains = [ "files.peacocks.me" ];
      https = true;
      from = [ "files" ];
      sso = { title = "Files"; groups = [ "files_users" ]; };
    };

    # Its public folder, read only, for anyone. A server of its own that sees nothing else, on a domain of its own, so a
    # page in there has no session to use.
    share = {
      domains = [ "share.peacocks.me" ];
      https = true;
      upstream = "http://${files.labs.address}:${toString files.files.publicPort}";
    };

    # modules/services/firmware: files by checksum, for agents. The VM checks the read key itself and answers 401 or 404
    # to all else, the edge has neither the key nor a file. A name of its own, as a cloud environment adds a key by name.
    firmware = {
      domains = [ "firmware.peacocks.me" ];
      https = true;
      upstream = "http://${files.labs.address}:${toString files.firmware.port}";
    };

    # modules/services/vaultwarden. No Kanidm in front, the Bitwarden apps can't pass it: its own
    # accounts, by invitation only.
    vault = {
      domains = [ "vault.peacocks.me" ];
      https = true;
      from = [ "vault" ];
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
