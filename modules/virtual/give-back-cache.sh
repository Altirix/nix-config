# Drops the quarter of the page cache that was not read for the longest time, so the balloon device can hand it back to
# the hypervisor (modules/services/incus/README.md, Memory). The kernel picks the files, as when memory runs out.
# Without this, a VM keeps every file it ever read, up to its limit. What a program holds itself is left alone
# (swappiness=0), and so is a small cache: it is mostly the programs' own files.
cache=$(awk '/^(Active|Inactive)\(file\):/ { kib += $2 } END { print kib }' /proc/meminfo)
if ((cache < 256 * 1024)); then
  exit 0
fi
# The write fails when the kernel finds less than that to drop.
echo "$((cache / 4))K swappiness=0" 2> /dev/null > /sys/fs/cgroup/memory.reclaim || true
