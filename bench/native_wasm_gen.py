#!/usr/bin/env python3
"""Generates src/compiler/native/rt/NAME_text.iyi from NAME.ir, for the wasm32 runtime's two files (slice D5).

start_wasm32.ir is the runtime of the corpus of IR programs, start_wasi.ir the entry of a compiled program. The
compiler embeds the IR text so it needs no file at run time. `--check` exits 1 when a checked-in module is out of
date; the wasm gate runs it so the two cannot drift.
"""
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
RT = ROOT / "src/compiler/native/rt"
NAMES = {
    "start_wasm32": "The wasm32-wasi runtime's",
    "start_wasi": "The wasm32-wasi entry's",
}


def render(name: str) -> str:
    lines = (RT / f"{name}.ir").read_text().splitlines()
    out = [
        f"module compiler/native/rt/{name}_text",
        "",
        f"# GENERATED from {name}.ir by bench/native_wasm_gen.py: do not edit by hand.",
        f"# {NAMES[name]} IR text, one array element per line, so the compiler needs no file at run time.",
        "",
        f"pub def {name}_ir : String",
        "  lines = [] of String",
    ]
    for line in lines:
        esc = line.replace("\\", "\\\\").replace('"', '\\"')
        out.append(f'  lines << "{esc}"')
    out.append('  lines.join("\\n") + "\\n"')
    out.append("end")
    return "\n".join(out) + "\n"


def main() -> int:
    stale = False
    for name in NAMES:
        out = RT / f"{name}_text.iyi"
        text = render(name)
        if "--check" not in sys.argv:
            out.write_text(text)
            print(f"wrote {out.relative_to(ROOT)}")
        elif not out.exists() or out.read_text() != text:
            print(f"FAIL: {out.relative_to(ROOT)} is out of date; run bench/native_wasm_gen.py")
            stale = True
        else:
            print(f"{out.name} is in sync")
    return 1 if stale else 0


if __name__ == "__main__":
    sys.exit(main())
