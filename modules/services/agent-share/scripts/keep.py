"""The share's keeper: takes finished files out of each project's incoming directory and cleans up old ones.

It copies a file instead of moving it, so a client that still has the original open can't change what others read. The
copy belongs to the keeper, and no client can write where it lies. A name is never used twice at the same time.
"""
import json
import os
import re
import stat
import sys
import time

ROOT = sys.argv[1]
CONFIG = json.loads(sys.argv[2])
NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,120}")
DAY = 86400
# The disk notes a read once a day (relatime), so a file that looks unused for a day may be in use.
IN_USE = 2 * DAY
LEFTOVER = DAY
stuck = set()


def files_of(directory):
    """The project's files: last use, size, path. Least recently used first."""
    found = []
    for entry in os.scandir(directory):
        if not entry.name.startswith("."):
            s = entry.stat(follow_symlinks=False)
            found.append((max(s.st_atime, s.st_mtime), s.st_size, entry.path))
    return sorted(found)


def drop(path, why):
    print(f"removed {os.path.relpath(path, ROOT)}: {why}", flush=True)
    os.unlink(path)


def clean(directory, limit, need=0):
    """Remove what nobody used for long, then the least recently used until `need` more bytes fit. False: no room."""
    now = time.time()
    found = files_of(directory)
    total = sum(f[1] for f in found)
    if need > limit:
        return False
    # Only files that may go, and only if that makes enough room.
    idle = sum(f[1] for f in found if now - f[0] > IN_USE)
    if total - idle + need > limit:
        return False
    for used, size, path in found:
        if now - used > CONFIG["unusedDays"] * DAY:
            drop(path, f"not used for {CONFIG['unusedDays']} days")
        elif total + need > limit and now - used > IN_USE:
            drop(path, "least recently used, the project is at its limit")
        else:
            continue
        total -= size
    return True


def take(source, directory, name, limit):
    fd = os.open(source, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with open(fd, "rb") as reader:
        info = os.fstat(fd)
        target = os.path.join(directory, name)
        if not stat.S_ISREG(info.st_mode) or not NAME.fullmatch(name):
            return "not a plain file with a plain name"
        if os.path.lexists(target):
            return "the name is taken"
        if not clean(directory, limit, info.st_size):
            return "no room"
        partial = os.path.join(directory, ".partial")
        with open(partial, "wb") as writer:
            left = info.st_size
            while left and (block := reader.read(min(left, 1 << 22))):
                writer.write(block)
                left -= len(block)
            writer.flush()
            os.fsync(writer.fileno())
        os.chmod(partial, 0o444)
        os.rename(partial, target)
    return None


def round_of(project, limit):
    incoming = os.path.join(ROOT, "incoming", project)
    directory = os.path.join(ROOT, "files", project)
    for entry in list(os.scandir(incoming)):
        if entry.path in stuck:
            continue
        # One odd entry must not hold up the rest, so whatever goes wrong with it, it is refused and removed.
        try:
            if entry.name.startswith("."):
                # Still being written, or its writer died.
                if time.time() - entry.stat(follow_symlinks=False).st_mtime < LEFTOVER:
                    continue
                why = "never finished"
            else:
                why = take(entry.path, directory, entry.name, limit)
        except BlockingIOError:
            # NFS lent the file to the client that wrote it. This try asks for it back, the next one gets it.
            continue
        except OSError as e:
            why = e.strerror
        print(f"{project}/{entry.name}: {f'refused, {why}' if why else 'added'}", flush=True)
        try:
            os.unlink(entry.path)
        except OSError as e:
            # A directory, which put never makes. Left there.
            stuck.add(entry.path)
            print(f"{project}/{entry.name}: can't remove it, {e.strerror}", flush=True)


def main():
    cleaned = 0
    while True:
        for project, limit in CONFIG["projects"].items():
            try:
                round_of(project, limit)
                if time.time() - cleaned > 3600:
                    clean(os.path.join(ROOT, "files", project), limit)
            except OSError as e:
                # One project's trouble must not stop the others.
                print(f"{project}: {e}", flush=True)
        if time.time() - cleaned > 3600:
            cleaned = time.time()
        time.sleep(2)


if __name__ == "__main__":
    main()
