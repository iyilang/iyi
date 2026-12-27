#!/usr/bin/env python3
"""Generates the .iyi modules that hold the wasm32 runtime's IR texts from the .ir files beside them.

The compiler embeds the texts so it needs no file at run time. `--check` exits 1 when a checked-in module is out of date;
the wasm gate runs it so the two cannot drift.
"""
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
RT = ROOT / "src/compiler/native/rt"
# Each text, and what it is.
TEXTS = {
    "start_wasm32": "The wasm32-wasi runtime's IR text",
    "start_wasi": "The IR text of a wasm32-wasi command's entry",
    "helpers_wasm32": "The IR text of the helpers a wasm32 program calls where wasm has no instruction",
    "overflow_wasi": "The IR text of how a wasm32-wasi program ends when its stack has run out",
    "overflow_host": "The IR text of how a freestanding wasm32 program ends when its stack has run out",
}


def render(name: str) -> str:
    out = [
        f"module compiler/native/rt/{name}_text",
        "",
        f"# GENERATED from {name}.ir by bench/native_wasm_gen.py: do not edit by hand.",
        f"# {TEXTS[name]}, one array element per line, so the compiler needs no file at run time.",
        "",
        f"pub def {name}_ir : String",
        "  lines = [] of String",
    ]
    for line in (RT / f"{name}.ir").read_text().splitlines():
        esc = line.replace("\\", "\\\\").replace('"', '\\"')
        out.append(f'  lines << "{esc}"')
    out.append('  lines.join("\\n") + "\\n"')
    out.append("end")
    return "\n".join(out) + "\n"


def main() -> int:
    stale = 0
    for name in TEXTS:
        path = RT / f"{name}_text.iyi"
        text = render(name)
        if "--check" in sys.argv:
            if not path.exists() or path.read_text() != text:
                print(f"FAIL: {path.relative_to(ROOT)} is out of date; run bench/native_wasm_gen.py")
                stale = 1
        elif not path.exists() or path.read_text() != text:
            path.write_text(text)
            print(f"wrote {path.relative_to(ROOT)}")
    if "--check" in sys.argv and not stale:
        print("the embedded wasm32 texts are in sync")
    return stale


if __name__ == "__main__":
    sys.exit(main())
