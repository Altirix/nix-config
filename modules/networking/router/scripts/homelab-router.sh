# homelab-router: put nix-config's part of the router's config on the router, copy the router's export to the MCP VM,
# and keep the export in Altirix/Mikrotik. ../README.md has the how-to. Wrapped by ../package.nix, which adds
# set -euo pipefail and sets ROUTER_ROOT (main.tf and the router's certificate authority), ROUTER_TFVARS, ROUTER_SSH,
# ROUTER_REDACT (a sed script), SNAPSHOT_HOST, SNAPSHOT_FILE, BACKUP_PLAIN and BACKUP_SECRET.
#
# OpenTofu adds and changes the names and rules in ROUTER_TFVARS. Before each plan the tool reads what the router has
# now, and pending.jq says which item there is which wanted name or rule: that one is adopted, never added twice.
# What nix-config owns and no longer wants, and a wanted rule in the wrong place, is the tool's own work: OpenTofu
# cannot remove what was never in its state, and it does not move a rule.
#
# `apply` calls plan with `||`, and bash then does not stop at a failed command inside it. So each command that
# plan runs has its own `|| die`.

usage() {
  cat << 'EOF'
usage: homelab-router plan
       homelab-router apply [--yes] [--no-snapshot]
       homelab-router snapshot
       homelab-router backup DIR
       homelab-router export
       homelab-router show

plan      what would change on the router. It changes nothing.
apply     plan, ask, apply, then snapshot. --yes does not ask, --no-snapshot leaves the export alone.
          It adds and changes the names and rules that nix-config wants, removes the ones with nix-config's mark
          that it no longer wants, and moves a wanted rule that is in the wrong place.
snapshot  copy the router's export to the MCP VM, where the `router` MCP server reads it.
backup    write the router's export into DIR, a clone of Altirix/Mikrotik: once without its secrets, and once with
          them. sops encrypts the second file with the key that DIR/.sops.yaml names. Commit both.
export    print the router's export, without its secrets.
show      the names and rules that nix-config wants on the router, as JSON.

The user and password of the router's REST API come from ROUTER_USERNAME and ROUTER_PASSWORD, else from
secrets/router.yaml in the current directory (sops). ROUTER_URL replaces the router's address.
HOMELAB_DEPLOY_USER is the ssh user on the MCP VM, admin by default.

exit: 0 done (plan: nothing to change), 2 plan: there are changes, 1 failed, 64 usage.
EOF
}

die() {
  echo "homelab-router: $*" >&2
  exit 1
}

state=${XDG_STATE_HOME:-$HOME/.local/state}/homelab-router
tofu=(tofu "-chdir=$state")
# What the router has now, as pending.jq reads it. fetch writes it, main.tf and this tool read it.
now=$state/current/pending.json
# Set by prepare: the REST API's address, and curl's option for its certificate authority.
url=
ca=()
export TF_IN_AUTOMATION=1

credentials() {
  if [[ -z ${ROUTER_USERNAME:-} || -z ${ROUTER_PASSWORD:-} ]]; then
    [[ -f secrets/router.yaml ]] || die "set ROUTER_USERNAME and ROUTER_PASSWORD, or run it where secrets/router.yaml is"
    ROUTER_USERNAME=$(sops --decrypt --extract '["router-username"]' secrets/router.yaml) \
      || die "could not read router-username from secrets/router.yaml"
    ROUTER_PASSWORD=$(sops --decrypt --extract '["router-password"]' secrets/router.yaml) \
      || die "could not read router-password from secrets/router.yaml"
  fi
  # The provider reads these itself. As OpenTofu variables they would be in the plan file.
  export ROS_USERNAME=$ROUTER_USERNAME ROS_PASSWORD=$ROUTER_PASSWORD
}

# One request to the REST API: rest METHOD PATH [JSON]. The answer is on stdout.
rest() {
  local quoted body=()
  # curl reads the password from its config on stdin, so it is not in the process list. printf is a part of bash.
  quoted=${ROUTER_USERNAME}:${ROUTER_PASSWORD}
  quoted=${quoted//\\/\\\\}
  quoted=${quoted//\"/\\\"}
  if [[ -n ${3:-} ]]; then body=(--header "Content-Type: application/json" --data "$3"); fi
  printf 'user = "%s"\n' "$quoted" | curl --fail --silent --show-error --max-time 30 "${ca[@]}" --config - \
    --request "$1" "${body[@]}" "$url/rest/$2"
}

# What the router has now, into the work directory, and what pending.jq makes of it.
fetch() {
  local list
  for list in dns=ip/dns/static filter=ip/firewall/filter; do
    rest GET "${list#*=}" > "$state/current/${list%%=*}.json" || die "could not read ${list#*=} from $url"
  done
  jq -n --slurpfile wanted "$ROUTER_TFVARS" --slurpfile dns "$state/current/dns.json" \
    --slurpfile filter "$state/current/filter.json" -f "$ROUTER_ROOT/pending.jq" > "$now" \
    || die "could not work out which items on the router are nix-config's"
}

# The state follows the router, not the other way. An item leaves the state when nix-config no longer wants it, so
# OpenTofu plans no removal: the tool removes it on the router itself (settle), the same way with and without a
# state. It also leaves when pending.jq adopts another item on the router for it, so both agree which one it is.
forget() {
  local address addresses
  addresses=$("${tofu[@]}" show -json | jq -r --slurpfile now "$now" --slurpfile wanted "$ROUTER_TFVARS" '
    .values.root_module.resources[]?
    | ({ routeros_ip_dns_record: "dns", routeros_ip_firewall_filter: "rules" }[.type] // empty) as $kind
    | .index as $key
    | select(($wanted[0][$kind] | has($key) | not) or ($now[0].adopt[$kind][$key] // .values.id) != .values.id)
    | .address') || die "could not read the state"
  while IFS= read -r address; do
    [[ -z $address ]] || "${tofu[@]}" state rm "$address" > /dev/null || die "could not take $address out of the state"
  done <<< "$addresses"
}

# The work directory: main.tf, the variables, what the router has now, and OpenTofu's state.
prepare() {
  credentials
  mkdir -p "$state/current" || die "could not make $state"
  chmod 700 "$state" || die "could not close $state to other users"
  install -m 644 "$ROUTER_ROOT/main.tf" "$state/main.tf" || die "could not write $state/main.tf"

  url=${ROUTER_URL:-$(jq -r .hosturl "$ROUTER_TFVARS")}
  jq --arg url "$url" '.hosturl = $url' "$ROUTER_TFVARS" > "$state/homelab.auto.tfvars.json" \
    || die "could not write $state/homelab.auto.tfvars.json"

  ca=()
  if [[ $url == https://* ]]; then
    [[ -f $ROUTER_ROOT/router-ca.crt ]] || die "no config/router-ca.crt, export the router's certificate authority first (README.md, Set up)"
    ca=(--cacert "$ROUTER_ROOT/router-ca.crt")
    export TF_VAR_ca_certificate=$ROUTER_ROOT/router-ca.crt
  fi
  fetch

  # -upgrade: the provider is the one this tool was built with, whatever an older lock file says.
  "${tofu[@]}" init -input=false -upgrade > "$state/init.log" 2>&1 || {
    cat "$state/init.log" >&2
    die "tofu init failed"
  }
  forget
}

# Set by plan: 2 when OpenTofu has changes, else 0.
tofu_changes=0

# OpenTofu's plan, then the tool's own changes. The exit code is 2 when either has something to do.
plan() {
  local rc=0 removes
  prepare
  "${tofu[@]}" plan -input=false -detailed-exitcode -out=plan.bin || rc=$?
  tofu_changes=$rc
  ((rc == 0 || rc == 2)) || return "$rc"

  # OpenTofu only adds and changes. A plan that removes would replace an item, and no change in nix-config asks
  # for that.
  removes=$("${tofu[@]}" show -json plan.bin | jq -r '[.resource_changes[]? | select(.change.actions | index("delete")) | .address] | join(", ")') \
    || die "could not read the plan"
  [[ -z $removes ]] || die "OpenTofu's plan removes $removes. The tool does not let it remove an item: nothing was changed"

  if [[ $(jq '(.remove + .move) | length' "$now") != 0 ]]; then
    echo
    echo "homelab-router: apply also does this, it is not in OpenTofu's plan:"
    jq -r '.before as $before | (.remove[] | "  - remove \(.text)"), (.move[] | "  ~ move \(.text) above \"\($before)\"")' "$now"
    rc=2
  fi
  return "$rc"
}

# After OpenTofu: read the router again, remove what nix-config owns and no longer wants, and move the wanted rules
# that are below `rules_before`, where they match nothing. The provider places a rule only when it adds it, and with
# several changes at once it puts some new rules at the end of the list.
settle() {
  local line lines before
  fetch
  before=$(jq -r .before "$now")
  mapfile -t lines < <(jq -r '.remove[] | "\(.path)/\(.id)\t\(.text)"' "$now")
  for line in "${lines[@]}"; do
    rest DELETE "${line%%$'\t'*}" > /dev/null || die "could not remove ${line#*$'\t'}"
    echo "homelab-router: removed ${line#*$'\t'}"
  done
  if [[ $(jq '.move | length' "$now") != 0 ]]; then
    rest POST ip/firewall/filter/move "$(jq -c '{ numbers: ([.move[].id] | join(",")), destination: .anchor }' "$now")" > /dev/null \
      || die "could not move the rules above \"$before\""
    jq -r --arg before "$before" '.move[] | "homelab-router: moved \(.text) above \"\($before)\""' "$now"
  fi

  # The router must now be as wanted.
  fetch
  [[ $(jq '(.remove + .move) | length' "$now") == 0 ]] \
    || die "the router still has this to remove or move: $(jq -r '[(.remove + .move)[].text] | join(", ")' "$now")"
}

# The router's export on stdout: `hide` without the fields that RouterOS knows as secret, `show` with them.
# RouterOS ends its lines with CR LF, and wraps a long line with a backslash and four spaces. A secret can be in two
# halves then, so the lines are joined.
router_export() {
  # shellcheck disable=SC2029 # the word is this side's
  ssh "$ROUTER_SSH" "/export $1-sensitive" | tr -d '\r' | sed -z 's/\\\n    //g'
}

# The export without its secrets. `hide-sensitive` only hides the fields RouterOS knows as secret, ROUTER_REDACT
# (settings.nix) removes the rest. export_raw is the export before that, export_text after it. export_raw still has
# those secrets: it only goes through pipes, never through a here-string, which bash can keep in a file.
export_raw=
export_text=
read_export() {
  export_raw=$(router_export hide) || die "could not read the export from $ROUTER_SSH"
  [[ $'\n'$export_raw == *$'\n/interface'* ]] || die "$ROUTER_SSH did not answer with an export"
  export_text=$(printf '%s\n' "$export_raw" | sed -E -f "$ROUTER_REDACT") || die "could not take the secrets out of the export"
}

snapshot() {
  [[ -n $SNAPSHOT_HOST ]] || die "no host runs the router MCP server, there is nowhere to copy the export to"
  read_export
  # shellcheck disable=SC2029 # the path is this side's
  ssh "${HOMELAB_DEPLOY_USER:-admin}@$SNAPSHOT_HOST" "cat > '$SNAPSHOT_FILE.new' && mv '$SNAPSHOT_FILE.new' '$SNAPSHOT_FILE'" <<< "$export_text" \
    || die "could not copy the export to $SNAPSHOT_HOST"
  echo "homelab-router: $(wc -l <<< "$export_text") lines of export are on $SNAPSHOT_HOST"
}

# Both exports into a clone of Altirix/Mikrotik. The export with its secrets is never in a file as plain text: it goes
# from ssh to sops through pipes. Nothing in the clone changes when a step fails.
backup() {
  local dir=$1 secret new
  [[ -f $dir/.sops.yaml ]] || die "$dir has no .sops.yaml, so sops has no key for $BACKUP_SECRET"
  read_export
  secret=$(router_export show) || die "could not read the export with secrets from $ROUTER_SSH"
  [[ $'\n'$secret == *$'\n/interface'* ]] || die "$ROUTER_SSH did not answer with an export"
  # The first lines are the time of the export, the rest is the same when the router showed no secret.
  if [[ $(printf '%s\n' "$secret" | grep -v '^#') == "$(printf '%s\n' "$export_raw" | grep -v '^#')" ]]; then
    die "the export with secrets has no more than the export without: the ssh user needs the policy \"sensitive\""
  fi
  new=${dir:?}/${BACKUP_SECRET:?}.new
  printf '%s\n' "$secret" | (cd "$dir" && sops encrypt --filename-override "$BACKUP_SECRET" /dev/stdin) > "$new" || {
    rm -f -- "$new"
    die "sops could not encrypt $BACKUP_SECRET, look at the rules in $dir/.sops.yaml"
  }
  mv -- "$new" "$dir/$BACKUP_SECRET"
  printf '%s\n' "$export_text" > "$dir/$BACKUP_PLAIN"
  echo "homelab-router: $BACKUP_PLAIN and $BACKUP_SECRET are in $dir, commit both"
}

command=${1:-}
shift || true
yes=0
take_snapshot=1
dir=
for arg in "$@"; do
  case $command:$arg in
    apply:--yes) yes=1 ;;
    apply:--no-snapshot) take_snapshot=0 ;;
    backup:[!-]*) dir=$arg ;;
    *)
      usage >&2
      exit 64
      ;;
  esac
done
if [[ $command == backup && ($# != 1 || -z $dir) ]]; then
  usage >&2
  exit 64
fi

case $command in
  plan)
    plan
    ;;
  apply)
    rc=0
    plan || rc=$?
    case $rc in
      0) echo "homelab-router: nothing to change" ;;
      2)
        if ((! yes)); then
          read -r -p "Apply this to the router? [y/N] " answer
          [[ $answer == [yY] ]] || die "not applied"
        fi
        # One change at a time: with several at once, the provider (1.99.1) leaves place-before out of some of the
        # rules it adds, and they land at the end of the list.
        if ((tofu_changes == 2)); then "${tofu[@]}" apply -input=false -parallelism=1 plan.bin; fi
        settle
        ;;
      *) exit 1 ;;
    esac
    if ((take_snapshot)); then snapshot; fi
    ;;
  snapshot)
    snapshot
    ;;
  backup)
    backup "$dir"
    ;;
  export)
    read_export
    printf '%s\n' "$export_text"
    ;;
  show)
    jq . "$ROUTER_TFVARS"
    ;;
  -h | --help | help)
    usage
    ;;
  *)
    usage >&2
    exit 64
    ;;
esac
