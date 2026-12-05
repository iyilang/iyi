"""Section 2c3b of bench/selfhost_lower_core_1_exercise.sh: one preemption fixture's port module against hosted's.

    preempt_compare.py HOSTNORM PORTNORM HOSTRAW PORTRAW TARGET FIXTURE

HOSTNORM and PORTNORM are both modules printed through the port's oracle; HOSTRAW and PORTRAW are the modules as
written (hosted's after bench/lib/preempt_norm.sh), for the global declarations the oracle does not print.
PREEMPT_EXPECT holds `checked=` and `plain=` (`;`-separated fnmatch patterns of function names, each of which must
match a function) and `ids=yes|no` (whether hosted's module has loop IDs), the fixture's intent as hosted shows it.

Exit 0: every function, the loop IDs and the preemption globals agree. Exit 1: they do not (one `decisive:` line).
Exit 2: the script could not judge (a crash is never a caught mutation).
"""
import fnmatch
import os
import re
import sys
import traceback

DEFINE = re.compile(r'@("[^"]*"|[^\s(]+)\(')
CALLEE = re.compile(r'\bcall [^@]*@("[^"]*"|[\w.$]+)\(')
ACCESSOR = '"*IyiWorkers::preempt"'


def split(path):
    funs, meta, cur = {}, [], None
    with open(path) as f:
        for line in f:
            if line.startswith("define "):
                cur = DEFINE.search(line).group(1)
                funs[cur] = [line]
            elif cur is not None:
                funs[cur].append(line)
                if line.startswith("}"):
                    cur = None
            elif line.startswith("!"):
                meta.append(line)
    return funs, meta


def preempt_globals(path):
    with open(path) as f:
        return sorted(l.rstrip("\n") for l in f if l.startswith(("@", "declare ")) and "preempt" in l)


def shape(body):
    """What an exempt function must still agree on: its checks, its loop IDs and what it calls."""
    resumes = sum(1 for l in body if l.startswith("preempt_resume"))
    loops = sum(l.count("!llvm.loop") for l in body)
    callees = sorted(set(m.group(1) for l in body for m in CALLEE.finditer(l)) - {ACCESSOR})
    return resumes, loops, callees


def matching(funs, pattern):
    return [n for n in funs if n == pattern or fnmatch.fnmatchcase(n, pattern)]


def judge(host_path, port_path, host_raw, port_raw, target, fixture):
    expect = dict(arg.split("=", 1) for arg in os.environ["PREEMPT_EXPECT"].split())
    host, host_meta = split(host_path)
    port, port_meta = split(port_path)
    # Known to differ outside preemption: `main` (the prelude's __iyi_main declaration) on both sides, and on x86_64
    # Linux the thread-local word, which the port reads through the accessor where hosted reads the thread pointer
    # inline (lower/NEEDS.md, the thread-local row): the accessor is the port's alone, and `IyiWorkers.start` writes the
    # word. An exempt function present on both sides must still have the same checks, loop IDs and callees.
    known = {"main": "both"}
    if target.startswith("x86_64-unknown-linux"):
        known[ACCESSOR] = "port"
        known['"*IyiWorkers::start:Nil"'] = "both"
    bad = []
    for pattern in [p for p in expect["checked"].split(";") if p]:
        names = matching(host, pattern)
        if not names:
            bad.append("hosted has no %s" % pattern)
        for name in names:
            if not any(l.startswith("preempt_resume") for l in host[name]):
                bad.append("hosted %s does not check" % name)
    for pattern in [p for p in expect["plain"].split(";") if p]:
        names = matching(host, pattern)
        if not names:
            bad.append("hosted has no %s" % pattern)
        for name in names:
            if any("preempt" in l for l in host[name]):
                bad.append("hosted %s checks" % name)
    if bool(host_meta) != (expect["ids"] == "yes"):
        bad.append("hosted loop IDs: %d, expected %s" % (len(host_meta), expect["ids"]))
    for name in sorted(set(host) | set(port)):
        side = known.get(name)
        if side == "port":
            if name in host or name not in port:
                bad.append("%s is not the port's alone" % name)
        elif name not in port:
            bad.append("%s missing from the port" % name)
        elif name not in host:
            bad.append("%s only in the port" % name)
        elif side == "both":
            if shape(host[name]) != shape(port[name]):
                bad.append("%s: checks, loop IDs or callees differ (hosted %s, port %s)" % (name, shape(host[name]), shape(port[name])))
        elif host[name] != port[name]:
            at = next(i for i, (a, b) in enumerate(zip(host[name] + [""], port[name] + [""])) if a != b)
            bad.append("%s differs at line %d" % (name, at + 1))
    if host_meta != port_meta:
        bad.append("loop-ID metadata differs")
    if preempt_globals(host_raw) != preempt_globals(port_raw):
        bad.append("the preemption globals differ (hosted %s, port %s)" % (preempt_globals(host_raw), preempt_globals(port_raw)))
    if bad:
        print("decisive: %s %s: %s" % (fixture, target, "; ".join(bad)))
        return 1
    print("  %s %s: %d functions, the loop IDs and the preemption globals identical to hosted" % (fixture, target, len(set(host) - set(known))))
    return 0


if __name__ == "__main__":
    try:
        status = judge(*sys.argv[1:7])
    except Exception:
        traceback.print_exc()
        status = 2
    sys.exit(status)
