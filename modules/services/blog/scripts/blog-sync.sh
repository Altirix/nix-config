# Takes the newest build of the site from its git branch, when there is one that isn't served yet.
#   blog-sync <repository url> <branch>
# In $STATE_DIRECTORY: repo.git, releases/<commit>/ with the last two builds, and `current`, a link to the served one.
url=$1
branch=$2
cd "$STATE_DIRECTORY" || exit

commit=$(git ls-remote --exit-code "$url" "refs/heads/$branch" | cut -f1)
served=$(readlink current || true)
if [ "$served" = "releases/$commit" ]; then
  exit 0
fi

[ -d repo.git ] || git init --quiet --bare repo.git
git -C repo.git fetch --quiet --depth 1 "$url" "refs/heads/$branch"
# The branch may have moved since ls-remote.
commit=$(git -C repo.git rev-parse FETCH_HEAD)

rm -rf incoming
mkdir -p incoming releases
git -C repo.git archive "$commit" | tar -x -C incoming
if [ ! -s incoming/index.html ]; then
  echo "$commit has no index.html, still serving ${served:-nothing}" >&2
  exit 1
fi
rm -rf "releases/$commit"
mv incoming "releases/$commit"

# In one step, so a visitor gets the old site or the new one.
ln -sfn "releases/$commit" next
mv -T next current
echo "serving $commit"

# Keep the build before this one too.
for old in releases/*; do
  if [ "$old" != "releases/$commit" ] && [ "$old" != "$served" ]; then
    rm -rf "$old"
  fi
done
git -C repo.git gc --quiet --prune=now
