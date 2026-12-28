#!/usr/bin/env python3
"""Regenerates the IR texts the compiler carries from their sources in src/compiler/native/rt:

  builtins_text.iyi            from builtins.ir            (the native runtime helpers)
  start_linux_amd64_text.iyi  from start_linux_x86_64.ir  (the x86_64 Linux start code)
  start_windows_amd64_text.iyi  from start_windows_x86_64.ir  (the x86_64 Windows start code)
  libc_linux_amd64_text.iyi   from libc_linux_x86_64.ir   (the x86_64 Linux C subset)
  start_linux_arm64_text.iyi  from start_linux_aarch64.ir (the aarch64 Linux start code)
  libc_linux_arm64_text.iyi   from libc_linux_aarch64.ir  (the aarch64 Linux C subset)

The compiler carries each as a string in a module, so a native build needs no file at run time.
`--check` exits 1 when a committed module differs from what its IR would generate (the gate runs it that way).
"""
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
RT = ROOT / "src/compiler/native/rt"
# source, module file, function, what the text is.
TEXTS = [
    ("builtins.ir", "builtins_text", "builtins_ir", "The native runtime's IR text"),
    ("start_linux_x86_64.ir", "start_linux_amd64_text", "start_linux_x86_64_ir", "The x86_64 Linux start code's IR text"),
    ("start_windows_x86_64.ir", "start_windows_amd64_text", "start_windows_x86_64_ir", "The x86_64 Windows start code's IR text"),
    ("libc_linux_x86_64.ir", "libc_linux_amd64_text", "libc_linux_x86_64_ir", "The x86_64 Linux C subset's IR text"),
    ("start_linux_aarch64.ir", "start_linux_arm64_text", "start_linux_aarch64_ir", "The aarch64 Linux start code's IR text"),
    ("libc_linux_aarch64.ir", "libc_linux_arm64_text", "libc_linux_aarch64_ir", "The aarch64 Linux C subset's IR text"),
]


def generate(source: str, module: str, function: str, what: str) -> str:
    lines = (RT / source).read_text(encoding="utf-8").splitlines()
    out = [
        f"module compiler/native/rt/{module}",
        "",
        f"# GENERATED from {source} by bench/lib/gen_runtime.py: do not edit by hand.",
        f"# {what}, one array element per line, so the compiler needs no file at run time.",
        "",
        f"pub def {function} : String",
        "  lines = [] of String",
    ]
    for line in lines:
        out.append("  lines << " + json.dumps(line))
    out += ['  lines.join("\\n") + "\\n"', "end", ""]
    return "\n".join(out)


def main(argv: list[str]) -> int:
    if argv and argv != ["--check"]:
        print("usage: gen_runtime.py [--check]", file=sys.stderr)
        return 2
    stale = 0
    for source, module, function, what in TEXTS:
        text = generate(source, module, function, what)
        out = RT / f"{module}.iyi"
        if argv == ["--check"]:
            current = out.read_text(encoding="utf-8") if out.exists() else ""
            if current != text:
                print(f"{module}.iyi is stale: run python3 bench/lib/gen_runtime.py", file=sys.stderr)
                stale = 1
        else:
            out.write_text(text, encoding="utf-8")
    return stale


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
