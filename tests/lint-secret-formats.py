"""Run by lint.sh: every sops secret a rule in secret-formats.toml names has a plaintext length the rule allows."""

import base64
import pathlib
import re
import sys
import tomllib

ENC = re.compile(r"^\s*([\w.-]+): ENC\[AES256_GCM,data:([^,]*),")


def ed25519_lengths():
    """Every length an unencrypted OpenSSH ed25519 key file can have, whatever its comment: 98 bytes of header and
    public key, then the private section padded to 8 bytes; base64 in lines of 70 between the BEGIN and END lines,
    with the final newline."""
    # Not written out whole, lint-secrets.sh would take it for a key.
    label = "OPENSSH PRIVATE KEY"
    head, tail = len(f"-----BEGIN {label}-----\n"), len(f"-----END {label}-----\n")
    lengths = set()
    for private in range(8, 1024, 8):
        b64 = 4 * -(-(98 + private) // 3)
        lengths.add(head + b64 + -(-b64 // 70) + tail)
    return lengths


def allowed(rule, length):
    if "lengths" in rule:
        return length in rule["lengths"]
    if "min" in rule:
        return length >= rule["min"]
    if rule.get("format") == "openssh-ed25519":
        return length in ED25519
    raise SystemExit(f"secret-formats.toml: rule {rule['keys']} says nothing to check")


ED25519 = ed25519_lengths()
rules = tomllib.loads(pathlib.Path("tests/secret-formats.toml").read_text())["rule"]
files = sorted(pathlib.Path("secrets").glob("*.yaml")) + sorted(pathlib.Path("hosts").glob("*/*/secrets.yaml"))

failed = False
for path in files:
    for line in path.read_text().splitlines():
        m = ENC.match(line)
        if not m:
            continue
        name, length = m.group(1), len(base64.b64decode(m.group(2)))
        for rule in rules:
            if re.search(rule["keys"], name) and not allowed(rule, length):
                print(f"secrets: {path} {name} is {length} bytes, not a well-formed value ({rule['keys']})")
                failed = True

sys.exit(failed)
