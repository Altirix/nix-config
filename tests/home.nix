self:
{ lib, pkgs, ... }:

# modules/services/home and the sso gateway's landing as ionos-de runs them, reached from `client`: the start page has
# a tile for each https site but those turned off, a site's links in a group of its own, cards that read the collector, and is reached only through
# its site. Kanidm's list of apps sends the browser to the start page, its other pages pass through. `auth` stands in
# for Kanidm and for the collector's query port.
let
  names = [ "home.test" "auth.test" "app.test" "hidden.test" ];
in
{
  name = "home";

  nodes = {
    edge = { config, ... }: {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/services/monitoring
        ../modules/services/web
        ../modules/services/sso/gateway.nix
        ../modules/services/home
      ];
      # As on the real host: modules/packages.nix.
      _module.args.homelabPackages = self.inputs.nix-packages.packages.x86_64-linux;
      virtualisation.memorySize = 2048;

      homelab.sso.gateway = {
        enable = true;
        server = "auth";
      };

      homelab.home = {
        enable = true;
        domain = "home.test";
        metricsFrom = "auth";
        metricsUrl = "http://auth:9427";
        dashboardsUrl = "https://monitoring.test/";
        machines = [ "auth" ];
        tiles = {
          app.links = {
            Logs = "logs/";
            Elsewhere = "https://elsewhere.test/";
          };
          hidden.enable = false;
        };
      };

      # The dots ask the sites by name.
      networking.hosts."127.0.0.1" = [ "down.test" ];

      # sso needs https: ACME can't reach Let's Encrypt here, nginx serves the placeholder certificate it makes first.
      # As modules/edge.nix turns it on.
      homelab.web.enable = true;
      homelab.web.sites = {
        # No sign-in here, the web test covers it.
        home = {
          domains = [ "home.test" ];
          https = true;
          upstream = "http://127.0.0.1:${toString config.homelab.home.port}";
        };
        app = {
          domains = [ "app.test" ];
          https = true;
          root = "/var/empty";
        };
        # Its dot is red, nothing listens there.
        down = {
          domains = [ "down.test" ];
          https = true;
          upstream = "http://127.0.0.1:9";
        };
        hidden = {
          domains = [ "hidden.test" ];
          https = true;
          root = "/var/empty";
        };
        # Plain HTTP, no tile.
        plain = {
          domains = [ "plain.test" ];
          root = "/var/empty";
        };
      };
    };

    # Kanidm's pages, as plain text. Only the options the gateway reads.
    auth = { config, ... }: {
      imports = [
        ../modules/services/web/publish.nix
        {
          options.homelab = {
            labs.address = lib.mkOption { type = lib.types.str; };
            sso.server = lib.mkOption { type = lib.types.attrs; };
          };
        }
      ];
      homelab.labs.address = config.networking.primaryIPAddress;
      homelab.sso.server = {
        domain = "auth.test";
        gateways = [ "edge" ];
        secretsFile = "/dev/null";
      };
      homelab.publish.upstream.port = 8080;

      services.nginx = {
        enable = true;
        virtualHosts.kanidm = {
          listen = [{ addr = "0.0.0.0"; port = 8080; }];
          locations."/".return = "200 kanidm";
        };
        # One series for any query, one alert.
        virtualHosts.query = {
          listen = [{ addr = "0.0.0.0"; port = 9427; }];
          extraConfig = "default_type application/json;";
          locations."= /metrics/api/v1/query".return = "200 '${builtins.toJSON {
            status = "success";
            data = {
              resultType = "vector";
              result = [{ metric.name = "auth /"; value = [ 0 "42" ]; }];
            };
          }}'";
          locations."= /alertmanager/api/v2/alerts".return = "200 '${builtins.toJSON [
            { annotations.summary = "a unit failed"; startsAt = "2026-01-01T00:00:00Z"; }
          ]}'";
        };
      };
      networking.firewall.allowedTCPPorts = [ 8080 9427 ];
    };

    client = { nodes, ... }: {
      environment.systemPackages = [ pkgs.curl ];
      networking.hosts.${nodes.edge.networking.primaryIPAddress} = names;
    };
  };

  testScript = { nodes, ... }: ''
    import json
    from urllib.parse import urlencode

    port = ${toString nodes.edge.homelab.home.port}

    def get(url, *args):
        """Status, headers and body of one request from the client."""
        flags = " ".join(args)
        status = client.succeed(f"curl -ksS -D /tmp/headers -o /tmp/body -w '%{{http_code}}' {flags} '{url}'")
        return int(status), client.succeed("cat /tmp/headers").lower(), client.succeed("cat /tmp/body")

    start_all()
    auth.wait_for_open_port(8080)
    edge.wait_for_unit("nginx.service")
    edge.wait_for_unit("homepage-dashboard.service")
    edge.wait_for_open_port(port, "127.0.0.1")
    edge.wait_for_open_port(443)

    with subtest("home: the page loads through its site"):
        client.wait_until_succeeds("curl -ksSf -o /dev/null https://home.test/", timeout=120)
        status, _, body = get("https://home.test/")
        assert status == 200 and ">Home</title>" in body, (status, body[:500])

    with subtest("home: a tile for each https site, those turned off left out, links in a group of their own"):
        status, _, body = get("https://home.test/api/services")
        assert status == 200, (status, body)
        groups = {g["name"]: {s["name"]: s["href"] for s in g["services"]} for g in json.loads(body)}
        print(groups)
        assert groups["Apps"] == {"sso-auth": "https://auth.test/", "down": "https://down.test/"}, groups
        assert groups["app"] == {
            "app": "https://app.test/",
            "Logs": "https://app.test/logs/",
            "Elsewhere": "https://elsewhere.test/",
        }, groups
        assert list(groups) == ["Lab", "Apps", "Machines", "Storage", "app"], groups

    with subtest("home: a tile's dot tells up from down"):
        for name, answer in (("sso-auth", 200), ("down", 502)):
            query = urlencode({"groupName": "Apps", "serviceName": name})
            status, _, body = get(f"https://home.test/api/siteMonitor?{query}")
            assert status == 200 and json.loads(body)["status"] == answer, (name, status, body)

    with subtest("home: the cards read the collector"):
        def card(group, service, endpoint, **params):
            query = urlencode({"group": group, "service": service, "index": 0, "endpoint": endpoint, "query": json.dumps(params)})
            status, _, body = get(f"https://home.test/api/services/proxy?{query}")
            assert status == 200, (group, service, status, body)
            return json.loads(body)

        for group, service in (("Lab", "Right now"), ("Machines", "auth")):
            assert card(group, service, "query", query="up")["data"]["result"][0]["value"][1] == "42"
        for service in ("Fullest disks", "Oldest backups"):
            assert card("Storage", service, "")["data"]["result"][0]["metric"]["name"] == "auth /"
        assert card("Lab", "Alerts", "")[0]["annotations"]["summary"] == "a unit failed"

    with subtest("home: this host serves the icons"):
        for icon in ("grafana.svg", "mdi-chart-line.svg"):
            status, headers, body = get(f"https://home.test/icons/{icon}")
            assert status == 200 and "image/svg" in headers and "<svg" in body, (icon, status, headers)

    with subtest("home: Homepage answers only on loopback, and only for its site's name"):
        client.fail(f"curl -sS --max-time 5 http://${nodes.edge.networking.primaryIPAddress}:{port}/")
        # Homepage also takes its own loopback address as a name, only processes on the host reach it.
        status = edge.succeed(f"curl -sS -o /dev/null -w '%{{http_code}}' -H 'Host: other.test' http://127.0.0.1:{port}/")
        assert status != "200", status

    with subtest("landing: Kanidm's list of apps sends the browser home"):
        status, headers, _ = get("https://auth.test/ui/apps")
        assert status == 302 and "location: https://home.test/" in headers, (status, headers)
        # Kanidm's own links (htmx) are told where to go instead.
        status, headers, _ = get("https://auth.test/ui/apps", "-H 'HX-Request: true'")
        assert status == 204 and "hx-redirect: https://home.test/" in headers, (status, headers)

    with subtest("landing: Kanidm's other pages pass through"):
        for path in ("/ui/profile", "/ui/apps/x", "/ui/login"):
            status, _, body = get(f"https://auth.test{path}")
            assert status == 200 and body.strip() == "kanidm", (path, status, body)
            auth.succeed(f"grep -qF 'GET {path} ' /var/log/nginx/access.log")
        auth.fail("grep -qF 'GET /ui/apps ' /var/log/nginx/access.log")
  '';
}
