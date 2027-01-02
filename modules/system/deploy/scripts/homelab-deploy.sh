# homelab-deploy: switch hosts of this flake, check them and roll back what fails; report what each host runs.
# README.md (Install and deploy) has the how-to. Wrapped by ../package.nix, which adds set -euo pipefail.
#
# A switch goes:
#  1. build the host's closure, on the deploy box (copied over) or on the host itself (homelab.deploy.buildOnTarget),
#  2. arm a transient systemd timer on the host that switches back to what was running unless the deploy confirms
#     in time, so a host the switch cut off (network, ssh) comes back on its own,
#  3. set the system profile and run switch-to-configuration in a transient unit, which keeps going if ssh drops,
#  4. wait for systemd to settle and compare the failed units with those failed before the switch,
#  5. stop the timer if nothing new failed, else show the new failures and switch back right away.
#
# Between 1 and 2 it locks every host of the run (lock_script): no other deploy, from another box or from the deployment
# page, changes one of them meanwhile. The lock is a file on the host, so the two need to know nothing of each other.

usage() {
  cat << 'EOF'
usage: homelab-deploy [--flake REF] switch [options] HOST... [-- NIX_ARGS...]
       homelab-deploy [--flake REF] status [--rev REV] [--no-fetch] [-- NIX_ARGS...]
       homelab-deploy activate [options] USER@ADDRESS TOPLEVEL
       homelab-deploy lock --lock-id ID --for S [--also ADDRESS]... ADDRESS...
       homelab-deploy unlock [--lock-id ID] ADDRESS...
       homelab-deploy [--flake REF] host-keys

switch    build HOST's closure, switch it, check it, roll back on failure. Several hosts go one at a time, in the
          order given, and the first failure stops the rest. Hosts with homelab.deploy.alone (the hypervisors) only
          go on their own.
status    every deployable host's configuration revision against origin/main (fetched first) or REV.
activate  steps 2-5 above for a closure already built, on any NixOS host (used by the VM test).
lock      keep other deploys off the hosts for S seconds, all of them or none. --also: one that may be unreachable.
unlock    end that. Without --lock-id also a lock that somebody else left behind.
host-keys the keys of the hosts as this box knows them, for modules/system/deploy/host-keys.json. It asks no host.

options (switch, activate):
  --keep-failed         report failed units but keep the new generation (unreachable hosts still roll back)
  --rollback-after S    seconds until the host rolls itself back unless confirmed (default: the host's
                        homelab.deploy.rollbackAfter, 300 for activate)
  --settle-timeout S    seconds to wait for systemd's job queue to empty (default: homelab.deploy.settleTimeout, 120)
  --hold S              seconds to keep watching for late failures once settled (default 10)
  --lock-id ID          the hosts are locked with this id already, by the caller, who unlocks them too

--flake defaults to the current directory. Arguments after -- go to nix (--override-input, --show-trace ...).
HOMELAB_DEPLOY_USER is the ssh user, admin by default. HOMELAB_DEPLOY_WHO is what others read who find a host locked.
HOMELAB_DEPLOY_STRICT=1 refuses a host whose key is not known. A host with homelab.deploy.hostKey must have that key.

exit: 0 deployed and healthy (status: every host up to date), 1 failed and back on the previous generation, or
nothing changed (a host is locked; status: a host differs or is unreachable), 2 failed and the rollback is not confirmed, 64 usage.
EOF
}

user=${HOMELAB_DEPLOY_USER:-admin}
flake=.
nix_args=()
keep_failed=0
rollback_after=
settle_timeout=
hold=10
lock_id=
lock_for=
also=()
who=${HOMELAB_DEPLOY_WHO:-$(id -un)@$(uname -n)}
journal_lines=30
# Confirm at least this long before the host's own rollback would fire.
margin=30
# How long to keep trying to reach a host that went quiet, after its own rollback should have run.
grace=180
unit=homelab-deploy-rollback
# BatchMode leaves ssh no prompt, so a host it has never seen would fail ("Host key verification failed"): accept-new
# keeps the key of a host it meets for the first time, and still refuses one whose key has changed.
ssh_opts=(-o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5 -o ServerAliveCountMax=3
  -o "StrictHostKeyChecking=$([[ ${HOMELAB_DEPLOY_STRICT:-} == 1 ]] && echo yes || echo accept-new)")

scratch=$(mktemp -d)
held=()
# shellcheck disable=SC2329 # the trap calls it
finish() {
  local rc=$? address
  trap - EXIT
  for address in "${held[@]}"; do unlock "$address" "$lock_id" || log "$address: it stays locked, homelab-deploy unlock $address"; done
  rm -rf "$scratch"
  exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# ssh_for DEST: sets `opts`. A host whose key the flake has (`pin`) is known by that key alone.
opts=()
ssh_for() {
  local address=${1#*@}
  opts=("${ssh_opts[@]}")
  if [[ -e $scratch/key-$address ]]; then
    opts=(-o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$scratch/key-$address" -o GlobalKnownHostsFile=/dev/null
      -o "HostKeyAlias=$address" "${ssh_opts[@]}")
  fi
}

# pin ADDRESS KEY, nothing without a key.
pin() { [[ -z $2 ]] || printf '%s %s\n' "$1" "$2" > "$scratch/key-$1"; }

log() { printf '%s\n' "$*" >&2; }
usage_error() {
  log "homelab-deploy: $*"
  usage >&2
  exit 64
}

# Runs a command on the host, its arguments quoted for the remote shell.
remote() {
  local dest=$1
  shift
  ssh_for "$dest"
  ssh -n "${opts[@]}" "$dest" -- "$(printf '%q ' "$@")"
}

reachable() {
  ssh_for "$1"
  ssh -n -o ConnectTimeout=5 "${opts[@]}" "$1" true 2> /dev/null
}

# Runs on the host as root: a lock is three lines, whose it is, until when, and who that is for people. It ends by itself,
# so a deploy box that dies in the middle does not lock a host for ever, and a restart of the host ends it too.
# shellcheck disable=SC2016 # expanded by bash on the host
lock_script='# homelab-deploy: lock
f=/run/homelab-deploy.lock now=$(date +%s)
exec 9> "$f.flock" && flock -w 10 9 || exit 1
if [ -s "$f" ]; then
  { read -r id; read -r until; read -r who; } < "$f"
  if [ "$id" != "$1" ] && [ "$until" -gt "$now" ]; then
    echo "$who, until $(date -d "@$until" +%H:%M)"
    exit 75
  fi
fi
printf "%s\n%s\n%s\n" "$1" "$((now + $2))" "$3" > "$f"'
# shellcheck disable=SC2016
unlock_script='# homelab-deploy: unlock
f=/run/homelab-deploy.lock
exec 9> "$f.flock" && flock -w 10 9 || exit 1
[ -s "$f" ] || exit 0
read -r id < "$f"
[ -n "$1" ] && [ "$id" != "$1" ] || rm -f "$f"'

unlock() { remote "$user@$1" sudo bash -c "$unlock_script" homelab-deploy "$2"; }

# lock MUST SECONDS ADDRESS: MUST 0 goes on without a host that does not answer.
lock() {
  local rc=0 by
  by=$(remote "$user@$3" sudo bash -c "$lock_script" homelab-deploy "$lock_id" "$2" "$who") || rc=$?
  case $rc in
    0) held+=("$3") ;;
    75)
      log "$3: another deploy is on, nothing changed: $by"
      return 1
      ;;
    *)
      if (($1)); then
        log "$3: can't lock it, nothing changed"
        return 1
      fi
      log "$3: does not answer, so it is not locked"
      ;;
  esac
}

# Waits until the host answers over ssh, false once the deadline (epoch seconds) has passed.
wait_reachable() {
  local dest=$1 deadline=$2
  until reachable "$dest"; do
    (($(date +%s) < deadline)) || return 1
    sleep 5
  done
}

failed_units() {
  local out
  out=$(remote "$1" systemctl list-units --failed --plain --no-legend --full) || return 1
  awk '{print $1}' <<< "$out" | sort -u | sed '/^$/d'
}

# Switches the host back to `prev`, the same command the timer runs: its own nix-env and switch-to-configuration.
# shellcheck disable=SC2016 # expanded by bash on the host
rollback_script='p=$1; "$p/sw/bin/nix-env" -p /nix/var/nix/profiles/system --set "$p" && exec "$p/bin/switch-to-configuration" switch'

rollback() {
  local dest=$1 prev=$2 current
  log "$dest: rolling back to $prev"
  remote "$dest" sudo systemctl stop "$unit.timer" 2> /dev/null || true
  remote "$dest" sudo systemd-run --quiet --collect --no-ask-password --pipe --service-type=exec --unit="$unit-now" \
    "$prev/sw/bin/bash" -c "$rollback_script" "$unit" "$prev" || log "$dest: switching back reported errors"
  current=$(remote "$dest" readlink -f /run/current-system) || current=
  if [[ $current != "$prev" ]]; then
    log "$dest: ROLLBACK NOT CONFIRMED, running ${current:-unknown}"
    return 2
  fi
  log "$dest: back on $prev"
}

# Shows each unit's state and its last journal lines.
show_failures() {
  local dest=$1 u
  shift
  for u in "$@"; do
    log "---- $u"
    remote "$dest" systemctl status --no-pager --lines=0 "$u" >&2 || true
    remote "$dest" sudo journalctl -b --no-pager -n "$journal_lines" -u "$u" >&2 || true
  done
}

# Failed units the bad generation added and the previous one doesn't have would stay listed as failed (not-found)
# after the rollback and hide the next deploy's own failures, so their failed state is cleared.
forget_units() {
  local dest=$1 u
  shift
  for u in "$@"; do
    if [[ $(remote "$dest" systemctl show -P LoadState "$u") == not-found ]]; then
      remote "$dest" sudo systemctl reset-failed "$u" || true
    fi
  done
}

# Waits for systemd to finish starting and its job queue to empty, false at the deadline.
settle() {
  local dest=$1 deadline=$2 left jobs
  left=$((deadline - $(date +%s)))
  ((left > 0)) || return 1
  # Prints running or degraded once startup is done, either is settled here: failures are judged by unit.
  remote "$dest" timeout "$left" systemctl is-system-running --wait > /dev/null || true
  while :; do
    jobs=$(remote "$dest" systemctl list-jobs --no-legend --plain | wc -l) || jobs=unknown
    [[ $jobs == 0 ]] && return 0
    (($(date +%s) < deadline)) || return 1
    sleep 3
  done
}

# activate DEST TOPLEVEL ROLLBACK_AFTER SETTLE_TIMEOUT
# Called as `activate ... || rc=$?`, where set -e doesn't apply, so every step checks its own result.
activate() {
  local dest=$1 new=$2 after=$3 settle_for=$4
  local prev before after_failed new_failed start deadline settled rc=0 current

  # A host that built its own closure (buildOnTarget) has it already, and this box doesn't.
  if remote "$dest" nix-store --check-validity "$new" 2> /dev/null; then
    log "$dest: has $new"
  else
    log "$dest: copying $new"
    # Unsigned paths built here, which nix only accepts from a trusted user (admin is, through wheel).
    ssh_for "$dest"
    if ! NIX_SSHOPTS="${opts[*]}" nix copy --no-check-sigs --to "ssh-ng://$dest" "$new"; then
      log "$dest: copying failed, nothing changed"
      return 1
    fi
  fi

  if ! prev=$(remote "$dest" readlink -f /run/current-system) || [[ -z $prev ]]; then
    log "$dest: can't read its current system, nothing changed"
    return 1
  fi
  if ! remote "$dest" test -x "$prev/sw/bin/nix-env" -a -x "$prev/bin/switch-to-configuration"; then
    log "$dest: $prev has no nix-env or switch-to-configuration to roll back with, nothing changed"
    return 1
  fi
  if ! before=$(failed_units "$dest"); then
    log "$dest: can't list its failed units, nothing changed"
    return 1
  fi
  [[ -z $before ]] || log "$dest: already failed before the switch, not counted: ${before//$'\n'/ }"

  # Leftovers of an earlier deploy would refuse the unit name.
  remote "$dest" sudo systemctl stop "$unit.timer" "$unit.service" 2> /dev/null || true
  remote "$dest" sudo systemctl reset-failed "$unit.service" "$unit-now.service" homelab-deploy-switch.service \
    2> /dev/null || true

  start=$(date +%s)
  deadline=$((start + after - margin))
  if ! remote "$dest" sudo systemd-run --quiet --unit="$unit" \
    --description="homelab-deploy: switch back to $prev unless the deploy confirms" \
    --on-active="${after}s" --timer-property=AccuracySec=1s \
    "$prev/sw/bin/bash" -c "$rollback_script" "$unit" "$prev"; then
    log "$dest: can't arm the rollback timer, nothing changed"
    return 1
  fi
  log "$dest: switching from $prev, it switches back on its own in ${after}s unless confirmed"

  remote "$dest" sudo nix-env -p /nix/var/nix/profiles/system --set "$new" || rc=$?
  if ((rc == 0)); then
    remote "$dest" sudo systemd-run --quiet --collect --no-ask-password --pipe --service-type=exec \
      --unit=homelab-deploy-switch "$new/bin/switch-to-configuration" switch || rc=$?
  fi
  case $rc in
    0) ;;
    255) log "$dest: ssh dropped during the switch, it carries on in its own unit" ;;
    *) log "$dest: the switch failed (exit $rc)" ;;
  esac

  if ! wait_reachable "$dest" "$deadline"; then
    log "$dest: unreachable after the switch, it switches back on its own at $(date -d "@$((start + after))" +%T)"
    if ! wait_reachable "$dest" $((start + after + grace)); then
      log "$dest: STILL UNREACHABLE, rollback not confirmed: check it from its console"
      return 2
    fi
    sleep 5
    current=$(remote "$dest" readlink -f /run/current-system) || current=
    if [[ $current == "$prev" ]]; then
      log "$dest: reachable again, it rolled itself back to $prev"
      return 1
    fi
    rollback "$dest" "$prev" || return $?
    return 1
  fi

  settled=1
  local settle_by=$(($(date +%s) + settle_for))
  settle "$dest" $((settle_by > deadline ? deadline : settle_by)) || settled=0
  if ((settled)); then
    sleep "$hold"
  else
    log "$dest: systemd did not settle, jobs still queued:"
    remote "$dest" systemctl list-jobs --no-pager >&2 || true
  fi
  if ! after_failed=$(failed_units "$dest"); then
    log "$dest: can't list its failed units after the switch"
    settled=0
  fi
  new_failed=$(comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$after_failed") | sed '/^$/d')

  if ((rc == 0 || rc == 255)) && ((settled)) && [[ -z $new_failed ]]; then
    if ! remote "$dest" sudo systemctl stop "$unit.timer"; then
      log "$dest: can't stop the rollback timer, it switches back on its own at $(date -d "@$((start + after))" +%T)"
      return 2
    fi
    if remote "$dest" systemctl is-active --quiet "$unit.service"; then
      log "$dest: its own rollback started before the confirmation, waiting for it"
      while remote "$dest" systemctl is-active --quiet "$unit.service"; do sleep 3; done
    fi
    current=$(remote "$dest" readlink -f /run/current-system) || current=
    if [[ $current != "$new" ]]; then
      log "$dest: confirmed too late, it is back on $current"
      return 1
    fi
    log "$dest: ok, running $new"
    return 0
  fi

  if [[ -n $new_failed ]]; then
    log "$dest: failed after the switch: ${new_failed//$'\n'/ }"
    # shellcheck disable=SC2086 # unit names have no spaces
    show_failures "$dest" $new_failed
  fi
  if ((keep_failed)); then
    remote "$dest" sudo systemctl stop "$unit.timer" || true
    log "$dest: --keep-failed, staying on $new"
    return 1
  fi
  rollback "$dest" "$prev" || return $?
  # shellcheck disable=SC2086
  forget_units "$dest" $new_failed
  return 1
}

# The host's homelab.deploy settings as JSON.
host_info() {
  nix eval --json "${nix_args[@]}" "$flake#nixosConfigurations.\"$1\".config.homelab.deploy"
}

# Builds the host's closure, on the host itself when it builds its own, and prints the toplevel's store path.
build() {
  local name=$1 dest=$2 on_target=$3 attr drv
  attr="$flake#nixosConfigurations.\"$name\".config.system.build.toplevel"
  if [[ $on_target == true ]]; then
    # What nixos-rebuild --build-host does: evaluate here, build there.
    drv=$(nix eval --raw "${nix_args[@]}" "$attr.drvPath")
    log "$name: building on $dest"
    ssh_for "$dest"
    NIX_SSHOPTS="${opts[*]}" nix copy --no-check-sigs --derivation --to "ssh-ng://$dest" "$drv"
    remote "$dest" nix-store --realise "$drv" | tail -n 1
  else
    log "$name: building"
    nix build --no-link --print-out-paths "${nix_args[@]}" "$attr"
  fi
}

# Every host that is deployed alone, with where it is and its key.
# shellcheck disable=SC2016 # Nix's ${}
alone_expr='cs: builtins.filter (d: d.alone && d.host != null) (map (n: let d = cs.${n}.config.homelab.deploy or { }; in {
  alone = d.alone or false;
  host = d.host or null;
  hostKey = d.hostKey or null;
}) (builtins.attrNames cs))'

# Locks the hosts of a run, and those in `also` that answer. `finish` unlocks them.
lock_all() {
  local secs=$1 address
  shift
  [[ -z $lock_id ]] || return 0
  lock_id=$(cat /proc/sys/kernel/random/uuid)
  for address in "$@"; do lock 1 "$secs" "$address" || exit 1; done
  for address in "${also[@]}"; do lock 0 "$secs" "$address" || exit 1; done
}

cmd_lock() {
  local address
  [[ -n $lock_id && $lock_for =~ ^[0-9]+$ ]] || usage_error "lock needs --lock-id and --for"
  (($# > 0)) || usage_error "lock: no address given"
  for address in "$@"; do lock 1 "$lock_for" "$address" || exit 1; done
  for address in "${also[@]}"; do lock 0 "$lock_for" "$address" || exit 1; done
  held=() # they stay locked
}

cmd_unlock() {
  local address rc=0
  (($# > 0)) || usage_error "unlock: no address given"
  for address in "$@"; do unlock "$address" "$lock_id" || rc=1; done
  exit "$rc"
}

# What ~/.ssh/known_hosts has for each deployable host. A key that differs from the one in the flake is not taken over.
cmd_host_keys() {
  local targets name host pinned key all='{}' rc=0
  # shellcheck disable=SC2016 # Nix's ${}
  targets=$(nix eval --json "${nix_args[@]}" "$flake#nixosConfigurations" \
    --apply 'cs: builtins.mapAttrs (_: c: let d = c.config.homelab.deploy or { }; in { host = d.host or null; hostKey = d.hostKey or null; }) cs')
  while IFS=$'\t' read -r name host pinned; do
    key=$(ssh-keygen -F "$host" 2> /dev/null | awk '$2 == "ssh-ed25519" { print $2, $3; exit }') || key=
    if [[ -z $key && -z $pinned ]]; then
      log "$name: this box does not know $host yet, connect to it once: ssh $user@$host true"
      rc=1
    elif [[ -n $key && -n $pinned && $key != "$pinned" ]]; then
      log "$name: this box knows another key than the flake has, the flake's stays"
      rc=1
    fi
    [[ -z ${pinned:-$key} ]] || all=$(jq --arg n "$name" --arg k "${pinned:-$key}" '.[$n] = $k' <<< "$all")
  done < <(jq -r 'to_entries[] | select(.value.host != null) | [.key, .value.host, .value.hostKey // ""] | @tsv' <<< "$targets")
  jq -S . <<< "$all"
  exit "$rc"
}

cmd_switch() {
  local -a hosts=() dests=() tops=() afters=() settles=()
  local name info host top i rc peers peer secs=0 locks=()
  (($# > 0)) || usage_error "switch: no host given"
  # Everything is built before anything is switched, so a host that doesn't build stops the run untouched.
  for name in "$@"; do
    info=$(host_info "$name")
    host=$(jq -r '.host // empty' <<< "$info")
    [[ -n $host ]] || usage_error "$name has no homelab.deploy.host, nothing to deploy it to"
    if (($# > 1)) && [[ $(jq -r .alone <<< "$info") == true ]]; then
      usage_error "$name is deployed alone (homelab.deploy.alone), run it on its own"
    fi
    pin "$host" "$(jq -r '.hostKey // empty' <<< "$info")"
    # The hypervisors carry Ceph together: while one switches, no other may.
    if [[ $(jq -r .alone <<< "$info") == true ]]; then
      peers=$(nix eval --json "${nix_args[@]}" "$flake#nixosConfigurations" --apply "$alone_expr")
      while read -r peer; do
        pin "$(jq -r .host <<< "$peer")" "$(jq -r '.hostKey // empty' <<< "$peer")"
        [[ $(jq -r .host <<< "$peer") == "$host" ]] || also+=("$(jq -r .host <<< "$peer")")
      done < <(jq -c '.[]' <<< "$peers")
    fi
    locks+=("$host")
    hosts+=("$name")
    dests+=("$user@$host")
    afters+=("${rollback_after:-$(jq -r .rollbackAfter <<< "$info")}")
    settles+=("${settle_timeout:-$(jq -r .settleTimeout <<< "$info")}")
    top=$(build "$name" "$user@$host" "$(jq -r .buildOnTarget <<< "$info")")
    tops+=("$top")
    # The switch, its rollback and the wait for it, and the copy before them.
    secs=$((secs + afters[-1] + grace + 1800))
  done
  lock_all "$secs" "${locks[@]}"
  for i in "${!hosts[@]}"; do
    rc=0
    activate "${dests[i]}" "${tops[i]}" "${afters[i]}" "${settles[i]}" || rc=$?
    if ((rc != 0)); then
      ((i + 1 == ${#hosts[@]})) || log "stopping, not deployed: ${hosts[*]:i+1}"
      exit "$rc"
    fi
  done
}

cmd_activate() {
  (($# == 2)) || usage_error "activate takes USER@ADDRESS and TOPLEVEL"
  local rc=0
  lock_all $((${rollback_after:-300} + grace + 1800)) "${1#*@}"
  activate "$1" "$2" "${rollback_after:-300}" "${settle_timeout:-120}" || rc=$?
  exit "$rc"
}

# Where the configuration revision `rev` stands against `target`.
classify() {
  local rev=$1 target=$2 base dirty="" behind ahead state
  base=${rev%-dirty}
  [[ $base == "$rev" ]] || dirty=1
  if ! git -C "$repo" cat-file -e "$base^{commit}" 2> /dev/null; then
    echo "${dirty:+dirty, }unknown commit (not in this clone)"
    return
  fi
  behind=$(git -C "$repo" rev-list --count "$base..$target")
  ahead=$(git -C "$repo" rev-list --count "$target..$base")
  if ((behind == 0 && ahead == 0)); then
    state="up to date"
  elif ((ahead == 0)); then
    state="behind $behind"
  elif ((behind == 0)); then
    state="ahead $ahead (not on $target_name)"
  else
    state="diverged, $ahead ahead and $behind behind"
  fi
  if [[ -n $dirty ]]; then echo "dirty (its commit: $state)"; else echo "$state"; fi
}

cmd_status() {
  local rev="" fetch=1 target targets name host key out rc state all_ok=1 tmp=$scratch
  while (($# > 0)); do
    case $1 in
      --rev)
        rev=${2:?--rev needs a revision}
        shift 2
        ;;
      --no-fetch)
        fetch=0
        shift
        ;;
      *) usage_error "status: unknown argument $1" ;;
    esac
  done
  # The checkout behind --flake, for comparing commits.
  repo=${flake%%\?*}
  repo=${repo#path:}
  repo=${repo#git+file://}
  if [[ -z $rev ]]; then
    ((fetch == 0)) || git -C "$repo" fetch --quiet origin main
    rev=origin/main
  fi
  target_name=$rev
  target=$(git -C "$repo" rev-parse --verify "$rev^{commit}")

  targets=$(nix eval --json "${nix_args[@]}" "$flake#nixosConfigurations" \
    --apply 'cs: builtins.mapAttrs (_: c: let d = c.config.homelab.deploy or { }; in { host = d.host or null; hostKey = d.hostKey or null; }) cs')
  while IFS=$'\t' read -r host key; do pin "$host" "$key"; done \
    < <(jq -r '.[] | select(.host != null and .hostKey != null) | [.host, .hostKey] | @tsv' <<< "$targets")
  targets=$(jq -c 'map_values(.host)' <<< "$targets")
  log "not deployed by this tool (no homelab.deploy.host): $(jq -r 'to_entries | map(select(.value == null).key) | join(" ")' <<< "$targets")"

  while read -r name host; do
    {
      rc=0
      remote "$user@$host" nixos-version --configuration-revision > "$tmp/$name.out" 2> "$tmp/$name.err" || rc=$?
      echo "$rc" > "$tmp/$name.rc"
    } &
  done < <(jq -r 'to_entries[] | select(.value != null) | "\(.key) \(.value)"' <<< "$targets")
  wait

  printf '%-12s %-28s %-14s %s\n' HOST ADDRESS REVISION "STATE (against $target_name, ${target:0:12})"
  while read -r name host; do
    out=$(head -n 1 "$tmp/$name.out")
    rc=$(cat "$tmp/$name.rc")
    if ((rc == 255)); then
      # ssh's own reason: no route, an unknown name, or a host key that changed.
      state="unreachable: $(awk 'NF { last = $0 } END { print last }' "$tmp/$name.err" | tr -d '\r')"
    elif ((rc != 0)) || [[ -z $out ]]; then
      state="no revision recorded"
    else
      state=$(classify "$out" "$target")
    fi
    [[ $state == "up to date" ]] || all_ok=0
    printf '%-12s %-28s %-14s %s\n' "$name" "$host" "${out:0:12}" "$state"
  done < <(jq -r 'to_entries[] | select(.value != null) | "\(.key) \(.value)"' <<< "$targets")
  ((all_ok)) || exit 1
}

# Global options, the subcommand, its options; everything after -- is for nix.
args=()
while (($# > 0)); do
  case $1 in
    --)
      shift
      nix_args=("$@")
      break
      ;;
    --flake)
      flake=${2:?--flake needs a flake reference}
      shift 2
      ;;
    --keep-failed)
      keep_failed=1
      shift
      ;;
    --rollback-after)
      rollback_after=${2:?}
      shift 2
      ;;
    --settle-timeout)
      settle_timeout=${2:?}
      shift 2
      ;;
    --hold)
      hold=${2:?}
      shift 2
      ;;
    --lock-id)
      lock_id=${2:?}
      shift 2
      ;;
    --for)
      lock_for=${2:?}
      shift 2
      ;;
    --also)
      also+=("${2:?}")
      shift 2
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      args+=("$1")
      shift
      ;;
  esac
done
set -- "${args[@]}"
(($# > 0)) || usage_error "no command given"
command=$1
shift
case $command in
  switch) cmd_switch "$@" ;;
  status) cmd_status "$@" ;;
  activate) cmd_activate "$@" ;;
  lock) cmd_lock "$@" ;;
  unlock) cmd_unlock "$@" ;;
  host-keys) cmd_host_keys "$@" ;;
  *) usage_error "unknown command $command" ;;
esac
