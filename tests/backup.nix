self:
{ lib, pkgs, ... }:

# homelab.backup with Part-DB as hosts/virtual/partdb runs it, to a rest-server on another node: a backup dumps the
# database and copies a SQLite one first, the data is destroyed, and the restore in modules/services/backup/README.md
# brings both back. The repository is private to the host's own user, as the README sets it up.
let
  password = "test-backup-password";
  # bcrypt at the lowest cost, checked on every request and slow without KVM.
  htpasswd = pkgs.runCommand "htpasswd" { nativeBuildInputs = [ pkgs.apacheHttpd ]; } ''
    htpasswd -nbB -C 4 machine ${password} > $out
  '';
  demo = "/var/lib/demo";
in
{
  name = "backup";

  nodes = {
    backup = {
      services.restic.server = {
        enable = true;
        htpasswd-file = "${htpasswd}";
        # Each user only reaches /<user>/, a host its own repository.
        privateRepos = true;
      };
      networking.firewall.allowedTCPPorts = [ 8000 ];
    };

    machine = {
      imports = [
        self.inputs.sops-nix.nixosModules.sops
        ../modules/services/partdb
        # For the record of each job's last success, nothing is sent (no shipTo).
        ../modules/services/monitoring
      ];
      systemd.tmpfiles.rules = [ "d /var/lib/node-exporter-textfile 0755 root root -" ];

      homelab.partdb = {
        enable = true;
        url = "http://machine/";
        trustedProxies = [ ];
      };

      homelab.backup = {
        enable = true;
        repository = "rest:http://backup:8000/machine/";
        # sops on the hosts.
        passwordFile = "${pkgs.writeText "backup-password" password}";
        environmentFile = "${pkgs.writeText "backup-environment" ''
          RESTIC_REST_USERNAME=machine
          RESTIC_REST_PASSWORD=${password}
        ''}";
        # A service's files and its SQLite database next to Part-DB's PostgreSQL one.
        paths = [ demo ];
        sqlite = [ "${demo}/demo.db" ];
      };

      # initdb alone outlasts the default start timeout without KVM.
      systemd.services.postgresql.serviceConfig.TimeoutStartSec = "15min";

      environment.systemPackages = [ pkgs.sqlite ];
      virtualisation.memorySize = 2048;
    };
  };

  # The script reads these values, the rest is in backup.py.
  testScript = ''
    demo = "${demo}"
    password = "${password}"
    restic = "${lib.getExe pkgs.restic}"
  '' + builtins.readFile ./backup.py;
}
