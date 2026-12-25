# The script of tests/restore.nix, after restore-<service>.py, which defines:
#   ready(host)       waits until the service answers
#   fill(host)        puts data in and returns what `check` needs
#   check(host, kept) the data is there and the service takes more
#   is_fresh(host, kept)  none of it is there
#   restore(host)     the steps of modules/services/backup/README.md
backup.start()
before.start()
backup.wait_for_unit("restic-rest-server.socket")
ready(before)

with subtest("the machine holds data and is backed up"):
    kept = fill(before)
    before.succeed("systemctl start restic-backups-offsite.service")

with subtest("the machine is lost, the fresh one has none of its data"):
    before.crash()
    after.start()
    ready(after)
    is_fresh(after, kept)

with subtest("restored as the README says, it's all back"):
    restore(after)
    ready(after)
    check(after, kept)

with subtest("it's still there after a reboot"):
    after.shutdown()
    after.start()
    ready(after)
    check(after, kept)
