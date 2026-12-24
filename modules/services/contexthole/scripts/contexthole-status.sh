# What the monitoring VM may know about the honeypot: when the trap last gave a sign of life, when its log was last
# fetched, when it last lost events, and if its server shows another host key. Only numbers leave here, because the
# files hold what a taken-over trap wrote.
# Env: COPY (the copy of the trap's log), OUT (node_exporter's textfile directory)
[[ -e $COPY/link.json ]] || exit 0

# The pulse is missing until the first fetch. head: a huge file must not fill the memory.
pulse=$(head -c 1000000 "$COPY/pulse.json" 2> /dev/null || true)

head -c 1000000 "$COPY/link.json" | jq -r --arg pulse "$pulse" '
  def seconds: try (sub("\\.[0-9]+"; "") | fromdateiso8601 | [., 0] | max) catch 0;
  "contexthole_pulse_timestamp_seconds \($pulse | try (fromjson | .t) catch "" | seconds)",
  "contexthole_link_timestamp_seconds \(.t | seconds)",
  "contexthole_log_replaced_timestamp_seconds \(.replaced | seconds)",
  "contexthole_hostkey_changed \(if .trouble == "hostkey" then 1 else 0 end)"
' > "$OUT/contexthole.tmp"
mv "$OUT/contexthole.tmp" "$OUT/contexthole.prom"
