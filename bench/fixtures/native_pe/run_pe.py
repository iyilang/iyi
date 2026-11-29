#!/usr/bin/env python3
"""Start one Windows executable under a time bound, for the native PE gate.

    python3 run_pe.py IMAGE PREFIX SECONDS [TAILS.txt]

Without TAILS the image is started once with no arguments, standard input
closed, in the private directory PREFIX.work; PREFIX.out and PREFIX.err take
what it wrote and PREFIX.status its exit status, or `timeout` when it was
killed at the bound.

With TAILS it is started once per line of that file, the line appended to the
image's quoted path as the rest of the command line, byte for byte:
CreateProcess takes one string, and the quotes and backslashes in it are the
point. A line that holds `{image}` is the whole command line instead, with
the image's path put there, so a line can state what touches the name.
PREFIX.out then holds, per line, the line, the status and both streams.
"""
import os
import subprocess
import sys


def run(image, tail, directory, seconds):
    if tail is None:
        command = [image]
    elif "{image}" in tail:
        command = tail.replace("{image}", image)
    else:
        command = f'"{image}" {tail}'
    proc = subprocess.Popen(command, executable=image, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, cwd=directory)
    try:
        out, err = proc.communicate(timeout=seconds)
        return str(proc.returncode), out, err
    except subprocess.TimeoutExpired:
        proc.kill()
        out, err = proc.communicate()
        return "timeout", out, err


def main():
    if len(sys.argv) not in (4, 5):
        print(__doc__, file=sys.stderr)
        return 2
    image, prefix, seconds = os.path.abspath(sys.argv[1]), sys.argv[2], float(sys.argv[3])
    directory = prefix + ".work"
    os.makedirs(directory, exist_ok=True)
    if len(sys.argv) == 4:
        status, out, err = run(image, None, directory, seconds)
    else:
        status, out, err = "0", b"", b""
        for number, tail in enumerate(open(sys.argv[4], encoding="utf-8").read().splitlines()):
            one, one_out, one_err = run(image, tail, directory, seconds)
            if one == "timeout":
                status = "timeout"
            out += f"== command line {number}: {tail}\nstatus {one}\n".encode() + one_out + b"-- stderr\n" + one_err
            err += one_err
    with open(prefix + ".out", "wb") as f:
        f.write(out)
    with open(prefix + ".err", "wb") as f:
        f.write(err)
    with open(prefix + ".status", "w", encoding="ascii", newline="\n") as f:
        f.write(status + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
