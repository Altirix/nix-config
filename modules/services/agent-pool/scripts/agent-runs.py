"""agent-runs: shares the VM's memory and cores between the runs of every session (README.md, Runs).

agent-run asks here before it starts a command. The answer comes when the run fits. Then the session's own unit gets the
run's memory on top of its own, and a CPU weight. The run stays in that unit: Switchboard freezes the unit when it reads
the session's files, and a process outside would go on. The connection is the run: when it closes, the memory goes back.

A caller is known by its cgroup, which it can't change. Its request only holds numbers and a text for the list.
"""
import asyncio
import contextlib
import json
import os
import re
import socket
import struct
import sys
import time

SHORT_WEIGHT = 1000
CORE_WEIGHT = 20
IDLE_WEIGHT = 100
GIB = 1 << 30
# Requests of one session at the same time, running and waiting.
MAX_REQUESTS = 32

SESSION = int(os.environ["AGENT_RUNS_SESSION"]) * GIB
TOTAL = int(os.environ["AGENT_RUNS_MEMORY"]) * GIB
RESERVE = int(os.environ["AGENT_RUNS_RESERVE"]) * GIB
LONG_CORES = int(os.environ["AGENT_RUNS_LONG_CORES"])
SHORT_SECONDS = int(os.environ["AGENT_RUNS_SHORT_SECONDS"])


def gib(size):
    return f"{size / GIB:.1f}G"


async def systemctl(*args):
    process = await asyncio.create_subprocess_exec(
        "systemctl", *args, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
    out, err = await process.communicate()
    if process.returncode:
        raise OSError(err.decode().strip())
    return out.decode()


async def caller(connection):
    """The unit and the project of the session at the other end."""
    pid, _, _ = struct.unpack("3i", connection.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
    with open(f"/proc/{pid}/cgroup") as file:
        found = re.fullmatch(r"0::/switchboard\.slice/(switchboard-[0-9a-z]{16}\.service)", file.read().strip())
    if not found:
        raise PermissionError("only a Switchboard session can ask for a run")
    environment = await systemctl("show", "--property=Environment", "--value", "--", found[1])
    project = re.search(r"(?:^|[ \"])SWITCHBOARD_PROJECT=([a-z0-9-]+)", environment)
    if not project:
        raise PermissionError("the session has no project")
    return found[1], project[1]


class Run:
    def __init__(self, unit, project, request):
        self.unit, self.project = unit, project
        self.memory, self.cores = int(request["memory"]), int(request["cores"])
        self.long = request["long"] is True
        self.command = str(request["command"])[:200]
        # It takes long now, whether it said so or not.
        self.slow = self.long
        self.since = time.monotonic()
        self.started = asyncio.Event()

    def problem(self):
        most = TOTAL - RESERVE if self.long else RESERVE
        if not 0 < self.memory <= most:
            return (f"a {'long' if self.long else 'short'} run can have at most {gib(most)}"
                    + ("" if self.long else ", use --long for more"))
        if not 1 <= self.cores <= LONG_CORES:
            return f"--cores can be 1 to {LONG_CORES}"
        return None


class Pool:
    def __init__(self):
        self.waiting, self.running = [], []
        # Memory that units got from an earlier agent-runs: held until the session ends.
        self.left = {}
        self.lock = asyncio.Lock()

    async def recover(self):
        shown = await systemctl("show", "--property=Id,Slice,MemoryMax", "--", "switchboard-*.service")
        for block in shown.strip().split("\n\n"):
            p = dict(line.split("=", 1) for line in block.splitlines() if "=" in line)
            if p.get("Slice") == "switchboard.slice" and p["MemoryMax"].isdigit() and int(p["MemoryMax"]) > SESSION:
                self.left[p["Id"]] = int(p["MemoryMax"]) - SESSION

    async def forget_ended(self):
        for unit in list(self.left):
            if (await systemctl("show", "--property=ActiveState", "--value", "--", unit)).strip() != "active":
                del self.left[unit]

    def fits(self, run):
        if sum(r.memory for r in self.running) + sum(self.left.values()) + run.memory > TOTAL:
            return False
        if not run.long:
            return True
        slow = [r for r in self.running if r.slow]
        return (sum(r.cores for r in slow) + run.cores <= LONG_CORES
                and sum(r.memory for r in slow) + sum(self.left.values()) + run.memory <= TOTAL - RESERVE)

    def next(self):
        """The first in line of each kind, if it fits: the project that holds the least memory, then who came first."""
        held = {}
        for run in self.running:
            held[run.project] = held.get(run.project, 0) + run.memory
        for long in (False, True):
            line = [r for r in self.waiting if r.long is long]
            if line:
                first = min(line, key=lambda r: (held.get(r.project, 0), r.since))
                if self.fits(first):
                    return first
        return None

    async def limit(self, unit):
        runs = [r for r in self.running if r.unit == unit]
        memory = SESSION + self.left.get(unit, 0) + sum(r.memory for r in runs)
        if any(not r.slow for r in runs):
            weight = SHORT_WEIGHT
        else:
            weight = CORE_WEIGHT * sum(r.cores for r in runs) or IDLE_WEIGHT
        await systemctl("set-property", "--runtime", "--", unit, f"MemoryMax={memory}", f"CPUWeight={weight}")

    async def admit(self):
        async with self.lock:
            if self.waiting and self.left:
                await self.forget_ended()
            while run := self.next():
                self.waiting.remove(run)
                self.running.append(run)
                try:
                    await self.limit(run.unit)
                except OSError as error:
                    # The session ended, or its connection is about to close.
                    print(f"{run.unit}: {error}", file=sys.stderr)
                    self.running.remove(run)
                    continue
                run.started.set()

    async def end(self, run):
        async with self.lock:
            if run in self.waiting:
                self.waiting.remove(run)
            elif run in self.running:
                self.running.remove(run)
                # A session that ended has no unit any more.
                with contextlib.suppress(OSError):
                    await self.limit(run.unit)
        await self.admit()

    async def slow(self, run):
        async with self.lock:
            run.slow = True
            with contextlib.suppress(OSError):
                await self.limit(run.unit)

    def list(self, project):
        return [{"state": state, "long": r.slow, "memory": r.memory, "cores": r.cores, "project": r.project,
                 # Another project's command is its own business.
                 "command": r.command if r.project == project else ""}
                for state, runs in (("runs", self.running), ("waits", self.waiting)) for r in runs]


async def serve(pool, reader, writer):
    async def say(**message):
        writer.write(json.dumps(message).encode() + b"\n")
        with contextlib.suppress(ConnectionError):
            await writer.drain()

    async def wait(event, seconds=None):
        """True once the event came, False after the time, None when the caller is gone."""
        tasks = [asyncio.ensure_future(event.wait()), gone]
        done, _ = await asyncio.wait(tasks, timeout=seconds, return_when=asyncio.FIRST_COMPLETED)
        if tasks[0] not in done:
            tasks[0].cancel()
        return None if gone in done else tasks[0] in done

    gone = None
    try:
        unit, project = await caller(writer.get_extra_info("socket"))
        request = json.loads(await asyncio.wait_for(reader.readline(), 10))
        if request.get("list"):
            await say(runs=pool.list(project))
            return
        run = Run(unit, project, request)
        problem = run.problem()
        if not problem and sum(r.unit == unit for r in pool.running + pool.waiting) >= MAX_REQUESTS:
            problem = f"this session has {MAX_REQUESTS} runs already"
        if problem:
            await say(error=problem)
            return
        gone = asyncio.ensure_future(reader.read())
        pool.waiting.append(run)
        try:
            await pool.admit()
            if not run.started.is_set():
                await say(waiting=True)
            # Again now and then: memory left from before a restart comes back without a word.
            while (started := await wait(run.started, 5)) is False:
                await pool.admit()
            if started:
                await say(go=True)
                if not run.long and await wait(asyncio.Event(), SHORT_SECONDS) is False:
                    await pool.slow(run)
                    await say(slow=SHORT_SECONDS)
                await gone
        finally:
            await pool.end(run)
    except (PermissionError, FileNotFoundError) as error:
        await say(error=str(error))
    except (ValueError, KeyError, TypeError, AttributeError, TimeoutError):
        await say(error="not a request")
    except ConnectionError:
        pass
    finally:
        if gone:
            gone.cancel()
        writer.close()


async def main():
    pool = Pool()
    await pool.recover()
    # The socket comes from systemd, with its group and mode.
    listener = socket.socket(fileno=3)
    server = await asyncio.start_unix_server(lambda r, w: serve(pool, r, w), sock=listener)
    await server.serve_forever()


if __name__ == "__main__":
    asyncio.run(main())
