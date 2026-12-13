# homelab-router against a stand-in for the router (router-fake.py, started with router-fixture.json), run by
# router.nix. The fixture has what a real router has beside nix-config's part: rules without a comment, rules made by
# hand, a rule nix-config wants with old ports, a name it no longer wants. router-export.rsc is the router's export,
# with a made-up key where `hide-sensitive` leaves one.
set -euo pipefail

export HOME=$TMPDIR XDG_STATE_HOME=$TMPDIR/state
export ROUTER_URL=http://127.0.0.1:18080 ROUTER_USERNAME=tofu ROUTER_PASSWORD=a-test-password
router=$TMPDIR/router.json
before=$TMPDIR/before.json

install -m 644 "$fixture" "$router"
cp "$router" "$before"
python3 "$fake" "$router" 18080 &
trap 'kill %1' EXIT
for _ in $(seq 50); do
  if curl -s -o /dev/null "$ROUTER_URL/rest/system/resource"; then break; fi
  sleep 0.2
done

fail() {
  echo "router: $*"
  exit 1
}
# What the fixture had that nix-config does not name: `jq` filter over one list, the same before and after.
untouched() {
  [[ $(jq -c "$1" "$before") == "$(jq -c "$1" "$router")" ]] || fail "$2 changed"
}
wanted=$(homelab-router show)

rc=0
homelab-router plan || rc=$?
[[ $rc == 2 ]] || fail "the first plan should have changes (exit $rc)"
untouched . "a plan changed the router"

homelab-router apply --yes --no-snapshot

# Every name and rule nix-config wants is there once, as wanted.
jq -e --argjson wanted "$wanted" '
  ."ip/dns/static" as $have
  | $wanted.dns | to_entries
  | all(. as $w | [$have[] | select(.name == $w.key)] | length == 1 and .[0].address == $w.value and .[0].comment == $wanted.dns_comment)
' "$router" > /dev/null || fail "the DNS names are not as wanted"
jq -e --argjson wanted "$wanted" '
  ."ip/firewall/filter" as $have
  | [$wanted.rules[]]
  | all(. as $w | [$have[] | select(.comment == $w.comment)]
        | length == 1 and .[0]."dst-port" == $w.dst_port and .[0]."dst-address" == $w.dst_address and .[0].action == "accept")
' "$router" > /dev/null || fail "the rules are not as wanted"

# The rule that was there kept its id and place, it was changed and not added again.
[[ $(jq -r '."ip/firewall/filter"[] | select(.comment == "labs: edge to mcp") | .".id"' "$router") == "*3" ]] \
  || fail "labs: edge to mcp was added again, not adopted"
[[ $(jq -r '."ip/dns/static"[] | select(.name == "mcp.labs.internal") | .".id"' "$router") == "*2" ]] \
  || fail "mcp.labs.internal was added again, not adopted"

# New rules are above the drop for the rest of the edge's traffic, nothing is below it that was not.
jq -e --argjson wanted "$wanted" '
  ."ip/firewall/filter" | map(.comment) as $order
  | ($order | index("labs: edge only to its sites")) as $drop
  | [$wanted.rules[].comment] | all(. as $c | ($order | index($c)) < $drop)
' "$router" > /dev/null || {
  jq -r '."ip/firewall/filter"[] | "\(.".id") \(.comment)"' "$router"
  fail "a rule is below labs: edge only to its sites"
}

# What nix-config does not name is as it was: rules by hand, rules without a comment, their order, other records.
untouched '[."ip/firewall/filter"[] | select(.".id" | IN("*1", "*2", "*4", "*5", "*6"))]' "a rule nix-config does not name"
untouched '[."ip/dns/static"[] | select(.".id" | IN("*1", "*3", "*4"))]' "a DNS record nix-config does not name"

# A name that has the comment but is not wanted is reported, not removed.
homelab-router plan > "$TMPDIR/plan.txt" 2>&1 || fail "the second plan has changes"
grep -q 'gone.labs.internal' "$TMPDIR/plan.txt" || fail "gone.labs.internal is not reported"

# The state is a cache: without it, everything is adopted again and nothing is added.
rm "$XDG_STATE_HOME"/homelab-router/terraform.tfstate*
cp "$router" "$before"
homelab-router apply --yes --no-snapshot
untouched . "an apply without the state changed the router"

# The export: the wrapped lines are joined, the key in the adlist's URL is gone, the rest is as the router sent it.
homelab-router export > "$TMPDIR/export.rsc"
grep -qx 'add url="https://threatfox-api.abuse.ch/v2/files/exports/REDACTED/hostfile.txt"' "$TMPDIR/export.rsc" \
  || fail "the adlist's key is not redacted"
if grep -q -e 00112233 -e bbccddeeff "$TMPDIR/export.rsc"; then fail "a part of the adlist's key is in the export"; fi
if grep -q $'\r' "$TMPDIR/export.rsc"; then fail "the export has CR"; fi
grep -q 'connection-state=new dst-address=10.100.1.11 dst-port=8102,9200-9299 protocol=tcp$' "$TMPDIR/export.rsc" \
  || fail "a wrapped line is not joined"
[[ $(wc -l < "$TMPDIR/export.rsc") == 10 ]] || fail "the export lost or gained lines"

# The password is in no file the tool leaves.
if grep -rq "$ROUTER_PASSWORD" "$XDG_STATE_HOME"; then fail "the password is in $XDG_STATE_HOME"; fi

touch "$out"
