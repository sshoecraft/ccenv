"""Processes: whether one is still the same process, and its whole tree.

A pid alone is not an identity: pids are reused. A process is pinned by its pid
and its start time, and is only ever signalled while both still match.

Linux answers from /proc, with the start time in clock ticks since boot. Where
there is no /proc (macOS), `ps` answers, with the start time in whole seconds
since the epoch. Either way the start time is only ever compared with one read
on the same machine.
"""
from __future__ import annotations

import os
import subprocess
import time
from pathlib import Path
from typing import NamedTuple

PROC = Path("/proc/self/stat").exists()


class Proc(NamedTuple):
    state: str
    ppid: int
    start: int


def proc_stat(pid: int) -> Proc | None:
    try:
        data = Path(f"/proc/{pid}/stat").read_bytes()
    except OSError:
        return None
    end = data.rfind(b")")
    fields = data[end + 2:].split() if end >= 0 else []
    if len(fields) <= 19:
        return None
    try:
        return Proc(fields[0].decode(), int(fields[1]), int(fields[19]))
    except ValueError:
        return None


def ps(*select: str) -> dict[int, Proc]:
    """pid -> Proc from `ps`, for the processes `select` names."""
    try:
        out = subprocess.run(
            ["ps", *select, "-o", "pid=,ppid=,stat=,lstart="],
            capture_output=True, text=True, timeout=30,
            env={**os.environ, "LC_ALL": "C"},
        ).stdout
    except (OSError, subprocess.SubprocessError):
        return {}
    found: dict[int, Proc] = {}
    for line in out.splitlines():
        parts = line.split(None, 3)
        if len(parts) < 4:
            continue
        try:
            started = time.strptime(" ".join(parts[3].split()), "%a %b %d %H:%M:%S %Y")
            found[int(parts[0])] = Proc(parts[2], int(parts[1]), int(time.mktime(started)))
        except ValueError:
            continue
    return found


def lookup(pid: int) -> Proc | None:
    """The process `pid` is now, or None once it is gone."""
    if PROC:
        return proc_stat(pid)
    return ps("-p", str(pid)).get(pid)


def table() -> dict[int, Proc]:
    """Every process on the machine."""
    if not PROC:
        return ps("-A")
    found: dict[int, Proc] = {}
    try:
        names = os.listdir("/proc")
    except OSError:
        return found
    for name in names:
        if name.isdigit():
            entry = proc_stat(int(name))
            if entry is not None:
                found[int(name)] = entry
    return found


def identity(pid: int) -> int | None:
    """The process's start time, so a pid that has been reused is never signalled."""
    entry = lookup(pid)
    return entry.start if entry else None


def alive(pid: int | None, start: int | None) -> bool:
    """Whether the process recorded as (pid, start time) is still running. A zombie
    has finished; only its parent has not collected it yet."""
    if not pid:
        return False
    entry = lookup(pid)
    if entry is None or entry.state.startswith("Z"):
        return False
    return start is None or entry.start == start


def tree(pid: int) -> list[tuple[int, int]]:
    """`pid` and every live descendant, deepest first, as (pid, start time). ccloop
    starts claude in a session of its own, so the worker's process group alone
    misses claude and every tool it is running."""
    procs = table()
    children: dict[int, list[int]] = {}
    for child, entry in procs.items():
        if child != entry.ppid:            # macOS lists pid 0 as its own parent
            children.setdefault(entry.ppid, []).append(child)
    found: list[tuple[int, int]] = []

    def walk(parent: int) -> None:
        for child in children.get(parent, ()):
            walk(child)
            found.append((child, procs[child].start))

    walk(pid)
    if pid in procs:
        found.append((pid, procs[pid].start))
    return found


def signal_tree(victims: list[tuple[int, int]], sig: int) -> None:
    if not victims:
        return
    procs = table()
    for pid, start in victims:
        entry = procs.get(pid)
        if entry is None or entry.start != start:
            continue
        try:
            os.kill(pid, sig)
        except OSError:
            pass
