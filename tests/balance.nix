self:
{ lib, pkgs, ... }:

# modules/services/balance as hosts/virtual/balance runs it, behind modules/services/web as the edge runs its site:
# the web app and the API through the front door, a group made by the operator opened with its link, the live stream
# passed on as it comes, the public demo group open to a stranger, and the API limiting each client by its own address,
# two proxies away. Finance runs beside it, as on the real host, and neither gets at the other (modules/services/isolate).
let
  site = "balance.test";

  # What the host's sops files would hold, encrypted at build time to a key made then (web-secrets.sh).
  secrets = pkgs.runCommand "balance-test-secrets"
    {
      nativeBuildInputs = [ pkgs.age pkgs.sops ];
      plain = builtins.toJSON {
        balance-anthropic-api-key = "balance-test-scan-key";
        finance = "balance-test-finance-client-secret";
        finance-credentials-key = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
      };
    }
    (builtins.readFile ./web-secrets.sh);
in
{
  name = "balance";

  # modules/services/balance takes Balance's module from the nix-packages input.
  node.specialArgs.inputs = self.inputs;

  nodes = {
    edge = {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/services/monitoring
        ../modules/services/web
      ];
      # As on the real host: modules/packages.nix.
      _module.args.homelabPackages = self.inputs.nix-packages.packages.x86_64-linux;

      # As hosts/edge/ionos-de/services.nix has it. ACME can't reach Let's Encrypt here, nginx serves the placeholder
      # certificate it makes first.
      homelab.web = {
        enable = true;
        sites.balance = {
          domains = [ site ];
          https = true;
          from = [ "balance" ];
        };
      };
    };

    balance = { config, nodes, ... }: {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/services/balance
        ../modules/services/finance
        # Only the address from modules/networking/labs.nix, whose routes are for incus, not the test network.
        { options.homelab.labs.address = lib.mkOption { type = lib.types.str; }; }
      ];

      homelab.labs.address = config.networking.primaryIPAddress;
      homelab.balance = {
        enable = true;
        url = "https://${site}";
        trustedProxies = [ nodes.edge.networking.primaryIPAddress ];
      };

      homelab.balance.scan.enable = true;
      # Nobody signs in here: nix-packages' own test does, with a Kanidm.
      homelab.finance = {
        enable = true;
        url = "https://finance.test";
        trustedProxies = [ nodes.edge.networking.primaryIPAddress ];
        sso = {
          domain = "auth.test";
          secretsFile = "${secrets}/secrets.yaml";
        };
      };
      sops = {
        defaultSopsFile = "${secrets}/secrets.yaml";
        # sops-nix refuses a key in the store, it's copied out before the secrets are set up.
        age.keyFile = "/run/balance-test-age-key";
        # The file is built, not in the source, so it can't be read at evaluation.
        validateSopsFiles = false;
      };
      system.activationScripts = {
        balanceTestAgeKey = lib.stringAfter [ "specialfs" ] "install -m 600 ${secrets}/key.txt /run/balance-test-age-key";
        setupSecrets.deps = [ "balanceTestAgeKey" ];
      };
      # As modules/virtual.nix.
      networking.nftables.enable = true;
      environment.systemPackages = [
        pkgs.netcat
        (pkgs.writers.writePerlBin "take-port" { } ''
          use Socket;
          socket(my $s, PF_INET, SOCK_STREAM, 0) or die "socket: $!\n";
          setsockopt($s, SOL_SOCKET, SO_REUSEADDR, 1);
          bind($s, sockaddr_in($ARGV[0], INADDR_LOOPBACK)) or die "$!\n";
          print "taken\n";
        '')
      ];

      services.balance = {
        # As on the real host.
        demo.enable = true;
        # The test network has no internet, the worker would ask for exchange rates.
        rates.enable = false;
      };

      # Without KVM, initdb and the API's start outlast their timeouts.
      systemd.services.postgresql.serviceConfig.TimeoutStartSec = "15min";
      systemd.services.balance-api.serviceConfig.TimeoutStartSec = lib.mkForce "15min";
      systemd.services.finance-api.serviceConfig.TimeoutStartSec = lib.mkForce "15min";

      virtualisation.memorySize = 2048;
      virtualisation.cores = 2;
    };

    # Two people, each at an address of their own.
    ana = { nodes, ... }: {
      environment.systemPackages = [ pkgs.curl pkgs.jq ];
      networking.hosts.${nodes.edge.networking.primaryIPAddress} = [ site ];
    };
    ben = { nodes, ... }: {
      environment.systemPackages = [ pkgs.curl ];
      networking.hosts.${nodes.edge.networking.primaryIPAddress} = [ site ];
    };
  };

  # The script reads this value, the rest is in balance.py.
  testScript = ''
    site = "${site}"
  '' + builtins.readFile ./balance.py;
}
