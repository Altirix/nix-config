# homelab-router: put nix-config's part of the router's config on the router, and copy the router's export to the
# MCP VM. ../README.md has the how-to. Wrapped by ../package.nix, which adds set -euo pipefail and sets ROUTER_ROOT
# (main.tf and the router's certificate authority), ROUTER_TFVARS, ROUTER_SSH, ROUTER_REDACT (a sed script),
# SNAPSHOT_HOST and SNAPSHOT_FILE.
#
# OpenTofu only changes the names and rules in ROUTER_TFVARS. Before each plan the tool reads what the router has
# now, so a name or rule that is already there is adopted (main.tf), never added twice.

usage() {
  cat << 'EOF'
usage: homelab-router plan
       homelab-router apply [--yes] [--no-snapshot]
       homelab-router snapshot
       homelab-router export
       homelab-router show

plan      what would change on the router. It changes nothing.
apply     plan, ask, apply, then snapshot. --yes does not ask, --no-snapshot leaves the export alone.
snapshot  copy the router's export to the MCP VM, where the `router` MCP server reads it.
export    print the router's export, without its secrets. This is the export to commit in Altirix/Mikrotik.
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

# What the router has now, into the work directory: main.tf reads both lists to adopt what is already there.
fetch() {
  local list quoted
  # curl reads the password from its config on stdin, so it is not in the process list.
  quoted=${ROUTER_USERNAME}:${ROUTER_PASSWORD}
  quoted=${quoted//\\/\\\\}
  quoted=${quoted//\"/\\\"}
  for list in dns=ip/dns/static filter=ip/firewall/filter; do
    curl --fail --silent --show-error --max-time 30 "${ca[@]}" --config - \
      --output "$state/current/${list%%=*}.json" "$url/rest/${list#*=}" <<< "user = \"$quoted\"" \
      || die "could not read ${list#*=} from $url"
  done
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
}

plan() {
  local rc=0
  prepare
  "${tofu[@]}" plan -input=false -detailed-exitcode -out=plan.bin || rc=$?
  return "$rc"
}

# A rule below `rules_before` never matches. The provider places a rule when it adds it, so read the list again and
# say which rules are in the wrong place: nothing moves a rule afterwards.
check_order() {
  local below
  fetch
  below=$(jq -r --slurpfile wanted "$ROUTER_TFVARS" '
    map(.comment) as $order
    | ($order | index($wanted[0].rules_before)) as $drop
    | [$wanted[0].rules[].comment | select(. as $c | ($order | index($c)) > $drop)] | join(", ")
  ' "$state/current/filter.json")
  [[ -z $below ]] || die "these rules are below \"$(jq -r .rules_before "$ROUTER_TFVARS")\" on the router and match nothing, move them above it: $below"
}

# The router's export without its secrets, into a new file whose path is in `export_file`.
# `hide-sensitive` only hides the fields RouterOS knows as secret, ROUTER_REDACT (settings.nix) removes the rest.
# RouterOS ends its lines with CR LF, and wraps a long line with a backslash and four spaces. A secret can be in two
# halves then, so the lines are joined before the secrets are removed.
export_file=
read_export() {
  export_file=$(mktemp)
  # shellcheck disable=SC2064 # the path is known now
  trap "rm -f '$export_file'" EXIT
  ssh "$ROUTER_SSH" '/export hide-sensitive' | tr -d '\r' | sed -z 's/\\\n    //g' | sed -E -f "$ROUTER_REDACT" > "$export_file"
  grep -q '^/interface' "$export_file" || die "$ROUTER_SSH did not answer with an export"
}

snapshot() {
  [[ -n $SNAPSHOT_HOST ]] || die "no host runs the router MCP server, there is nowhere to copy the export to"
  read_export
  # shellcheck disable=SC2029 # the path is this side's
  ssh "${HOMELAB_DEPLOY_USER:-admin}@$SNAPSHOT_HOST" "cat > '$SNAPSHOT_FILE.new' && mv '$SNAPSHOT_FILE.new' '$SNAPSHOT_FILE'" < "$export_file"
  echo "homelab-router: $(wc -l < "$export_file") lines of export are on $SNAPSHOT_HOST"
}

command=${1:-}
shift || true
yes=0
take_snapshot=1
for arg in "$@"; do
  case $command:$arg in
    apply:--yes) yes=1 ;;
    apply:--no-snapshot) take_snapshot=0 ;;
    *)
      usage >&2
      exit 64
      ;;
  esac
done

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
        "${tofu[@]}" apply -input=false -parallelism=1 plan.bin
        check_order
        ;;
      *) exit 1 ;;
    esac
    if ((take_snapshot)); then snapshot; fi
    ;;
  snapshot)
    snapshot
    ;;
  export)
    read_export
    cat "$export_file"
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
