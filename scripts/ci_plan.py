#!/usr/bin/env python3
"""Which jobs of .github/workflows/iyi.yml this run answers for.

    python3 scripts/ci_plan.py                      # in the workflow's `plan` job
    python3 scripts/ci_plan.py --event pull_request --files README.md bench/x.sh

A pull request runs the fast tier: the Linux build and the gates that answer in
minutes, plus the Windows binaries cross-compiled from it. Everything else - the
Windows, darwin and cursor shards, the samples round trip, the tarball - runs
for a push to master (the workflow's `on: push` names no other branch), a tag,
the nightly schedule and a manual dispatch. A pull
request does not stand in for those: a change that only the full set would
catch shows on master after the merge, and is reverted or fixed there.

The nightly run of a commit the full set already passed on master within
`RECHECK_AFTER` selects nothing: it would answer what the last run of that
commit answered, and it held the queue behind it - the third full run of one
unchanged master took 44 jobs while three pull requests waited. An unchanged
master is still run again once a week, for what moves under it: the runner
images, a tool installed at its latest. A run counts as a pass of the full
set when a job past the plan and the verdict succeeded in it: a nightly run
that selected nothing succeeds too, and counting it would move the week on
every night. If the runs cannot be asked about, the nightly run runs
everything.

Within a pull request the changed files narrow it further:

  - only docs (`*.md`, `doc/`, `editors/`): the docs gates, and the editor
    client's package when `editors/vscode/` changed;
  - only the compiler written in iyi, its tests, and bench files read by a
    job: those jobs and the docs gates;
  - anything under `.github/` or this script: the fast tier, and the jobs whose
    steps differ from the base branch's workflow. A change to how CI runs is
    proven by running what it changed, not by running everything; a change to
    this script or to the workflow's header runs the fast tier, which starts
    with `plan`. If the base workflow cannot be read, everything runs;
  - a stale-testing source, spec, observer or gate: the stale jobs on all
    three native platforms, in addition to the ordinary selection;
  - otherwise: the fast tier, plus every job that runs a changed bench file.

A job runs a bench file when one of its steps names it, or names a bench
script that runs, sources or finds it by a glob - followed as far as it goes,
so a job that runs `std_siblings.sh` runs every `std_*_exercise.sh` and what
they source. Only code is read: a name in a comment ran nothing, and was
once credited to whichever job the comment happened to sit in.

The declared `READ_BY` table adds jobs that read paths beyond the bench
scripts their steps reach. For a file under a bench directory, reach follows
only a reference to that directory or to a matching path within it.

A job is selected with the jobs it `needs`, so a selection never waits on a
skipped job, and with the rest of a job that was cut in two for time
(`HALVES`): a pull request that ran the whole job before the cut runs all of
it still. The selection is printed, and written to `$GITHUB_OUTPUT` as a
JSON list, `jobs=`, when that is set.
"""
import argparse
import fnmatch
import json
import os
import re
import sys
import urllib.request
from datetime import datetime, timedelta, timezone
from functools import lru_cache
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORKFLOW = ROOT / ".github" / "workflows" / "iyi.yml"
BENCH = ROOT / "bench"


@lru_cache(maxsize=1)
def tests_import_compiler():
    """Whether a language test imports the compiler written in iyi."""
    for path in (ROOT / "test").rglob("*.iyi"):
        with path.open(encoding="utf-8") as source:
            if any(line.startswith("import compiler/") for line in source):
                return True
    return False

# A file a step or a script names: a basename, after `bench/` or `bench\`
# where it has one. `*`, `${VAR}` and `$VAR` in it stand for any name, which
# is how `std_siblings.sh` finds the module exercises and `module_test.sh`
# names a module's test.
FILE_NAME = re.compile(r"((?:bench[/\\])?)([A-Za-z0-9_*${}]+\.(?:sh|py|iyi|eiy|cr|c|go|mjs))\b")
# What can run, build or read another file here: a script, and a program
# that reads its own template or fixture.
CALLER_SUFFIXES = (".sh", ".py", ".iyi", ".mjs")
VARIABLE = re.compile(r"\$\{[^}]*\}|\$[A-Za-z_][A-Za-z0-9_]*")

# The jobs a pull request runs whatever it touches. `docs` and `vscode` take
# seconds; the rest are the Linux build and what it feeds that finishes within
# the compiler specs' twenty-odd minutes.
FAST = ["build", "format", "iyi", "iyi-tests", "stale-rg3", "compiler-specs", "stdlib-specs", "targets",
        "cross-objects", "cross-run", "windows-probe", "windows-collector",
        "windows-runtime", "docs", "vscode"]

# The self-host gates compile and check the compiler written in iyi
# (`src/compiler/`), and the bench files and fixtures they read. A change to
# any of those selects all four host jobs and the Linux oracle producer.
SELFHOST = ["selfhost", "selfhost-ir-oracle", "selfhost-darwin", "selfhost-windows", "selfhost-linux-arm64",
            "selfhost-build-linux", "selfhost-build-windows"]

# The archives, each built by the iyi seed.lock names, and the bare machine one is installed on.
PACKAGES = ["binary", "linux-arm64-package", "darwin-package", "windows-package", "clean-room"]

# Selecting the Windows shards used to select the Linux shards through `needs`.
# Keep that coverage without making Windows wait for the shards, and select
# the oracle whenever the Linux shards are selected.
SELECT_WITH = {"selfhost-windows": ["selfhost"], "selfhost": ["selfhost-ir-oracle"]}

# These paths select their declared readers rather than the whole fast tier.
# The planner exercise checks those declarations against the jobs and scripts.
PORT_ONLY = {
    "the compiler written in iyi": lambda p: p.startswith("src/compiler/") and p.endswith((".iyi", ".ir")),
    "iyi's own tests": lambda p: p.startswith("test/"),
}

# These jobs read paths beyond the bench scripts their steps reach.
READ_BY = [
    ("a .cr or .iyi file, which the formatter checks", lambda p: p.endswith((".cr", ".iyi")), ["format"]),
    ("the compiler written in iyi", PORT_ONLY["the compiler written in iyi"], SELFHOST),
    ("the port's wasm32 back end, whose modules run where wasi-sdk and wasmtime are",
     lambda p: p.startswith("src/compiler/native/wasm/") or p.startswith("src/compiler/native/link/wasi_")
     or (p.startswith("src/compiler/native/rt/") and ("wasi" in p or "wasm32" in p or "host" in p))
     or p in ("src/compiler/command/sandbox.iyi", "src/compiler/lower/c_abi.iyi", "src/compiler/lower/proc_cast.iyi"),
     ["wasi-run", "wasm32-collector", "wasm-freestanding"]),
    ("a self-host path, read by the self-host gates", lambda p: is_selfhost(p), SELFHOST),
    ("this script, which bench/selfhost_formatter_compare.py imports", lambda p: p == "scripts/ci_plan.py", SELFHOST),
    ("what an archive is built, packaged and installed with",
     lambda p: p in ("Makefile", "Makefile.win", "seed.lock", "install.sh", "install.ps1", "src/IYI_VERSION")
     or p.startswith(("tools/iyi-fetch/", "tools/iyi-perf/", "scripts/seed", "scripts/stage", "scripts/package-")), PACKAGES),
    ("the compiler written in iyi, which the seed has to build", PORT_ONLY["the compiler written in iyi"], ["binary"]),
    ("iyi's own tests, read by the hosted test job", PORT_ONLY["iyi's own tests"], ["iyi-tests"]),
    ("compiler sources imported by an iyi test",
     lambda p: PORT_ONLY["the compiler written in iyi"](p) and tests_import_compiler(), ["iyi-tests"]),
    ("the compiler written in iyi, the prelude, the library and iyi's tests, which the self-built tool compiles",
     lambda p: (p.startswith(("src/compiler/", "src/iyi/", "src/std/")) and p.endswith((".iyi", ".ir")))
     or p.startswith("test/") or re.fullmatch(r"bench/std_\w+_test\.iyi", p) is not None,
     ["selfbuilt"]),
]

# Changes to a stale input must exercise the same acceptance, gates and
# fresh-runner audit on each native platform, even for a bench-only PR.
STALE_JOBS = {
    "iyi", "compiler-specs", "stale-rg3", "stale-callpath", "stale-equivalence", "stale-fresh",
    "stale-darwin", "stale-darwin-gates", "stale-darwin-fresh",
    "stale-windows", "stale-windows-gates", "stale-windows-fresh",
}
STALE_FILES = {
    "src/compiler/iyi/semantic/effects.cr",
    "src/compiler/iyi/semantic/observers.cr",
    "src/compiler/iyi/build_inputs.cr",
    "src/compiler/iyi/command/test.cr",
    "src/std/observe.iyi",
}
STALE_PREFIXES = ("src/compiler/iyi/stale/", "spec/compiler/stale/", "bench/stale_")

# Not selected by this script: `plan` is the script, `result` reads every
# selected job's outcome, and `release` gates itself on a `v*` tag.
NOT_PLANNED = {"plan", "result", "release"}

# One job's steps cut into jobs that run side by side, because one runner
# took too long for all of them: a selection that takes one takes them all.
HALVES = [{"samples", "samples-surfaces"}]

FULL_EVENTS = {"push", "schedule", "workflow_dispatch"}

# How long a commit's passing full run stands for it at night.
RECHECK_AFTER = timedelta(days=7)


def parse_jobs(text):
    """Each job's id, the ids it needs, and its block of the workflow."""
    jobs = {}
    lines = text.splitlines()
    try:
        first = lines.index("jobs:") + 1
    except ValueError:
        sys.exit("ci_plan: no top-level `jobs:` in the workflow")
    current = None
    for line in lines[first:]:
        header = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", line)
        if header:
            current = header.group(1)
            jobs[current] = {"needs": [], "text": []}
        elif current:
            jobs[current]["text"].append(line)
    for job in jobs.values():
        block = "\n".join(job["text"])
        job["text"] = block
        found = re.search(r"^    needs:[ \t]*(.*?)$", block, re.M)
        if not found:
            continue
        value = found.group(1).strip()
        if value.startswith("["):
            # A flow list may wrap: read on to its closing bracket.
            rest = block[found.start(1):]
            value = rest[:rest.index("]") + 1]
            job["needs"] = [n.strip() for n in value.strip("[]").split(",") if n.strip()]
        elif value:
            job["needs"] = [value]
        else:
            after = block[found.end():].splitlines()[1:]
            for item in after:
                listed = re.match(r"^      - ([A-Za-z0-9_-]+)\s*$", item)
                if not listed:
                    break
                job["needs"].append(listed.group(1))
    return jobs


def pull_request_files(event_path, token, repository):
    with open(event_path, encoding="utf-8") as f:
        number = json.load(f)["pull_request"]["number"]
    files = []
    for page in range(1, 31):  # the API stops at 3000 files
        url = (f"https://api.github.com/repos/{repository}/pulls/{number}"
               f"/files?per_page=100&page={page}")
        request = urllib.request.Request(url, headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.github+json",
        })
        with urllib.request.urlopen(request, timeout=30) as response:
            batch = json.load(response)
        files += [entry["filename"] for entry in batch]
        # A rename's old name was changed too: a moved gate still ran there.
        files += [entry["previous_filename"] for entry in batch if entry.get("previous_filename")]
        if len(batch) < 100:
            return files
    # Past the API's limit the list is not the change: run everything.
    return None


def github_get(url, token):
    request = urllib.request.Request(url, headers={
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github+json",
    })
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)


def job_title(job_id, jobs):
    """The name a job's runs carry: its `name:`, or its id without one."""
    found = re.search(r'^    name:\s*"?([^"\n]*?)"?\s*$', jobs[job_id]["text"], re.M)
    return found.group(1) if found else job_id


def last_full_pass(runs, ran):
    """When the newest of *runs* that ran the full set was made, or None: an
    event that runs it, and *ran(run)* - a job past the plan and the verdict
    that succeeded. A nightly run that selected nothing succeeds as well, and
    counted as a pass it moved the week on every night, so an unchanged
    master would never have been run again."""
    for run in sorted(runs, key=lambda run: run["created_at"], reverse=True):
        if run["event"] in FULL_EVENTS and ran(run):
            return datetime.fromisoformat(run["created_at"].replace("Z", "+00:00"))
    return None


def full_set_passed(sha, token, repository, bookkeeping):
    """When the full set last passed on master at *sha*. *bookkeeping* is the
    names of the jobs every run has, which say nothing about what ran."""
    actions = f"https://api.github.com/repos/{repository}/actions"
    runs = github_get(f"{actions}/workflows/iyi.yml/runs?branch=master&head_sha={sha}&status=success&per_page=50",
                      token)["workflow_runs"]

    def ran(run):
        jobs = github_get(f"{actions}/runs/{run['id']}/jobs?per_page=100", token)["jobs"]
        return any(job["conclusion"] == "success" and job["name"] not in bookkeeping for job in jobs)

    return last_full_pass(runs, ran)


def is_doc(path):
    # The guide's pages are compiled into both compilers, so a change to one is a change to the source.
    if path.startswith("src/compiler/command/guide/"):
        return False
    return path.endswith(".md") or path.startswith(("doc/", "editors/"))


def is_selfhost(path):
    return ((path.startswith("src/compiler/") and path.endswith((".iyi", ".ir")))
            or path.startswith(("bench/selfhost_", "bench/native_", "bench/macro_", "bench/fixtures/"))
            or path in ("bench/lib/host.sh", "bench/lib/native_pe.sh", "scripts/selfhost_hosted.sh"))


def is_stale(path):
    return path in STALE_FILES or path.startswith(STALE_PREFIXES)


def code(text):
    """*text* without its whole-line comments, in YAML, shell and Python alike."""
    return "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("#"))


def named_files(text, names):
    """The files of *names* that *text*'s code names, a glob or a variable in
    a name standing for any. A name that is nothing but a wildcard counts only
    after `bench/`: `"$WORK"/*.iyi` is a scratch directory, `bench\\*.iyi` is
    every program here."""
    found = set()
    for prefix, written in FILE_NAME.findall(code(text)):
        pattern = VARIABLE.sub("*", written)
        if not pattern.rsplit(".", 1)[0].strip("*") and not prefix:
            continue
        found.update(fnmatch.filter(names, pattern))
    return found


def bench_texts(directory=BENCH):
    """Each file directly under bench/, by name, with its text."""
    return {path.name: path.read_text(encoding="utf-8", errors="ignore")
            for path in directory.iterdir() if path.is_file()}


class Reach:
    """Who runs what: for each bench file the scripts whose code names it -
    what runs it, sources it or finds it by a glob - and for each job the
    bench files its steps name. Read once; a plan asks it once per file."""

    def __init__(self, jobs, bench):
        self.bench = bench
        names = list(bench)
        self.scripts = {name: code(text) for name, text in bench.items()
                        if name.endswith(CALLER_SUFFIXES)}
        self.called_by = {}
        for name, text in self.scripts.items():
            for callee in named_files(text, names) - {name}:
                self.called_by.setdefault(callee, set()).add(name)
        self.jobs = {name: code(job["text"]) for name, job in jobs.items() if name not in NOT_PLANNED}
        self.job_files = {name: named_files(text, names) for name, text in self.jobs.items()}

    def running_jobs(self, path):
        """The jobs whose steps or scripts reach `bench/...` *path*.

        A nested file is reached by a reference to its directory or a matching
        path within that directory, then by the callers of that reference. A
        reference is `bench/<directory>` as written, or the directory's name in
        quotes on a line that builds a path from the script's own place or from
        `bench` (`Path(__file__).resolve().parent / "build_speed"`,
        `ROOT / "bench" / "build_speed" / "hello.go"`), or a Python import out
        of it (`from build_speed.rows import ROWS`). What such a line puts
        after the name is not read, so it reaches every file in the directory.
        """
        parts = path.split("/")
        nested = None
        if len(parts) == 2 and parts[1] in self.bench:
            start = {parts[1]}
        else:
            directory = re.compile(
                rf"(?<![A-Za-z0-9_])bench[/\\]{re.escape(parts[1])}(?![A-Za-z0-9_.-])"
                r"(?:[/\\]([A-Za-z0-9_*${}./\\-]+))?"
            )
            rest = "/".join(parts[2:])
            from_parts = re.compile(
                rf"""(?:__file__|["']bench["'])[^\n]*["']{re.escape(parts[1])}["']|^[ \t]*from {re.escape(parts[1])}\.""", re.M
            )

            def nested(text):
                if from_parts.search(text):
                    return True
                for match in directory.finditer(text):
                    token = match.group(1)
                    if token is None:
                        return True
                    pattern = VARIABLE.sub("*", token.replace("\\", "/"))
                    if fnmatch.fnmatchcase(rest, pattern) or fnmatch.fnmatchcase(parts[2], pattern):
                        return True
                return False

            start = {name for name, text in self.scripts.items() if nested(text)}
        reached = set(start)
        pending = list(start)
        while pending:
            for caller in self.called_by.get(pending.pop(), ()):
                if caller not in reached:
                    reached.add(caller)
                    pending.append(caller)
        return {name for name, files in self.job_files.items()
                if files & reached or (nested is not None and nested(self.jobs[name]))}


def close_over_needs(jobs, selected):
    for halves in HALVES:
        if selected & halves:
            selected |= halves
    pending = list(selected)
    while pending:
        job = pending.pop()
        for need in jobs[job]["needs"] + SELECT_WITH.get(job, []):
            if need not in selected and need not in NOT_PLANNED:
                selected.add(need)
                pending.append(need)
    return selected


def only_selection(jobs, only):
    """A partial dispatch: the jobs it names and the jobs they `needs`, no more (SELECT_WITH is how a pull request keeps
    coverage; a diagnostic run of one Windows shard does not want the Linux shards)."""
    selected = set(only)
    pending = list(selected)
    while pending:
        for need in jobs[pending.pop()]["needs"]:
            if need not in selected and need not in NOT_PLANNED:
                selected.add(need)
                pending.append(need)
    return selected, f"PARTIAL dispatch: only {', '.join(only)} and the jobs they need"


def darwin_jobs(jobs):
    """The jobs that run where the plan puts darwin's, and nowhere else: what a dispatch with darwin_label runs when it names
    no jobs. A job whose matrix names the other hosts' runners (`selfbuilt`) is not one."""
    return sorted(name for name, job in jobs.items()
                  if "needs.plan.outputs.darwin_" in job["text"] and "runs-on: ${{ matrix.runner ||" not in job["text"])


def touches_ci(files):
    return any(f.startswith(".github/") or f == "scripts/ci_plan.py" for f in files)


def base_workflow(event_path, token, repository):
    """The workflow as the pull request's base commit has it, or None."""
    if not (event_path and token and repository):
        return None
    try:
        with open(event_path, encoding="utf-8") as f:
            base = json.load(f)["pull_request"]["base"]["sha"]
    except (KeyError, OSError, ValueError):
        return None
    url = f"https://api.github.com/repos/{repository}/contents/.github/workflows/iyi.yml?ref={base}"
    request = urllib.request.Request(url, headers={
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github.raw+json",
    })
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            return response.read().decode("utf-8")
    except OSError:
        return None


def changed_ci_jobs(jobs, base_text):
    """The jobs that are new in this workflow or whose code differs from the
    base workflow's, a comment aside; None when the base workflow is unknown.
    A change to the workflow's header (`on:`, `env:`, `concurrency:`) or to
    this script adds no job: it runs the fast tier, which starts with `plan`."""
    if base_text is None:
        return None
    base = parse_jobs(base_text)
    return {name for name, job in jobs.items()
            if name not in NOT_PLANNED and (name not in base or code(base[name]["text"]) != code(job["text"]))}


def plan(jobs, event, ref, files, bench, ci_jobs=None):
    """The selected job ids and the reason, in one sentence."""
    tests_import_compiler.cache_clear()
    every = {name for name in jobs if name not in NOT_PLANNED}
    if event == "push" and ref.startswith("refs/tags/editor-v"):
        return {"vscode"}, "an editor client tag publishes the client and nothing else"
    if event in FULL_EVENTS:
        return every, f"`{event}` runs the full set"
    if event != "pull_request":
        sys.exit(f"ci_plan: no tier for the event `{event}`")
    if files is None:
        return every, "the pull request changes more files than the API lists"
    ci_change = touches_ci(files)
    if ci_change and ci_jobs is None:
        return every, "the change is to CI itself, and the base branch's workflow could not be read"

    code_files = [f for f in files if not is_doc(f)]
    selected = {"docs"}
    if ci_change:
        selected |= set(FAST) | ci_jobs
    if any(is_stale(f) for f in files):
        selected |= STALE_JOBS
    if any(f.startswith("editors/vscode/") for f in files):
        selected.add("vscode")
    if not code_files:
        return close_over_needs(jobs, selected), "only docs changed"

    changed_bench = [f for f in code_files if f.startswith("bench/")]
    std_drivers = []
    for path in code_files:
        if path.startswith("src/std/") and path.endswith(".iyi"):
            module = path[len("src/std/"):-len(".iyi")]
            if not module or "/" in module:
                continue
            driver = f"std_{module}_exercise.sh" if module not in ("format", "socket") else f"{module}_exercise.sh"
            if driver in bench:
                std_drivers.append("bench/" + driver)
    helper_gates = [gate for helper, gate in (("tools/iyi-fetch/", "bench/fetch_helper.sh"),
                                              ("tools/iyi-perf/", "bench/perf_exercise.sh"))
                    if any(f.startswith(helper) for f in code_files)]
    reach = Reach(jobs, bench) if changed_bench or helper_gates or std_drivers else None
    running = {f: reach.running_jobs(f) for f in changed_bench}
    for found in running.values():
        selected |= found
    for gate in helper_gates:
        selected |= reach.running_jobs(gate)
    for driver in std_drivers:
        selected |= reach.running_jobs(driver)
    for path in code_files:
        for _, matches, readers in READ_BY:
            if matches(path):
                present = {name for name in readers if name in jobs}
                selected |= present
                if path in running:
                    # Formatting alone does not run a bench file, so an otherwise
                    # unknown bench input still selects the fast tier.
                    running[path] |= present - {"format"}
    selfhost = any(is_selfhost(f) for f in code_files)
    if (all(f.startswith("bench/") or any(matches(f) for matches in PORT_ONLY.values()) for f in code_files)
            and all(running.values())):
        return close_over_needs(jobs, selected), (
            "only the compiler written in iyi, iyi's tests and bench files changed, each read by a job"
        )
    selected |= set(FAST)
    reason = "the fast tier, and the jobs that run a changed bench file"
    if selfhost:
        reason = "the fast tier, the self-host gates, and the jobs that run a changed bench file"
    return close_over_needs(jobs, selected), reason


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--event", default=os.environ.get("GITHUB_EVENT_NAME"))
    parser.add_argument("--ref", default=os.environ.get("GITHUB_REF", ""))
    parser.add_argument("--files", nargs="*", help="the changed files, instead of asking the API")
    parser.add_argument("--sha", default=os.environ.get("GITHUB_SHA", ""), help="the commit a scheduled run tests")
    parser.add_argument("--base-workflow", help="the base branch's workflow file, instead of asking the API")
    args = parser.parse_args()
    if not args.event:
        sys.exit("ci_plan: no event: pass --event or run under GitHub Actions")

    jobs = parse_jobs(WORKFLOW.read_text(encoding="utf-8"))
    missing = [name for name in FAST + sorted(set().union(*HALVES)) if name not in jobs]
    if missing:
        sys.exit(f"ci_plan: FAST or HALVES names jobs the workflow does not have: {', '.join(missing)}")
    missing = [name for name in SELFHOST if name not in jobs]
    if missing:
        sys.exit(f"ci_plan: SELFHOST names jobs the workflow does not have: {', '.join(missing)}")
    missing = sorted({name for _, _, readers in READ_BY for name in readers if name not in jobs})
    if missing:
        sys.exit(f"ci_plan: READ_BY names jobs the workflow does not have: {', '.join(missing)}")
    # `result` is the one check a ruleset requires, so a job it does not
    # need could fail and still let a change through.
    unread = sorted(set(jobs) - NOT_PLANNED - set(jobs["result"]["needs"]))
    if unread:
        sys.exit(f"ci_plan: `result` does not need {', '.join(unread)}")

    files = args.files
    if files is None and args.event == "pull_request":
        files = pull_request_files(os.environ["GITHUB_EVENT_PATH"], os.environ["GITHUB_TOKEN"],
                                   os.environ["GITHUB_REPOSITORY"])

    ci_jobs = None
    if args.event == "pull_request" and files is not None and touches_ci(files):
        if args.base_workflow:
            base_text = Path(args.base_workflow).read_text(encoding="utf-8")
        else:
            base_text = base_workflow(os.environ.get("GITHUB_EVENT_PATH"), os.environ.get("GITHUB_TOKEN"),
                                      os.environ.get("GITHUB_REPOSITORY"))
        ci_jobs = changed_ci_jobs(jobs, base_text)

    only = [name.strip() for name in os.environ.get("CI_ONLY_JOBS", "").split(",") if name.strip()]
    label = os.environ.get("CI_DARWIN_LABEL", "")
    if (only or label) and args.event != "workflow_dispatch":
        sys.exit("ci_plan: CI_ONLY_JOBS and CI_DARWIN_LABEL are for a manual dispatch")
    if label:
        # The workflow writes it into the JSON a job's `runs-on` is read from.
        if not re.fullmatch(r"[A-Za-z0-9._-]+", label):
            sys.exit(f"ci_plan: darwin_label is no runner's label: {label!r}")
        if label.lower().startswith("macos"):
            sys.exit(f"ci_plan: {label} is GitHub's runner: darwin_label is for a Mac of the project")
        # The input is for a Mac of the project's own; GitHub's have darwin_github_hosted, which the owner alone decides on.
        if re.match(r"(macos|ubuntu|windows)-", label, re.IGNORECASE):
            sys.exit(f"ci_plan: darwin_label names a machine of GitHub's: {label!r}")
        only = only or darwin_jobs(jobs)
    if only:
        unknown = [name for name in only if name not in jobs or name in NOT_PLANNED]
        if unknown:
            sys.exit(f"ci_plan: only_jobs names jobs the workflow does not plan: {', '.join(unknown)}")
        selected, reason = only_selection(jobs, only)
        if label:
            reason += f", darwin on {label}"
    else:
        selected, reason = plan(jobs, args.event, args.ref, files, bench_texts(), ci_jobs)
    if ci_jobs is not None:
        reason += f"; {len(ci_jobs)} jobs differ from the base branch's workflow"
    if args.event == "schedule":
        try:
            bookkeeping = {job_title("plan", jobs), job_title("result", jobs)}
            passed = full_set_passed(args.sha, os.environ["GITHUB_TOKEN"], os.environ["GITHUB_REPOSITORY"], bookkeeping)
        except (KeyError, OSError, ValueError) as error:
            passed = None
            print(f"ci_plan: could not ask whether {args.sha[:9]} passed already ({error}), so it runs")
        if passed is not None:
            age = datetime.now(timezone.utc) - passed
            if age < RECHECK_AFTER:
                hours = int(age.total_seconds() // 3600)
                selected, reason = set(), (f"{args.sha[:9]} passed the full set on master {hours} hours ago, "
                                           f"and a nightly run of it waits until that is {RECHECK_AFTER.days} days")
    ordered = sorted(selected)
    print(f"{reason}: {len(ordered)} of {len(jobs) - len(NOT_PLANNED)} jobs")
    for name in ordered:
        print(f"  {name}")
    skipped = sorted(set(jobs) - selected - NOT_PLANNED)
    if skipped:
        print(f"skipped: {', '.join(skipped)}")

    output = os.environ.get("GITHUB_OUTPUT")
    if output:
        with open(output, "a", encoding="utf-8") as f:
            f.write(f"jobs={json.dumps(ordered)}\n")
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as f:
            f.write(f"**{reason}**: {len(ordered)} jobs\n\n")
            f.write("".join(f"- `{name}`\n" for name in ordered))
            if skipped:
                f.write(f"\nSkipped: {', '.join(f'`{n}`' for n in skipped)}\n")


if __name__ == "__main__":
    main()
