#!/usr/bin/env python3
"""What a program and a project's artifacts weigh, held under a bound per host and compiler.

    python3 bench/size_budget.py /tmp/unpacked/bin

The directory holds both compilers: `iyi` and `iyi-native`, or as `native=1` packs them `iyi-hosted` and `iyi`.

Why there is a bound: on 7 September 2026 `raise` learned to print the file and line it was called from (b79f890a8d, a dozen
lines of prelude). An artifact carries its own copy of what its code calls in the prelude, `raise` is in every one of them, and the
artifacts of bench/incremental.py's project went from 12 to 60 MB. The rebuild after one edit, which is what artifacts are for,
became slower with them than without, and stayed so for eleven weeks and twenty-one releases (0.11.0 to 0.22.0), because README
quoted a time nobody measured again. `hello` grew twelvefold on Linux from 0.4.0 to 0.22.0, 35 to 444 KB, one step at a time. A
time says nothing on a shared runner. A size does, and it moves with the same causes.

Measured: the 30 `.iyimod` files of the generated project, and `puts "hello"` built plain and with `--release`.

A number over its bound is not a mistake by itself. Look at what grew; when the growth is worth it, raise the bound in the same
commit and say there what it bought.

The gate proves itself: with a `raise` that also prints a table of floats, which is that September's change made again, and three
types more in every module, every number has to come out over its bound.
"""

import os
import pathlib
import platform
import shutil
import subprocess
import sys
import tempfile

REPO = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO / "bench" / "incremental"))
from generate_project import write_project  # noqa: E402

EXE = ".exe" if os.name == "nt" else ""

# KB of 1,000 bytes: (the artifacts, `hello`, `hello` with --release). Each is what the compiler of 6163b46e1f made and a tenth
# more, which leaves room for another linker or LLVM and not for the proof's heavier library. hosted copies the prelude's functions
# into every module's artifact and native does not, which is why theirs are so far apart.
BOUNDS = {
    ("linux-x86_64", "hosted"): (15_900, 502, 619),
    ("linux-x86_64", "native"): (479, 373, 258),
    ("darwin-arm64", "hosted"): (13_400, 424, 272),
    ("darwin-arm64", "native"): (482, 286, 237),
    ("windows-x86_64", "hosted"): (17_600, 249, 186),
    ("windows-x86_64", "native"): (480, 239, 193),
}

RAISE = 'fill = __iyi_say(room, __iyi_say(room, 0, "iyi: panic: "), message)'
HEAVIER = 'fill = __iyi_say(room, __iyi_say(room, __iyi_say(room, 0, "iyi: panic: "), ({message => [message.size.to_f64]}).to_s), message)'


def host():
    machine = {"amd64": "x86_64", "aarch64": "arm64" if sys.platform == "darwin" else "aarch64"}.get(platform.machine().lower(), platform.machine().lower())
    return {"linux": "linux", "darwin": "darwin", "win32": "windows"}[sys.platform] + "-" + machine


def weigh(iyi, library, work, types=10):
    """KB of the artifacts of 30 modules with *types* types each, of `hello` and of `hello --release`, compiled against *library*."""
    env = {key: value for key, value in os.environ.items() if not key.startswith(("IYI_", "CRYSTAL_"))}
    env |= {"IYI_PATH": str(library), "IYI_CACHE_DIR": str(work / "cache")}

    def build(where, *arguments):
        ran = subprocess.run([str(iyi), "build", *arguments], cwd=where, env=env, capture_output=True, text=True, errors="replace")
        if ran.returncode != 0:
            sys.exit(f"  FAIL: {iyi} build {' '.join(arguments)} ended {ran.returncode}:\n{(ran.stdout + ran.stderr)[-1500:]}")

    work.mkdir()
    project = write_project(work, types_per_module=types)[0]
    build(project, "--emit-iyimod", "mods", "-o", "out" + EXE, "main.iyi")
    artifacts = list((project / "mods").rglob("*.iyimod"))
    modules = len(list((project / "parts").glob("*.iyi")))
    if len(artifacts) < modules:
        sys.exit(f"  FAIL: {len(artifacts)} artifacts for {modules} modules")
    (work / "h.iyi").write_text('module h\n\nputs "hello"\n')
    build(work, "-o", "plain" + EXE, "h.iyi")
    build(work, "--release", "-o", "release" + EXE, "h.iyi")
    sizes = [sum(file.stat().st_size for file in artifacts), (work / f"plain{EXE}").stat().st_size, (work / f"release{EXE}").stat().st_size]
    return [round(size / 1000) for size in sizes]


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: size_budget.py DIRECTORY")
    held = pathlib.Path(sys.argv[1]).resolve()
    hosted, native = ("iyi-hosted", "iyi") if (held / f"iyi-hosted{EXE}").exists() else ("iyi", "iyi-native")
    compilers = {"hosted": held / f"{hosted}{EXE}", "native": held / f"{native}{EXE}"}
    absent = [str(path) for path in compilers.values() if not path.exists()]
    if absent:
        sys.exit(f"  FAIL: no {' and no '.join(absent)}")
    names = ("30 modules' artifacts", "hello", "hello --release")
    failed = False
    scratch = pathlib.Path(tempfile.mkdtemp(prefix="iyi-size-")).resolve()
    try:
        # The gate's own proof: the library with a heavier `raise`.
        heavier = scratch / "src"
        for part in ("iyi", "std"):
            shutil.copytree(REPO / "src" / part, heavier / part)
        prelude = heavier / "iyi" / "prelude.iyi"
        text = prelude.read_text(encoding="utf-8")
        if text.count(RAISE) != 1:
            sys.exit("  FAIL: src/iyi/prelude.iyi has not the line of `raise` the proof makes heavier; point RAISE at it")
        prelude.write_text(text.replace(RAISE, HEAVIER), encoding="utf-8")

        for name, iyi in compilers.items():
            bounds = BOUNDS.get((host(), name))
            sizes = weigh(iyi, REPO / "src", scratch / name)
            print(f"{name} on {host()}")
            if bounds is None:
                print(f"  FAIL: no bound is written for it; it makes {', '.join(f'{size:,}' for size in sizes)} KB")
                failed = True
                continue
            for what, size, bound in zip(names, sizes, bounds):
                over = size > bound
                failed |= over
                print(f"  {'FAIL: ' if over else ''}{what}: {size:,} KB, bound {bound:,}{', over it' if over else ''}")
            for what, size, bound in zip(names, weigh(iyi, heavier, scratch / f"{name}-heavier", 13), bounds):
                if size > bound:
                    print(f"  caught: the heavier library and project, {what} {size:,} KB")
                else:
                    failed = True
                    print(f"  FAIL: the heavier library and project were not caught: {what} {size:,} KB, bound {bound:,}")
    finally:
        # Windows may still hold a program that was just written.
        shutil.rmtree(scratch, ignore_errors=True)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
