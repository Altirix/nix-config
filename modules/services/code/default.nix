{ config, lib, pkgs, ... }:

# T3 Code, the web UI for coding agents (Claude Code, Codex, Antigravity), and the agents themselves. They run on this
# host as one unprivileged user, in its home. Published (homelab.publish) for a front door with sign-in
# (code.example.com), and on port 80 for direct use on the LAN. T3 Code asks every new browser or app for a pairing
# token as well. Setting it up: README.md.
let
  cfg = config.homelab.code;
  home = config.users.users.${cfg.user}.home;
in
{
  imports = [ ../web/publish.nix ../backup ../../system/unfree.nix ];

  options.homelab.code = {
    enable = lib.mkEnableOption "T3 Code and the coding agents";
    user = lib.mkOption {
      type = lib.types.str;
      default = "code";
      description = ''
        User that runs T3 Code and every agent. It is made here, with no sudo: the agents run its shell commands.
      '';
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 3773;
      description = "Port of T3 Code on 127.0.0.1. Nginx on port 80 is the way in.";
    };
    package = lib.mkPackageOption pkgs "t3code" { };
    agents = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = with pkgs; [ claude-code codex antigravity-cli ];
      defaultText = lib.literalExpression "with pkgs; [ claude-code codex antigravity-cli ]";
      description = "Agent CLIs that T3 Code starts. Each signs in once as `user` (README.md, Set up).";
    };
    extraPackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = with pkgs; [ git gh nix nodejs ripgrep fd jq gnumake ];
      defaultText = lib.literalExpression "with pkgs; [ git gh nix nodejs ripgrep fd jq gnumake ]";
      description = "Tools on the agents' PATH, besides the agents.";
    };
  };

  config = lib.mkIf cfg.enable {
    # Their licenses are unfree, nothing else on the host is. CI keeps them out of its public cache.
    homelab.unfree.allow = [ "claude-code" "antigravity-cli" ];

    users.users.${cfg.user} = {
      isNormalUser = true;
      description = "T3 Code and its agents";
    };

    environment.systemPackages = [ cfg.package ] ++ cfg.agents ++ cfg.extraPackages;

    # Its state is under ~/.t3 (T3CODE_HOME), the agents keep their sign-ins in ~/.claude, ~/.codex and so on, and
    # clones and worktrees go where the user puts them in its home.
    systemd.services.t3code = {
      description = "T3 Code";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      path = cfg.agents ++ cfg.extraPackages ++ [ pkgs.bash pkgs.coreutils ];
      environment = {
        HOME = home;
        T3CODE_HOME = "${home}/.t3";
        T3CODE_TELEMETRY_ENABLED = "false";
        DO_NOT_TRACK = "1";
      };
      serviceConfig = {
        User = cfg.user;
        Group = "users";
        WorkingDirectory = home;
        ExecStart = "${lib.getExe' cfg.package "t3"} serve --mode web --host 127.0.0.1 --port ${toString cfg.port}"
          + " --base-dir ${home}/.t3";
        Restart = "on-failure";
        # The agents' child processes stay in the unit, a restart stops them with it.
        KillMode = "control-group";
      };
    };

    # T3 Code checks the websocket against the Host the browser used (config/proxy.conf).
    services.nginx = {
      enable = true;
      virtualHosts.code = {
        listen = [{ addr = "0.0.0.0"; port = 80; }];
        locations."/" = {
          proxyPass = "http://127.0.0.1:${toString cfg.port}";
          proxyWebsockets = true;
          extraConfig = builtins.readFile ./config/proxy.conf;
        };
      };
    };

    homelab.publish.upstream = {
      port = 80;
      # As config/proxy.conf: a turn can be quiet for long.
      timeout = "24h";
    };

    # T3 Code's threads, projects and paired devices. The agents' sign-ins are done again by hand, the clones are
    # on their remotes.
    homelab.backup = {
      paths = [ "${home}/.t3/userdata" ];
      sqlite = [ "${home}/.t3/userdata/statev2.sqlite" "${home}/.t3/userdata/server-owner.sqlite" ];
    };

    # Only on the labs bridge, the router decides who reaches which.
    networking.firewall.allowedTCPPorts = [ 80 ];
  };
}
