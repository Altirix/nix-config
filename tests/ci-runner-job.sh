# The runner's program in the ci-runner test (tests/ci-runner.nix). `configure` registers, `run` is one job.
if [ "$1" = configure ]; then
  touch "$RUNNER_ROOT"/.credentials "$RUNNER_ROOT"/.credentials_rsaparams
  # The repo, from --url https://github.com/<owner>/<repo>.
  grep -oE 'octocat/[a-z-]+' <<< "$*" > "$RUNNER_ROOT"/.runner
  mkdir -p "$RUNNER_ROOT/_diag"
  echo "registered: $*"
  exit 0
fi

case $(cat "$RUNNER_ROOT/.runner") in
  # No job comes.
  */idle) exec sleep infinity ;;
  # One job until the test says it may end.
  */slow) exec Runner.Worker ;;
esac

# What GitHub sends with a job: one of the repo's own branch, or for octocat/open-fork and open-target of a fork.
GITHUB_REPOSITORY=$(cat "$RUNNER_ROOT/.runner")
GITHUB_EVENT_NAME=pull_request
GITHUB_EVENT_PATH=$(mktemp)
head=$GITHUB_REPOSITORY
case $GITHUB_REPOSITORY in
  */open-fork) head=mallory/open-fork ;;
  */open-target) GITHUB_EVENT_NAME=pull_request_target ;;
esac
echo "{\"pull_request\": {\"head\": {\"repo\": {\"full_name\": \"$head\"}}}}" > "$GITHUB_EVENT_PATH"
export GITHUB_REPOSITORY GITHUB_EVENT_NAME GITHUB_EVENT_PATH

# As the real runner: a failed hook fails the job, and steps with `if: always()` run all the same.
echo "job: hook starts"
bash -e "$ACTIONS_RUNNER_HOOK_JOB_STARTED" || echo "job: hook failed"
echo "job: a step runs"

check() {
  local what=$1
  shift
  if "$@" > /dev/null 2>&1; then echo "job: $what: yes"; else echo "job: $what: no"; fi
}

readable() { cat "$@"; }

# tail keeps a last line in memory, and zeros have no line breaks.
fill() { head -c 400M /dev/zero | tail; }

check "finds a file of the last job" readable "$PWD/left-behind"
check "finds a temporary file of the last job" readable /tmp/left-behind
check "finds a process of the last job" pgrep -u "$(id -u)" -x sleep
check "reads the token" readable /var/lib/ci-runner/token
check "reads the runner's copy of the token" readable "$RUNNER_ROOT/.current-token"
check "lists the other repo's files" ls /var/lib/ci-runner/work/one /var/lib/ci-runner/work/two
check "is root through sudo" /run/wrappers/bin/sudo -n true
check "reaches loopback" curl -s --max-time 5 http://127.0.0.1:8000/
check "reaches a private address" curl -s --max-time 5 http://10.99.0.1:8000/
# Only repo one has a limit in the test, 300 MB. Its runner for long tests has 1 GB.
if [ "$GITHUB_REPOSITORY" = octocat/one ]; then
  check "uses 400 MB" fill
fi
if [ -n "${LAB_KEEP:-}" ]; then
  check "finds what a long test kept" readable "$LAB_KEEP/state"
  echo kept > "$LAB_KEEP/state"
fi
check "adds to the nix store" nix store add-file "$0"

echo left > "$PWD/left-behind"
echo left > /tmp/left-behind
sleep infinity &
disown
echo "job: done"
