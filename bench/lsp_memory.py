#!/usr/bin/env python3
"""Measure language-server memory and answers on bounded editor workloads.

`iyi` carries no collector (SPEC.md III.9), which is the right bargain
for a verb that compiles one program and exits and the wrong one for a
process an editor keeps for a day. Measured on this laptop before the
split: forty edits and hovers on a 327-line module took one server from
87 MB to **1,636 MB**, and a session of `references` over `std/big`
reached 19 GB, at which point the kernel killed it — mid-keystroke, with
the person's answers inside it.

So `iyi lsp` is a proxy that keeps the protocol and the buffers and a
worker that compiles and is replaced (`src/compiler/iyi/lsp/proxy.cr`).
This gate measures the process tree's resident memory and checks answers
across worker replacements. It exercises finite workloads; the proxy's
queue and an individual analysis have no fixed byte cap.

The cases cover continuous and paced typing, answers across retirement,
and a worker killed during a request.

Run with `--direct` to drive the single-process `iyi lsp --worker` and
compare it with the proxy's retirement path.

`--admission-only` runs pipelined typing, 25 restored tabs and the
admission protocol cases. `--workspace-only` runs the workspace gate.
Set `IYI_LSP_TRACE=1` for per-process samples on that pull.
"""

import collections
from contextlib import ExitStack
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from lsp_session import LAST, Client, children, process_binary, rss_mb, tree_mb, watchdog  # noqa: E402

REPO = Path(__file__).resolve().parent.parent
# A module with imports and traits, so a compile is a real compile: this
# is the file the 1,636 MB was measured on.
MODULE = REPO / "src/std/semantic_version.iyi"
# A second open buffer, so the question below can be asked about the one
# a successor's warm-up does not cover.
OTHER = REPO / "src/std/levenshtein.iyi"

# `Proxy::RETIRE_IDLE`, in seconds: the quiet the proxy replaces a
# worker in. Read here as a number rather than measured, because the
# gate waits it out.
RETIRE_IDLE = 2.0

# What the tree may hold while typing without a single pause. The proxy
# was measured at 401-504 MB here (the worker's 512 MB budget, plus the
# proxy's own 30 MB, plus what the kernel has not reclaimed yet); the
# single process was measured at 1,636 MB.
TYPING_CEILING_MB = 760

# What it may hold when the person pauses the way people do. Measured:
# 95-112 MB, because each pause leaves a fresh worker behind.
PACED_CEILING_MB = 300

EDITS = 40
PAUSE_EVERY = 10
PAUSE = 2.2

# `Proxy::RETIRE_FOOTPRINT`, in resident megabytes, and the modules whose
# one compile reaches it on their own, heaviest first (2026-11-18, Linux:
# std/autocert 527, std/acme 514, std/websocket 500, std/http 495). The
# first that reaches it is the one the step below asks questions in.
RETIRE_FOOTPRINT = 512
HEAVY = ["autocert", "acme", "websocket", "http", "tls"]
# Questions in it, and the workers they may take: the first may be retired
# once on the bound, before it has said what one compile cost, and one
# question that compiles more may grow past what a successor costs. Before
# the proxy learned that cost every question took one (230 workers for
# the 379 of std/acme's cursor sweep).
HEAVY_QUESTIONS = 40
HEAVY_WORKERS = 4

# What a workspace pull may hold is not a number of its own but what the
# design promises: a worker stops the pull between files once it has
# said it holds `RETIRE_FOOTPRINT` (`Server#workspace_diagnostic`), so it
# can be past that bound by the one compile it started just under it, and
# by up to `FOOTPRINT_STEP` it had not said yet; the proxy holds its own
# megabytes beside it. The pull was held to TYPING_CEILING_MB until the
# samples outgrew it: samples/iyi/cores.iyi, std/http and its TLS under
# it, costs a fresh worker 441 MB in one compile (467 before heap22 and
# master met, 503 after, on a Linux workstation), the pull's worker
# reached 695 MB beside a 62 MB proxy, and CI's runners read 761 and 764
# against 760 (jobs 135393771372, 135394235741). So the bound is that sum,
# each part measured on the run: the costliest sample's one compile past
# a fresh worker's start, the step, the proxy's largest. A pull that does
# not stop - one process, `--direct` - holds every sample's compile at
# once, past 1.4 GB.
FOOTPRINT_STEP = 32


def pull_bound(proxy_mb):
    """The bound a pull over samples/iyi is held to here, and what it is
    made of."""
    costs = {path.name: one_compile_mb(path) for path in sorted((REPO / "samples" / "iyi").glob("*.iyi"))}
    name, (fresh, held) = max(costs.items(), key=lambda kv: kv[1][1] - kv[1][0])
    added = held - fresh
    bound = RETIRE_FOOTPRINT + added + FOOTPRINT_STEP + proxy_mb
    return bound, (f"{RETIRE_FOOTPRINT} MB budget + {added} MB for {name}'s one compile "
                   f"+ {FOOTPRINT_STEP} MB step + {proxy_mb} MB proxy")


FAILURES = []


def step(name, ok, detail=""):
    # Flushed, and counted for the watchdog: on Windows the output is a
    # pipe's buffer, and a session that stopped answering sat silent for
    # seventy minutes until the runner cancelled the job, the steps that
    # had passed still in the buffer.
    print(f"memory {'ok' if ok else 'FAIL'} {name}  {detail}", flush=True)
    LAST["step"], LAST["at"] = LAST["step"] + 1, time.monotonic()
    if not ok:
        FAILURES.append(name)


def open_module(client, path, text):
    uri = "file://" + str(path)
    client.send("initialize", {"processId": None,
                               "rootUri": "file://" + str(REPO),
                               "capabilities": {}})
    client.send("initialized", {}, wait=False)
    client.send("textDocument/didOpen",
                {"textDocument": {"uri": uri, "languageId": "iyi",
                                  "version": 1, "text": text}}, wait=False)
    client.diagnostics(uri)
    return uri


def hover(client, uri, line, character):
    reply = client.send("textDocument/hover",
                        {"textDocument": {"uri": uri},
                         "position": {"line": line, "character": character}})
    result = reply.get("result")
    if not result:
        return ""
    contents = result.get("contents", {})
    return contents.get("value", "") if isinstance(contents, dict) else ""


def edit(client, uri, version, at_line):
    """One character typed at the end of the file: a new version, and so
    a compile that no memo can answer."""
    client.send("textDocument/didChange",
                {"textDocument": {"uri": uri, "version": version},
                 "contentChanges": [{
                     "range": {"start": {"line": at_line, "character": 0},
                               "end": {"line": at_line, "character": 0}},
                     "text": "\n"}]}, wait=False)
    client.diagnostics(uri)


def candidates(text):
    """Positions worth asking a hover about, likeliest first.

    Which nodes carry a type is the front end's business and not a thing
    to guess from the outside: a def's *name* has none, a parameter in
    the signature does, a receiver in front of a `.` usually does, and
    which of them a given module offers changes as the library is
    edited. So the gate offers candidates and lets the server pick."""
    for number, line in enumerate(text.split("\n")):
        bare = line.strip()
        if not bare or bare.startswith("#"):
            continue
        indent = len(line) - len(bare)
        dot = line.find(".")
        if dot > indent and (line[dot - 1].isalnum() or line[dot - 1] in "_?!"):
            yield number, dot - 1
        equals = line.find(" = ")
        if equals > indent:
            yield number, indent
        colon = line.find(" : ")
        if colon > indent:
            yield number, colon - 1


def hovering_position(client, uri, text, tries=80):
    """The first candidate the server answers, and what it answered.

    A step that watched a position nothing answers would be comparing
    two empty strings for ever and passing."""
    for number, (line, character) in enumerate(candidates(text)):
        if number >= tries:
            break
        said = hover(client, uri, line, character)
        if said:
            return line, character, said
    raise SystemExit(
        f"no hover in {MODULE} answered in {tries} tries: the gate cannot "
        f"watch an answer it cannot get")


# A def the gate appends to the buffer and never saves. `s` is a String,
# so what `s.up` may become is a question with one answer the whole
# library agrees on.
PROBE_GOOD = "\n\npub def probe_mid_edit(s : String) : String\n  s\nend\n"
PROBE_EDIT = "\n\npub def probe_mid_edit(s : String) : String\n  s.up\nend\n"


def completion_across_retirement(argv):
    """The same completion in a buffer that does not compile, asked
    before a retirement and after one.

    Mid-edit is the normal state of the buffer a person is typing in, and
    a cursor question there is answered from the last program that held
    together. A fresh worker has none: `iyi/adopt` hands it the buffers
    and says the compile comes when something is asked — and the one
    compile a successor is warmed with is the *focused* file's. Every
    other open buffer arrives with no program behind it, so the first
    completion in one came back empty, which an editor shows as no
    suggestions at all.

    Two files for that reason: the question is asked about the one the
    warm-up does not cover. The retirement is the idle one — the wire
    goes quiet for `RETIRE_IDLE` and the successor is built in the
    silence — because it is the retirement that happens on a schedule
    rather than on a memory bound, and a gate wants the same shape every
    time.

    The hover steps above cannot see this: they ask about a buffer that
    compiles, and a successor can answer that from scratch.
    """
    text = MODULE.read_text()
    good, broken = text + PROBE_GOOD, text + PROBE_EDIT
    probe_line = broken.count("\n") - 2
    other_text = OTHER.read_text()
    client = Client(argv)
    uri = open_module(client, MODULE, good)
    other_uri = "file://" + str(OTHER)
    client.send("textDocument/didOpen",
                {"textDocument": {"uri": other_uri, "languageId": "iyi",
                                  "version": 1, "text": other_text}},
                wait=False)
    client.diagnostics(other_uri)

    def ask(version):
        client.send("textDocument/didChange",
                    {"textDocument": {"uri": uri, "version": version},
                     "contentChanges": [{"text": broken}]}, wait=False)
        client.diagnostics(uri)
        reply = client.send("textDocument/completion",
                            {"textDocument": {"uri": uri},
                             "position": {"line": probe_line,
                                          "character": 6}})
        labels = sorted(item["label"] for item in reply["result"]["items"])
        client.send("textDocument/didChange",
                    {"textDocument": {"uri": uri, "version": version + 1},
                     "contentChanges": [{"text": good}]}, wait=False)
        client.diagnostics(uri)
        return labels

    first = ask(2)
    # The focus moves to the other file — the proxy follows the buffer
    # that changes, not the one that is asked about — and then the wire
    # goes quiet for longer than `Proxy::RETIRE_IDLE`: the worker that
    # compiled both is replaced, and its successor is warmed on the
    # other one.
    client.send("textDocument/didChange",
                {"textDocument": {"uri": other_uri, "version": 2},
                 "contentChanges": [{"text": other_text + "\n"}]},
                wait=False)
    client.diagnostics(other_uri)
    time.sleep(RETIRE_IDLE + 1.5)
    last = ask(10)

    client.send("shutdown", {})
    client.send("exit", {}, wait=False)
    client.proc.wait(timeout=30)
    return first, last


def typing_session(argv, pause_every=None):
    """*EDITS* edits, each followed by a hover, and what the tree cost.

    Returns the peak tree megabytes, the cost at rest after each pause,
    and the hover answers first and last: a session that stayed small by
    forgetting the buffers would pass the megabytes and fail the
    answers."""
    text = MODULE.read_text()
    end = text.count("\n")
    client = Client(argv)
    uri = open_module(client, MODULE, text)
    line, character, first = hovering_position(client, uri, text)
    peak = 0
    resting = []
    for round_number in range(EDITS):
        edit(client, uri, round_number + 2, end + round_number)
        hover(client, uri, line, character)
        peak = max(peak, tree_mb(client.proc.pid))
        if pause_every and (round_number + 1) % pause_every == 0:
            # What the session costs once the person stops for a moment:
            # the bound that matters, because it is the one an hour of
            # editing either returns to or does not.
            time.sleep(PAUSE)
            resting.append(tree_mb(client.proc.pid))
    last = hover(client, uri, line, character)
    client.send("shutdown", {})
    client.send("exit", {}, wait=False)
    code = client.proc.wait(timeout=30)
    return peak, resting, first, last, code


def killed_mid_compile(argv, direct, work):
    """Kill the process that is compiling, while it is compiling.

    The in-flight request is a run that does not return — the code lens
    on a module that sleeps — so the kill lands on work that is
    certainly still going, rather than on a race with a hover that may
    already have been answered."""
    text = MODULE.read_text()
    client = Client(argv)
    uri = open_module(client, MODULE, text)
    line, character, _ = hovering_position(client, uri, text)
    slow = os.path.join(work, "slow.iyi")
    with open(slow, "w") as sleeper:
        sleeper.write('module slow\n\nputs "started"\nsleep(2000)\n')
    slow_uri = "file://" + slow
    client.send("textDocument/didOpen",
                {"textDocument": {"uri": slow_uri, "languageId": "iyi",
                                  "version": 1, "text": open(slow).read()}},
                wait=False)
    client.diagnostics(slow_uri)
    running = client.request_nowait("workspace/executeCommand",
                                    {"command": "iyi.run",
                                     "arguments": [slow_uri]})
    time.sleep(1.0)
    own = {os.path.normcase(process_binary(client.proc.pid))}
    victims = [client.proc.pid] if direct else workers(client.proc.pid, own)
    if not victims:
        step("whoever was waiting is told the compile died", False,
             "no worker process to kill")
        return client
    for victim in victims:
        try:
            os.kill(victim, 9)
        except ProcessLookupError:
            pass
    try:
        answer = client.wait_for(lambda m: m.get("id") == running)
        error = answer.get("error", {})
        step("whoever was waiting is told the compile died",
             error.get("code") == -32603 and "did not survive" in
             error.get("message", ""), json.dumps(error)[:100])
    except SystemExit:
        step("whoever was waiting is told the compile died", False,
             "the session closed its pipe: the process that died was the "
             "one holding it")
        return client

    reply = client.send("textDocument/hover",
                        {"textDocument": {"uri": uri},
                         "position": {"line": line, "character": character}})
    step("the next question is answered by a new worker",
         "error" not in reply and bool(reply.get("result")),
         f"worker(s) now {workers(client.proc.pid, own)}")
    return client


def workers(proxy, images):
    """The proxy's children that run one of *images* - its workers, which
    it starts from its own binary. Not every child: a proxy with no
    console of its own, which is how a CI step starts it on Windows, has
    `conhost.exe` among its children too, and the gate took that for a
    worker - renamed Windows' console host "aside", which Windows refuses,
    or killed it and took the proxy's console with it. A child that exits
    between the listing and the question is no longer one."""
    found = []
    for pid in children(proxy):
        try:
            if os.path.normcase(process_binary(pid)) in images:
                found.append(pid)
        except OSError:
            continue
    return found


def unheld(path):
    """Whether nothing holds *path*: it opens with no sharing at all. On
    Windows a process keeps its image open for its whole life, and so does
    a `CreateProcess` still loading it - a start the process list does not
    show yet. A freshly written binary's first start took 1.4 to 1.6 s on a
    Windows machine, its virus scan, against 19 ms after. Elsewhere this
    answers yes: an exec there happens inside a child the listing already
    names."""
    if os.name != "nt":
        return True
    import ctypes
    from ctypes import wintypes
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel32.CreateFileW.restype = wintypes.HANDLE
    kernel32.CreateFileW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD, ctypes.c_void_p,
                                     wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE]
    kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
    # GENERIC_READ, no sharing, OPEN_EXISTING
    handle = kernel32.CreateFileW(path, 0x80000000, 0, None, 3, 0, None)
    if handle == wintypes.HANDLE(-1).value:
        return False
    kernel32.CloseHandle(handle)
    return True


def kill_every_worker(proxy, images, moved):
    """Kill the proxy's workers until it has none, twice seen, and nothing
    holds the binary that was moved. More than one can be alive: a
    retirement starts the successor before it stops the worker it
    replaces, right after the answer that made that one spent - on Windows
    the 24th request, which on a slow machine was one of
    `hovering_position`'s. And on Windows one can be on its way, the start
    of it holding the file the list does not show yet (`unheld`). Answers
    whether the proxy was left with no worker and nothing starting one."""
    empty = 0
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        found = workers(proxy, images)
        empty = 0 if found else empty + 1
        for pid in found:
            try:
                os.kill(pid, 9)
            except (ProcessLookupError, PermissionError):
                # Gone already, or Windows' answer for a process that is
                # already exiting: the retirement is stopping it.
                pass
        if empty >= 2 and unheld(moved):
            return True
        time.sleep(0.1)
    return False


def binary_gone():
    """The compiler's binary, moved out from under a live session.

    Which binary is asked of the kernel rather than assumed: the worker
    is started from the path the proxy captured at startup, and reading
    `/proc/<pid>/exe` is how this gate learns it without hardcoding a
    build layout. Where there is no `/proc`, the step says so."""
    text = MODULE.read_text()
    client = Client(("lsp",))
    uri = open_module(client, MODULE, text)
    line, character, _ = hovering_position(client, uri, text)
    if os.name != "nt" and not os.path.isdir("/proc"):
        print("memory ---- no /proc/<pid>/exe here, so which binary the "
              "worker runs is not knowable; step skipped")
        client.proc.kill()
        return
    # The proxy's own binary, which is the one it starts its workers from.
    binary = process_binary(client.proc.pid)
    aside = binary + ".gate-aside"
    if not workers(client.proc.pid, {os.path.normcase(binary)}):
        step("a session outlives the binary it was started from", False,
             "no worker process to look at")
        client.proc.kill()
        return

    os.rename(binary, aside)
    try:
        # A worker's image reads as the new name once the file is renamed.
        if not kill_every_worker(client.proc.pid,
                                 {os.path.normcase(binary), os.path.normcase(aside)}, aside):
            step("a session outlives the binary it was started from", False,
                 "a worker, or a start of one, still held the moved binary after 30 s")
            client.proc.kill()
            return
        reply = client.send("textDocument/hover",
                            {"textDocument": {"uri": uri},
                             "position": {"line": line,
                                          "character": character}})
        error = reply.get("error", {})
        held = error.get("code") == -32603 and "could not be started" in error.get("message", "")
        detail = json.dumps(error)[:100]
        if not held:
            # What answered, and from which file, so that a run that fails
            # here says what it saw.
            alive = [(pid, process_binary(pid)) for pid in
                     workers(client.proc.pid, {os.path.normcase(binary), os.path.normcase(aside)})]
            detail = f"answered {json.dumps(reply)[:80]}; workers after it {alive}"
        step("a session outlives the binary it was started from",
             held and client.proc.poll() is None, detail)
    finally:
        os.rename(aside, binary)

    reply = client.send("textDocument/hover",
                        {"textDocument": {"uri": uri},
                         "position": {"line": line, "character": character}})
    step("and answers again the moment it is back",
         "error" not in reply and bool(reply.get("result")),
         f"worker(s) now {workers(client.proc.pid, {os.path.normcase(binary)})}")
    client.proc.kill()


def workspace_pull(argv):
    """`workspace/diagnostic` over `samples/iyi`, cold, and the peak tree
    megabytes while it runs; then the same pull with the ids it handed
    out, which is every file `unchanged` only if the first answer judged
    every file. Returns the peak, the files judged, whether the second
    answer said nothing new, and the proxy's own largest megabytes.

    One pull compiled every file in one worker and gave nothing back until
    it answered: 1,443 MB for these 36 files, 5.4 GB for 145, against the
    512 MB a worker is retired at - and retirement waited for the pull to
    end. A worker stops at that bound now, and the proxy carries the rest
    of the pull in a fresh one; the client still gets one answer."""
    root = REPO / "samples" / "iyi"
    # Opt in for this pull and its workers only. The normal gate must
    # retain its uninstrumented sampling path for a same-revision control.
    trace = os.environ.get("IYI_LSP_TRACE") == "1"
    env = os.environ.copy()
    env.pop("IYI_LSP_MEMORY_TRACE", None)
    if trace:
        env["IYI_LSP_MEMORY_TRACE"] = "1"
    client = Client(argv, env=env)
    client.send("initialize", {"processId": None, "rootUri": root.as_uri(),
                               "capabilities": {}})
    client.send("initialized", {}, wait=False)
    if trace:
        print("lsp-memory-trace: event footprints are process lifetime peak MiB "
              "(0 means unavailable), not current RSS; timestamps are wall-clock "
              "observations and may span non-atomic reads", file=sys.stderr, flush=True)
    # Sampled while the pull runs, not after it: what a pull cost is gone
    # the moment its worker is retired.
    peak, proxy, pulling, sampled = [0], [0], [True], [False]

    def sample():
        while pulling[0]:
            if not trace:
                peak[0] = max(peak[0], tree_mb(client.proc.pid))
                proxy[0] = max(proxy[0], rss_mb(client.proc.pid))
                time.sleep(0.25)
                continue
            started = time.time_ns()
            parent = client.proc.pid
            # Keep exactly tree_mb's metric: the parent plus immediate
            # children, each floored to MiB. This is not an atomic snapshot.
            readings = [(parent, rss_mb(parent))]
            readings.extend((pid, rss_mb(pid)) for pid in children(parent))
            total = sum(rss for _, rss in readings)
            proxy[0] = max(proxy[0], readings[0][1])
            if not sampled[0] or total > peak[0]:
                sampled[0] = True
                peak[0] = total
                processes = []
                for pid, rss in readings:
                    try:
                        binary = process_binary(pid)
                    except OSError as error:
                        binary = f"unavailable: {error}"
                    processes.append({"pid": pid, "role": "parent" if pid == parent else "child",
                                      "rss_mib": rss if rss else None, "executable": binary})
                print("lsp-memory-high-water " + json.dumps({
                    "start_unix_ns": started, "end_unix_ns": time.time_ns(),
                    "total_mib": total, "processes": processes,
                    "observation": "non-atomic; null RSS means unavailable or zero; "
                                   "children may start or exit between reads",
                }), file=sys.stderr, flush=True)
            time.sleep(0.25)
    sampler = threading.Thread(target=sample, daemon=True)
    sampler.start()
    reply = client.send("workspace/diagnostic", {"previousResultIds": []})
    pulling[0] = False
    sampler.join()
    items = (reply.get("result") or {}).get("items", [])
    previous = [{"uri": item["uri"], "value": item["resultId"]} for item in items]
    again = client.send("workspace/diagnostic", {"previousResultIds": previous})
    kinds = [item["kind"] for item in (again.get("result") or {}).get("items", [])]
    client.send("shutdown", {})
    client.send("exit", {}, wait=False)
    client.proc.wait(timeout=30)
    whole = bool(items) and len(kinds) == len(items) and all(kind == "unchanged" for kind in kinds)
    return peak[0], len(items), whole, proxy[0]


def one_compile_mb(path):
    """What one compile of *path* costs a worker alone: a fresh worker's
    resident megabytes once it has answered `initialize`, and the last
    `iyi/footprint` it says after opening the file and answering a hover.
    The start is read from the process, not from what it says: a worker
    says its footprint in `FOOTPRINT_STEP` steps from zero, and Windows'
    fresh one, under 32 MB, says nothing until it has compiled, which read
    as a compile that cost nothing (job 135555395513)."""
    client = Client(("lsp", "--worker"))
    said = []
    read = client.read_message

    def reading():
        message = read()
        if message.get("method") == "iyi/footprint":
            said.append(message["params"]["megabytes"])
        return message

    client.read_message = reading
    uri = "file://" + str(path)
    fresh = 0
    try:
        client.send("initialize", {"processId": None,
                                   "rootUri": "file://" + str(REPO),
                                   "capabilities": {}})
        fresh = rss_mb(client.proc.pid)
        client.send("initialized", {}, wait=False)
        client.send("textDocument/didOpen",
                    {"textDocument": {"uri": uri, "languageId": "iyi",
                                      "version": 1, "text": path.read_text()}}, wait=False)
        client.diagnostics(uri)
        hover(client, uri, 0, 0)
        client.send("shutdown", {})
        client.send("exit", {}, wait=False)
        client.proc.wait(timeout=30)
    finally:
        if client.proc.poll() is None:
            client.proc.kill()
    return fresh, (said[-1] if said else 0)


def heavy_module_questions():
    """Questions in a module whose one compile reaches the bound by itself
    keep their worker: a successor would cost the same, so retiring one
    after every answer only made each question pay a whole compile (the
    cursor sweep over std/acme took 486 s and 230 workers on a Linux
    workstation, and 22 s once the proxy learned what a compile costs)."""
    costs = {}
    for name in HEAVY:
        costs[name] = one_compile_mb(REPO / "src/std" / f"{name}.iyi")[1]
        if costs[name] >= RETIRE_FOOTPRINT:
            break
    name, cost = max(costs.items(), key=lambda kv: kv[1])
    if cost < RETIRE_FOOTPRINT:
        # Said, not passed: on a platform whose compile is smaller the case
        # does not arise, and the step has nothing to watch.
        print(f"memory ---- no module of {HEAVY} reaches {RETIRE_FOOTPRINT} MB in one "
              f"compile here ({costs}); the heavy-module step is not asked", flush=True)
        return
    path = REPO / "src/std" / f"{name}.iyi"
    text = path.read_text()
    client = Client(("lsp",))
    seen = set()
    started = time.monotonic()
    asked = 0
    try:
        uri = open_module(client, path, text)
        for line, character in candidates(text):
            if asked >= HEAVY_QUESTIONS:
                break
            hover(client, uri, line, character)
            asked += 1
            seen.update(children(client.proc.pid))
        client.send("shutdown", {})
        client.send("exit", {}, wait=False)
        client.proc.wait(timeout=30)
    finally:
        if client.proc.poll() is None:
            client.proc.kill()
    step("questions in a module one compile of which reaches the bound keep their worker",
         asked == HEAVY_QUESTIONS and len(seen) <= HEAVY_WORKERS,
         f"std/{name} ({cost} MB in one compile): {asked} hovers took {len(seen)} worker(s) "
         f"in {time.monotonic() - started:.1f} s, at most {HEAVY_WORKERS}")


def workspace_gate(argv, measured, direct):
    peak, judged, whole, proxy = workspace_pull(argv)
    detail = (f"{judged} files of samples/iyi in one answer"
              f"{', every one' if whole else ', not every one'}, peak {peak} MB")
    if not measured:
        step("a workspace pull is bounded too", whole,
             detail + " (no /proc here; unmeasured)")
    else:
        # `--direct` has no proxy: the process sampled is the worker.
        bound, made = pull_bound(0 if direct else proxy)
        step("a workspace pull is bounded too",
             whole and peak <= bound,
             detail + f", bound {bound} MB ({made})")


def admission_counts(lines):
    """Count attempted ordinary writes until their fence or worker exit."""
    debt, maximum, backlog, pending_bytes, unmatched = {}, 0, 0, 0, 0
    for line in lines:
        if "lsp-admission" not in line:
            continue
        fields = dict(part.split("=", 1) for part in line.split() if "=" in part)
        event, kind = fields.get("event"), fields.get("kind")
        if event == "queued":
            backlog = max(backlog, int(fields["pending"]))
            pending_bytes = max(pending_bytes, int(fields["pending_bytes"]))
        elif event == "write-start" and kind == "turn":
            pid = fields["worker"]
            debt[pid] = debt.get(pid, 0) + 1
            maximum = max(maximum, sum(debt.values()))
        elif event == "fence" and kind == "turn":
            pid = fields["worker"]
            if debt.get(pid, 0) == 0:
                unmatched += 1
            else:
                debt[pid] -= 1
        elif event == "worker-exit":
            debt.pop(fields["worker"], None)
    return maximum, backlog, pending_bytes, unmatched


def admission_trace(client):
    maximum, backlog, pending_bytes, unmatched = admission_counts(client.stderr_tail)
    step("worker admission keeps one unfenced turn",
         backlog > 0 and maximum == 1 and unmatched == 0,
         f"max unfenced {maximum}, pending {backlog} frames / {pending_bytes} bytes, "
         f"unmatched fences {unmatched}")


def admission_negative():
    # A replay fence cannot release an ordinary turn. A second ordinary
    # write before that turn's own fence must be visible to the gate.
    trace = [
        "lsp-admission event=write-start worker=1 kind=turn",
        "lsp-admission event=write-start worker=1 kind=replay",
        "lsp-admission event=fence worker=1 kind=replay",
        "lsp-admission event=write-start worker=1 kind=turn",
    ]
    step("admission trace rejects two unfenced turns across replay",
         admission_counts(trace)[0] == 2)


def admission_controls(argv):
    """Exercise queued cancels, foreground priority, and a partial pull."""
    with tempfile.TemporaryDirectory(prefix="iyi-lsp-admission") as work:
        root = Path(work)
        path = root / "main.iyi"
        source = "def anchor\n  1\nend\n" + "# padding\n" * 80
        path.write_text(source, encoding="utf-8")
        expected = {path.as_uri()}
        for number in range(14):
            module = root / f"item{number:02}.iyi"
            module.write_text(f"module item{number:02}\n\n"
                              f"pub def value{number:02} : Int32\n  {number}\nend\n",
                              encoding="utf-8")
            expected.add(module.as_uri())
        uri = path.as_uri()
        doc = {"textDocument": {"uri": uri}}
        client = Client(argv, env={**os.environ, "IYI_LSP_MEMORY_TRACE": "1"})
        client.stderr_tail = collections.deque(client.stderr_tail)

        def collect(ids, verdict_version=None):
            answers = {}
            verdict = barrier = None
            while True:
                message = client.read_message()
                rid = message.get("id")
                response = "result" in message or "error" in message
                if barrier is not None and rid == barrier and response:
                    return answers
                if rid in ids and response:
                    if rid in answers:
                        raise RuntimeError(f"duplicate reply for {rid}")
                    answers[rid] = message
                if verdict_version is not None and message.get("method") == "textDocument/publishDiagnostics":
                    params = message["params"]
                    if params.get("uri") == uri and params.get("version") == verdict_version:
                        if verdict is not None or params.get("diagnostics") != []:
                            raise RuntimeError(f"duplicate or incorrect verdict for version {verdict_version}")
                        verdict = params
                if len(answers) == len(ids):
                    if verdict_version is None:
                        return answers
                    if verdict is not None and barrier is None:
                        # Drain through the next ordinary reply to catch a
                        # duplicate. Neither this nor the outline publishes.
                        barrier = client.request_nowait("textDocument/documentSymbol", doc)
                    elif verdict is None:
                        LAST["sent"] = f"outline received; waiting for version {verdict_version} diagnostics"

        try:
            client.send("initialize", {"rootUri": root.as_uri(), "capabilities": {}})
            client.send("initialized", {}, wait=False)
            client.send("textDocument/didOpen",
                        {"textDocument": {"uri": uri, "languageId": "iyi",
                                          "version": 1, "text": source}}, wait=False)
            client.diagnostics(uri)

            count = 8
            cancel_ids = range(client.next_id + 1, client.next_id + count + 1)
            frames = [("textDocument/didChange",
                       {"textDocument": {"uri": uri, "version": 2},
                        "contentChanges": [{"text": source + "# version 2\n"}]}, False)]
            frames.extend(("textDocument/documentSymbol", doc, True) for _ in cancel_ids)
            frames.extend(("$/cancelRequest", {"id": rid}, False) for rid in cancel_ids)
            ids = client.write_batch(frames)
            answers = collect(ids)
            cancelled = sum(answer.get("error", {}).get("code") == -32800
                            for answer in answers.values())
            valid = all("result" in answer or answer.get("error", {}).get("code") == -32800
                        for answer in answers.values())
            step("queued cancellations preserve every request",
                 valid and cancelled > 0 and len(answers) == count,
                 f"{cancelled} cancelled of {len(answers)} answered")

            ids = client.write_batch([
                ("textDocument/didChange",
                 {"textDocument": {"uri": uri, "version": 3},
                  "contentChanges": [{"text": source + "# version 3\n"}]}, False),
                ("workspace/diagnostic", {"previousResultIds": []}, True),
                ("textDocument/documentSymbol", doc, True),
            ])
            answers = collect(ids)
            error = answers[ids[0]].get("error", {})
            priority = (error.get("code") == -32802 and
                        error.get("data", {}).get("retriggerRequest") is True)
            names = [item["name"] for item in answers[ids[1]].get("result") or []]
            step("already queued foreground work interrupts a workspace pull",
                 priority and names == ["anchor"],
                 f"pull {error.get('code')}, outline {names}")

            pull_trace_start = len(client.stderr_tail)
            reply = client.send("workspace/diagnostic", {"previousResultIds": []})
            items = (reply.get("result") or {}).get("items", [])
            uris = [item.get("uri") for item in items]
            step("a partial workspace pull continues across worker hydration",
                 len(uris) == len(expected) and set(uris) == expected
                 and all(item.get("kind") == "full" for item in items),
                 f"{len(uris)} distinct verdicts for {len(expected)} files")
            reply = client.send("textDocument/documentSymbol", doc)
            step("the continued pull leaves the session usable",
                 [item["name"] for item in reply.get("result") or []] == ["anchor"])
            import signal
            image = os.path.normcase(process_binary(client.proc.pid))
            victims = workers(client.proc.pid, {image})
            change = {"textDocument": {"uri": uri},
                      "contentChanges": [{"range": {
                          "start": {"line": 0, "character": 10},
                          "end": {"line": 0, "character": 10}}, "text": "s"}]}
            if len(victims) != 1:
                raise RuntimeError(f"expected one worker for this client, found {victims}")
            worker = victims[0]
            frames = [("textDocument/didChange", change, False),
                      ("textDocument/documentSymbol", doc, True)]
            with ExitStack() as held:
                if sys.platform.startswith("linux"):
                    # Like a child inheriting the handles: a write can
                    # succeed, and EOF need not announce the worker's death.
                    for fd, mode in ((0, os.O_RDONLY), (1, os.O_WRONLY)):
                        held.callback(os.close, os.open(f"/proc/{worker}/fd/{fd}", mode | os.O_NONBLOCK))
                if os.name == "posix":
                    # Stop the worker, not the proxy. The change must have
                    # reached the live worker's pipe while it could not read.
                    os.kill(worker, signal.SIGSTOP)
                    stopped = True
                    try:
                        deadline = time.monotonic() + 10
                        while True:
                            if sys.platform.startswith("linux"):
                                state = Path(f"/proc/{worker}/stat").read_text().rsplit(")", 1)[1].split()[0]
                            else:
                                state = subprocess.check_output(
                                    ["ps", "-o", "state=", "-p", str(worker)], text=True).strip()
                            if state.startswith("T"):
                                break
                            if time.monotonic() >= deadline:
                                raise RuntimeError(f"worker {worker} never stopped")
                            time.sleep(0.01)
                        start = len(client.stderr_tail)
                        ids = client.write_batch(frames)
                        prefix = f"event=write-start worker={worker} kind="
                        deadline = time.monotonic() + 10
                        while True:
                            trace = "\n".join(list(client.stderr_tail)[start:])
                            _, change_write, after = trace.partition(prefix + "turn method=textDocument/didChange")
                            if change_write and prefix + "fence method=iyi/proxy/fence" in after:
                                break
                            if time.monotonic() >= deadline:
                                raise RuntimeError(f"worker {worker} was not written the change and fence")
                            time.sleep(0.01)
                        os.kill(worker, signal.SIGKILL)
                        stopped = False
                    finally:
                        if stopped and worker in workers(client.proc.pid, {image}):
                            os.kill(worker, signal.SIGCONT)
                else:
                    os.kill(worker, signal.SIGTERM)
                    ids = client.write_batch(frames)
                # Either the push or the outline may arrive first.
                answers = collect(ids, verdict_version=4)
            names = [item["name"] for item in answers[ids[0]].get("result") or []]
            step("worker recovery publishes the unread edit and applies it once",
                 names == ["anchors"], f"outline {names}, one clean verdict for version 4")
            client.send("textDocument/didSave", doc, wait=False)
            saved = client.diagnostics(uri)
            step("a save after worker recovery keeps the buffer version",
                 saved.get("version") == 4, f"version {saved.get('version')}")
            client.send("shutdown", {})
            client.send("exit", {}, wait=False)
            step("admission control session exits after shutdown",
                 client.proc.wait(timeout=30) == 0)
            client.stderr_reader.join(5)
            # Only a file walk can emit file_start. The first file after
            # each partial must be the one it deferred, on another PID.
            yielded = None
            partials = resumed = 0
            for line in list(client.stderr_tail)[pull_trace_start:]:
                if "lsp-memory-event " not in line:
                    continue
                fields = dict(part.split("=", 1) for part in line.split() if "=" in part)
                if fields.get("event") == "workspace_partial":
                    partials += 1
                    yielded = fields["pid"], fields["next_uri"]
                elif yielded and fields.get("event") == "file_start":
                    old_pid, next_uri = yielded
                    resumed += fields["pid"] != old_pid and fields["uri"] == next_uri
                    yielded = None
            step("workspace continuation resumes the deferred file on a successor",
                 partials > 0 and resumed == partials,
                 f"{resumed} of {partials} partials continued on a new worker")
            admission_trace(client)
        finally:
            if client.proc.poll() is None:
                client.proc.kill()


def editor_session(argv, direct, keys=12, gap=0.03):
    """Pipeline the requests an editor sends on each keystroke.

    Unlike typing_session, the client reads answers while it keeps typing.
    A worker that waits for an idle wire before retiring cannot assume this
    client will give it one. The buffer remains valid, so every hover has
    the same answer and a fresh session can independently check its last
    verdict and hover.
    """
    ceiling, rest_ceiling = 1200, PACED_CEILING_MB
    methods = ("textDocument/semanticTokens/full", "textDocument/inlayHint",
               "textDocument/codeLens", "textDocument/documentSymbol",
               "textDocument/foldingRange", "textDocument/diagnostic",
               "textDocument/hover")
    with tempfile.TemporaryDirectory(prefix="iyi-lsp-editor") as work:
        path = Path(work) / "app.iyi"
        original = "value = 1\nputs value\n# "
        path.write_text(original)
        uri = path.as_uri()
        root = Path(work).as_uri()
        client = Client(argv, env={**os.environ, "IYI_LSP_MEMORY_TRACE": "1"})
        client.stderr_tail = collections.deque(client.stderr_tail)
        stopped = threading.Event()
        state = threading.Condition()
        writes = threading.Lock()
        answers, answer_times, verdicts, reader_error, duplicates = {}, {}, [], [], []
        peak, proxy_peak, samples, worker_samples, pids = [0], [0], [0], [0], set()
        first_seen = {}
        reader = sampler = None
        try:
            client.send("initialize", {"processId": None, "rootUri": root,
                                       "capabilities": {}})
            client.send("initialized", {}, wait=False)
            client.send("textDocument/didOpen",
                        {"textDocument": {"uri": uri, "languageId": "iyi",
                                          "version": 1, "text": original}}, wait=False)
            client.diagnostics(uri)
            initial_hover = hover(client, uri, 1, 6)
            proxy_start = rss_mb(client.proc.pid)
            image = os.path.normcase(process_binary(client.proc.pid))
            initial_children = set(children(client.proc.pid))

            def read_answers():
                try:
                    while not stopped.is_set():
                        message = client.read_message()
                        method = message.get("method")
                        if method and "id" in message:
                            body = json.dumps({"jsonrpc": "2.0", "id": message["id"],
                                               "result": None}).encode()
                            with writes:
                                client.raw(b"Content-Length: %d\r\n\r\n%s" % (len(body), body))
                        with state:
                            if method == "textDocument/publishDiagnostics":
                                verdicts.append(message["params"])
                            elif "id" in message and ("result" in message or "error" in message):
                                if message["id"] in answers:
                                    duplicates.append(message["id"])
                                answers[message["id"]] = message
                                answer_times[message["id"]] = time.monotonic()
                            state.notify_all()
                except (SystemExit, OSError, ValueError) as error:
                    if not stopped.is_set():
                        with state:
                            reader_error.append(str(error))
                            state.notify_all()

            def sample():
                while not stopped.is_set():
                    kids = children(client.proc.pid)
                    readings = {pid: rss_mb(pid) for pid in kids}
                    parent = rss_mb(client.proc.pid)
                    measured = parent + sum(readings.values())
                    workers_seen = set()
                    for pid in kids:
                        try:
                            if os.path.normcase(process_binary(pid)) == image:
                                workers_seen.add(pid)
                        except OSError:
                            pass
                    with state:
                        pids.update(workers_seen)
                        for pid in workers_seen:
                            first_seen.setdefault(pid, time.monotonic())
                        if any(readings[pid] > 0 for pid in workers_seen):
                            worker_samples[0] += 1
                        peak[0] = max(peak[0], measured)
                        proxy_peak[0] = max(proxy_peak[0], parent)
                        samples[0] += 1
                    time.sleep(0.1)

            def request(method, params):
                with writes:
                    return client.request_nowait(method, params)

            def wait_for_ids(ids):
                deadline = time.monotonic() + 180
                with state:
                    while not ids.issubset(answers) and not reader_error:
                        left = deadline - time.monotonic()
                        if left <= 0:
                            raise RuntimeError(f"{len(ids - answers.keys())} editor answers missing")
                        state.wait(min(left, 1))
                    if reader_error:
                        raise RuntimeError(reader_error[0])

            reader = threading.Thread(target=read_answers, daemon=True)
            sampler = threading.Thread(target=sample, daemon=True)
            reader.start()
            sampler.start()
            workspace = request("workspace/diagnostic", {"previousResultIds": []})
            workspace_ids = {workspace}
            sent, hovers = set(), []
            typing_start = time.monotonic()
            text = original
            for number in range(keys):
                column = len(text.rsplit("\n", 1)[-1])
                text += "x"
                position = {"line": 2, "character": column}
                change = ({"range": {"start": position, "end": position}, "text": "x"}
                          if number % 2 == 0 else {"text": text})
                with writes:
                    client.send("textDocument/didChange",
                                {"textDocument": {"uri": uri, "version": number + 2},
                                 "contentChanges": [change]}, wait=False)
                for method in methods:
                    params = {"textDocument": {"uri": uri}}
                    if method == "textDocument/inlayHint":
                        params["range"] = {"start": {"line": 0, "character": 0},
                                           "end": {"line": 200, "character": 0}}
                    if method == "textDocument/hover":
                        params["position"] = {"line": 1, "character": 6}
                    rid = request(method, params)
                    sent.add(rid)
                    if method == "textDocument/hover":
                        hovers.append(rid)
                with state:
                    finished = workspace in answers
                if finished:
                    workspace = request("workspace/diagnostic", {"previousResultIds": []})
                    workspace_ids.add(workspace)
                time.sleep(gap)
            typing_end = time.monotonic()
            typing_seconds = typing_end - typing_start
            sent.update(workspace_ids)
            wait_for_ids(sent)
            # A pull interrupted by typing asks the client to retrigger it.
            # The quiet pull must actually complete.
            final_workspace = request("workspace/diagnostic", {"previousResultIds": []})
            wait_for_ids({final_workspace})
            with state:
                saved_peak = peak[0]
                seen = set(pids)
                switched_while_typing = {
                    pid for pid, at in first_seen.items()
                    if pid not in initial_children and at <= typing_end
                }
                during = sum(answer_times[rid] <= typing_end for rid in sent)
                response_seconds = max(answer_times[rid] for rid in sent) - typing_start
                saved_proxy = proxy_peak[0]
                latest = next((v for v in reversed(verdicts)
                               if v.get("uri") == uri and v.get("version") == keys + 1), None)
                failures = [(rid, answers[rid]["error"]) for rid in sent
                            if "error" in answers[rid]
                            and not (rid in workspace_ids
                                     and answers[rid]["error"].get("code") == -32802
                                     and answers[rid]["error"].get("data", {}).get("retriggerRequest"))]
                if "error" in answers[final_workspace]:
                    failures.append((final_workspace, answers[final_workspace]["error"]))
                hover_results = [answers[rid].get("result") for rid in hovers]
            step("pipelined editor traffic is bounded",
                 samples[0] > 0 and saved_peak > 0 and (direct or worker_samples[0] > 0)
                 and saved_peak <= ceiling,
                 f"{keys} edits targeting {gap * 1000:.0f} ms gaps in {typing_seconds:.1f} s, "
                 f"peak {saved_peak} MiB, bound {ceiling} MiB, {len(seen)} worker(s), "
                 f"proxy {proxy_start} to {saved_proxy} MiB; "
                 f"{len(sent) / typing_seconds:.1f} requests/s sent, "
                 f"{during / typing_seconds:.1f} answers/s while typing, "
                 f"{len(sent) / response_seconds:.1f} answers/s through drain")
            if not direct:
                print(f"memory ---- {len(switched_while_typing)} new worker(s) observed while typing; "
                      "this small case checks ordering, not a production rollover", flush=True)
            step("pipelined requests keep their answers", not failures and not duplicates,
                 f"{len(sent) + 1} answers, {len(failures)} errors, "
                 f"{len(duplicates)} duplicate answers: {failures[:2]}")

            fresh = Client(argv)
            try:
                fresh.send("initialize", {"processId": None, "rootUri": root,
                                          "capabilities": {}})
                fresh.send("initialized", {}, wait=False)
                fresh.send("textDocument/didOpen",
                           {"textDocument": {"uri": uri, "languageId": "iyi",
                                             "version": keys + 1, "text": text}}, wait=False)
                fresh_verdict = fresh.diagnostics(uri)
                fresh_hover = hover(fresh, uri, 1, 6)
                fresh.send("shutdown", {})
                fresh.send("exit", {}, wait=False)
                fresh.proc.wait(timeout=30)
            finally:
                if fresh.proc.poll() is None:
                    fresh.proc.kill()
            values = [((result or {}).get("contents") or {}).get("value", "")
                      for result in hover_results]
            step("verdict and hovers match a fresh session after replacements",
                 latest is not None and latest.get("diagnostics") == fresh_verdict.get("diagnostics")
                 and bool(initial_hover) and initial_hover == fresh_hover
                 and all(value == fresh_hover for value in values),
                 f"final version {latest and latest.get('version')}, "
                 f"{len(values)} hovers, {len(fresh_hover)} chars")

            time.sleep(RETIRE_IDLE + 1.5)
            rested = tree_mb(client.proc.pid)
            step("pipelined traffic gives memory back after a pause",
                 rested > 0 and rested <= rest_ceiling,
                 f"at rest {rested} MB, bound {rest_ceiling} MB")
            shutdown = request("shutdown", {})
            wait_for_ids({shutdown})
            with writes:
                client.send("exit", {}, wait=False)
            step("pipelined session exits after shutdown",
                 client.proc.wait(timeout=30) == 0)
            if not direct:
                client.stderr_reader.join(5)
                admission_trace(client)
        finally:
            stopped.set()
            if client.proc.poll() is None:
                client.proc.kill()
            if reader:
                reader.join(5)
            if sampler:
                sampler.join(5)


def open_tabs_session(argv, direct):
    """Restore 25 tabs in one burst and check every verdict and hover."""
    ceiling = 1200
    with tempfile.TemporaryDirectory(prefix="iyi-lsp-tabs") as work:
        root = Path(work)
        documents = []
        for number in range(25):
            lines = [f"module tab{number:02}"]
            for n in range(23):
                lines.extend([f"def value_{n} : Int32", f"  {n}", "end", ""])
            lines.extend(["puts value_0", "# open tab", "# end"])
            text = "\n".join(lines) + "\n"
            path = root / f"tab{number:02}.iyi"
            path.write_text(text, encoding="utf-8")
            # On disk every tab calls value_0. Only its unsaved buffer
            # declares this signature; losing or swapping a tab is visible.
            symbol = f"unsaved_tab_{number:02}"
            documents.append((path.as_uri(), text.replace("value_0", symbol), symbol))
        client = Client(argv, env={**os.environ, "IYI_LSP_MEMORY_TRACE": "1"})
        client.stderr_tail = collections.deque(client.stderr_tail)
        stopped, state = threading.Event(), threading.Condition()
        answers, verdicts, errors = {}, {}, []
        peak, proxy_peak, worker_samples, pids = [0], [0], [0], set()
        reader = sampler = None
        try:
            client.send("initialize", {"processId": None, "rootUri": root.as_uri(),
                                       "capabilities": {}})
            client.send("initialized", {}, wait=False)
            proxy_start = rss_mb(client.proc.pid)
            image = os.path.normcase(process_binary(client.proc.pid))

            def read_answers():
                try:
                    while not stopped.is_set():
                        message = client.read_message()
                        with state:
                            if message.get("method") == "textDocument/publishDiagnostics":
                                uri = message["params"]["uri"]
                                if uri in verdicts:
                                    errors.append(f"duplicate verdict for {uri}")
                                verdicts[uri] = message["params"]
                            elif "id" in message and ("result" in message or "error" in message):
                                if message["id"] in answers:
                                    errors.append(f"duplicate answer for {message['id']}")
                                answers[message["id"]] = message
                            state.notify_all()
                except (SystemExit, OSError, ValueError) as error:
                    if not stopped.is_set():
                        with state:
                            errors.append(str(error))
                            state.notify_all()

            def sample():
                while not stopped.is_set():
                    parent = rss_mb(client.proc.pid)
                    kids = children(client.proc.pid)
                    readings = {pid: rss_mb(pid) for pid in kids}
                    workers_seen = set()
                    for pid in kids:
                        try:
                            if os.path.normcase(process_binary(pid)) == image:
                                workers_seen.add(pid)
                        except OSError:
                            pass
                    with state:
                        pids.update(workers_seen)
                        worker_samples[0] += int(any(readings[pid] > 0 for pid in workers_seen))
                        proxy_peak[0] = max(proxy_peak[0], parent)
                        peak[0] = max(peak[0], parent + sum(readings.values()))
                    time.sleep(0.1)

            reader = threading.Thread(target=read_answers, daemon=True)
            sampler = threading.Thread(target=sample, daemon=True)
            reader.start()
            sampler.start()
            opened_at = time.monotonic()
            frames = [
                ("textDocument/didOpen",
                 {"textDocument": {"uri": uri, "languageId": "iyi",
                                   "version": 1, "text": text}}, False)
                for uri, text, _ in documents
            ]
            client.write_batch(frames)
            ids = [
                client.request_nowait("textDocument/hover",
                                      {"textDocument": {"uri": uri},
                                       "position": {"line": 93, "character": 8}})
                for uri, _, _ in documents
            ]
            sent_at = time.monotonic()
            deadline = sent_at + 180
            with state:
                while (len(verdicts) < len(documents) or not set(ids).issubset(answers)) and not errors:
                    remaining = deadline - time.monotonic()
                    if remaining <= 0:
                        raise RuntimeError(f"only {len(verdicts)} verdicts and {len(answers)} answers")
                    state.wait(min(remaining, 1))
                if errors:
                    raise RuntimeError(errors[0])
                elapsed = time.monotonic() - opened_at
                saved_peak, saved_proxy, seen = peak[0], proxy_peak[0], set(pids)
            step("opening 25 tabs at once is bounded",
                 saved_peak > 0 and (direct or worker_samples[0] > 0) and saved_peak <= ceiling,
                 f"25 files, {sum(text.count(chr(10)) for _, text, _ in documents)} lines, "
                 f"tree peak {saved_peak} MiB, bound {ceiling} MiB, "
                 f"proxy {proxy_start} to {saved_proxy} MiB, {len(seen)} worker(s), "
                 f"sent in {sent_at - opened_at:.2f}s, answered in {elapsed:.2f}s")
            fresh = Client(argv)
            try:
                fresh.send("initialize", {"processId": None, "rootUri": root.as_uri(),
                                          "capabilities": {}})
                fresh.send("initialized", {}, wait=False)
                uri, text, _ = documents[0]
                fresh.send("textDocument/didOpen",
                           {"textDocument": {"uri": uri, "languageId": "iyi",
                                             "version": 1, "text": text}}, wait=False)
                fresh_verdict = fresh.diagnostics(uri)
                fresh_hover = hover(fresh, uri, 93, 8)
                fresh.send("shutdown", {})
                fresh.send("exit", {}, wait=False)
                fresh.proc.wait(timeout=30)
            finally:
                if fresh.proc.poll() is None:
                    fresh.proc.kill()
            values = [
                ((answers[rid].get("result") or {}).get("contents") or {}).get("value", "")
                for rid in ids
            ]
            valid = not fresh_verdict.get("diagnostics") and all(
                verdicts[uri].get("version") == 1 and
                verdicts[uri].get("diagnostics") == fresh_verdict.get("diagnostics")
                for uri, _, _ in documents)
            matches = sum(symbol in value for (_, _, symbol), value in zip(documents, values))
            step("each restored tab answers for its own unsaved buffer",
                 valid and values[0] == fresh_hover and matches == len(documents)
                 and all("error" not in answers[rid] for rid in ids),
                 f"{len(verdicts)} verdicts, {matches} distinct unsaved signatures")
            time.sleep(RETIRE_IDLE + 1.5)
            rested = tree_mb(client.proc.pid)
            step("opening tabs gives memory back after a pause",
                 0 < rested <= PACED_CEILING_MB,
                 f"at rest {rested} MiB, bound {PACED_CEILING_MB} MiB")
            shutdown = client.request_nowait("shutdown", {})
            with state:
                deadline = time.monotonic() + 30
                while shutdown not in answers and not errors:
                    remaining = deadline - time.monotonic()
                    if remaining <= 0:
                        raise RuntimeError("shutdown did not answer")
                    state.wait(min(remaining, 1))
            client.send("exit", {}, wait=False)
            step("restored tab session exits after shutdown", client.proc.wait(timeout=30) == 0)
            if not direct:
                client.stderr_reader.join(5)
                admission_trace(client)
        finally:
            stopped.set()
            if client.proc.poll() is None:
                client.proc.kill()
            if reader:
                reader.join(5)
            if sampler:
                sampler.join(5)


def main():
    # A step takes seconds; five minutes with none finished is a server
    # that stopped answering, named and killed rather than waited on.
    watchdog(300)
    direct = "--direct" in sys.argv
    argv = ("lsp", "--worker") if direct else ("lsp",)
    if direct:
        print("memory ---- driving `iyi lsp --worker`: one process, no "
              "retirement. This is the shape the bounds below rule out.")
    measured = rss_mb(os.getpid()) > 0
    if not direct:
        admission_negative()
    if "--controls-only" in sys.argv:
        if direct:
            raise SystemExit("the admission controls need the proxy")
        admission_controls(argv)
        if FAILURES:
            sys.exit(1)
        return
    if "--workspace-only" in sys.argv:
        workspace_gate(argv, measured, direct)
        if FAILURES:
            sys.exit(1)
        return
    if "--tabs-only" in sys.argv:
        open_tabs_session(argv, direct)
        if FAILURES:
            sys.exit(1)
        return


    editor_session(argv, direct)
    if "--editor-only" in sys.argv:
        if FAILURES:
            sys.exit(1)
        return
    open_tabs_session(argv, direct)
    if not direct:
        admission_controls(argv)
    if "--admission-only" in sys.argv:
        if FAILURES:
            sys.exit(1)
        return


    peak, _, first, last, code = typing_session(argv)
    detail = f"{EDITS} edits with no pause, peak {peak} MB"
    if not measured:
        step("typing without a pause is bounded", True,
             detail + " (no /proc here; unmeasured)")
    else:
        step("typing without a pause is bounded", peak <= TYPING_CEILING_MB,
             detail + f", bound {TYPING_CEILING_MB} MB")
    step("the session exits 0 after shutdown", code == 0, f"exit {code}")
    # The answers, either side of however many retirements happened in
    # between. `first` is from the worker that opened the file; `last`
    # may be from its fourth successor.
    step("the hover survives every replacement",
         bool(first) and first == last,
         f"{len(first)} chars, identical" if first == last
         else f"{first[:40]!r} -> {last[:40]!r}")

    _, resting, first, last, code = typing_session(argv,
                                                   pause_every=PAUSE_EVERY)
    rested = max(resting) if resting else 0
    detail = (f"{EDITS} edits, a {PAUSE}s pause every {PAUSE_EVERY}, "
              f"at rest {resting} MB")
    if not measured:
        step("a pause hands the memory back", True,
             detail + " (no /proc here; unmeasured)")
    else:
        step("a pause hands the memory back", rested <= PACED_CEILING_MB,
             detail + f", bound {PACED_CEILING_MB} MB")
    step("the paced session's hover is right too",
         bool(first) and first == last, f"{len(first)} chars")

    first, last = completion_across_retirement(argv)
    step("a completion mid-edit survives every replacement",
         bool(first) and first == last,
         f"{len(first)} item(s) for `s.up`, identical" if first == last
         else f"{first} -> {last}")

    workspace_gate(argv, measured, direct)

    # A rebuild unlinks the binary under a running session, which
    # `lsp_session.py` step 46 holds for the process the editor talks to.
    # The worker is a *second* process started from that same path, so
    # the split opened a new window: no worker, no binary, a client
    # holding buffers. The answer has to be a refusal that names the
    # path, not a session that ends.
    if direct:
        print("memory ---- the missing-binary step needs a worker to "
              "respawn; there is none in this shape")
    else:
        binary_gone()
        heavy_module_questions()

    with tempfile.TemporaryDirectory(prefix="iyi-lsp-memory") as work:
        client = killed_mid_compile(argv, direct, work)
        try:
            client.proc.kill()
        except OSError:
            pass

    if FAILURES:
        print(f"lsp memory: {len(FAILURES)} step(s) failed: "
              f"{', '.join(FAILURES)}")
        sys.exit(1)
    print("lsp memory: measured editor workloads passed")


if __name__ == "__main__":
    main()
