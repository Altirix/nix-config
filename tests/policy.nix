# Invariants every host of the flake must keep, and contracts between hosts, checked on the evaluated configs:
# per-host rules, sops secrets that exist, services that don't run as root, documented options, and what hosts must
# not share.
# Builds nothing of the hosts, so it runs without KVM and covers the aarch64 hosts too. Every violation is listed,
# not only the first.
{ self, pkgs, live }:
let
  inherit (pkgs) lib;

  # The installer and recovery systems are live images with the stock `nixos` user, they get the ssh rules only.
  hosts = removeAttrs self.nixosConfigurations live;
  liveHosts = lib.getAttrs live self.nixosConfigurations;

  # A desktop's login user, with its password file decrypted by sops-nix at boot.
  desktopLogin = c: u: c.homelab.desktop.enable && u.name == c.homelab.desktop.user && u.name != "root"
    && lib.hasPrefix "/run/secrets" (toString u.hashedPasswordFile);

  # admin's console password (modules/system/console.nix), decrypted by sops-nix at boot.
  consoleLogin = c: u: u.name == "admin" && c.homelab.console.secretsFile != null
    && u.hashedPasswordFile == c.sops.secrets.console-password.path;

  # Per-host rules: what must hold, given the host's config.
  ssh = {
    "ssh is enabled" = c: c.services.openssh.enable;
    "ssh refuses passwords" = c: !c.services.openssh.settings.PasswordAuthentication;
    "ssh refuses keyboard-interactive" = c: !c.services.openssh.settings.KbdInteractiveAuthentication;
    "ssh refuses root" = c: c.services.openssh.settings.PermitRootLogin == "no";
  };

  hostRules = ssh // {
    "admin has authorized keys" = c: c.users.users.admin.openssh.authorizedKeys.keyFiles != [ ];
    "the firewall is on" = c: c.networking.firewall.enable;
    "users are declarative" = c: !c.users.mutableUsers;
    # README: ssh is key-only and root has no password. The exceptions are a desktop's screen login (modules/desktop)
    # and admin's console password (modules/system/console.nix): a hash from sops, never one in the Nix store.
    "no user has a password" = c: lib.all
      (u: lib.all (attr: u.${attr} == null || (attr == "hashedPasswordFile" && (desktopLogin c u || consoleLogin c u)))
        [ "password" "hashedPassword" "hashedPasswordFile" "initialPassword" "initialHashedPassword" ])
      (lib.attrValues c.users.users);
    # modules/system/console.nix: no shell at a console without a password.
    "no console autologin" = c: c.services.getty.autologinUser == null;
    "the boot entry can't be edited" = c: !(c.boot.loader.systemd-boot.enable && c.boot.loader.systemd-boot.editor)
      && !(c.boot.loader.grub.enable && c.homelab.console.secretsFile != null && c.boot.loader.grub.users == { });
    "no root shell through incus-agent" = c: !c.virtualisation.incus.agent.enable;
    # Unfree packages only through a host's narrow allowUnfreePredicate.
    "allowUnfree stays off" = c: !(c.nixpkgs.config.allowUnfree or false);
    "a labs address is a bare 10.100.x.y" = c:
      c.homelab.labs.address or null == null
        || builtins.match "10\\.100\\.[0-9]+\\.[0-9]+" c.homelab.labs.address != null;
    # modules/services/monitoring: shipTo names the host running the collector, reached on its labs address.
    "logs and metrics ship to a collector" = c:
      let to = c.homelab.monitoring.shipTo; in
      to == null || (hosts ? ${to}
        && hosts.${to}.config.homelab.monitoring.collector.enable
        && hosts.${to}.config.homelab.labs.address or null != null);
  };

  # Unfree packages only by name, through homelab.unfree.allow (modules/system/unfree.nix): CI's cache push leaves out
  # exactly the names in the flake's lib.unfree, so a package a module lets through with a predicate of its own would
  # reach the public cache.
  ownUnfreePredicates = lib.concatLists (lib.mapAttrsToList
    (name: system: map (d: "${name}: allowUnfreePredicate set in ${d.file}, use homelab.unfree.allow")
      (lib.filter (d: d.value ? allowUnfreePredicate && !lib.hasSuffix "/modules/system/unfree.nix" d.file)
        system.options.nixpkgs.config.definitionsWithLocations))
    self.nixosConfigurations);

  failing = rules: configs: lib.concatLists (lib.mapAttrsToList
    (name: system: map (rule: "${name}: ${rule}")
      (lib.attrNames (lib.filterAttrs (_: holds: !(holds system.config)) rules)))
    configs);

  # Cross-host rules: a value every host sets (null for unset) that no two hosts may share.
  unique = what: get:
    let
      values = lib.filterAttrs (_: v: v != null) (lib.mapAttrs (_: system: get system.config) hosts);
      byValue = lib.groupBy (name: toString values.${name}) (lib.attrNames values);
    in
    lib.mapAttrsToList (value: names: "${lib.concatStringsSep ", " names}: share ${what} ${value}")
      (lib.filterAttrs (_: names: lib.length names > 1) byValue);

  # Every address a host sets on a lan VLAN, without its prefix.
  vlanAddresses = c: map (v: lib.head (lib.splitString "/" v.address))
    (lib.filter (v: v.address or null != null) (lib.attrValues (c.homelab.lan.vlans or { })));
  sharedVlanAddresses =
    let
      owners = lib.concatLists (lib.mapAttrsToList (name: system: map (a: { inherit name a; }) (vlanAddresses system.config)) hosts);
      byAddress = lib.groupBy (o: o.a) owners;
    in
    lib.mapAttrsToList (a: os: "${lib.concatStringsSep ", " (map (o: o.name) os)}: share the lan address ${a}")
      (lib.filterAttrs (_: os: lib.length os > 1) byAddress);

  # Every sops secret a host declares is a key of its file, or sops-nix fails halfway through activating it. sops
  # leaves key names readable, nested keys (a/b) are checked by their first part.
  missingSecrets = lib.concatLists (lib.mapAttrsToList
    (name: system:
      let
        inherit (system.config.sops) secrets;
        keysOf = file: lib.concatMap (line: let m = builtins.match "([^ #:][^:]*):.*" line; in lib.optional (m != null) (lib.head m))
          (lib.splitString "\n" (builtins.readFile file));
        missing = s: s.format == "yaml" && !(lib.elem (lib.head (lib.splitString "/" s.key)) (keysOf s.sopsFile));
      in
      map (s: "${name}: sops secret ${s.name} has no key ${s.key} in ${lib.removePrefix "${self}/" (toString s.sopsFile)}")
        (lib.filter missing (lib.attrValues secrets)))
    hosts);

  # Long-running services this repo defines run as a user of their own, not root. The ones below need root by what
  # they do: the vGPU host daemons and the cluster bootstraps.
  needRoot = [ "nvidia-.*" "incus-bootstrap" "ceph-.*-bootstrap" ];
  rootServices = lib.concatLists (lib.mapAttrsToList
    (name: system:
      let
        c = system.config;
        defs = system.options.systemd.services.definitionsWithLocations;
        ours = d: lib.hasPrefix "${self}/" (toString d.file);
        defined = p: lib.unique (lib.concatMap (d: lib.attrNames d.value) (lib.filter p defs));
        elsewhere = defined (d: !(ours d));
        owned = lib.filter (u: c.systemd.services ? ${u} && !(lib.elem u elsewhere)) (defined ours);
        asRoot = u:
          let s = c.systemd.services.${u}.serviceConfig; in
          (s.Type or "simple") != "oneshot" && !(s.DynamicUser or false) && (s.User or "root") == "root"
          && !(lib.any (re: builtins.match re u != null) needRoot);
      in
      map (u: "${name}: ${u}.service runs as root") (lib.filter asRoot owned))
    hosts);

  # Every homelab.* option this repo declares says what it is, submodules' options too (nixos-option and editors
  # show it).
  undocumented = lib.unique (lib.concatMap
    (system:
      map (o: "option ${o.name} has no description")
        (lib.filter (o: o.visible && !o.internal && (o.description or null == null || o.description == ""))
          (lib.optionAttrSetToDocList system.options.homelab)))
    (lib.attrValues hosts));

  violations = failing hostRules hosts ++ failing ssh liveHosts ++ ownUnfreePredicates ++ missingSecrets ++ rootServices ++ undocumented
    # ZFS refuses pools written under another hostId.
    ++ unique "the hostId" (c: c.networking.hostId)
    ++ unique "the labs address" (c: c.homelab.labs.address or null)
    ++ unique "the labs-mesh address" (c: c.homelab.labsMesh.address or null)
    ++ unique "the mesh nodeId" (c: c.homelab.mesh.nodeId or null)
    ++ sharedVlanAddresses;
in
pkgs.runCommand "policy"
{
  report = lib.concatLines violations;
  checked = lib.concatLines (lib.attrNames self.nixosConfigurations);
  passAsFile = [ "report" "checked" ];
} ''
  if [ -s "$reportPath" ]; then
    echo "policy violations:"
    cat "$reportPath"
    exit 1
  fi
  cp "$checkedPath" $out
''
