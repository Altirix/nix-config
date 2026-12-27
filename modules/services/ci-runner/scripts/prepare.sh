# Before a long test: gives its repo's folder to this job's user, which is a new one for each job.
unit=$1 repo_file=$2 keep=$3

uid=$(systemctl show --property=UID --value "$unit")
if ! [[ $uid =~ ^[1-9][0-9]*$ ]]; then
  echo "no user for $unit: '$uid'" >&2
  exit 1
fi
repo=$(< "$repo_file")
folder=$keep/${repo/\//__}
mkdir -p "$folder"
chmod 0700 "$folder"
chown --recursive --no-dereference "$uid:$uid" "$folder"
