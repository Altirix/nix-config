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

usage() {
  cat << 'EOF'
usage: homelab-deploy [--flake REF] switch [options] HOST... [-- NIX_ARGS...]
       homelab-deploy [--flake REF] status [--rev REV] [--no-fetch] [-- NIX_ARGS...]
       homelab-deploy activate [options] USER@ADDRESS TOPLEVEL

switch    build HOST's closure, switch it, check it, roll back on failure. Several hosts go one at a time, in the
          order given, and the first failure stops the rest. Hosts with homelab.deploy.alone (the hypervisors) only
          go on their own.
status    every deployable host's configuration revision against origin/main (fetched first) or REV.
activate  steps 2-5 above for a closure already built, on any NixOS host (used by the VM test).

options (switch, activate):
  --keep-failed         report failed units but keep the new generation (unreachable hosts still roll back)
  --rollback-after S    seconds until the host rolls itself back unless confirmed (default: the host's
                        homelab.deploy.rollbackAfter, 300 for activate)
  --settle-timeout S    seconds to wait for systemd's job queue to empty (default: homelab.deploy.settleTimeout, 120)
  --hold S              seconds to keep watching for late failures once settled (default 10)

--flake defaults to the current directory. Arguments after -- go to nix (--override-input, --show-trace ...).
HOMELAB_DEPLOY_USER is the ssh user, admin by default.

exit: 0 deployed and healthy (status: every host up to date), 1 failed and back on the previous generation, or
nothing changed (status: a host differs or is unreachable), 2 failed and the rollback is not confirmed, 64 usage.
EOF
}

user=${HOMELAB_DEPLOY_USER:-admin}
flake=.
nix_args=()
keep_failed=0
rollback_after=
settle_timeout=
hold=10
journal_lines=30
# Confirm at least this long before the host's own rollback would fire.
margin=30
# How long to keep trying to reach a host that went quiet, after its own rollback should have run.
grace=180
unit=homelab-deploy-rollback
# BatchMode leaves ssh no prompt, so a host it has never seen would fail ("Host key verification failed"): accept-new
# keeps the key of a host it meets for the first time, and still refuses one whose key has changed.
ssh_opts=(-o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o ServerAliveInterval=5
  -o ServerAliveCountMax=3)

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
  ssh -n "${ssh_opts[@]}" "$dest" -- "$(printf '%q ' "$@")"
}

reachable() { ssh -n "${ssh_opts[@]}" -o ConnectTimeout=5 "$1" true 2> /dev/null; }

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
    if ! NIX_SSHOPTS="${ssh_opts[*]}" nix copy --no-check-sigs --to "ssh-ng://$dest" "$new"; then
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
    NIX_SSHOPTS="${ssh_opts[*]}" nix copy --no-check-sigs --derivation --to "ssh-ng://$dest" "$drv"
    remote "$dest" nix-store --realise "$drv" | tail -n 1
  else
    log "$name: building"
    nix build --no-link --print-out-paths "${nix_args[@]}" "$attr"
  fi
}

cmd_switch() {
  local -a hosts=() dests=() tops=() afters=() settles=()
  local name info host top i rc
  (($# > 0)) || usage_error "switch: no host given"
  # Everything is built before anything is switched, so a host that doesn't build stops the run untouched.
  for name in "$@"; do
    info=$(host_info "$name")
    host=$(jq -r '.host // empty' <<< "$info")
    [[ -n $host ]] || usage_error "$name has no homelab.deploy.host, nothing to deploy it to"
    if (($# > 1)) && [[ $(jq -r .alone <<< "$info") == true ]]; then
      usage_error "$name is deployed alone (homelab.deploy.alone), run it on its own"
    fi
    hosts+=("$name")
    dests+=("$user@$host")
    afters+=("${rollback_after:-$(jq -r .rollbackAfter <<< "$info")}")
    settles+=("${settle_timeout:-$(jq -r .settleTimeout <<< "$info")}")
    top=$(build "$name" "$user@$host" "$(jq -r .buildOnTarget <<< "$info")")
    tops+=("$top")
  done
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
  local rev="" fetch=1 target targets name host out rc state all_ok=1 tmp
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
    --apply 'cs: builtins.mapAttrs (_: c: c.config.homelab.deploy.host or null) cs')
  log "not deployed by this tool (no homelab.deploy.host): $(jq -r 'to_entries | map(select(.value == null).key) | join(" ")' <<< "$targets")"

  tmp=$(mktemp -d)
  # shellcheck disable=SC2064 # expand now, tmp is local
  trap "rm -rf '$tmp'" EXIT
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
  *) usage_error "unknown command $command" ;;
esac
