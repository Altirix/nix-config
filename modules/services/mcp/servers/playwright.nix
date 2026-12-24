{ config, lib, pkgs, ... }:

# The browsers, behind Switchboard (modules/services/switchboard): one kind, `playwright`, made with Switchboard's
# browser preset. Its projects are data in the portal, each at /sb/<project>/mcp (Chromium) and
# /sb/<project>/firefox/mcp: an agent picks one by which it calls, as a site that challenges one often lets the other
# through. This VM is a remote runner of `gateway`'s Switchboard: the browsers run here, the sessions and the portal
# are the gateway's. Chromium and Firefox from nixpkgs, nothing downloaded. Each MCP session gets its own Playwright
# and browser, in a systemd unit of its own, so agents never see each other's tabs, cookies or downloads.
#
# Each browser runs headed on a display of the session's own (the preset's `display` sidecar, Xvnc with an X cookie):
# headless browsers are the easiest to tell from a person's. config/playwright-<browser>.json drops what marks it as
# driven, and Firefox, which reports navigator.webdriver whatever its prefs say, gets config/playwright-firefox-init.js.
# A captcha or Turnstile an agent can't pass is for a person, who opens the session's View in Switchboard's portal,
# solves it there, and the agent carries on with the clearance.
#
# The kind is `web` (the preset sets it): the hub keeps it out of a scope with private data or git.
#
# file:// is blocked and uploads stay in roots the client declares, but browser_run_code runs any Node in the server
# (its vm is no sandbox) and can't be turned off in Playwright. Switchboard hides it and the other tools that reach
# past the browser (`tools.deny`), for every client. The unit is still the boundary: what the kind's user reads (the
# store, world-readable /etc) can go wherever the VM reaches.
let
  cfg = config.homelab.mcp.playwright;
  user = "mcp-playwright";

  # nixpkgs' Playwright browsers come with no fonts: pages render as boxes, and an empty font list is a bot tell.
  fonts = pkgs.makeFontsConf {
    fontDirectories = with pkgs; [ dejavu_fonts liberation_ttf noto-fonts-color-emoji ];
  };

  initScripts = { firefox = ../config/playwright-firefox-init.js; };

  # Snapshots, console logs and screenshots go to the session's workspace, gone with it.
  server = browser: [ (lib.getExe pkgs.playwright-mcp) "--browser" browser "--config" "${../config + "/playwright-${browser}.json"}" ]
    ++ lib.optionals (initScripts ? ${browser}) [ "--init-script" "${initScripts.${browser}}" ]
    ++ [ "--isolated" "--output-dir" "{workspace}/output" ];

  browser = config.services.switchboard.presets.browser {
    server = server "chromium";
    endpoints.firefox = server "firefox";
    geometry = "1920x1080";
    env = {
      PATH = lib.makeBinPath [ pkgs.coreutils ];
      FONTCONFIG_FILE = "${fonts}";
    };
    extra = {
      # What reaches past the browser: Node in the server (browser_run_code), files off the VM (browser_file_upload)
      # and downloads into it (browser_install). A call of them never reaches the server.
      tools.deny = [ "browser_run_code" "browser_file_upload" "browser_install" ];
      inherit (cfg) maxSessions;
      # A page load or a wait for a selector can take minutes, not hours.
      callTimeout = "10m";
      idleTimeout = "30m";
    };
  };
in
{
  imports = [ ../../switchboard ];

  options.homelab.mcp.playwright = {
    enable = lib.mkEnableOption "the `playwright` kind's browsers on this VM, a remote runner of `gateway`";

    gateway = lib.mkOption {
      type = lib.types.str;
      example = "mcp-sandbox";
      description = "The host whose Switchboard gateway the sessions belong to. This VM dials it (a remote runner).";
    };

    maxSessions = lib.mkOption {
      type = lib.types.ints.positive;
      default = 3;
      description = "Live sessions of each project. Each one is a browser and a display.";
    };

    memoryMax = lib.mkOption {
      type = lib.types.str;
      default = "1500M";
      description = "systemd MemoryMax cap of each session's browser unit, and of its display's.";
    };
  };

  config = lib.mkIf cfg.enable {
    homelab.switchboard.remoteRunner = {
      enable = true;
      inherit (cfg) gateway;
      kinds.playwright = {
        inherit (browser) gateway;
        # The sessions as a user of their own, named in the egress log (config/egress.nft).
        runner = browser.runner // { inherit user; inherit (cfg) memoryMax; };
      };
    };

    users.users.${user} = {
      isSystemUser = true;
      group = user;
    };
    users.groups.${user} = { };

    homelab.mcp.egressUsers = [ user ];

    # The kinds of before (playwright-chromium, playwright-firefox), with their own users.
    systemd.tmpfiles.rules = [ "R /var/lib/mcp-playwright-chromium" "R /var/lib/mcp-playwright-firefox" ];
  };
}
