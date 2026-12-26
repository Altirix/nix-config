# Usage: ci-runner-refresh-idle <runner>... Runs after a switch that changed a runner. An idle one starts again with the
# new config. A busy one is left alone: it takes one job, so systemd starts it with the new config when that job ends.
for name in "$@"; do
  # The runner starts this program for a job, and it ends with the job.
  if pgrep -u "ci-$name" -f 'Runner\.Worker' > /dev/null; then
    echo "$name has a job, it changes when that ends"
  else
    # Not waited for: the runners start after this service.
    systemctl try-restart --no-block "github-runner-$name.service"
  fi
done
