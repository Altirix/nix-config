{ config, lib, pkgs, homelabPackages, ... }:

# KiCad projects for agents (README.md, KiCad), behind Switchboard (modules/services/switchboard) on the gateway of
# the host that turns it on. Projects are data in the portal: each one a repo, each MCP session a KiCad MCP Pro server
# on a branch of its own, in a systemd unit of its own. Headless: kicad-cli runs ERC/DRC and exports, and the
# session's own headless KiCad (the `api` sidecar) takes live board edits, one board at a time. The relay pushes the
# session's branch with the project's deploy key: no session holds a key or reaches GitHub.
let
  cfg = config.homelab.mcp.kicad;
  # KiCad's development branch, for its headless API server (nix-packages kicad/kicad-master.nix): everything that
  # reads or writes a project's files is this one KiCad, so they're never in two formats.
  kicad = homelabPackages.kicad-master;
  # Its symbol and footprint libraries (no 3D models in -small), in store paths of their own.
  symbols = "${kicad.libraries.symbols}/share/kicad";
  footprints = "${kicad.libraries.footprints}/share/kicad";
  # The parts' 3D models (pcb_render_3d), about 460 MB in the store.
  models3d = "${kicad.libraries.packages3d}/share/kicad/3dmodels";
  server = homelabPackages.kicad-mcp-pro;
  # The router agents use (nix-packages kicad/kicad-routing-tools.nix).
  routingTools = homelabPackages.kicad-routing-tools;

  # Where the libraries are, for the server (and its kicad-cli) and the headless KiCad alike: what the library
  # tables' ${KICAD10_...} and ${KICAD11_...} stand for.
  libraryEnv = {
    KICAD10_SYMBOL_DIR = "${symbols}/symbols";
    KICAD10_FOOTPRINT_DIR = "${footprints}/footprints";
    KICAD10_3DMODEL_DIR = models3d;
    KICAD11_SYMBOL_DIR = "${symbols}/symbols";
    KICAD11_FOOTPRINT_DIR = "${footprints}/footprints";
    KICAD11_3DMODEL_DIR = models3d;
  };

  # KiCad's default global library tables, which only its first GUI start would copy in: every standard symbol and
  # footprint library for ERC, DRC and the server, in the session's own HOME (a development build calls itself
  # 10.99). Read-only from the store, the session's own config beside them stays its own.
  withTables = pkgs.writeShellScript "kicad-session" ''
    set -eu
    dir="$HOME/.config/kicad/10.99"
    ${pkgs.coreutils}/bin/mkdir -p "$dir"
    ${pkgs.coreutils}/bin/ln -sfn ${symbols}/template/sym-lib-table "$dir/sym-lib-table"
    ${pkgs.coreutils}/bin/ln -sfn ${footprints}/template/fp-lib-table "$dir/fp-lib-table"
    exec "$@"
  '';

  # What shell_run finds: kicad-cli, git, bash, ngspice (and KiCadRoutingTools' Python as python3,
  # KICAD_MCP_KRT_PYTHON).
  path = lib.makeBinPath [ kicad pkgs.git pkgs.bash pkgs.ngspice pkgs.coreutils pkgs.findutils pkgs.gnugrep ];
in
{
  imports = [ ../../switchboard ];

  options.homelab.mcp.kicad = {
    enable = lib.mkEnableOption "KiCad projects behind this host's Switchboard gateway, at /kicad/<project>/mcp";

    mode = lib.mkOption {
      type = lib.types.enum [ "readonly" "write" "experimental" ];
      default = "write";
      description = ''
        What agents may do. "readonly": inspect, check and export. "write": also create projects, edit schematics
        and boards, and commit. "experimental": "write", plus routing (KiCadRoutingTools, differential pairs,
        length tuning) and manufacturing exports, which KiCad MCP Pro keeps behind this mode.
      '';
    };

    # A router step on the PalmRemote core board peaks at 2.5 GB.
    memoryMax = lib.mkOption {
      type = lib.types.str;
      default = "6G";
      description = ''
        systemd MemoryMax cap of each session's server, with every job it runs (shell_run, KiCadRoutingTools), and of
        its headless KiCad.
      '';
    };

    maxSessions = lib.mkOption {
      type = lib.types.ints.positive;
      default = 3;
      description = "Live sessions in each project. A project can set fewer in the portal.";
    };

    # Its own `default` is review only, which hides the editing tools even in write mode.
    profile = lib.mkOption {
      type = lib.types.str;
      default = if cfg.mode == "readonly" then "review" else "builder";
      description = ''
        KiCad MCP Pro's tool set. "builder" has project creation, schematic, library, board and routing editing,
        ERC/DRC and its git tools.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    homelab.switchboard.gateway = {
      enable = true;
      prefixes = [ "/kicad" ];
      kinds.kicad = {
        capabilities = [ "workspace" "relay" "sidecars" ];
        workspace = "git";
        projects = true;
        server = {
          command = [ withTables (lib.getExe server) ];
          env = {
            HOME = "{home}";
            PATH = path;
            KICAD_MCP_PROJECT_DIR = "{workspace}";
            KICAD_MCP_WORKSPACE_ROOT = "{workspace}";
            KICAD_MCP_KICAD_CLI = "${kicad}/bin/kicad-cli";
            KICAD_MCP_HEADLESS = "true";
            # Live board editing through the session's headless KiCad, which opens the board selected with
            # kicad_set_project.
            KICAD_API_SOCKET = "ipc://{sidecar.api.socket}";
            KICAD_MCP_OPERATING_MODE = cfg.mode;
            KICAD_MCP_PROFILE = cfg.profile;
            # Routing: KiCadRoutingTools' scripts (route_krt_start), on its own Python.
            KICAD_MCP_KRT_DIR = "${routingTools}/share/kicad-routing-tools";
            KICAD_MCP_KRT_PYTHON = routingTools.python.interpreter;
            # Simulation (sim_*), and ngspice in the shell.
            KICAD_MCP_NGSPICE_CLI = lib.getExe' pkgs.ngspice "ngspice";
            # It looks for the libraries beside kicad-cli, which they aren't on NixOS.
            KICAD_MCP_SYMBOL_LIBRARY_DIR = "${symbols}/symbols";
            KICAD_MCP_FOOTPRINT_LIBRARY_DIR = "${footprints}/footprints";
          } // libraryEnv;
        };
        # KiCad itself, headless: the API server the session's MCP server edits boards through. It opens what the
        # MCP server asks for and saves into the workspace.
        sidecars.api = {
          command = [ withTables "${kicad}/bin/kicad-cli" "api-server" "--socket" "{sidecar.api.socket}" ];
          env = { HOME = "{home}"; PATH = path; } // libraryEnv;
          startTimeout = "2m";
        };
        inherit (cfg) maxSessions;
        # Routing and exports take long.
        callTimeout = "1h";
        idleTimeout = "30m";
      };
      runnerKinds.kicad = { inherit (cfg) memoryMax; };
    };
  };
}
