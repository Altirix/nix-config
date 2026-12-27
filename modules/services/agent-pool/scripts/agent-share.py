"""agent-share: files that sessions of this project share, such as toolchains, drive images and save points.

A shared file never changes, so another version needs another name. Files that nobody gets for long are removed, and the
least recently used go first when the project's space is full: keep nothing here that can't be made again.
"""
import argparse
import json
import os
import socket
import subprocess
import sys
from pathlib import Path

SOCKET = "/run/agent-files.sock"
CHUNK = 1 << 20


def ask(request, fds=()):
    with socket.socket(socket.AF_UNIX) as connection:
        try:
            connection.connect(SOCKET)
            socket.send_fds(connection, [json.dumps(request).encode()], fds)
            data, received, _, _ = socket.recv_fds(connection, CHUNK, 1)
            while data and not data.endswith(b"\n"):
                data += connection.recv(CHUNK)
        except OSError as error:
            sys.exit(f"agent-share: the service does not answer ({error.strerror}), try again in a minute")
    if not data:
        sys.exit("agent-share: the service is gone, try again in a minute")
    message = json.loads(data)
    if "error" in message:
        sys.exit(f"agent-share: {message['error']}")
    return message, received


def put(path, name):
    if not path.exists():
        sys.exit(f"agent-share: there is no {path}")
    if not path.is_dir():
        with open(path, "rb") as file:
            ask({"do": "put", "name": name}, [file.fileno()])
        return name
    name = name if name.endswith(".tar") else f"{name}.tar"
    tar = subprocess.Popen(["tar", "-C", str(path), "-cf", "-", "."], stdout=subprocess.PIPE)  # noqa: S603, S607
    ask({"do": "put", "name": name}, [tar.stdout.fileno()])
    if tar.wait():
        sys.exit("agent-share: tar failed, the shared file is not complete: put it again with another name")
    return name


def get(name, target):
    _, received = ask({"do": "get", "name": name})
    with open(received[0], "rb") as source:
        if name.endswith(".tar") and target.suffix != ".tar":
            target.mkdir(parents=True, exist_ok=True)
            return subprocess.run(["tar", "-C", str(target), "-xf", "-"], stdin=source).returncode  # noqa: S603, S607
        target.parent.mkdir(parents=True, exist_ok=True)
        with open(target, "wb") as copy:
            while chunk := source.read(CHUNK):
                if chunk.count(0) == len(chunk):
                    copy.seek(len(chunk), os.SEEK_CUR)
                else:
                    copy.write(chunk)
            copy.truncate(source.tell())
    return 0


def main():
    p = argparse.ArgumentParser(prog="agent-share", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = p.add_subparsers(dest="do", required=True)
    commands.add_parser("list", help="what the project shares")
    a = commands.add_parser("put", help="share a file, or a directory as <name>.tar")
    a.add_argument("path", type=Path)
    a.add_argument("name", nargs="?")
    a = commands.add_parser("get", help="copy a shared file here. A .tar is unpacked into a directory, unless the target ends in .tar")
    a.add_argument("name")
    a.add_argument("target", nargs="?", type=Path)
    a = p.parse_args()
    if a.do == "list":
        message, _ = ask({"do": "list"})
        for file in message["files"]:
            print(f"{file['size'] / (1 << 30):7.2f}G  used {file['unused'] / 86400:4.1f} days ago  {file['name']}")
        print(f"{sum(f['size'] for f in message['files']) / (1 << 30):7.2f}G of {message['limit'] >> 30}G")
        return 0
    if a.do == "put":
        print(f"shared as {put(a.path, a.name or a.path.resolve().name)}")
        return 0
    return get(a.name, a.target or Path(a.name.removesuffix(".tar")))


if __name__ == "__main__":
    sys.exit(main())
