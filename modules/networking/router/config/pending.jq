# What homelab-router changes on the router itself, after OpenTofu (../scripts/homelab-router.sh). OpenTofu adds and
# changes the names and rules that nix-config wants. It cannot remove what it never had in its state, and it does not
# move a rule. So this lists, from what the router has now:
#
#   remove  records and rules that nix-config owns and no longer wants, and a second copy of one it wants
#   move    wanted rules that are below the rule `rules_before`, where they match nothing
#
# nix-config owns a DNS record whose comment is `owner`, and a rule whose comment starts with `owner` and ": ".
# Everything else on the router is never in these lists.
#
# jq -n --slurpfile wanted <tfvars> --slurpfile dns <ip/dns/static> --slurpfile filter <ip/firewall/filter>

# Name or comment to the id of the first item that has it: the one main.tf adopts.
def first_by(field):
  reduce .[] as $item ({}; ($item[field] // null) as $key
    | if $key == null or has($key) then . else .[$key] = $item[".id"] end);

$wanted[0] as $w
| $dns[0] as $records
| $filter[0] as $rules
| ($w.owner + ": ") as $prefix
| ($records | first_by("name")) as $record_ids
| ($rules | first_by("comment")) as $rule_ids
| [$w.dns | keys[] | $record_ids[.] | select(. != null)] as $kept_records
| [$w.rules[] | ($rule_ids[.comment] // $rule_ids[.adopt_comment]) | select(. != null)] as $kept_rules
| ($rules | map(.[".id"])) as $order
| $rule_ids[$w.rules_before] as $anchor
| {
    remove: (
      [ $records[]
        | select((.comment // "") == $w.owner and (.[".id"] | IN($kept_records[]) | not))
        | { path: "ip/dns/static", id: .[".id"], text: "the DNS record \(.name // .regexp // "without a name") (\(.address // "no address"))" } ]
      + [ $rules[]
          | select(((.comment // "") | startswith($prefix)) and (.[".id"] | IN($kept_rules[]) | not))
          | { path: "ip/firewall/filter", id: .[".id"], text: "the rule \"\(.comment)\"" } ]
    ),
    move: (
      if $anchor == null then [ ] else
        [ $rules[]
          | select(.[".id"] | IN($kept_rules[]))
          | select(.[".id"] as $id | ($order | index($id)) > ($order | index($anchor)))
          | { id: .[".id"], text: "the rule \"\(.comment)\"" } ]
      end
    ),
    anchor: $anchor,
    before: $w.rules_before
  }
