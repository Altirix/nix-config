"""Make the released firmware of the repositories and put it in the share.

  publish.py COPIES STORE RELEASED

COPIES/<name>/{commit,tree}: what fetch.sh got of each repository. Reads firmware/files.json and
firmware/releases/*.json in it as data and runs no code of the repository. Every file is made in memory and checked. A
release is only replaced when all its files have the recorded checksum. Prints one line per change, ends with 1 if a
release failed (the version in the share then stays as it is).
"""

import hashlib
import json
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

import release

NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9 ._+()-]{0,150}(?<![ .])")
ID = re.compile(r"[a-z0-9][a-z0-9-]{0,60}")
HASH = re.compile(r"[0-9a-f]{64}")
# What a malformed entry can raise. Only its own release fails.
BAD = (OSError, ValueError, LookupError, TypeError, AttributeError, subprocess.TimeoutExpired, release.Fail)


def main(repo, store, share, commit):
    have = store / "sha256"

    def get(sha):
        if not HASH.fullmatch(sha) or not (have / sha).is_file():
            raise ValueError(f"vendor file {sha[:12]} is not in the store")
        return have / sha

    def keep(sha, data):
        if hashlib.sha256(data).hexdigest() != sha:
            raise ValueError(f"checksum differs from the recorded one, {sha[:12]}")
        if not (have / sha).exists():
            tmp = have / f".publish-{sha}"
            tmp.unlink(missing_ok=True)
            tmp.write_bytes(data)
            tmp.chmod(0o444)
            tmp.rename(have / sha)

    def plain(path, limit):
        q = repo / path
        if q.is_symlink() or not q.resolve().is_relative_to(repo.resolve()) or not q.is_file() or q.stat().st_size > limit:
            raise ValueError(f"{path}: not a plain file of the repository, or too large")
        return q.read_bytes()

    failed = 0
    if not (repo / "firmware").is_dir():
        return failed
    try:
        for name, e in json.loads(plain("firmware/files.json", 20_000_000))["files"].items():
            if "from" in e and not (have / e["sha256"]).exists():
                keep(e["sha256"], release.load(e["from"], get))
                print(f"added {name}")
    except BAD as x:
        failed = 1
        print(f"FAILED files.json: {x}")
    for p in sorted((repo / "firmware/releases").glob("*.json")):
        try:
            r = json.loads(plain(p.relative_to(repo), 20_000_000))
            check(r, p.stem)
            for f in r["files"]:
                if (have / f["sha256"]).exists():
                    continue
                if "path" in f:  # our own file, such as a recovery tool
                    keep(f["sha256"], plain(f["path"], 1 << 28))
                else:
                    keep(f["sha256"], release.patch([release.load(s, get) for s in f["from"]], f["steps"], f["sha256"]))
            place(r, have, share / r["controller"], commit)
        except BAD as x:
            failed = 1
            print(f"FAILED {p.name}: {x}")
    return failed


def check(r, stem):
    if r["format"] != "release/1" or not ID.fullmatch(r["id"]) or stem != r["id"] or not ID.fullmatch(r["controller"]):
        raise ValueError("wrong format, id or controller")
    if r["state"] not in ("released", "test", "withdrawn") or not r["files"]:
        raise ValueError("wrong state or no files")
    if r["state"] == "released" and not (r["changes"] and r["tested"]["simulator"] and r["tested"]["commit"]):
        raise ValueError("released, but changes or tests are not filled in")
    names = [f["name"].lower() for f in r["files"]]
    if len(set(names)) != len(names) or "readme.txt" in names or not all(NAME.fullmatch(f["name"]) for f in r["files"]):
        raise ValueError("bad file name")
    if not all(HASH.fullmatch(f["sha256"]) for f in r["files"]):
        raise ValueError("bad checksum")


def note(r, commit):
    t = r["tested"]
    withdrawn = ["WITHDRAWN: " + r.get("why", "don't use this version"), ""] if r["state"] == "withdrawn" else []
    return "\r\n".join(
        [
            r["title"],
            "",
            *withdrawn,
            f"Drives: {', '.join(r['drives']) or 'not stated'}",
            f"NAND: {', '.join(r['nand']) or 'not stated'}",
            f"Changes: {r['changes']}",
            f"Simulator: {t['simulator']}",
            f"Real drive: {t.get('real_drive') or 'NOT run on a real drive'}",
            f"Tested at commit: {t['commit']}, published from {commit} on {time.strftime('%Y-%m-%d')}",
            "",
            *(f"{f['sha256']}  {f['name']}" for f in r["files"]),
            "",
        ]
    )


def place(r, have, folder, commit):
    """latest/ is swapped as a whole; the version before it moves to older/."""
    at = folder / r["id"]
    now = at / "latest"
    files = [[f["name"], f["sha256"]] for f in r["files"]]
    mark = json.dumps({k: v for k, v in r.items() if k != "files"} | {"files": files}, sort_keys=True)
    old = (now / ".release").read_text() if (now / ".release").exists() else None
    if r["state"] == "test" or old == mark:
        return
    if r["state"] == "withdrawn":
        if old is None:
            return
        text = note(r, commit)
        to = aside(at, "WITHDRAWN-")
        now.rename(to)
        (to / "README.txt").write_text(text, encoding="utf-8", newline="")
        print(f"withdrawn {r['controller']}/{r['id']}")
        return
    new = at / ".new"
    shutil.rmtree(new, ignore_errors=True)
    new.mkdir(parents=True)
    for name, sha in files:
        shutil.copyfile(have / sha, new / name)
        if hashlib.sha256((new / name).read_bytes()).hexdigest() != sha:
            raise ValueError(f"copy of {name} differs")
    (new / "README.txt").write_text(note(r, commit), encoding="utf-8", newline="")
    (new / ".release").write_text(mark)
    if now.exists():
        now.rename(aside(at, ""))
    new.rename(now)
    print(f"published {r['controller']}/{r['id']}")


def aside(at, word):
    (at / "older").mkdir(exist_ok=True)
    base, n = word + time.strftime("%Y-%m-%d"), 1
    while (at / "older" / f"{base}-{n}").exists():
        n += 1
    return at / "older" / f"{base}-{n}"


if __name__ == "__main__":
    copies, to_store, to_share = map(Path, sys.argv[1:4])
    results = []
    for copy in sorted(copies.glob("*/commit")):
        print(f"{copy.parent.name}:")
        results.append(main(copy.parent / "tree", to_store, to_share, copy.read_text().strip()[:12]))
    sys.exit(max(results, default=0))
