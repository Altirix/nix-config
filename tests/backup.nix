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
      ];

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

  testScript = ''
    def psql(sql, db="part-db"):
        return machine.succeed(f"sudo -u postgres psql -At -d {db} -c {sql!r}").strip()

    # Part-DB's schema, as its migrations left it.
    TABLES = "SELECT string_agg(table_name, ' ' ORDER BY table_name) FROM information_schema.tables WHERE table_schema = 'public'"

    start_all()
    machine.wait_for_unit("phpfpm-part-db.service", timeout=900)
    machine.wait_for_unit("nginx.service")
    backup.wait_for_unit("restic-rest-server.socket")

    with subtest("Part-DB and a SQLite service hold data"):
        psql("CREATE TABLE backup_marker (note text); INSERT INTO backup_marker VALUES ('kept')")
        users = psql("SELECT name FROM users ORDER BY id")
        assert users, "Part-DB has no users"
        tables = psql(TABLES)
        machine.succeed(
            "mkdir -p ${demo}",
            "echo config > ${demo}/settings.txt",
            "sqlite3 ${demo}/demo.db 'PRAGMA journal_mode=WAL; CREATE TABLE t (v); INSERT INTO t VALUES (42)'",
        )

    with subtest("a backup dumps first and lands in the host's own repository"):
        machine.succeed("systemctl start restic-backups-offsite.service")
        machine.succeed("grep -q backup_marker /var/backup/postgresql/part-db.sql")
        machine.succeed("test \"$(sqlite3 /var/backup/sqlite${demo}/demo.db 'SELECT v FROM t')\" = 42")
        snapshots = machine.succeed("restic-offsite snapshots --json")
        assert "${demo}" in snapshots and "/var/backup/postgresql" in snapshots, snapshots
        # The live SQLite files are left out, only the copy goes.
        files = machine.succeed("restic-offsite ls latest").splitlines()
        assert "/var/backup/sqlite${demo}/demo.db" in files, files
        assert "${demo}/settings.txt" in files and "${demo}/demo.db" not in files, files
        backup.succeed("test -e /var/lib/restic/machine/config")

    with subtest("without the host's credentials the repository is refused"):
        machine.fail("RESTIC_PASSWORD=${password} ${lib.getExe pkgs.restic} -r rest:http://backup:8000/machine/ snapshots")

    with subtest("the weekly job forgets, prunes and checks"):
        machine.succeed("systemctl start restic-backups-offsite-maintenance.service")

    with subtest("the data is destroyed"):
        machine.succeed("systemctl stop phpfpm-part-db.service part-db-migrate.service")
        psql("DROP DATABASE \"part-db\"", db="postgres")
        machine.succeed("rm -rf ${demo} /var/backup")

    with subtest("restored as the README says, it's all back"):
        machine.succeed("restic-offsite restore latest --target /")
        machine.succeed("sudo -u postgres psql -v ON_ERROR_STOP=1 -d postgres -f /var/backup/postgresql/part-db.sql")
        machine.succeed("cp /var/backup/sqlite${demo}/demo.db ${demo}/demo.db")
        machine.succeed("systemctl start phpfpm-part-db.service")
        machine.wait_for_unit("phpfpm-part-db.service")
        assert psql("SELECT note FROM backup_marker") == "kept"
        assert psql("SELECT name FROM users ORDER BY id") == users
        machine.succeed("test \"$(sqlite3 ${demo}/demo.db 'SELECT v FROM t')\" = 42")
        machine.succeed("grep -q config ${demo}/settings.txt")
        # Part-DB starts on it (its migrations ran again) with every table back.
        machine.succeed("systemctl is-active part-db-migrate.service")
        assert psql(TABLES) == tables
  '';
}
