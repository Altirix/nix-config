# Usage: ci-runner-check-repo <private|public> <api url> <owner/repo> <token file>. Runs as root before a runner
# registers, so before each job. Fails unless the repo is what this VM is for, and for a public one unless every
# outsider's run waits for an approval.
kind=$1
api=$2
repo=$3
token_file=$4

# The token from a file descriptor, so it is in no process' arguments.
get() {
  curl -fsS --max-time 30 --retry 3 \
    -H @<(printf 'Authorization: Bearer %s\n' "$(tr -d '[:space:]' < "$token_file")") \
    -H 'Accept: application/vnd.github+json' "$api/repos/$repo$1"
}

private=$(get "" | jq -r .private)
case $kind:$private in
  private:true) ;;
  public:false)
    policy=$(get /actions/permissions/fork-pr-contributor-approval | jq -r .approval_policy)
    if [ "$policy" != all_external_contributors ]; then
      echo "$repo runs some outsiders' pull requests without approval ($policy), no runner for it" >&2
      exit 1
    fi
    ;;
  *)
    echo "$repo is not $kind, no runner for it" >&2
    exit 1
    ;;
esac
