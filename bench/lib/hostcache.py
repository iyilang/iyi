#!/usr/bin/env python3
"""A content-addressed cache of `iyi build`, for the self-host gates (bench/lib/iyi_hostcache).

    hostcache.py REAL-COMPILER build [options] SOURCE ...   (anything else is run as it is)

A gate builds the same tool again and again: the clean tool after every mutation proof, the typed dump a body proof's
baseline builds, the compile_native root each part of the pipeline gate builds. A build is a function of the
compiler, the command line and what the compiler read, and the compiler writes down what it read: `iyi build` leaves
a record beside its objects (src/compiler/iyi/up_to_date.cr: every file with its kind, every directory listing, the
environment values, pkg-config answers). This wrapper keeps the executable of a successful build under the digest of
that record taken by content, not by time, and gives it back to the next build that asks the same question.

    key     = compiler (path, size, time) + working directory + command line (the output's name left out)
    entry   = key + the content of every file the record names (and whether each one is absent or a directory),
              the entries of every listed directory and the values of the environment names it read
    a hit   = an entry whose digest equals what the files are now: the executable is copied to the output, and the
              build prints nothing, as a build that had nothing to say printed nothing

Nothing is cached that the record does not vouch for: a build with warnings, a cross-compile, `--emit`, `--no-codegen`,
a pkg-config answer, a build that failed, or a record that was not written, is run as the compiler runs it and said
so in the log (IYI_HOSTCACHE_LOG). A mutant is built from its mutated source: the changed byte is in the digest, so it
hits only an earlier build of the very same bytes.

Environment:
  IYI_HOSTCACHE_DIR     the cache (default ~/.cache/iyi-hostcache)
  IYI_HOSTCACHE_MAX_MB  the executables kept, least recently used out first (default 4096)
  IYI_HOSTCACHE_LOG     a file that gets one line per build: hit, miss or bypass, seconds, why, the output
  IYI_HOSTCACHE_VERIFY  1: a hit is also built by the compiler, and the two executables must be the same bytes (exit 3)
"""
import hashlib
import json
import os
import shutil
import subprocess
import sys
import time

VERSION = 1
# Values that differ between runs and that no build reads into its output.
IGNORED_ENV = {"IYI_CACHE_DIR", "CRYSTAL_CACHE_DIR", "TMPDIR", "TEMP", "TMP", "TMP_DIR", "XDG_CACHE_HOME"}
# Options that make a build print, write more than one file, or not link.
BYPASS_FLAGS = {
    "--emit", "--cross-compile", "--no-codegen", "-s", "--stats", "-p", "--progress", "-t", "--time", "--verbose",
    "--stale-key", "--stale-accept", "--stale-block", "--stale-dump-elements", "--stale-inputs", "--stdin-filename",
    "--ll", "--force", "-h", "--help", "--emit-iyimod", "--emit-bind", "--explain-spawn", "--explain-spawn-std",
    "-f", "--format", "--error-on-warnings",
}
OUTPUT_FLAGS = ("-o", "--output")


def log(line):
    path = os.environ.get("IYI_HOSTCACHE_LOG")
    if path:
        try:
            with open(path, "a") as handle:
                handle.write(line + "\n")
        except OSError:
            pass


def run_through(real, args):
    """The compiler, as asked, with this process's own streams."""
    sys.stdout.flush()
    return subprocess.call([real] + args)


def parse_output(args):
    """(output, reason): the build's one -o target, or why this build is not the cache's."""
    output = None
    i = 1
    while i < len(args):
        a = args[i]
        if a in BYPASS_FLAGS or a.startswith("--emit=") or a.startswith("--stale-") or a.startswith("--format="):
            return None, "option " + a
        if a in OUTPUT_FLAGS:
            if output is not None or i + 1 >= len(args):
                return None, "more than one -o"
            output = args[i + 1]
            i += 2
            continue
        if a.startswith("--output="):
            if output is not None:
                return None, "more than one -o"
            output = a[len("--output="):]
        elif a.startswith("-o") and len(a) > 2 and not a.startswith("--"):
            if output is not None:
                return None, "more than one -o"
            output = a[2:]
        i += 1
    if output is None:
        return None, "no -o"
    return output, None


def key_args(args, output):
    """The command line with the output's value taken out: a build into another file asks the same question."""
    kept = []
    i = 0
    while i < len(args):
        a = args[i]
        if a in OUTPUT_FLAGS:
            kept.append(a)
            kept.append("<out>")
            i += 2
            continue
        if a.startswith("--output="):
            kept.append("--output=<out>")
        elif a.startswith("-o") and len(a) > 2 and not a.startswith("--"):
            kept.append("-o<out>")
        else:
            kept.append(a)
        i += 1
    return kept


def identity(path):
    st = os.stat(path)
    return [os.path.realpath(path), st.st_size, st.st_mtime_ns]


def sha_file(path):
    h = hashlib.sha1()
    with open(path, "rb") as handle:
        while True:
            chunk = handle.read(1 << 20)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


class State:
    """What the files, directories and environment are now, each looked at once."""

    def __init__(self):
        self.files = {}
        self.dirs = {}

    def file(self, path):
        got = self.files.get(path)
        if got is None:
            try:
                if os.path.isdir(path):
                    got = "dir"
                elif os.path.isfile(path):
                    got = sha_file(path)
                else:
                    got = "absent"
            except OSError:
                got = "absent"
            self.files[path] = got
        return got

    def listing(self, path, skip):
        key = (path, skip)
        got = self.dirs.get(key)
        if got is None:
            try:
                got = sorted(n for n in os.listdir(path) if n not in skip)
            except OSError:
                got = None
            self.dirs[key] = got
        return got


def digest_of(pathset, state, skip):
    h = hashlib.sha256()
    h.update(("v%d\n" % VERSION).encode())
    for path in pathset["files"]:
        h.update(("f %s %s\n" % (path, state.file(path))).encode("utf-8", "surrogateescape"))
    for path in sorted(pathset["listings"]):
        names = state.listing(path, skip.get(path, ()))
        h.update(("l %s %s\n" % (path, json.dumps(names))).encode("utf-8", "surrogateescape"))
    for name in pathset["env"]:
        h.update(("e %s %s\n" % (name, json.dumps(os.environ.get(name)))).encode("utf-8", "surrogateescape"))
    return h.hexdigest()


def read_json(path):
    try:
        with open(path) as handle:
            return json.load(handle)
    except (OSError, ValueError):
        return None


def write_json(path, value):
    tmp = "%s.%d.tmp" % (path, os.getpid())
    with open(tmp, "w") as handle:
        json.dump(value, handle)
    os.replace(tmp, path)


def find_record(cache_root, output, since_ns):
    """The record the compiler wrote for this output during this build, the newest when two source sets named it."""
    name = "up-to-date-%s.json" % hashlib.md5(output.encode()).hexdigest()
    best = None
    try:
        for entry in os.listdir(cache_root):
            candidate = os.path.join(cache_root, entry, name)
            try:
                mtime = os.stat(candidate).st_mtime_ns
            except OSError:
                continue
            if mtime < since_ns:
                continue
            if best is None or mtime > best[0]:
                best = (mtime, candidate)
    except OSError:
        return None
    return best[1] if best else None


def evict(root, limit_mb):
    blobs = os.path.join(root, "blobs")
    try:
        items = []
        total = 0
        for name in os.listdir(blobs):
            p = os.path.join(blobs, name)
            try:
                st = os.stat(p)
            except OSError:
                continue
            items.append((st.st_mtime_ns, st.st_size, p))
            total += st.st_size
        items.sort()
        while total > limit_mb * 1048576 and len(items) > 1:
            _, size, p = items.pop(0)
            try:
                os.remove(p)
            except OSError:
                pass
            total -= size
    except OSError:
        pass


def install(blob, output, mode):
    tmp = "%s.hostcache.%d" % (output, os.getpid())
    shutil.copyfile(blob, tmp)
    os.chmod(tmp, mode)
    os.replace(tmp, output)


def main():
    real, args = sys.argv[1], sys.argv[2:]
    if not args or args[0] != "build":
        sys.exit(run_through(real, args))
    started = time.time()
    output, why = parse_output(args)
    if output is None:
        log("bypass %.1f %s" % (0, why))
        sys.exit(run_through(real, args))
    cwd = os.getcwd()
    out_abs = os.path.abspath(output)
    if os.path.isdir(out_abs):
        log("bypass 0.0 the output is a directory")
        sys.exit(run_through(real, args))
    root = os.environ.get("IYI_HOSTCACHE_DIR") or os.path.join(os.path.expanduser("~"), ".cache", "iyi-hostcache")
    limit = int(os.environ.get("IYI_HOSTCACHE_MAX_MB") or "4096")
    try:
        ident = identity(real)
    except OSError:
        sys.exit(run_through(real, args))
    kdigest = hashlib.sha256(json.dumps([VERSION, ident, cwd, key_args(args, output), sys.platform]).encode()).hexdigest()[:32]
    kdir = os.path.join(root, "k", kdigest)
    state = State()
    skip = {}
    entry = None
    pathsets = []
    pdir = os.path.join(kdir, "ps")
    try:
        names = sorted(os.listdir(pdir))
    except OSError:
        names = []
    for name in names:
        ps = read_json(os.path.join(pdir, name))
        if ps is None:
            continue
        # An output's own name, and a directory that holds it, are not an input: the entry was made for another output.
        skipmap = {d: (os.path.basename(out_abs),) if d == os.path.dirname(out_abs) else () for d in ps["listings"]}
        d = digest_of(ps, state, skipmap)
        got = read_json(os.path.join(kdir, "e", d + ".json"))
        if got is not None and os.path.exists(os.path.join(root, "blobs", got["blob"])):
            entry = got
            entry_path = os.path.join(kdir, "e", d + ".json")
            break
    if entry is not None:
        blob = os.path.join(root, "blobs", entry["blob"])
        if os.environ.get("IYI_HOSTCACHE_VERIFY") == "1":
            check = out_abs + ".hostcache-verify"
            fresh = [a for a in args]
            # The same build, into a file of its own, by the compiler.
            for i, a in enumerate(fresh):
                if a in OUTPUT_FLAGS:
                    fresh[i + 1] = check
            rc = subprocess.call([real] + fresh)
            same = rc == 0 and os.path.exists(check) and sha_file(check) == sha_file(blob)
            try:
                os.remove(check)
            except OSError:
                pass
            if not same:
                sys.stderr.write("HOSTCACHE MISMATCH: a cached build differs from the compiler's own (%s)\n" % output)
                log("mismatch %.1f %s" % (time.time() - started, output))
                sys.exit(3)
        install(blob, out_abs, entry["mode"])
        try:
            os.utime(blob)
            os.utime(entry_path)
        except OSError:
            pass
        log("hit %.2f key=%s entry=%s %s" % (time.time() - started, kdigest[:8], os.path.basename(entry_path)[:8], output))
        sys.exit(0)
    # A miss: the compiler builds, and its record says what it read.
    env = os.environ.copy()
    if not env.get("IYI_CACHE_DIR"):
        env["IYI_CACHE_DIR"] = os.path.join(root, "objects")
    cache_root = env["IYI_CACHE_DIR"]
    try:
        os.remove(out_abs)
    except OSError:
        pass
    sys.stdout.flush()
    since_ns = time.time_ns() - 50_000_000
    rc = subprocess.call([real] + args, env=env)
    if rc != 0:
        log("miss-failed %.1f rc=%d %s" % (time.time() - started, rc, output))
        sys.exit(rc)
    reason = None
    record_path = find_record(cache_root, out_abs, since_ns)
    record = read_json(record_path) if record_path else None
    if record is None or not os.path.isfile(out_abs):
        reason = "no record"
    elif record.get("format") != 2 or record.get("cwd") != cwd or record.get("arguments") is None:
        reason = "record not as expected"
    elif record.get("pkg_config"):
        reason = "pkg-config answers"
    if reason is None:
        outdir = os.path.dirname(out_abs)
        files = []
        for path, kind, size, _mtime, _digest in record["files"]:
            if path == out_abs or path == outdir:
                continue
            # The compiler itself is in the key by its path, size and time; its 160 MB are not read again for each build.
            if kind == 1 and size == ident[1] and os.path.realpath(path) == ident[0]:
                continue
            files.append(path)
        skipmap = {d: (os.path.basename(out_abs),) if d == outdir else () for d in record["listings"]}
        listings = sorted(record["listings"])
        # The compiler's listing and this one must agree, or a file made since would be missed.
        for d in listings:
            was = sorted(n for n in record["listings"][d] if n not in skipmap[d])
            if state.listing(d, skipmap[d]) != was:
                reason = "a listing changed during the build"
                break
    if reason is not None:
        log("miss-uncached %.1f %s %s" % (time.time() - started, reason, output))
        sys.exit(0)
    names = sorted(n for n in record["env"] if n not in IGNORED_ENV)
    pathset = {"files": sorted(set(files)), "listings": listings, "env": names}
    psid = hashlib.sha256(json.dumps(pathset, sort_keys=True).encode("utf-8", "surrogateescape")).hexdigest()[:24]
    # The record's environment is what the compiler saw; this process saw the same.
    for n in names:
        if record["env"][n] != os.environ.get(n):
            log("miss-uncached %.1f environment %s differs from the record %s" % (time.time() - started, n, output))
            sys.exit(0)
    digest = digest_of(pathset, state, skipmap)
    blobdir = os.path.join(root, "blobs")
    os.makedirs(blobdir, exist_ok=True)
    os.makedirs(os.path.join(kdir, "ps"), exist_ok=True)
    os.makedirs(os.path.join(kdir, "e"), exist_ok=True)
    bsha = sha_file(out_abs)
    blob = os.path.join(blobdir, bsha)
    if not os.path.exists(blob):
        tmp = "%s.%d.tmp" % (blob, os.getpid())
        shutil.copyfile(out_abs, tmp)
        os.replace(tmp, blob)
    else:
        os.utime(blob)
    if not os.path.exists(os.path.join(kdir, "ps", psid + ".json")):
        write_json(os.path.join(kdir, "ps", psid + ".json"), pathset)
    mode = os.stat(out_abs).st_mode & 0o777
    write_json(os.path.join(kdir, "e", digest + ".json"), {"blob": bsha, "mode": mode, "output": output, "time": time.time()})
    evict(root, limit)
    log("miss %.1f key=%s entry=%s files=%d %s" % (time.time() - started, kdigest[:8], digest[:8], len(files), output))
    sys.exit(0)


if __name__ == "__main__":
    main()
