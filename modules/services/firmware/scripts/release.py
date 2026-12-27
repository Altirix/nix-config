"""What makes a file from others: out of a package, or from vendor files and recorded steps."""

import hashlib
import subprocess
from pathlib import Path


class Fail(Exception):
    """The file can't be made. The text says why."""


def inner(package, name):
    """One file of a package. -spd: the name is no pattern."""
    r = subprocess.run(["7zz", "x", "-so", "-spd", "-p", "--", str(package), name], capture_output=True, timeout=600)  # noqa: S603, S607
    if r.returncode:
        raise Fail(f"7z can't take {name} out of {Path(package).name[:12]}")
    return r.stdout


def load(source, get):
    """Bytes of a source: {"sha256": ...} or {"sha256": PACKAGE, "inner": NAME}."""
    p = get(source["sha256"])
    return inner(p, source["inner"]) if "inner" in source else Path(p).read_bytes()


def patch(olds, steps, sha256, limit=1 << 28):
    out = bytearray()
    for s in steps:
        if s[0] == "copy" and 0 <= s[1] < len(olds) and 0 <= s[2] and 0 < s[3] and s[2] + s[3] <= len(olds[s[1]]):
            out += olds[s[1]][s[2] : s[2] + s[3]]
        elif s[0] == "data":
            out += bytes.fromhex(s[1])
        else:
            raise Fail(f"bad step {str(s)[:60]}")
        if len(out) > limit:
            raise Fail("result too large")
    got = hashlib.sha256(out).hexdigest()
    if got != sha256:
        raise Fail(f"the steps give {got}, not {sha256}")
    return bytes(out)
