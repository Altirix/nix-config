# The runner's job started hook: runs before anything a workflow says, and no workflow can turn it off or change it.
# Only code from the repo's own branches passes. A pull request from a fork brings its own workflow, so nothing in the
# workflow file can stop it.
#
# Failing is not enough: the runner still runs the steps with `if: always()`. So this kills the runner, which is every
# process of this user, and systemd starts a new one.
stop() {
  logger -t ci-runner "refused a job of ${GITHUB_REPOSITORY:-?}: ${GITHUB_EVENT_NAME:-?}, not from its own branches" || true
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

if own_code; then
  trap - EXIT
fi
