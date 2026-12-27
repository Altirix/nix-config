{ config, lib, pkgs, ... }:

# Firmware as a section of the file share (modules/services/files): every vendor file once, under its checksum, for
# agents to fetch with a read key, and our own firmware made from recorded differences (README.md). No code from a
# repository runs here. Each job is a user of its own that sees only the folders it works in.
let
  cfg = config.homelab.firmware;
  inherit (config.homelab) files;
  inherit (lib) mkOption types;

  section = "${files.directory}/${name}";
  name = "firmware";
  storeGroup = "firmware-store";
  # Their numbers are on the files, which outlive this VM.
  userIds = { firmware-ingest = 961; firmware-publish = 962; firmware-fetch = 963; };

  copies = "/var/lib/firmware-fetch/copies";
  textfileDir = config.homelab.monitoring.metrics.textfileDir or null;
  metric = lib.getExe (pkgs.writeShellApplication {
    name = "firmware-metrics";
    runtimeInputs = [ pkgs.coreutils ];
    text = builtins.readFile ./scripts/metrics.sh;
  });
  fetch = pkgs.writeShellApplication {
    name = "firmware-fetch";
    runtimeInputs = [ pkgs.git pkgs.coreutils pkgs.gnutar ];
    text = builtins.readFile ./scripts/fetch.sh;
  };
  key = pkgs.writeShellApplication {
    name = "firmware-key";
    runtimeInputs = [ pkgs.coreutils pkgs.openssl config.systemd.package ];
    text = builtins.readFile ./scripts/key.sh;
  };
  python = script: "${lib.getExe pkgs.python3} -B ${./scripts}/${script}";

  # With rar. Its faster assembler is unfree too, and not worth a second exception.
  sevenZip = pkgs._7zz.override { enableUnfree = true; useUasm = false; };

  sandbox = {
    Type = "oneshot";
    CapabilityBoundingSet = "";
    LockPersonality = true;
    NoNewPrivileges = true;
    PrivateDevices = true;
    PrivateTmp = true;
    ProtectClock = true;
    ProtectControlGroups = true;
    ProtectHome = true;
    ProtectHostname = true;
    ProtectKernelLogs = true;
    ProtectKernelModules = true;
    ProtectKernelTunables = true;
    ProtectProc = "invisible";
    ProtectSystem = "strict";
    RestrictNamespaces = true;
    RestrictRealtime = true;
    SystemCallArchitectures = "native";
    SystemCallFilter = [ "@system-service" "~@privileged" "~@resources" ];
  };

  # A job on the files: no network, and of the whole share only the folders it gets.
  job = { description, exec, folders ? [ ], readOnly ? [ ], memory, time, service ? { } }: {
    inherit description;
    requires = [ "files-dirs.service" ];
    after = [ "files-dirs.service" ];
    unitConfig.RequiresMountsFor = [ files.directory ];
    path = [ sevenZip ];
    serviceConfig = sandbox // {
      ExecStart = exec;
      Group = storeGroup;
      UMask = "0027";
      PrivateNetwork = true;
      IPAddressDeny = "any";
      RestrictAddressFamilies = "none";
      TemporaryFileSystem = "${files.directory}:ro";
      BindPaths = folders;
      BindReadOnlyPaths = readOnly;
      # 7z reads files from strangers.
      InaccessiblePaths = [ "-/var/lib/firmware-key" "-/var/lib/firmware-config" "-/run/secrets" ];
      MemoryMax = memory;
      TimeoutStartSec = time;
      Nice = 10;
      IOSchedulingClass = "idle";
    } // service;
  };
in
{
  imports = [ ../files ];

  options.homelab.firmware = {
    enable = lib.mkEnableOption "the firmware section of the file share";

    id = mkOption {
      type = types.int;
      default = 970;
      description = "The section's `id` (homelab.files.sections).";
    };
    size = mkOption {
      type = types.ints.positive;
      default = 100;
      description = "The most that the section holds, in GiB.";
    };
    port = mkOption {
      type = types.port;
      default = 5002;
      description = "Port that gives out the index and the files by checksum, to whoever has a read key.";
    };
    gitUrl = mkOption {
      type = types.str;
      default = "https://github.com";
      description = "Where `<owner>/<name>.git` is fetched from, with the token.";
    };
    settle = mkOption {
      type = types.ints.unsigned;
      default = 120;
      description = "Seconds that a file in the inbox must not have changed before it is taken.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [{
      assertion = files.enable;
      message = "homelab.firmware is a section of homelab.files, which is off.";
    }];

    homelab.files.sections.${name} = {
      inherit (cfg) id size;
      folders = {
        inbox.smb = "write";
        released = { smb = "read"; owner = "firmware-publish"; };
        store = { smb = "none"; owner = "firmware-ingest"; group = storeGroup; };
      };
    };

    # 7z's code for rar, which many vendor packages are.
    homelab.unfree.allow = [ "7zz" ];

    users.users = lib.mapAttrs
      (user: uid: {
        inherit uid;
        isSystemUser = true;
        group = if user == "firmware-fetch" then user else storeGroup;
      })
      userIds // {
      nginx.extraGroups = [ storeGroup ];
    };
    users.groups = {
      ${storeGroup}.gid = 961;
      firmware-fetch = { gid = 963; members = [ "firmware-publish" ]; };
      # Takes files out of the inbox.
      ${name}.members = [ "firmware-ingest" ];
    };

    environment.systemPackages = [ key ];
    # What is put there by hand: the token and the list of repositories (README.md, Set up), and what `firmware-key` makes.
    systemd.tmpfiles.rules = [
      "d /var/lib/firmware-config 0700 root root -"
      "d /var/lib/firmware-key 0750 root nginx -"
    ];

    systemd.services = {
      firmware-ingest = job
        {
          description = "New firmware from the inbox to the store";
          exec = "${python "ingest.py"} ${section}/inbox ${section}/store";
          folders = [ "${section}/inbox" "${section}/store" ];
          memory = "1G";
          # The first fill is over a thousand packages.
          time = "6h";
          service = {
            User = "firmware-ingest";
            # The store's folders are for firmware-publish too.
            UMask = "0007";
          };
        } // {
        startAt = "*:0/5";
        environment.SETTLE = toString cfg.settle;
      };

      firmware-fetch = {
        description = "Release files from the firmware repositories";
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        unitConfig.ConditionPathExists = [ "/var/lib/firmware-config/token" "/var/lib/firmware-config/repositories" ];
        environment.GIT_TERMINAL_PROMPT = "0";
        serviceConfig = sandbox // {
          ExecStart = "${lib.getExe fetch} ${cfg.gitUrl}";
          LoadCredential = map (f: "${f}:/var/lib/firmware-config/${f}") [ "token" "repositories" ];
          User = "firmware-fetch";
          Group = "firmware-fetch";
          StateDirectory = "firmware-fetch";
          StateDirectoryMode = "0750";
          UMask = "0027";
          RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
          InaccessiblePaths = [ files.directory ];
          MemoryMax = "1G";
          TimeoutStartSec = "10min";
        };
      };

      # The timer starts this one, which starts a fetch first. A repository that can't be fetched keeps its last copy, so
      # the others are still published.
      firmware-publish = lib.recursiveUpdate
        (job {
          description = "Our firmware, made from vendor files and recorded differences";
          exec = "${python "publish.py"} ${copies} ${section}/store ${section}/released";
          folders = [ "${section}/store" "${section}/released" ];
          memory = "2G";
          time = "1h";
          service = {
            User = "firmware-publish";
            ExecStartPost = lib.optional (textfileDir != null) "+${metric} published ${textfileDir}/firmware-published.prom";
          };
        })
        {
          wants = [ "firmware-fetch.service" ];
          after = [ "files-dirs.service" "firmware-fetch.service" ];
          startAt = "*:2/15";
        };

      firmware-verify = job
        {
          description = "Checksums of the firmware store";
          exec = "${python "verify.py"} ${section}/store";
          readOnly = [ "${section}/store" ];
          memory = "512M";
          time = "12h";
          service.DynamicUser = true;
        } // {
        startAt = "Sun 04:00";
      };

      firmware-refused = lib.mkIf (textfileDir != null) {
        description = "Number of refused requests to the firmware address";
        startAt = "*:0/5";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${metric} refused ${textfileDir}/firmware-refused.prom";
        };
      };

      nginx = {
        requires = [ "files-dirs.service" ];
        after = [ "files-dirs.service" ];
        # Nothing of the share but the store.
        serviceConfig = {
          TemporaryFileSystem = "${files.directory}:ro";
          BindReadOnlyPaths = [ "${section}/store" ];
        };
      };
    };

    services.nginx = {
      enable = true;
      # Before the sites, which use the log format.
      commonHttpConfig = builtins.readFile ./config/http.conf;
      virtualHosts.firmware = {
        listen = [{ addr = "0.0.0.0"; inherit (cfg) port; }];
        locations = {
          "/".return = "404";
          "= /index.json".alias = "${section}/store/index.json";
          "~ \"^/sha256/([0-9a-f]{64})$\"" = {
            alias = "${section}/store/sha256/$1";
            extraConfig = "default_type application/octet-stream;";
          };
        };
        extraConfig = lib.concatMapStrings (a: "set_real_ip_from ${a};\n") files.trustedProxies
          + builtins.readFile ./config/site.conf;
      };
    };

    networking.firewall.extraInputRules = lib.optionalString (files.trustedProxies != [ ]) ''
      ip saddr { ${lib.concatStringsSep ", " files.trustedProxies} } tcp dport ${toString cfg.port} accept
    '';
  };
}
