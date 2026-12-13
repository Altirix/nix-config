# What homelab-router knows of the router before each plan (../scripts/homelab-router.sh), from what the router has
# now. This file is the one place that says what nix-config owns and what it adopts. main.tf reads the answer.
#
#   adopt   for each wanted name and rule, the id of the item on the router that is it. OpenTofu imports those.
#   anchor  the id of the rule `rules_before`, null when the router has none
#   remove  records and rules that nix-config owns and that are not in `adopt`: no host asks for them, or they
#           are a second copy
#   move    adopted rules that are below the anchor, where they match nothing
#
# nix-config owns a DNS record whose comment is `owner`, and a rule whose comment starts with `owner` and ": ".
# An item without that mark is never in `remove`. It is in `adopt` only when a host asks for its name (an A record)
# or for its comment (`adopt_comment`, a rule from before the mark), and no item with the mark is there.
#
# OpenTofu removes nothing and moves nothing: it cannot remove what was never in its state. The tool does both
# from `remove` and `move`, after OpenTofu.
#
# jq -n --slurpfile wanted <tfvars> --slurpfile dns <ip/dns/static> --slurpfile filter <ip/firewall/filter>

$wanted[0] as $w
| $dns[0] as $records
| $filter[0] as $rules
| ($w.owner + ": ") as $prefix
| {
    dns: (
      $w.dns
      | with_entries(.key as $name
          # RouterOS leaves the type out of some A records. A record of another type is never the host's name.
          | [$records[] | select(.name? == $name and (.type // "A") == "A")] as $same
          | .value = (([$same[] | select((.comment // "") == $w.owner)][0] // $same[0]) | .[".id"]?))
      | with_entries(select(.value != null))
    ),
    rules: (
      $w.rules
      | with_entries(.value as $rule
          | .value = (([$rules[] | select(.comment? == $rule.comment)][0]
              // [$rules[] | select(.comment? == $rule.adopt_comment)][0]) | .[".id"]?))
      | with_entries(select(.value != null))
    )
  } as $adopt
| [$adopt.dns[]] as $kept_records
| [$adopt.rules[]] as $kept_rules
| ($rules | map(.[".id"])) as $order
| ([$rules[] | select(.comment? == $w.rules_before)][0] | .[".id"]?) as $anchor
| {
    adopt: $adopt,
    anchor: $anchor,
    before: $w.rules_before,
    remove: (
      [ $records[]
        | select((.comment // "") == $w.owner and (.[".id"] | IN($kept_records[]) | not))
        | { path: "ip/dns/static", id: .[".id"], text: "the DNS record \(.name // .regexp // "without a name") (\(.address // .cname // "no address"))" } ]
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
    )
  }
