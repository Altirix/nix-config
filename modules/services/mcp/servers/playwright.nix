{ config, lib, pkgs, ... }:

# The playwrights, behind Switchboard (modules/services/switchboard): a kind per browser, playwright-chromium and
# playwright-firefox, an agent picks one by which it calls: a site that challenges one often lets the other through.
# This VM is a remote runner of `gateway`'s Switchboard: the browsers run here, the sessions and the portal are the
# gateway's.
# Chromium and Firefox from nixpkgs, nothing downloaded. Each MCP session gets its own Playwright and browser, in a
# systemd unit of its own, so agents never see each other's tabs, cookies or downloads.
#
# Each browser runs headed on a display of the session's own (a sidecar, scripts/playwright-display.sh): headless
# browsers are the easiest to tell from a person's. config/playwright-<browser>.json drops what marks it as driven,
# and Firefox, which reports navigator.webdriver whatever its prefs say, gets config/playwright-firefox-init.js. The
# display's X socket is only in the session's private /tmp (sharedTmp), and its VNC only on a unix socket that the
# portal passes the owner's noVNC to: a captcha or Turnstile an agent can't pass is for a person, who opens the
# session's View in Switchboard's portal, solves it there, and the agent carries on with the clearance.
#
# file:// is blocked and uploads stay in roots the client declares, but browser_run_code runs any Node in the server
# (its vm is no sandbox) and can't be turned off in Playwright. Switchboard hides it and the other tools that reach
# past the browser (`tools.deny`), for every client. The unit is still the boundary: what the kind's user reads (the
# store, world-readable /etc) can go wherever the VM reaches.
let
  cfg = config.homelab.mcp.playwright;

  # nixpkgs' Playwright browsers come with no fonts: pages render as boxes, and an empty font list is a bot tell.
  fonts = pkgs.makeFontsConf {
    fontDirectories = with pkgs; [ dejavu_fonts liberation_ttf noto-fonts-color-emoji ];
  };

  display = pkgs.writeShellApplication {
    name = "playwright-display";
    runtimeInputs = [ pkgs.coreutils pkgs.tigervnc pkgs.icewm pkgs.python3Packages.websockify ];
    text = builtins.readFile ../scripts/playwright-display.sh;
  };

  initScripts = { firefox = ../config/playwright-firefox-init.js; };

  # The gateway's half of a kind: what a session is and how the portal shows it.
  gatewayKind = {
    capabilities = [ "workspace" "sidecars" "view" ];
    view = {
      type = "vnc";
      sidecar = "display";
      web = "${pkgs.novnc}/share/webapps/novnc";
    };
    # What reaches past the browser: Node in the server (browser_run_code), files off the VM (browser_file_upload)
    # and downloads into it (browser_install). A call of them never reaches the server.
    tools.deny = [ "browser_run_code" "browser_file_upload" "browser_install" ];
    inherit (cfg) maxSessions;
    # A page load or a wait for a selector can take minutes, not hours.
    callTimeout = "10m";
    idleTimeout = "30m";
  };

  # The runner's half: what runs, as whom, with what caps.
  runnerKind = browser: {
    # Each browser's sessions as a user of its own, named in the egress log (config/egress.nft).
    user = "mcp-playwright-${browser}";
    inherit (cfg) memoryMax;
    # Snapshots, console logs and screenshots go to the session's workspace, gone with it.
    server = {
      command = [ (lib.getExe pkgs.playwright-mcp) "--browser" browser "--config" "${../config + "/playwright-${browser}.json"}" ]
        ++ lib.optionals (initScripts ? ${browser}) [ "--init-script" "${initScripts.${browser}}" ]
        ++ [ "--isolated" "--output-dir" "{workspace}/output" ];
      env = {
        HOME = "{home}";
        PATH = lib.makeBinPath [ pkgs.coreutils ];
        DISPLAY = ":1";
        FONTCONFIG_FILE = "${fonts}";
      };
    };
    sidecars.display = {
      command = [ (lib.getExe display) "{sidecar.display.socket}" ];
      env = {
        HOME = "{home}";
        # Title bars and a taskbar button per window (config/icewm), so the owner finds the agent's window.
        ICEWM_PRIVCFG = "${../config/icewm}";
        FONTCONFIG_FILE = "${fonts}";
      };
    };
    # One /tmp for the browser and its display, no other session's.
    sharedTmp = true;
  };

  kinds = map (b: "playwright-${b}") cfg.browsers;
in
{
  imports = [ ../../switchboard ];

  options.homelab.mcp.playwright = {
    gateway = lib.mkOption {
      type = lib.types.str;
      example = "mcp-sandbox";
      description = "The host whose Switchboard gateway the sessions belong to. This VM dials it (a remote runner).";
    };

    browsers = lib.mkOption {
      type = lib.types.listOf (lib.types.enum [ "chromium" "firefox" ]);
      default = [ ];
      example = [ "chromium" "firefox" ];
      description = "Browsers to serve, each a Switchboard kind at /playwright-<browser>/mcp.";
    };

    maxSessions = lib.mkOption {
      type = lib.types.ints.positive;
      default = 3;
      description = "Live sessions of each browser. Each one is a browser and a display.";
    };

    memoryMax = lib.mkOption {
      type = lib.types.str;
      default = "1500M";
      description = "systemd MemoryMax cap of each session's browser unit, and of its display's.";
    };
  };

  config = lib.mkIf (cfg.browsers != [ ]) {
    homelab.switchboard.remoteRunner = {
      enable = true;
      inherit (cfg) gateway;
      kinds = lib.genAttrs kinds (k: {
        gateway = gatewayKind;
        runner = runnerKind (lib.removePrefix "playwright-" k);
        # At /<kind>/mcp through agentgateway, which audits each call. Above the kind's callTimeout (10m).
        endpoint.timeout = "11m";
      });
    };

    users.users = lib.genAttrs (map (k: "mcp-${k}") kinds) (u: {
      isSystemUser = true;
      group = u;
    });
    users.groups = lib.genAttrs (map (k: "mcp-${k}") kinds) (_: { });

    homelab.mcp.egressUsers = map (k: "mcp-${k}") kinds;

    # The per-browser servers before Switchboard: their output and their displays' state.
    systemd.tmpfiles.rules = map (k: "R /var/lib/mcp-${k}") kinds;
  };
}
