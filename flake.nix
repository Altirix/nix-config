{
  description = "NixOS Homelab";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-26.11";
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixos-wsl = {
      url = "github:nix-community/NixOS-WSL";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    fastapi-dls-nixos = {
      url = "github:mrzenc/fastapi-dls-nixos";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Secure Boot for the desktops (modules/system/secure-boot.nix). Anti-cheat on the Windows side of a dual boot needs
    # Secure Boot on, so NixOS boots signed too. pre-commit is only its dev tooling, "" drops it.
    lanzaboote = {
      url = "github:nix-community/lanzaboote/v1.2.0";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.pre-commit.follows = "";
    };
    # KiCad master, REA, the MCP servers (modules/packages.nix), Balance and its module (modules/services/balance), built
    # and cached by that repo's CI. Its own nixpkgs, not this one: a host only gets the cached builds while it asks for
    # the same derivations.
    nix-packages.url = "github:Altirix/nix-packages";
    # The personal site: only its config/, the Caddyfile and security headers (modules/services/blog). Its pages reach the
    # server on their own.
    web = {
      url = "github:Altirix/web";
      flake = false;
    };
    # The printers' configs, and Klipper with the plugins they need (modules/services/klipper).
    klipper-config = {
      url = "github:Altirix/klipper-config";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # The printers' web interface and its module (modules/services/klipper).
    planar = {
      url = "github:Altirix/planar";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Shared agent instructions, skills and the enhance-prompt hook (modules/system/agents).
    # Generic, no secrets: the keys it uses are in this repo's sops files.
    agent-config = {
      url = "github:Altirix/agent-config";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, ... }@inputs:
    let
      inherit (nixpkgs) lib;

      dirs = path: lib.attrNames (lib.filterAttrs
        (name: type: type == "directory" && !lib.hasPrefix "_" name)
        (builtins.readDir path));

      # Every hosts/<group>/<name>/default.nix is a host, the group is only for layout.
      # Hosts with an empty default.nix are placeholders and skipped.
      isHost = group: name:
        let entry = ./hosts/${group}/${name}/default.nix;
        in builtins.pathExists entry && builtins.readFile entry != "";

      hosts = lib.concatMap
        (group:
          map (name: { inherit group name; }) (lib.filter (isHost group) (dirs ./hosts/${group})))
        (dirs ./hosts);

      # Every host gets modules/default.nix and its group's type (modules/compute.nix, virtual.nix ...), then its
      # directory's default.nix and the standard files it has.
      hostFiles = [ "hardware-configuration.nix" "storage.nix" "networking.nix" ];
      mkHost = { group, name }:
        let
          dir = ./hosts/${group}/${name};
        in
        lib.nixosSystem {
          # `nodes` lets a host read the config of the other hosts
          specialArgs = { inherit inputs; nodes = self.nixosConfigurations; };
          modules = [
            ./modules
            ./modules/${group}.nix
            dir
          ] ++ lib.filter builtins.pathExists (map (file: dir + "/${file}") hostFiles) ++ [
            {
              networking.hostName = name;
              # ZFS won't import pools written under another hostId, pin it in the host before renaming one.
              networking.hostId = lib.mkDefault (builtins.substring 0 8 (builtins.hashString "sha256" name));
              # The commit this generation was built from (`nixos-version --configuration-revision`), a dirty tree
              # gets `<rev>-dirty`.
              system.configurationRevision = self.rev or self.dirtyRev or null;
              sops.defaultSopsFile = lib.mkIf (builtins.pathExists (dir + "/secrets.yaml")) (dir + "/secrets.yaml");
            }
          ];
        };

      hostConfigs = lib.listToAttrs (map (host: lib.nameValuePair host.name (mkHost host)) hosts);
      # Installer and recovery systems for the hosts that need them.
      chromebooks = import ./installers/chromebook { inherit self lib; hosts = hostConfigs; };
    in
    {
      nixosConfigurations = hostConfigs // chromebooks.nixosConfigurations;

      # The deploy tool, for `nix run .#homelab-deploy` where it isn't installed (modules/wsl.nix ships it), the router's
      # tool (modules/networking/router) and the repo's .mcp.json files.
      packages = lib.recursiveUpdate chromebooks.packages {
        x86_64-linux.homelab-deploy = nixpkgs.legacyPackages.x86_64-linux.callPackage ./modules/system/deploy/package.nix { };
        x86_64-linux.homelab-router = nixpkgs.legacyPackages.x86_64-linux.callPackage ./modules/networking/router/package.nix {
          nodes = hostConfigs;
        };
        x86_64-linux.mcp-json = nixpkgs.legacyPackages.x86_64-linux.callPackage ./modules/services/mcp/mcp-json.nix {
          nodes = hostConfigs;
        };
      };

      # Every unfree package name some system allows (homelab.unfree.allow, modules/system/unfree.nix). CI's cache push
      # leaves these packages and their downloads out: the cache is public (.github/scripts/cache-push.sh).
      lib.unfree = lib.sort lib.lessThan (lib.unique (lib.concatMap (c: c.config.homelab.unfree.allow)
        (lib.attrValues self.nixosConfigurations)));

      # `nix fmt`, the lint check fails on anything it would change.
      formatter.x86_64-linux = nixpkgs.legacyPackages.x86_64-linux.nixpkgs-fmt;

      checks.x86_64-linux = import ./tests { inherit self chromebooks; pkgs = nixpkgs.legacyPackages.x86_64-linux; };
    };
}
