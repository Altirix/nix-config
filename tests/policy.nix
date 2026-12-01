# Invariants every host of the flake must keep, and contracts between hosts, checked on the evaluated configs.
# Builds nothing of the hosts, so it runs without KVM and covers the aarch64 hosts too. Every violation is listed,
# not only the first.
{ self, pkgs, live }:
let
  inherit (pkgs) lib;

  # The installer and recovery systems are live images with the stock `nixos` user, they get the ssh rules only.
  hosts = removeAttrs self.nixosConfigurations live;
  liveHosts = lib.getAttrs live self.nixosConfigurations;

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
    # README: login is key-only, there is no root or console password.
    "no user has a password" = c: lib.all
      (u: lib.all (attr: u.${attr} == null)
        [ "password" "hashedPassword" "hashedPasswordFile" "initialPassword" "initialHashedPassword" ])
      (lib.attrValues c.users.users);
    # Unfree packages only through a host's narrow allowUnfreePredicate.
    "allowUnfree stays off" = c: !(c.nixpkgs.config.allowUnfree or false);
    "a labs address is a bare 10.100.x.y" = c:
      c.homelab.labs.address or null == null
      || builtins.match "10\\.100\\.[0-9]+\\.[0-9]+" c.homelab.labs.address != null;
    # modules/services/logs: shipTo names the host running the collector, reached on its labs address.
    "logs ship to a collector" = c:
      let to = c.homelab.logs.shipTo; in
      to == null || (hosts ? ${to}
        && hosts.${to}.config.homelab.logs.collector.enable
        && hosts.${to}.config.homelab.labs.address or null != null);
  };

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

  violations = failing hostRules hosts ++ failing ssh liveHosts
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
