# Prints this host's packages to the journal, which the monitoring VM collects (../README.md): the names of every store
# path of the running system and of the kernel it booted, and `<package>!<CVE>` for what nixpkgs patches in them.
# Many names to a line, each line with the run and its place in it, so that the scan sees if one is missing.
# Env: PATCHED (lines `<package> <CVE>`, patched.py), SYSTEM
per_line=100

paths=$(nix-store --query --requisites "$SYSTEM")
# A new kernel only runs after a reboot. WSL and containers boot none of ours.
if kernel=$(readlink -e /run/booted-system/kernel); then
  paths+=$'\n'$kernel
fi

# /nix/store/<hash>-openssl-3.5.4/... to openssl-3.5.4, only what has a version.
names=$(cut -d/ -f4 <<< "$paths" | cut -c34- | grep -E -- '-[0-9]' | sort -u)
# A patch counts for git-minimal-2.51.0 when it is git's: every start of the name up to a dash is looked up.
patches=$(awk '
  NR == FNR {
    sub(/-[0-9].*/, "")
    count = split($0, parts, "-")
    name = parts[1]
    have[name]
    for (i = 2; i <= count; i++) { name = name "-" parts[i]; have[name] }
    next
  }
  $1 in have { print $1 "!" $2 }
' <(printf '%s\n' "$names") "$PATCHED")

mapfile -t entries <<< "$names${patches:+$'\n'$patches}"
run=$(date +%s)
lines=$(((${#entries[@]} + per_line - 1) / per_line))
for ((i = 0; i < lines; i++)); do
  echo "packages $run $((i + 1))/$lines ${entries[*]:i*per_line:per_line}"
done
