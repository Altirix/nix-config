# Usage: firmware-key new | drop-old | list. The read key of the internet address. `new` prints a new key, once, and the
# one before it goes on working until `drop-old`, so that a key is changed without a gap.
dir=/var/lib/firmware-key
[[ $(id -u) == 0 ]] || {
  echo "run it with sudo" >&2
  exit 1
}

# nginx reads these in the map of config/http.conf. A key is hex, so nothing in it is special to a pattern.
case ${1:-} in
  new)
    key=$(openssl rand -hex 32)
    if [[ -e $dir/new.conf ]]; then mv "$dir/new.conf" "$dir/old.conf"; fi
    install -m 0640 -o root -g nginx /dev/stdin "$dir/new.conf" <<< "\"~^Bearer $key\$\" 1;"
    systemctl reload nginx.service
    echo "$key"
    if [[ -e $dir/old.conf ]]; then echo "The key before it still works. When nobody uses it any more: firmware-key drop-old" >&2; fi
    ;;
  drop-old)
    rm -f "$dir/old.conf"
    systemctl reload nginx.service
    ;;
  list)
    for f in "$dir"/*.conf; do
      if [[ -e $f ]]; then echo "$(basename "$f" .conf), made $(date -r "$f" +%F)"; fi
    done
    ;;
  *)
    echo "usage: firmware-key new | drop-old | list" >&2
    exit 2
    ;;
esac
