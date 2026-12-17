#!/usr/bin/env bash
# Run by .github/workflows/release.yml after $HOST's system is built at ./result: what changes in it against the base
# commit, in the job's summary. The base is $BASE_SHA (main before the push), or else where this branch left main. The
# base's system comes from the cache (CI built it on main) and is never built here: a host the base doesn't have, or a
# base not in the cache, gets a note instead.
set -euo pipefail

if [ -z "${BASE_SHA:-}" ] || [ "$BASE_SHA" = 0000000000000000000000000000000000000000 ]; then
  BASE_SHA="$(git merge-base origin/main HEAD)"
fi

{
  echo "### $HOST"
  if [ "$BASE_SHA" = "$(git rev-parse HEAD)" ]; then
    echo "This commit is the base, nothing to compare with."
    exit 0
  fi
  base="git+file://$PWD?shallow=1&rev=$BASE_SHA"
  attr="nixosConfigurations.\"$HOST\".config.system.build.toplevel"
  if old=$(nix build --max-jobs 0 --no-link --print-out-paths "$base#$attr" 2> "$RUNNER_TEMP/base-build.log"); then
    echo '```'
    nix store diff-closures "$old" ./result
    echo '```'
  else
    echo "The base commit's system isn't in a cache, nothing to compare with."
  fi
} >> "$GITHUB_STEP_SUMMARY"
