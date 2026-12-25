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

  # After each job succeeds: when it finished, for the BackupStale alert (services/monitoring).
  backupMetric = pkgs.writeShellApplication {
    name = "backup-metric";
    runtimeInputs = [ pkgs.coreutils ];
    text = builtins.readFile ./scripts/backup-metric.sh;
  };
  # Hosts without the monitoring module (tests) record nothing.
  textfileDir = config.homelab.monitoring.metrics.textfileDir or null;
  recordSuccess = job: lib.optional (textfileDir != null) "${lib.getExe backupMetric} ${job} ${textfileDir}";
  # A job turned off leaves its last record, which would be BackupStale for ever: removed at boot and switch.
  staleRecords = lib.optional (!cfg.enable) "offsite"
    ++ lib.optional (!(cfg.enable && cfg.maintenance.enable)) "offsite-maintenance";

  # That this host should have backups, for the BackupNever alert: a job that never succeeded has no record.
  enabledRecord = "${textfileDir}/restic-enabled.prom";
  enabledMetric = pkgs.writeText "restic-enabled.prom" ''
    # HELP homelab_backup_enabled This host has nightly offsite backups on.
    # TYPE homelab_backup_enabled gauge
    homelab_backup_enabled 1
  '';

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

    repository = mkOption {
      type = types.str;
      example = "rest:https://backup.example.com/paperless/";
      # One per host: a host can then read and delete only its own.
      description = ''
        The restic repository of this host, for example rest:https://backup.example.com/<host>/,
        s3:<endpoint>/<bucket>/<host> or sftp:backup@nas:/backups/<host>.
      '';
    };

    secretsFile = mkOption {
      type = types.nullOr types.path;
      default = null;
      description = ''
        A sops file with backup-password and, with `credentials`, backup-environment. backup-password is the
        repository's key. If you lose it, you cannot read the backups.
      '';
    };
    # The repository needs credentials of its own: backup-environment in `secretsFile`, KEY=value lines restic reads
    # from its environment (AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY, or RESTIC_REST_USERNAME and
    # RESTIC_REST_PASSWORD).
    credentials = lib.mkEnableOption "credentials for the repository from backup-environment";

    passwordFile = mkOption {
      type = types.str;
      default =
        if cfg.secretsFile != null then config.sops.secrets.backup-password.path
        else throw "homelab.backup: secretsFile holds the repository's password (modules/services/backup/README.md)";
      defaultText = lib.literalExpression "config.sops.secrets.backup-password.path";
      description = ''
        File with the repository's password. It comes from `secretsFile`. Set it directly only where sops is not
        used (the test).
      '';
    };
    environmentFile = mkOption {
      type = types.nullOr types.str;
      default = if cfg.credentials then config.sops.secrets.backup-environment.path else null;
      defaultText = lib.literalExpression "config.sops.secrets.backup-environment.path, with credentials";
      description = ''
        File with KEY=value lines that restic reads from its environment, for the repository's credentials. Null
        means no file.
      '';
    };

    paths = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = ''
        Directories to back up, set by the service modules. Use real directories. restic keeps a symlink as a
        link, without the data it points to. This includes /var/lib/<name> of a DynamicUser service.
      '';
    };
    exclude = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "restic exclude patterns, for data under `paths` that is disposable or dumped instead.";
    };

    postgresql = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = ''
        PostgreSQL databases to dump (pg_dump, services.postgresqlBackup) to /var/backup/postgresql before each
        backup.
      '';
    };
    sqlite = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = ''
        SQLite databases to copy with the SQLite backup API to /var/backup/sqlite/<their path> before each backup.
        The backup does not include the live files.
      '';
    };
    # A stale dump would otherwise go out looking fresh.
    before = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = ''
        Other oneshot units to run before the backup, for example a dump of their own. If one fails, the backup
        does not run.
      '';
    };

    schedule = mkOption {
      type = types.str;
      default = "*-*-* 02:00:00";
      description = "When the nightly backup starts (systemd OnCalendar), plus a random delay.";
    };
    randomizedDelay = mkOption {
      type = types.str;
      default = "2h";
      description = ''
        Largest random delay after `schedule` (systemd RandomizedDelaySec). It prevents all hosts from starting at
        the same time.
      '';
    };

    # Snapshots kept by the weekly job, the rest forgotten and their data pruned.
    keep = {
      daily = mkOption {
        type = types.ints.unsigned;
        default = 7;
        description = "Number of daily snapshots that the weekly job keeps.";
      };
      weekly = mkOption {
        type = types.ints.unsigned;
        default = 5;
        description = "Number of weekly snapshots that the weekly job keeps.";
      };
      monthly = mkOption {
        type = types.ints.unsigned;
        default = 12;
        description = "Number of monthly snapshots that the weekly job keeps.";
      };
    };

    # The weekly job, clear of the nightly window: the two can't hold the repository at once.
    maintenance = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Run the weekly job: forget old snapshots, prune their data and check the repository. Turn it off where
          the repository is append-only (README.md). Then this host may not delete, the owner prunes elsewhere.
        '';
      };
      schedule = mkOption {
        type = types.str;
        default = "Sun *-*-* 06:00:00";
        description = "When the weekly job starts (systemd OnCalendar). Keep it clear of the nightly window.";
      };
      # Every week a different part, so a remote that loses data shows within a few months.
      readDataSubset = mkOption {
        type = types.str;
        default = "5%";
        description = ''
          How much of the stored data `restic check` reads back each week. It always checks the metadata too.
        '';
      };
    };
  };

  config = lib.mkMerge [{
    systemd.tmpfiles.rules = lib.mkIf (textfileDir != null) (map (job: "r ${textfileDir}/restic-${job}.prom") staleRecords
      ++ [ (if cfg.enable then "L+ ${enabledRecord} - - - - ${enabledMetric}" else "r ${enabledRecord}") ]);
  }
    (lib.mkIf cfg.enable {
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
          serviceConfig.ExecStartPost = recordSuccess "offsite";
        };

        restic-backups-offsite-maintenance = lib.mkIf cfg.maintenance.enable {
          serviceConfig.ExecStartPost = recordSuccess "offsite-maintenance";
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
    })];
}
