{ lib, pkgs, ... }:

# modules/services/github-mirror against a stand-in for GitHub, its API and its git over http: the copies, and what
# stays in them after a force push, a deleted branch and a deleted repo.
{
  name = "github-mirror";

  nodes.machine = {
    imports = [ ../modules/services/github-mirror ];

    homelab.githubMirror = {
      enable = true;
      apiUrl = "http://127.0.0.1:8000";
      gitUrl = "http://127.0.0.1:8000/git";
    };
    # The test starts it.
    systemd.timers.github-mirror.enable = false;
    # A failed run is looked at, not tried again.
    systemd.services.github-mirror.serviceConfig.Restart = lib.mkForce "no";
    systemd.services.github-mirror.startLimitBurst = lib.mkForce 100;

    users.users.admin.isNormalUser = true;

    systemd.services.github = {
      wantedBy = [ "multi-user.target" ];
      path = [ pkgs.git ];
      serviceConfig.ExecStart = "${lib.getExe pkgs.python3} ${./github-mirror-api.py} /srv/github/octocat";
    };
  };

  testScript = builtins.readFile ./github-mirror.py;
}
