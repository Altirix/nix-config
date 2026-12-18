# Moves the projects of the old REA layout (/var/lib/rea/<project>/{samples,shared,scratch,home}) to Switchboard,
# one time, as root on the mcp-sandbox VM:
#
#   rea-migrate [<project>=<repo> ...]
#
# For each old project it makes a Switchboard project of kind rea (with the repo, when given), uploads each sample
# through the portal, then moves the old folder to /var/lib/rea/legacy/<project>. shared/ (evidence, Ghidra
# projects) and home/ stay there, for the owner to commit what they want to the project's repo. Run it again after
# a failure: a project or sample that exists already is kept.

root=/var/lib/rea
legacy=$root/legacy
portal=http://127.0.0.1:@portalPort@/api/v1

declare -A repos=()
for arg in "$@"; do
  repos[${arg%%=*}]=${arg#*=}
done

# Prints the HTTP status, and the portal's answer on stderr when it is not a success.
reply=$(mktemp)
trap 'rm -f "$reply"' EXIT
call() {
  local code
  code=$(curl --silent --show-error --output "$reply" --write-out '%{http_code}' \
    -H 'X-Forwarded-User: rea-migrate' -H 'X-Portal-Request: 1' "$@")
  case $code in 2??) ;; *) cat "$reply" >&2 ;; esac
  echo "$code"
}

install -d -m 0700 "$legacy"

for dir in "$root"/*/; do
  project=$(basename "$dir")
  case $project in switchboard | legacy | lost+found) continue ;; esac
  [ -d "$dir/samples" ] || continue

  echo "== $project"
  body=$(jq -cn --arg name "$project" --arg repo "${repos[$project]:-}" \
    '{name: $name, kind: "rea"} + (if $repo == "" then {} else {repo: $repo} end)')
  code=$(call -X POST -H 'Content-Type: application/json' --data "$body" "$portal/projects")
  case $code in
    2??) echo "project made" ;;
    409) echo "project exists, kept" ;;
    *)
      echo "cannot make project $project (HTTP $code), its folder stays" >&2
      continue
      ;;
  esac

  failed=0
  while IFS= read -r -d '' sample; do
    name=$(basename "$sample")
    code=$(call -X PUT --data-binary "@$sample" "$portal/projects/$project/samples/$(jq -rn --arg n "$name" '$n|@uri')")
    case $code in
      2??) echo "sample $name" ;;
      *)
        echo "cannot upload $name (HTTP $code)" >&2
        failed=1
        ;;
    esac
  done < <(find "$dir/samples" -maxdepth 1 -type f -print0)

  if [ "$failed" = 1 ]; then
    echo "$project: a sample failed, its folder stays in $root" >&2
    continue
  fi
  mv "$dir" "$legacy/$project"
  echo "old folder now in $legacy/$project"
done
