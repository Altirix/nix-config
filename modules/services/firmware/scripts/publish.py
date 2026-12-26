"""Make the released firmware of the repositories and put it in the share.

  publish.py COPIES STORE RELEASED

COPIES/<name>/{commit,controllers,tree}: what fetch.sh got of each repository, and the controllers that it may publish
for. Reads firmware/files.json and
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
from collections import Counter
from pathlib import Path

import release

# Up to 200 characters.
NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9 ._+()-]{0,199}(?<![ .])")
ID = re.compile(r"[a-z0-9][a-z0-9-]{0,60}")
HASH = re.compile(r"[0-9a-f]{64}")
# What a malformed entry can raise. Only its own release fails.
BAD = (OSError, ValueError, LookupError, TypeError, AttributeError, RecursionError, subprocess.TimeoutExpired, release.Fail)


def main(repo, store, share, commit, controllers):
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
    releases = sorted((repo / "firmware/releases").glob("*.json"))
    if not releases and not (repo / "firmware/files.json").exists():
        print("no firmware/files.json yet, nothing to do")
        return failed
    # Vendor files: what came through the inbox, and what the repository says is one.
    book = store / "files.json"
    inbox = set(json.loads(book.read_text())) if book.exists() else set()
    vendor, packed = set(inbox), {}

    def unchanged(f):
        """A file that the release names as the vendor's own. The repository's word is not enough: it came through the
        inbox, or comes out of a package that did."""
        sha = f["sha256"]
        if f.keys() & {"from", "steps", "path"}:
            raise ValueError(f"{f['name']}: a vendor file has no steps and no path")
        if sha in inbox:
            get(sha)
        elif sha in packed and packed[sha]["sha256"] in inbox:
            keep(sha, release.load(packed[sha], get))
        else:
            raise ValueError(f"{f['name']} is not a vendor file in the store")

    try:
        entries = json.loads(plain("firmware/files.json", 20_000_000))["files"]
        vendor.update(e["sha256"] for e in entries.values())
        packed.update((e["sha256"], e["from"]) for e in entries.values() if "from" in e)
        for name, e in entries.items():
            if "from" in e and not (have / e["sha256"]).exists():
                keep(e["sha256"], release.load(e["from"], get))
                print(f"added {name}")
    except BAD as x:
        failed = 1
        print(f"FAILED files.json: {x}")
    for p in releases:
        try:
            r = json.loads(plain(p.relative_to(repo), 20_000_000))
            check(r, p.stem)
            if r["controller"] not in controllers:
                raise ValueError(f"this repository may not publish for {r['controller']}")
            at = share / r["controller"] / r["id"]
            if current(at) == mark(r):
                continue
            # A withdrawn one is only moved, whatever else is wrong with it.
            for f in r["files"] if r["state"] != "withdrawn" else []:
                if f.get("vendor") is True:
                    unchanged(f)
                    continue
                if f["sha256"] in vendor:
                    raise ValueError(f"{f['name']} is a vendor file, not our build, and has no \"vendor\": true")
                # In the store already, from a test build or another release: the steps are still tried before the
                # first publication, or a wrong record would never show.
                if r["state"] == "test" and (have / f["sha256"]).exists():
                    continue
                if "path" in f:  # our own file, such as a recovery tool
                    keep(f["sha256"], plain(f["path"], 1 << 28))
                else:
                    keep(f["sha256"], release.patch([release.load(s, get) for s in f["from"]], f["steps"], f["sha256"]))
            place(r, have, at, commit)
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
    vendor = [f["name"] for f in r["files"] if f.get("vendor") is True]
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
            *([f"Unchanged vendor files, not our build: {', '.join(vendor)}"] if vendor else []),
            "",
            *(f"{f['sha256']}  {f['name']}" for f in r["files"]),
            "",
        ]
    )


def mark(r):
    """What a published release is compared by: all of it but how its files are made."""
    files = [[f["name"], f["sha256"]] for f in r["files"]]
    return json.dumps({k: v for k, v in r.items() if k != "files"} | {"files": files}, sort_keys=True)


def current(at):
    p = at / "latest/.release"
    return p.read_text() if p.exists() else None


def place(r, have, at, commit):
    """latest/ is swapped as a whole; the version before it moves to older/."""
    now = at / "latest"
    if r["state"] == "test":
        return
    if r["state"] == "withdrawn":
        if current(at) is None:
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
    for name, sha in ((f["name"], f["sha256"]) for f in r["files"]):
        shutil.copyfile(have / sha, new / name)
        if hashlib.sha256((new / name).read_bytes()).hexdigest() != sha:
            raise ValueError(f"copy of {name} differs")
    (new / "README.txt").write_text(note(r, commit), encoding="utf-8", newline="")
    (new / ".release").write_text(mark(r))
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
    bound = {p.parent: set((p.parent / "controllers").read_text().split()) for p in sorted(copies.glob("*/commit"))}
    times = Counter(c for names in bound.values() for c in names)
    for copy, names in bound.items():
        print(f"{copy.name}:")
        # Two repositories would replace each other's releases at every run. Neither gets it.
        for c in sorted(c for c in names if times[c] > 1):
            print(f"FAILED {c}: more than one repository is listed for it")
            results.append(1)
        once = {c for c in names if times[c] == 1}
        results.append(main(copy / "tree", to_store, to_share, (copy / "commit").read_text().strip()[:12], once))
    sys.exit(max(results, default=0))
