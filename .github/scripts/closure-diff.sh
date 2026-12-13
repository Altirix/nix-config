#!/usr/bin/env bash
# Run by .github/workflows/checks.yml on a pull request, after $HOST's system is built at ./result: what changes in it
# against the base commit, in the job's summary. The base's system comes from the cache (CI built it on main) and is
# never built here: a host the base doesn't have, or a base not in the cache, gets a note instead.
set -euo pipefail

base="git+file://$PWD?shallow=1&rev=$BASE_SHA"
attr="nixosConfigurations.\"$HOST\".config.system.build.toplevel"
{
  echo "### $HOST"
  if old=$(nix build --max-jobs 0 --no-link --print-out-paths "$base#$attr" 2> "$RUNNER_TEMP/base-build.log"); then
    echo '```'
    nix store diff-closures "$old" ./result
    echo '```'
  else
    echo "The base commit's system isn't in a cache, nothing to compare with."
  fi
} >> "$GITHUB_STEP_SUMMARY"
