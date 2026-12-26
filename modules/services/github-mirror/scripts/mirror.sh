# Usage: github-mirror <api url> <git url> <directory>. Copies every repo that the token's owner has on GitHub, each to
# <directory>/<name>.git. Fails when one of them did, after all the others. A copy whose repo is not on GitHub any more
# stays as it is.
api=$1
git_url=$2
dir=$3

token=$(tr -d '[:space:]' < "$CREDENTIALS_DIRECTORY/token")

# The token from a file descriptor, so it is in no process' arguments.
get() {
  curl -fsS --max-time 60 --retry 3 -H @<(printf 'Authorization: Bearer %s\n' "$token") \
    -H 'Accept: application/vnd.github+json' "$api$1"
}

# The whole list first: a page that fails is a failed run, not a shorter list.
repos=
page=1
while :; do
  answer=$(get "/user/repos?affiliation=owner&sort=full_name&per_page=100&page=$page")
  lines=$(jq -r '.[] | [.full_name, .default_branch] | @tsv' <<< "$answer")
  [[ -n $lines ]] || break
  repos+=$lines$'\n'
  page=$((page + 1))
done
if [[ -z $repos ]]; then
  echo "GitHub lists no repo for this token" >&2
  exit 1
fi

declare -A listed
failed=0
while IFS=$'\t' read -r repo branch; do
  [[ -n $repo ]] || continue
  name=${repo#*/}
  # It becomes a directory here.
  if [[ ! $name =~ ^[A-Za-z0-9._-]+$ || $name == . || $name == .. ]]; then
    echo "$repo: not a name for a directory" >&2
    failed=1
    continue
  fi
  listed["$name.git"]=1
  # A process of its own, so that an error in it ends it and not this loop.
  if ! github-mirror-repo "$git_url/$repo.git" "$dir/$name.git" "$branch" < /dev/null; then
    echo "$repo: not copied" >&2
    failed=1
  fi
done <<< "$repos"
echo "${#listed[@]} repos on GitHub"

for copy in "$dir"/*.git; do
  if [[ -d $copy && -z ${listed[${copy##*/}]:-} ]]; then
    echo "${copy##*/}: not on GitHub or not for this token, the copy stays"
  fi
done

exit "$failed"
