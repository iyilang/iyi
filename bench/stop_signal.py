#!/usr/bin/env python3
"""Runs bench/stop_signal.iyi's program against signals sent from outside. usage: stop_signal.py PROGRAM [ROUNDS [LIMIT]]
Prints what held; exit 1 with the first thing that did not."""
import ctypes
import os
import platform
import signal
import subprocess
import sys
import time

program = sys.argv[1]
rounds = int(sys.argv[2]) if len(sys.argv) > 2 else 10000
LIMIT = int(sys.argv[3]) if len(sys.argv) > 3 else 60
# At least so long, so that a hundred stops and more meet the signals.
SECONDS = 3


def fail(text):
    print("  " + text)
    sys.exit(1)


def start(mode, before=None):
    return subprocess.Popen([program, mode], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, preexec_fn=before)


def ended(process, mode):
    try:
        out, _ = process.communicate(timeout=LIMIT)
    except subprocess.TimeoutExpired:
        process.kill()
        out, _ = process.communicate()
        fail(f"{mode}: hung, {out[-300:]!r}")
    return out.decode("utf-8", "replace"), process.returncode


for mode in ("wait", "ignore"):
    out, code = ended(start(mode), mode)
    if code != 0 or "a collection with a second thread ended" not in out:
        fail(f"{mode}: exit {code}, {out[-300:]!r}")
    print(f"  a program that {mode}s {'for USR1' if mode == 'wait' else 'USR1'} collects")

if sys.platform == "linux":
    out, code = ended(start("ignore", lambda: signal.pthread_sigmask(signal.SIG_BLOCK, set(range(1, 32)))), "blocked")
    if code != 0 or "a collection with a second thread ended" not in out:
        fail(f"blocked: exit {code}, {out[-300:]!r}")
    print("  a program started with every signal blocked collects")

# To every thread on Linux, so to one inside the allocator, one parked and one that collects; to the process elsewhere.
number = {"x86_64": 234, "aarch64": 131}.get(platform.machine()) if sys.platform == "linux" else None
libc = ctypes.CDLL(None) if number else None
process = start("storm")
if process.stdout.readline() != b"ready\n":
    process.kill()
    fail("storm: never ready")
sent = 0
begun = time.monotonic()
while (sent < rounds or time.monotonic() - begun < SECONDS) and process.poll() is None and time.monotonic() - begun < LIMIT:
    threads = []
    if number:
        try:
            threads = [int(name) for name in os.listdir(f"/proc/{process.pid}/task")]
        except OSError:
            break
    for thread in threads:
        libc.syscall(number, process.pid, thread, int(signal.SIGURG))
        sent += 1
    try:
        if not threads:
            os.kill(process.pid, signal.SIGURG)
            sent += 1
        if sent % 7 == 0:
            os.kill(process.pid, signal.SIGUSR1)
    except ProcessLookupError:
        break
    if not threads:
        time.sleep(0.0002)
try:
    os.kill(process.pid, signal.SIGUSR1)
    time.sleep(0.2)
    os.kill(process.pid, signal.SIGUSR2)
except ProcessLookupError:
    pass
out, code = ended(process, "storm")
if code != 0 or "every list whole" not in out:
    fail(f"storm: exit {code} after {sent} URG, {out[-300:]!r}")
if sent < rounds:
    fail(f"storm: only {sent} URG in {LIMIT} s")
print(f"  {rounds} URG and more that nobody's stop sent, beside eight allocating threads and a collecting one, park nobody")
