# Reports what no exporter does, for node_exporter's textfile collector: the errors ZFS counted on each disk of a pool,
# also while the pool is still online, and whether each disk answers SMART. smartctl_exporter keeps showing the last good
# answer of a disk that stopped. NVMe wear and media errors are here too, by serial number: sda or nvme0 can be another
# disk after a reboot. Written whole, then renamed, so node_exporter never reads half a file.
# Env: DIR (the textfile directory), ZFS, SMART (1 to report them), TYPES (JSON, name in
# /dev/disk/by-id to smartctl -d type)
file=$DIR/disks.prom
tmp=$(mktemp "$DIR/.disks.XXXXXX")
trap 'rm -f "$tmp"' EXIT

if [[ $ZFS == 1 ]]; then
  # Every disk below a pool, its log, cache and spare disks too.
  zpool status -j --json-int | jq -r '
    "# HELP homelab_zpool_disk_errors Errors ZFS counted on the disk since the import or the last zpool clear.",
    "# TYPE homelab_zpool_disk_errors gauge",
    ([.pools // {} | .[] | .name as $pool
      | .. | objects | select(.vdev_type == "disk" and has("read_errors"))
      | {zpool: $pool, disk: .name} as $labels
      | {read: .read_errors, write: .write_errors, checksum: .checksum_errors} | to_entries[]
      | "homelab_zpool_disk_errors{zpool=\($labels.zpool | @json),disk=\($labels.disk | @json),kind=\"\(.key)\"} \(.value)"]
      | unique[])' >> "$tmp"
fi

if [[ $SMART == 1 ]]; then
  # By the disk's name now: sda or nvme0n1.
  declare -A type_of
  while IFS=$'\t' read -r id type; do
    type_of[$(basename "$(readlink -f "/dev/disk/by-id/$id")")]=$type
  done < <(jq -r 'to_entries[] | [.key, .value] | @tsv' <<< "$TYPES")

  # The disks themselves, not zvols or Ceph's block devices.
  lsblk -dnJ -o NAME,MODEL,SERIAL | jq -c '.blockdevices[] | select(.name | test("^(sd|nvme)"))' | while read -r disk; do
    # Its exit status is a mask, also in the JSON: 1, 2 and 4 are a disk or a command that failed. A sleeping disk is not
    # woken, and counts as fine. A disk that hangs gives no JSON.
    name=$(jq -r .name <<< "$disk")
    answer=$(timeout 30 smartctl --json --nocheck=standby,0 --info --health --attributes \
      --device="${type_of[$name]:-auto}" "/dev/$name") || true
    jq -c --argjson disk "$disk" -n '(input? // {}) as $smart | {
      labels: "model=\($disk.model // "" | @json),serial=\($disk.serial // $disk.name | @json)",
      readable: (($smart.smartctl.exit_status // 1) % 8 == 0),
      media: $smart.nvme_smart_health_information_log.media_errors,
      wear: $smart.nvme_smart_health_information_log.percentage_used
    }' <<< "$answer"
  done | jq -rs '
    # Two disks behind the same kind of USB bridge can show one serial number. A series twice, and node_exporter drops the file.
    unique_by(.labels) as $disks
    | def metric($name; $help; value):
        "# HELP \($name) \($help)", "# TYPE \($name) gauge",
        ($disks[] | value as $value | select($value != null) | "\($name){\(.labels)} \($value)");
      metric("homelab_disk_smart_readable"; "1 if the disk answers SMART, 0 if not."; if .readable then 1 else 0 end),
      metric("homelab_disk_media_errors"; "Media errors over the life of the NVMe disk."; .media),
      metric("homelab_disk_wear_percent"; "How much of its rated writes the NVMe disk has used."; .wear)' >> "$tmp"
fi

chmod 644 "$tmp"
mv "$tmp" "$file"
