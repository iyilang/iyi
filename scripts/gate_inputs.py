#!/usr/bin/env python3
"""Which self-host gates a range of commits can change the verdict of.

    python3 scripts/gate_inputs.py affected BASE [HEAD]       # the gates to run for BASE..HEAD (HEAD: the work tree)
    python3 scripts/gate_inputs.py inputs GATE [REV]          # the files and directories one gate reads
    python3 scripts/gate_inputs.py cover GATE RECORD.json...  # the files of hosted builds' records a gate's inputs miss
    python3 scripts/gate_inputs.py list [REV]                 # every gate with the size of its inputs

A gate (bench/selfhost_*_exercise.sh, bench/native_*_exercise.sh) is a script. What it can read is what the script's own
code names, followed as far as it goes, and what the programs it builds import:

  - a path or a name in the code of the script, a `$VARIABLE` or a glob in it standing for any (`bench/fixtures/$name.iyi`
    is every `.iyi` in bench/fixtures), a directory standing for every file under it. Whole-line comments name nothing;
  - the same for every script, driver and tool those name, and so on: a script that sources, runs or builds a file
    reads what that file reads;
  - for every `.iyi` file reached, the files its `import` lines name, searched as the loader searches them (the search
    roots, the file's own directory), and theirs in turn: a program built by the hosted compiler reads its imports;
  - the hosted compiler's own sources and the prelude, which every build and every `bin/iyi` read: src/**/*.cr, the
    version files, the Makefile and shard files, and src/iyi/ with what it imports. A change there is every gate's.

The rule only ever widens: a name no file answers to adds nothing, a name some files answer to adds every one of them. A
change is a gate's when it touches a file the gate reads in BASE's tree or in HEAD's, or a path a rename, move or
deletion gave up: a file a gate stopped reading in the range was read before it, and one it began to read is read by a
file that changed. `cover` checks the rule against what the hosted compiler itself recorded as a build's inputs
(src/compiler/iyi/up_to_date.cr's records in the compiler cache), which are the ground truth for the programs.

A gate whose reading this cannot follow is not special-cased: `inputs` of any gate lists what it follows, and a
file under bench/ that no gate names is read by none (scripts/ci_plan.py's Reach answers for the jobs).
"""
import fnmatch
import json
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
GATE_GLOBS = ("bench/selfhost_*_exercise.sh", "bench/native_*_exercise.sh")
# What `iyi build` and bin/iyi are made of and read, whatever the gate: a gate reads the hosted compiler.
HOSTED = ("src/**/*.cr", "src/VERSION", "src/IYI_VERSION", "Makefile", "shard.yml", "shard.lock", "bin/*", "src/iyi/**",
          "crystal-upstream.lock", "scripts/crystal-upstream.sh", "bench/lib/host.sh", "bench/lib/limits.sh")
PRELUDE = "src/iyi/prelude.iyi"
# A path in code: from a known top directory, a variable or glob standing for any part.
TOP = ("bench", "src", "test", "samples", "lib", "scripts", "spec", "tools", "proof", "etc", "doc", "editors")
PATH_TOKEN = re.compile(r"(?<![A-Za-z0-9_.-])((?:%s)/[A-Za-z0-9_./*${}@:+-]*)" % "|".join(TOP))
NAME_TOKEN = re.compile(r"(?<![A-Za-z0-9_/.-])([A-Za-z0-9_*${}][A-Za-z0-9_*${}.-]*\.(?:sh|py|iyi|cr|ir|c|go|mjs|floor|weights|memory|known|json|tsv|txt|lock))\b")
VARIABLE = re.compile(r"\$\{[^}]*\}|\$[A-Za-z_][A-Za-z0-9_]*|\$\([^)]*\)")
IMPORT = re.compile(r"^\s*import\s+([A-Za-z0-9_./]+)", re.M)
REQUIRE = re.compile(r"\brequire\s+\"([^\"#]+)\"")
SCRIPT_SUFFIX = (".sh", ".py", ".mjs")
PROGRAM_SUFFIX = (".iyi",)


class Tree:
    """The files of one revision (or of the work tree) and their text."""

    def __init__(self, rev=None):
        self.rev = rev
        if rev is None:
            out = subprocess.run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], cwd=ROOT,
                                 capture_output=True, check=True).stdout
        else:
            out = subprocess.run(["git", "ls-tree", "-r", "-z", "--name-only", rev], cwd=ROOT, capture_output=True,
                                 check=True).stdout
        self.files = sorted(p for p in out.decode("utf-8", "surrogateescape").split("\0") if p and (rev or (ROOT / p).exists()))
        self.set = set(self.files)
        self.by_name = {}
        for p in self.files:
            self.by_name.setdefault(p.rsplit("/", 1)[-1], []).append(p)
        self._text = {}

    def text(self, path):
        got = self._text.get(path)
        if got is None:
            if self.rev is None:
                got = (ROOT / path).read_text(encoding="utf-8", errors="ignore")
            else:
                got = subprocess.run(["git", "show", f"{self.rev}:{path}"], cwd=ROOT, capture_output=True).stdout.decode(
                    "utf-8", "ignore")
            self._text[path] = got
        return got

    def match(self, pattern):
        """The files a path pattern can mean: a glob over the whole path, or a directory and all below it."""
        pattern = pattern.rstrip("/")
        if not pattern:
            return set()
        if not any(c in pattern for c in "*?["):
            if pattern in self.set:
                return {pattern}
            prefix = pattern + "/"
            # A directory named as a directory: its code and data, not its prose (a document is read when it is named).
            return {p for p in self.files if p.startswith(prefix) and not p.endswith(".md")}
        found = {p for p in self.files if fnmatch.fnmatchcase(p, pattern)}
        # `dir/*` and `dir/**` also name what lies under a matched directory.
        found |= {p for p in self.files if fnmatch.fnmatchcase(p.rsplit("/", 1)[0], pattern)}
        return found


def code(text):
    return "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("#"))


VAR = "\x00"
WORD = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_./-]*")


def glob_of(token):
    """A path token as a glob, with a `$VARIABLE` in it as VAR: a variable is a name some word of the script gives."""
    token = VARIABLE.sub(VAR, token)
    token = re.sub(r"\*+", "*", token)
    return token.strip("/")


def named(tree, text, deferred):
    """The files `text`'s code names, by path or by name. A name that is nothing but a variable below a directory
    (`bench/fixtures/$name.iyi`) is added to *deferred*: it means the files of that directory that the gate's own words
    (its scripts' and data files' text) name, found once the gate's reading is known."""
    found = set()
    body = code(text)
    for token in PATH_TOKEN.findall(body):
        pattern = glob_of(token.rstrip(".:"))
        if pattern.count("/") < 1:
            continue
        base = pattern.rsplit("/", 1)[-1]
        if VAR in pattern and base.split(".")[0] == VAR and VAR not in pattern.rsplit("/", 1)[0] and "*" not in base:
            deferred.add(pattern)
            continue
        found |= tree.match(pattern.replace(VAR, "*"))
    for token in NAME_TOKEN.findall(body):
        pattern = glob_of(token).replace(VAR, "*")
        if not pattern.rsplit(".", 1)[0].strip("*"):
            continue  # nothing but a wildcard: a scratch file, not a name
        if "*" in pattern:
            found |= {p for p in tree.files if fnmatch.fnmatchcase(p.rsplit("/", 1)[-1], pattern)
                      and p.startswith(("bench/", "scripts/", "src/compiler/tools/"))}
        else:
            found |= {p for p in tree.by_name.get(pattern, ()) if p.startswith(("bench/", "scripts/", "src/compiler/tools/"))}
    return found


def imports_of(tree, path):
    """The files a program's `import` lines can reach: each import against the search roots and the file's own place."""
    found = set()
    here = path.rsplit("/", 1)[0] if "/" in path else ""
    for module in IMPORT.findall(tree.text(path)):
        for root in ("src", here, "", "bench", "bench/fixtures", "lib"):
            candidate = f"{root}/{module}.iyi" if root else f"{module}.iyi"
            if candidate in tree.set:
                found.add(candidate)
    for target in REQUIRE.findall(tree.text(path)):
        # A require is relative to the file when it starts with `.`, else it is searched on the roots; a glob names every match.
        names = [os.path.normpath(os.path.join(here, target))] if target.startswith(".") else [f"{r}/{target}" if r else target for r in ("src", here, "")]
        for name in names:
            for candidate in (name, name + ".iyi"):
                found |= {p for p in tree.match(candidate.replace("**", "*")) if p.endswith((".iyi", ".cr", ".ir"))}
    return found


def words_of(tree, files):
    words = set()
    for path in files:
        if path.endswith(PROGRAM_SUFFIX) or path.endswith((".cr", ".md", ".ir")):
            continue
        words.update(WORD.findall(tree.text(path)))
    return words


def resolve(tree, deferred, words):
    found = set()
    for pattern in deferred:
        directory, _, base = pattern.rpartition("/")
        suffix = base.replace(VAR, "", 1)
        for path in tree.match(pattern.replace(VAR, "*")):
            rel = path[len(directory) + 1:] if path.startswith(directory + "/") else path
            if fnmatch.fnmatchcase(rel, base.replace(VAR, "*")):
                stem = rel[:-len(suffix)] if suffix and rel.endswith(suffix) else rel
                if stem in words or rel in words or path.rsplit("/", 1)[-1] in words:
                    found.add(path)
    return found


def closure(tree, start):
    """Every file a gate can read: what the code names, and what that reads, and what the programs import."""
    seen = set()
    deferred = set()
    pending = set(start)
    while pending:
        while pending:
            path = pending.pop()
            if path in seen:
                continue
            seen.add(path)
            if path.endswith(SCRIPT_SUFFIX) or (path.endswith(PROGRAM_SUFFIX) and path.startswith("bench/")):
                pending |= named(tree, tree.text(path), deferred) - seen
            if path.endswith(PROGRAM_SUFFIX):
                pending |= imports_of(tree, path) - seen
        pending = resolve(tree, deferred, words_of(tree, seen)) - seen
    return seen


def hosted(tree):
    found = set()
    for pattern in HOSTED:
        if pattern.endswith("/**"):
            found |= tree.match(pattern[:-3])
        elif "**" in pattern:
            head, _, tail = pattern.partition("/**/")
            found |= {p for p in tree.files if p.startswith(head + "/") and fnmatch.fnmatchcase(p.rsplit("/", 1)[-1], tail)}
        else:
            found |= tree.match(pattern)
    prelude = closure(tree, {PRELUDE}) if PRELUDE in tree.set else set()
    return found | prelude


def gates(tree):
    return [p for p in tree.files if any(fnmatch.fnmatchcase(p, g) for g in GATE_GLOBS)]


def inputs(tree, gate, hosted_files=None):
    reads = closure(tree, {gate})
    return reads | (hosted_files if hosted_files is not None else hosted(tree))


def changed(base, head):
    """The paths a range changed, both names of a rename."""
    command = ["git", "diff", "--name-status", "-z", "-M", base] + ([head] if head else [])
    out = subprocess.run(command, cwd=ROOT, capture_output=True, check=True).stdout.decode("utf-8", "surrogateescape")
    fields = [f for f in out.split("\0") if f]
    paths = set()
    i = 0
    while i < len(fields):
        status = fields[i]
        count = 2 if status[0] in "RC" else 1
        paths.update(fields[i + 1:i + 1 + count])
        i += 1 + count
    if head is None:
        extra = subprocess.run(["git", "ls-files", "-z", "--others", "--exclude-standard"], cwd=ROOT, capture_output=True,
                               check=True).stdout.decode("utf-8", "surrogateescape").split("\0")
        paths.update(p for p in extra if p)
    return paths


def affected(base, head=None):
    """(gates, why): the gates a change from BASE to HEAD can affect, each with the first changed path it reads."""
    paths = changed(base, head)
    trees = [Tree(base), Tree(head)]
    chosen = {}
    for tree in trees:
        host = hosted(tree)
        for gate in gates(tree):
            if gate in chosen:
                continue
            reads = inputs(tree, gate, host)
            hit = sorted(paths & reads)
            if gate in paths:
                hit = [gate] + hit
            if hit:
                chosen[gate] = hit[0]
    return chosen, paths


def cover(gate, records, rev=None):
    """The files hosted builds read, under this repository, that the gate's inputs do not hold."""
    tree = Tree(rev)
    reads = inputs(tree, gate)
    missing = set()
    for record in records:
        data = json.loads(Path(record).read_text())
        for path, kind, *_ in data["files"]:
            if kind != 1 or not path.startswith(str(ROOT) + "/"):
                continue
            rel = path[len(str(ROOT)) + 1:]
            if rel in tree.set and rel not in reads:
                missing.add(rel)
    return sorted(missing)


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    command, args = sys.argv[1], sys.argv[2:]
    if command == "affected" and 1 <= len(args) <= 2:
        chosen, paths = affected(args[0], args[1] if len(args) > 1 else None)
        for gate in sorted(chosen):
            print(f"{gate}\t{chosen[gate]}")
        print(f"# {len(chosen)} of {len(gates(Tree(args[1] if len(args) > 1 else None)))} gates; {len(paths)} paths changed",
              file=sys.stderr)
    elif command == "inputs" and 1 <= len(args) <= 2:
        tree = Tree(args[1] if len(args) > 1 else None)
        gate = args[0] if args[0] in tree.set else f"bench/{args[0]}.sh" if f"bench/{args[0]}.sh" in tree.set else args[0]
        for path in sorted(inputs(tree, gate)):
            print(path)
    elif command == "list" and len(args) <= 1:
        tree = Tree(args[0] if args else None)
        host = hosted(tree)
        for gate in gates(tree):
            print(f"{len(inputs(tree, gate, host)):6d}  {gate}")
    elif command == "cover" and len(args) >= 2:
        gate = args[0] if args[0].startswith("bench/") else f"bench/{args[0]}.sh"
        missing = cover(gate, args[1:])
        for path in missing:
            print(path)
        sys.exit(1 if missing else 0)
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
