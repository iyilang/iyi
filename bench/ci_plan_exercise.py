#!/usr/bin/env python3
"""`scripts/ci_plan.py` picks the jobs that run what a pull request changed.

    python3 bench/ci_plan_exercise.py [path/to/ci_plan.py]

The planner decides what a pull request is tested by, and it was tested by
nothing. It credited a gate to a job because the gate's name sat in a
comment, so a pull request that changed only `bench/std_tls_exercise.sh`
ran `windows-std-platforms` - which never runs it - and passed. And it did
not see a gate another script runs: 483 of the 590 files under bench/ were
run by no job it knew of, so a change to a module exercise ran none of them.

Four parts. The first runs the planner as CI does, on this tree, and names
the jobs each change must and must not select. It takes the planner's path,
so it can be pointed at an older one: the planner before this fix fails the
first three checks, and has no `Reach` for the second part. The second
builds a workflow and a bench directory of its own, for the shapes this tree
only has one of: a sourced helper, a glob, a variable in a name, a program's
template, a scratch glob that must not reach everything, a name in a
comment above the next job. The third holds `bench/gates_reachable.py`'s
stricter reading - what a line *runs*, not what it names - to a command, a
comment, a message, a `$( )` in quotes, a loop, a function and Python's
strings, reads and subprocesses.

The fourth holds the self-host gates' shard deal to the same standard. Each
self-host job must run the shards of the count the driver deals, and
`bench/selfhost_gates.sh --list` must put every gate on disk in exactly one
shard. A deal that drops a gate or puts one in two is refused by the same
check. It runs no gate.
"""
import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PLANNER = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "scripts" / "ci_plan.py"

failures = []


def check(what, holds, evidence=""):
    print(f"  {'ok' if holds else 'FAIL'}: {what}")
    if not holds:
        failures.append(what)
        if evidence:
            print("    " + str(evidence).replace("\n", "\n    "))


def planned(*files, base=None):
    """The reason and the selected jobs, from the planner's own command line. *base* is the base
    branch's workflow; with none, and none of CI's credentials in the environment, it cannot be read."""
    command = [sys.executable, str(PLANNER), "--event", "pull_request", "--files", *files]
    if base is not None:
        command += ["--base-workflow", str(base)]
    env = {k: v for k, v in os.environ.items() if k not in ("GITHUB_EVENT_PATH", "GITHUB_TOKEN", "GITHUB_REPOSITORY")}
    ran = subprocess.run(command, cwd=ROOT, capture_output=True, text=True, encoding="utf-8", env=env)
    lines = ran.stdout.splitlines()
    if ran.returncode != 0 or not lines:
        return f"exit {ran.returncode}: {ran.stderr.strip()}", set()
    return lines[0], {line.strip() for line in lines[1:] if line.startswith("  ")}


def dispatched(only="", label=""):
    """The reason and the selected jobs of a manual dispatch, whose `only_jobs` input is CI_ONLY_JOBS and whose
    `darwin_label` is CI_DARWIN_LABEL."""
    env = {k: v for k, v in os.environ.items() if k not in ("GITHUB_EVENT_PATH", "GITHUB_TOKEN", "GITHUB_REPOSITORY")}
    env["CI_ONLY_JOBS"] = only
    env["CI_DARWIN_LABEL"] = label
    ran = subprocess.run([sys.executable, str(PLANNER), "--event", "workflow_dispatch"], cwd=ROOT, capture_output=True,
                         text=True, encoding="utf-8", env=env)
    lines = ran.stdout.splitlines()
    if ran.returncode != 0 or not lines:
        return f"exit {ran.returncode}: {ran.stderr.strip()}", set()
    return lines[0], {line.strip() for line in lines[1:] if line.startswith("  ")}


print("== this tree, as CI plans it")

reason, jobs = dispatched()
check("a dispatch with no only_jobs runs the full set, as before", reason.startswith("`workflow_dispatch` runs the full set"),
      f"{reason}: {len(jobs)} jobs")
reason, jobs = dispatched("selfhost-windows")
check("a dispatch of only_jobs runs those jobs and what they need, and says it is partial",
      reason.startswith("PARTIAL dispatch: only selfhost-windows") and jobs == {"selfhost-windows", "selfhost-ir-oracle", "build", "selfhost-build-windows"},
      f"{reason}: {sorted(jobs)}")
reason, jobs = dispatched("no-such-job")
check("an only_jobs name the workflow does not plan is refused", reason.startswith("exit 1") and not jobs, reason)
reason, jobs = dispatched(label="a-mac")
check("a dispatch with a darwin_label runs every darwin job and nothing else, and says it is partial",
      reason.startswith("PARTIAL dispatch") and "darwin on a-mac" in reason
      and jobs == {"darwin", "darwin-build", "darwin-heap22", "darwin-package", "darwin-std", "darwin-std-siblings",
                   "selfhost-darwin", "stale-darwin", "stale-darwin-fresh", "stale-darwin-gates"},
      f"{reason}: {sorted(jobs)}")
reason, jobs = dispatched("darwin-heap22", "a-mac")
check("and only the jobs it names when it names some", jobs == {"darwin-heap22"}, f"{reason}: {sorted(jobs)}")
reason, jobs = dispatched(label='x"]')
check("a darwin_label that is no label is refused", reason.startswith("exit 1") and not jobs, reason)
reason, jobs = dispatched(label="macos-15")
check("a darwin_label of GitHub's own runners is refused", reason.startswith("exit 1") and not jobs, reason)
for hosted in ("macos-15", "macOS-latest"):
    reason, jobs = dispatched("darwin-heap22", hosted)
    check(f"a darwin_label that names GitHub's machines is refused ({hosted})", reason.startswith("exit 1") and not jobs, reason)

reason, jobs = planned("bench/std_tls_exercise.sh")
check("a module exercise selects the jobs that run every sibling",
      {"std-siblings", "windows-std-siblings", "darwin-std-siblings"} <= jobs, f"{reason}: {sorted(jobs)}")
check("and not the job that only mentions it in a comment",
      "windows-std-platforms" not in jobs, f"{reason}: {sorted(jobs)}")

reason, jobs = planned("bench/std_base64_exercise.sh")
check("an exercise no step names is still run, through the siblings",
      "std-siblings" in jobs and reason.startswith("only the compiler written in iyi"), f"{reason}: {sorted(jobs)}")

reason, jobs = planned("bench/panics.sh")
check("a gate a job runs selects that job", "windows-native" in jobs, f"{reason}: {sorted(jobs)}")
check("and both halves of the samples job, whichever half runs it",
      {"samples", "samples-surfaces"} <= jobs, f"{reason}: {sorted(jobs)}")
reason, jobs = planned("bench/lsp_soak.py")
check("the other half's gate selects both halves too",
      {"samples", "samples-surfaces"} <= jobs, f"{reason}: {sorted(jobs)}")

# Split the names so this planner test does not claim to run the files.
for name in ("wasm_browser", "wasm_node", "wasm_freestanding_exercise"):
    reason, jobs = planned("bench/" + name + ".mjs")
    check(f"{name}.mjs selects the freestanding wasm job",
          "wasm-freestanding" in jobs, f"{reason}: {sorted(jobs)}")

reason, jobs = planned("bench/" + "std_tls_exercise" + ".sh")
check("an unrelated exercise does not select freestanding wasm",
      "wasm-freestanding" not in jobs, f"{reason}: {sorted(jobs)}")

reason, jobs = planned("tools/iyi-fetch/" + "fetch.iyi")
check("the fetch helper selects its exercising jobs",
      {"samples-surfaces", "samples", "darwin"} <= jobs, f"{reason}: {sorted(jobs)}")

reason, jobs = planned("tools/iyi-perf/" + "perf.iyi")
check("iyi perf selects its gate's jobs and the packages that carry it",
      {"samples", "darwin", "windows-native-gates", "binary", "darwin-package", "windows-package"} <= jobs,
      f"{reason}: {sorted(jobs)}")

# Spelled in two pieces: this file runs in the docs job, and a name written
# whole in its code would be a file the docs job runs.
reason, jobs = planned("bench/" + "share_count" + ".cr")
check("a file nothing runs falls back to the fast tier",
      reason.startswith("the fast tier") and "compiler-specs" in jobs, f"{reason}: {sorted(jobs)}")

reason, jobs = planned("README.md")
check("a doc selects the docs gates alone", jobs == {"docs"}, f"{reason}: {sorted(jobs)}")

workflow_text = (ROOT / ".github" / "workflows" / "iyi.yml").read_text(encoding="utf-8")
with tempfile.TemporaryDirectory() as scratch:
    same = Path(scratch) / "same.yml"
    same.write_text(workflow_text, encoding="utf-8")
    reason, jobs = planned(".github/workflows/iyi.yml", base=same)
    check("a change to CI that edits no job runs the fast tier, and no darwin job",
          reason.startswith("the fast tier") and "compiler-specs" in jobs and not any(j.startswith("darwin") for j in jobs),
          f"{reason}: {sorted(jobs)}")
    edited = Path(scratch) / "edited.yml"
    edited.write_text(workflow_text.replace("\n  darwin:\n", "\n  darwin:\n    env: {BASE: x}\n", 1), encoding="utf-8")
    reason, jobs = planned(".github/workflows/iyi.yml", base=edited)
    check("a job the change edits runs with it, and the jobs it needs", "darwin" in jobs and "compiler-specs" in jobs,
          f"{reason}: {sorted(jobs)}")
reason, jobs = planned(".github/workflows/iyi.yml")
check("a change to CI whose base workflow cannot be read runs everything",
      reason.startswith("the change is to CI itself") and "darwin" in jobs, f"{reason}: {sorted(jobs)}")

# Each compiler component change selects macOS, Linux and Windows.
for files, what in [
    (["src/compiler/compiler.iyi"], "a self-host compiler source"),
    (["bench/selfhost_lexer_exercise.sh"], "a self-host gate"),
    (["bench/selfhost_std_programs_exercise.sh"], "the stage-one standard library program gate"),
    (["bench/selfhost_std_programs.floor"], "the stage-one standard library program floor"),
    (["bench/native_elf_run.sh"], "the native Linux ELF execution gate"),
    (["bench/native_pe_exercise.sh"], "the native PE linker gate"),
    (["bench/native_win64_codegen_exercise.sh"], "the x86_64 Windows codegen gate"),
    (["bench/native_win64_eh_exercise.sh"], "the x86_64 Windows exception funclet gate"),
    (["bench/fixtures/native_win64_eh/eh_core.ir"], "the Windows exception funclet fixture"),
    (["bench/fixtures/native_win64_cg/win64_abi.ir"], "a Win64 conformance fixture"),
    (["src/compiler/native/amd64/win64.iyi"], "the Win64 frame of the native backend"),
    (["bench/lib/native_pe.sh"], "the helper the COFF and PE gates share"),
    (["src/compiler/native/rt/start_windows_x86_64.ir"], "the Windows start code"),
    (["bench/native_ir_exercise.sh"], "a native compiler gate"),
    (["bench/lib/host.sh"], "the shared test-host helper"),
    (["bench/fixtures/compile_stdout.iyi"], "a fixture the self-host gates read"),
    (["bench/selfhost_gates.sh", "src/compiler/syntax/lexer.iyi"], "a mixed change to the self-host gates and the compiler"),
    (["src/compiler/ir/builder.iyi"], "an IR compiler source"),
    (["bench/" + "native_ir" + "_exercise.sh"], "the native IR gate"),
    (["bench/" + "selfhost_ir_fold" + "_exercise.iyi"], "the IR folding exercise"),
    (["bench/fixtures/" + "ir/valid/everything.ir"], "an IR fixture"),
    (["bench/" + "native_codegen" + "_exercise.sh"], "the AArch64 codegen gate"),
    (["bench/" + "native_encode" + "_exercise.sh"], "the AArch64 encoder gate"),
    (["bench/" + "native_regalloc" + "_exercise.sh"], "the register allocator gate"),
    (["src/compiler/tools/native_cg.iyi"], "the native codegen driver"),
    (["bench/fixtures/native_cg/narrow_signext.ir"], "a restored narrow codegen fixture"),
    (["bench/fixtures/native_cg/rt_stub.c"], "the native runtime comparison stub"),
    (["src/compiler/native/rt/builtins.ir"], "the native IR runtime"),
    (["bench/macro_sites.py"], "the macro-site census the macro gate runs"),
    (["bench/macro_method_table.py"], "the macro method table check the macro gate runs"),
    (["bench/macro_sites.floor"], "the macro-site floor the macro gate reads"),
    (["README.md", "src/compiler/native/rt/builtins.ir"], "a mixed documentation and native IR change"),
]:
    reason, jobs = planned(*files)
    check(f"{what} selects all three hosts, the Linux oracle and native Linux arm64 execution",
          {"selfhost", "selfhost-ir-oracle", "selfhost-darwin", "selfhost-windows", "selfhost-linux-arm64"} <= jobs,
          f"{reason}: {sorted(jobs)}")

reason, jobs = planned("src/iyi/string.iyi")
check("an ordinary prelude change does not select component-only jobs",
      not {"selfhost", "selfhost-ir-oracle", "selfhost-darwin", "selfhost-windows", "selfhost-linux-arm64"} & jobs,
      f"{reason}: {sorted(jobs)}")

# Spelled in pieces, as above. The self-host driver finds its gates by two globs; when its check of
# bench/selfhost_gates.known spelled a row's script after `bench/`, every bench script read as a file it runs.
reason, jobs = planned("bench/" + "heap_codegen" + ".sh")
check("a gate the self-host driver does not run selects its own jobs and no self-host job",
      {"heap22", "darwin-heap22", "windows-heap22"} <= jobs
      and not {"selfhost", "selfhost-darwin", "selfhost-windows", "selfhost-linux-arm64"} & jobs,
      f"{reason}: {sorted(jobs)}")

# The stage-one samples gate runs wherever the self-host jobs run; a sample change alone does not select them.
for changed in ["samples/iyi/hello.iyi", "samples/iyi/calc/parser.iyi"]:
    reason, jobs = planned(changed)
    check(f"a change to {changed} does not select component-only jobs",
          not {"selfhost", "selfhost-ir-oracle", "selfhost-darwin", "selfhost-windows", "selfhost-linux-arm64"} & jobs,
          f"{reason}: {sorted(jobs)}")

reason, jobs = planned("test/language/x_test.iyi")
check("an iyi test change selects the hosted test job without self-host jobs",
      reason.startswith("only the compiler written in iyi") and {"iyi-tests", "format"} <= jobs
      and "iyi" not in jobs
      and not {"selfhost", "selfhost-ir-oracle", "selfhost-darwin", "selfhost-windows", "selfhost-linux-arm64"} & jobs,
      f"{reason}: {sorted(jobs)}")

# The parser gate already reads std exercises on master. This set holds the
# selection a change to one such exercise had before the program floor.
reason, jobs = planned("bench/" + "std_base32" + "_exercise.iyi")
std_exercise_before = {
    "build", "darwin", "darwin-build", "darwin-std", "darwin-std-siblings",
    "docs", "iyi", "samples", "samples-surfaces", "selfhost", "selfhost-darwin",
    "selfhost-ir-oracle", "selfhost-windows", "selfhost-build-linux", "selfhost-build-windows",
    "stale-callpath", "stale-darwin", "stale-darwin-fresh", "stale-darwin-gates", "stale-equivalence", "stale-fresh",
    "stale-rg3", "stale-windows", "stale-windows-fresh", "stale-windows-gates",
    "std", "std-platforms", "std-siblings", "windows-gates", "windows-native",
    "windows-native-gates", "windows-std", "windows-std-platforms", "windows-std-siblings",
}
check("a std exercise change selects what it selected before, and the formatter",
      jobs == std_exercise_before | {"format"}, f"{reason}: {sorted(jobs)}")

stale_jobs = {
    "iyi", "compiler-specs", "stale-rg3", "stale-callpath", "stale-equivalence", "stale-fresh",
    "stale-darwin", "stale-darwin-gates", "stale-darwin-fresh",
    "stale-windows", "stale-windows-gates", "stale-windows-fresh",
}
for changed in [
    "src/compiler/iyi/stale/check.cr",
    "src/compiler/iyi/semantic/effects.cr",
    "src/compiler/iyi/semantic/observers.cr",
    "src/compiler/iyi/build_inputs.cr",
    "src/compiler/iyi/command/test.cr",
    "src/std/observe.iyi",
    "spec/compiler/stale/check_spec.cr",
    "bench/" + "stale_" + "tests.sh",
]:
    reason, jobs = planned(changed)
    check(f"{changed} selects stale checks on all platforms",
          stale_jobs <= jobs, f"{reason}: {sorted(jobs)}")

reason, jobs = planned("src/compiler/iyi/parser.cr")
check("ordinary code selects RG3 without all native stale jobs",
      "stale-rg3" in jobs and "stale-windows" not in jobs, f"{reason}: {sorted(jobs)}")

print()
print("== a workflow and a bench directory of this exercise's own")

spec = importlib.util.spec_from_file_location("ci_plan_under_test", PLANNER)
planner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(planner)

# Execute the workflow's result command: selected jobs must have actually run.
actual_jobs = planner.parse_jobs((ROOT / ".github" / "workflows" / "iyi.yml").read_text(encoding="utf-8"))

# These rows hold the selection contract at the planner's command line.
fast_jobs = set(planner.FAST)
selfhost_jobs = set(planner.SELFHOST)
selfhost_plan = selfhost_jobs | {"build", "darwin-build", "docs"}
port_source_plan = selfhost_plan | {"selfbuilt"}
# The job with wasi-sdk and wasmtime runs a native gate of its own, of the tarball's compiler.
wasi_plan = {"wasi-run", "binary", "cross-objects"}
for label, files, expected in [
    ("A1: an iyi compiler source", ["src/compiler/semantic/main_visitor.iyi"],
     port_source_plan | {"binary", "format"} | ({"iyi-tests"} if planner.tests_import_compiler() else set())),
    ("A2: the native IR runtime", ["src/compiler/native/rt/builtins.ir"],
     port_source_plan | {"binary"} | ({"iyi-tests"} if planner.tests_import_compiler() else set())),
    ("A3: a self-host gate", ["bench/selfhost_parser_exercise.sh"], selfhost_plan),
    ("A4: the self-host weights", ["bench/selfhost_gates.weights"], selfhost_plan),
    ("A5: a native fixture", ["bench/fixtures/native_cg/narrow_signext.ir"], selfhost_plan | wasi_plan),
    # bench/debug_info.py takes its reader of DWARF from bench/lib, so what runs it reads that directory.
    ("A6: the host helper", ["bench/lib/host.sh"], port_source_plan | wasi_plan | {"samples", "samples-surfaces", "windows-gates"}),
    ("A16: the port's wasm32 linker", ["src/compiler/native/wasm/link.iyi"],
     port_source_plan | wasi_plan | {"format", "wasm32-collector", "wasm-freestanding"} | ({"iyi-tests"} if planner.tests_import_compiler() else set())),
    ("A7: an iyi test", ["test/language/x_test.iyi"], {"build", "docs", "format", "iyi-tests", "selfbuilt"}),
    ("A14: the moved test ledger", ["test/MOVED.tsv"], {"build", "docs", "iyi-tests", "selfbuilt"}),
    ("A15: test documentation", ["test/README.md"], {"docs"}),
]:
    reason, selected = planned(*files)
    check(f"{label} selects exactly its readers and their needs", selected == expected,
          f"{reason}: got {sorted(selected)}, expected {sorted(expected)}")

# The hosted test job reads port sources only when a test imports them.
with tempfile.TemporaryDirectory() as scratch:
    original_root = planner.ROOT
    try:
        planner.ROOT = Path(scratch)
        test_dir = planner.ROOT / "test" / "language"
        test_dir.mkdir(parents=True)
        test_file = test_dir / "probe.iyi"
        test_file.write_text("import std/box\n", encoding="utf-8")
        selected, _ = planner.plan(actual_jobs, "pull_request", "", ["src/compiler/probe.iyi"], {})
        check("a port source does not select hosted tests without a compiler import", "iyi-tests" not in selected)
        test_file.write_text("import compiler/semantic/types\n", encoding="utf-8")
        selected, _ = planner.plan(actual_jobs, "pull_request", "", ["src/compiler/probe.iyi"], {})
        check("a port source selects hosted tests when a test imports compiler", "iyi-tests" in selected)
    finally:
        planner.ROOT = original_root
        planner.tests_import_compiler.cache_clear()

# A path built from parts writes no `bench/<directory>`: bench/build_speed.py puts its
# own place and "build_speed" together to import generate_pair.py. A change to a file
# in that directory selects every job that runs the script.
build_speed_reason, build_speed_jobs = planned("bench/build_speed.py")
for nested_file in ["bench/build_speed/generate_pair.py", "bench/build_speed/hello.go"]:
    reason, selected = planned(nested_file)
    check(f"A13: {nested_file} selects every job that runs the script that builds its path from parts",
          bool(build_speed_jobs - {"docs"}) and build_speed_jobs <= selected,
          f"{reason}: got {sorted(selected)}; bench/build_speed.py is run by {sorted(build_speed_jobs)} ({build_speed_reason})")

for module, driver in [
    ("bool", "std_bool_exercise.sh"),
    ("tls", "std_tls_exercise.sh"),
    ("format", "format_exercise.sh"),
    ("socket", "socket_exercise.sh"),
]:
    driver_reason, driver_jobs = planned("bench/" + driver)
    reason, selected = planned(f"src/std/{module}.iyi")
    expected = fast_jobs | driver_jobs | {"selfbuilt"}
    check(f"std {module}: a module selects its exercise's jobs and the fast tier",
          selected == expected, f"{reason}: got {sorted(selected)}, expected {sorted(expected)}; {driver_reason}")
reason, selected = planned("bench/std_docs.py")
check("the documentation checker selects the job that runs its examples, not the language tests",
      "iyi" in selected and "iyi-tests" not in selected, f"{reason}: {sorted(selected)}")
reason, selected = planned("src/std/list.iyi")
check("std list: a module without its own driver selects only the fast tier and the self-built tests",
      not (ROOT / "bench" / "std_list_exercise.sh").is_file() and selected == fast_jobs | {"selfbuilt"},
      f"{reason}: {sorted(selected)}")

reason, selected = planned("src/iyi/string.iyi")
check("A8: a prelude source selects the fast tier and no self-host jobs",
      fast_jobs <= selected and not selected & selfhost_jobs, f"{reason}: {sorted(selected)}")
reason, selected = planned("src/compiler/x.iyi", "src/compiler/iyi/parser.cr")
check("A9: mixed port and hosted compiler changes select both tiers",
      fast_jobs | selfhost_jobs <= selected, f"{reason}: {sorted(selected)}")
reason, selected = planned("scripts/ci_plan.py", base=ROOT / ".github" / "workflows" / "iyi.yml")
check("A10: a planner change selects the fast tier and self-host gates",
      fast_jobs | selfhost_jobs <= selected, f"{reason}: {sorted(selected)}")

iyi_steps = planner.code(actual_jobs["iyi"]["text"])
docs_steps = planner.code(actual_jobs["docs"]["text"])
check("A11: the hosted compiler job no longer runs the three tree checks",
      not re.search(r"\bmake\b[^\n]*\bformat\b", iyi_steps)
      and not any(name in iyi_steps for name in ("gates_reachable.py", "language_is_named.py")))
check("A12: docs runs both compiler-independent tree checks",
      all(re.search(rf"^\s*run:\s*python3\s+bench/{name}\s*$", docs_steps, re.M)
          for name in (r"gates_reachable\.py", r"language_is_named\.py")))


def stoop_steps(text, commands):
    # Dependabot bumps the action. Require a commit pin, not a second copy of it.
    pin = re.search(r"^      - uses: jwaldrip/stoop@[0-9a-f]{40} # v\d+\.\d+\.\d+$", text, re.M)
    if not pin:
        return False
    wrapped = re.findall(r"^      - run: (.+)\n        shell: stoop sh \{0\}$", text[pin.end():], re.M)
    return wrapped == commands


format_steps = planner.code(actual_jobs["format"]["text"])
check("format is planned, required by the result, and runs the pinned stoop action after build",
      "format" in fast_jobs and "format" in actual_jobs["result"]["needs"]
      and actual_jobs["format"]["needs"] == ["plan", "build"]
      and "permissions: {contents: read, id-token: write}" in format_steps
      and stoop_steps(format_steps, ["make format check=1"]))
tests_steps = planner.code(actual_jobs["iyi-tests"]["text"])
check("iyi-tests is required by the result and runs the ledger and the tests under the pinned stoop action",
      "iyi-tests" in actual_jobs["result"]["needs"]
      and actual_jobs["iyi-tests"]["needs"] == ["plan", "build"]
      and "permissions: {contents: read, id-token: write}" in tests_steps
      and stoop_steps(tests_steps, ["make -o .build/crystal iyi", "python3 bench/test_ledger.py", "./bin/iyi test test/"])
      and not re.search(r"test_ledger\.py|bin/iyi test", iyi_steps))
selfbuilt_steps = planner.code(actual_jobs["selfbuilt"]["text"])
check("selfbuilt is read by the result, does not fail the run, uses the darwin runner, fetches the seed, and runs its tests",
      "selfbuilt" in actual_jobs["result"]["needs"]
      and actual_jobs["selfbuilt"]["needs"] == ["plan"]
      and "runs-on: ${{ matrix.runner || fromJSON(needs.plan.outputs.darwin_runner) }}" in selfbuilt_steps
      and "- {host: darwin-arm64}" in selfbuilt_steps
      and "\n    continue-on-error: true\n" in selfbuilt_steps
      and "permissions: {contents: read, actions: read}" in selfbuilt_steps
      and 'bench/seed_fetch.py --host "$SELFHOST_HOST"' in selfbuilt_steps
      and 'run: bash bench/selfbuilt_tests.sh --seed "$RUNNER_TEMP/seed/iyi-compile-native" '
          '--work "$RUNNER_TEMP/selfbuilt"' in selfbuilt_steps)
# The seeds of the hosts may stand in several runs: IYI_SEED_RUN names them with commas, and the first that has the wanted one
# is taken. Runs 1 and 2 are done, 1 without a seed; 3 still runs; there is no 9.
def seed_of(named, broken=None):
    source = (ROOT / "bench" / "seed_fetch.py").read_text(encoding="utf-8")
    if broken:
        assert source.count(broken[0]) == 1, broken
        source = source.replace(*broken)
    fetch = {"__name__": "seed_fetch_under_test"}
    exec(compile(source, "seed_fetch.py", "exec"), fetch)

    def answer(url, headers):
        run = int(url.split("/runs/")[1].split("/")[0])
        if "/artifacts?" in url:
            kept = [{"name": "iyi-seed-probe", "expired": False, "id": 20 + run}] if run == 2 else []
            return {"total_count": len(kept), "artifacts": kept}
        if run > 3:
            raise fetch["FetchError"]("API request failed: HTTP Error 404: Not Found")
        return {"id": run, "path": fetch["WORKFLOW"], "repository": {"full_name": "o/r"}, "event": "workflow_dispatch", "head_branch": "b",
                "head_sha": "c", "created_at": "d", "status": "in_progress" if run == 3 else "completed"}
    fetch["api_json"] = answer
    try:
        found = fetch["choose_seed"]("http://api", "o/r", fetch["named_runs"](named), "iyi-seed-probe", {})
        return found[0]["id"] if found else None
    except fetch["FetchError"] as why:
        return str(why)


seeds = {"2": 2, "1,2": 2, "2,1": 2, "1": None, "1,1": None, "2,9": "API request failed: HTTP Error 404: Not Found",
         "2,3": "run 3 is not completed", "1,": "run must be a positive numeric id, or several with commas between them"}
check("the seed comes from the first run named that has it, and a wrong run in the list is an error",
      {named: seed_of(named) for named in seeds} == seeds, str({named: seed_of(named) for named in seeds}))
passed_over = ("            if artifact:\n                return run, artifact\n        return None\n\n    query",
               "            return (run, artifact) if artifact else None\n        return None\n\n    query")
check("a copy that stops at a run without the seed is caught", seed_of("1,2", passed_over) != 2)
for path in ("src/compiler/probe.iyi", "src/iyi/prelude.iyi", "src/std/bool.iyi", "bench/std_bool_test.iyi",
             "bench/selfbuilt_tests.sh", "bench/seed_fetch.py"):
    reason, selected = planned(path)
    check(f"{path} selects the self-built tests", "selfbuilt" in selected, f"{reason}: {sorted(selected)}")
for path in ("README.md", "src/compiler/iyi/parser.cr", "bench/selfhost_gates.weights"):
    reason, selected = planned(path)
    check(f"{path} does not select the self-built tests", "selfbuilt" not in selected, f"{reason}: {sorted(selected)}")
check("a release waits for the formatter and iyi's own tests, which ran in the iyi job before they moved",
      {"iyi", "format", "iyi-tests"} <= set(actual_jobs["release"]["needs"]), str(actual_jobs["release"]["needs"]))
check("a release comes of a tag's push alone, not of a dispatch that names shards",
      re.search(r"^    if: github\.event_name == 'push' && startsWith\(github\.ref, 'refs/tags/v'\)$", actual_jobs["release"]["text"], re.M))
# The archives' `iyi` is the compiler the self-host gates are about, and a release that did not wait for them would
# publish it with one of them red. The builds and the reference job come before a gate that needs them.
judged = set(actual_jobs["result"]["needs"]) - {"plan", "vscode", "build", "darwin-build", "selfhost-build-linux",
                                                "selfhost-build-windows", "selfhost-ir-oracle"}
check("a release waits for every gate the result waits for", judged <= set(actual_jobs["release"]["needs"]),
      str(sorted(judged - set(actual_jobs["release"]["needs"]))))
for label, path in [("a hosted compiler source", "src/compiler/iyi/parser.cr"),
                    ("a spec, which the test ledger reads", "spec/compiler/semantic/iyi_spec.cr"),
                    ("a library module a test imports", "src/std/process.iyi")]:
    reason, selected = planned(path)
    check(f"{label} selects the hosted test job", "iyi-tests" in selected, f"{reason}: {sorted(selected)}")
ledger = (ROOT / "test" / "MOVED.tsv").read_text(encoding="utf-8").splitlines()
named = {fields[3] for fields in (line.split("\t") for line in ledger[1:]) if len(fields) > 3}
outside = sorted(path for path in named if not path.startswith("test/"))
check("every test the ledger names is under test/, so a change to it selects the hosted test job",
      bool(named) and not outside, ", ".join(outside) or "the ledger names no test")
library_imports = sorted(path.relative_to(ROOT).as_posix()
                         for directory in ("iyi", "std") for path in (ROOT / "src" / directory).rglob("*.iyi")
                         if any(line.startswith("import compiler/")
                                for line in path.read_text(encoding="utf-8").splitlines()))
check("no prelude or library source imports the compiler written in iyi, so a test's own imports are the "
      "only way the hosted tests read it", not library_imports, ", ".join(library_imports))


def script_paths(reach, job):
    """The top-level bench files a job reaches, following the planner's caller graph."""
    callees = {}
    for callee, callers in reach.called_by.items():
        for caller in callers:
            callees.setdefault(caller, set()).add(callee)
    reached = set(reach.job_files[job])
    pending = list(reached)
    while pending:
        for callee in callees.get(pending.pop(), set()) - reached:
            reached.add(callee)
            pending.append(callee)
    return reached


def fast_reach_violations(jobs, bench, fixtures):
    """V1: the fast tier must not reach self-host bench inputs."""
    reach = planner.Reach(jobs, bench)
    fast = (set(planner.FAST) - {"docs", "format"}) & set(jobs)
    paths = ["bench/" + name for name in bench if planner.is_selfhost("bench/" + name)]
    paths += ["bench/lib/host.sh", "bench/lib/native_pe.sh"]
    violations = []
    for path in paths:
        users = reach.running_jobs(path) & fast
        if users:
            violations.append(f"{path}: {', '.join(sorted(users))}")

    # A nested fixture can be reached only when a job or its script names
    # bench/fixtures. Avoid a filesystem-wide reach walk when none does.
    fixture_ref = re.compile(r"(?<![A-Za-z0-9_])bench[/\\]fixtures(?![A-Za-z0-9_.-])")
    for job in sorted(fast):
        texts = [reach.jobs[job]] + [reach.scripts.get(name, "") for name in script_paths(reach, job)]
        if any(fixture_ref.search(text) for text in texts):
            for path in fixtures:
                if job in reach.running_jobs(path):
                    violations.append(f"{path}: {job}")
                    break
    return violations


PORT_INPUT = re.compile(
    r"(?:src[/\\]compiler[/\\][A-Za-z0-9_*${}./\\-]+\.(?:iyi|ir)\b"
    r"|\b(?:stage1|compile_native)\.iyi\b)"
)
TEST_ENV_INPUT = re.compile(r"""\$\{?(?:REPO|ROOT|PWD)\}?[/\\](test[/\\][^\s"'`;|)]*)""")
STEP_TEST_INPUT = re.compile(r"""(?:^|\s)["']?(?:\./)?(test[/\\][^\s"'`;|)]*)""")


def fast_port_violations(jobs, bench, sources, make_text=None):
    """V2: fast jobs do not read the port or undeclared test paths."""
    reach = planner.Reach(jobs, bench)
    fast = (set(planner.FAST) - {"docs", "format"}) & set(jobs)
    violations = []

    def scan(label, text, step=False, owner=None):
        for line in planner.code(text).splitlines():
            if PORT_INPUT.search(line):
                violations.append(f"{label}: {line.strip()}")
            paths = [match.group(1).replace("\\", "/") for match in TEST_ENV_INPUT.finditer(line)]
            if step:
                paths.extend(match.group(1).replace("\\", "/") for match in STEP_TEST_INPUT.finditer(line))
            if any(not any(owner in readers and matches(path) for _, matches, readers in planner.READ_BY)
                   for path in paths):
                violations.append(f"{label}: {line.strip()}")

    for name, text in sources:
        scan(name, text)
    for job in sorted(fast):
        scan(f"job {job}", reach.jobs[job], step=True, owner=job)
        for name in sorted(script_paths(reach, job)):
            if name in reach.scripts:
                scan(f"job {job}, bench/{name}", reach.scripts[name], owner=job)

    if make_text is not None:
        # The hosted compiler's prerequisites determine which source tree it reads.
        declarations = {
            "SOURCES": [(":=", "$(shell find src -name '*.cr') src/VERSION src/IYI_VERSION "
                               "$(wildcard src/compiler/command/guide/*.md)")],
            "SPEC_SOURCES": [(":=", "$(shell find spec -name '*.cr')")],
            "DEPS": [("=", "$(LLVM_EXT_OBJ)"), ("=", "")],
        }
        for name, expected in declarations.items():
            pattern = rf"^[ \t]*(?:(?:override|export|private)[ \t]+)*{name}[ \t]*([:+?!]*=)[ \t]*([^\n]*)$"
            found = re.findall(pattern, make_text, re.M)
            if [(op, value.strip()) for op, value in found] != expected:
                violations.append(f"Makefile: {name} no longer has the checked inputs")
        for target in (r"\$\(O\)/\$\(CRYSTAL_BIN\)", r"\$\(O\)/iyi\$\(EXE\)"):
            found = list(re.finditer(rf"^{target}:[ \t]*([^\n]*)$", make_text, re.M))
            if len(found) != 1 or set(found[0].group(1).split()) != {"$(DEPS)", "$(SOURCES)"}:
                violations.append(f"Makefile: {target} no longer has the checked prerequisites")
            for rule in found:
                recipe = []
                for line in make_text[rule.end():].splitlines()[1:]:
                    if line and not line[0].isspace():
                        break
                    recipe.append(line)
                scan(f"Makefile: {target}", "\n".join(recipe))
    return violations


real_bench = planner.bench_texts()
for event in ("push", "schedule"):
    selected, reason = planner.plan(actual_jobs, event, "refs/heads/master", [], real_bench)
    check(f"the {event} tier starts with every planned job",
          selected == set(actual_jobs) - planner.NOT_PLANNED, f"{reason}: {sorted(selected)}")
fixtures = [path.relative_to(ROOT).as_posix() for path in (ROOT / "bench" / "fixtures").rglob("*") if path.is_file()]
v1 = fast_reach_violations(actual_jobs, real_bench, fixtures)
check("V1: no fast-tier job reaches a self-host bench input", not v1, "\n".join(v1))
hosted_sources = ((path.relative_to(ROOT).as_posix(), path.read_text(encoding="utf-8", errors="ignore"))
                   for directory in ("src", "spec") for path in (ROOT / directory).rglob("*.cr") if path.is_file())
make_text = (ROOT / "Makefile").read_text(encoding="utf-8")
v2 = fast_port_violations(actual_jobs, real_bench, hosted_sources, make_text)
check("V2: fast jobs do not read the port or undeclared iyi test paths", not v2, "\n".join(v2))


def probe_jobs(command):
    return planner.parse_jobs("jobs:\n  iyi:\n    steps:\n      - run: " + command + "\n")


gate_name = "selfhost_" + "x_exercise.sh"
gate_path = "bench/" + gate_name
direct_port = "./bin/iyi build src/compiler/x.iyi"
gate_bench = {gate_name: "true\n"}
v1_gate = fast_reach_violations(probe_jobs("bash " + gate_path), gate_bench, ())
v2_port = fast_port_violations(probe_jobs(direct_port), {}, ())
check("V3: V1 detects a fast job that runs a self-host gate", bool(v1_gate) and gate_path in "\n".join(v1_gate))
check("V3: V2 detects a fast job that builds the port directly",
      bool(v2_port) and "src/compiler/x.iyi" in "\n".join(v2_port))
fixture_path = "bench/fixtures/probe.iyi"
fixture_bench = {"runner.sh": 'cat "$REPO/' + fixture_path + '"\n'}
v1_fixture = fast_reach_violations(probe_jobs("bash bench/runner.sh"), fixture_bench, [fixture_path])
check("V3: V1 detects a fixture reached through a fast job's script",
      bool(v1_fixture) and fixture_path in "\n".join(v1_fixture))
check("V3: V2 detects an iyi test passed to a fast job",
      bool(fast_port_violations(probe_jobs("./bin/iyi test test/example.iyi"), {}, ())))
planner.READ_BY.append(("a synthetic test reader", lambda p: p.startswith("test/"), ["iyi"]))
try:
    check("V3: V2 permits a test path declared for that fast job",
          not fast_port_violations(probe_jobs("./bin/iyi test test/example.iyi"), {}, ()))
finally:
    planner.READ_BY.pop()
test_bench = {"runner.sh": 'cat "$REPO/test/example.iyi"\n'}
check("V3: V2 detects an iyi test read by a fast job's script",
      bool(fast_port_violations(probe_jobs("bash bench/runner.sh"), test_bench, ())))
check("V3: the separate declarations distinguish a port-only read and a gate-only read",
      not fast_reach_violations(probe_jobs(direct_port), {}, ())
      and not fast_port_violations(probe_jobs("bash " + gate_path), gate_bench, ()))

both_jobs = planner.parse_jobs("jobs:\n  iyi:\n    steps:\n      - run: " + direct_port
                               + "\n      - run: bash " + gate_path + "\n")
check("V3: both declarations reject a fast job that builds the port and runs a self-host gate",
      bool(fast_reach_violations(both_jobs, gate_bench, ()))
      and bool(fast_port_violations(both_jobs, gate_bench, ())))
indirect_bench = {"runner.sh": "bash " + gate_path + "\n", gate_name: direct_port + "\n"}
indirect_jobs = probe_jobs("bash bench/runner.sh")
check("V3: both declarations reject a fast job reaching a port-building gate through a script",
      bool(fast_reach_violations(indirect_jobs, indirect_bench, ()))
      and bool(fast_port_violations(indirect_jobs, indirect_bench, ())))
clean_bench = {"runner.sh": "# bash " + gate_path + "\nprintf '%s' 'module test/fixture'\n", gate_name: "true\n"}
check("V3: comments and scratch program strings do not trip either declaration",
      not fast_reach_violations(indirect_jobs, clean_bench, ())
      and not fast_port_violations(indirect_jobs, clean_bench, ()))
check("V3: V2 rejects a Crystal source reading the port",
      bool(fast_port_violations(probe_jobs("true"), {}, [("src/probe.cr", 'File.read("src/compiler/probe.iyi")')])))
changed_make = make_text.replace("src/VERSION src/IYI_VERSION", "src/VERSION src/IYI_VERSION test/probe.iyi", 1)
check("V3: V2 rejects additional hosted compiler prerequisites",
      changed_make != make_text and bool(fast_port_violations(probe_jobs("true"), {}, (), changed_make)))
added_assignment = make_text + "\nSOURCES += src/compiler/probe.iyi\n"
assignment_violations = fast_port_violations(probe_jobs("true"), {}, (), added_assignment)
check("V3: V2 detects an appended compiler source assignment",
      any("SOURCES" in item for item in assignment_violations))
added_dep = make_text + "\nDEPS += src/compiler/probe.iyi\n"
dep_violations = fast_port_violations(probe_jobs("true"), {}, (), added_dep)
check("V3: V2 detects an appended compiler dependency assignment",
      any("DEPS" in item for item in dep_violations))
target_line = "$(O)/iyi$(EXE): $(DEPS) $(SOURCES)"
changed_recipe = make_text.replace(target_line, target_line + "\n\tcat src/compiler/probe.iyi", 1)
recipe_violations = fast_port_violations(probe_jobs("true"), {}, (), changed_recipe)
check("V3: V2 detects a hosted compiler recipe reading the port",
      changed_recipe != make_text and "src/compiler/probe.iyi" in "\n".join(recipe_violations))

check("the Windows shards wait for the oracle, not the Linux shards",
      actual_jobs["selfhost-windows"]["needs"] == ["plan", "selfhost-ir-oracle", "selfhost-build-windows"],
      str(actual_jobs["selfhost-windows"]["needs"]))
for selected in ("selfhost", "selfhost-windows", "selfhost-linux-arm64"):
    closed = planner.close_over_needs(actual_jobs, {selected})
    check(f"selecting {selected} keeps the Linux shards and their oracle",
          {"selfhost", "selfhost-ir-oracle"} <= closed, str(sorted(closed)))

plan_text = actual_jobs["plan"]["text"]
release_runner = re.search(r"^      darwin_runner: (.+)$", plan_text, re.M)
debug_runner = re.search(r"^      darwin_debug_runner: (.+)$", plan_text, re.M)
condition = "github.repository == 'iyilang/iyi' && "
expected_debug = (release_runner.group(1).replace(
    condition, condition + "vars.DARWIN_DEBUG_JOBS_ON_MACS == 'true' && ", 1)
    if release_runner else "")
check("the debug runner adds only its opt-in to the release runner's protections",
      bool(release_runner and debug_runner and condition in release_runner.group(1)
           and debug_runner.group(1) == expected_debug))
for job in ("stale-darwin", "stale-darwin-gates", "stale-darwin-fresh",
            "darwin-std-siblings", "darwin-std"):
    check(f"{job} uses the debug runner",
          "runs-on: ${{ fromJSON(needs.plan.outputs.darwin_debug_runner) }}" in actual_jobs[job]["text"])
for job in ("darwin-build", "selfhost-darwin"):
    check(f"{job} uses the release runner",
          "runs-on: ${{ fromJSON(needs.plan.outputs.darwin_runner) }}" in actual_jobs[job]["text"])
for output, chosen in (("darwin_runner", release_runner), ("darwin_debug_runner", debug_runner)):
    check(f"a dispatch's darwin_label comes before every other choice of {output}",
          bool(chosen and chosen.group(1).startswith(
              "${{ inputs.darwin_label != '' && format('[\"{0}\"]', inputs.darwin_label) || (github.repository")))
# The two jobs whose printed times are compared from run to run keep to the Mac DARWIN_CLOCK_LABEL names. The label is only
# ever added to a self-hosted choice: a fork's job must stay on GitHub's runner.
for job, output in (("darwin", "darwin_runner"), ("darwin-heap22", "darwin_debug_runner")):
    check(f"{job} uses its runner, on the Mac of the clock label where one is named",
          "runs-on: ${{ vars.DARWIN_CLOCK_LABEL != '' && inputs.darwin_label == '' && needs.plan.outputs.%s != '\"macos-15\"' && "
          "fromJSON(format('[\"self-hosted\",\"macOS\",\"ARM64\",\"{0}\"]', vars.DARWIN_CLOCK_LABEL)) || "
          "fromJSON(needs.plan.outputs.%s) }}" % (output, output) in actual_jobs[job]["text"])
result_lines = actual_jobs["result"]["text"].splitlines()
command_lines = []
for line in result_lines[result_lines.index("        run: |") + 1:]:
    if line.strip() and not line.startswith("          "):
        break
    command_lines.append(line[10:])
result_command = "\n".join(command_lines)
for what, selected, verdicts, passes in [
    ("selected success permits unselected skips", ["probe"], {"probe": "success", "unused": "skipped"}, True),
    ("a selected skip blocks the result", ["probe"], {"probe": "skipped"}, False),
    ("a missing selected job blocks the result", ["probe"], {}, False),
    ("a skipped plan blocks the result", ["probe"], {"plan": "skipped", "probe": "success"}, False),
    ("an intentionally empty plan can pass", [], {"unused": "skipped"}, True),
    ("the self-built tests are not required", ["probe", "selfbuilt"], {"probe": "success", "selfbuilt": "failure"}, True),
    ("a required job beside them is", ["probe", "selfbuilt"], {"probe": "failure", "selfbuilt": "failure"}, False),
]:
    results = {name: {"result": verdict} for name, verdict in verdicts.items()}
    results.setdefault("plan", {"result": "success"})["outputs"] = {"jobs": json.dumps(selected)}
    ran = subprocess.run(["bash", "-c", result_command], cwd=ROOT, capture_output=True, text=True,
                         env={**os.environ, "RESULTS": json.dumps(results)})
    check(what, (ran.returncode == 0) == passes, ran.stdout + ran.stderr)

if not hasattr(planner, "Reach"):
    check("the planner reads what runs what (`Reach`)", False, f"{PLANNER} has no Reach")
else:
    # The native jobs deliberately run the same Bash bodies. Keep that
    # contract when a later edit adds or changes a stale gate on one OS.
    real_jobs = planner.parse_jobs((ROOT / ".github/workflows/iyi.yml").read_text(encoding="utf-8"))

    def step_run(job, name):
        for step in real_jobs[job]["text"].split("\n      - name: ")[1:]:
            lines = step.splitlines()
            if lines[0].strip('"') != name:
                continue
            for index, line in enumerate(lines[1:], 1):
                if line.startswith("        run: "):
                    value = line[len("        run: "):]
                    if value != "|":
                        return value
                    body = []
                    for body_line in lines[index + 1:]:
                        if body_line and not body_line.startswith("          "):
                            break
                        body.append(body_line[10:] if body_line else "")
                    return "\n".join(body).rstrip()
        return None

    for jobs_and_steps in [
        (["iyi", "stale-darwin", "stale-windows"], [
            "Stale test acceptance suite",
            "Stale receipt digest, RG8 oracle, and evidence self-tests",
            "Export fresh run receipts",
        ]),
        (["stale-callpath", "stale-darwin-gates", "stale-windows-gates"], [
            "Link once, RG4, the reach walk, the key's phases, RG8 and RG9",
            "Suite speed under the audit, 20 tests",
            "Two processes record into one store",
        ]),
        (["stale-equivalence", "stale-darwin-gates", "stale-windows-gates"], [
            "RG2, RG2a, RG2r and RG5, with no program excluded",
        ]),
        (["stale-fresh", "stale-darwin-fresh", "stale-windows-fresh"], [
            "Producer receipts on a fresh runner: hit on an equal profile, refused on another",
            "Shadow audit fresh execution and export",
            "The runner's own receipts hit on an emptied store",
            "Planted hidden-read shadow-audit proof",
            "Master snapshot path and Actions API proof",
            "RG1 and RG7 with the producer compiler",
            "RG9 CallPathFp on the fresh runner",
            "Download master snapshot for git-diff audit",
            "Master snapshot git-diff self-check",
            "Census and overhead measurements",
            "Prepare audited master receipt snapshot",
            "Prepare empty master snapshot after disagreement",
        ]),
    ]:
        platforms, steps = jobs_and_steps
        for name in steps:
            bodies = [step_run(job, name) for job in platforms]
            check(f"same stale step on three platforms: {name}",
                  all(body is not None for body in bodies) and len(set(bodies)) == 1,
                  f"{platforms}: {bodies}")

    workflow = """jobs:
  plan:
    runs-on: x
  docs:
    needs: plan
    steps:
      - run: true
  alpha:
    needs: plan
    steps:
      - run: bash bench/runner.sh
  # bench/only_in_comment.sh is named here, above beta, and runs nowhere.
  beta:
    needs: [plan, alpha]
    steps:
      # bash bench/runner.sh, once, before it moved to alpha
      - run: bash bench/direct.sh
  result:
    needs: [docs, alpha, beta]
"""
    bench = {
        "runner.sh": 'for s in "$REPO"/bench/std_*_exercise.sh; do bash "$s"; done\n',
        "std_one_exercise.sh": 'MODULE=one\n. "$(dirname "$0")/helper.sh"\n',
        "helper.sh": 'TEST="$REPO/bench/std_${MODULE}_test.iyi"\n"$IYI" test "$TEST"\n',
        "std_one_test.iyi": 'test "page" { assert_eq "x", Eiy.render("std_one.eiy") }\n',
        "std_one.eiy": "<%= 1 %>\n",
        "direct.sh": 'for f in "$WORK"/*.iyi; do :; done\n# bash bench/lonely.sh\n',
        "only_in_comment.sh": "true\n",
        "lonely.sh": "true\n",
        "other.iyi": 'puts "nothing runs this"\n',
    }
    reach = planner.Reach(planner.parse_jobs(workflow), bench)
    for path, expected, what in [
        ("bench/std_one_exercise.sh", {"alpha"}, "a sibling, through the runner's glob"),
        ("bench/helper.sh", {"alpha"}, "a sourced helper, through what sources it"),
        ("bench/std_one_test.iyi", {"alpha"}, "a test a helper names with a variable"),
        ("bench/std_one.eiy", {"alpha"}, "a template its program reads"),
        ("bench/runner.sh", {"alpha"}, "a script named in code, not in a comment of another job"),
        ("bench/direct.sh", {"beta"}, "a script one job names"),
        ("bench/only_in_comment.sh", set(), "a name in a comment above a job"),
        ("bench/lonely.sh", set(), "a name in a script's comment"),
        ("bench/other.iyi", set(), "a program a scratch-directory glob does not reach"),
    ]:
        found = reach.running_jobs(path)
        check(f"{what}: {path} -> {sorted(expected) or 'nothing'}", found == expected, f"got {sorted(found)}")

    nested_jobs = planner.parse_jobs("jobs:\n  alpha:\n    steps:\n      - run: bash bench/runner.sh\n")
    for what, script, path, expected in [
        ("a scratch fixture glob", 'for f in "$WORK"/fixtures/*.bz2; do :; done',
         "bench/fixtures/a.iyi", set()),
        ("a variable fixture name", 'input="$REPO/bench/fixtures/$name.iyi"',
         "bench/fixtures/a.iyi", {"alpha"}),
        ("a variable name with another extension", 'input="$REPO/bench/fixtures/$name.iyi"',
         "bench/fixtures/a.ir", set()),
        ("the fixture directory", 'FIX="$REPO/bench/fixtures"',
         "bench/fixtures/a.ir", {"alpha"}),
        ("a fixture word without the directory", 'echo "the five fixtures keep"',
         "bench/fixtures/a.iyi", set()),
        ("a sourced library", '. "$REPO/bench/lib/host.sh"',
         "bench/lib/host.sh", {"alpha"}),
        ("another library", '. "$REPO/bench/lib/host.sh"',
         "bench/lib/mutation.sh", set()),
        ("a Windows library path", r'call bench\lib\host.sh',
         "bench/lib/host.sh", {"alpha"}),
        ("a path built from the script's own place",
         'sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent / "build_speed"))',
         "bench/build_speed/generate_pair.py", {"alpha"}),
        ("a path built from bench, which reaches the whole directory",
         'hello_go = ROOT / "bench" / "build_speed" / "hello.go"',
         "bench/build_speed/generate_pair.py", {"alpha"}),
        ("a work directory with a bench directory's name",
         'os.makedirs(os.path.join(work, "lib"), exist_ok=True)',
         "bench/lib/host.sh", set()),
    ]:
        nested = planner.Reach(nested_jobs, {"runner.sh": script})
        found = nested.running_jobs(path)
        check(f"nested reach: {what}", found == expected, f"got {sorted(found)}")

    # The planner follows two shapes of a path built from parts: a bench directory's
    # name in quotes on a line that starts from `__file__` or from "bench". Any other
    # shape (`HERE / "fixtures"`, `os.path.join(here, "lib")`) is a read it cannot
    # follow, and a change to the directory would skip the jobs that run the script.
    # Each such line in this tree is followed, or is listed here as a directory of
    # the same name somewhere else.
    not_a_bench_directory = {
        ("agent_loop.py", "lib"): "the work directory's lib",
        ("stale_chmod_failure.sh", "lib"): "the scratch repository's lib",
        ("stale_dir_exists.sh", "lib"): "the scratch repository's lib",
    }

    def unfollowed_parts(reach, directories, listed):
        """The scripts that build a path with a bench directory's name as a quoted part and
        whose jobs a change to that directory's files would not select, and the listed rows
        that a line still meets."""
        unfollowed, met = [], set()
        for directory, files in sorted(directories.items()):
            part = re.compile(rf"""(?:/[ \t]*|\bjoin\([^()\n]*,[ \t]*)(["']){re.escape(directory)}\1""")
            for name, text in sorted(reach.scripts.items()):
                if not part.search(text):
                    continue
                if (name, directory) in listed:
                    met.add((name, directory))
                    continue
                owners = reach.running_jobs("bench/" + name)
                for path in dict.fromkeys(files[:1] + files[-1:]):
                    lost = owners - reach.running_jobs(path)
                    if lost:
                        unfollowed.append(f'bench/{name} builds a path with "{directory}": '
                                          f"{path} changes without {sorted(lost)}")
        return unfollowed, met

    real_reach = planner.Reach(real_jobs, planner.bench_texts(ROOT / "bench"))
    directories = {}
    for found_file in sorted((ROOT / "bench").rglob("*")):
        if (found_file.is_file() and found_file.parent != ROOT / "bench"
                and "__pycache__" not in found_file.parts):
            relative = found_file.relative_to(ROOT).as_posix()
            directories.setdefault(relative.split("/")[1], []).append(relative)
    unfollowed, met = unfollowed_parts(real_reach, directories, not_a_bench_directory)
    check("every path built from parts into a bench directory is one the planner follows",
          not unfollowed, "\n".join(unfollowed))
    check("every row listed as another directory of the same name is still such a line",
          met == set(not_a_bench_directory), f"rows no line meets: {sorted(set(not_a_bench_directory) - met)}")
    parts_jobs = planner.parse_jobs("jobs:\n  alpha:\n    steps:\n      - run: python3 bench/runner.py\n")
    for what, script, expected in [
        ("a path from a name set on another line is reported",
         'HERE = pathlib.Path(__file__).resolve().parent\nsys.path.insert(0, str(HERE / "data"))\n', 1),
        ("a path joined from a name set on another line is reported",
         'here = os.path.dirname(os.path.abspath(__file__))\nopen(os.path.join(here, "data", "x.txt"))\n', 1),
        ("a path from the script's own place on one line is followed",
         'sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent / "data"))\n', 0),
    ]:
        planted, _ = unfollowed_parts(planner.Reach(parts_jobs, {"runner.py": script}),
                                      {"data": ["bench/data/x.txt"]}, {})
        check(f"parts: {what}", len(planted) == expected, "\n".join(planted) or "nothing reported")

    selected, reason = planner.plan(planner.parse_jobs(workflow), "pull_request", "", ["bench/std_one.eiy"], bench)
    check("a plan of one bench file is its jobs, what they need, and the docs gates",
          selected == {"alpha", "docs"} and reason.startswith("only the compiler written in iyi"), f"{reason}: {sorted(selected)}")

    # The Windows native loop selects every bench/*.iyi except its named
    # exclusions. A wasm-only fixture must remain reached by its wasm driver
    # without being fed to the native compiler.
    jobs = planner.parse_jobs((ROOT / ".github/workflows/iyi.yml").read_text())
    native = jobs["windows-native-gates"]["text"]
    skip_list = re.search(r"\$skip\s*=\s*@\((.*?)\)", native, re.S | re.I)
    loop = re.search(r"Get-ChildItem\s+bench\\\*\.iyi", native, re.I)
    gate = re.search(r"\$skip\s+-contains\s+\$program\.Name", native, re.I)
    skipped = set(re.findall(r'"([^"]+\.iyi)"', skip_list.group(1))) if skip_list else set()
    target = "wasm_" + "freestanding_" + "exercise.iyi"
    check("Windows native enumeration excludes the freestanding wasm fixture",
          bool(loop and gate) and target in skipped, f"skip list: {sorted(skipped)}")
    task_target = "wasm_" + "tasks_" + "exercise.iyi"
    check("Windows native enumeration excludes the JSPI task fixture",
          bool(loop and gate) and task_target in skipped, f"skip list: {sorted(skipped)}")
    check("Windows native enumeration still includes a native exercise",
          bool(loop and gate) and "std_time_exercise.iyi" not in skipped)
    reason, jobs = planned("bench/" + target)
    check("the freestanding wasm fixture still selects its own runner",
          "wasm-freestanding" in jobs, f"{reason}: {sorted(jobs)}")
    aead_speed = "wasm_" + "aead_" + "speed.iyi"
    check("Windows native enumeration excludes the browser AES benchmark",
          bool(loop and gate) and aead_speed in skipped, f"skip list: {sorted(skipped)}")
    reason, jobs = planned("bench/" + aead_speed)
    check("the browser AES benchmark still selects its own runner",
          "wasm-freestanding" in jobs, f"{reason}: {sorted(jobs)}")
    vector_target = "uint64x2_" + "exercise.iyi"
    check("Windows native enumeration excludes the wasm-only SIMD vector fixture",
          bool(loop and gate) and vector_target in skipped, f"skip list: {sorted(skipped)}")
    reason, jobs = planned("bench/" + vector_target)
    check("the wasm-only SIMD vector fixture still selects its own runner",
          "wasm-freestanding" in jobs, f"{reason}: {sorted(jobs)}")
    reason, jobs = planned("bench/" + task_target)
    check("the JSPI task fixture still selects its own runner",
          "wasm-freestanding" in jobs, f"{reason}: {sorted(jobs)}")

print()
print("== and the reach gate, which asks the stricter question: what runs it")

# `bench/gates_reachable.py` reads names the planner's way and then asks
# whether a line runs what it names. A planner may choose too many jobs; that
# gate may not count too much as run, or an unrun gate passes it. It counted
# a comment, a message and a list of strings once.
spec = importlib.util.spec_from_file_location("gates_reachable_under_test", ROOT / "bench" / "gates_reachable.py")
gates = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gates)
names = ["x.sh", "y.py", "z.iyi", "std_a_exercise.sh", "std_b_exercise.sh"]
for text, python, expected, what in [
    ("bash bench/x.sh\n", False, {"x.sh"}, "a command"),
    ("# bash bench/x.sh\n", False, set(), "a comment"),
    ('echo "  then bash bench/x.sh by hand"\n', False, set(), "a message"),
    ('out="$("$PY" "$REPO/bench/y.py" arg)"\n', False, {"y.py"}, "a command inside a quoted $( )"),
    ('if ! "$IYI" build -o p "$REPO/bench/z.iyi"; then\n', False, {"z.iyi"}, "a build after `if !`"),
    ('for s in "$REPO"/bench/std_*_exercise.sh; do\n  bash "$s"\ndone\n', False,
     {"std_a_exercise.sh", "std_b_exercise.sh"}, "a loop's files, run through its variable"),
    ('for s in "$REPO"/bench/std_*_exercise.sh; do\n  echo "$s"\ndone\n', False, set(), "a loop that only prints"),
    ('check() {\n  "$IYI" run "$1"\n}\ncheck "$REPO/bench/z.iyi"\n', False, {"z.iyi"}, "a call of a function that runs"),
    ('LISTED = ["x.sh", "y.py"]\n', True, set(), "a list of strings"),
    ('source = (REPO / "bench/y.py").read_text()\n', True, set(), "a file read for its text"),
    ('subprocess.run([sys.executable, str(BENCH / "y.py")])\n', True, {"y.py"}, "a subprocess"),
]:
    found = gates.runs(text, names, python)
    check(f"{what} -> {sorted(expected) or 'nothing'}", found == expected, f"got {sorted(found)}")


print()
print("== the self-host gates' shard deal: every gate in exactly one shard")


def job_block(text, job_id):
    """The lines of one job of the workflow, from its header to the next job's."""
    lines = text.splitlines()
    start = lines.index(f"  {job_id}:")
    end = next((i for i in range(start + 1, len(lines)) if re.match(r"^  [A-Za-z0-9_-]+:\s*$", lines[i])), len(lines))
    return "\n".join(lines[start:end])


def deal_problems(rows, gates, shards):
    """What is wrong with a deal, as *rows* of (shard, weight, gate) say it: a gate in
    no shard or in more than one, a name that is not a gate on disk, a shard out of range."""
    problems = []
    seen = Counter(name for _, _, name in rows)
    problems += [f"{name} is in {seen[name]} shards" for name in gates if seen[name] != 1]
    problems += [f"{name} is not a gate on disk" for name in seen if name not in gates]
    problems += [f"{name} is in shard {shard}, not 1 to {shards}" for shard, _, name in rows
                 if not 1 <= shard <= shards]
    return problems


driver = ROOT / "bench" / "selfhost_gates.sh"
default = re.search(r"^DEFAULT_SHARDS=(\d+)$", driver.read_text(encoding="utf-8"), re.M)
shards = int(default.group(1)) if default else 0
for job in ["selfhost", "selfhost-darwin", "selfhost-windows"]:
    block = job_block(workflow_text, job)
    # The Windows job's matrix may be narrowed by a partial dispatch (`shards`); its default, the list a push and a pull request
    # run, is the one written in the expression.
    matrix = re.search(r"^        shard: (?:\[([0-9, ]+)\]|\$\{\{ fromJSON\(inputs\.shards != '' && format\('\[\{0\}\]', inputs\.shards\) "
                       r"\|\| '\[([0-9, ]+)\]'\) \}\})$", block, re.M)
    listed = [int(n) for n in (matrix.group(1) or matrix.group(2)).split(",")] if matrix else []
    run = re.search(r"bash bench/selfhost_gates\.sh --shard \$\{\{ matrix\.shard \}\}/(\d+)", block)
    check(f"{job} runs shard K of N for each shard of its matrix, with N the driver's default",
          shards >= 1 and listed == list(range(1, shards + 1)) and run is not None and int(run.group(1)) == shards,
          f"matrix {listed}, run {run.group(0) if run else 'none'}, driver default {shards}")
    # Lanes: the job says how many gates run at a time and where the other
    # lanes' checkouts go, and a variable can set the count without a commit.
    lanes = re.search(r"^          SELFHOST_LANES: \$\{\{ vars\.(SELFHOST_LANES(?:_DARWIN)?) \|\| '(\d+)' \}\}$", block, re.M)
    check(f"{job} takes its lane count from a repository variable, with a default",
          lanes is not None and int(lanes.group(2)) >= 1
          and lanes.group(1) == ("SELFHOST_LANES_DARWIN" if job == "selfhost-darwin" else "SELFHOST_LANES"),
          f"got {lanes.group(0).strip() if lanes else 'no SELFHOST_LANES line'}")
    check(f"{job} puts the lanes' checkouts under the runner's temporary directory",
          "          SELFHOST_LANE_ROOT: ${{ runner.temp }}/selfhost-lanes\n" in block + "\n",
          "no SELFHOST_LANE_ROOT line under runner.temp")

listing = subprocess.run(["bash", str(driver), "--list", str(shards)], cwd=ROOT,
                         capture_output=True, text=True, encoding="utf-8")
rows = []
for line in listing.stdout.splitlines():
    found = re.match(r"^(\d+) (\d+) (\S+)( unweighted)?$", line)
    if found:
        rows.append((int(found.group(1)), int(found.group(2)), found.group(3)))
on_disk = sorted(p.name[:-3] for p in (ROOT / "bench").iterdir()
                 if p.is_file() and re.match(r"^(selfhost|native)_.*_exercise\.sh$", p.name))
problems = deal_problems(rows, on_disk, shards)
check(f"the deal puts each of the {len(on_disk)} gates in exactly one of {shards} shards",
      listing.returncode == 0 and bool(rows) and not problems,
      "\n".join(problems) or f"exit {listing.returncode}: {listing.stderr.strip()}")
check("a deal that drops one gate is refused", bool(deal_problems(rows[1:], on_disk, shards)),
      "the check accepted a deal with a gate dropped")
check("a deal that puts one gate in two shards is refused", bool(deal_problems(rows + rows[:1], on_disk, shards)),
      "the check accepted a gate in two shards")

# A weight is the largest of a gate's host shares, as the weights file's header
# says; a row left at one host's seconds deals by that host alone.
weights_text = (ROOT / "bench" / "selfhost_gates.weights").read_text(encoding="utf-8")
formula = re.search(r"max\(linux, darwin \* (\d+) / (\d+),\s*#\s*windows \* (\d+) / (\d+)\)", weights_text)


def share_problems(text):
    problems = []
    darwin, windows = int(formula.group(1)) / int(formula.group(2)), int(formula.group(3)) / int(formula.group(4))
    for found in re.finditer(r"^(\S+)\s+(\d+)\s+#\s*(.*)$", text, re.M):
        gate, weight, note = found.group(1), int(found.group(2)), found.group(3)
        hosts = {host: int(n.group(1)) for host in ("linux", "darwin", "windows")
                 for n in [re.search(rf"\b{host} (\d+) \(n=", note)] if n}
        if gate not in on_disk or not hosts:
            continue
        share = round(max(hosts.get("linux", 0), hosts.get("darwin", 0) * darwin, hosts.get("windows", 0) * windows))
        # The rows round each host's median, so a share may differ by one.
        if abs(weight - share) > 1:
            problems.append(f"{gate}: weight {weight}, largest host share {share}")
    return problems


check("each measured weight is its gate's largest host share",
      formula is not None and not share_problems(weights_text),
      "\n".join(share_problems(weights_text)) if formula else "no max(linux, darwin * A / B, windows * C / D) in the header")
linux_only = re.sub(r"^(selfhost_macros_exercise\s+)\d+(\s+#.*\blinux (\d+) \(n=)",
                    lambda m: m.group(1) + m.group(3) + m.group(2), weights_text, count=1, flags=re.M)
check("a weight left at its Linux seconds is refused",
      formula is not None and linux_only != weights_text and bool(share_problems(linux_only)),
      "the check accepted selfhost_macros_exercise weighed by Linux alone")

# The lanes hold a memory limit. bench/selfhost_gates.memory is each gate's largest process, and what a shard's
# lanes can hold at one moment, the largest gate of each lane, is within SELFHOST_LANE_MEMORY_MB.
memory_file = ROOT / "bench" / "selfhost_gates.memory"
memory_rows = [line.split() for line in memory_file.read_text(encoding="utf-8").splitlines()
               if line.split() and not line.startswith("#")] if memory_file.is_file() else []
memory = {row[0]: int(row[1]) for row in memory_rows if len(row) == 2 and re.fullmatch(r"[1-9]\d*", row[1])}
check("bench/selfhost_gates.memory gives gates on disk a whole number of MB, one row a gate",
      bool(memory_rows) and len(memory) == len(memory_rows) and all(gate in on_disk for gate in memory),
      "\n".join(" ".join(row) for row in memory_rows if len(row) != 2 or row[0] not in on_disk
                or not re.fullmatch(r"[1-9]\d*", row[1])) or f"{len(memory_rows)} rows, {len(memory)} gates")
largest_row = max(memory.values(), default=0)
limit_line = re.search(r"^DEFAULT_LANE_MEMORY=(\d+)$", driver.read_text(encoding="utf-8"), re.M)
lane_limit = int(limit_line.group(1)) if limit_line else 0
check("the lanes' memory limit is DEFAULT_LANE_MEMORY unless SELFHOST_LANE_MEMORY_MB sets one",
      lane_limit > 0 and 'LANE_MEMORY="${SELFHOST_LANE_MEMORY_MB:-$DEFAULT_LANE_MEMORY}"' in driver.read_text(encoding="utf-8"),
      "bench/selfhost_gates.sh does not set LANE_MEMORY that way")


def longest_lane(gates, weights, lanes, limit, peaks, unmeasured):
    """The seconds of the longest lane *gates* take, *lanes* at a time: a gate that does not fit beside the
    largest of them within *limit* is in lane 1, and every other one, heaviest first, goes to the lightest lane."""
    top = max((peaks.get(gate, unmeasured) for gate in gates), default=0)
    must = {gate for gate in gates if top + (lanes - 1) * peaks.get(gate, unmeasured) > limit}
    load = [sum(weights[gate] for gate in must)] + [0] * (lanes - 1)
    for gate in sorted(gates, key=lambda gate: (-weights[gate], gate)):
        if gate not in must:
            load[load.index(min(load))] += weights[gate]
    return max(load)


def deal_uneven(rows, shards, lanes, peaks, unmeasured, limit):
    """What is uneven in a deal, as *rows* of (shard, weight, gate) say it: each gate, heaviest first, goes to the
    shard whose longest lane is the shortest with it, so the longest lanes of two shards are no further apart than
    the heaviest gate."""
    weights = {gate: weight for _, weight, gate in rows}
    longest = [longest_lane([gate for shard, _, gate in rows if shard == k], weights, lanes, limit, peaks, unmeasured)
               for k in range(1, shards + 1)]
    heaviest = max(weights.values(), default=0)
    if max(longest) - min(longest) <= heaviest:
        return []
    return [f"shard {longest.index(max(longest)) + 1}'s longest lane takes {max(longest)} s and shard "
            f"{longest.index(min(longest)) + 1}'s {min(longest)} s, more than the heaviest gate apart ({heaviest} s)"]


check("the deal's evenness check sees three gates of one lane in a shard, and passes them spread",
      bool(deal_uneven([(1, 9, "a"), (1, 9, "b"), (1, 9, "c"), (2, 9, "d")], 2, 2, {"a": 7, "b": 7, "c": 7, "d": 1}, 7, 10))
      and not deal_uneven([(1, 9, "a"), (1, 9, "b"), (2, 9, "c"), (2, 9, "d")], 2, 2, {"a": 7, "b": 7, "c": 7, "d": 1}, 7, 10)
      and not deal_uneven([(1, 9, "a"), (1, 9, "b"), (1, 9, "c"), (2, 9, "d")], 2, 2, {"a": 5, "b": 5, "c": 5, "d": 1}, 5, 10),
      "the check that holds the deal to the longest lane does not tell those apart")

# Run the real shell dealer against a small gate set. b fits beside x and
# beside neither a nor c, so b's shard is decided by the lane it must share,
# not by the shard's weight. No fixture gate is executed.
with tempfile.TemporaryDirectory() as temp:
    fixture_bench = Path(temp) / "bench"
    fixture_bench.mkdir()
    fixture_driver = fixture_bench / "selfhost_gates.sh"
    fixture_driver.write_bytes(driver.read_bytes())
    fixture_gates = [("a", 100, 7204), ("c", 90, 7204), ("b", 80, 5555), ("x", 95, 1000)]
    for name, _, _ in fixture_gates:
        (fixture_bench / f"selfhost_{name}_exercise.sh").touch()
    (fixture_bench / "selfhost_gates.weights").write_text(
        "".join(f"selfhost_{name}_exercise {weight}\n" for name, weight, _ in fixture_gates), encoding="utf-8")
    fixture_memory = fixture_bench / "selfhost_gates.memory"
    fixture_memory.write_text(
        "".join(f"selfhost_{name}_exercise {peak}\n" for name, _, peak in fixture_gates), encoding="utf-8")
    fixture_env = {k: v for k, v in os.environ.items() if k != "SELFHOST_LANE_MEMORY_MB"}
    fixture_env["SELFHOST_LANES"] = "1"

    def fixture_listing():
        return subprocess.run(["bash", str(fixture_driver), "--list", "3"], cwd=temp,
                              capture_output=True, text=True, encoding="utf-8", env=fixture_env)

    def fixture_shards(result):
        found = [re.fullmatch(r"(\d+) \d+ selfhost_(\w+)_exercise", line)
                 for line in result.stdout.splitlines()]
        return {m.group(2): int(m.group(1)) for m in found if m}

    fixture = fixture_listing()
    check("the shell dealer puts a gate beside one it fits, not beside a lighter one it would share a lane with",
          fixture.returncode == 0 and fixture_shards(fixture) == {"a": 1, "x": 2, "b": 2, "c": 3}
          and "# shard 2 of 3: 2 of 4 gates, 175 s by the weights, 95 s in the longest of 2 lanes" in fixture.stdout,
          fixture.stdout + fixture.stderr)
    # c and b need nearly all the memory now. By weight alone a and x take a shard each, and c and b share the third,
    # 170 s in one lane. Dealt first, c and b take a shard each, and a and x run beside each other in 100 s.
    fixture_memory.write_text("".join(f"selfhost_{name}_exercise {peak}\n" for name, peak in
                                      [("a", 4000), ("x", 4000), ("c", 10000), ("b", 10000)]), encoding="utf-8")
    fixture = fixture_listing()
    check("the shell dealer spreads the gates that need nearly all the memory before the heavier ones",
          fixture.returncode == 0 and fixture_shards(fixture) == {"c": 1, "b": 2, "a": 3, "x": 3}
          and "# shard 3 of 3: 2 of 4 gates, 195 s by the weights, 100 s in the longest of 2 lanes" in fixture.stdout,
          fixture.stdout + fixture.stderr)
    fixture_memory.unlink()
    fixture = fixture_listing()
    check("the shell dealer lets any two gates meet without a memory file",
          fixture.returncode == 0 and fixture_shards(fixture) == {"a": 1, "x": 2, "c": 3, "b": 3}
          and "# shard 3 of 3: 2 of 4 gates, 170 s by the weights, 90 s in the longest of 2 lanes" in fixture.stdout,
          fixture.stdout + fixture.stderr)


deal_line = re.search(r"^DEAL_LANES=(\d+)$", driver.read_text(encoding="utf-8"), re.M)
deal_lanes = int(deal_line.group(1)) if deal_line else 0
linux_lanes = re.search(r"SELFHOST_LANES \|\| '(\d+)'", job_block(workflow_text, "selfhost"))
check("the shards are dealt for the lanes the Linux job runs",
      deal_lanes >= 1 and linux_lanes is not None and int(linux_lanes.group(1)) == deal_lanes,
      f"DEAL_LANES={deal_lanes}, the workflow's {linux_lanes.group(1) if linux_lanes else 'none'}")
uneven = deal_uneven(rows, shards, max(deal_lanes, 1), memory, largest_row, lane_limit)
check("the deal's longest lanes are no further apart than the heaviest gate", not uneven, "\n".join(uneven))
listed_longest = [int(n) for n in re.findall(r"^# shard \d+ of \d+: .* (\d+) s in the longest of \d+ lanes$", listing.stdout, re.M)]
own_longest = [longest_lane([gate for shard, _, gate in rows if shard == k], {gate: weight for _, weight, gate in rows},
                            max(deal_lanes, 1), lane_limit, memory, largest_row) for k in range(1, shards + 1)]
check("the driver's longest lane of each shard is the one this file works out from the rows",
      bool(own_longest) and listed_longest == own_longest, f"driver {listed_longest}, here {own_longest}")


def lanes_uneven(rows, weights, lanes, limit, peaks, unmeasured):
    """The shards of *rows*, (shard, lane, gate), whose heaviest lane holds more than the lane deal allows.
    The gates that must be in lane 1 are placed first and every other gate then goes to the lightest lane,
    so the heaviest lane holds at most what lane 1 must, or an even share of the shard and the heaviest
    free gate's place in it."""
    uneven = []
    for shard in sorted({row[0] for row in rows}):
        held_here = [(lane, gate) for s, lane, gate in rows if s == shard]
        top = max(peaks.get(gate, unmeasured) for _, gate in held_here)
        must = [gate for _, gate in held_here if top + (lanes - 1) * peaks.get(gate, unmeasured) > limit]
        free = [gate for _, gate in held_here if gate not in must]
        held = sum(weights[gate] for gate in must)
        allowed = max(held, (sum(weights[gate] for _, gate in held_here)
                             + (lanes - 1) * max((weights[gate] for gate in free), default=0)) / lanes)
        heaviest = max(sum(weights[gate] for lane, gate in held_here if lane == k) for k in range(1, lanes + 1))
        if heaviest > allowed:
            uneven.append(f"shard {shard}: its heaviest lane holds {heaviest} s, and the deal allows {allowed:.0f}")
    return uneven


check("the lanes' evenness check sees a free gate piled on the lane that holds the large ones, and passes it beside them",
      bool(lanes_uneven([(1, 1, "a"), (1, 1, "b"), (1, 2, "c")], {"a": 9, "b": 9, "c": 1}, 2, 10, {"a": 7, "b": 1, "c": 1}, 7))
      and not lanes_uneven([(1, 1, "a"), (1, 2, "b"), (1, 2, "c")], {"a": 9, "b": 9, "c": 1}, 2, 10, {"a": 7, "b": 1, "c": 1}, 7),
      "the check that holds the lane deal to its order does not tell those apart")


def over_limit(rows, lanes, limit, peaks, unmeasured):
    """The shards of *rows*, (shard, lane, gate), whose lanes can hold more than *limit* MB at one moment by
    *peaks*: the largest gate of each lane together. A gate with no peak counts as *unmeasured*."""
    over = []
    for shard in sorted({row[0] for row in rows}):
        tops = [max((peaks.get(gate, unmeasured) for s, lane, gate in rows if s == shard and lane == k),
                    default=0) for k in range(1, lanes + 1)]
        if sum(tops) > limit:
            over.append(f"shard {shard}: {' + '.join(map(str, tops))} = {sum(tops)} MB, over {limit}")
    return over


check("the limit's check sees two gates that do not fit in two lanes of one shard, and passes two that do",
      bool(over_limit([(1, 1, "a"), (1, 2, "b")], 2, 10, {"a": 6, "b": 5}, 9))
      and not over_limit([(1, 1, "a"), (1, 2, "b")], 2, 10, {"a": 5, "b": 5}, 9)
      and bool(over_limit([(1, 1, "a"), (1, 2, "b")], 2, 10, {"a": 2}, 9))
      and not over_limit([(1, 1, "a"), (2, 2, "b")], 2, 10, {"a": 6, "b": 5}, 9),
      "the check that holds the lanes to the limit does not tell those apart")
for lanes in (2, 3):
    laned = subprocess.run(["bash", str(driver), "--list", str(shards)], cwd=ROOT,
                           capture_output=True, text=True, encoding="utf-8",
                           env={**{k: v for k, v in os.environ.items() if k != "SELFHOST_LANE_MEMORY_MB"},
                                "SELFHOST_LANES": str(lanes)})
    lane_rows, stated = [], []
    for line in laned.stdout.splitlines():
        found = re.fullmatch(r"(\d+)/(\d+) (\d+) (\S+)( unmeasured)?", line)
        if found:
            lane_rows.append((int(found.group(1)), int(found.group(2)), found.group(4)))
            stated.append((found.group(4), int(found.group(3))))
    named = Counter(row[2] for row in lane_rows)
    problems = [f"{gate} is in {named[gate]} lanes, not one" for gate in on_disk if named[gate] != 1]
    problems += [f"{gate} is not a gate on disk" for gate in named if gate not in on_disk]
    problems += [f"{gate} is in lane {lane}, not 1 to {lanes}" for _, lane, gate in lane_rows if not 1 <= lane <= lanes]
    problems += [f"{gate}: listed at {mb} MB, and its row says {memory.get(gate, largest_row)}"
                 for gate, mb in stated if mb != memory.get(gate, largest_row)]
    problems += over_limit(lane_rows, lanes, lane_limit, memory, largest_row)
    problems += lanes_uneven(lane_rows, {gate: weight for _, weight, gate in rows}, lanes, lane_limit, memory, largest_row)
    check(f"with {lanes} lanes every gate is in one lane, and a shard's lanes hold at most {lane_limit} MB at one moment",
          laned.returncode == 0 and lane_limit > 0 and bool(lane_rows) and not problems,
          "\n".join(problems[:8]) or f"exit {laned.returncode}: {laned.stderr.strip()}")
for args, named in [(["--shard", "5/4"], "--shard 5/4"), (["--shard", "x"], "--shard x"), (["--frob"], "'--frob'")]:
    refused = subprocess.run(["bash", str(driver), *args], cwd=ROOT, capture_output=True, text=True, encoding="utf-8")
    check(f"bash bench/selfhost_gates.sh {' '.join(args)} is refused by name, with exit 2",
          refused.returncode == 2 and named in refused.stderr, refused.stdout + refused.stderr)
for value in ("0", "x", "1.5"):
    refused = subprocess.run(["bash", str(driver), "--shard", f"1/{shards}"], cwd=ROOT, capture_output=True, text=True,
                             encoding="utf-8", env={**os.environ, "SELFHOST_LANES": value})
    check(f"SELFHOST_LANES={value} is refused by name, with exit 2",
          refused.returncode == 2 and f"SELFHOST_LANES={value}" in refused.stderr, refused.stdout + refused.stderr)
for value in ("x", "1.5", "-1"):
    refused = subprocess.run(["bash", str(driver), "--list"], cwd=ROOT, capture_output=True, text=True,
                             encoding="utf-8", env={**os.environ, "SELFHOST_LANE_MEMORY_MB": value})
    check(f"SELFHOST_LANE_MEMORY_MB={value} is refused by name, with exit 2",
          refused.returncode == 2 and f"SELFHOST_LANE_MEMORY_MB={value}" in refused.stderr, refused.stdout + refused.stderr)

print()
if failures:
    print(f"ci_plan exercise: {len(failures)} check(s) failed")
    sys.exit(1)
print("ci_plan exercise: every check held")
