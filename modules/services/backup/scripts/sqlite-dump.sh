# Copies each SQLite database given to $DEST/<its path> with SQLite's backup API: a consistent copy while the service
# keeps writing, which copying the file (and its -wal) isn't. Written beside it first, so a failed copy never
# replaces the last good one.
for db in "$@"; do
  # sqlite3 would make an empty one, e.g. before the service first started.
  if [ ! -e "$db" ]; then
    echo "$db: not there yet, skipped"
    continue
  fi
  out="$DEST$db"
  mkdir -p "$(dirname "$out")"
  rm -f "$out.tmp"
  # Waits for a writer holding the lock rather than failing at once.
  sqlite3 -cmd ".timeout 60000" "$db" ".backup '$out.tmp'"
  mv "$out.tmp" "$out"
done
