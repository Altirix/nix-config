# Static checks of the flake's own source: dead Nix code, statix lints (statix.toml), shellcheck on every script
# (.shellcheckrc), actionlint on the workflows, and no plaintext secrets or private keys (lint-secrets.sh).
# Unused names in a module's `{ config, pkgs, ... }` are idiomatic and not reported.
{ self, pkgs }:
pkgs.runCommand "lint" {
  src = self;
  nativeBuildInputs = [ pkgs.deadnix pkgs.statix pkgs.shellcheck pkgs.actionlint pkgs.findutils pkgs.gnugrep pkgs.gnused ];
} (builtins.readFile ./lint.sh)
