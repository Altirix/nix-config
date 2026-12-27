"""agent-run: run a build, test or simulation with a memory limit, next to the other agents' runs.

Each run is a systemd scope of the user. A short run gets nearly all the CPU it asks for. After SHORT_SECONDS it is
treated as a long run: it goes on, with a small share. A long run (--long) starts with the small share, and leaves
RESERVE of the memory free for short ones. A run that keeps several cores busy says so with --cores, and gets a share
for each. A run waits until its memory and cores fit, first come first served per kind.
"""
import argparse
import ctypes
import fcntl
import os
import re
import signal
import subprocess
import sys
import time

SHORT_WEIGHT = 1000
# For each core of a long run, so the weight also tells how many cores it has.
CORE_WEIGHT = 20
UNITS = {"": 1, "K": 1 << 10, "M": 1 << 20, "G": 1 << 30}


def size(text):
    m = re.fullmatch(r"(\d+)([KMG]?)(iB)?", text.strip())
    if not m or int(m[1]) == 0:
        raise argparse.ArgumentTypeError(f"not a size: {text!r} (use 4G or 900M)")
    return int(m[1]) * UNITS[m[2]]


def gib(n):
    return f"{n / (1 << 30):.1f}G"


TOTAL = size(os.environ["AGENT_RUN_MEMORY"])
RESERVE = size(os.environ["AGENT_RUN_RESERVE"])
LONG_CORES = int(os.environ["AGENT_RUN_LONG_CORES"])
SHORT_SECONDS = int(os.environ["AGENT_RUN_SHORT_SECONDS"])
MAX_SECONDS = int(os.environ["AGENT_RUN_MAX_SECONDS"])


def say(text):
    print(f"agent-run: {text}", file=sys.stderr, flush=True)


def weight(kind, cores):
    return SHORT_WEIGHT if kind == "short" else CORE_WEIGHT * cores


def systemctl(*args):
    return subprocess.run(["systemctl", "--user", *args], capture_output=True, text=True)  # noqa: S603, S607


def running():
    """The runs that hold memory now: unit, kind, limit, cores and command. A short run past its time counts as long."""
    out = systemctl("show", "agent-*.scope", "-p", "Id,ActiveState,MemoryMax,CPUWeight,Description").stdout
    runs = []
    for block in out.strip().split("\n\n"):
        p = dict(line.split("=", 1) for line in block.splitlines() if "=" in line)
        if p.get("ActiveState") in ("active", "activating", "deactivating") and p.get("MemoryMax", "").isdigit():
            share = int(p["CPUWeight"])
            kind, cores = ("short", 0) if share == SHORT_WEIGHT else ("long", share // CORE_WEIGHT)
            runs.append((p["Id"], kind, int(p["MemoryMax"]), cores, p.get("Description", "")))
    return runs


def fits(kind, memory, cores, runs):
    if sum(r[2] for r in runs) + memory > TOTAL:
        return False
    if kind == "short":
        return True
    longs = [r for r in runs if r[1] == "long"]
    return sum(r[3] for r in longs) + cores <= LONG_CORES and sum(r[2] for r in longs) + memory <= TOTAL - RESERVE


def first_in_line(tickets, mine, kind):
    """True if no living run of this kind has waited longer."""
    for name in sorted(os.listdir(tickets)):
        if name == mine:
            return True
        other, _, pid = name.split("-")
        if not os.path.exists(f"/proc/{pid}"):
            os.unlink(os.path.join(tickets, name))
        elif other == kind:
            return False
    return True


def die_with_parent():
    ctypes.CDLL(None).prctl(1, signal.SIGKILL)  # PR_SET_PDEATHSIG: a killed agent-run leaves no run behind


def start(kind, memory, cores, command):
    base = os.path.join(os.environ["XDG_RUNTIME_DIR"], "agent-run")
    tickets = os.path.join(base, "waiting")
    os.makedirs(tickets, exist_ok=True)
    ticket = f"{kind}-{time.time_ns()}-{os.getpid()}"
    open(os.path.join(tickets, ticket), "w").close()
    unit = f"agent-{os.getpid()}-{time.time_ns()}.scope"
    told = False
    try:
        with open(os.path.join(base, "lock"), "w") as lock:
            while True:
                fcntl.flock(lock, fcntl.LOCK_EX)
                if first_in_line(tickets, ticket, kind) and fits(kind, memory, cores, running()):
                    child = subprocess.Popen(  # noqa: S603
                        ["systemd-run", "--user", "--scope", "--quiet",  # noqa: S607
                         "--collect", f"--unit={unit}",
                         f"--description={' '.join(command)[:200]}",
                         "-p", f"MemoryMax={memory}", "-p", "MemorySwapMax=0", "-p", f"CPUWeight={weight(kind, cores)}",
                         "-p", f"RuntimeMaxSec={MAX_SECONDS}", "--", *command],
                        preexec_fn=die_with_parent)
                    # Hold the lock until the scope counts, so the next run sees its memory as taken.
                    while child.poll() is None and systemctl("is-active", unit).stdout.strip() != "active":
                        time.sleep(0.05)
                    return unit, child
                fcntl.flock(lock, fcntl.LOCK_UN)
                if not told:
                    need = "" if kind == "short" else f" and {cores} of {LONG_CORES} cores"
                    say(f"waiting for {gib(memory)} of memory{need} ({kind}); `agent-run --list` shows what runs")
                    told = True
                time.sleep(1)
    finally:
        os.unlink(os.path.join(tickets, ticket))


def main():
    p = argparse.ArgumentParser(prog="agent-run", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--long", action="store_true", help=f"expected to take more than {SHORT_SECONDS // 60} minutes")
    p.add_argument("--mem", type=size, default=size("4G"), help="memory limit of the run, it is killed above it (default 4G)")
    p.add_argument("--cores", type=int, default=1, help="cores that the run keeps busy, counted once it is long (default 1)")
    p.add_argument("--list", action="store_true", help="show what runs now")
    p.add_argument("command", nargs=argparse.REMAINDER)
    a = p.parse_args()
    if a.list:
        for _, kind, memory, cores, what in running():
            print(f"{kind:5}  {gib(memory):>6}  {cores or '-':>2}  {what}")
        return 0
    command = a.command[1:] if a.command[:1] == ["--"] else a.command
    if not command:
        p.error("no command")
    kind = "long" if a.long else "short"
    limit = TOTAL - RESERVE if a.long else RESERVE
    if a.mem > limit:
        p.error(f"a {kind} run can have at most {gib(limit)}" + ("" if a.long else ", use --long for more"))

    if not 1 <= a.cores <= LONG_CORES:
        p.error(f"--cores can be 1 to {LONG_CORES}")

    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    unit, child = start(kind, a.mem, a.cores, command)
    try:
        if kind == "short":
            try:
                child.wait(SHORT_SECONDS)
            except subprocess.TimeoutExpired:
                systemctl("set-property", "--runtime", unit, f"CPUWeight={weight('long', a.cores)}")
                say(f"over {SHORT_SECONDS} s, goes on as a long run")
        code = child.wait()
    except KeyboardInterrupt:
        code = 130
    finally:
        # Also what the command left in the background.
        systemctl("stop", unit)
    if code in (-signal.SIGKILL, 137):
        say(f"the run was killed, most likely over its limit of {gib(a.mem)} (--mem)")
    return 128 - code if code < 0 else code


if __name__ == "__main__":
    sys.exit(main())
