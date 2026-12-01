{ config, lib, pkgs, ... }:

# An attic binary cache (README.md): atticd on loopback, a host's homelab.web site in front of it. Paths are
# chunked and deduplicated, ones nobody fetched within `retention` are collected.
let
  cfg = config.homelab.cache;
  keyFile = "/var/lib/atticd-token-key/env";

  tokenKey = pkgs.writeShellApplication {
    name = "atticd-token-key";
    runtimeInputs = [ pkgs.openssl pkgs.coreutils ];
    text = builtins.readFile ./scripts/atticd-token-key.sh;
  };
in
{
  options.homelab.cache = {
    enable = lib.mkEnableOption "an attic binary cache";
    # Where clients reach it, the site in front of it answers on this name.
    domain = lib.mkOption {
      type = lib.types.str;
      example = "cache.example.com";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 8080;
    };
    # How long a path stays after it was last pushed or fetched (humantime), what bounds the disk it takes.
    retention = lib.mkOption {
      type = lib.types.str;
      default = "2 weeks";
    };
  };

  config = lib.mkIf cfg.enable {
    services.atticd = {
      enable = true;
      environmentFile = keyFile;
      settings = {
        listen = "127.0.0.1:${toString cfg.port}";
        api-endpoint = "https://${cfg.domain}/";
        allowed-hosts = [ cfg.domain ];
        compression.type = "zstd";
        garbage-collection = {
          interval = "12 hours";
          default-retention-period = cfg.retention;
        };
      };
    };

    # The key tokens are signed with, made on the host the first time and kept there: lost, it only means issuing
    # new tokens.
    systemd.services.atticd-token-key = {
      description = "attic's token signing key";
      requiredBy = [ "atticd.service" ];
      before = [ "atticd.service" ];
      environment.KEY_FILE = keyFile;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = lib.getExe tokenKey;
        StateDirectory = "atticd-token-key";
        StateDirectoryMode = "0700";
        UMask = "0077";
      };
    };
  };
}
