"""What the hosted compiler's help and errors say of the things 0.23.0 removed, taken out of a text: the port says the rest.

  without(text)   help without the lines of the commands and switches that are gone, and the few lines that said it otherwise
  said(text)      errors as the port words them: nobody is sent to `--crystal`, or to a README section that is not there
  as a script     said() of each file named, in place
"""
import re
import sys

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


def wrapped(literal):
    """*literal* as a pattern that also meets it where a console broke its lines."""
    return r"\n?".join(map(re.escape, literal))


SAID = [
    # A `no method` on a type of the prelude: in JSON with its quotes escaped, on a console broken across lines.
    (wrapped("(S") + r"(\n?)" + wrapped("PEC.md III.1). `iyi doc ") + r"([^`]*)" +
     wrapped("` lists what it has; `iyi build --crystal` gives a program Crystal's library instead (README.md, ") +
     r'\n?(\\?)"\n?' + wrapped("The library a program has") + r'\n?\\?"\n?\)\n?\.',
     r'(S\1PEC.md, \3"0.1.0\3", item 3). `iyi doc \2` lists what it has.'),
    # A JSON diagnostic names the sections its message cites by number, and that one now cites none.
    (r'(item 3\)\. `iyi doc [^`]*` lists what it has\.")\s*,\s*"spec":\s*\["III\.1"\]', r"\1"),
    (r"There is no standard library to require: the prelude is what a program gets, and README\.md says what is in it\. `--crystal` gives a program Crystal's library instead, and there `require` means what it means in Crystal",
     "The standard library has no module of that name: `iyi guide std` lists what it and the prelude have"),
    (r"\. `--crystal` gives a program Crystal's library instead, and there `require` means what it means in Crystal", ""),
    (r"This is the prelude `--crystal` gives a program: .*?IYI_PATH can name that directory",
     "The compiler builds a program with iyi's own prelude, or with none (`--prelude empty`)"),
    (r"Please use 'shards': '(\S+) deps' has been removed",
     r"Error: `\1 deps` is not a command: `\1 get` adds a requirement, and `\1 mod tidy` drops unused ones"),
]


def said(text):
    for hosted, port in SAID:
        text = re.sub(hosted, port, text)
    return text


def without(text):
    for gone in GONE:
        text = re.sub(gone, "", text)
    for hosted, port in OTHERWISE:
        text = text.replace(hosted, port)
    return text


if __name__ == "__main__":
    for path in sys.argv[1:]:
        with open(path, "rb") as source:
            text = source.read().decode("utf-8", "surrogateescape")
        with open(path, "wb") as target:
            target.write(said(text).encode("utf-8", "surrogateescape"))
