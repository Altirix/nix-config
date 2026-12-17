# Records that a backup job finished, for node_exporter's textfile collector (BackupStale in the monitoring alerts).
# Runs after the job succeeds. Written whole, then renamed, so node_exporter never reads half a file.
# Args: <job> <directory>
job=$1
dir=$2
[[ -d $dir ]] || exit 0

file="$dir/restic-$job.prom"
cat > "$file.new" << METRIC
# HELP restic_last_success_timestamp_seconds When the restic job last finished without error.
# TYPE restic_last_success_timestamp_seconds gauge
restic_last_success_timestamp_seconds{restic_job="$job"} $(date +%s)
METRIC
chmod 644 "$file.new"
mv "$file.new" "$file"
