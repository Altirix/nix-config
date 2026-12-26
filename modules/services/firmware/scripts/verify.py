"""Read every file of the store and compare it with the checksum that is its name.

  verify.py STORE
"""

import hashlib
import json
import sys
from pathlib import Path

store = Path(sys.argv[1])
bad = 0
seen = set()
for p in sorted((store / "sha256").glob("[0-9a-f]*")):
    seen.add(p.name)
    with open(p, "rb") as f:
        if hashlib.file_digest(f, "sha256").hexdigest() != p.name:
            bad += 1
            print(f"DAMAGED {p.name}")
book = store / "files.json"
for h, e in (json.loads(book.read_text()) if book.exists() else {}).items():
    if h not in seen:
        bad += 1
        print(f"MISSING {h} {e['path']}")
print(f"{len(seen)} files read, {bad} bad")
sys.exit(1 if bad else 0)
