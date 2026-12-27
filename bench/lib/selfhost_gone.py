"""What the hosted compiler's help says of the things 0.23.0 removed, taken out of a text: the port's help is the rest.

  without(text)   text without the lines of the commands and switches that are gone, and the few lines that said it otherwise
"""
import re

GONE = [
    r"(?m)^    (?:bind|migrate|daemon) {5,}.*\n",
    r"(?m)^    (?:eval {5,}eval code from args|spec {5,}build and run specs).*\n",
    r"(?m)^ +--(?:x86-asm-syntax|ll|mcmodel|crystal|iyi-keep|emit-bind|stale-[\w-]+)\b.*\n(?: {30,}\S.*\n)*",
    r"(?m)^ +\[--(?:import-index|list-imports)\b.*\n",
    r"(?m)^`--import-index NS=FILE`.*\n(?:.+\n)*?(?=These take the runner's)",
    r"(?m)^`--list-imports` lists .*\n`--clear-imports`.*\n",
    r"(?m)^A `\.iyi` entry file gets iyi's prelude; `--crystal` gives it Crystal's\n(?:.+\n)*?(?=SPEC\.md)",
]
OTHERWISE = [
    ("--emit [asm|obj|llvm-bc|llvm-ir]\n" + " " * 37 + "Comma separated list of types of output for the compiler to emit\n",
     "--emit obj                   Write the program's object file too\n"),
    ("Generate a single LLVM module\n", "Compile the program as one module: with -O 3, what --release does\n"),
    ("formatter and editor tools, Crystal's\n", "formatter and editor tools\n"),
    ("\nSPEC.md for the design", "\nSee SPEC.md for the design"),
]


def without(text):
    for gone in GONE:
        text = re.sub(gone, "", text)
    for hosted, port in OTHERWISE:
        text = text.replace(hosted, port)
    return text
