# Static checks of the flake's own source: dead Nix code, statix lints (statix.toml), shellcheck on every script
# (.shellcheckrc), ruff on every Python file (ruff.toml), actionlint on the workflows, links between the docs, and no
# plaintext secrets or private keys (lint-secrets.sh).
# Unused names in a module's `{ config, pkgs, ... }` are idiomatic and not reported.
{ self, pkgs }:
pkgs.runCommand "lint" {
  src = self;
  nativeBuildInputs = with pkgs; [ deadnix statix shellcheck ruff actionlint lychee cacert findutils gnugrep gnused ];
} (builtins.readFile ./lint.sh)
