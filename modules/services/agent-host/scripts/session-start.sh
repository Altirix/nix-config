# Claude Code's SessionStart hook. Links the clone's shared, gitignored directories (toolchains) into a new worktree and
# tells the session how to run heavy work. What it prints becomes part of the session's context.
set -euo pipefail

dir=$(jq -r '.cwd // empty')
cd "${dir:-.}"
if top=$(git rev-parse --show-toplevel 2> /dev/null); then
  clone=$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")
  if [ "$top" != "$clone" ]; then
    for path in $AGENT_SHARED_DIRS; do
      if [ -d "$clone/$path" ] && [ ! -e "$top/$path" ]; then
        mkdir -p "$(dirname "$top/$path")"
        ln -s "$clone/$path" "$top/$path"
      fi
    done
  else
    echo "This is the shared clone, not a worktree. Do not edit files here: make a worktree first."
  fi
fi
cat "$AGENT_NOTES"
