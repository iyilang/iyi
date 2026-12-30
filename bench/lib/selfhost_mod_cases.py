#!/usr/bin/env python3
"""Module downloads, answered by both compilers.

    selfhost_mod_cases.py --hosted PROGRAM --port PROGRAM --work DIR [--only NAME]...

One package behind a `file:` proxy of its own for each case: archives no honest proxy serves (names that leave the tree or
collide in it, sizes that do not fit), sums that do not match, checkouts changed after they were verified, and the
patterns that keep a private module from the proxy. Both compilers must say the same, end with the same status and leave
the same files, in the project and in the cache. Exits 1 when a case differs.
"""
import argparse, hashlib, os, re, shutil, struct, subprocess, sys, zlib

PATH = "example.test/u/lib"
VERSION = "v1.2.3"
MOD = b"module example.test/u/lib\n"
LIB = b"module lib\n\npub def value : Int32\n  7\nend\n"
GOOD = [("iyi.mod", MOD), ("lib.iyi", LIB)]
SUM = "%s %s " % (PATH, VERSION)


def archive(files, entry_size=None, entry_start=None, cut=None):
    """A stored zip of *files*, (name, data[, mode]), as the module proxy protocol names them."""
    out = b""
    central = b""
    for name, data, *mode in files:
        full = ("%s@%s/%s" % (PATH, VERSION, name)).encode()
        crc = zlib.crc32(data)
        central += struct.pack("<IHHHHHHIIIHHHHHII", 0x02014B50, 0x314, 20, 0x800, 0, 0, 0x21, crc, len(data), len(data),
                               len(full), 0, 0, 0, 0, (mode[0] if mode else 0o100644) << 16, len(out)) + full
        out += struct.pack("<IHHHHHIIIHH", 0x04034B50, 20, 0x800, 0, 0, 0x21, crc, len(data), len(data), len(full), 0) + full + data
    start = len(out)
    out += central + struct.pack("<IHHHHIIH", 0x06054B50, 0, 0, len(files), len(files),
                                 len(central) if entry_size is None else entry_size,
                                 start if entry_start is None else entry_start, 0)
    return out[:cut]


def tree_sum(files):
    lines = "".join("%s f %s\n" % (hashlib.sha256(data).hexdigest(), name) for name, data in sorted(files))
    return "h2:" + hashlib.sha256(lines.encode()).hexdigest()


RIGHT = SUM + tree_sum(GOOD) + "\n"
CASES = {}


def case(name, archive=archive(GOOD), args=("mod", "download", "-json", PATH + "@" + VERSION), env=None, sums=None, checkout=None):
    CASES[name] = (archive, list(args), env or {}, sums, checkout)


RUN = ("run", "main.iyi")
case("good")
case("run", args=RUN)
for name in ("../x", "/abs", "a/../b", "a//b", "./a", "a\\b", "a:b", "a\nb", ".git/config", "sub/.Git/x", "a.", "a ", "CON", "x/NUL.tar.gz",
             "GIT~1", "", "a/"):
    case("name %r" % name, archive(GOOD + [(name, b"x")]))
case("names that differ in case", archive(GOOD + [("A/x", b"1"), ("a/y", b"2")]))
case("names that differ in case, not in ASCII", archive(GOOD + [("\u00c9.txt", b"1"), ("\u00e9.txt", b"2")]))
case("a letter's other sign", archive(GOOD + [("\u212a.txt", b"1"), ("k.txt", b"2")]))
case("a file that is a directory", archive(GOOD + [("a", b"1"), ("a/y", b"2")]))
case("a file twice", archive(GOOD + [("lib.iyi", LIB)]))
case("a symlink", archive(GOOD + [("x", b"/etc/passwd", 0o120777)]))
case("a directory size of 4 GiB", archive(GOOD, entry_size=0xFFFFFFFF))
case("a directory at 2 GiB", archive(GOOD, entry_start=0x80000000))
case("cut short", archive(GOOD, cut=-3))
case("another module", archive([("iyi.mod", b"module example.test/u/other\n"), ("lib.iyi", LIB)]))
case("sum right", args=RUN, sums=RIGHT)
case("sum wrong", args=RUN, sums=SUM + "h2:" + "0" * 64 + "\n")
case("sum of the manifest wrong", args=RUN, sums=RIGHT + "%s %s/iyi.mod h2:%s\n" % (PATH, VERSION, "0" * 64))
case("sum said twice", args=RUN, sums=RIGHT + SUM + "h2:" + "1" * 64 + "\n")
case("sum of no kind", args=RUN, sums=SUM + "h1:abc\n")


def changed(root):
    with open(root + "/lib.iyi", "ab") as f:
        f.write(b"#")


case("checkout as verified", archive=None, args=RUN, sums=RIGHT, checkout=lambda root: None)
case("checkout changed", archive=None, args=RUN, sums=RIGHT, checkout=changed)
case("checkout with a link out", archive=None, args=RUN, sums=RIGHT, checkout=lambda root: os.symlink("/etc/passwd", root + "/x"))
for pattern in ("example.test", "example.test/u", "*.test", "*/u", "*/*/l?b", "*/*/l?b/x", "example.test/u/l[a-i]b", "example.test/u/l[^x]b",
                "example.test/u/l[b", "other.test,*.test", "EXAMPLE.test", "example.te"):
    case("private " + pattern, env={"IYI_PRIVATE": pattern})
case("no proxy by a pattern", env={"IYI_NOPROXY": "*.test"})
for proxy in ("", "off", "file://@/none,off", "file://@/none,file://@/proxy", "file://@/none|off", "FILE://@/proxy", "file:@/proxy", "ftp://x.test"):
    case("proxy " + proxy, env={"IYI_PROXY": proxy})


def run(program, name, root):
    """What *program* writes and leaves of case *name*, its own directory read as @."""
    content, args, env, sums, checkout = CASES[name]
    shutil.rmtree(root, ignore_errors=True)
    served = "%s/proxy/%s/@v" % (root, PATH)
    os.makedirs(served)
    os.makedirs(root + "/app")
    files = {served + "/%s.mod" % VERSION: MOD, served + "/%s.info" % VERSION: b'{"Version":"v1.2.3","Time":"2026-01-01T00:00:00Z"}',
             root + "/app/iyi.mod": ("module example.test/u/app\nrequire %s %s\n" % (PATH, VERSION)).encode(),
             root + "/app/main.iyi": b"import example.test/u/lib/lib::{value}\nputs value\n"}
    if content is not None:
        files[served + "/%s.zip" % VERSION] = content
    if sums is not None:
        files[root + "/app/iyi.sum"] = sums.encode()
    cache = root + "/cache"
    if checkout:
        kept = "%s/mod/%s@%s" % (cache, PATH, VERSION)
        os.makedirs(kept)
        files.update((kept + "/" + file, data) for file, data in GOOD)
    for path, data in files.items():
        with open(path, "wb") as f:
            f.write(data)
    if checkout:
        checkout(kept)
    whole = dict(os.environ, IYI_CACHE_DIR=cache, IYI_PROXY="file://@/proxy", IYI_SUMDB="off", IYI_MOD_MIRROR="@/none", NO_COLOR="1",
                 GIT_CONFIG_GLOBAL=os.devnull)
    for key in ("IYI_PRIVATE", "IYI_NOPROXY", "IYI_NOSUMDB"):
        whole.pop(key, None)
    whole.update(env)
    # A URL's path begins with `/`, before a drive too.
    placed = {"IYI_PROXY": root if root.startswith("/") else "/" + root}
    whole = {key: value.replace("@/", placed.get(key, root) + "/") if key.startswith("IYI_") else value for key, value in whole.items()}
    ran = subprocess.run([program] + args, cwd=root + "/app", env=whole, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300)
    left = []
    for at, dirs, names in os.walk(root):
        at = at.replace(os.sep, "/")
        if at.startswith(root + "/proxy") or (at.startswith(cache) and not at.startswith((cache + "/mod", cache + "/sumdb"))):
            continue
        for file in names:
            path = os.path.join(at, file)
            data = b"" if os.path.islink(path) or file.endswith(".lock") else open(path, "rb").read()
            left.append("%s %s" % (path.replace(os.sep, "/")[len(root):], hashlib.sha256(data).hexdigest()[:12]))
        # What the cache holds beside its modules is not compared, nor whether that is nothing: the port keeps what `iyi run` built.
        left += ["%s/%s/" % (at[len(root):], empty) for empty in dirs
                 if "%s/%s" % (at, empty) != cache and not os.listdir(os.path.join(at, empty))]
    text = ran.stdout.decode(errors="replace").replace("\r\n", "\n").replace(root, "@").replace(root.replace("/", os.sep), "@")
    # A name made for one run.
    pick = lambda said: re.sub(r"(fetch|module|download)-[A-Za-z0-9_.-]+", r"\1-TMP", said)
    return pick(text) + "status %d\n" % ran.returncode, sorted(set(pick(line) for line in left))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--hosted", required=True)
    parser.add_argument("--port", required=True)
    parser.add_argument("--work", required=True)
    parser.add_argument("--only", action="append")
    asked = parser.parse_args()
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    asked.hosted, asked.port = os.path.abspath(asked.hosted), os.path.abspath(asked.port)
    names = asked.only or list(CASES)
    unknown = [name for name in names if name not in CASES]
    if unknown:
        print("  INVALID: no case is named %s" % ", ".join(unknown))
        return 2
    differ = 0
    for name in names:
        # One place for both, for a path's length shows in what is said of it.
        root = os.path.realpath(asked.work).replace(os.sep, "/") + "/mod"
        hosted, port = run(asked.hosted, name, root), run(asked.port, name, root)
        if hosted == port:
            continue
        differ += 1
        print("  DIFFERENT: %s" % name)
        for side, (text, left) in (("hosted", hosted), ("port", port)):
            print("    %s: %s" % (side, text.strip().replace("\n", " / ")[:500]))
            print("    %s leaves: %s" % (side, ", ".join(left)[:500]))
    print("  %d module downloads, %d answered otherwise" % (len(names), differ))
    return 1 if differ else 0


if __name__ == "__main__":
    sys.exit(main())
