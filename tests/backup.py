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
        f"mkdir -p {demo}",
        f"echo config > {demo}/settings.txt",
        f"sqlite3 {demo}/demo.db 'PRAGMA journal_mode=WAL; CREATE TABLE t (v); INSERT INTO t VALUES (42)'",
    )

with subtest("a backup dumps first and lands in the host's own repository"):
    machine.succeed("systemctl start restic-backups-offsite.service")
    machine.succeed("grep -q backup_marker /var/backup/postgresql/part-db.sql")
    machine.succeed(f"test \"$(sqlite3 /var/backup/sqlite{demo}/demo.db 'SELECT v FROM t')\" = 42")
    snapshots = machine.succeed("restic-offsite snapshots --json")
    assert f"{demo}" in snapshots and "/var/backup/postgresql" in snapshots, snapshots
    # The live SQLite files are left out, only the copy goes.
    files = machine.succeed("restic-offsite ls latest").splitlines()
    assert f"/var/backup/sqlite{demo}/demo.db" in files, files
    assert f"{demo}/settings.txt" in files and f"{demo}/demo.db" not in files, files
    backup.succeed("test -e /var/lib/restic/machine/config")
    # That backups are on, for BackupNever, and when it finished, for BackupStale.
    machine.succeed(
        "grep -qx 'homelab_backup_enabled 1' /var/lib/node-exporter-textfile/restic-enabled.prom",
        "grep -q '^restic_last_success_timestamp_seconds{restic_job=\"offsite\"} [0-9]' /var/lib/node-exporter-textfile/restic-offsite.prom"
    )

with subtest("without the host's credentials the repository is refused"):
    machine.fail(f"RESTIC_PASSWORD={password} {restic} -r rest:http://backup:8000/machine/ snapshots")

with subtest("the weekly job forgets, prunes and checks"):
    machine.succeed("systemctl start restic-backups-offsite-maintenance.service")
    machine.succeed("test -s /var/lib/node-exporter-textfile/restic-offsite-maintenance.prom")

with subtest("the data is destroyed"):
    machine.succeed("systemctl stop phpfpm-part-db.service part-db-migrate.service")
    psql("DROP DATABASE \"part-db\"", db="postgres")
    machine.succeed(f"rm -rf {demo} /var/backup")

with subtest("restored as the README says, it's all back"):
    machine.succeed("restic-offsite restore latest --target /")
    machine.succeed("sudo -u postgres psql -v ON_ERROR_STOP=1 -d postgres -f /var/backup/postgresql/part-db.sql")
    machine.succeed(f"cp /var/backup/sqlite{demo}/demo.db {demo}/demo.db")
    machine.succeed("systemctl start phpfpm-part-db.service")
    machine.wait_for_unit("phpfpm-part-db.service")
    assert psql("SELECT note FROM backup_marker") == "kept"
    assert psql("SELECT name FROM users ORDER BY id") == users
    machine.succeed(f"test \"$(sqlite3 {demo}/demo.db 'SELECT v FROM t')\" = 42")
    machine.succeed(f"grep -q config {demo}/settings.txt")
    # Part-DB starts on it (its migrations ran again) with every table back.
    machine.succeed("systemctl is-active part-db-migrate.service")
    assert psql(TABLES) == tables
