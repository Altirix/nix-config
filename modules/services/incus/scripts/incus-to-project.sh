# Moves VMs of the cluster to the project that this repo gives them (README.md, Projects), on whichever member they run.
# A running VM is off while its disk is copied, then starts again. One that is already there is left alone.
# Args: VM names
# Env: PROJECTS ("instance=project ...")
if (($# == 0)); then
  echo "usage: incus-to-project <vm>..." >&2
  exit 1
fi

# Only for the copy: without a snapshot, ZFS makes the new disk a clone, and keeps the old one for as long as it lives.
snapshot=before-project

move() {
  local vm=$1 to=$2 from=$3 info
  info=$(incus query "/1.0/instances/$vm?project=$from")

  incus snapshot create --project "$from" "$vm" "$snapshot" --reuse
  incus move --project "$from" "$vm" --target-project "$to"
  incus snapshot delete --project "$to" "$vm" "$snapshot"

  # Incus writes the disk's size into the VM when it is not the default profile's. There it would hide homelab.vm.disk.
  if jq -e '.devices | has("root") | not' <<< "$info" > /dev/null \
    && incus query "/1.0/instances/$vm?project=$to" | jq -e '.devices | has("root")' > /dev/null; then
    incus config device remove --project "$to" "$vm" root
  fi
}

project_of() {
  # The list has only paths: /1.0/instances/<name>, with ?project= outside the default project.
  incus query "/1.0/instances?all-projects=true" | jq -r --arg name "$1" '
    [.[] | capture("^/1.0/instances/(?<name>[^?]+)(\\?project=(?<project>.+))?$") | select(.name == $name)
      | .project // "default"] | join(" ")'
}

for vm in "$@"; do
  to=""
  for entry in $PROJECTS; do
    if [[ ${entry%%=*} == "$vm" ]]; then
      to=${entry#*=}
    fi
  done
  if [[ -z $to ]]; then
    echo "$vm: this repo gives it no project" >&2
    exit 1
  fi

  from=$(project_of "$vm")
  if [[ -z $from ]]; then
    echo "$vm: no such VM" >&2
    exit 1
  elif [[ $from == *" "* ]]; then
    echo "$vm: in more than one project: $from" >&2
    exit 1
  elif [[ $from == "$to" ]]; then
    echo "$vm: already in $to"
    continue
  fi

  running=0
  if [[ $(incus query "/1.0/instances/$vm?project=$from" | jq -r .status) == Running ]]; then
    running=1
    echo "$vm: stopping"
    if ! incus stop --project "$from" "$vm" --timeout 300; then
      echo "$vm: did not stop in 5 minutes, not moved. It may still turn itself off: look at it" >&2
      exit 1
    fi
  fi

  echo "$vm: moving from $from to $to"
  # In a subshell of its own, so a step that fails still lets the VM start again, wherever it is by then.
  failed=0
  set +e
  (
    set -e
    move "$vm" "$to" "$from"
  )
  failed=$?
  set -e

  if ((running)); then
    incus start --project "$(project_of "$vm")" "$vm"
  fi
  if ((failed)); then
    echo "$vm: failed, it is in $(project_of "$vm")" >&2
    exit 1
  fi
  echo "$vm: done"
done
