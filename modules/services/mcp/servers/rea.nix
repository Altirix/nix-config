{ config, lib, pkgs, homelabPackages, ... }:

# REA, reverse engineering over MCP. Ghidra is the native engine (Hopper and IDA are unfree), jadx-headless-mcp the
# Android one. Switchboard (modules/services/switchboard) serves it: each MCP session gets its own REA in a transient
# unit of its own, in a git workspace on a branch of its own, so agents never share an open target and their work
# reaches the project's repo through the relay. Projects are data, added in Switchboard's portal, and their samples
# are uploaded there (read-only to the sessions, never committed). The kind `rea-scratch` is one project with no repo
# and an empty workspace for one-off samples.
#
# Static analysis only by default: the package leaves out what runs programs for a caller (process capture, browser
# and Electron launch, Frida), and rizin (its debug sessions run the target) only comes with `dynamic`. objdump is
# always there, gdb, adb and the other tool CLIs aren't on PATH. Each open target is a Ghidra JVM with a `ghidraHeap`
# heap (about half as much again in all), each session capped at `memoryMax`. REA_GHIDRA_STARTUP_TIMEOUT_MS bounds
# imports.
let
  cfg = config.homelab.mcp.rea;
  rea = if cfg.dynamic then homelabPackages.rea else homelabPackages.rea-static;
  # Playwright's own build, playwright-core launches it with --no-sandbox (no user namespaces here).
  chromium = "${pkgs.playwright-driver.components.chromium}/chrome-linux64/chrome";
  # REA only takes unblob 26.6, nixpkgs has 26.3. Its test fixtures are in LFS, so fetch without them and skip the tests.
  unblob = pkgs.unblob.overridePythonAttrs (p: rec {
    version = "26.6.4";
    src = p.src.override {
      tag = version;
      fetchLFS = false;
      hash = "sha256-ORS/JRuIP4yvm6S7/hbR7zbL2NXm2UT0au5eMJ1pwEE=";
    };
    cargoDeps = pkgs.rustPlatform.fetchCargoVendor {
      inherit (p) pname;
      inherit version src;
      hash = "sha256-lEpnpvPwred1KRXxuM1KPxKbIIJUGvR0tmj16QyL5UQ=";
    };
    doCheck = false;
  });

  # The whole environment of each session's REA: Switchboard passes nothing from its own.
  env = {
    HOME = "{home}";
    # REA checks child process ownership with ps. prlimit (util-linux) bounds the extractors, unblob bundles its own.
    PATH = lib.makeBinPath ([ pkgs.coreutils pkgs.procps rea.jdk ]
      ++ lib.optionals cfg.dynamic [ pkgs.rizin ]
      ++ lib.optionals cfg.firmware [ pkgs.binwalk unblob pkgs.util-linux ]);
    GHIDRA_INSTALL_DIR = "${rea.ghidra}/lib/ghidra";
    GHIDRA_HEADLESS_MAXMEM = cfg.ghidraHeap;
    # Schemas without nested prose and no output schemas: tools/list is 15x smaller (3.3MB to 224KB for 207 tools in
    # 6.5.0), and REA still validates every result against the full contract.
    REA_MCP_INPUT_SCHEMA_PROFILE = "compact";
    REA_MCP_OUTPUT_SCHEMA_PROFILE = "off";
    JAVA_HOME = rea.jdk.home;
    REA_JADX_MCP_JAR = "${rea.jadxMcp}";
    # Every BFD target, not just the host's: samples are ARM firmware as often as x86.
    REA_OBJDUMP_COMMAND = "${pkgs.binutils-unwrapped-all-targets}/bin/objdump";
  } // lib.optionalAttrs cfg.dynamic {
    # execute_rizin_command (ESIL emulation included) and rizin debug sessions.
    REA_RIZIN_COMMAND = lib.getExe pkgs.rizin;
    # Web module resolution. Browser scenarios take it as executable_path, /etc/rea/chromium for callers.
    REA_BROWSER_EXECUTABLE = chromium;
  } // lib.optionalAttrs cfg.firmware {
    REA_BINWALK_COMMAND = lib.getExe pkgs.binwalk;
    REA_UNBLOB_COMMAND = lib.getExe unblob;
    REA_FIRMWARE_PRLIMIT_COMMAND = "${pkgs.util-linux}/bin/prlimit";
  };

  kind = {
    server = {
      command = [ (lib.getExe rea) "mcp" ];
      inherit env;
    };
    inherit (cfg) maxSessions;
    idleTimeout = "30m";
    # Decompiles and firmware unpacks take long.
    callTimeout = "1h";
  };
in
{
  imports = [ ../../switchboard ];

  # The full build: capture_process_scenario and browser scenarios run whatever the caller names as the session's
  # user. Only on a VM that is isolated and reset after use (hosts/virtual/mcp-sandbox).
  options.homelab.mcp.rea = {
    enable = lib.mkEnableOption "REA behind Switchboard";

    dynamic = lib.mkEnableOption "REA's dynamic analysis";

    # binwalk/unblob for firmware extraction. They parse untrusted blobs with their own extractors, a parser-exploit
    # surface, so keep it to the isolated VM rather than the shared host.
    firmware = lib.mkEnableOption "REA's firmware extraction (binwalk, unblob)";

    # REA's default is 2G. Firmware of a few MB fits in 1G.
    ghidraHeap = lib.mkOption {
      type = lib.types.str;
      default = "2G";
      description = "Ghidra heap size of each session (GHIDRA_HEADLESS_MAXMEM).";
    };

    memoryMax = lib.mkOption {
      type = lib.types.str;
      default = "4G";
      description = "systemd MemoryMax of each session's unit: past it the kernel ends that session, not the VM.";
    };

    maxSessions = lib.mkOption {
      type = lib.types.ints.positive;
      default = 4;
      description = "Live sessions in each project. A project can set fewer in the portal.";
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
      assertions = [{
        assertion = lib.all (s: !s.enable) (lib.attrValues config.homelab.mcp.servers);
        message = "mcp: REA runs what callers name, nothing else may serve from its host";
      }];

      homelab.switchboard.gateway = {
        enable = true;
        prefixes = [ "/rea" ];
        kinds = {
          # A project per line of work, with its repo, samples and branches.
          rea = kind // {
            capabilities = [ "workspace" "relay" "store" ];
            workspace = "git";
            projects = true;
          };
          # /rea/rea-scratch/mcp: one-off samples, nothing kept.
          rea-scratch = kind // { capabilities = [ "workspace" ]; };
        };
        runnerKinds = lib.genAttrs [ "rea" "rea-scratch" ] (_: { inherit (cfg) memoryMax; });
      };
      # Uploads of samples through the portal.
      homelab.publish.maxBodySize = "1g";

      # One time: the old layout's projects and samples to Switchboard (rea-migrate.sh, README.md).
      environment.systemPackages = [
        (pkgs.writeShellApplication {
          name = "rea-migrate";
          runtimeInputs = [ pkgs.coreutils pkgs.curl pkgs.findutils pkgs.jq ];
          text = lib.replaceStrings [ "@portalPort@" ] [ (toString config.homelab.switchboard.gateway.portalPort) ]
            (builtins.readFile ./rea-migrate.sh);
        })
      ];
    }

    (lib.mkIf cfg.dynamic {
      environment.etc."rea/chromium".source = chromium;
      # Ghidra itself, for what REA's tools can't (Thumb, which REA decodes as ARM): capture_process_scenario runs
      # /etc/rea/ghidra/support/analyzeHeadless with JAVA_HOME=/etc/rea/jdk and the scripts in
      # /etc/rea/ghidra-scripts (config/ghidra), README.md, rea.
      environment.etc."rea/ghidra".source = "${rea.ghidra}/lib/ghidra";
      environment.etc."rea/jdk".source = rea.jdk.home;
      environment.etc."rea/ghidra-scripts".source = ../config/ghidra;
    })
  ]);
}
