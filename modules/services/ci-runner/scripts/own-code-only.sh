# The runner's job started hook: runs before anything a workflow says, and no workflow can turn it off or change it.
# Only a job from the repo's own branches passes, started by one of the accounts in "$@". ci-control starts no runner
# for other jobs, but GitHub gives a waiting runner any job of its repo with the same label.
#
# Failing is not enough: the runner still runs the steps with `if: always()`. So this kills the runner, which is every
# process of this user.
stop() {
  logger -t ci-runner "refused a job of ${GITHUB_REPOSITORY:-?}: ${GITHUB_EVENT_NAME:-?} by ${GITHUB_ACTOR:-?}, not from its own branches or accounts" || true
  kill -KILL -- -1
}
# Whatever goes wrong below also stops the runner.
trap stop EXIT

own_code() {
  case ${GITHUB_EVENT_NAME:-} in
    # These need write access to the repo.
    push | workflow_dispatch | schedule) ;;
    pull_request)
      jq -e --arg repo "${GITHUB_REPOSITORY:-}" \
        '$repo != "" and .pull_request.head.repo.full_name == $repo' "${GITHUB_EVENT_PATH:-}" > /dev/null
      ;;
    # Among them pull_request_target, issue_comment and workflow_run, which an outsider can set off.
    *) return 1 ;;
  esac
}

own_account() {
  local who=$1 author
  shift
  for author; do
    if [ -n "$who" ] && [ "$who" = "$author" ]; then return 0; fi
  done
  return 1
}

# Who started the run, and who started it again.
if own_code && own_account "${GITHUB_ACTOR:-}" "$@" && own_account "${GITHUB_TRIGGERING_ACTOR:-}" "$@"; then
  trap - EXIT
fi
