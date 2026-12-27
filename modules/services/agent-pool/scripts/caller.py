"""Who asks, for the services that sessions reach over a unix socket."""
import re
import socket
import struct
import subprocess


def caller(connection):
    """The unit and the project of the session at the other end. Its cgroup tells, which the session can't change."""
    pid, _, _ = struct.unpack("3i", connection.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
    with open(f"/proc/{pid}/cgroup") as file:
        found = re.fullmatch(r"0::/switchboard\.slice/(switchboard-[0-9a-z]{16}\.service)", file.read().strip())
    if not found:
        raise PermissionError("only a Switchboard session can ask here")
    environment = subprocess.run(["systemctl", "show", "--property=Environment", "--value", "--", found[1]],  # noqa: S603, S607
                                 capture_output=True, text=True, check=True).stdout
    project = re.search(r"(?:^|[ \"])SWITCHBOARD_PROJECT=([a-z0-9-]+)", environment)
    if not project:
        raise PermissionError("the session has no project")
    return found[1], project[1]
