{ config, lib, ... }:

# PostgreSQL metrics on every host that runs it: postgres_exporter on loopback, connected over the socket as its own
# role `postgres-exporter`. The role is in pg_monitor: it reads statistics and settings, never a table.
let
  cfg = config.homelab.monitoring;
  user = "postgres-exporter";
  on = cfg.shipTo != null && cfg.metrics.enable && config.services.postgresql.enable;
in
{
  config = lib.mkIf on {
    services.prometheus.exporters.postgres = {
      enable = true;
      listenAddress = "127.0.0.1";
      # Peer authentication: the exporter's system user has the role's name.
      dataSourceName = "user=${user} database=postgres host=/run/postgresql sslmode=disable";
    };

    services.postgresql.ensureUsers = [{ name = user; }];
    # After the roles exist. GRANT again is a no-op.
    systemd.services.postgresql-setup.script = lib.mkAfter ''
      psql -tAc 'GRANT pg_monitor TO "${user}"'
      psql -tAc 'GRANT CONNECT ON DATABASE postgres TO "${user}"'
    '';
    systemd.services.prometheus-postgres-exporter = {
      after = [ "postgresql-setup.service" ];
      wants = [ "postgresql-setup.service" ];
    };

    homelab.monitoring.metrics.scrape.postgres.port = config.services.prometheus.exporters.postgres.port;
  };
}
