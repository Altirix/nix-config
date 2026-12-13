# homelab-router: put nix-config's part of the router's config on the router, copy the router's export to the MCP VM,
# and keep the export in Altirix/Mikrotik. ../README.md has the how-to. Wrapped by ../package.nix, which adds
# set -euo pipefail and sets ROUTER_ROOT (main.tf and the router's certificate authority), ROUTER_TFVARS, ROUTER_SSH,
# ROUTER_REDACT (a sed script), SNAPSHOT_HOST, SNAPSHOT_FILE, BACKUP_PLAIN and BACKUP_SECRET.
#
# OpenTofu adds and changes the names and rules in ROUTER_TFVARS. Before each plan the tool reads what the router has
# now, so a name or rule that is already there is adopted (main.tf), never added twice. What nix-config owns and no
# longer wants, and a wanted rule in the wrong place, is the tool's own work (pending.jq): OpenTofu cannot remove what
# was never in its state, and it does not move a rule.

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
# Set by prepare: the REST API's address, and curl's option for its certificate authority.
url=
ca=()
export TF_IN_AUTOMATION=1

credentials() {
  if [[ -z ${ROUTER_USERNAME:-} || -z ${ROUTER_PASSWORD:-} ]]; then
    [[ -f secrets/router.yaml ]] || die "set ROUTER_USERNAME and ROUTER_PASSWORD, or run it where secrets/router.yaml is"
    ROUTER_USERNAME=$(sops --decrypt --extract '["router-username"]' secrets/router.yaml)
    ROUTER_PASSWORD=$(sops --decrypt --extract '["router-password"]' secrets/router.yaml)
  fi
  export TF_VAR_username=$ROUTER_USERNAME TF_VAR_password=$ROUTER_PASSWORD
}

# One request to the REST API: rest METHOD PATH [JSON]. The answer is on stdout.
rest() {
  local quoted body=()
  # curl reads the password from its config on stdin, so it is not in the process list.
  quoted=${ROUTER_USERNAME}:${ROUTER_PASSWORD}
  quoted=${quoted//\\/\\\\}
  quoted=${quoted//\"/\\\"}
  if [[ -n ${3:-} ]]; then body=(--header "Content-Type: application/json" --data "$3"); fi
  curl --fail --silent --show-error --max-time 30 "${ca[@]}" --config - --request "$1" "${body[@]}" \
    "$url/rest/$2" <<< "user = \"$quoted\""
}

# What the router has now, into the work directory: main.tf reads both lists to adopt what is already there.
fetch() {
  local list
  for list in dns=ip/dns/static filter=ip/firewall/filter; do
    rest GET "${list#*=}" > "$state/current/${list%%=*}.json" || die "could not read ${list#*=} from $url"
  done
}

# Names and rules that nix-config no longer wants leave the state, so OpenTofu plans no removal. The tool removes
# them on the router itself (pending), the same way with and without a state.
forget() {
  local address addresses
  addresses=$("${tofu[@]}" show -json | jq -r --slurpfile wanted "$ROUTER_TFVARS" '
    .values.root_module.resources[]?
    | select((.type == "routeros_ip_dns_record" and (.index | in($wanted[0].dns) | not))
        or (.type == "routeros_ip_firewall_filter" and (.index | in($wanted[0].rules) | not)))
    | .address') || die "could not read the state"
  while IFS= read -r address; do
    [[ -z $address ]] || "${tofu[@]}" state rm "$address" > /dev/null || die "could not take $address out of the state"
  done <<< "$addresses"
}

# What the tool changes on the router itself, as JSON (pending.jq), from the lists that fetch read.
pending() {
  jq -n --slurpfile wanted "$ROUTER_TFVARS" --slurpfile dns "$state/current/dns.json" \
    --slurpfile filter "$state/current/filter.json" -f "$ROUTER_ROOT/pending.jq"
}

# The work directory: main.tf, the variables, what the router has now, and OpenTofu's state.
prepare() {
  credentials
  mkdir -p "$state/current"
  chmod 700 "$state"
  install -m 644 "$ROUTER_ROOT/main.tf" "$state/main.tf"

  url=${ROUTER_URL:-$(jq -r .hosturl "$ROUTER_TFVARS")}
  jq --arg url "$url" '.hosturl = $url' "$ROUTER_TFVARS" > "$state/homelab.auto.tfvars.json"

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
  local rc=0 todo
  prepare
  "${tofu[@]}" plan -input=false -detailed-exitcode -out=plan.bin || rc=$?
  tofu_changes=$rc
  ((rc == 0 || rc == 2)) || return "$rc"
  todo=$(pending) || die "could not list what to remove and move"
  if [[ $(jq '(.remove + .move) | length' <<< "$todo") != 0 ]]; then
    echo
    echo "homelab-router: apply also does this, it is not in OpenTofu's plan:"
    jq -r '(.remove[] | "  - remove \(.text)"), (.move[] | "  ~ move \(.text) above \"\(.before)\"")' \
      <(jq '.before as $before | .move |= map(. + { before: $before })' <<< "$todo")
    rc=2
  fi
  return "$rc"
}

# After OpenTofu: read the router again, remove what nix-config owns and no longer wants, and move the wanted rules
# that are below `rules_before`, where they match nothing. The provider places a rule only when it adds it, and with
# several changes at once it puts some new rules at the end of the list.
settle() {
  local todo line lines
  fetch
  todo=$(pending) || die "could not list what to remove and move"
  mapfile -t lines < <(jq -r '.remove[] | "\(.path)/\(.id)\t\(.text)"' <<< "$todo")
  for line in "${lines[@]}"; do
    rest DELETE "${line%%$'\t'*}" > /dev/null || die "could not remove ${line#*$'\t'}"
    echo "homelab-router: removed ${line#*$'\t'}"
  done
  if [[ $(jq '.move | length' <<< "$todo") != 0 ]]; then
    rest POST ip/firewall/filter/move "$(jq -c '{ numbers: ([.move[].id] | join(",")), destination: .anchor }' <<< "$todo")" > /dev/null \
      || die "could not move the rules above \"$(jq -r .before <<< "$todo")\""
    jq -r '.move[] | "homelab-router: moved \(.text) above \"\(.before)\""' \
      <(jq '.before as $before | .move |= map(. + { before: $before })' <<< "$todo")
  fi

  # The router must now be as wanted.
  fetch
  todo=$(pending) || die "could not list what to remove and move"
  [[ $(jq '(.remove + .move) | length' <<< "$todo") == 0 ]] \
    || die "the router still has this to remove or move: $(jq -r '[(.remove + .move)[].text] | join(", ")' <<< "$todo")"
}

# The router's export on stdout: `hide` without the fields that RouterOS knows as secret, `show` with them.
# RouterOS ends its lines with CR LF, and wraps a long line with a backslash and four spaces. A secret can be in two
# halves then, so the lines are joined.
router_export() {
  # shellcheck disable=SC2029 # the word is this side's
  ssh "$ROUTER_SSH" "/export $1-sensitive" | tr -d '\r' | sed -z 's/\\\n    //g'
}

# The export without its secrets. `hide-sensitive` only hides the fields RouterOS knows as secret, ROUTER_REDACT
# (settings.nix) removes the rest. export_raw is the export before that, export_text after it.
export_raw=
export_text=
read_export() {
  export_raw=$(router_export hide)
  [[ $'\n'$export_raw == *$'\n/interface'* ]] || die "$ROUTER_SSH did not answer with an export"
  export_text=$(sed -E -f "$ROUTER_REDACT" <<< "$export_raw")
}

snapshot() {
  [[ -n $SNAPSHOT_HOST ]] || die "no host runs the router MCP server, there is nowhere to copy the export to"
  read_export
  # shellcheck disable=SC2029 # the path is this side's
  ssh "${HOMELAB_DEPLOY_USER:-admin}@$SNAPSHOT_HOST" "cat > '$SNAPSHOT_FILE.new' && mv '$SNAPSHOT_FILE.new' '$SNAPSHOT_FILE'" <<< "$export_text"
  echo "homelab-router: $(wc -l <<< "$export_text") lines of export are on $SNAPSHOT_HOST"
}

# Both exports into a clone of Altirix/Mikrotik. The export with its secrets is never in a file as plain text: it goes
# from ssh to sops through pipes. Nothing in the clone changes when a step fails.
backup() {
  local dir=$1 secret
  [[ -f $dir/.sops.yaml ]] || die "$dir has no .sops.yaml, so sops has no key for $BACKUP_SECRET"
  read_export
  secret=$(router_export show)
  [[ $'\n'$secret == *$'\n/interface'* ]] || die "$ROUTER_SSH did not answer with an export"
  # The first lines are the time of the export, the rest is the same when the router showed no secret.
  if [[ $(printf '%s\n' "$secret" | grep -v '^#') == "$(grep -v '^#' <<< "$export_raw")" ]]; then
    die "the export with secrets has no more than the export without: the ssh user needs the policy \"sensitive\""
  fi
  printf '%s\n' "$secret" | (cd "$dir" && sops encrypt --filename-override "$BACKUP_SECRET" /dev/stdin) > "$dir/$BACKUP_SECRET.new" || {
    rm -f "$dir/$BACKUP_SECRET.new"
    die "sops could not encrypt $BACKUP_SECRET, look at the rules in $dir/.sops.yaml"
  }
  mv "$dir/$BACKUP_SECRET.new" "$dir/$BACKUP_SECRET"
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
