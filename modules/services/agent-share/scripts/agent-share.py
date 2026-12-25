"""agent-share: big generated files that every firmware VM can read: drive images, save points, long logs.

  agent-share put FILE [NAME]   add a file, or a directory as NAME.tar.zst. It can't be changed afterwards.
  agent-share list              what is there: size, last change, path

Files are read straight from the printed path. Copy one before a program that writes to it.
"""
import os
import re
import shutil
import subprocess
import sys
import time

FILES = "/mnt/share/files"
INCOMING = "/mnt/share/incoming"
PROJECT = os.environ["AGENT_SHARE_PROJECT"]


def fail(text):
    sys.exit(f"agent-share: {text}")


def put(source, name=None):
    folder = os.path.isdir(source)
    name = name or os.path.basename(os.path.abspath(source))
    if folder and not name.endswith(".tar.zst"):
        name += ".tar.zst"
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,120}", name):
        fail(f"{name!r} is not a plain name (letters, digits, dot, dash, underscore)")
    target = os.path.join(FILES, PROJECT, name)
    if os.path.exists(target):
        fail(f"{target} exists, choose another name")
    ready = os.path.join(INCOMING, name)
    partial = os.path.join(INCOMING, f".{os.getpid()}-{time.time_ns()}")
    try:
        with open(partial, "xb") as out:
            if folder:
                subprocess.run(["tar", "--zstd", "-cf", "-", "-C", source, "."], stdout=out, check=True)  # noqa: S603, S607
            else:
                with open(source, "rb") as data:
                    shutil.copyfileobj(data, out, 1 << 22)
            out.flush()
            os.fsync(out.fileno())
        os.link(partial, ready)  # Fails if another session is adding the same name.
    except FileExistsError:
        fail(f"another session is adding {name} now")
    finally:
        if os.path.exists(partial):
            os.unlink(partial)
    deadline = time.time() + 900
    while os.path.exists(ready):
        if time.time() > deadline:
            fail(f"the share did not take {name} in 15 minutes, its keeper may be down")
        time.sleep(0.5)
    if not os.path.exists(target):
        fail(f"the share refused {name}: no room in {PROJECT}'s part, or the name was just taken")
    print(target)


def show():
    for project in sorted(os.listdir(FILES)):
        with os.scandir(os.path.join(FILES, project)) as entries:
            for entry in sorted((e for e in entries if not e.name.startswith(".")), key=lambda e: e.name):
                s = entry.stat()
                print(f"{s.st_size / (1 << 20):9.1f}M  {time.strftime('%Y-%m-%d %H:%M', time.localtime(s.st_mtime))}  {entry.path}")


def main():
    args = sys.argv[1:]
    try:
        if args[:1] == ["put"] and len(args) in (2, 3):
            put(*args[1:])
        elif args == ["list"]:
            show()
        else:
            print(__doc__.strip())
            sys.exit(0 if args in (["-h"], ["--help"]) else 64)
    except (OSError, subprocess.CalledProcessError) as e:
        fail(e)


if __name__ == "__main__":
    main()
