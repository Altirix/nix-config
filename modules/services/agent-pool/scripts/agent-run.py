"""agent-run: run a build, test or simulation with the memory it needs, next to the runs of all other sessions.

It waits until the memory and the cores fit. A short run goes before long ones. After 10 minutes it goes on with a
long run's share of the CPU. A run that uses more memory than it asked for is killed.
"""
import argparse
import contextlib
import ctypes
import json
import os
import re
import select
import signal
import socket
import subprocess
import sys
import time

SOCKET = "/run/agent-runs.sock"
MAX_SECONDS = 86400
STOP_GRACE = 5
UNITS = {"M": 1 << 20, "G": 1 << 30}


def size(text):
    found = re.fullmatch(r"([1-9]\d*)([MG])(iB)?", text)
    if not found:
        raise argparse.ArgumentTypeError(f"not a size: {text!r} (use 4G or 900M)")
    return int(found[1]) * UNITS[found[2]]


def say(text):
    print(f"agent-run: {text}", file=sys.stderr, flush=True)


def ask(request):
    connection = socket.socket(socket.AF_UNIX)
    try:
        connection.connect(SOCKET)
        connection.sendall(json.dumps(request).encode() + b"\n")
    except OSError as error:
        sys.exit(f"agent-run: the scheduler does not answer ({error.strerror}), try again in a minute")
    return connection, connection.makefile("rb")


def answer(lines):
    line = lines.readline()
    if not line:
        sys.exit("agent-run: the scheduler is gone, try again in a minute")
    message = json.loads(line)
    if "error" in message:
        sys.exit(f"agent-run: {message['error']}")
    return message


def die_with_parent():
    ctypes.CDLL(None).prctl(1, signal.SIGKILL)  # PR_SET_PDEATHSIG: a killed agent-run leaves no command behind


def signal_group(child, number):
    with contextlib.suppress(ProcessLookupError):
        os.killpg(child.pid, number)


def show(runs):
    for r in runs:
        cores = r["cores"] if r["long"] else "-"
        print(f"{r['state']:5}  {'long' if r['long'] else 'short':5}  {r['memory'] / UNITS['G']:5.1f}G  {cores:>2}  {r['project']}  {r['command']}")


def watch(child, connection, lines):
    """Wait for the command. Its connection only says when a short run became a long one, or that the scheduler ended."""
    poll = select.poll()
    ended = os.pidfd_open(child.pid)
    poll.register(ended, select.POLLIN)
    poll.register(connection, select.POLLIN)
    until = time.monotonic() + MAX_SECONDS
    while True:
        left = until - time.monotonic()
        if left <= 0:
            say(f"stopped after {MAX_SECONDS // 3600} hours")
            return
        for fd, _ in poll.poll(left * 1000):
            if fd == ended:
                return
            line = lines.readline()
            if line:
                say(f"over {json.loads(line)['slow']} s, goes on as a long run")
            else:
                poll.unregister(connection)


def main():
    p = argparse.ArgumentParser(prog="agent-run", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--long", action="store_true", help="expected to take more than 10 minutes")
    p.add_argument("--mem", type=size, default=size("4G"), help="memory of the run (default 4G)")
    p.add_argument("--cores", type=int, default=1, help="cores that the run keeps busy (default 1)")
    p.add_argument("--list", action="store_true", help="show what runs and waits now, of all projects")
    p.add_argument("command", nargs=argparse.REMAINDER)
    a = p.parse_args()
    if a.list:
        show(answer(ask({"list": True})[1])["runs"])
        return 0
    command = a.command[1:] if a.command[:1] == ["--"] else a.command
    if not command:
        p.error("no command")
    if "AGENT_RUN" in os.environ:
        # Inside a run already: it has its memory, and waiting here for more could wait for itself.
        os.execvp(command[0], command)  # noqa: S606

    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    connection, lines = ask({"memory": a.mem, "cores": a.cores, "long": a.long, "command": " ".join(command)})
    if "waiting" in answer(lines):
        say("waiting for memory or cores; `agent-run --list` shows what runs")
        answer(lines)
    try:
        child = subprocess.Popen(command, env={**os.environ, "AGENT_RUN": "1"}, start_new_session=True,  # noqa: S603
                                 preexec_fn=die_with_parent)
    except OSError as error:
        say(f"can't start {command[0]}: {error.strerror}")
        return 127
    try:
        watch(child, connection, lines)
    except KeyboardInterrupt:
        return 130
    finally:
        signal_group(child, signal.SIGTERM if child.poll() is None else signal.SIGKILL)
        try:
            child.wait(STOP_GRACE)
        except subprocess.TimeoutExpired:
            pass
        # Also what the command left in the background. Then the memory goes back, with the connection.
        signal_group(child, signal.SIGKILL)
        code = child.wait()
    if code in (-signal.SIGKILL, 137):
        say("the run was killed, most likely because the session used more memory than its runs asked for (--mem)")
    return 128 - code if code < 0 else code


if __name__ == "__main__":
    sys.exit(main())
