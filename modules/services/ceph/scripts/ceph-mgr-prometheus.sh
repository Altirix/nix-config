# Turns on the mgr's prometheus module, on loopback. Every host's vmagent scrapes its own mgr. A standby mgr answers
# with no metrics, so only the active one's are stored, whichever host has it.
# Env: RBD_POOLS (comma-separated pools whose images get per-image metrics, may be empty)
ceph --connect-timeout 10 -s > /dev/null # fails until quorum, the unit retries

changed=0
set_option() {
  if [[ "$(ceph config get mgr "mgr/prometheus/$1")" != "$2" ]]; then
    ceph config set mgr "mgr/prometheus/$1" "$2"
    changed=1
  fi
}
set_option server_addr 127.0.0.1
# Per-daemon counters (OSD latency, ops) from the mgr, there is no ceph-exporter daemon without cephadm.
set_option exclude_perf_counters false
set_option rbd_stats_pools "$RBD_POOLS"

# The module reads its address when it starts.
if ((changed)) && ceph mgr module ls --format json | jq -e '.enabled_modules | index("prometheus")' > /dev/null; then
  ceph mgr module disable prometheus
fi
ceph mgr module enable prometheus
