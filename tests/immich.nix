self:
{ lib, pkgs, ... }:

# modules/services/immich as its VM runs it, with Kanidm and the edge in front: it waits for the media mount, people
# sign in as the phone app does, a photo goes through the edge onto the mount, and the database comes back from the dump
# beside the photos as the README says. Not covered: faces and search, whose models come from the internet, and the
# share itself (a disk stands in for it, mounted late as the Incus agent does).
let
  names = [ "auth.test" "photos.test" ];

  # As in sso.nix: the hosts' secrets, Kanidm's own certificate and one for the edge's sites.
  secrets = pkgs.runCommand "immich-test-secrets"
    {
      nativeBuildInputs = [ pkgs.age pkgs.sops pkgs.openssl pkgs.jq ];
      secrets = builtins.toJSON {
        kanidm-idm-admin-password = "immich-test-idm-admin-password";
        immich = "immich-test-client-secret";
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

  sops = {
    imports = [ self.inputs.sops-nix.nixosModules.sops ];
    sops = {
      defaultSopsFile = "${secrets}/secrets.yaml";
      # sops-nix refuses a key in the store, it's copied out before the secrets are set up.
      age.keyFile = "/run/immich-test-age-key";
      # The file is built, not in the source, so it can't be read at evaluation.
      validateSopsFiles = false;
    };
    system.activationScripts = {
      immichTestAgeKey = lib.stringAfter [ "specialfs" ] "install -m 600 ${secrets}/key.txt /run/immich-test-age-key";
      setupSecrets.deps = [ "immichTestAgeKey" ];
    };
  };

  # Only the address from modules/networking/labs.nix, whose routes are for incus, not the test network.
  labs = { config, nodes, ... }: {
    options.homelab.labs.address = lib.mkOption { type = lib.types.str; };
    config = {
      homelab.labs.address = config.networking.primaryIPAddress;
      homelab.publish.proxies = [ nodes.edge.networking.primaryIPAddress ];
    };
  };

  browser = pkgs.writers.writePython3Bin "sso-browser"
    { libraries = [ pkgs.python3Packages.requests ]; flakeIgnore = [ "E501" ]; }
    (builtins.readFile ./sso-browser.py);

  photo = pkgs.runCommand "photo.jpg" { nativeBuildInputs = [ pkgs.imagemagick pkgs.exiftool ]; } ''
    magick -size 1200x800 gradient:navy-orange photo.jpg
    exiftool -DateTimeOriginal='2026:07:04 12:00:00' photo.jpg
    cp photo.jpg $out
  '';
  towns = pkgs.runCommand "some-towns.txt" { } "head -n 500 ${pkgs.immich.geodata}/cities500.txt > $out";
in
{
  name = "immich";

  nodes = {
    auth = {
      imports = [ sops labs ../modules/services/sso/server.nix ];
      homelab.sso.server = {
        enable = true;
        domain = "auth.test";
        gateways = [ "edge" ];
        certificate = "${secrets}/kanidm.pem";
        secretsFile = "${secrets}/secrets.yaml";
        # As the README has it for hosts/virtual/auth.
        apps.immich = {
          title = "Photos";
          url = "https://photos.test";
          redirectPath = "/auth/login";
          extraRedirects = [ "app.immich:///oauth-callback" ];
          groups = [ "immich_users" ];
          scopes = [ "openid" "email" "profile" ];
          claims.immich_role.immich_admins = "admin";
          shortUsername = true;
          secretsFile = "${secrets}/secrets.yaml";
        };
        people = {
          alice = {
            displayName = "Alice";
            groups = [ "immich_users" "immich_admins" ];
          };
          bob = {
            displayName = "Bob";
            groups = [ "immich_users" ];
          };
          # Has an account, but not for the photos.
          carol = {
            displayName = "Carol";
            groups = [ ];
          };
        };
      };
    };

    edge = { config, ... }: {
      imports = [
        # No site here signs people in at the edge, so it has no secrets.
        self.inputs.sops-nix.nixosModules.sops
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
        # The home test has the look.
        look = false;
      };
      homelab.web = {
        enable = true;
        sites.immich = {
          domains = [ "photos.test" ];
          https = true;
          from = [ "immich" ];
        };
      };
      services.nginx.virtualHosts = lib.genAttrs (lib.attrNames config.homelab.web.sites) (_: {
        enableACME = lib.mkForce false;
        sslCertificate = "${secrets}/edge.pem";
        sslCertificateKey = "${secrets}/edge-key.pem";
      });
    };

    immich = { nodes, ... }: {
      imports = [ sops labs ../modules/services/immich ];
      homelab.immich = {
        enable = true;
        url = "https://photos.test";
        media = "/srv/photos";
        sso = {
          issuer = "https://auth.test/oauth2/openid/immich";
          secretsFile = "${secrets}/secrets.yaml";
        };
      };
      services.immich = {
        machine-learning.enable = false;
        environment.NODE_EXTRA_CA_CERTS = "${secrets}/edge.pem";
      };
      networking.hosts.${nodes.edge.networking.primaryIPAddress} = names;

      # At its first start Immich imports the world's towns, and works on no photo before that: minutes without KVM.
      systemd.services.immich-server.serviceConfig.BindReadOnlyPaths =
        [ "${towns}:${pkgs.immich.geodata}/cities500.txt" ];

      # Without KVM, initdb outlasts its timeout.
      systemd.services.postgresql.serviceConfig.TimeoutStartSec = "15min";
      virtualisation = {
        emptyDiskImages = [ 1024 ];
        memorySize = 3072;
        cores = 2;
      };
    };

    client = { nodes, ... }: {
      environment.systemPackages = [ pkgs.curl browser ];
      environment.variables.REQUESTS_CA_BUNDLE = "${secrets}/edge.pem";
      networking.hosts.${nodes.edge.networking.primaryIPAddress} = names;
    };
  };

  # The script reads this value, the rest is in immich.py.
  testScript = ''
    photo = "${photo}"
  '' + builtins.readFile ./immich.py;
}
