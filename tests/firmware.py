import hashlib
import json

site = "https://firmware.test"
share = "/srv/files/firmware"
work = "/root/work"


def smb(command):
    return f"smbclient //{address}/files -U altirix%hunter2 -c '{command}' 2>&1"


def status(path, key="", args=""):
    auth = f"-H 'Authorization: Bearer {key}'" if key else ""
    return home.succeed(f"curl -ksS --path-as-is -o /dev/null -w '%{{http_code}}' {auth} {args} '{site}{path}'").strip()


def get(path, key):
    return home.succeed(f"curl -fksS -H 'Authorization: Bearer {key}' '{site}{path}'")


def sha(text):
    return hashlib.sha256(text.encode()).hexdigest()


def write(path, text):
    files.succeed(f"mkdir -p $(dirname {path}); cat > {path} <<'END'\n{text}\nEND\ntruncate -s -1 {path}")


def release(ident, result, state="released", **more):
    """A build that is the vendor's file with its middle replaced."""
    entry: dict[str, object] = {
        "format": "release/1",
        "id": ident,
        "controller": "ys1",
        "state": state,
        "title": f"Build {ident}",
        "drives": ["Drive A"],
        "nand": [],
        "changes": "the middle",
        "tested": {"simulator": "boots", "commit": "abc", "real_drive": ""},
        "files": [
            {
                "name": "main.fw",
                "sha256": sha(result),
                "size": len(result),
                "from": [{"sha256": sha(VENDOR)}],
                "steps": [["copy", 0, 0, 4], ["data", result[4:6].encode().hex()], ["copy", 0, 6, 4]],
            }
        ],
    }
    entry.update(more)
    write(f"{work}/firmware/releases/{ident}.json", json.dumps(entry))


def push():
    files.succeed(
        f"cd {work} && git add -A && git -c user.name=t -c user.email=t commit -qm x"
        " && git push -q /srv/github/octocat/one.git HEAD:main"
    )


def released(ident, name="latest/main.fw"):
    home.succeed(f"rm -f out; {smb(f'get firmware/released/ys1/{ident}/{name} out')}")
    return home.succeed("cat out")


VENDOR = "0123456789"

start_all()
files.wait_for_unit("samba-smbd.service")
files.wait_for_unit("nginx.service")
files.wait_for_unit("github.service")
edge.wait_for_unit("nginx.service")
edge.wait_for_open_port(443)
edge.wait_until_succeeds(f"curl -sS --max-time 30 -o /dev/null http://{address}:5002/", timeout=120)
files.succeed("printf 'hunter2\\nhunter2\\n' | smbpasswd -s -a altirix")

with subtest("the share shows the section's two folders and not its store"):
    listing = home.succeed(smb("ls firmware/*"))
    assert "inbox" in listing and "released" in listing and "store" not in listing, listing
    home.succeed("echo x > x")
    for path in ["firmware/x", "firmware/released/x", "firmware/store/x"]:
        home.execute(smb(f"put x {path}"))
        files.fail(f"test -e /srv/files/{path}")
    home.execute(smb("rename firmware/inbox firmware/other; rmdir firmware/inbox"))
    files.succeed(f"test -d {share}/inbox")

with subtest("no key exists yet, so nothing is given out"):
    assert status("/index.json") == "401"
    assert status("/index.json", "") == "401"
    assert status("/index.json", "x") == "401"

with subtest("a file goes from the inbox to the index"):
    home.succeed(f"printf {VENDOR} > vendor.bin; mkdir -p pack; echo part > 'pack/an inner.bin'; 7zz a -bd tool.7z ./pack >&2; echo broken > bad.zip")
    home.succeed(smb("cd firmware/inbox; mkdir YS1; cd YS1; mkdir deep; put vendor.bin; put tool.7z deep/tool.7z; put bad.zip"))
    # Not while it may still be on its way.
    files.succeed(f"touch {share}/inbox/YS1/vendor.bin; systemctl start firmware-ingest.service; test -e {share}/inbox/YS1/vendor.bin")
    files.succeed("sleep 20; systemctl start firmware-ingest.service")
    assert files.succeed(f"find {share}/inbox -type f").strip() == ""

first = files.succeed("firmware-key new 2>/dev/null").strip()
with subtest("with a key: the index, and a file by its checksum"):
    assert len(first) == 64
    home.wait_until_succeeds(f"curl -fksS -H 'Authorization: Bearer {first}' {site}/index.json", timeout=30)
    index = json.loads(get("/index.json", first))
    assert index["format"] == "store/1"
    entries = {e["name"]: e for e in index["files"]}
    assert sorted(entries) == ["bad.zip", "tool.7z", "vendor.bin"]
    assert entries["vendor.bin"]["sha256"] == sha(VENDOR)
    assert entries["vendor.bin"]["controller"] == ["ys1"]
    assert entries["tool.7z"]["kind"] == "package" and entries["tool.7z"]["inside"] == 1
    assert "note" in entries["bad.zip"]
    assert get(f"/sha256/{sha(VENDOR)}", first) == VENDOR
    contents = home.succeed(f"curl -fksS -H 'Authorization: Bearer {first}' {site}/sha256/{index['contents']} | zcat")
    assert contents.rstrip("\n").endswith("pack/an inner.bin"), contents

files.succeed("mkdir -p /srv/files/manuals; echo manual > /srv/files/manuals/m.txt; echo private > /srv/files/private/p.txt")
with subtest("everything else is 401 without a key and 404 with it"):
    good = f"/sha256/{sha(VENDOR)}"
    paths = [
        "/",
        "/files.json",
        "/store/files.json",
        "/sha256/",
        "/sha256",
        "/contents/",
        f"/sha256/{sha('nothing')}",
        good + "/",
        good + "0",
        "/sha256/../files.json",
        "/sha256/..%2ffiles.json",
        "/index.json/",
        "/firmware/inbox/",
        "/released/",
        "/manuals/m.txt",
        "/../manuals/m.txt",
        "/%2e%2e/%2e%2e/manuals/m.txt",
        "/private/p.txt",
    ]
    for path in paths:
        # A path that climbs over the root is no request at all: 400 from the edge.
        assert status(path) in ("401", "400"), path
        assert status(path, first) in ("404", "400"), path
    for path in ["/index.json", good]:
        assert status(path) == "401"
        assert status(path, first.upper()) == "401"
        assert status(path, first + "0") == "401"
        assert status(path, first, "-X POST -d x") == "404"
        assert status(path, first, "-X PUT -d x") == "404"
        assert status(path, first, "-X DELETE") == "404"
        assert status(path, first) == "200"
    home.fail(f"curl -sS --max-time 5 http://{address}:5002/")

with subtest("a key is changed without a gap"):
    second = files.succeed("firmware-key new 2>/dev/null").strip()
    home.wait_until_succeeds(f"curl -fksS -H 'Authorization: Bearer {second}' {site}/index.json", timeout=30)
    assert status("/index.json", first) == "200"
    files.succeed("firmware-key drop-old")
    home.wait_until_fails(f"curl -fksS -H 'Authorization: Bearer {first}' {site}/index.json", timeout=30)
    assert status("/index.json", second) == "200"
    mode = files.succeed("stat -c '%a %U %G' /var/lib/firmware-key/new.conf").strip()
    assert mode == "640 root nginx", mode

with subtest("without a token and a list there is nothing to fetch, and nothing fails"):
    files.succeed("systemctl start firmware-publish.service")
    files.fail("test -e /var/lib/firmware-fetch/copies")

files.succeed(
    "mkdir -p /srv/github/octocat && git init -q --bare -b main /srv/github/octocat/one.git"
    f" && git init -q -b main {work}"
    " && install -m 600 /dev/stdin /var/lib/firmware-config/token <<< github_pat_test"
    " && install -m 600 /dev/stdin /var/lib/firmware-config/repositories <<< 'octocat/one ys1'"
)
write(
    f"{work}/firmware/files.json",
    json.dumps(
        {
            "format": "firmware/1",
            "files": {"in.bin": {"sha256": sha("part\n"), "from": {"sha256": entries["tool.7z"]["sha256"], "inner": "pack/an inner.bin"}}},
        }
    ),
)

with subtest("a released build is made and lands in the share, a test build only in the store"):
    release("good", "0123ab6789")
    release("trial", "0123tt6789", state="test")
    release("untested", "0123uu6789", tested={"simulator": "", "commit": "", "real_drive": ""}, state="test")
    push()
    files.succeed("systemctl start firmware-publish.service")
    assert released("good") == "0123ab6789"
    readme = released("good", "latest/README.txt")
    assert "NOT run on a real drive" in readme and sha("0123ab6789") in readme, readme
    files.fail(f"test -e {share}/released/ys1/trial")
    assert get(f"/sha256/{sha('0123tt6789')}", second) == "0123tt6789"
    assert get(f"/sha256/{sha('part' + chr(10))}", second) == "part\n"
    home.execute(smb("del firmware/released/ys1/good/latest/main.fw; put x firmware/released/ys1/good/latest/main.fw"))
    assert released("good") == "0123ab6789"
    files.succeed("grep -q '^homelab_firmware_published_timestamp_seconds [0-9]' /var/lib/node-exporter-textfile/firmware-published.prom")

with subtest("a set can hold unchanged vendor files, which README.txt names, and long file names"):
    long_name = "a" * 196 + ".bin"
    own = {
        "name": long_name,
        "sha256": sha("0123mm6789"),
        "from": [{"sha256": sha(VENDOR)}],
        "steps": [["copy", 0, 0, 4], ["data", b"mm".hex()], ["copy", 0, 6, 4]],
    }
    # One from the inbox, one out of a package from it.
    kept = [{"name": "boot.bin", "sha256": sha(VENDOR), "vendor": True}, {"name": "in.bin", "sha256": sha("part\n"), "vendor": True}]
    release("mixed", "", files=[own, *kept])
    push()
    files.succeed("systemctl start firmware-publish.service")
    assert released("mixed", f"latest/{long_name}") == "0123mm6789"
    assert released("mixed", "latest/boot.bin") == VENDOR
    assert released("mixed", "latest/in.bin") == "part\n"
    readme = released("mixed", "latest/README.txt")
    assert "Unchanged vendor files, not our build: boot.bin, in.bin\r\n" in readme, readme
    assert "Unchanged vendor" not in released("good", "latest/README.txt")

with subtest("a wrong entry leaves the old version, and the others go on"):
    files.succeed("rm /var/lib/node-exporter-textfile/firmware-published.prom")
    release("good", "0123cd6789")
    files.succeed(f"sed -i 's/\"6364\"/\"6365\"/' {work}/firmware/releases/good.json")
    release("next", "0123ef6789")
    release("untested", "0123uu6789", tested={"simulator": "", "commit": "", "real_drive": ""})
    release("climbs", "0123gg6789", controller="../../inbox")
    release("other", "0123kk6789", controller="ys2")
    # Our build by its bytes, which are in the store, but the steps give others.
    release("steps", "0123tt6789")
    files.succeed(f"sed -i 's/\"7474\"/\"7475\"/' {work}/firmware/releases/steps.json")
    release("vendor", VENDOR)
    # Our own build called a vendor file, also by a repository that lists it as one, and a name that is too long.
    release("claimed", "", files=[{"name": "t", "sha256": sha("0123ab6789"), "vendor": True}])
    listed = json.loads(files.succeed(f"cat {work}/firmware/files.json"))
    listed["files"]["mine.bin"] = {"sha256": sha("0123ab6789")}
    write(f"{work}/firmware/files.json", json.dumps(listed))
    release("long", "", files=[{"name": "a" * 201, "sha256": sha(VENDOR), "vendor": True}])
    files.succeed(f"head -c 200000 /dev/zero | tr '\\0' '[' > {work}/firmware/releases/deep.json")
    release("link", "0123hh6789", files=[{"name": "t", "sha256": sha("root"), "path": "tools/link"}])
    files.succeed(f"mkdir -p {work}/tools; ln -s /etc/passwd {work}/tools/link")
    push()
    files.fail("systemctl start firmware-publish.service")
    files.succeed("systemctl is-failed firmware-publish.service")
    lines = files.succeed("journalctl -u firmware-publish.service -o cat")
    for name in ["good", "untested", "climbs", "other", "steps", "vendor", "claimed", "long", "deep", "link"]:
        assert f"FAILED {name}.json" in lines, lines
    assert released("good") == "0123ab6789"
    assert released("next") == "0123ef6789"
    for name in ["ys1/untested", "ys1/steps", "ys1/vendor", "ys1/claimed", "ys1/long", "ys2"]:
        files.fail(f"test -e {share}/released/{name}")
    files.fail("test -e /var/lib/node-exporter-textfile/firmware-published.prom")

with subtest("a new version moves the old one to older, a withdrawn one leaves latest"):
    files.succeed(f"rm -r {work}/tools {work}/firmware/releases/{{untested,climbs,other,steps,vendor,claimed,long,deep,link}}.json")
    release("good", "0123cd6789")
    release("next", "0123ef6789", state="withdrawn", why="it bricks")
    push()
    files.succeed("systemctl start firmware-publish.service")
    assert released("good") == "0123cd6789"
    assert files.succeed(f"cat {share}/released/ys1/good/older/*/main.fw") == "0123ab6789"
    files.fail(f"test -e {share}/released/ys1/next/latest")
    assert "WITHDRAWN: it bricks" in files.succeed(f"cat {share}/released/ys1/next/older/WITHDRAWN-*/README.txt")

with subtest("a repository that can't be fetched fails the fetch and stops no other"):
    files.succeed("printf 'octocat/gone ys9\\noctocat/one ys1\\n' > /var/lib/firmware-config/repositories")
    release("more", "0123ij6789")
    push()
    files.succeed("systemctl start firmware-publish.service")
    files.succeed("systemctl is-failed firmware-fetch.service")
    assert released("more") == "0123ij6789"

with subtest("a repository without firmware yet is fine, two for one controller are not"):
    files.succeed(
        "git init -q --bare -b main /srv/github/octocat/two.git && git init -q -b main /root/two && cd /root/two"
        " && mkdir -p firmware && touch firmware/notes && git add -A && git -c user.name=t -c user.email=t commit -qm x"
        " && git push -q /srv/github/octocat/two.git HEAD:main"
        " && printf 'octocat/one ys1\\noctocat/two ys2\\n' > /var/lib/firmware-config/repositories"
        " && systemctl start firmware-publish.service && ! systemctl is-failed firmware-fetch.service"
        f" && cp -r {work}/firmware /root/two/ && git add -A && git -c user.name=t -c user.email=t commit -qm y"
        " && git push -q /srv/github/octocat/two.git HEAD:main"
        " && printf 'octocat/one ys1\\noctocat/two ys1\\n' > /var/lib/firmware-config/repositories"
    )
    before = files.succeed(f"find {share}/released | sort")
    for _ in range(2):
        files.fail("systemctl start firmware-publish.service")
    assert files.succeed(f"find {share}/released | sort") == before

with subtest("the weekly check finds a damaged file"):
    files.succeed("systemctl start firmware-verify.service")
    at = f"{share}/store/sha256/{sha('0123ij6789')}"
    files.succeed(f"cp -a {at} /root/keep; chmod u+w {at}; echo x >> {at}")
    files.fail("systemctl start firmware-verify.service")
    files.succeed(f"cp -a /root/keep {at}; systemctl start firmware-verify.service")

with subtest("refused requests are counted, downloads are in the journal"):
    files.succeed("systemctl start firmware-refused.service")
    count = files.succeed("grep '^homelab_firmware_refused_total' /var/lib/node-exporter-textfile/firmware-refused.prom").split()[1]
    assert int(count) > 20, count
    logged = files.succeed("journalctl -t firmware_access -o cat")
    assert f"/sha256/{sha(VENDOR)}" in logged and second not in logged and first not in logged
    client = home.succeed("ip -4 -o addr show dev eth1").split()[3].split("/")[0]
    assert f'"client":"{client}"' in logged, logged

with subtest("a second section is one more folder to write to, which the firmware services can't see"):
    home.succeed(smb("put x manuals/x; mkdir manuals/sub; put x manuals/sub/x; get manuals/sub/x back"))
    for unit in ["firmware-ingest", "firmware-publish", "firmware-verify", "nginx"]:
        # The unit's own view of the share, with a command in place of its own.
        props = " ".join(
            f"-p '{p}'"
            for p in files.succeed(
                f"systemctl show {unit}.service -p TemporaryFileSystem -p BindPaths -p BindReadOnlyPaths"
            ).strip().splitlines()
            if not p.endswith("=")
        )
        seen = files.succeed(f"systemd-run --quiet --pipe --wait {props} ls /srv/files /srv/files/firmware")
        assert "firmware" in seen and "store" in seen, seen
        assert "manuals" not in seen and "private" not in seen, seen
    pid = files.succeed("systemctl show -P MainPID nginx.service").strip()
    assert files.succeed(f"ls /proc/{pid}/root/srv/files").split() == ["firmware"]
    # Nor is it on the web behind the sign-in.
    assert edge.succeed(f"curl -sS -o /dev/null -w '%{{http_code}}' http://{address}:5000/manuals/x").strip() != "200"
    # A folder it can't open is an empty page.
    for name in ["manuals/", "manuals/sub/", "firmware/", "firmware/store/"]:
        page = edge.succeed(f"curl -sS 'http://{address}:5000/{name}?json'")
        assert not page.startswith("{") or json.loads(page)["paths"] == [], page
    code = edge.succeed(f"curl -sS -o /dev/null -w '%{{http_code}}' -T /etc/hostname http://{address}:5000/manuals/y").strip()
    assert code not in ("200", "201"), code
    files.fail("test -e /srv/files/manuals/y")

with subtest("a full section does not stop another"):
    files.fail("runuser -u files -- fallocate -l 1100M /srv/files/manuals/big")
    files.succeed("rm -f /srv/files/manuals/big; runuser -u files -- fallocate -l 1000M /srv/files/manuals/big")
    home.succeed("dd if=/dev/zero of=30M bs=1M count=30")
    home.execute(smb("put 30M manuals/30M"))
    assert int(files.succeed("stat -c %b /srv/files/manuals/30M 2>/dev/null || echo 0")) * 512 < 30 * 1024 * 1024
    home.succeed(smb("put 30M firmware/inbox/30M; put 30M private/30M"))
    assert files.succeed(f"stat -c %s {share}/inbox/30M").strip() == str(30 * 1024 * 1024)
