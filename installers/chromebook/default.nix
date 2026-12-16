# Installer and recovery systems for every host that boots as a Chromebook, see
# modules/hardware/chromebook/README.md. Each is built natively on aarch64 and
# cross-compiled from x86_64; the installer carries its host's system.
#
# Recovery is one system for each board (`<board>-recovery`), shared by every host on it: it has no host secrets,
# wired DHCP only, and the board's default settings.
{ self, lib, hosts }:
let
  chromebookHosts = lib.filterAttrs (_: host: host.config.homelab.hardware.chromebook.enable) hosts;
  boardOf = host: host.config.homelab.hardware.chromebook.board;
  boards = lib.unique (lib.mapAttrsToList (_: boardOf) chromebookHosts);

  platform = buildPlatform: { nixpkgs = lib.optionalAttrs (buildPlatform != null) { inherit buildPlatform; }; };

  mkRecovery = buildPlatform: board: lib.nixosSystem {
    modules = [
      ../../modules/hardware/${board}.nix
      { homelab.hardware.${board}.enable = true; }
      ./recovery.nix
      (platform buildPlatform)
      { networking.hostName = "${board}-recovery"; }
    ];
  };

  mkLive = recoveries: name: host: buildPlatform:
    let
      installed = if buildPlatform == null then host else host.extendModules { modules = [ (platform buildPlatform) ]; };
      # The installer runs on the same board, with the host's settings for it.
      board = boardOf host;
      recovery = recoveries.${board};
      installer = lib.nixosSystem {
        modules = [
          ../../modules/hardware/${board}.nix
          { homelab.hardware.${board} = host.config.homelab.hardware.${board}; }
          ./installer.nix
          (platform buildPlatform)
          { networking.hostName = "${name}-installer"; }
          {
            environment.etc."chromebook-system".source = installed.config.system.build.toplevel;
            environment.etc."chromebook-recovery".source = recovery.config.system.build.chromebookRecovery;
            environment.etc."chromebook-flake".source = lib.cleanSource self.outPath;
          }
        ];
      };
    in
    { inherit installed recovery installer; };

  nativeRecoveries = lib.genAttrs boards (mkRecovery null);
  crossRecoveries = lib.genAttrs boards (mkRecovery "x86_64-linux");

  native = lib.mapAttrs (name: host: mkLive nativeRecoveries name host null) chromebookHosts;
  cross = lib.mapAttrs (name: host: mkLive crossRecoveries name host "x86_64-linux") chromebookHosts;

  packages = systems: recoveries:
    lib.concatMapAttrs (name: s: { "${name}-installer-image" = s.installer.config.system.build.chromebookUsbImage; }) systems
    // lib.concatMapAttrs (board: r: { "${board}-recovery" = r.config.system.build.chromebookRecovery; }) recoveries;
in
{
  inherit native cross;

  nixosConfigurations =
    lib.concatMapAttrs (name: s: { "${name}-installer" = s.installer; }) native
    // lib.concatMapAttrs (board: r: { "${board}-recovery" = r; }) nativeRecoveries;

  packages.aarch64-linux = packages native nativeRecoveries;
  # Both the installer and the systems it carries are cross-compiled.
  packages.x86_64-linux = packages cross crossRecoveries;
}
