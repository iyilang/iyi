#!/usr/bin/env python3
"""Runs every command line of selfhost_tools_cases.py under the hosted compiler and under the port, each in a fresh copy of
one fixture tree, and compares what a person or a script can see: the exit status, both streams and the files left behind.

  selfhost_tools_compare.py --hosted DIR --port DIR --work DIR [--floor FILE] [--only NAME]... [-j N] [-v] [-o TSV]

DIR is an install: DIR/bin/iyi and DIR/share/iyi/src. The floor names each case that is not the same, `removed` (the port says
that 0.23.0 removed what the line asks for; bench/lib/selfhost_removed.py holds each sentence) or `differs`, `@windows` or
`@darwin` behind it where one system alone has it so (`same@windows`: every other); every case that is not there is the same.
A case below its line fails, and so does one above it: the line is taken out in the commit that raises it. `@windows-admin` is
Windows with an administrator's rights, as on CI's runner, where no file is kept from who runs this: its lines stand behind
those of `@windows`. --only runs the cases of those names and takes no floor: each must be the same.
"""
import argparse
import ctypes
import difflib
import importlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "lib"))
import selfhost_gone  # noqa: E402
import selfhost_tools_cases  # noqa: E402

CASES, TREE = selfhost_tools_cases.CASES, selfhost_tools_cases.TREE

WINDOWS = os.name == "nt"
EXE = ".exe" if WINDOWS else ""
HOST = "windows" if WINDOWS else sys.platform
HOSTS = (HOST, "windows-admin") if WINDOWS and ctypes.windll.shell32.IsUserAnAdmin() else (HOST,)
# What `iyi foo` runs when there is an `iyi-foo` on PATH: a program, which Windows wants.
EXTENSION = 'puts "ext #{Program.args.join(" ")}"\nputs (Program.env("IYI_EXEC_PATH") || "").split("inst").last[1, 9]\nexit(4)\n'
RANK = {"removed": 0, "differs": 1, "same": 2}
SHELL = next((path for path in ("C:/Program Files/Git/bin/bash.exe", "/bin/sh") if os.path.exists(path)), "sh")


def name(case):
    if case.get("name"):
        return case["name"]
    lines = [" ".join(arg if arg else "''" for arg in argv) for argv in case.get("runs") or [case["argv"]]]
    text = " ; ".join(lines)
    if "cwd" in case:
        text += f" [cwd {case['cwd']}]"
    if case.get("env"):
        text += " [" + " ".join(f"{key}={value}" for key, value in case["env"].items()) + "]"
    return text


def content(text):
    """A file of the tree: its text or bytes, or the one that is no UTF-8."""
    return b'puts "\xe9"\n' if text == "LATIN1" else text if isinstance(text, bytes) else text.encode()


def long(path):
    """*path* as Windows opens one of more than 260 characters."""
    return "\\\\?\\" + os.path.normpath(path) if WINDOWS else path


def write_tree(root, tree):
    for path, text in tree.items():
        full = long(os.path.join(root, path))
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "wb") as out:
            out.write(content(text))


def remove(path):
    """Removes a tree, what a case made read-only in it too."""
    def again(call, name, _):
        try:
            os.chmod(os.path.dirname(name), 0o700)
            os.chmod(name, 0o700)
            call(name)
        except OSError:
            pass
    shutil.rmtree(long(path), onerror=again)


def left_behind(root, tree):
    """The files a run made or changed. A program is named and not read: the two compilers' differ."""
    found = []
    root = long(root)
    for folder, folders, files in os.walk(root):
        folders[:] = sorted(entry for entry in folders if entry not in ("cache", "cc", "mirror"))
        # A cache of another name: that it is there, and not what each compiler keeps in it.
        for entry in [one for one in folders if one in (".iyi", "my cache", "xdg ş")]:
            folders.remove(entry)
            found.append(f"{os.path.relpath(os.path.join(folder, entry), root)} <cache>")
        for entry in sorted(files):
            full = os.path.join(folder, entry)
            shown = os.path.relpath(full, root)
            data = open(full, "rb").read() if os.path.isfile(full) else b"?"
            if WINDOWS:
                shown = shown.replace("\\", "/")
            if shown in tree and content(tree[shown]) == data:
                continue
            if shown.endswith((".pdb", ".pdb.old", ".dwarf")):
                said = "<debug information>"
            elif data[:4] == b"\x7fELF" or data[:4] == b"\xcf\xfa\xed\xfe" and not shown.endswith(".o") or data[:2] == b"MZ":
                said = "<program>"
            elif shown.endswith((".o", ".obj", ".bc", ".ll", ".s")):
                said = "<object>"
            else:
                said = data.decode("utf8", "replace")
            found.append(f"{shown} {said}")
    return "\n".join(found)


def run_case(index, who, inst, case, options):
    # A name of its own: Windows keeps a directory an earlier run's program was started in a while longer.
    os.makedirs(os.path.join(options.work, "w"), exist_ok=True)
    base = tempfile.mkdtemp(prefix=f"{index}{who}-", dir=os.path.join(options.work, "w"))
    root = os.path.join(base, case.get("root", "p"))
    tree = dict(TREE, **case.get("tree", {}))
    tmp = os.path.join(base, "tmp")
    cache = os.path.join(options.work, "cache" + who)
    os.makedirs(long(root))
    os.makedirs(tmp)
    write_tree(root, tree)
    env = {key: value for key, value in os.environ.items() if not key.startswith(("IYI_", "CRYSTAL_")) and key != "NO_COLOR"}
    # PWD stays the caller's: a program that changes directory for a child and leaves it is a caller iyi has.
    env.update(TMPDIR=tmp, IYI_CACHE_DIR=cache, HOME=os.path.join(options.work, "home"), LC_ALL="C.UTF-8")
    # Git's own words on line endings are the machine's.
    env.update(GIT_CONFIG_NOSYSTEM="1")
    env.update(TMP=tmp, TEMP=tmp, USERPROFILE=env["HOME"])
    # Hosted links with what a developer's prompt puts on PATH.
    tools = [os.environ["PATH"]] if WINDOWS else ["/usr/local/bin", "/usr/bin", "/bin"]
    env["PATH"] = os.pathsep.join([os.path.join(inst, "bin"), os.path.join(options.work, "ext")] + tools)
    for key, value in dict(case.get("env", {}), **case.get("hosted_env", {}) if who == "H" else {}).items():
        if value is None:
            env.pop(key, None)
        else:
            env[key] = value.replace("@ROOT@", root).replace("@INST@", inst).replace("@BASE@", base)

    # A plain `iyi test` in the port answers a test from its receipt, and so does a `--cached` one after it. What passed,
    # failed and was said still has to be hosted's; which of it a receipt answered is bench/lib/selfhost_receipts.py's to
    # check. A case whose every `test` asks for receipts is compared with all of it.
    tests = [run for run in (" ".join(argv) for argv in case.get("runs") or [case["argv"]]) if re.search(r"\btest\b", run)]
    all_cached = bool(tests) and all(re.search(r"--(cached|fresh|explain|shard)\b", run) for run in tests)

    def plain(text):
        text = text.replace("\r\n", "\n")
        if not all_cached:
            text = re.sub(r" \(\d+ from receipts\)", "", text)
            text = re.sub(r',\\?"cached\\?":(?:true|false|\d+)(?:,\\?"reason\\?":\\?".*?\\?"(?=[,}]))?', "", text)
        for path, shown in ((base, "<W>"), (inst, "<INST>"), (cache, "<CACHE>")):
            # As Windows, a JSON string and a shell write it.
            for spelled in dict.fromkeys((os.path.realpath(path), path, path.replace("\\", "\\\\\\\\"), path.replace("\\", "\\\\"), path.replace("\\", "/"))):
                text = text.replace(spelled, shown)
        if WINDOWS:
            # The same on a share, by a drive in the other case, as Git's shell writes it and by its short name.
            for spelled in (base[2:], base[2:].replace("\\", "/")):
                text = text.replace(spelled, "<W>")
            text = re.sub(r"([\\/]+)w([\\/]+)\d+[HP]-[\w~]+", r"\1w\2<W>", text)
        text = re.sub(r"\binst[A-Z]\b", "inst", text)
        if sys.platform == "darwin":
            # A trace as the system prints it: the names, not where each compiler put the code.
            text = re.sub(r"(?m)^(\d+) +(\S+) +0x[0-9a-f]{16} (.*) \+ \d+$", r"\1 \2 \3", text)
        # The other toolchain's library, a directory the port has no program for.
        text = re.sub(re.escape("<INST>/bin/../share/iyi/crystal").replace("/", r"[/\\]") + "(:|;|, )", "", text)
        text = re.sub(r"iyi-(run|test|check|doctor)-[\w.-]+", r"iyi-\1-X", text)
        # A program `iyi run` keeps for the next run; macOS tells a trace's lines by the program's name.
        text = re.sub(r"\bran-[0-9a-f]{16}-[^\s/\\]+", "iyi-run-X", text)
        text = re.sub(r"\d+(\.\d+)?(ms|s)\b", "Ns", text)
        text = re.sub(r"\d\d:\d\d:\d\d\.\d+", "TIME", text)
        text = re.sub(r'(\\?"seconds\\?"):[\d.]+', r"\1:N", text)
        text = re.sub(r"after \d+ ms", "after N ms", text)
        text = re.sub(r"chaos seeds \d+ to \d+", "chaos seeds N to N", text)
        # Apple's linker, of a hosted compiler built for another version of macOS.
        text = re.sub(r"ld: warning: object file .* was built for newer .*\n", "", text)
        # The linker hosted finds on this machine and asks the C compiler driver for.
        text = re.sub(r" -fuse-ld=\w+", "", text)
        if who == "H" and "\nUsage: iyi" in "\n" + text:
            text = selfhost_gone.without(text)
        if who == "H":
            text = selfhost_gone.said(text)
        # What it was built on, the commit and the date are the build's own.
        text = re.sub(r"(?m)^(iyi \d+\.\d+\.\d+[\w.-]*) \(.*\)$", r"\1", text)
        # The default triple's vendor is the LLVM build's.
        text = text.replace("x86_64-pc-linux-gnu", "x86_64-unknown-linux-gnu")
        return text.replace("\n\nThe compiler was not built in release mode.", "")

    parts = []
    for argv in case.get("runs") or [case["argv"]]:
        argv = [arg.replace("@ROOT@", root) for arg in argv]
        command = [os.path.join(inst, "bin", "iyi" + EXE)] + argv
        if argv and argv[0] == "$":
            command = [SHELL, "-c", argv[1]]
        elif argv and argv[0] == "cmd":
            command = 'cmd /d /s /c "' + argv[1] + '"'
        elif argv and argv[0] == "powershell":
            script = os.path.join(base, "script.ps1")
            with open(script, "w", encoding="utf-8-sig") as out:
                out.write(argv[1])
            command = ["powershell", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", script]
        elif argv and argv[0] == "python":
            command = [sys.executable, "-c", argv[1]]
        elif argv and argv[0] == "program":
            command = [sys.executable if arg == "@PYTHON@" else arg for arg in argv[1:]]
        try:
            ran = subprocess.run(command, cwd=os.path.normpath(os.path.join(root, case.get("cwd", "."))), env=env, input=case.get("stdin", "").encode(),
                                 capture_output=True, timeout=600)
            status, out, err = ran.returncode, ran.stdout, ran.stderr
        except subprocess.TimeoutExpired as late:
            status, out, err = "timeout", late.stdout or b"", late.stderr or b""
        out, err = (plain(stream.decode("utf8", "replace")) for stream in (out, err))
        parts.append(f"--- status {status}\n--- stdout\n{out}\n--- stderr\n{err}\n")
    parts.append("--- files\n" + plain(left_behind(root, tree)))
    parts.append("\n--- tmp\n" + "\n".join(sorted(os.listdir(tmp))))
    remove(base)
    return "".join(parts)


def verdict(hosted, port):
    if hosted == port:
        return "same"
    if re.search(r"removed (?:on Windows )?in 0\.23\.0|is no \.iyi file, and iyi builds no other since 0\.23\.0", port):
        return "removed"
    return "differs"


def main():
    parser = argparse.ArgumentParser(usage=__doc__)
    parser.add_argument("--hosted", required=True)
    parser.add_argument("--port", required=True)
    parser.add_argument("--work", required=True)
    parser.add_argument("--floor")
    parser.add_argument("--only", action="append", default=[])
    parser.add_argument("--match", nargs="+", default=[], help="the cases whose name holds this text, for work by hand")
    parser.add_argument("-j", type=int, default=2)
    parser.add_argument("-n", type=int, default=20, help="lines of a difference to show")
    parser.add_argument("-v", action="store_true")
    parser.add_argument("-o")
    parser.add_argument("--table", help="another module of cases, and of files when it has its own")
    options = parser.parse_args()
    if options.table:
        table = importlib.import_module(options.table)
        CASES[:] = table.CASES
        if table.TREE is not TREE:
            TREE.clear()
            TREE.update(table.TREE)
    # A Windows console's code page has no place for what a program printed.
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    options.work = os.path.abspath(options.work)
    if WINDOWS and len(options.work) > 56:
        sys.exit(f"  FAILED: hosted opens no name of 260 characters, and below {options.work} a receipt's has more: name a temporary directory (TMPDIR) that is {len(options.work) - 56} characters shorter")
    hosted, port = os.path.abspath(options.hosted), os.path.abspath(options.port)

    names = [name(case) for case in CASES]
    twice = sorted({one for one in names if names.count(one) > 1})
    if twice:
        sys.exit(f"  FAILED: two cases are named {twice[0]!r}")
    unknown = [one for one in options.only if one not in names]
    if unknown:
        sys.exit(f"  FAILED: no case is named {unknown[0]!r}")
    # What an earlier run of the same cases cached, a receipt of a test that passed among it, is not this one's.
    for who in "HP":
        shutil.rmtree(os.path.join(options.work, "cache" + who), ignore_errors=True)
    os.makedirs(os.path.join(options.work, "ext"), exist_ok=True)
    os.makedirs(os.path.join(options.work, "home"), exist_ok=True)
    extension = os.path.join(options.work, "ext", "iyi-ext")
    with open(extension + ".iyi", "w") as out:
        out.write(EXTENSION)
    subprocess.run([os.path.join(port, "bin", "iyi" + EXE), "build", "-o", extension + EXE, extension + ".iyi"], check=True, stdout=subprocess.DEVNULL)

    floor = {}
    if options.floor:
        for number, line in enumerate(open(options.floor, encoding="utf-8"), 1):
            if line.startswith("#") or not line.strip():
                continue
            held, _, case = line.rstrip("\n").partition("\t")
            held, _, host = held.partition("@")
            if host and host not in HOSTS:
                continue
            if held not in ("removed", "differs") + (("same",) if host else ()) or case not in names:
                sys.exit(f"  FAILED: {options.floor}:{number}: `removed` or `differs`, a tab and the name of a case: {line.rstrip()!r}")
            floor[case] = held

    chosen = [(index, case) for index, case in enumerate(CASES)
              if (not options.only or names[index] in options.only)
              and (not options.match or any(text in names[index] for text in options.match))]

    def both(item):
        index, case = item
        return index, run_case(index, "H", hosted, case, options), run_case(index, "P", port, case, options)

    counts = {"same": 0, "differs": 0, "removed": 0}
    rows, bad = [], 0
    with ThreadPoolExecutor(options.j) as pool:
        for index, one, other in pool.map(both, chosen):
            found = verdict(one, other)
            counts[found] += 1
            rows.append(f"{found}\t{CASES[index]['group']}\t{names[index]}")
            held = floor.get(names[index], "same")
            below = RANK[found] < RANK[held]
            above = options.floor and RANK[found] > RANK[held]
            if below:
                print(f"  {'DIFFERS' if options.only else 'BELOW FLOOR'}: iyi {names[index]}: {held} -> {found}")
            elif above:
                print(f"  ABOVE FLOOR: iyi {names[index]}: {held} -> {found}; raise it in {options.floor}")
            if below or above:
                bad += 1
            if below or (options.v and found != "same"):
                if not below:
                    print(f"  {found.upper()}: iyi {names[index]}")
                diff = list(difflib.unified_diff(one.splitlines(), other.splitlines(), "hosted", "port", lineterm="", n=0))
                for line in diff[2:2 + options.n]:
                    print("      " + line[:240])
            sys.stdout.flush()
    print(f"  {counts['same']} same, {counts['differs']} differ, {counts['removed']} removed in 0.23.0, of {len(chosen)}")
    shutil.rmtree(os.path.join(options.work, "w"), ignore_errors=True)
    if options.o:
        with open(options.o, "w", encoding="utf-8") as out:
            out.write("\n".join(rows) + "\n")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
