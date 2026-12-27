self: service:
{ lib, pkgs, ... }:

# A lost machine: `service` is backed up from `before`, which then crashes for good, and is restored onto `after`, a
# fresh install of the same host, with the steps of modules/services/backup/README.md. The host was in use for a while,
# so it gave its users other ids than the fresh one does. restore-<service>.py fills the service, restores it and reads
# it back, restore.py is the order of it all. The backup job itself is in backup.nix.
let
  password = "test-backup-password";
  # bcrypt at the lowest cost, checked on every request and slow without KVM.
  htpasswd = pkgs.runCommand "htpasswd" { nativeBuildInputs = [ pkgs.apacheHttpd ]; } ''
    htpasswd -nbB -C 4 machine ${password} > $out
  '';

  # What a host's secrets.yaml would hold, encrypted at build time to a key made then (web-secrets.sh). As on a real
  # host they outlive it: `after` has the same ones.
  mkSecrets = values: pkgs.runCommand "restore-test-secrets"
    {
      nativeBuildInputs = [ pkgs.age pkgs.sops pkgs.openssl pkgs.jq ];
      secrets = builtins.toJSON values;
    }
    ''
      mkdir -p "$out"
      openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 -subj /CN=auth.test \
        -addext subjectAltName=DNS:auth.test -addext basicConstraints=critical,CA:FALSE \
        -addext keyUsage=critical,digitalSignature -addext extendedKeyUsage=serverAuth -keyout key.pem -out "$out/kanidm.pem"
      plain=$(jq --rawfile key key.pem '.["kanidm-tls-key"] = $key' <<< "$secrets")
      ${builtins.readFile ./web-secrets.sh}
    '';
  secrets = mkSecrets {
    kanidm-idm-admin-password = "restore-test-idm-admin-password";
    paperless-mcp-token = builtins.hashString "sha1" "restore-test-mcp";
  };

  services = {
    paperless = {
      imports = [ ../modules/services/paperless ];
      homelab.paperless = {
        enable = true;
        url = "http://docs.test";
        trustedProxies = [ ];
        mcpTokenFile = "${secrets}/secrets.yaml";
      };
      environment.systemPackages = [ pkgs.imagemagick ];
      virtualisation.memorySize = 3072;
    };

    kanidm = {
      imports = [ ../modules/services/sso/server.nix ];
      homelab.sso.server = {
        enable = true;
        domain = "auth.test";
        gateways = [ ];
        certificate = "${secrets}/kanidm.pem";
        secretsFile = "${secrets}/secrets.yaml";
        people.alice = {
          displayName = "Alice";
          groups = [ "web_users" ];
        };
      };
      homelab.publish.proxies = [ ];
      environment.systemPackages = [
        (pkgs.writers.writePython3Bin "sso-browser"
          { libraries = [ pkgs.python3Packages.requests ]; flakeIgnore = [ "E501" ]; }
          (builtins.readFile ./sso-browser.py))
      ];
      environment.variables.REQUESTS_CA_BUNDLE = "${secrets}/kanidm.pem";
      networking.hosts."127.0.0.1" = [ "auth.test" ];
    };

    balance = {
      imports = [ ../modules/services/balance ];
      homelab.balance = {
        enable = true;
        url = "https://balance.test";
        trustedProxies = [ "127.0.0.1" ];
      };
      services.balance = {
        # As on the real host.
        demo.enable = true;
        # The test network has no internet, the worker would ask for exchange rates.
        rates.enable = false;
      };
      systemd.services.balance-api.serviceConfig.TimeoutStartSec = lib.mkForce "15min";
      networking.hosts."127.0.0.1" = [ "balance.test" ];
      # As modules/virtual.nix.
      networking.nftables.enable = true;
      virtualisation.memorySize = 2048;
    };
  };

  sops = {
    sops = {
      defaultSopsFile = "${secrets}/secrets.yaml";
      # sops-nix refuses a key in the store, it's copied out before the secrets are set up.
      age.keyFile = "/run/restore-test-age-key";
      # The file is built, not in the source, so it can't be read at evaluation.
      validateSopsFiles = false;
    };
    system.activationScripts = {
      restoreTestAgeKey = lib.stringAfter [ "specialfs" ] "install -m 600 ${secrets}/key.txt /run/restore-test-age-key";
      setupSecrets.deps = [ "restoreTestAgeKey" ];
    };
  };

  host = {
    imports = [
      self.inputs.sops-nix.nixosModules.sops
      # Only the address from modules/networking/labs.nix, whose routes are for incus, not the test network.
      ({ config, ... }: {
        options.homelab.labs.address = lib.mkOption { type = lib.types.str; };
        config.homelab.labs.address = config.networking.primaryIPAddress;
      })
      services.${service}
    ]
    # Balance has no secret in this test.
    ++ lib.optional (service != "balance") sops;

    homelab.backup = {
      enable = true;
      repository = "rest:http://backup:8000/machine/";
      # sops on the hosts.
      passwordFile = "${pkgs.writeText "backup-password" password}";
      environmentFile = "${pkgs.writeText "backup-environment" ''
        RESTIC_REST_USERNAME=machine
        RESTIC_REST_PASSWORD=${password}
      ''}";
    };

    # Without KVM, initdb outlasts its timeout.
    systemd.services.postgresql = lib.mkIf (service != "kanidm") { serviceConfig.TimeoutStartSec = "15min"; };
    virtualisation.cores = 2;
  };
in
{
  name = "restore-${service}";

  # modules/services/balance takes Balance's module from the nix-packages input.
  node.specialArgs.inputs = self.inputs;

  nodes = {
    backup = {
      services.restic.server = {
        enable = true;
        htpasswd-file = "${htpasswd}";
        privateRepos = true;
      };
      networking.firewall.allowedTCPPorts = [ 8000 ];
    };

    before = {
      imports = [ host ];
      # Takes the ids that the service's own user gets on `after`.
      users.users.a-former-service = {
        isSystemUser = true;
        group = "a-former-service";
      };
      users.groups.a-former-service = { };
      # Nightly on the hosts. Only here: on `after`, one of its own would be the newest.
      services.kanidm = lib.mkIf (service == "kanidm") { server.settings.online_backup.schedule = "* * * * *"; };
    };

    after = host;
  };

  # The script reads this value, the rest is in the files.
  testScript = ''
    FONT = "${pkgs.dejavu_fonts}/share/fonts/truetype/DejaVuSans.ttf"
  '' + builtins.readFile (./. + "/restore-${service}.py") + builtins.readFile ./restore.py;
}
