"""Which CVEs of the NVD affect a package of nixpkgs, by name and version.

Store paths carry no CPE, so a package is matched by its name. Three things keep other software of the same name out:
the CPE's target software (a Jenkins plugin called git, a Go module called brotli), the platform a configuration needs
(only on Windows), and the CVEs that nixpkgs patches without a new version (the inventory names them).
"""
import json
import re

# Outputs that nixpkgs puts behind the version: openssl-3.5.4-bin.
OUTPUTS = {
    "bin", "data", "debug", "dev", "devdoc", "dist", "doc", "getent", "info", "lib", "libgcc", "man", "modules", "out",
    "shrunk", "static", "terminfo",
}
# Builds of the same source that nixpkgs names apart: git-minimal, incus-lts. products.json has the other ones: utils
# alone would make cloud-utils a product called cloud.
VARIANT = re.compile(r"(.+)-(full|headless|interactive|lts|minimal|slim|unwrapped)")
# Target software of a CPE that a package on NixOS can be. Libraries of a language take the language's too.
TARGETS = {"*", "-", "linux", "linux_kernel", "unix", "x64", "x86", "arm64"}
PRERELEASE = {"alpha": -5, "a": -5, "beta": -4, "b": -4, "dev": -6, "pre": -3, "preview": -3, "rc": -2}
END = (0, 0)
LANGUAGES = {
    "python": (re.compile(r"python3\.\d+-(.+)"), {"python", "pypi"}),
    "perl": (re.compile(r"perl5\.[\d.]+-(.+)"), {"perl"}),
}


def split_name(name):
    """openssl-3.5.4-bin -> (openssl, 3.5.4), None for what has no version."""
    found = re.fullmatch(r"(.+?)-(\d.*)", name)
    if not found:
        return None
    package, version = found.groups()
    while "-" in version and version.rsplit("-", 1)[1] in OUTPUTS:
        version = version.rsplit("-", 1)[0]
    # 2.4-unstable-2026-01-01 is some commit after 2.4, 0-unstable-... of a project without releases.
    version = version.split("-unstable")[0]
    if version in ("0", "1") or version.endswith((".tar.gz", ".tar.xz", ".tar.bz2", ".zip", ".patch")):
        return None
    return package, version


def version_key(version):
    """Sorts versions: 1.2 = 1.2.0, 1.2rc1 < 1.2, 9.9 < 9.9p1, 1.1.1 < 1.1.1w."""
    key = []
    for part in re.findall(r"\d+|[a-z]+", version.lower()):
        if part.isdigit():
            key.append((1, int(part)))
        elif part in PRERELEASE and key:
            key.append((PRERELEASE[part], 0))
        else:
            # Letters by their place in the alphabet, so that every part compares with every other.
            key.append((0.5, int.from_bytes(part[:8].ljust(8).encode(), "big")))
    while key and key[-1] == (1, 0):
        key.pop()
    return key


def compare(left, right):
    """-1, 0 or 1."""
    # Behind the end of the shorter one: more than a prerelease, less than a letter or a number.
    left, right = ([*version_key(v), END] for v in (left, right))
    return (left > right) - (left < right)


def names_of(package):
    """The package's name and that of what it is a variant of: git-minimal, git."""
    names = [package]
    while found := VARIANT.fullmatch(names[-1]):
        names.append(found.group(1))
    return names


def products_of(package, aliases):
    """The CPE products a package may be, and the extra target software that fits it."""
    for pattern, targets in LANGUAGES.values():
        if found := pattern.fullmatch(package):
            name = found.group(1).lower()
            return {name, name.replace("-", "_"), name.replace("-", "::")}, targets
    products = set()
    for name in names_of(package):
        if name in aliases:
            return set(aliases[name]), set()
        products |= {name.lower(), name.lower().replace("-", "_")}
    return products, set()


def in_range(version, match):
    """Whether a cpeMatch covers a version. One without any version says nothing, so it covers none."""
    cpe = re.split(r"(?<!\\):", match["criteria"])
    exact, update = cpe[5].replace("\\", ""), cpe[6].replace("\\", "")
    if exact == "-":
        return False
    if exact != "*":
        return compare(version, exact + (update if update not in ("*", "-") else "")) == 0
    bounds = {
        "versionStartIncluding": lambda c: c >= 0,
        "versionStartExcluding": lambda c: c > 0,
        "versionEndIncluding": lambda c: c <= 0,
        "versionEndExcluding": lambda c: c < 0,
    }
    given = [(test, match[bound]) for bound, test in bounds.items() if bound in match]
    return bool(given) and all(test(compare(version, limit)) for test, limit in given)


def other_platform(nodes):
    """A configuration that needs an operating system or hardware, none of it Linux."""
    for node in nodes:
        matches = node.get("cpeMatch", [])
        if matches and not any(m["vulnerable"] for m in matches):
            cpes = [m["criteria"].split(":") for m in matches]
            if all(c[2] in "oh" for c in cpes) and not any(c[4] == "linux_kernel" for c in cpes):
                return True
    return False


def affected(cve, wanted):
    """The (package, version) pairs of `wanted`, {product: [(package, version, targets)]}, that a CVE of the NVD hits."""
    hits = set()
    for configuration in cve.get("configurations", []):
        nodes = configuration.get("nodes", [])
        if configuration.get("operator") == "AND" and other_platform(nodes):
            continue
        for match in (m for node in nodes for m in node.get("cpeMatch", []) if m["vulnerable"]):
            cpe = re.split(r"(?<!\\):", match["criteria"])
            for package, version, targets in wanted.get(cpe[4].replace("\\", ""), []):
                if cpe[10] in TARGETS | targets and in_range(version, match):
                    hits.add((package, version))
    return hits


def kernel_affected(record, version):
    """Whether the kernel's own record (OSV) covers a version, None if it doesn't say. The NVD gives a range over all
    branches, up to the fix in the newest one, and so names each older branch that has the fix too."""
    ranges = [r["events"] for affected in record.get("affected", [])
              if affected.get("package", {}).get("ecosystem") == "Linux"
              for r in affected.get("ranges", []) if r["type"] == "ECOSYSTEM"]
    if not ranges:
        return None
    for events in ranges:
        since = all(compare(version, e["introduced"]) >= 0 for e in events if "introduced" in e)
        fixed = any(compare(version, e["fixed"]) >= 0 for e in events if "fixed" in e)
        past = any(compare(version, e["last_affected"]) > 0 for e in events if "last_affected" in e)
        if since and not fixed and not past:
            return True
    return False


def score(cve):
    """The highest CVSS base score of version 3 or 4."""
    metrics = cve.get("metrics", {})
    return max((m["cvssData"]["baseScore"] for name in ("cvssMetricV40", "cvssMetricV31", "cvssMetricV30")
                for m in metrics.get(name, [])), default=0.0)


def stream(file, field):
    """The items of the list `field` of a JSON object, one at a time: a year of CVEs is too big to hold."""
    decoder = json.JSONDecoder()
    text = ""
    while f'"{field}"' not in text:
        chunk = file.read(1 << 20)
        if not chunk:
            raise ValueError(f"no {field} in the file")
        text += chunk
    text = text[text.index("[", text.index(f'"{field}"')) + 1:]
    while True:
        text = text.lstrip(" \t\r\n,")
        if text.startswith("]"):
            return
        try:
            item, end = decoder.raw_decode(text)
        except ValueError:
            chunk = file.read(1 << 20)
            if not chunk:
                raise ValueError("the file ends early") from None
            text += chunk
            continue
        yield item
        text = text[end:]
