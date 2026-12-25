# homelab-router against a stand-in for the router (router-fake.py, started with router-fixture.json), run by
# router.nix. The fixture has what a real router has beside nix-config's part: rules without a comment, rules made by
# hand, a rule nix-config wants from before its mark and with old ports, a wanted rule in the wrong place, a name and
# a rule with the mark that it no longer wants. router-export.rsc is the router's export, with a made-up key where
# `hide-sensitive` leaves one.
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
homelab-router plan > "$TMPDIR/plan.txt" 2>&1 || rc=$?
cat "$TMPDIR/plan.txt"
[[ $rc == 2 ]] || fail "the first plan should have changes (exit $rc)"
untouched . "a plan changed the router"
# The plan names what the tool removes and moves itself. None of it was ever in the state.
grep -q 'remove the DNS record gone.labs.internal' "$TMPDIR/plan.txt" || fail "the plan does not remove gone.labs.internal"
grep -q 'remove the rule "nix-config: labs: edge to gone"' "$TMPDIR/plan.txt" || fail "the plan does not remove the rule to gone"
grep -q 'move the rule "nix-config: labs: edge to auth" above' "$TMPDIR/plan.txt" || fail "the plan does not move the rule to auth"

grep -q 'move the rule "labs: mcp-web to mcp-sandbox" above "labs: home ssh, rdp"' "$TMPDIR/plan.txt" \
  || fail "the plan does not move the rule between VMs"

homelab-router apply --yes --no-snapshot

# Every name and rule nix-config wants is there once, as wanted.
jq -e --argjson wanted "$wanted" '
  ."ip/dns/static" as $have
  | $wanted.dns | to_entries
  | all(. as $w | [$have[] | select(.name == $w.key and (.type // "A") == "A")]
        | length == 1 and .[0].address == $w.value and .[0].comment == $wanted.owner)
' "$router" > /dev/null || fail "the DNS names are not as wanted"
jq -e --argjson wanted "$wanted" '
  ."ip/firewall/filter" as $have
  | [$wanted.rules[]]
  | all(. as $w | [$have[] | select(.comment == $w.comment)]
        | length == 1 and .[0]."dst-port" == $w.dst_port and .[0]."dst-address" == $w.dst_address and .[0].action == "accept")
' "$router" > /dev/null || fail "the rules are not as wanted"

# The rule from before the mark kept its id and place, it was changed and not added again. It has the mark now.
[[ $(jq -r '."ip/firewall/filter"[] | select(.comment == "nix-config: labs: edge to mcp-data") | .".id"' "$router") == "*3" ]] \
  || fail "labs: edge to mcp-data was added again, not adopted"
# The rule in the wrong place kept its id, it was moved and not added again.
[[ $(jq -r '."ip/firewall/filter"[] | select(.comment == "nix-config: labs: edge to auth") | .".id"' "$router") == "*8" ]] \
  || fail "nix-config: labs: edge to auth was added again, not moved"
[[ $(jq -r '."ip/dns/static"[] | select(.name == "mcp-data.labs.internal") | .".id"' "$router") == "*2" ]] \
  || fail "mcp-data.labs.internal was added again, not adopted"

# A rule between VMs, made by hand below the drops: adopted, and moved above them.
[[ $(jq -r '."ip/firewall/filter"[] | select(.comment == "nix-config: labs: mcp-web to mcp-sandbox") | .".id"' "$router") == "*C" ]] \
  || fail "labs: mcp-web to mcp-sandbox was added again, not adopted"

# Every rule is above the one that it goes above: an edge's above the drop for the rest of its traffic, a VM's above
# every drop.
jq -e --argjson wanted "$wanted" '
  ."ip/firewall/filter" | map(.comment) as $order
  | [$wanted.rules[]] | any(.before == "labs: home ssh, rdp")
    and all(. as $w | ($order | index($w.comment)) < ($order | index($w.before)))
' "$router" > /dev/null || {
  jq -r '."ip/firewall/filter"[] | "\(.".id") \(.comment)"' "$router"
  fail "a rule is below the one that it goes above"
}

# What has the mark and is not wanted is gone, with no state to say that it was ever there.
jq -e '[."ip/dns/static"[] | select(.name == "gone.labs.internal")] + [."ip/firewall/filter"[] | select(.comment == "nix-config: labs: edge to gone")] == []' \
  "$router" > /dev/null || fail "gone.labs.internal or the rule to gone is still there"

# What does not have the mark is as it was: rules by hand, also one that looks like nix-config's, rules without a
# comment, their order, other records, also records of another type that have a wanted name.
untouched '[."ip/firewall/filter"[] | select(.".id" | IN("*1", "*2", "*4", "*5", "*6", "*9", "*A", "*B"))]' "a rule without the mark"
untouched '[."ip/dns/static"[] | select(.".id" | IN("*1", "*4", "*5", "*6"))]' "a DNS record without the mark"

homelab-router plan > /dev/null 2>&1 || fail "the second plan has changes"

# A second item for something nix-config has. A record by hand with a wanted name stays, and so does nix-config's:
# nothing changes. A second marked rule is a copy: one of the two goes, and the next plan has no changes.
put() {
  curl --fail --silent --show-error --request PUT --header "Content-Type: application/json" --data "$2" "$ROUTER_URL/rest/$1" > /dev/null
}
put ip/dns/static '{ "name": "mcp-data.labs.internal", "address": "10.9.9.9", "place-before": "*2" }'
cp "$router" "$before"
homelab-router plan > /dev/null 2>&1 || fail "a record by hand with the name of nix-config's record made changes"
homelab-router apply --yes --no-snapshot
untouched . "an apply beside a record by hand"
put ip/firewall/filter "$(jq -c '."ip/firewall/filter"[] | select(.".id" == "*3") | del(.".id") + { "place-before": "*3" }' "$router")"
homelab-router apply --yes --no-snapshot
[[ $(jq '[."ip/firewall/filter"[] | select(.comment == "nix-config: labs: edge to mcp-data")] | length' "$router") == 1 ]] \
  || fail "the copy of a marked rule is still there"
homelab-router plan > /dev/null 2>&1 || fail "the plan after a copy of a marked rule has changes"

# A host that leaves nix-config: its name is in the state, and is removed. Nothing else changes.
cp "$router" "$before"
rc=0
"$withoutDls" plan > "$TMPDIR/plan.txt" 2>&1 || rc=$?
[[ $rc == 2 ]] || fail "the plan without dls should have changes (exit $rc)"
grep -q 'remove the DNS record dls.labs.internal' "$TMPDIR/plan.txt" || fail "the plan does not remove dls.labs.internal"
untouched . "a plan changed the router"
"$withoutDls" apply --yes --no-snapshot
jq -e '[."ip/dns/static"[] | select(.name == "dls.labs.internal")] == []' "$router" > /dev/null || fail "dls.labs.internal is still there"
untouched '."ip/firewall/filter"' "the rules, when only a name left"
untouched '[."ip/dns/static"[] | select(.name != "dls.labs.internal")]' "another DNS record, when only dls left"
"$withoutDls" plan > /dev/null 2>&1 || fail "the plan after dls left has changes"
# And back: the name is added again.
homelab-router apply --yes --no-snapshot
jq -e '[."ip/dns/static"[] | select(.name == "dls.labs.internal")] | length == 1' "$router" > /dev/null || fail "dls.labs.internal did not come back"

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
grep -qx '# serial number = REDACTED' "$TMPDIR/export.rsc" || fail "the serial number is not redacted"
if grep -q $'\r' "$TMPDIR/export.rsc"; then fail "the export has CR"; fi
grep -q 'connection-state=new dst-address=10.100.1.11 dst-port=8102,9200-9299 protocol=tcp$' "$TMPDIR/export.rsc" \
  || fail "a wrapped line is not joined"
[[ $(wc -l < "$TMPDIR/export.rsc") == 13 ]] || fail "the export lost or gained lines"

# The backup, into a stand-in for a clone of Altirix/Mikrotik. Without .sops.yaml there is no key: nothing is written.
repo=$TMPDIR/mikrotik
mkdir "$repo"
if homelab-router backup "$repo" 2> /dev/null; then fail "a backup without .sops.yaml is not refused"; fi
[[ -z $(ls "$repo") ]] || fail "a refused backup left files"

age-keygen -o "$TMPDIR/age.txt" 2> /dev/null
printf 'creation_rules:\n  - path_regex: \\.secret\\.rsc$\n    age: %s\n' "$(age-keygen -y "$TMPDIR/age.txt")" > "$repo/.sops.yaml"
homelab-router backup "$repo"

# One file is the export without secrets. The other has the secrets, and only sops can read it.
cmp -s "$repo/rb4011.rsc" "$TMPDIR/export.rsc" || fail "rb4011.rsc is not the export without secrets"
# .attr-* is this script, which names both keys.
if grep -rl --exclude='.attr-*' -e A-TEST-PRIVATE-KEY -e 00112233 "$TMPDIR"; then fail "a secret is in a file as plain text"; fi
SOPS_AGE_KEY_FILE=$TMPDIR/age.txt sops decrypt "$repo/rb4011.secret.rsc" > "$TMPDIR/secret.rsc"
grep -qx 'add listen-port=13231 mtu=1420 name=wg-vpn private-key="A-TEST-PRIVATE-KEY="' "$TMPDIR/secret.rsc" \
  || fail "rb4011.secret.rsc does not have the WireGuard key"
grep -q 'exports/00112233445566778899aabbccddeeff0011223344556677/hostfile.txt' "$TMPDIR/secret.rsc" \
  || fail "rb4011.secret.rsc does not have the adlist's key"
[[ $(wc -l < "$TMPDIR/secret.rsc") == 13 ]] || fail "rb4011.secret.rsc lost or gained lines"
rm "$TMPDIR/secret.rsc"

# A user that cannot read secrets gets no backup: the files of the last one stay.
cp "$repo/rb4011.secret.rsc" "$TMPDIR/last.secret.rsc"
if ROUTER_SSH_NO_SECRETS=1 homelab-router backup "$repo" 2> /dev/null; then fail "a backup without secrets is not refused"; fi
cmp -s "$repo/rb4011.secret.rsc" "$TMPDIR/last.secret.rsc" || fail "a refused backup changed rb4011.secret.rsc"
rc=0
homelab-router backup 2> /dev/null || rc=$?
[[ $rc == 64 ]] || fail "backup without a directory should be a usage error (exit $rc)"

# The copy for agents: the same export, where the MCP server reads it on its VM.
export snapshotRoot=$TMPDIR/vm
mkdir -p "$snapshotRoot/var/lib/router-export"
homelab-router snapshot
cmp -s "$snapshotRoot/var/lib/router-export/router.rsc" "$TMPDIR/export.rsc" || fail "the snapshot is not the export without secrets"

# The password is in no file the tool leaves, also not in OpenTofu's plan, which is a zip file.
[[ -f $XDG_STATE_HOME/homelab-router/plan.bin ]] || fail "there is no plan file to look into"
python3 -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' "$XDG_STATE_HOME/homelab-router/plan.bin" "$TMPDIR/plan"
if grep -rq "$ROUTER_PASSWORD" "$XDG_STATE_HOME" "$TMPDIR/plan"; then fail "the password is in a file of the tool"; fi

touch "$out"
