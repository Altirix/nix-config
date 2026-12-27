"""agent-files: keeps the files that sessions of one project share (README.md, Shared files).

A session never gets at the folder. To put a file, it hands over an open file, and this service copies it. To get one, it
is handed the file, open to read. So a file is never changed after it was put, and a project reaches only its own.
"""
import json
import os
import re
import socket
import sys
import tempfile
import threading
import time
from pathlib import Path

from caller import caller

ROOT = Path(os.environ["STATE_DIRECTORY"])
LIMIT = int(os.environ["AGENT_FILES_LIMIT"]) << 30
IDLE_SECONDS = int(os.environ["AGENT_FILES_IDLE_DAYS"]) * 86400
CHUNK = 1 << 20
NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+-]{0,199}")
# One at a time for each project, so that two files together don't go over the limit.
adding = {}
adding_lock = threading.Lock()


def gib(size):
    return f"{size / (1 << 30):.1f}G"


def allocated(info):
    return info.st_blocks * 512


def files(folder):
    """What the project shares, the least recently used first."""
    entries = []
    for path in folder.glob("*"):
        info = path.stat()
        entries.append((info.st_mtime, allocated(info), path))
    return sorted(entries)


def tidy(folder, keep):
    """Remove what nobody used for long, then the least recently used until `keep` bytes are left."""
    entries = files(folder)
    held = sum(size for _, size, _ in entries)
    for used, size, path in entries:
        if held > keep or time.time() - used > IDLE_SECONDS:
            path.unlink()
            held -= size


def put(folder, name, source):
    if (folder / name).exists():
        raise ValueError(f"there is a {name} already, and a shared file never changes: take another name")
    incoming = ROOT / "incoming"
    incoming.mkdir(exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=incoming) as copy, open(source, "rb", buffering=0, closefd=False) as file:
        written = 0
        while chunk := file.read(CHUNK):
            written += len(chunk)
            if chunk.count(0) == len(chunk):
                # A drive image is mostly empty: leave the hole.
                copy.seek(len(chunk), os.SEEK_CUR)
            else:
                copy.write(chunk)
            if written % (256 * CHUNK) < CHUNK:
                copy.flush()
                if allocated(os.fstat(copy.fileno())) > LIMIT:
                    raise ValueError(f"it is over the {gib(LIMIT)} of the project")
        copy.truncate(written)
        copy.flush()
        os.fchmod(copy.fileno(), 0o400)
        size = allocated(os.fstat(copy.fileno()))
        if size > LIMIT:
            raise ValueError(f"it is over the {gib(LIMIT)} of the project")
        tidy(folder, LIMIT - size)
        os.link(copy.name, folder / name)


def answer(connection, project, request, received):
    folder = ROOT / "files" / project
    folder.mkdir(parents=True, exist_ok=True)
    if request["do"] == "list":
        now = time.time()
        return {"limit": LIMIT, "files": [{"name": p.name, "size": s, "unused": now - used} for used, s, p in reversed(files(folder))]}, []
    name = str(request["name"])
    if not NAME.fullmatch(name):
        raise ValueError("a name has letters, digits and . _ + -, and starts with a letter or a digit")
    if request["do"] == "get":
        try:
            opened = os.open(folder / name, os.O_RDONLY)
        except FileNotFoundError:
            raise ValueError(f"the project shares no {name}, `agent-share list` shows what it does") from None
        os.utime(opened)
        return {"done": True}, [opened]
    if request["do"] == "put" and len(received) == 1:
        with adding_lock:
            lock = adding.setdefault(project, threading.Lock())
        if not lock.acquire(timeout=600):
            raise ValueError("another session adds a file, try again later")
        try:
            put(folder, name, received[0])
        finally:
            lock.release()
        return {"done": True}, []
    raise ValueError("not a request")


def serve(connection):
    received = []
    with connection:
        try:
            _, project = caller(connection)
            connection.settimeout(10)
            data, received, _, _ = socket.recv_fds(connection, 4096, 1)
            connection.settimeout(None)
            message, opened = answer(connection, project, json.loads(data), received)
        except (OSError, ValueError, KeyError, TypeError) as error:
            message, opened = {"error": str(error)}, []
        try:
            socket.send_fds(connection, [json.dumps(message).encode() + b"\n"], opened)
        except OSError as error:
            print(f"the caller is gone: {error}", file=sys.stderr)
        finally:
            for fd in [*received, *opened]:
                os.close(fd)


def main():
    listener = socket.socket(fileno=3)
    while True:
        connection, _ = listener.accept()
        threading.Thread(target=serve, args=[connection], daemon=True).start()


if __name__ == "__main__":
    main()
