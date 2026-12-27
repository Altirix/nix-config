# Usage: files-limit <volume> <project id> <GiB> <directory>...
# Puts the directories, together, under one ext4 project quota. Everything made in them later is under it too.
volume=$1
project=$2
size=$3
shift 3

for dir in "$@"; do
  mkdir -p "$dir"
  # What is in there already: only once, not at every start. The directory itself comes last, so a run that stops
  # halfway starts over.
  if [[ $(lsattr -dp "$dir" | awk '{ print $1 }') != "$project" ]]; then
    find "$dir" -type f -exec chattr -p "$project" {} +
    find "$dir" -depth -type d -exec chattr +P -p "$project" {} +
  fi
done
setquota -P "$project" 0 "${size}G" 0 0 "$volume"
