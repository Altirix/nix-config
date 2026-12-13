{ config, lib, homelabPackages, ... }:

# The router's config for agents, read-only (nix-packages mcp/routeros-export-mcp.py): the menus of its export, one
# menu's commands, a search. The server reads one file, the export that `homelab-router snapshot` copies here
# (modules/networking/router/README.md). It holds no credential of the router and never connects to it, so there is
# nothing an agent could change the router with.
let
  cfg = config.homelab.mcp.router;
  inherit (config.homelab.mcp.servers.router) enable;
in
{
  options.homelab.mcp.router = {
    exportFile = lib.mkOption {
      type = lib.types.path;
      default = "/var/lib/router-export/router.rsc";
      description = ''
        The router's export that the server reads. The admin user writes it over ssh (`homelab-router snapshot`).
        Until the first copy the server answers that there is no export.
      '';
    };
    hide = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "/ip dns adlist" ];
      description = "Menus of the export that the server leaves out of every answer, with the menus below them.";
    };
  };

  config = {
    homelab.mcp.servers.router = {
      command = lib.mkDefault (lib.getExe homelabPackages.routeros-export-mcp);
      args = lib.mkDefault ([ cfg.exportFile ] ++ lib.concatMap (menu: [ "--hide" menu ]) cfg.hide);
      port = lib.mkDefault 8118;
    };

    # Only admin writes the export, only the server's group reads it: the other servers on this VM do not.
    systemd.tmpfiles.rules = lib.mkIf enable [
      "d ${dirOf cfg.exportFile} 2750 admin mcp-router -"
    ];
  };
}
