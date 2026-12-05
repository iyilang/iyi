r"""Section 2c3c of bench/selfhost_lower_core_1_exercise.sh: one program built against the real prelude (src/iyi), hosted's
module against the port's, on the modules' raw text.

    preempt_sets.py HOSTRAW PORTRAW TARGET CHECKED PROC

Three sets of defined function names must be equal: the functions holding a `preempt_resume` block (the ones whose
loops check), the `$runtime` copies (library defs compiled for the runtime), and the proc literals (`~proc...`, whose
names spell the file a literal is written in). Hosted's module must show the fixture's intent: a checking function
whose name starts with CHECKED, at least one runtime copy, and a proc literal whose name holds PROC (a file name
spelled with `/`; a Windows host's separator, written `\\` in hosted's module, reads as `/` here).

Exit 0: the sets agree. Exit 1: they do not (one `decisive:` line, then up to ten names each side holds alone).
Exit 2: the script could not judge (a crash is never a caught mutation).
"""
import re
import sys
import traceback

DEFINE = re.compile(r'^define\b[^@]*@("(?:[^"\\]|\\.)*"|[^\s(]+)\(')
RESUME = re.compile(r'^preempt_resume\d*:')


def sets(path):
    checked, runtime, procs, cur = set(), set(), set(), None
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            m = DEFINE.match(line)
            if m:
                cur = m.group(1).strip('"')
                if cur.endswith("$runtime"):
                    runtime.add(cur)
                if cur.startswith("~proc") or cur.startswith(".7E.proc"):
                    procs.add(cur)
            elif line.startswith("}"):
                cur = None
            elif cur is not None and RESUME.match(line):
                checked.add(cur)
    return {"checking functions": checked, "$runtime copies": runtime, "proc literals": procs}


def main():
    host_raw, port_raw, target, checked, proc = sys.argv[1:6]
    hosted, port = sets(host_raw), sets(port_raw)
    intent = [
        ("checking functions", lambda n: n.startswith(checked)),
        ("$runtime copies", lambda n: True),
        ("proc literals", lambda n: proc in re.sub(r"\\+", "/", n)),
    ]
    for kind, wanted in intent:
        if not any(wanted(n) for n in hosted[kind]):
            print(f"  {target}: hosted's module lacks the fixture's {kind}; no verdict")
            return 2
    verdict = 0
    for kind in hosted:
        a, b = hosted[kind], port[kind]
        if a == b:
            print(f"  {target}: {len(a)} {kind}, the hosted set")
            continue
        if verdict == 0:
            print(f"decisive: {target}: the port's {kind} are not hosted's ({len(b)} against {len(a)})")
        verdict = 1
        for n in sorted(a - b)[:10]:
            print(f"    hosted only: {n}")
        for n in sorted(b - a)[:10]:
            print(f"    port only: {n}")
    return verdict


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:
        traceback.print_exc()
        sys.exit(2)
