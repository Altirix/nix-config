"""Move new files from the inbox into the store and rewrite the index.

  ingest.py INBOX STORE

INBOX/<controller>/<anything>: the first folder names the controller. A file is taken once it hasn't changed for SETTLE
seconds. Needs 7zz in PATH. Runs no code from the files.
"""

import gzip
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

SETTLE = int(os.environ.get("SETTLE", "120"))
ARCHIVE = re.compile(r"\.(7z|zip|rar|7z\.001|exe)$", re.I)


def sha(p):
    with open(p, "rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def contents(p):
    """Size, CRC and name of each file in an archive, and whether the list is complete."""
    try:
        r = subprocess.run(  # noqa: S603
            ["7zz", "l", "-slt", "-ba", "-sccUTF-8", "-p", "--", str(p)],  # noqa: S607
            capture_output=True,
            timeout=600,
        )
    except subprocess.TimeoutExpired:
        return [], False
    rows, e = [], {}
    for line in [*r.stdout.decode("utf-8", "replace").splitlines(), ""]:
        if line:
            k, _, v = line.partition(" = ")
            e[k.rstrip(" =")] = v
        else:
            if e.get("Path") and not e.get("Attributes", "").startswith("D") and e.get("Folder") != "+":
                rows.append((e.get("Size") or "0", e.get("CRC") or "-", re.sub(r"[\t\r\n]", " ", e["Path"])))
            e = {}
    return rows, r.returncode == 0


def put(path, data):
    """Write a file whole or not at all, on the disk before it gets its name."""
    tmp = path.with_name("." + path.name)
    with open(tmp, "wb") as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, path)


def encode(data, **how):
    return json.dumps(data, ensure_ascii=False, **how).encode("utf-8", "replace")


def main(inbox, store):
    (store / "sha256").mkdir(exist_ok=True)
    (store / "contents").mkdir(exist_ok=True)
    book = store / "files.json"  # what is known per file; edit by hand to correct nand or source
    files = json.loads(book.read_text()) if book.exists() else {}
    new = 0
    for p in sorted(inbox.rglob("*")):
        # ctime, not mtime: a copy from Windows keeps the old time of the file, and can finish long after it.
        if p.is_symlink() or not p.is_file() or time.time() - p.stat().st_ctime < SETTLE:
            continue
        rel, h = p.relative_to(inbox).as_posix(), sha(p)
        to = store / "sha256" / h
        if h not in files or not to.exists():
            size = p.stat().st_size
            tmp = store / "sha256" / f".{h}"
            shutil.copyfile(p, tmp)
            # The inbox has the only other copy, and it is deleted below.
            with open(tmp, "rb") as f:
                os.fsync(f.fileno())
            if sha(tmp) != h:
                sys.exit(f"copy of {rel} differs, stopped")
            tmp.chmod(0o444)
            tmp.rename(to)
            rows, complete = contents(p) if ARCHIVE.search(p.name) else ([], True)
            put(store / "contents" / f"{h}.tsv", "".join(f"{h}\t{s}\t{c}\t{n}\n" for s, c, n in rows).encode("utf-8", "replace"))
            first = rel.split("/")[0].lower() if "/" in rel else ""
            files[h] = {
                "sha256": h,
                "size": size,
                "name": p.name,
                "path": rel,
                "controller": [first] if first else [],
                "nand": [],
                "kind": "package" if rows else "file",
                "inside": len(rows),
                "source": "inbox",
                "added": time.strftime("%Y-%m-%d"),
            }
            if not complete:
                files[h]["note"] = "the contents could not be listed completely"
            new += 1
            put(book, encode(files, indent=1))
        elif files[h]["path"] != rel and rel not in files[h].setdefault("also", []):
            files[h]["also"].append(rel)
            put(book, encode(files, indent=1))
        p.unlink()
    text = b"".join((store / "contents" / f"{h}.tsv").read_bytes() for h in sorted(files))
    gz = gzip.compress(text, 6, mtime=0)
    c = hashlib.sha256(gz).hexdigest()
    if not (store / "sha256" / c).exists():
        put(store / "sha256" / c, gz)
    index = encode({"format": "store/1", "contents": c, "files": sorted(files.values(), key=lambda f: f["path"])})
    # By hand or by a new file: the index follows files.json.
    at = store / "index.json"
    if not at.exists() or at.read_bytes() != index:
        put(at, index)
    print(f"{new} new, {len(files)} in the store")


main(Path(sys.argv[1]), Path(sys.argv[2]))
