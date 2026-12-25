{ config, inputs, lib, nodes, ... }:

# The deployment page (Altirix/deploy-page): what every host runs against main, deploys with homelab-deploy, trials of
# branches, and the VMs of the Incus cluster. Here is what the lab adds: names, the key, the front door (README.md).
let
  cfg = config.homelab.deployPage;
  inherit (lib) mkOption types;

  # The hosts by the names that homelab-deploy uses. The router's DNS has them too, but labs can't ask it (virtual.nix).
  names = (import ../../networking/router/desired.nix {
    inherit lib nodes;
    settings = import ../../networking/router/settings.nix;
  }).tfvars.dns;
in
{
  imports = [
    inputs.deploy-page.nixosModules.default
    ../web/publish.nix
  ];

  options.homelab.deployPage = {
    enable = lib.mkEnableOption "the deployment page";
    url = mkOption {
      type = types.str;
      description = "Address where people open the page, with no trailing slash. It takes changes from there alone.";
    };
    ready = mkOption {
      type = types.bool;
      readOnly = true;
      default = cfg.enable && builtins.pathExists ../../system/deploy/page.pub;
      defaultText = lib.literalExpression "enable && the key modules/system/deploy/page.pub exists";
      description = "The page has its key. Before that the VM runs nothing, and the edge has no site for it (README.md, Set up).";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      # Deployed from the WSL box: it would restart itself in the middle of its own run.
      homelab.deploy.page = false;
    })

    (lib.mkIf cfg.ready {
      sops.secrets.deploy-ssh-key.owner = "deploy-page";

      # New VMs (services.deploy-page.newVMs) stay off: they need a GitHub token that can write to this repository.
      services.deploy-page = {
        enable = true;
        inherit (cfg) url;
        inherit (config.homelab.publish) proxies;
        sshKeyFile = config.sops.secrets.deploy-ssh-key.path;
      };
      homelab.publish.upstream.port = config.services.deploy-page.port;

      networking.hosts = lib.mkMerge (lib.mapAttrsToList (name: address: { ${address} = [ name ]; }) names);

      # The router opens ssh to the VMs from this (modules/networking/router). The hypervisors and the edge need a rule in
      # Altirix/Mikrotik.
      homelab.dials = lib.mapAttrs (_: _: [ 22 ])
        (lib.filterAttrs (_: node: node.config.homelab.deploy.page or false && node.config.homelab.labs.address or null != null) nodes);

      # As on the WSL box: CI's builds, so KiCad and the like are not built here.
      nix.settings = {
        extra-substituters = [ "https://cache.peacocks.me/ci" ];
        extra-trusted-public-keys = [ "ci:0gozQ1SLHPvtLyVHm/a8CGaC/ea0fXuqUkGsnGj2wW4=" ];
      };
    })
  ];
}
