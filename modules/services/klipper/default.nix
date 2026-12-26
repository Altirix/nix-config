{ config, inputs, lib, pkgs, ... }:

# Klipper behind Moonraker, Mainsail and Planar. Klipper runs as the moonraker user out of
# Moonraker's config dir, so the UI can edit printer.cfg and SAVE_CONFIG keeps working. Its metrics go to the
# collector, and a switch waits for a running print (README.md).
let
  cfg = config.homelab.klipper;
  monitoring = config.homelab.monitoring;
  inherit (lib) mkOption types;

  inherit (config.services.moonraker) stateDir user group;
  configDir = "${stateDir}/config";

  webcamAddress = "127.0.0.1:8080";

  planarPort = config.services.planar.port;
  # Every host serves the same page, and that page asks each printer's own Moonraker.
  planarOrigins = lib.concatMap (p: map (name: "http://${name}:${toString planarPort}") [ p.host "${p.host}.local" ])
    cfg.planar.printers;

  # Another printer.cfg has no place in klipper-config.
  calibrationSync = cfg.printer != null && cfg.calibrationRepo != null;

  # Moonraker's rules don't reach what nginx serves itself, so the same networks there.
  onlyTrusted = lib.concatMapStrings (net: "allow ${net};\n") cfg.trustedClients + "deny all;";
  originRegex = origin: lib.concatMapStringsSep ".*" lib.escapeRegex (lib.splitString "*" origin);

  notPrinting = pkgs.writeShellApplication {
    name = "klipper-not-printing";
    runtimeInputs = [ pkgs.coreutils pkgs.jq pkgs.socat ];
    runtimeEnv.KLIPPER_SOCKET = config.services.klipper.apiSocket;
    text = builtins.readFile ./scripts/not-printing.sh;
  };

  # Mainsail's macros and virtual_sdcard, printer.cfg includes it.
  mainsailCfg = builtins.toFile "mainsail.cfg"
    (builtins.replaceStrings [ "@gcodes@" ] [ "${stateDir}/gcodes" ] (builtins.readFile ./config/mainsail.cfg));
in
{
  imports = [
    ../backup
    inputs.klipper-config.nixosModules.default
    inputs.planar.nixosModules.default
  ];

  options.homelab.klipper = {
    enable = lib.mkEnableOption "Klipper, Moonraker and Mainsail";

    printer = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "v0";
      description = "The printer, a directory in printers/ of Altirix/klipper-config. Or set printerConfig.";
    };

    printerConfig = mkOption {
      type = types.nullOr types.path;
      default = null;
      description = ''
        The first printer.cfg, for a printer that is not in klipper-config. It seeds printer.cfg in the config directory on first start only. After that, the copy
        there is the live one.
      '';
    };

    calibrationRepo = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "git@github.com:me/klipper-config.git";
      description = ''
        Where a printer of klipper-config pushes each saved calibration, to its own calibration.cfg. The host makes the
        key for it (README.md, Calibration). Null: the calibration stays on the board.
      '';
    };

    trustedClients = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Networks that Moonraker lets in without an API key.";
    };

    planar = {
      enable = lib.mkEnableOption "Planar, a second web interface next to Mainsail";

      printers = mkOption {
        type = types.listOf (types.submodule {
          options = {
            host = mkOption {
              type = types.str;
              description = "The host's name, which is also its name in .local.";
            };
            name = mkOption {
              type = types.str;
              description = "The printer's name on the page.";
            };
          };
        });
        default = [ ];
        example = [{ host = "silt"; name = "Voron V0.2"; }];
        description = ''
          The printers on the page, this host's own too. Moonraker lets the page of each of them in. Empty: only this
          host's printer.
        '';
      };
    };

    webcam = {
      enable = lib.mkEnableOption "a USB webcam in Mainsail (ustreamer). It runs only while someone watches";

      device = mkOption {
        type = types.path;
        example = "/dev/v4l/by-id/usb-046d_HD_Pro_Webcam_C920-video-index0";
        description = "The camera's video device. Use its name in /dev/v4l/by-id, which stays the same.";
      };

      resolution = mkOption {
        type = types.strMatching "[0-9]+x[0-9]+";
        default = "1280x720";
        description = "Size of the picture. The camera must offer it as MJPEG.";
      };

      fps = mkOption {
        type = types.ints.positive;
        default = 15;
        description = "Frames each second.";
      };
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [{
    services.klipper = {
      enable = true;
      inherit user group configDir;
      # Else klipper-config's module sets it, with a Klipper that has the plugins.
      configFile = lib.mkIf (cfg.printer == null) cfg.printerConfig;
      mutableConfig = true;
      logFile = "${stateDir}/logs/klippy.log";
    };

    services.klipper-config = lib.mkIf (cfg.printer != null) {
      enable = true;
      inherit (cfg) printer;
      calibrationSync = lib.mkIf calibrationSync {
        enable = true;
        url = cfg.calibrationRepo;
      };
    };

    assertions = [{
      assertion = (cfg.printer == null) != (cfg.printerConfig == null);
      message = "Set one of homelab.klipper.printer and homelab.klipper.printerConfig.";
    }
      {
        assertion = cfg.calibrationRepo == null || cfg.printer != null;
        message = "homelab.klipper.calibrationRepo needs homelab.klipper.printer.";
      }];

    services.moonraker = {
      enable = true;
      # Reboot / restart buttons in the UI.
      allowSystemControl = true;
      settings = {
        authorization = {
          # The board itself too: the metrics exporter. nginx passes on who the browser is.
          trusted_clients = [ "127.0.0.1" ] ++ cfg.trustedClients;
          cors_domains = [ "*://${config.networking.hostName}" "*://${config.networking.hostName}.local" ]
            ++ lib.optionals cfg.planar.enable planarOrigins;
        };
        history = { };
        octoprint_compat = { };
      };
    };
    security.polkit.enable = true;

    services.mainsail = {
      enable = true;
      # Compressed once in the build, so the board spends nothing on it while it prints. Only gzip: browsers ask for
      # brotli over HTTPS alone. buildPackages, because these files fit every board, and the Tomato's installer would
      # else cross-compile Node.js to make them.
      package = pkgs.buildPackages.compressDrvWeb pkgs.buildPackages.mainsail {
        compressors.gz = "${lib.getExe pkgs.buildPackages.zopfli} --keep {}";
      };
      nginx = {
        extraConfig = "gzip_static on;";
        # These have a hash of their content in the name. Without this, a browser asks again for each one.
        locations."/assets/".extraConfig = ''
          add_header Cache-Control "public, max-age=31536000, immutable";
        '';
        # A page of our own that opens faster than Mainsail (README.md).
        locations."= /lite".return = "301 /lite/";
        locations."/lite/" = {
          alias = "${./lite}/";
          extraConfig = ''
            add_header Cache-Control "no-cache";
          '';
        };
      };
    };
    # Without the visitor's address, Moonraker takes every request for one of the board's own.
    services.nginx.recommendedProxySettings = true;
    # G-code uploads go through nginx.
    services.nginx.clientMaxBodySize = "1G";

    # mainsail.cfg is linked, so it follows the module.
    systemd.tmpfiles.settings."10-klipper" = {
      ${configDir}.d = { inherit user group; };
      "${stateDir}/logs".d = { inherit user group; };
      "${stateDir}/gcodes".d = { inherit user group; };
    } // lib.optionalAttrs (cfg.printer == null) {
      "${configDir}/mainsail.cfg"."L+".argument = "${mainsailCfg}";
    };

    networking.firewall.allowedTCPPorts = [ 80 ];

    system.preSwitchChecks.klipper-not-printing = ''${lib.getExe notPrinting} "$2"'';

    # The live printer.cfg with its calibration, and the print history with Mainsail's settings.
    homelab.backup = {
      paths = [ configDir ];
      sqlite = [ "${stateDir}/database/moonraker-sql.db" ];
    };
  }

    (lib.mkIf (monitoring.shipTo != null && monitoring.metrics.enable) {
      services.prometheus.exporters.klipper = {
        enable = true;
        listenAddress = "127.0.0.1";
        # By default it logs ten lines for each scrape.
        extraFlags = [ "--logging.level warning" ];
      };

      homelab.monitoring.metrics.scrape.klipper = {
        port = config.services.prometheus.exporters.klipper.port;
        path = "/probe";
        params = {
          target = [ "127.0.0.1:${toString config.services.moonraker.port}" ];
          modules = [ "server_info" "printer_objects" "history" ];
        };
        # The collector names a host on DHCP by its address.
        labels.printer = config.networking.hostName;
      };
    })

    (lib.mkIf cfg.planar.enable {
      assertions = [{
        assertion = cfg.planar.printers == [ ]
          || lib.any (p: p.host == config.networking.hostName) cfg.planar.printers;
        message = "homelab.klipper.planar.printers has to list ${config.networking.hostName} itself.";
      }];

      services.planar = {
        enable = true;
        openFirewall = true;
        settings = lib.importJSON "${inputs.planar}/planar.json" // {
          printers = map
            (p: {
              inherit (p) name;
              # Its own printer works under any name or address of the host.
              url = if p.host == config.networking.hostName then "/" else "http://${p.host}.local:${toString planarPort}";
            })
            cfg.planar.printers;
        };
        # The same as on Mainsail's port. What is not set up here is a 404 there too.
        nginx.locations = lib.genAttrs
          (lib.optional calibrationSync "/calibration/" ++ lib.optional cfg.webcam.enable "/webcam/")
          (path: { inherit (config.services.mainsail.nginx.locations.${path}) alias proxyPass extraConfig; });
      };
    })
    (lib.mkIf calibrationSync {
      # The key to add to the repo, for the web interface. From the service itself and not from Moonraker, whose clients
      # could put another key there.
      services.mainsail.nginx.locations."/calibration/" = {
        alias = "/run/klipper-calibration/";
        extraConfig = ''
          add_header Cache-Control "no-store";
          # The interface of one printer shows the others too: the origins that Moonraker accepts.
          add_header Access-Control-Allow-Origin $klipper_origin;
          add_header Vary Origin;
          ${onlyTrusted}
        '';
      };
      services.nginx.appendHttpConfig = ''
        map $http_origin $klipper_origin {
          default "";
          ${lib.concatMapStringsSep "\n  " (origin: ''"~^${originRegex origin}$" $http_origin;'')
            config.services.moonraker.settings.authorization.cors_domains}
        }
      '';
    })

    (lib.mkIf cfg.webcam.enable {
      services.ustreamer = {
        enable = true;
        autoStart = false;
        listenAddress = webcamAddress;
        inherit (cfg.webcam) device;
        # The camera's own JPEGs, so the board doesn't encode while it prints.
        extraArgs = [
          "--format=MJPEG"
          "--encoder=HW"
          "--resolution=${cfg.webcam.resolution}"
          "--desired-fps=${toString cfg.webcam.fps}"
        ];
      };

      services.mainsail.nginx.locations."/webcam/" = {
        proxyPass = "http://${webcamAddress}/";
        extraConfig = ''
          proxy_buffering off;
          ${onlyTrusted}
        '';
      };

      services.moonraker.settings."webcam ${config.networking.hostName}" = {
        service = "mjpegstreamer-adaptive";
        stream_url = "/webcam/?action=stream";
        snapshot_url = "/webcam/?action=snapshot";
        target_fps = cfg.webcam.fps;
      };
    })]);
}
