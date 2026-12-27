# The runner's program in the ci-runner test (tests/ci-runner.nix): takes one job from the stand-in for GitHub. What a
# job prints is in the journal.
api=http://127.0.0.1:8000
config=$(base64 -d <<< "$ACTIONS_RUNNER_INPUT_JITCONFIG")
unset ACTIONS_RUNNER_INPUT_JITCONFIG
echo '{}' > "$RUNNER_ROOT/.credentials"

job='{}'
while [ "$job" = '{}' ]; do
  sleep 1
  job=$(curl -sf --max-time 5 --json "$config" "$api/runner/take")
done
id=$(jq .id <<< "$job")
# The program of the real runner that has the job.
echo Runner.Worker > /proc/$$/comm

GITHUB_REPOSITORY=$(jq -r .repo <<< "$job")
GITHUB_EVENT_NAME=$(jq -r .event <<< "$job")
GITHUB_ACTOR=$(jq -r .actor <<< "$job")
GITHUB_TRIGGERING_ACTOR=$GITHUB_ACTOR
GITHUB_EVENT_PATH=$(mktemp)
jq '{pull_request: {head: {repo: {full_name: .head}}}}' <<< "$job" > "$GITHUB_EVENT_PATH"
export GITHUB_REPOSITORY GITHUB_EVENT_NAME GITHUB_ACTOR GITHUB_TRIGGERING_ACTOR GITHUB_EVENT_PATH

say() { echo "job $id: $*"; }

# As the real runner: a failed hook fails the job, and steps with `if: always()` run all the same.
say "hook starts"
bash -e "$ACTIONS_RUNNER_HOOK_JOB_STARTED" || say "hook failed"
say "a step runs"

check() {
  local what=$1
  shift
  if "$@" > /dev/null 2>&1; then say "$what: yes"; else say "$what: no"; fi
}

readable() { cat "$@"; }

other_job() { find /var/lib/private/ci-job -mindepth 1 -maxdepth 1 ! -name "$(basename "$(dirname "$RUNNER_ROOT")")" | grep .; }

# tail keeps a last line in memory, and zeros have no line breaks.
fill() { head -c 400M /dev/zero | tail; }

case $(jq -r .script <<< "$job") in
  look)
    say "user: $(id -un)"
    check "finds a folder of another job" other_job
    check "finds a temporary file of the last job" readable /tmp/left-behind
    check "finds a process of the last job" pgrep -x left-behind
    check "lists what ci-control handed over" ls /run/ci-runner
    check "lists the repos that keep something" ls /var/lib/ci-runner/keep
    check "is root through sudo" /run/wrappers/bin/sudo -n true
    check "starts a unit" systemctl --no-ask-password start ci-job-short@evil.service
    check "reaches loopback" curl -s --max-time 5 "$api/test/state"
    check "reaches a private address" curl -s --max-time 5 http://10.99.0.1:8000/test/state
    check "uses 400 MB" fill
    check "adds to the nix store" nix store add-file "$0"
    if [ -n "${LAB_KEEP:-}" ]; then
      check "finds what a long test kept" readable "$LAB_KEEP/state"
      check "reads what another repo kept" ls "$(dirname "$LAB_KEEP")/octocat__two"
      echo kept > "$LAB_KEEP/state"
    fi
    echo left > "$HOME/left-behind"
    echo left > /tmp/left-behind
    (echo left-behind > "/proc/$BASHPID/comm" && while :; do sleep 1; done) &
    disown
    ;;
  wait)
    # Until the test says so.
    until curl -sf --max-time 5 "$api/test/state" | jq -e '[.jobs[] | select(.script == "go")] != []' > /dev/null; do
      sleep 1
    done
    ;;
esac
say "done"
curl -sf --json "{\"id\": $id}" "$api/runner/done" > /dev/null
