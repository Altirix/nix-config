#!/usr/bin/env bash
# Run by .github/workflows/release.yml after a build of $INSTALLABLE (a check or a host's system): pushes everything
# the build used or made to the attic cache (modules/services/cache). attic skips what cache.nixos.org signed. Without
# $ATTIC_TOKEN (forks, Dependabot) it pushes nothing.
set -euo pipefail

if [ -z "${ATTIC_TOKEN:-}" ]; then
  echo "no ATTIC_TOKEN, nothing pushed"
  exit 0
fi

nix build --inputs-from . nixpkgs#attic-client --out-link "$RUNNER_TEMP/attic"
attic="$RUNNER_TEMP/attic/bin/attic"
"$attic" login lab "$ATTIC_SERVER" "$ATTIC_TOKEN"

drv="$(nix path-info --derivation "$INSTALLABLE")"
nix-store --query --requisites --include-outputs "$drv" | grep -v '\.drv$' | xargs "$attic" push "lab:$ATTIC_CACHE"
