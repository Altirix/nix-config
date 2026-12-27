# Usage: firmware-fetch <git url>. Gets the default branch of every repository in the credential `repositories`, one
# "<owner>/<name> <controller>..." per line, to $STATE_DIRECTORY/copies/<name>/{commit,controllers,tree}. Only the files: `git archive` runs no hook
# and no script of a repository. One that fails keeps its last copy, the others go on, and the run fails at its end.
git_url=$1
cd "$STATE_DIRECTORY" || exit
mkdir -p git copies

# The token from the credential in git's own helper, so it is in no process' arguments and in no config file.
# shellcheck disable=SC2016 # The helper's shell expands it.
helper='!f() { echo username=x-access-token; echo "password=$(tr -d "[:space:]" < "$CREDENTIALS_DIRECTORY/token")"; }; f'

pull() {
  git -C "git/$2" -c credential.helper= -c credential.helper="$helper" \
    fetch -q --depth 1 --no-tags --force "$git_url/$1.git" HEAD:refs/heads/copy
}

get() {
  local repo=$1 name=$2 commit
  [[ -e git/$name/HEAD ]] || git init -q --bare "git/$name"
  # Twice, so that one lost connection is not an alert.
  pull "$repo" "$name" || {
    sleep 20
    pull "$repo" "$name"
  } || return
  commit=$(git -C "git/$name" rev-parse refs/heads/copy) || return
  if [[ -e copies/$name/commit && $(< "copies/$name/commit") == "$commit" ]]; then return; fi
  rm -rf "copies/.$name"
  mkdir -p "copies/.$name/tree" || return
  git -C "git/$name" archive --format=tar "$commit" | tar -x -C "copies/.$name/tree" || return
  echo "$commit" > "copies/.$name/commit"
  rm -rf "copies/$name"
  mv "copies/.$name" "copies/$name" || return
  echo "$name: ${commit:0:12}"
}

failed=0
declare -A wanted
while read -r repo controllers; do
  [[ -n $repo && $repo != \#* ]] || continue
  name=${repo#*/}
  # It becomes a directory here.
  if [[ ! $repo =~ ^[A-Za-z0-9-]+/[A-Za-z0-9_-][A-Za-z0-9._-]*$ ]]; then
    echo "$repo: not <owner>/<name>" >&2
    failed=1
    continue
  fi
  if [[ ! $controllers =~ ^[a-z0-9][a-z0-9-]*(\ +[a-z0-9][a-z0-9-]*)*$ ]]; then
    echo "$repo: no controller after it, in small letters" >&2
    failed=1
    continue
  fi
  if [[ -n ${wanted[$name]:-} ]]; then
    echo "$repo: a second repository named $name" >&2
    failed=1
    continue
  fi
  wanted[$name]=1
  if ! get "$repo" "$name" < /dev/null; then
    echo "$repo: not fetched" >&2
    failed=1
  fi
  if [[ -d copies/$name ]]; then echo "$controllers" > "copies/$name/controllers"; fi
done < <(
  tr -d '\r' < "$CREDENTIALS_DIRECTORY/repositories"
  echo
)

# Taken off the list: its releases stay in the share, nothing new comes from it.
for copy in copies/*; do
  name=${copy#copies/}
  if [[ -d $copy && -z ${wanted[$name]:-} ]]; then rm -rf "$copy" "git/$name"; fi
done
exit "$failed"
