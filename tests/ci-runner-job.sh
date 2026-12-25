# The runner's program in the ci-runner test (tests/ci-runner.nix). `configure` registers, `run` is one job.
if [ "$1" = configure ]; then
  touch "$RUNNER_ROOT"/.credentials "$RUNNER_ROOT"/.credentials_rsaparams "$RUNNER_ROOT"/.runner
  mkdir -p "$RUNNER_ROOT/_diag"
  echo "registered: $*"
  exit 0
fi

check() {
  local what=$1
  shift
  if "$@" > /dev/null 2>&1; then echo "job: $what: yes"; else echo "job: $what: no"; fi
}

readable() { cat "$@"; }

check "finds a file of the last job" readable "$PWD/left-behind"
check "finds a temporary file of the last job" readable /tmp/left-behind
check "finds a process of the last job" pgrep -u "$(id -u)" -x sleep
check "reads the token" readable /var/lib/ci-runner/token
check "reads the runner's copy of the token" readable "$RUNNER_ROOT/.current-token"
check "lists the other repo's files" ls /var/lib/ci-runner/work/one /var/lib/ci-runner/work/two
check "is root through sudo" /run/wrappers/bin/sudo -n true
check "reaches loopback" curl -s --max-time 5 http://127.0.0.1:8000/
check "reaches a private address" curl -s --max-time 5 http://10.99.0.1:8000/
check "adds to the nix store" nix store add-file "$0"

echo left > "$PWD/left-behind"
echo left > /tmp/left-behind
sleep infinity &
disown
echo "job: done"
