#!/usr/bin/env python3
"""What the port does with a command line it leaves to `iyi-hosted`, the compiler built on Crystal, beside it (command/hosted).

  selfhost_handover.py --port DIR --work DIR [--only NAME]...

DIR is an install: DIR/bin/iyi and DIR/share/iyi/src. A small program stands for iyi-hosted: it says how it was asked, reads
its input and ends as it is told to. Every check has a name; --only runs those.
"""
import argparse
import os
import shutil
import signal
import subprocess
import sys
import time

WINDOWS = os.name == "nt"
EXE = ".exe" if WINDOWS else ""
VERSION = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "src", "IYI_VERSION")).read().strip()
STAND_IN = r'''said = Program.env("STAND_IN") || "same"
if Program.args == ["version"]
  exit(3) if said == "broken"
  puts "iyi #{said == "older" ? "0.1.0" : "VERSION"} (built on Crystal 1.0.0)"
  exit(0)
end
puts "asked #{Program.args.inspect}"
puts "socket #{(Program.env("IYI_DAEMON_SOCKET") || Program.env("CRYSTAL_DAEMON_SOCKET")).inspect}" if said == "socket"
STDOUT.flush
if said == "waits"
  sleep(60000)
end
puts "read #{read_input.inspect}"
STDERR.puts "told"
exit(7)
'''
NO_DAEMON = "this install has no iyi-daemon, so there is no build daemon to start or to ask: `iyi build` compiles without one"
# A command line for each thing that is left to iyi-hosted, and what the sentence calls it.
LEFT = [
    ("migrate --out x src", "run `migrate`"),
    ("bind", "run `bind`"),
    ("tool bind -e App a.iyi", "run `tool bind`"),
    ("daemon", "run `daemon`"),
    ("run --sandbox a.iyi", "sandbox"),
    ("test --list-imports", "--list-imports"),
    ("build a.cr", "a.cr is no .iyi file"),
    ("check a.cr", "a.cr is no .iyi file"),
    ("vet a.cr", "a.cr is no .iyi file"),
    ("run --stdin-filename s.cr", "s.cr is no .iyi file"),
    ("build --crystal a.iyi", "--crystal"),
    ("build --emit asm a.iyi", "--emit asm"),
    ("build --ll a.iyi", "--ll"),
    ("build --iyi-keep App a.iyi", "--iyi-keep"),
    ("build -Dgc_none a.iyi", "-Dgc_none"),
    ("build --debug --release a.iyi", "--debug"),
    ("run -d -O 1 a.iyi", "--debug"),
    ("build --cross-compile --target aarch64-unknown-linux-gnu a.iyi", "aarch64-unknown-linux-gnu"),
]
if WINDOWS:
    LEFT.append(("build --debug a.iyi", "--debug"))
# What is said as a line is handed over: a user who asks for more than this compiler writes learns who wrote it.
NOTE = f"Note: iyi-hosted, the compiler built on Crystal, builds this one, for --debug {'for Windows' if WINDOWS else 'of an optimized program (-O, --release)'}.\n"
NOTED = ("build --debug --release a.iyi", "run -d -O 1 a.iyi", "build --debug a.iyi")


def still_there(path):
    """Why the program at *path* cannot be removed, a running one on Windows, or None."""
    try:
        os.remove(path)
        return None
    except PermissionError as held:
        return str(held)


class Checks:
    def __init__(self, options):
        self.options = options
        self.bad = 0
        self.ran = 0
        self.dir = os.path.join(os.path.abspath(options.work), "handover")
        shutil.rmtree(self.dir, ignore_errors=True)
        os.makedirs(os.path.join(self.dir, "p", "lib", "shard"))
        install = os.path.abspath(options.port)
        self.bin = os.path.join(self.dir, "inst", "bin")
        os.makedirs(self.bin)
        shutil.copy2(os.path.join(install, "bin", "iyi" + EXE), self.bin)
        self.iyi = os.path.join(self.bin, "iyi" + EXE)
        self.beside = os.path.join(self.bin, "iyi-hosted" + EXE)
        for name in ("IYI_DAEMON", "CRYSTAL_DAEMON", "IYI_DAEMON_SOCKET", "CRYSTAL_DAEMON_SOCKET"):
            os.environ.pop(name, None)
        self.env = dict(os.environ, IYI_PATH=os.path.join(install, "share", "iyi", "src"), IYI_CACHE_DIR=os.path.join(self.dir, "cache"))
        self.project = os.path.join(self.dir, "p")
        for name, text in {"a.iyi": "puts 1\n", "a.cr": "puts 1\n", "stand_in.iyi": STAND_IN.replace("VERSION", VERSION)}.items():
            with open(os.path.join(self.project, name), "w") as out:
                out.write(text)
        self.daemon(True)
        self.stand_in = os.path.join(self.dir, "stand_in" + EXE)
        subprocess.run([self.iyi, "build", "-o", self.stand_in, "stand_in.iyi"], cwd=self.project, env=self.env, check=True)

    def daemon(self, there):
        """Puts a server of the build daemon beside the port, or takes it away."""
        path = os.path.join(self.bin, "iyi-daemon")
        if there:
            open(path, "w").close()
        elif os.path.exists(path):
            os.remove(path)

    def iyi_with(self, argv, said="same", stdin=b"", env={}):
        ran = subprocess.run([self.iyi] + argv, cwd=self.project, env=dict(self.env, STAND_IN=said, **env), input=stdin, capture_output=True, timeout=120)
        return ran.returncode, ran.stdout.decode().replace("\r\n", "\n"), ran.stderr.decode().replace("\r\n", "\n")

    def place(self, source):
        if os.path.isdir(self.beside):
            os.rmdir(self.beside)
        elif os.path.exists(self.beside):
            os.remove(self.beside)
        if source:
            shutil.copy2(source, self.beside)

    def check(self, name, holds, seen=""):
        if self.options.only and name not in self.options.only:
            return
        self.ran += 1
        if not holds:
            self.bad += 1
            print(f"  FAILED: {name}: {seen}")

    def refused(self, name, because, said="same", argv=("migrate", "--out", "x", "src")):
        status, out, err = self.iyi_with(list(argv), said)
        holds = status == 1 and out == "" and err.startswith("Error: this compiler does not ") and err.count("\n") == 1
        self.check(name, holds and because in err and f"iyi {VERSION}" in err and self.bin in err, (status, out, err))


def main():
    parser = argparse.ArgumentParser(usage=__doc__)
    parser.add_argument("--port", required=True)
    parser.add_argument("--work", required=True)
    parser.add_argument("--only", action="append", default=[])
    checks = Checks(parser.parse_args())

    checks.place(None)
    for line, what in LEFT:
        checks.refused(f"none: {line}", what, argv=line.split(" "))
    os.mkdir(checks.beside)
    checks.refused("a directory of that name", "has none")

    checks.place(checks.stand_in)
    for line, _ in LEFT:
        asked = line.split(" ")
        shown = "[" + ", ".join(f'"{word}"' for word in asked) + "]"
        seen = checks.iyi_with(asked, stdin=b"in put")
        note = NOTE if line in NOTED else ""
        checks.check(f"handed: {line}", seen == (7, f'asked {shown}\nread "in put"\n', note + "told\n"), seen)
    seen = checks.iyi_with(["run", "a.iyi"], env=dict(IYI_OPTS="--debug --release"))
    checks.check("handed: --debug of IYI_OPTS", seen == (7, 'asked ["run", "a.iyi"]\nread ""\n', NOTE + "told\n"), seen)
    seen = checks.iyi_with(["build", "-f", "json", "--debug", "--release", "a.iyi"])
    checks.check("an answer in JSON has no note", seen[0] == 7 and seen[2] == "told\n", seen)
    for line in ("run --debug --no-debug a.iyi", "build --debug --no-codegen a.iyi") + (() if WINDOWS else ("build --debug a.iyi", "run -d a.iyi")):
        seen = checks.iyi_with(line.split(" "))
        checks.check(f"stays: {line}", seen[0] == 0 and seen[2] == "", seen)
    asked = ["build", "--crystal", "a.iyi"]
    sockets = dict(IYI_DAEMON_SOCKET=os.path.join(checks.dir, "old.sock"), CRYSTAL_DAEMON_SOCKET=os.path.join(checks.dir, "old.sock"))
    seen = checks.iyi_with(asked, said="socket", env=sockets)
    checks.check("a daemon's socket is handed on with a daemon here", f'socket "{sockets["IYI_DAEMON_SOCKET"]}"' in seen[1].replace("\\\\", "\\"), seen)
    checks.daemon(False)
    seen = checks.iyi_with(asked, said="socket", env=sockets)
    checks.check("and is kept back without one", "socket nil\n" in seen[1], seen)
    seen = checks.iyi_with(["run", "a.iyi"], env=sockets)
    checks.check("a daemon's socket breaks no build", seen == (0, "1\n", ""), seen)
    for line in ("daemon", "daemon start", "daemon build --socket s a.iyi", "daemon nonesuch"):
        seen = checks.iyi_with(line.split(" "))
        checks.check(f"no daemon: {line}", seen[:2] == (1, "") and seen[2] == f"Error: {NO_DAEMON}\n", seen)
    for line in ("daemon --help", "daemon build --help", "help daemon"):
        seen = checks.iyi_with(line.split(" "))
        checks.check(f"no daemon: {line}", seen == (0, f"iyi daemon: {NO_DAEMON}\n", ""), seen)
    checks.check("no daemon: help does not name one", "daemon" not in checks.iyi_with(["help"])[1], "it does")
    checks.daemon(True)
    if WINDOWS:
        # Microsoft's linker does not write over a program database it did not make: one that is there is gone before
        # iyi-hosted starts it, and no matter to the port, which has it link in a directory of its own.
        database = os.path.join(checks.project, "b.pdb")
        for line, wanted in (("build --debug -o b.exe a.iyi", None), ("build --link-flags /DEBUG -o b.exe a.iyi", b"Microsoft C/C++ MSF 7.00")):
            with open(database, "w") as out:
                out.write("the port's")
            seen = checks.iyi_with(line.split(" "))
            left = open(database, "rb").read(24) if os.path.exists(database) else None
            checks.check(f"a program database of another linker: {line}", left == wanted and seen[0] == (0 if wanted else 7), (left, seen))
    typed = ["run", "--sandbox", "a.iyi", "--", "a b", "", 'q"uote', "it's", "tail\\", "\u00e9", "*.iyi"]
    seen = checks.iyi_with(typed)
    said = 'asked ["run", "--sandbox", "a.iyi", "--", "a b", "", "q\\"uote", "it\'s", "tail\\\\", "\u00e9", "*.iyi"]\nread ""\n'
    checks.check("the arguments arrive as they were typed", seen[:2] == (7, said), (seen, said))
    seen = checks.iyi_with(["run", "a.iyi"])
    checks.check("what the port does stays with it", seen == (0, "1\n", ""), seen)
    seen = checks.iyi_with(["migrate", "--help"])
    checks.check("help is the port's", seen[0] == 0 and "Usage: iyi migrate" in seen[1], seen)

    checks.refused("another version", "is iyi 0.1.0", said="older")
    checks.refused("one that fails", "is not that compiler", said="broken")
    with open(checks.stand_in + ".txt", "w") as out:
        out.write("no program\n")
    checks.place(checks.stand_in + ".txt")
    checks.refused("a file that is no program", "does not start")
    checks.place(checks.iyi)
    checks.refused("the port under that name", 'says "This is not the compiler built on Crystal."')

    checks.place(checks.stand_in)
    group = {"creationflags": subprocess.CREATE_NEW_PROCESS_GROUP} if WINDOWS else {}
    child = subprocess.Popen([checks.iyi, "migrate", "--out", "x", "src"], cwd=checks.project, env=dict(checks.env, STAND_IN="waits"), stdout=subprocess.PIPE, **group)
    child.stdout.readline()
    if WINDOWS:
        # What Ctrl+C and Ctrl+Break are there: an event every process of the console gets. Both end by it.
        child.send_signal(signal.CTRL_BREAK_EVENT)
        status = child.wait(30)
        time.sleep(1)
        left = still_there(checks.beside)
        checks.check("a break ends both", status == 0xC000013A and left is None, (status, left))
    else:
        child.send_signal(signal.SIGTERM)
        checks.check("a signal ends it, and is the status", child.wait(30) == -signal.SIGTERM, child.returncode)
    print(f"  {checks.ran - checks.bad} of {checks.ran} hand-over checks hold")
    unknown = checks.options.only and checks.ran != len(checks.options.only)
    if unknown:
        print("  FAILED: a check of --only is not there")
    return 1 if checks.bad or unknown else 0


if __name__ == "__main__":
    sys.exit(main())
