#!/usr/bin/env bash
# Run by .github/workflows/checks.yml: the hosts CI builds, as a JSON matrix of { host, runner }. Leaves out the live
# images (no homelab options) and hosts with homelab.ci.build off (modules/system/ci.nix). An aarch64 host builds on
# an arm runner.
set -euo pipefail

# shellcheck disable=SC2016 # The ${...} are Nix's.
nix eval --json .#nixosConfigurations --apply '
  cs: map (host: {
    inherit host;
    runner = if cs.${host}.config.nixpkgs.hostPlatform.system == "aarch64-linux" then "ubuntu-24.04-arm" else "ubuntu-24.04";
  }) (builtins.filter (host: cs.${host}.options.homelab ? ci && cs.${host}.config.homelab.ci.build) (builtins.attrNames cs))'
