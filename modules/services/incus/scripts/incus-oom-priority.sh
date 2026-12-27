# Tells the kernel which VMs to stop first, and which last, when the host is out of memory. Incus has a setting for it
# (limits.memory.oom_priority), but a restricted project only takes it together with raw QEMU options. Incus sets 0 at
# each start of a VM, so this runs every minute.
# Env: PRIORITIES ("instance=score ...", -1000 to 1000, higher goes first), RUN_DIR (Incus' runtime directory)

for entry in $PRIORITIES; do
  instance=${entry%%=*}
  score=${entry#*=}
  # Outside the default project its directory is <project>_<instance>. None: it runs on another member, or is off.
  pid=""
  for file in "$RUN_DIR/$instance/qemu.pid" "$RUN_DIR"/*_"$instance"/qemu.pid; do
    [[ ! -e $file ]] || pid=$(cat "$file" 2> /dev/null) || true
  done
  [[ -n $pid ]] || continue
  # A file left by a VM that died may name another process by now.
  [[ $(cat "/proc/$pid/comm" 2> /dev/null) == qemu-system-* ]] || continue
  current=$(cat "/proc/$pid/oom_score_adj" 2> /dev/null) || continue
  [[ $current == "$score" ]] && continue
  # It can stop in between.
  if echo "$score" 2> /dev/null > "/proc/$pid/oom_score_adj"; then
    echo "<5>$instance: $score"
  fi
done
