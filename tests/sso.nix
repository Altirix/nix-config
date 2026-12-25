self:
{ lib, pkgs, ... }:

# modules/services/sso as auth and ionos-de run it, Kanidm itself behind the edge: provisioning makes the people, the
# groups and a client for each site, app and MCP site, and `client` signs in on Kanidm's own pages (sso-browser.py).
# The people's passwords are set as theirs are, through a reset link. Not covered: passkeys, and the hub that takes
# the MCP token (the web test has a stand-in for it).
let
  names = [ "auth.test" "app.test" "tools.test" ];

  # What a host's secrets.yaml and secrets/sso.yaml would hold, encrypted at build time to a key made then
  # (web-secrets.sh). Also Kanidm's own certificate, made as the README says, and one for the edge's sites, in place of
  # Let's Encrypt's: oauth2-proxy checks it.
  secrets = pkgs.runCommand "sso-test-secrets"
    {
      nativeBuildInputs = [ pkgs.age pkgs.sops pkgs.openssl pkgs.jq ];
      secrets = builtins.toJSON {
        kanidm-idm-admin-password = "sso-test-idm-admin-password";
        oauth2-proxy-cookie-secret = builtins.hashString "sha256" "sso-test-cookie";
        edge-app = "sso-test-app-client-secret";
        own = "sso-test-own-client-secret";
      };
      sites = lib.concatMapStringsSep "," (n: "DNS:${n}") names;
    }
    ''
      mkdir -p "$out"
      certificate() {
        openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 -subj "/CN=$1" \
          -addext "subjectAltName=$2" -addext basicConstraints=critical,CA:FALSE \
          -addext keyUsage=critical,digitalSignature -addext extendedKeyUsage=serverAuth -keyout "$3" -out "$4"
      }
      certificate auth.test DNS:auth.test kanidm-key.pem "$out/kanidm.pem"
      certificate edge.test "$sites" "$out/edge-key.pem" "$out/edge.pem"
      plain=$(jq --rawfile key kanidm-key.pem '.["kanidm-tls-key"] = $key' <<< "$secrets")
      ${builtins.readFile ./web-secrets.sh}
    '';

  # Both hosts read their secrets as in web.nix.
  sops = {
    imports = [ self.inputs.sops-nix.nixosModules.sops ];
    sops = {
      defaultSopsFile = "${secrets}/secrets.yaml";
      # sops-nix refuses a key in the store, it's copied out before the secrets are set up.
      age.keyFile = "/run/sso-test-age-key";
      # The file is built, not in the source, so it can't be read at evaluation.
      validateSopsFiles = false;
    };
    system.activationScripts = {
      ssoTestAgeKey = lib.stringAfter [ "specialfs" ] "install -m 600 ${secrets}/key.txt /run/sso-test-age-key";
      setupSecrets.deps = [ "ssoTestAgeKey" ];
    };
  };

  browser = pkgs.writers.writePython3Bin "sso-browser"
    { libraries = [ pkgs.python3Packages.requests ]; flakeIgnore = [ "E501" ]; }
    (builtins.readFile ./sso-browser.py);
in
{
  name = "sso";

  nodes = {
    auth = { config, nodes, ... }: {
      imports = [
        sops
        ../modules/services/sso/server.nix
        # Only the address from modules/networking/labs.nix, whose routes are for incus, not the test network.
        { options.homelab.labs.address = lib.mkOption { type = lib.types.str; }; }
      ];
      homelab.labs.address = config.networking.primaryIPAddress;
      homelab.publish.proxies = [ nodes.edge.networking.primaryIPAddress ];

      homelab.sso.server = {
        enable = true;
        domain = "auth.test";
        gateways = [ "edge" ];
        certificate = "${secrets}/kanidm.pem";
        secretsFile = "${secrets}/secrets.yaml";
        # An app that signs people in itself.
        apps.own = {
          title = "Own";
          url = "https://own.test";
          redirectPath = "/callback";
          groups = [ "own_users" ];
          scopes = [ "openid" "groups" ];
          secretsFile = "${secrets}/secrets.yaml";
        };
        people = {
          alice = {
            displayName = "Alice";
            groups = [ "web_users" "own_users" "mcp_users" ];
          };
          # Has an account and may open nothing.
          bob = {
            displayName = "Bob";
            groups = [ ];
          };
        };
      };
    };

    edge = { config, ... }: {
      imports = [
        sops
        ../modules/services/monitoring
        ../modules/services/web
        ../modules/services/sso/gateway.nix
        ../modules/services/look
      ];
      # As on the real host: modules/packages.nix.
      _module.args.homelabPackages = self.inputs.nix-packages.packages.x86_64-linux;

      homelab.sso.gateway = {
        enable = true;
        server = "auth";
      };

      homelab.web = {
        enable = true;
        sites = {
          app = {
            domains = [ "app.test" ];
            https = true;
            sso = true;
            upstream = "http://127.0.0.1:8081";
          };
          # Only for the client that Kanidm makes from it, nothing answers behind it.
          tools = {
            domains = [ "tools.test" ];
            https = true;
            audit = true;
            locations = lib.genAttrs [ "/sb/" "/clock/" ] (_: "http://127.0.0.1:9/");
            mcpAuth = {
              hub.check = "http://127.0.0.1:9/_scope/check";
              profiles.clock = {
                paths = [ "/clock/" ];
                combined = false;
              };
            };
          };
        };
      };

      services.nginx = {
        virtualHosts = lib.genAttrs (lib.attrNames config.homelab.web.sites) (_: {
          enableACME = lib.mkForce false;
          sslCertificate = "${secrets}/edge.pem";
          sslCertificateKey = "${secrets}/edge-key.pem";
        });
        # The app: says which page it is and who the edge says is there.
        appendHttpConfig = ''
          server {
            listen 127.0.0.1:8081;
            location / { return 200 "$request_uri user=[$http_x_forwarded_user]"; }
          }
        '';
      };
      security.pki.certificateFiles = [ "${secrets}/edge.pem" ];
    };

    client = { nodes, ... }: {
      environment.systemPackages = [ pkgs.curl browser ];
      environment.variables.REQUESTS_CA_BUNDLE = "${secrets}/edge.pem";
      networking.hosts.${nodes.edge.networking.primaryIPAddress} = names;
    };
  };

  testScript = builtins.readFile ./sso.py;
}
