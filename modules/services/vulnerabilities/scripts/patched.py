# patched.py <nixpkgs> > patched.txt
# The CVEs that nixpkgs patches without a new version, as lines `<package> <CVE>`. nixpkgs names a patch after its CVE,
# in the file's name or in the package's expression. A package is named by every directory above the file, so
# libraries/avahi/default.nix is avahi's. CVEs under knownVulnerabilities are the open ones, they don't count.
import pathlib
import re
import sys

CVE = re.compile(r"CVE-\d{4}-\d{4,}", re.IGNORECASE)
KNOWN = re.compile(r"knownVulnerabilities\s*=.*?\]", re.DOTALL)

root = pathlib.Path(sys.argv[1]) / "pkgs"
found = set()
for file in root.rglob("*"):
    if file.suffix not in (".nix", ".patch", ".diff") or not file.is_file():
        continue
    text = file.name
    if file.suffix == ".nix":
        text += " " + KNOWN.sub("", file.read_text(errors="replace"))
    cves = {cve.upper() for cve in CVE.findall(text)}
    names = file.relative_to(root).parts[:-1]
    if file.suffix == ".nix":
        names += (file.stem,)
    found |= {(name, cve) for cve in cves for name in names}
for name, cve in sorted(found):
    print(name, cve)
