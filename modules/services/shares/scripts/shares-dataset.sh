# Makes one share's dataset if it is missing, sets its properties and mounts it.
# Args: dataset mountpoint property=value ...
dataset=$1
mountpoint=$2
shift 2

options=()
for property in "$@"; do
  options+=(-o "$property")
done

if zfs list -H "$dataset" > /dev/null 2>&1; then
  zfs set "$@" "$dataset"
else
  zfs create -o mountpoint="$mountpoint" "${options[@]}" "$dataset"
fi

if [[ $(zfs get -H -o value mounted "$dataset") != yes ]]; then
  zfs mount "$dataset"
fi

# What the VMs get.
mkdir -p "$mountpoint/data"
