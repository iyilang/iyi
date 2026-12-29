#!/usr/bin/env python3
"""Random functions through a native_cg built with -Dcheck_allocation (src/compiler/native/alloc_check.iyi), for both processors.

    native_alloc_check.py WORK OPT CG FIRST LAST [--jobs N] [--ir FILE ...]

The functions are native_code_flow.py's, once as written and once through iyi-opt's release passes, and the files of --ir as
they are. Prints each operand the check found in no register that holds its value, and exits 1 for one; 2 when a tool failed.
"""

import argparse
import concurrent.futures
import os
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import native_code_flow as flow

BATCH = 250


def check(cg, source, output):
    done = subprocess.run([cg, "obj", source, output], capture_output=True, text=True, errors="replace", timeout=600)
    Path(output).unlink(missing_ok=True)
    found = [line for line in done.stderr.splitlines() if line.startswith("register check:")]
    if found:
        return 1, found
    return (0, []) if done.returncode == 0 else (2, [f"{source}: exit {done.returncode}: {(done.stderr or done.stdout).strip()[:300]}"])


def batch(options, target, first):
    last = min(first + BATCH, options.last)
    written = options.work / f"{target}-{first}.ir"
    optimized = options.work / f"{target}-{first}.opt.ir"
    written.write_text(flow.for_target(flow.module(first, last), target))
    done = subprocess.run([options.opt, "run", "release", written], capture_output=True, text=True, errors="replace", timeout=600)
    if done.returncode != 0:
        return [(2, [f"{written}: iyi-opt: {done.stderr.strip()[:300]}"])]
    optimized.write_text(done.stdout)
    answers = [check(options.cg, path, f"{path}.o") for path in (written, optimized)]
    if not any(code for code, _ in answers):
        written.unlink()
        optimized.unlink()
    return answers


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("work", type=Path)
    parser.add_argument("opt")
    parser.add_argument("cg")
    parser.add_argument("first", type=int)
    parser.add_argument("last", type=int)
    parser.add_argument("--jobs", type=int, default=2)
    parser.add_argument("--ir", nargs="*", default=[])
    options = parser.parse_args()
    options.work.mkdir(parents=True, exist_ok=True)
    worst = 0
    with concurrent.futures.ThreadPoolExecutor(options.jobs) as pool:
        waiting = [pool.submit(batch, options, target, first) for target in ("linux", "darwin", "win64") for first in range(options.first, options.last, BATCH)]
        waiting += [pool.submit(lambda path=path, k=k: [check(options.cg, path, options.work / f"given-{k}.o")]) for k, path in enumerate(options.ir)]
        for one in waiting:
            for code, lines in one.result():
                worst = 1 if code == 1 else max(worst, code) if worst != 1 else 1
                for line in lines[:3]:
                    print(line[:400])
    if worst == 0:
        print(f"{options.last - options.first} random functions, as written and optimized, for three targets, and {len(options.ir)} files: every operand is read from a register that holds its value")
    sys.exit(worst)


if __name__ == "__main__":
    main()
