# After a job, however it ended: its folder, with the runner's own files, and what ci-control handed over. In the VM's own
# view of the disk (nsenter), the unit's can't remove a folder that is mounted in it.
nsenter --target 1 --mount -- "$(command -v rm)" -rf --one-file-system "$@"
