import json

private = "https://files.test"
public = "https://share.test"


def smb(command, user="altirix%hunter2"):
    return f"smbclient //{address}/files -U '{user}' -c '{command}' 2>&1"


def status(url, *args):
    flags = " ".join(args)
    return home.succeed(f"curl -ksS --path-as-is -o /dev/null -w '%{{http_code}}' {flags} '{url}'").strip()


start_all()
files.wait_for_unit("files-private.service")
files.wait_for_unit("files-public.service")
files.wait_for_unit("samba-smbd.service")
files.wait_for_open_port(445)
edge.wait_for_unit("nginx.service")
edge.wait_for_open_port(443)
# From the edge: the servers answer nobody else, their own host included.
for port in (5000, 5001):
    edge.wait_until_succeeds(f"curl -fsS --max-time 30 -o /dev/null http://{address}:{port}/", timeout=120)

with subtest("the files are on their volume"):
    assert files.succeed("findmnt -no TARGET --target /srv/files/public").strip() == "/srv/files"

with subtest("SMB takes nobody without a password, or before one is set"):
    home.fail(smb("ls"))
    files.succeed("printf 'hunter2\\nhunter2\\n' | smbpasswd -s -a altirix")
    home.succeed(smb("ls"))
    home.fail(smb("ls", "altirix%wrong"))
    home.fail(smb("ls", "%"))
    home.fail(f"smbclient -L //{address} -N 2>&1 | grep -w Disk")

with subtest("SMB is version 3 or nothing"):
    home.fail(f"smbclient //{address}/files -U altirix%hunter2 -m SMB2 -c ls 2>&1")

with subtest("a file from SMB is on the web, private or public by its folder"):
    home.succeed("echo secret > secret.txt; echo hello > hello.txt")
    home.succeed(smb("put secret.txt private/secret.txt; put hello.txt public/hello.txt; mkdir public/sub; put hello.txt public/sub/deep.txt"))
    assert home.succeed(f"curl -fksS {private}/private/secret.txt") == "secret\n"
    assert home.succeed(f"curl -fksS {public}/hello.txt") == "hello\n"
    assert home.succeed(f"curl -fksS {public}/sub/deep.txt") == "hello\n"
    names = [p["name"] for p in json.loads(home.succeed(f"curl -fksS '{public}/?json'"))["paths"]]
    assert sorted(names) == ["hello.txt", "sub"], names

with subtest("a file from the web is on SMB, and SMB can change it"):
    # Past nginx's and the edge's default limits for a body.
    home.succeed("dd if=/dev/urandom of=big bs=1M count=20")
    assert status(f"{private}/private/big", "-T", "big") == "201"
    home.succeed(smb("get private/big back; del private/big"))
    home.succeed("cmp big back")
    assert status(f"{private}/private/big") == "404"
    assert status(f"{private}/public/hello.txt", "-X", "DELETE") == "204"
    home.fail(smb("get public/hello.txt gone"))

with subtest("the public site only reads, and only its folder"):
    home.succeed(smb("put hello.txt public/hello.txt"))
    for args in ["-T hello.txt", "-X DELETE", "-X MKCOL", "-X MOVE -H 'Destination: /x'"]:
        code = status(f"{public}/hello.txt", args)
        assert code in ("403", "405"), f"{args}: {code}"
    for path in ["/private/secret.txt", "/../private/secret.txt", "/%2e%2e/private/secret.txt", "/..%2fprivate/secret.txt"]:
        assert status(public + path) in ("400", "403", "404"), path
    # Nor does a link that leaves the folder open anything.
    files.succeed("ln -s /srv/files/private/secret.txt /srv/files/public/link; ln -s /etc/passwd /srv/files/public/passwd")
    assert status(f"{public}/link") == "404"
    assert status(f"{public}/passwd") == "404"
    pid = files.succeed("systemctl show -P MainPID files-public.service").strip()
    files.succeed(f"test -e /proc/{pid}/root/public/hello.txt")
    files.fail(f"ls /proc/{pid}/root/srv")
    files.succeed("rm /srv/files/public/link /srv/files/public/passwd")

with subtest("the two folders stay where they are"):
    home.execute(smb("rename public other; rmdir public; deltree public"))
    status(f"{private}/public", "-X", "DELETE")
    status(f"{private}/public", "-X", "MOVE", f"-H 'Destination: {private}/other'")
    files.succeed("test -d /srv/files/public && test ! -e /srv/files/other")
    home.succeed(smb("put hello.txt public/again.txt"))
    assert home.succeed(f"curl -fksS {public}/again.txt") == "hello\n"

with subtest("only the front door reaches the web servers, only home reaches SMB"):
    for port in (5000, 5001):
        home.fail(f"curl -sS --max-time 5 http://{address}:{port}/")
    edge.fail(f"timeout 10 smbclient //{address}/files -U altirix%hunter2 -c ls")
