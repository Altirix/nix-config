{ config, lib, pkgs, ... }:

# Off-host backups with restic (README.md): one repository per host, a nightly snapshot of what the service modules
# list in `paths`, and a weekly job that forgets old snapshots, prunes and checks the repository. Databases are dumped
# first (`postgresql`, `sqlite`, `before`), so a snapshot holds a consistent copy rather than files caught mid-write.
# Where it goes and with which credentials is the owner's call, off on every host until then.
let
  cfg = config.homelab.backup;
  inherit (lib) mkOption types;

  # Where the dumps land, root's and in the snapshot.
  sqliteDir = "/var/backup/sqlite";

  sqliteDump = pkgs.writeShellApplication {
    name = "backup-sqlite-dump";
    runtimeInputs = [ pkgs.sqlite pkgs.coreutils ];
    text = builtins.readFile ./scripts/sqlite-dump.sh;
  };

  # Both jobs share the repository and its credentials.
  repo = {
    inherit (cfg) repository passwordFile environmentFile;
    # Its first run makes it, an existing one is only opened.
    initialize = true;
  };
in
{
  options.homelab.backup = {
    enable = lib.mkEnableOption "nightly restic backups to an off-host repository";

    # A restic repository, e.g. rest:https://backup.example.com/<host>/, s3:<endpoint>/<bucket>/<host> or
    # sftp:backup@nas:/backups/<host>. One per host: a host can then read and delete only its own.
    repository = mkOption {
      type = types.str;
      example = "rest:https://backup.example.com/paperless/";
    };

    # A sops file with backup-password (the repository's key, lose it and the backups are unreadable) and, with
    # `credentials`, backup-environment.
    secretsFile = mkOption {
      type = types.nullOr types.path;
      default = null;
    };
    # The repository needs credentials of its own: backup-environment in `secretsFile`, KEY=value lines restic reads
    # from its environment (AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY, or RESTIC_REST_USERNAME and
    # RESTIC_REST_PASSWORD).
    credentials = lib.mkEnableOption "credentials for the repository from backup-environment";

    # From `secretsFile`, set directly only where sops isn't used (the test).
    passwordFile = mkOption {
      type = types.str;
      default = if cfg.secretsFile != null then config.sops.secrets.backup-password.path
        else throw "homelab.backup: secretsFile holds the repository's password (modules/services/backup/README.md)";
      defaultText = lib.literalExpression "config.sops.secrets.backup-password.path";
    };
    environmentFile = mkOption {
      type = types.nullOr types.str;
      default = if cfg.credentials then config.sops.secrets.backup-environment.path else null;
      defaultText = lib.literalExpression "config.sops.secrets.backup-environment.path, with credentials";
    };

    # What the service modules back up, real directories (a symlink, /var/lib/<name> of a DynamicUser service among
    # them, is kept as a link without what it points to).
    paths = mkOption {
      type = types.listOf types.str;
      default = [ ];
    };
    # restic exclude patterns, for what under `paths` is disposable or dumped instead.
    exclude = mkOption {
      type = types.listOf types.str;
      default = [ ];
    };

    # PostgreSQL databases dumped (pg_dump, services.postgresqlBackup) to /var/backup/postgresql before each backup.
    postgresql = mkOption {
      type = types.listOf types.str;
      default = [ ];
    };
    # SQLite databases copied with SQLite's backup API to /var/backup/sqlite/<their path> before each backup, the
    # live files left out.
    sqlite = mkOption {
      type = types.listOf types.str;
      default = [ ];
    };
    # Other oneshot units to run first, a dump of their own. If one fails, the backup doesn't run: a stale dump
    # would otherwise go out looking fresh.
    before = mkOption {
      type = types.listOf types.str;
      default = [ ];
    };

    # Every night, at a random moment in the window so the hosts don't all start at once.
    schedule = mkOption {
      type = types.str;
      default = "*-*-* 02:00:00";
    };
    randomizedDelay = mkOption {
      type = types.str;
      default = "2h";
    };

    # Snapshots kept by the weekly job, the rest forgotten and their data pruned.
    keep = {
      daily = mkOption {
        type = types.ints.unsigned;
        default = 7;
      };
      weekly = mkOption {
        type = types.ints.unsigned;
        default = 5;
      };
      monthly = mkOption {
        type = types.ints.unsigned;
        default = 12;
      };
    };

    # The weekly job, clear of the nightly window: the two can't hold the repository at once.
    maintenance = {
      # Off where the repository is append-only (README.md): this host may not delete, the owner prunes elsewhere.
      enable = mkOption {
        type = types.bool;
        default = true;
      };
      schedule = mkOption {
        type = types.str;
        default = "Sun *-*-* 06:00:00";
      };
      # How much of the stored data `restic check` reads back each week, beyond the metadata it always checks.
      # Every week a different part, so a remote that loses data shows within a few months.
      readDataSubset = mkOption {
        type = types.str;
        default = "5%";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    sops.secrets = lib.mkIf (cfg.secretsFile != null) {
      backup-password.sopsFile = cfg.secretsFile;
      backup-environment = lib.mkIf cfg.credentials { sopsFile = cfg.secretsFile; };
    };

    services.restic.backups = {
      offsite = repo // {
        paths = cfg.paths
          ++ lib.optional (cfg.postgresql != [ ]) config.services.postgresqlBackup.location
          ++ lib.optional (cfg.sqlite != [ ]) sqliteDir;
        exclude = cfg.exclude ++ lib.concatMap (db: [ db "${db}-wal" "${db}-shm" "${db}-journal" ]) cfg.sqlite;
        # One file system each, a bind or network mount under a path isn't followed.
        extraBackupArgs = [ "--one-file-system" ];
        timerConfig = {
          OnCalendar = cfg.schedule;
          RandomizedDelaySec = cfg.randomizedDelay;
          # A night missed while the host was off runs at its next boot.
          Persistent = true;
        };
      };

      # Nothing backed up here, only forget, prune and check.
      offsite-maintenance = lib.mkIf cfg.maintenance.enable (repo // {
        pruneOpts = [
          "--keep-daily ${toString cfg.keep.daily}"
          "--keep-weekly ${toString cfg.keep.weekly}"
          "--keep-monthly ${toString cfg.keep.monthly}"
        ];
        runCheck = true;
        checkOpts = [ "--read-data-subset=${cfg.maintenance.readDataSubset}" ];
        createWrapper = false;
        timerConfig = {
          OnCalendar = cfg.maintenance.schedule;
          RandomizedDelaySec = "1h";
          Persistent = true;
        };
      });
    };

    # Dumps run only when the backup does, they have no timer of their own. Plain SQL, which restic deduplicates
    # night to night and compresses itself.
    services.postgresqlBackup = lib.mkIf (cfg.postgresql != [ ]) {
      enable = true;
      databases = cfg.postgresql;
      startAt = [ ];
      compression = "none";
    };

    systemd.services = {
      restic-backups-offsite = rec {
        requires = cfg.before
          ++ map (db: "postgresqlBackup-${db}.service") cfg.postgresql
          ++ lib.optional (cfg.sqlite != [ ]) "backup-sqlite.service";
        after = requires;
      };

      backup-sqlite = lib.mkIf (cfg.sqlite != [ ]) {
        description = "Copies of SQLite databases for the backup";
        environment.DEST = sqliteDir;
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.escapeShellArgs ([ (lib.getExe sqliteDump) ] ++ cfg.sqlite);
          UMask = "0077";
        };
      };
    };
  };
}
