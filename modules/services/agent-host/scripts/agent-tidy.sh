# usage: agent-tidy <clone> <idle days>
# Keeps the one clone of a repo current and removes the worktrees nobody needs any more. A worktree goes only when all
# of this holds: its commits are in the default branch on the remote, nothing in it is uncommitted or untracked, no
# file in it changed for <idle days>, and no process works in it. Everything else stays and is listed with the reason.
set -euo pipefail

clone=$1
idle_days=$2
cd "$clone"

git fetch --quiet --prune origin
git remote set-head origin --auto > /dev/null
upstream=$(git symbolic-ref --short refs/remotes/origin/HEAD)
branch=${upstream#origin/}

# The clone itself follows the default branch. Never a merge or a reset: someone's work there wins.
if [ "$(git branch --show-current)" = "$branch" ] && [ -z "$(git status --porcelain)" ]; then
  git merge --quiet --ff-only "$upstream" || echo "clone: $branch has commits of its own, left alone"
else
  echo "clone: not a clean $branch, left alone"
fi

in_use() {
  local cwd
  for link in /proc/[0-9]*/cwd; do
    cwd=$(readlink "$link" 2> /dev/null) || continue
    case "$cwd/" in "$1"/*) return 0 ;; esac
  done
  return 1
}

git worktree prune
git worktree list --porcelain | sed -n 's/^worktree //p' | while read -r tree; do
  case "$tree" in "$clone"/.claude/worktrees/*) ;; *) continue ;; esac
  name=${tree##*/}
  if ! git merge-base --is-ancestor "$(git -C "$tree" rev-parse HEAD)" "$upstream"; then
    echo "keep $name: commits that are not in $branch"
  elif [ -n "$(git -C "$tree" status --porcelain)" ]; then
    echo "keep $name: uncommitted or untracked files"
  elif in_use "$tree"; then
    echo "keep $name: in use"
  elif [ -n "$(find "$tree" -newermt "-$idle_days days" -print -quit)" ]; then
    echo "keep $name: changed in the last $idle_days days"
  else
    old=$(git -C "$tree" branch --show-current)
    # Claude Code locks the worktree of a session. Nothing works in this one, so the lock is a leftover.
    git worktree unlock "$tree" 2> /dev/null || true
    git worktree remove "$tree"
    # -d refuses a branch with commits that are nowhere else.
    if [ -n "$old" ]; then git branch --quiet -d "$old" || true; fi
    echo "removed $name: merged"
  fi
done
