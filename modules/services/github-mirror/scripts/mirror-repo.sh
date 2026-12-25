# Usage: github-mirror-repo <url> <copy> <default branch>. Brings a bare copy of a repo to what GitHub has. What GitHub
# deleted or replaced since the last run stays under refs/old/<time>/, so nothing that was copied once is lost.
url=$1
copy=$2
branch=$3

if [[ ! -e $copy/HEAD ]]; then
  git init -q --bare "$copy"
fi
cd "$copy" || exit

# Next to the copy's own branches at first, so the old ones are still there to compare with.
# shellcheck disable=SC2016 # The helper's shell expands it.
git -c credential.helper= \
  -c credential.helper='!f() { echo username=x-access-token; echo "password=$(tr -d "[:space:]" < "$CREDENTIALS_DIRECTORY/token")"; }; f' \
  fetch -q --prune --no-tags --no-write-fetch-head "$url" \
  '+refs/heads/*:refs/incoming/heads/*' '+refs/tags/*:refs/incoming/tags/*'

old=refs/old/$(date -u +%Y%m%dT%H%M%SZ)
keep=$(
  git for-each-ref --format='%(objectname) %(refname)' refs/heads refs/tags | while read -r was ref; do
    now=$(git rev-parse -q --verify "refs/incoming/${ref#refs/}" || true)
    if [[ $was == "$now" ]]; then continue; fi
    # A branch that only got new commits still has the old ones.
    if [[ -n $now && $ref == refs/heads/* ]] && git merge-base --is-ancestor "$was" "$now"; then continue; fi
    echo "create $old/${ref#refs/} $was"
  done
)
if [[ -n $keep ]]; then
  git update-ref --stdin <<< "$keep"
  echo "${copy##*/}: deleted or replaced on GitHub, kept here:"
  echo "${keep//create /  }"
fi

git fetch -q --prune --no-tags --no-write-fetch-head . \
  '+refs/incoming/heads/*:refs/heads/*' '+refs/incoming/tags/*:refs/tags/*'
git symbolic-ref HEAD "refs/heads/$branch"

# The files themselves are on GitHub's LFS server, git only has pointers to them.
if git grep -q filter=lfs HEAD -- .gitattributes '*/.gitattributes' 2> /dev/null; then
  echo "${copy##*/}: uses Git LFS, its large files are NOT copied"
fi
