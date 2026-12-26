# Usage: firmware-metrics published|refused <file>. Writes a value for node_exporter's textfile collector (the
# FirmwarePublishStale and FirmwareKeyRefused alerts). Written whole, then renamed.
case $1 in
  published)
    name=homelab_firmware_published_timestamp_seconds
    help="When the released firmware was last made without an error."
    type=gauge
    value=$(date +%s)
    ;;
  refused)
    name=homelab_firmware_refused_total
    help="Requests to the firmware address without a valid key, since the log was rotated."
    type=counter
    value=0
    if [[ -e /var/log/nginx/firmware-refused.log ]]; then value=$(wc -l < /var/log/nginx/firmware-refused.log); fi
    ;;
esac
printf '# HELP %s %s\n# TYPE %s %s\n%s %s\n' "$name" "$help" "$name" "$type" "$name" "$value" > "$2.new"
chmod 644 "$2.new"
mv "$2.new" "$2"
