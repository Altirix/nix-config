# Static checks of the flake's own source: dead Nix code, statix lints (statix.toml), shellcheck and shfmt on every
# script (.shellcheckrc, .editorconfig), ruff on every Python file (ruff.toml), actionlint and zizmor on the workflows,
# links between the docs, and no plaintext secrets or private keys (lint-secrets.sh).
# Unused names in a module's `{ config, pkgs, ... }` are idiomatic and not reported.
{ self, pkgs }:
pkgs.runCommand "lint" {
  src = self;
  nativeBuildInputs = with pkgs; [ deadnix statix shellcheck shfmt ruff actionlint zizmor lychee cacert findutils gnugrep gnused ];
} (builtins.readFile ./lint.sh)
