# Reports when each running instance of this member last got its daily snapshot, for node_exporter's textfile collector
# (SnapshotStale in the monitoring alerts): incus only logs a snapshot that fails, and prunes the old ones all the same.
# An instance without one counts from when it was made or last started. Stopped ones and those without a schedule are
# left out. Written whole, then renamed, so node_exporter never reads half a file.
# Env: SELF (this member's name), DIR (the textfile directory), PREFIX (of the daily snapshots' names)

# A deploy or a boot starts incus at the same time.
incus admin waitready --timeout 240

file=$DIR/incus-snapshots.prom
tmp=$(mktemp "$DIR/.incus-snapshots.XXXXXX")
trap 'rm -f "$tmp"' EXIT

cat > "$tmp" << 'METRIC'
# HELP homelab_incus_snapshot_timestamp_seconds When the instance last got its daily snapshot, or started without one.
# TYPE homelab_incus_snapshot_timestamp_seconds gauge
METRIC

# `none` is the location on a server without a cluster.
instances=$(incus query "/1.0/instances?recursion=1&all-projects=true" | jq -r --arg self "$SELF" '
  .[]
  | select(.location == $self or .location == "none")
  | select(.status == "Running")
  | select((.expanded_config["snapshots.schedule"] // "") | . != "" and . != "@never")
  | "\(.name)=\(.project)"')

for entry in $instances; do
  instance=${entry%%=*}
  project=${entry#*=}
  snapshots=$(incus query "/1.0/instances/$instance/snapshots?recursion=1&project=$project")
  incus query "/1.0/instances/$instance?project=$project" | jq -r --argjson snapshots "$snapshots" --arg prefix "$PREFIX" '
    def seconds: sub("\\..*Z$"; "Z") | fromdate;
    ([.created_at, .last_used_at] + [$snapshots[] | select(.name | startswith($prefix)) | .created_at]
      | map(seconds) | max) as $last
    | "homelab_incus_snapshot_timestamp_seconds{name=\"\(.name)\"} \($last)"' >> "$tmp"
done

chmod 644 "$tmp"
mv "$tmp" "$file"
