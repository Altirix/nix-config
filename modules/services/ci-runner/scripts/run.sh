# One job: starts GitHub's runner with the just-in-time config that ci-control got for it.
repo=$(< "$CREDENTIALS_DIRECTORY/repo")
mkdir runner home
export RUNNER_ROOT=$PWD/runner HOME=$PWD/home
if [ -n "${LAB_KEEP:-}" ]; then
  export LAB_KEEP=$LAB_KEEP/${repo/\//__}
fi
echo "waits for a job of $repo"
# The runner takes its arguments from here too, and drops the variable. On the command line others could read it.
ACTIONS_RUNNER_INPUT_JITCONFIG=$(< "$CREDENTIALS_DIRECTORY/jit")
export ACTIONS_RUNNER_INPUT_JITCONFIG
cd runner || exit
exec "$1" run --startuptype service
