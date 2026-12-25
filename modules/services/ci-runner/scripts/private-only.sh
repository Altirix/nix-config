# Usage: ci-runner-private-only <api url> <owner/repo> <token file>. Runs as root before a runner registers, so before
# each job. Fails unless GitHub says the repo is private: anyone can send a public one a pull request with code to run.
api=$1
repo=$2
token_file=$3

# From a file descriptor, so the token is in no process' arguments.
private=$(curl -fsS --max-time 30 --retry 3 \
  -H @<(printf 'Authorization: Bearer %s\n' "$(tr -d '[:space:]' < "$token_file")") \
  -H 'Accept: application/vnd.github+json' \
  "$api/repos/$repo" | jq -r .private)

if [ "$private" != true ]; then
  echo "$repo is not private, no runner for it" >&2
  exit 1
fi
