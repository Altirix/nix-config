# Joins the cluster through any member, or creates it on the seed, then applies the cluster-wide preseed.
# Without SEED it is a server on its own: only the preseed and what follows it.
# Env: SERVER_NAME, SEED (or empty), PEERS ("ip ..."), SEED_PRESEED, JOIN_PRESEED, PRESEED,
#      CERTIFICATES ("name=path ..."), JOIN_CERT, JOIN_KEY, INSTANCE_PROFILES ("instance=profile,... ..."),
#      WINDOWS_UNATTEND ("pool volume iso", or empty), METRICS_CERT (path, or empty), METRICS_NAME
incus admin waitready --timeout 60

if [[ -n $SEED ]] && ! incus cluster list > /dev/null 2>&1; then
  # Separate client config so the join cert never touches root's incus remotes.
  conf=$(mktemp -d)
  trap 'rm -rf "$conf"' EXIT
  install -m 0600 "$JOIN_CERT" "$conf/client.crt"
  install -m 0600 "$JOIN_KEY" "$conf/client.key"

  # The seed tries peers first too, so a reinstalled seed rejoins instead of forking a second cluster.
  token=""
  member=""
  for peer in $PEERS; do
    # Incus only listens there once it is in the cluster.
    if timeout 5 bash -c "exec 3<> /dev/tcp/$peer/8443" 2> /dev/null; then
      member=$peer
    fi
    INCUS_CONF=$conf incus remote add peer "https://$peer:8443" --accept-certificate --auth-type tls < /dev/null > /dev/null 2>&1 || continue
    INCUS_CONF=$conf incus cluster revoke-token "peer:$SERVER_NAME" > /dev/null 2>&1 || true
    if token=$(INCUS_CONF=$conf incus cluster add "peer:$SERVER_NAME" --quiet 2> /dev/null); then
      break
    fi
    token=""
    INCUS_CONF=$conf incus remote remove peer
  done

  if [[ -n $token ]]; then
    jq --arg token "$token" '.cluster.cluster_token = $token' "$JOIN_PRESEED" | incus admin init --preseed
  elif [[ -n $member ]]; then
    # Never the seed preseed here: it would leave half-made pools behind that stop a later join.
    echo "$member is in a cluster but gave no join token: is $SERVER_NAME still in its 'incus cluster list'?" >&2
    exit 1
  elif [[ $SERVER_NAME == "$SEED" ]]; then
    incus admin init --preseed < "$SEED_PRESEED"
  else
    echo "no cluster member handed out a join token yet" >&2
    exit 1
  fi
fi

for entry in $CERTIFICATES; do
  name=${entry%%=*}
  cert=${entry#*=}
  fingerprint=$(openssl x509 -in "$cert" -noout -fingerprint -sha256 | cut -d= -f2 | tr -d : | tr '[:upper:]' '[:lower:]')
  incus query "/1.0/certificates/$fingerprint" > /dev/null 2>&1 || incus config trust add-certificate "$cert" --name "$name"
done

# This member's metrics certificate (incus-metrics-cert.sh), as type metrics: it reads /1.0/metrics and nothing else.
if [[ -n $METRICS_CERT ]]; then
  fingerprint=$(openssl x509 -in "$METRICS_CERT" -noout -fingerprint -sha256 | cut -d= -f2 | tr -d : | tr '[:upper:]' '[:lower:]')
  incus query "/1.0/certificates/$fingerprint" > /dev/null 2>&1 \
    || incus config trust add-certificate "$METRICS_CERT" --name "$METRICS_NAME" --type metrics
fi

incus admin init --preseed < "$PRESEED"

# Added after the preseed so the profiles exist. Instances that don't exist yet get them on a later start.
# In whichever project each instance is: the paths in the list carry it, and `incus query` takes them as they are.
instances=$(incus query "/1.0/instances?all-projects=true" | jq -r '.[]')
profiles_of() {
  incus query "$1" 2> /dev/null | jq -r '.profiles | join(" ")'
}
for entry in $INSTANCE_PROFILES; do
  instance=${entry%%=*}
  profiles=${entry#*=}
  path=$(grep -m 1 -E "^/1.0/instances/$instance(\?|$)" <<< "$instances") || continue
  project=default
  [[ $path != *"?project="* ]] || project=${path#*"?project="}
  current=$(profiles_of "$path") || continue
  for profile in ${profiles//,/ }; do
    # In a project that it doesn't belong in. It has no network, but that must not stop the rest.
    if ! incus query "/1.0/profiles/$profile?project=$project" > /dev/null 2>&1; then
      echo "$instance: its project $project has no profile $profile (README.md, Projects)" >&2
      continue
    fi
    # Every member runs this, another may have added it in the meantime.
    [[ " $current " == *" $profile "* ]] || incus profile add --project "$project" "$instance" "$profile" \
      || [[ " $(profiles_of "$path") " == *" $profile "* ]]
  done
done

# Attached per VM for the install only, so the preseed never points at it. The description says which build it is,
# ISO volumes refuse any config change, user.* included. A changed one is replaced unless a VM mid-install still has
# it attached, then the next start does. Every member runs this, one losing a race fails and retries.
if [[ -n $WINDOWS_UNATTEND ]]; then
  read -r pool volume iso <<< "$WINDOWS_UNATTEND"
  current=$(incus storage volume get -p "$pool" "custom/$volume" description 2> /dev/null) || current=missing
  if [[ $current != "$iso" ]]; then
    if [[ $current == missing ]] || incus storage volume delete "$pool" "custom/$volume"; then
      incus storage volume import "$pool" "$iso" "$volume" --type=iso
      incus storage volume set -p "$pool" "custom/$volume" description="$iso"
    fi
  fi
fi
