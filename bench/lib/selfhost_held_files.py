#!/usr/bin/env python3
"""What a build does when a program it writes over runs, or a file of its is held for a while, as a virus scanner or a debugger
holds one.

    selfhost_held_files.py --port DIR --work DIR [--only NAME]...

DIR is an install: DIR/bin/iyi and DIR/share/iyi/src. A running program goes on beside the new one, a holder that lets go is
waited for, one that does not is named, and then the program that was there is there still with its own debug information.
Nothing of the build is left. The cases a system has no such files for are passed over there: Windows alone refuses to write
over one. Exits 1 when a case fails."""
import argparse
import contextlib
import glob
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time

WINDOWS = os.name == "nt"
EXE = ".exe" if WINDOWS else ""
CASES = {}
SERVE = 'puts "{}"\nSTDOUT.flush\nread_input\n'


def case(name, windows=False):
    def keep(body):
        if WINDOWS or not windows:
            CASES[name] = body
        return body
    return keep


class Failed(Exception):
    pass


def hold(want, said):
    if not want:
        raise Failed(said)


class Project:
    def __init__(self, port, base):
        self.port, self.root = port, tempfile.mkdtemp(prefix="held-", dir=base)
        self.cache = os.path.join(self.root, "cache")
        self.dir = os.path.join(self.root, "p")
        os.makedirs(self.dir)
        os.makedirs(os.path.join(self.root, "tmp"))
        self.started = []

    def path(self, name):
        return os.path.join(self.dir, name)

    def write(self, name, text):
        with open(self.path(name), "w", encoding="utf-8", newline="\n") as out:
            out.write(text)

    def start(self, *argv, cache=None, extra={}, **kw):
        tmp = os.path.join(self.root, "tmp")
        env = dict({key: value for key, value in os.environ.items() if not key.startswith("IYI_")}, IYI_CACHE_DIR=cache or self.cache, TMPDIR=tmp, TMP=tmp, TEMP=tmp, **extra)
        return subprocess.Popen([os.path.join(self.port, "bin", "iyi" + EXE), *argv], cwd=self.dir, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **kw)

    def iyi(self, *argv, status=0, extra={}):
        said = self.start(*argv, extra=extra)
        out = said.communicate(timeout=300)[0].decode("utf-8", "replace")
        hold(said.returncode == status, f"iyi {' '.join(argv)} ended {said.returncode}, not {status}: {out}")
        return out

    def serve(self, word):
        """Builds a program that says *word* and waits for its input, and starts it."""
        self.write("serve.iyi", SERVE.format(word))
        self.iyi("build", "-o", "serve" + EXE, "serve.iyi")
        one = subprocess.Popen([self.path("serve" + EXE)], cwd=self.dir, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        hold(one.stdout.readline().strip() == word.encode(), f"the program built says {word}")
        self.started.append(one)
        return one

    def says(self, program="serve"):
        return subprocess.run([self.path(program + EXE)], stdin=subprocess.DEVNULL, capture_output=True, timeout=60).stdout.decode().strip()

    def names(self):
        return sorted(name for name in os.listdir(self.dir) if not name.endswith((".iyi", ".pdb", ".dwarf")))

    def close(self):
        for one in self.started:
            one.kill()
            one.wait()
        for _ in range(50):
            shutil.rmtree(self.root, ignore_errors=True)
            if not os.path.exists(self.root):
                break
            time.sleep(0.1)


@contextlib.contextmanager
def held(path, seconds=None):
    """*path* open to readers alone, as `CryptSvc` opens a program that has just run; for *seconds*, or to the end of the block."""
    import ctypes
    from ctypes import wintypes
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel.CreateFileW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD, ctypes.c_void_p, wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE]
    kernel.CreateFileW.restype = wintypes.HANDLE
    kernel.CloseHandle.argtypes = [wintypes.HANDLE]
    handle = kernel.CreateFileW(path, 0x80000000, 1, None, 3, 0x80, None)
    hold(handle != wintypes.HANDLE(-1).value, f"{path} could not be held")
    if seconds:
        threading.Timer(seconds, kernel.CloseHandle, [handle]).start()
        yield
    else:
        try:
            yield
        finally:
            kernel.CloseHandle(handle)


def read(path):
    with open(path, "rb") as source:
        return source.read()


@case("a build over a program that runs")
def _(p):
    one = p.serve("one")
    two = p.serve("two")
    hold(one.poll() is None, "the first program ended")
    three = p.serve("three")
    hold(two.poll() is None and one.poll() is None, "an earlier program ended")
    aside = [name for name in p.names() if ".old" in name]
    hold(len(aside) == (2 if WINDOWS else 0), f"moved aside: {aside}")
    for program in (one, two, three):
        program.communicate(b"")
    p.serve("four").communicate(b"")
    p.serve("five")
    p.serve("six")
    # What ended has gone, and the one that runs is under the first name.
    hold(p.names() == ["serve" + EXE] + (["serve.exe.old"] if WINDOWS else []), f"left: {p.names()}")


@case("yesterday's .old", windows=True)
def _(p):
    p.write("serve.exe.old", "yesterday's")
    p.serve("one")
    hold(open(p.path("serve.exe.old")).read() == "yesterday's", "a build over nothing took a file it did not make")
    p.serve("two")
    hold(p.names() == ["serve.exe", "serve.exe.old"], f"left: {p.names()}")
    hold(read(p.path("serve.exe.old"))[:2] == b"MZ", "the one that runs is not serve.exe.old")


@case("a read-only program")
def _(p):
    p.serve("one").communicate(b"")
    os.chmod(p.path("serve" + EXE), 0o555)
    p.write("serve.iyi", SERVE.format("two"))
    p.iyi("build", "-o", "serve" + EXE, "serve.iyi")
    hold(p.says() == "two", "the program is the old one")
    for name in p.names():
        os.chmod(p.path(name), 0o755)


@case("a program held for a moment", windows=True)
def _(p):
    p.serve("one").communicate(b"")
    p.write("serve.iyi", SERVE.format("two"))
    with held(p.path("serve.exe"), 1.6):
        p.iyi("build", "serve.iyi")
    hold(p.says() == "two" and p.names() == ["serve.exe"], f"left: {p.names()}")


for what in ("serve.exe", "serve.pdb"):
    @case(f"{what} held for good", windows=True)
    def _(p, what=what):
        p.serve("one").communicate(b"")
        before = [read(p.path(name)) for name in ("serve.exe", "serve.pdb")]
        p.write("serve.iyi", SERVE.format("two"))
        with held(p.path(what)):
            said = p.iyi("build", "serve.iyi", status=1)
            hold(f"{what} is in use and cannot be replaced or moved aside" in said and "panic" not in said, said)
        hold([read(p.path(name)) for name in ("serve.exe", "serve.pdb")] == before, "the program or its database is another")
        hold(p.names() == ["serve.exe"] and len(os.listdir(p.dir)) == 3, f"left: {os.listdir(p.dir)}")
        p.iyi("build", "serve.iyi")
        hold(p.says() == "two", "the build after it did not replace the program")


@case("a program that ran is held", windows=True)
def _(p):
    # A run's own program, where none is kept for the next run, and a test's: held the moment it is there, past its end.
    p.write("hi.iyi", 'puts "hi"\n')
    p.write("hi_test.iyi", 'puts "ok"\n')
    met, over = [], threading.Event()

    def scan():
        while not over.is_set():
            for path in glob.glob(os.path.join(p.cache, "iyi-run-*.exe")) + glob.glob(os.path.join(p.root, "tmp", "iyi-test_*.exe")):
                if path not in met:
                    with contextlib.suppress(Failed), held(path, 1.0):
                        met.append(path)
            time.sleep(0.005)
    scanner = threading.Thread(target=scan)
    scanner.start()
    try:
        hold(p.iyi("run", "hi.iyi", extra={"IYI_DISABLE_BUILD_RECORD": "1"}).strip() == "hi", "the run says more than its program")
        said = p.iyi("test", "hi_test.iyi")
        hold("1 passed, 0 failed" in said and "panic" not in said, said)
    finally:
        over.set()
        scanner.join()
    hold(len(met) >= 2, f"nothing was held: {met}")
    left = glob.glob(os.path.join(p.cache, "iyi-run-*")) + os.listdir(os.path.join(p.root, "tmp"))
    hold(not left, f"left: {left}")


@case("the program a run keeps is held", windows=True)
def _(p):
    p.write("hi.iyi", 'puts "one"\n')
    hold(p.iyi("run", "hi.iyi").strip() == "one", "the run says more than its program")
    kept = glob.glob(os.path.join(p.cache, "ran-*.exe"))
    hold(len(kept) == 1, f"one program is kept, not {kept}")
    with held(kept[0]):
        hold(p.iyi("run", "hi.iyi").strip() == "one", "the kept program is not started while it is held")
        p.write("hi.iyi", 'puts "two"\n')
        hold(p.iyi("run", "hi.iyi").strip() == "two", "the new source is not run while the old program is held")
    hold(p.iyi("run", "hi.iyi").strip() == "two", "the old program is run once it is let go")


@case("what a run that was killed left")
def _(p):
    p.write("hi.iyi", 'puts "hi"\n')
    os.makedirs(p.cache)
    old, young = (os.path.join(p.cache, f"iyi-run-hi-{number}{EXE}") for number in (1, 2))
    for path in (old, young):
        with open(path, "w") as out:
            out.write("x")
    os.utime(old, (time.time() - 4000,) * 2)
    p.iyi("run", "hi.iyi")
    hold(not os.path.exists(old), "an hour old, it is there still")
    hold(os.path.exists(young), "it may be another runner's, not started yet")


@case("two builds at once")
def _(p):
    p.serve("zero")
    for word in ("a", "b", "c", "d"):
        p.write(word + ".iyi", SERVE.format(word))
    running = [p.start("build", "-o", "serve" + EXE, word + ".iyi", cache=os.path.join(p.root, "cache-" + word)) for word in "abcd"]
    for one in running:
        said = one.communicate(timeout=300)[0].decode("utf-8", "replace")
        hold(one.returncode == 0, said)
    hold(p.says() in ("a", "b", "c", "d"), "the program is none of the four")
    hold(p.names() == ["serve" + EXE] + (["serve.exe.old"] if WINDOWS else []), f"left: {p.names()}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", required=True)
    parser.add_argument("--work", required=True)
    parser.add_argument("--only", action="append", default=[])
    options = parser.parse_args()
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    os.makedirs(options.work, exist_ok=True)
    failed = 0
    for name in options.only or CASES:
        if name not in CASES:
            print(f"  passed over on this system: {name}")
            continue
        project = Project(os.path.abspath(options.port), os.path.abspath(options.work))
        try:
            CASES[name](project)
            print(f"  ok: {name}")
        except (Failed, subprocess.TimeoutExpired) as why:
            failed += 1
            print(f"  FAILED: {name}: {why}")
        finally:
            project.close()
        sys.stdout.flush()
    print(f"  {len(options.only or CASES) - failed} held, {failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
