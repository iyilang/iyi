#!/usr/bin/env bash
# Compare the port with the hosted formatter on inputs that select its CI job.
#
# A short corpus also checks idempotency and the standalone path and stdin
# driver. The wider comparison pins matches and divergent output for .iyi
# files and the .fixture inputs selected by the self-host CI path rule.
# Mutation proofs verify that the existing parity checks are load-bearing.
#
#   bash bench/selfhost_formatter_exercise.sh
set -u
status=0
diverged=0
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if ! command -v perl >/dev/null 2>&1; then
  echo "  FAILED: perl is required for the mutation proofs" >&2
  exit 1
fi
IYI="$REPO/bin/iyi"
. "$REPO/bench/lib/mutation.sh" || exit 1
FMT="$REPO/src/compiler/tools/formatter.iyi"
PARSER_SRC="$REPO/src/compiler/syntax/parser.iyi"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
REPO_NATIVE="$(native_path "$REPO")" || exit 1
WORK_NATIVE="$(native_path "$WORK")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
cd "$REPO" || exit 1
# The mutation helper retains only a log tail; preserve full invalid-build logs.
exec 3>&1

# This short corpus carries the existing idempotency, standalone-driver, and
# mutation checks. The planner-selected comparison below is measured separately.
CORPUS=(
  "bench/fixtures/formatter_branch_comment.iyi"
  "bench/fixtures/formatter_tuple_type.iyi"
  "bench/fixtures/formatter_macro_if.iyi"
  "bench/fixtures/formatter_macro_if_def.iyi"
  "bench/fixtures/formatter_macro_if_branches.fixture"
  "bench/fixtures/formatter_macro_if_nested.iyi"
  "bench/fixtures/formatter_macro_expression.iyi"
  "bench/fixtures/formatter_macro_def.fixture"
  "bench/fixtures/formatter_ivar_and_semicolons.iyi"
  "bench/fixtures/formatter_proc_literal.iyi"
  "bench/fixtures/formatter_assign_if.iyi"
  "bench/fixtures/formatter_enum_body.fixture"
  "bench/fixtures/formatter_multi_assign.fixture"
  "bench/fixtures/formatter_wrapping_operators.iyi"
  "bench/fixtures/formatter_require.fixture"
  "bench/fixtures/formatter_call_args_newline.fixture"
  "bench/fixtures/formatter_binop_wrap.fixture"
  "bench/fixtures/formatter_control_values.fixture"
  "bench/fixtures/formatter_backslash_assign.fixture"
  "bench/fixtures/formatter_args_comments.fixture"
  "bench/fixtures/formatter_heredoc_lines.fixture"
  "bench/fixtures/formatter_string_continuation.fixture"
  "bench/fixtures/formatter_when_values.fixture"
  "bench/fixtures/formatter_lib_macro.fixture"
  "bench/fixtures/formatter_literal_lines.fixture"
  "bench/fixtures/formatter_inline_alignment.fixture"
  "samples/iyi/calc.iyi"
  "samples/iyi/collections.iyi"
  "samples/iyi/derive.iyi"
  "samples/iyi/files.iyi"
  "samples/iyi/format.iyi"
  "samples/iyi/formatting.iyi"
  "samples/iyi/generics.iyi"
  "samples/iyi/hello.iyi"
  "samples/iyi/immutable.iyi"
  "samples/iyi/init_order.iyi"
  "samples/iyi/io.iyi"
  "samples/iyi/modules.iyi"
  "samples/iyi/sessions.iyi"
  "samples/iyi/socket.iyi"
  "samples/iyi/std_iterator.iyi"
  "samples/iyi/std_text.iyi"
  "samples/iyi/std_time.iyi"
  "samples/iyi/webapp.iyi"
  "src/std/bool.iyi"
  "src/std/deque.iyi"
  "src/std/list.iyi"
  "src/std/steppable.iyi"
  "src/std/string_scanner.iyi"
  "src/std/enum.iyi"
  "src/std/uuid.iyi"
)

echo "== 1. Building the selfhost formatter exercise driver"
if ! "$IYI" build -o "$WORK_NATIVE/exercise$EXE" "$REPO_NATIVE/bench/selfhost_formatter_exercise.iyi"; then
  echo "FAILED: could not build bench/selfhost_formatter_exercise.iyi"
  exit 1
fi
echo "  built bench/selfhost_formatter_exercise.iyi successfully"

echo
echo "== 2. Parity comparison against the hosted formatter and idempotency check"

compare_corpus() {
  local driver="$1"
  local matched=0
  local total_bytes=0
  local total_files=${#CORPUS[@]}
  local rel src native_src native_pass1 bytes

  if ! native_pass1="$(native_path "$WORK/port_pass1.out")"; then
    echo "  FAILED: cannot resolve the native pass-1 path"
    return 2
  fi
  for rel in "${CORPUS[@]}"; do
    src="$REPO/$rel"
    if [ ! -f "$src" ]; then
      echo "  MISSING: $rel does not exist in repository"
      return 2
    fi
    if ! native_src="$(native_path "$src")"; then
      echo "  FAILED: cannot resolve the native path for $rel"
      return 2
    fi

    bytes=$(wc -c < "$src" | tr -d ' ')

    if ! "$IYI" tool format - < "$src" > "$WORK/hosted.out" 2>"$WORK/hosted.err"; then
      echo "  FAILED: hosted formatter failed on $rel"
      cat "$WORK/hosted.err"
      return 2
    fi

    if ! "$driver" "$native_src" > "$WORK/port_pass1.out" 2>"$WORK/port.err"; then
      echo "  FAILED: selfhost port crashed on $rel"
      cat "$WORK/port.err"
      return 1
    fi
    cmp -s "$WORK/hosted.out" "$WORK/port_pass1.out"
    case $? in
      0) ;;
      1) echo "  DIVERGED: selfhost output differs from hosted formatter on $rel"; return 1 ;;
      *) echo "  FAILED: cannot compare formatter output on $rel"; return 2 ;;
    esac

    if ! "$driver" "$native_pass1" > "$WORK/port_pass2.out" 2>"$WORK/port.err"; then
      echo "  FAILED: selfhost port crashed on the second pass of $rel"
      cat "$WORK/port.err"
      return 1
    fi
    cmp -s "$WORK/port_pass1.out" "$WORK/port_pass2.out"
    case $? in
      0) ;;
      1) echo "  NOT IDEMPOTENT: second pass changed output on $rel"; return 1 ;;
      *) echo "  FAILED: cannot compare formatter passes on $rel"; return 2 ;;
    esac

    matched=$((matched + 1))
    total_bytes=$((total_bytes + bytes))
  done

  echo "  Parity summary: $matched/$total_files files match byte-for-byte ($total_bytes total bytes)"
  echo "  Idempotency summary: $matched/$total_files files idempotent"
  return 0
}

if ! compare_corpus "$WORK/exercise$EXE"; then
  status=1
fi

echo
# Newly identical files are notices, and become protected once added to the
# floor. The divergent-output ceiling must continue to list every difference.
echo "== 3. Planner-selected parity floor and divergent-output ceiling"
if [ -z "$PY" ]; then
  echo "  FAILED: Python is required for the planner-selected comparison"
  status=1
else
  cat > "$WORK/whole_tree.py" <<'PY'
import collections
import concurrent.futures
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys


def read_pins(path):
    rows = [line for line in Path(path).read_text(encoding="utf-8").splitlines()
            if line and not line.startswith("#")]
    if rows != sorted(set(rows)):
        raise ValueError(f"{path}: paths must be unique and sorted")
    return set(rows)


def check_pins(results_path, floor_path, ceiling_path, refused_path):
    rows = json.loads(Path(results_path).read_text(encoding="utf-8"))
    actual_identical = {path for path, verdict, _ in rows if verdict == "identical"}
    actual_differs = {path for path, verdict, _ in rows if verdict == "differs"}
    actual_refused = {path for path, verdict, _ in rows if verdict == "port_refused"}
    floor = read_pins(floor_path)
    ceiling = read_pins(ceiling_path)
    refused = read_pins(refused_path)
    # A file the port refuses is pinned too, so none leaves the ceiling or the floor for a refusal unseen.
    issues = [
        ("BELOW FLOOR", floor - actual_identical),
        ("NOW DIFFERS", actual_differs - ceiling),
        ("LOWER THE CEILING", ceiling - actual_differs),
        ("NOW REFUSED", actual_refused - refused),
        ("NO LONGER REFUSED", refused - actual_refused),
    ]
    for path in sorted(actual_identical - floor):
        print(f"  could raise the floor: {path}")
    failed = False
    for label, paths in issues:
        for path in sorted(paths):
            print(f"  {label}: {path}")
            failed = True
    return 1 if failed else 0


def load_planner(root):
    spec = importlib.util.spec_from_file_location("formatter_ci_plan", root / "scripts/ci_plan.py")
    planner = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(planner)
    return planner


def check_plan(root, rel):
    root = Path(root)
    if not (root / rel).is_file():
        print(f"  planner probe file is missing: {rel}")
        return 2
    planner = load_planner(root)
    env = os.environ.copy()
    env.pop("GITHUB_OUTPUT", None)
    result = subprocess.run([sys.executable, str(root / "scripts/ci_plan.py"),
                             "--event", "pull_request", "--files", rel],
                            cwd=root, env=env, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True)
    if result.returncode:
        print(f"  planner failed for {rel} (exit {result.returncode}):\n{result.stdout}")
        return 2
    selected = {line.strip() for line in result.stdout.splitlines() if line.startswith("  ")}
    missing = sorted(set(planner.SELFHOST) - selected)
    if missing:
        print(f"  planner does not select self-host jobs for {rel}: {', '.join(missing)}")
        return 1
    print(f"  planner selects self-host jobs for {rel}")
    return 0


if sys.argv[1] == "plan-check":
    sys.exit(check_plan(*sys.argv[2:]))


if sys.argv[1] == "check":
    sys.exit(check_pins(*sys.argv[2:]))

root, driver, hosted, work = map(Path, sys.argv[2:6])
floor_path, ceiling_path, refused_path = map(Path, sys.argv[6:9])
planner = load_planner(root)
probes = (
    "src/compiler/syntax/parser.iyi",
    "bench/selfhost_formatter_exercise.sh",
    "bench/native_obj_exercise.sh",
    "bench/macro_sites.py",
    "bench/fixtures/formatter_macro_if.iyi",
)
for rel in probes:
    result = subprocess.run([sys.executable, __file__, "plan-check", str(root), rel],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    print(result.stdout, end="")
    if result.returncode:
        print(f"  FAILED: planner scope probe for {rel} (exit {result.returncode})")
        sys.exit(1)
outside = "README.md"
if planner.is_selfhost(outside):
    print(f"  FAILED: planner proof input is no longer outside the self-host path rule: {outside}")
    sys.exit(1)
result = subprocess.run([sys.executable, __file__, "plan-check", str(root), outside],
                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
if result.returncode != 1 or "planner does not select self-host jobs" not in result.stdout:
    print(f"  FAILED: planner check did not reject {outside} (exit {result.returncode})")
    print(result.stdout, end="")
    sys.exit(1)
print(f"  out-of-scope planner probe: caught ({outside}, exit 1)")
timeout = 10
excluded_root_dirs = {".git", ".build", ".iyi", ".direnv", ".junit",
                      "coverage", "docs", "man", "tmp"}
sources = []
for directory, dirs, names in os.walk(root):
    relative = Path(directory).relative_to(root)
    if relative == Path("."):
        dirs[:] = [name for name in dirs if name not in excluded_root_dirs]
    dirs[:] = [name for name in dirs if name not in {"__pycache__", "node_modules"}]
    if relative.as_posix() == "samples/crystal/kemal":
        dirs[:] = [name for name in dirs if name not in {"lib", "mods"}]
        names = [name for name in names if name != "app_artifact.iyi"]
    sources.extend((relative / name).as_posix() for name in names if name.endswith(".iyi"))
sources.append("bench/fixtures/formatter_macro_if_branches.fixture")
sources.append("bench/fixtures/formatter_enum_body.fixture")
sources.append("bench/fixtures/formatter_multi_assign.fixture")
sources.append("bench/fixtures/formatter_macro_def.fixture")
sources.append("bench/fixtures/formatter_macro_backslash.fixture")
sources.append("bench/fixtures/formatter_call_args_newline.fixture")
sources.append("bench/fixtures/formatter_binop_wrap.fixture")
sources.append("bench/fixtures/formatter_control_values.fixture")
sources.append("bench/fixtures/formatter_backslash_assign.fixture")
sources.append("bench/fixtures/formatter_args_comments.fixture")
sources.append("bench/fixtures/formatter_literal_lines.fixture")
sources.append("bench/fixtures/formatter_heredoc_lines.fixture")
sources.append("bench/fixtures/formatter_string_continuation.fixture")
sources.append("bench/fixtures/formatter_when_values.fixture")
sources.append("bench/fixtures/formatter_lib_macro.fixture")
sources.append("bench/fixtures/formatter_trailing_comments.fixture")
sources.append("bench/fixtures/formatter_inline_alignment.fixture")
sources = sorted(rel for rel in sources if planner.is_selfhost(rel))


def first_line(result):
    lines = (result.stderr or result.stdout).decode("utf-8", errors="replace").splitlines()
    return lines[0] if lines else f"exit {result.returncode}"


def measure(rel):
    source = root / rel
    try:
        reference = subprocess.run([str(hosted), "tool", "format", "-"], input=source.read_bytes(),
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
    except subprocess.TimeoutExpired:
        return rel, "host_timeout", f"hosted formatter exceeded {timeout}s"
    if reference.returncode:
        return rel, "host_refused", first_line(reference)
    try:
        port = subprocess.run([str(driver), str(source)], stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, timeout=timeout)
    except subprocess.TimeoutExpired:
        return rel, "port_timeout", f"port exceeded {timeout}s"
    if port.returncode:
        return rel, "port_refused", first_line(port)
    return rel, "identical" if reference.stdout == port.stdout else "differs", ""


with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
    rows = list(pool.map(measure, sources))
results = work / "whole_tree_results.json"
results.write_text(json.dumps(rows, ensure_ascii=True), encoding="utf-8")
counts = collections.Counter(verdict for _, verdict, _ in rows)
print(f"  identical {counts['identical']} of {len(rows)}")
for verdict, label in (("differs", "differs"), ("port_refused", "port refused"),
                       ("port_timeout", "port timed out"), ("host_refused", "hosted refused"),
                       ("host_timeout", "hosted timed out")):
    print(f"  {label}: {counts[verdict]}")
for rel, verdict, message in rows:
    if verdict in {"port_refused", "port_timeout", "host_refused", "host_timeout"}:
        print(f"  {verdict}: {rel}: {message}")


def run_check(floor, ceiling, refused=refused_path):
    return subprocess.run([sys.executable, __file__, "check", str(results),
                           str(floor), str(ceiling), str(refused)], stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True)


baseline = run_check(floor_path, ceiling_path)
print(baseline.stdout, end="")
if baseline.returncode not in (0, 1):
    print(f"  FAILED: pin check could not run (exit {baseline.returncode})")
    sys.exit(1)
failed = baseline.returncode != 0
floor = read_pins(floor_path)
ceiling = read_pins(ceiling_path)
refused = read_pins(refused_path)
identical = sorted(path for path, verdict, _ in rows if verdict == "identical")
differs = sorted(path for path, verdict, _ in rows if verdict == "differs")
refused_now = sorted(path for path, verdict, _ in rows if verdict == "port_refused")
if not identical or not differs or not refused_now:
    print("  FAILED: need a matching, a differing and a refused file for the pin proofs")
    sys.exit(1)

proofs_run = 0


def proof(name, mutant_floor, mutant_ceiling, expected, target, mutant_refused=None):
    global failed, proofs_run
    proofs_run += 1
    floor_copy = work / "proof.floor"
    ceiling_copy = work / "proof.ceiling"
    refused_copy = work / "proof.refused"
    floor_copy.write_text("".join(path + "\n" for path in sorted(mutant_floor)), encoding="utf-8")
    ceiling_copy.write_text("".join(path + "\n" for path in sorted(mutant_ceiling)), encoding="utf-8")
    mutant_refused = refused if mutant_refused is None else mutant_refused
    refused_copy.write_text("".join(path + "\n" for path in sorted(mutant_refused)), encoding="utf-8")
    result = run_check(floor_copy, ceiling_copy, refused_copy)
    if result.returncode == 1 and f"{expected}: {target}" in result.stdout:
        print(f"  {name}: caught ({expected}: {target}, exit 1)")
    else:
        print(f"  {name}: NOT CAUGHT (exit {result.returncode})")
        print(result.stdout, end="")
        failed = True


pinned_matches = sorted(floor.intersection(identical))
if pinned_matches:
    target = pinned_matches[0]
    notice_floor = work / "notice.floor"
    notice_floor.write_text("".join(path + "\n" for path in sorted(floor - {target})), encoding="utf-8")
    result = run_check(notice_floor, ceiling_path)
    if result.returncode == 0 and f"could raise the floor: {target}" in result.stdout:
        print(f"  unlisted match notice: reported without failure ({target}, exit 0)")
    else:
        print(f"  unlisted match notice: NOT CAUGHT (exit {result.returncode})")
        print(result.stdout, end="")
        failed = True
else:
    print("  FAILED: need a pinned matching file for the notice proof")
    failed = True
proof("differing file added to floor", floor | {differs[0]}, ceiling, "BELOW FLOOR", differs[0])
proof("ceiling row removed", floor, ceiling - {differs[0]}, "NOW DIFFERS", differs[0])
proof("matching file added to ceiling", floor, ceiling | {identical[0]}, "LOWER THE CEILING", identical[0])
# A ceiling file that becomes refused leaves the ceiling only with a refused row of its own.
proof("refused row removed", floor, ceiling, "NOW REFUSED", refused_now[0], refused - {refused_now[0]})
proof("matching file pinned as refused", floor, ceiling, "NO LONGER REFUSED", identical[0], refused | {identical[0]})
print(f"  {proofs_run} blocking pin proofs run")
sys.exit(1 if failed else 0)
PY
  if ! "$PY" "$(native_path "$WORK/whole_tree.py")" measure "$REPO_NATIVE" \
    "$WORK_NATIVE/exercise$EXE" "$(native_path "$REPO/.build/iyi$EXE")" "$WORK_NATIVE" \
    "$(native_path "$REPO/bench/selfhost_formatter_parity.floor")" \
    "$(native_path "$REPO/bench/selfhost_formatter_differs.ceiling")" \
    "$(native_path "$REPO/bench/selfhost_formatter_refused.pins")"; then
    status=1
  fi
fi

echo
echo "== 4. Standalone iyi-format path and stdin comparison"
format_matched=0
format_total=${#CORPUS[@]}
if ! "$IYI" build -o "$WORK_NATIVE/iyi-format$EXE" "$REPO_NATIVE/src/compiler/tools/format.iyi" > "$WORK/format-build.log" 2>&1; then
  echo "  FAILED to build standalone iyi-format:"
  cat "$WORK/format-build.log"
  status=1
elif [ ! -x "$WORK/iyi-format$EXE" ]; then
  echo "  FAILED: standalone iyi-format executable is missing"
  cat "$WORK/format-build.log"
  status=1
else
  for rel in "${CORPUS[@]}"; do
    src="$REPO/$rel"
    if [ ! -f "$src" ]; then
      echo "  MISSING: $rel does not exist in repository"
      status=1
      continue
    fi
    if ! native_src="$(native_path "$src")"; then
      echo "  FAILED: cannot resolve the native path for $rel"
      status=1
      continue
    fi
    if ! "$IYI" tool format - < "$src" > "$WORK/hosted.out" 2>"$WORK/hosted.err"; then
      echo "  FAILED: hosted formatter failed on $rel"
      cat "$WORK/hosted.err"
      status=1
      continue
    fi

    format_file_ok=1
    if ! "$WORK/iyi-format$EXE" "$native_src" > "$WORK/format-path.out" 2>"$WORK/format-path.err"; then
      echo "  FAILED: iyi-format path input on $rel"
      cat "$WORK/format-path.err"
      format_file_ok=0
    elif ! cmp -s "$WORK/hosted.out" "$WORK/format-path.out"; then
      echo "  DIVERGED: iyi-format path input on $rel"
      format_file_ok=0
    fi
    if ! "$WORK/iyi-format$EXE" - < "$src" > "$WORK/format-stdin.out" 2>"$WORK/format-stdin.err"; then
      echo "  FAILED: iyi-format stdin input on $rel"
      cat "$WORK/format-stdin.err"
      format_file_ok=0
    elif ! cmp -s "$WORK/hosted.out" "$WORK/format-stdin.out"; then
      echo "  DIVERGED: iyi-format stdin input on $rel"
      format_file_ok=0
    fi
    if [ "$format_file_ok" -eq 1 ]; then
      format_matched=$((format_matched + 1))
    else
      status=1
    fi
  done
fi
echo "  iyi-format: $format_matched/$format_total files identical to the hosted formatter, through a path and through stdin"

echo
echo "== 5. Mutation proofs: each one must make the comparison above fail"

# Each check rebuilds the formatter with the mutation applied and compares it
# with the hosted formatter. A failed build or oracle is an invalid mutant.
check_formatter_parity() {
  local compare_rc
  rm -f "$WORK/mut-exercise$EXE"
  if ! "$IYI" build -o "$WORK_NATIVE/mut-exercise$EXE" "$REPO_NATIVE/bench/selfhost_formatter_exercise.iyi" > "$WORK/mut-build.log" 2>&1; then
    echo "INVALID MUTANT: formatter exercise failed to build" >&3
    cat "$WORK/mut-build.log" >&3
    echo "INVALID MUTANT: formatter exercise failed to build"
    return 0
  fi
  if [ ! -x "$WORK/mut-exercise$EXE" ]; then
    echo "INVALID MUTANT: formatter exercise executable is missing" >&3
    cat "$WORK/mut-build.log" >&3
    echo "INVALID MUTANT: formatter exercise executable is missing"
    return 0
  fi
  if compare_corpus "$WORK/mut-exercise$EXE" > "$WORK/mut-compare.log" 2>&1; then
    return 0
  else
    compare_rc=$?
  fi
  if [ "$compare_rc" -eq 2 ]; then
    echo "INVALID MUTANT: formatter comparison could not run" >&3
    cat "$WORK/mut-compare.log" >&3
    echo "INVALID MUTANT: formatter comparison could not run"
    return 0
  fi
  return 1
}
# Check a particular reduced input, not whichever corpus file fails first.
# Exit 1 means this fixture detected the mutant; exit 2 means the check could
# not run. The adapter below makes an invalid check fail the proof because the
# shared mutation helper treats any nonzero status as "caught".
check_formatter_fixture() {
  local rel="$1" src="$REPO/$1" native_src compare_rc=0 driver_rc=0
  if [ ! -f "$src" ] || ! native_src="$(native_path "$src")"; then
    echo "INVALID MUTANT: fixture unavailable: $rel" >&3
    return 2
  fi
  rm -f "$WORK/mut-exercise$EXE"
  if ! "$IYI" build -o "$WORK_NATIVE/mut-exercise$EXE" "$REPO_NATIVE/bench/selfhost_formatter_exercise.iyi" > "$WORK/mut-build.log" 2>&1; then
    echo "INVALID MUTANT: formatter exercise failed to build for $rel" >&3
    cat "$WORK/mut-build.log" >&3
    return 2
  fi
  if [ ! -x "$WORK/mut-exercise$EXE" ]; then
    echo "INVALID MUTANT: formatter exercise executable is missing for $rel" >&3
    return 2
  fi
  if ! "$IYI" tool format - < "$src" > "$WORK/hosted.out" 2>"$WORK/hosted.err"; then
    echo "INVALID MUTANT: hosted formatter failed on $rel" >&3
    cat "$WORK/hosted.err" >&3
    return 2
  fi
  "$WORK/mut-exercise$EXE" "$native_src" > "$WORK/port_pass1.out" 2>"$WORK/port.err" || driver_rc=$?
  if [ "$driver_rc" -ne 0 ]; then
    case "$driver_rc" in
      126|127|137|143)
        echo "INVALID MUTANT: formatter could not run on $rel (exit $driver_rc)" >&3
        return 2 ;;
      *)
        echo "  DETECTED: $rel: mutated formatter failed (exit $driver_rc)" >&3
        return 1 ;;
    esac
  fi
  cmp -s "$WORK/hosted.out" "$WORK/port_pass1.out" || compare_rc=$?
  case "$compare_rc" in
    0) return 0 ;;
    1) echo "  DETECTED: $rel: mutated output differs from hosted formatter" >&3; return 1 ;;
    *) echo "INVALID MUTANT: cannot compare output on $rel" >&3; return 2 ;;
  esac
}

check_fixture_mutation() {
  local check_rc=0
  check_formatter_fixture "$1" || check_rc=$?
  if [ "$check_rc" -eq 2 ]; then
    return 0
  fi
  return "$check_rc"
}

run_fixture_proof() {
  prove_mutation "$1" "$FMT" "$2" "$3" -- check_fixture_mutation "$4" || status=1
  MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
}


MUTATIONS_RUN=0
run_proof() {
  prove_mutation "$1" "$FMT" "$2" "$3" -- check_formatter_parity || status=1
  MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
}

run_proof "synthetic ivar assignment removal in def body bypassed" \
  "body = remove_to_skip(node.body, to_skip)" \
  "body = node.body"

run_proof "instance variable argument skipping disabled in Arg visitor" \
  "@last_arg_is_skip = at_skip?" \
  "@last_arg_is_skip = false"

run_proof "block argument bar leading space omitted in format_block" \
  "write_token(\" \", TokenKind::OP_BAR)" \
  "write_token(TokenKind::OP_BAR)"

run_proof "do block body formatting bypasses nested indentation and end" \
  "format_nested_with_end(block.body)" \
  "accept(block.body)"

run_proof "blank line preservation in consume_newlines disabled" \
  "if raw_newlines > 1 && !next_comes_end" \
  "if false && raw_newlines > 1"

run_proof "empty array literal bracket handling bypassed in ArrayLiteral visitor" \
  "if @token.type == TokenKind::OP_LSQUARE_RSQUARE" \
  "if false && @token.type == TokenKind::OP_LSQUARE_RSQUARE"

run_proof "method def receiver formatting bypassed in Def visitor" \
  "if receiver = node.receiver" \
  "if false && (receiver = node.receiver)"

run_proof "proc notation arrow omitted in ProcNotation visitor" \
  "write_token(TokenKind::OP_MINUS_GT)" \
  "# write_token(TokenKind::OP_MINUS_GT)"

run_fixture_proof "tuple type syntax branch bypassed" \
  'if name.names[0] == "Tuple"' \
  'if false && name.names[0] == "Tuple"' \
  "bench/fixtures/formatter_tuple_type.iyi"

run_fixture_proof "named tuple type syntax branch bypassed" \
  'elsif name.names[0] == "NamedTuple"' \
  'elsif false && name.names[0] == "NamedTuple"' \
  "bench/fixtures/formatter_tuple_type.iyi"

run_fixture_proof "empty branch comment indentation bypassed" \
  'skip_space_or_newline(@indent + 2, last: true)' \
  'skip_space_or_newline(last: true)' \
  "bench/fixtures/formatter_branch_comment.iyi"

run_fixture_proof "if condition comment indentation bypassed" \
  '    skip_space(@indent + 2)
    format_nested(a_then)' \
  '    skip_space
    format_nested(a_then)' \
  "bench/fixtures/formatter_branch_comment.iyi"

run_fixture_proof "else header comment indentation bypassed" \
  '      skip_space(@indent + 2)
      format_nested(a_else)' \
  '      skip_space
      format_nested(a_else)' \
  "bench/fixtures/formatter_branch_comment.iyi"

run_fixture_proof "the file's last comments lose the blank line before them" \
  '    skip_space_or_newline(last: true)
    result = rstrip(@output.to_s)' \
  '    skip_space_or_newline
    result = rstrip(@output.to_s)' \
  "bench/fixtures/formatter_trailing_comments.fixture"

run_fixture_proof "macro-if visitor bypassed" \
  "def visit(node : MacroIf) : Bool" \
  "def visit(node : MacroIf) : Bool
    return true" \
  "bench/fixtures/formatter_macro_if.iyi"

run_fixture_proof "macro-if literal body formatting bypassed" \
  'if @inside_macro == 0 && value && value.includes?("\n")' \
  'if false && value && value.includes?("\n")' \
  "bench/fixtures/formatter_macro_if_branches.fixture"

run_fixture_proof "macro-unless branch reversal bypassed" \
  "a_then = node.else" \
  "a_then = node.then" \
  "bench/fixtures/formatter_macro_if_branches.fixture"

run_fixture_proof "nested macro expression opening token mishandled" \
  "check(@inside_macro == 0 ? TokenKind::OP_LCURLY_LCURLY : TokenKind::MACRO_EXPRESSION_START)" \
  "check(TokenKind::OP_LCURLY_LCURLY)" \
  "bench/fixtures/formatter_macro_if_nested.iyi"

run_fixture_proof "macro expression opening spacing forced" \
  'write(" ") if has_space || !node.output' \
  'write(" ")' \
  "bench/fixtures/formatter_macro_expression.iyi"

run_fixture_proof "instance variable read through a receiver bypassed" \
  "def visit(node : ReadInstanceVar) : Bool" \
  "def visit(node : ReadInstanceVar) : Bool
    return true" \
  "bench/fixtures/formatter_ivar_and_semicolons.iyi"

run_fixture_proof "semicolon between statements on one line dropped" \
  'write("; ") unless last || found_comment' \
  'write(" ") unless last || found_comment' \
  "bench/fixtures/formatter_ivar_and_semicolons.iyi"

run_fixture_proof "space after a proc literal opening brace omitted" \
  'write(" ")
        accept(a_def.body)' \
  'accept(a_def.body)' \
  "bench/fixtures/formatter_proc_literal.iyi"

run_fixture_proof "assigned if body indented from the line start" \
  '      @indent = @column
      accept(node.value)' \
  '      accept(node.value)' \
  "bench/fixtures/formatter_assign_if.iyi"

run_fixture_proof "enum member equals alignment disabled" \
  'when Arg
      true' \
  'when Arg
      false' \
  "bench/fixtures/formatter_enum_body.fixture"

run_fixture_proof "blank line before a def in an enum omitted" \
  'return false if node.is_a?(Annotation) || node.is_a?(MacroIf)' \
  'return false if node.is_a?(Annotation) || node.is_a?(MacroIf) || @inside_enum > 0' \
  "bench/fixtures/formatter_enum_body.fixture"

run_fixture_proof "aligned assigned numbers not right-aligned" \
  'align_infos(lines, @assign_infos)' \
  'lines.size' \
  "bench/fixtures/formatter_enum_body.fixture"

# Legality proofs of #411 (jwaldrip): the inline comment alignment and the braces of an empty block are each what a fixture line pins.
run_fixture_proof "consecutive inline comments keep their own columns" \
  '        if ascii
          j = first' \
  '        if false
          j = first' \
  "bench/fixtures/formatter_inline_alignment.fixture"

run_fixture_proof "an empty brace block gets two spaces between its braces" \
  '        unless block.body.is_a?(Nop)
          write(" ")
          accept(block.body)
        end' \
  '        write(" ")
        accept(block.body)' \
  "bench/fixtures/formatter_inline_alignment.fixture"

run_fixture_proof "wrapping operators not written as binary operators" \
  'name == "**" || name == "&+" || name == "&-" || name == "&*" || name == "&**"' \
  'name == "**"' \
  "bench/fixtures/formatter_wrapping_operators.iyi"

run_fixture_proof "require visitor bypassed" \
  'def visit(node : Require) : Bool' \
  'def visit_require_unused(node : Require) : Bool' \
  "bench/fixtures/formatter_require.fixture"

run_fixture_proof "macro definition visitor bypassed" \
  "def visit(node : Macro) : Bool" \
  "def visit(node : Macro) : Bool
    return true" \
  "bench/fixtures/formatter_macro_def.fixture"

run_fixture_proof "macro body of literal text kept as written" \
  "      format_macro_literal_only(source, node)" \
  "      format_macro_body(node)" \
  "bench/fixtures/formatter_macro_def.fixture"

run_fixture_proof "blank lines below a macro header dropped" \
  "    blank_lines = @token.type == TokenKind::NEWLINE ? count(@token.raw, '\n') - 1 : 0" \
  "    blank_lines = 0" \
  "bench/fixtures/formatter_macro_def.fixture"

run_fixture_proof "a macro body's formatter writes its nested markers unescaped" \
  "    formatter.subformat_nesting = @subformat_nesting + 1" \
  "    formatter.subformat_nesting = @subformat_nesting" \
  "bench/fixtures/formatter_macro_def.fixture"

run_fixture_proof "a macro definition takes no blank line around it" \
  "    when Def, ClassDef, LibDef, CStructOrUnionDef, TraitDef, EnumDef, ImplDef, Macro" \
  "    when Def, ClassDef, LibDef, CStructOrUnionDef, TraitDef, EnumDef, ImplDef" \
  "bench/fixtures/formatter_macro_def.fixture"

run_fixture_proof "a macro body's text is parsed without the variables in scope" \
  "    parser = Parser.new(source, @filename, nil, copied_vars)" \
  "    parser = Parser.new(source, @filename)" \
  "bench/fixtures/formatter_macro_def.fixture"

run_fixture_proof "an escaped macro expression is written unescaped in a macro body" \
  "      write_macro_slashes
      write(\"{{\")" \
  "      write(\"{{\")" \
  "bench/fixtures/formatter_macro_def.fixture"

run_fixture_proof "an escaped elsif is written unescaped in a macro body" \
  "        write_macro_slashes
        write(\"{% elsif \")" \
  "        write(\"{% elsif \")" \
  "bench/fixtures/formatter_macro_def.fixture"

run_fixture_proof "an escaped else is written unescaped in a macro body" \
  "        write_macro_slashes
        write(\"{% else %}\")" \
  "        write(\"{% else %}\")" \
  "bench/fixtures/formatter_macro_def.fixture"

run_fixture_proof "a backslash in nested macro text keeps one escape level" \
  "    raw = raw.gsub(\"\\\\\", \"\\\\\" * (@subformat_nesting + 1)) if @subformat_nesting > 0" \
  "    raw = raw.gsub(\"\\\\\", \"\\\\\" * @subformat_nesting) if @subformat_nesting > 0" \
  "bench/fixtures/formatter_macro_backslash.fixture"

# Hosted keeps a macro body that does not parse as code as written; the port has no rescue, so it refuses the
# file by name, at the file's line of the error (the body of `braces_and_e`, `a {b} c`).
MACRO_TEXT_FIXTURE="bench/fixtures/syntax_macro_text_splits.iyi"
check_macro_body_refusal() {
  local driver="$1" rc=0
  "$driver" "$(native_path "$REPO/$MACRO_TEXT_FIXTURE")" > "$WORK/refusal.out" 2> "$WORK/refusal.err" || rc=$?
  case "$rc" in
    126|127|137|143) echo "INVALID: formatter could not run on $MACRO_TEXT_FIXTURE (exit $rc)" >&3; return 2 ;;
  esac
  if [ "$rc" -ne 0 ] && grep -qE 'syntax_macro_text_splits\.iyi:11:9: unexpected token: "c" (\(site_[0-9]+\) )?\(in a macro body the self-hosted formatter cannot read as code' "$WORK/refusal.err"; then
    return 0
  fi
  echo "  DETECTED: $MACRO_TEXT_FIXTURE: refusal not named at line 11 (exit $rc): $(head -1 "$WORK/refusal.err")" >&3
  return 1
}
if check_macro_body_refusal "$WORK/exercise$EXE" 3>&1; then
  echo "  macro body refusal: named at $MACRO_TEXT_FIXTURE:11"
else
  echo "  FAILED: macro body refusal is not named at $MACRO_TEXT_FIXTURE:11"
  status=1
fi
check_macro_body_refusal_mutation() {
  rm -f "$WORK/mut-exercise$EXE"
  if ! "$IYI" build -o "$WORK_NATIVE/mut-exercise$EXE" "$REPO_NATIVE/bench/selfhost_formatter_exercise.iyi" > "$WORK/mut-build.log" 2>&1; then
    echo "INVALID MUTANT: formatter exercise failed to build" >&3
    return 0
  fi
  local rc=0
  check_macro_body_refusal "$WORK/mut-exercise$EXE" || rc=$?
  [ "$rc" -eq 2 ] && return 0
  return "$rc"
}
prove_mutation "a macro body's syntax error names the body's line" "$FMT" \
  "    parser.macro_body_line = first_line" \
  "    parser.macro_body_line = 0" \
  -- check_macro_body_refusal_mutation || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A body is refused at the line its text starts on whatever the header's shape (a header on two lines, a
# one-line macro), and only a macro definition's literal body says hosted keeps it as written: `{% if %}`
# contents that are not code are hosted's own syntax error (formatter_macro_refuse_*.fixture).
check_refusal_at() {
  local driver="$1" fixture="bench/fixtures/$2" pattern="$3" kept="$4" rc=0
  "$driver" "$(native_path "$REPO/$fixture")" > "$WORK/refusal.out" 2> "$WORK/refusal.err" || rc=$?
  case "$rc" in
    126|127|137|143) echo "INVALID: formatter could not run on $fixture (exit $rc)" >&3; return 2 ;;
  esac
  if [ "$rc" -ne 0 ] && grep -qE "$pattern" "$WORK/refusal.err"; then
    if grep -q 'the self-hosted formatter cannot read as code' "$WORK/refusal.err"; then
      [ "$kept" = kept ] && return 0
    else
      [ "$kept" = plain ] && return 0
    fi
  fi
  echo "  DETECTED: $fixture: not refused as '$pattern' ($kept) (exit $rc): $(head -1 "$WORK/refusal.err")" >&3
  return 1
}
check_refusal_rows() {
  local rc=0
  check_refusal_at "$1" formatter_macro_refuse_header.fixture 'formatter_macro_refuse_header\.fixture:4:9: unexpected token: "c"' kept || rc=$?
  [ "$rc" -eq 2 ] && return 2
  check_refusal_at "$1" formatter_macro_refuse_one.fixture 'formatter_macro_refuse_one\.fixture:1:35: unexpected token: "c"' kept || { [ $? -eq 2 ] && return 2; rc=1; }
  check_refusal_at "$1" formatter_macro_refuse_if.fixture 'formatter_macro_refuse_if\.fixture:3:9: unexpected token: "c"' plain || { [ $? -eq 2 ] && return 2; rc=1; }
  check_refusal_at "$1" native_elf/addr_main.iyi 'the port formatter cannot format `asm` yet' plain || { [ $? -eq 2 ] && return 2; rc=1; }
  return "$rc"
}
if check_refusal_rows "$WORK/exercise$EXE" 3>&1; then
  echo "  macro body refusals: named at their lines, the kept-as-written note only for a macro definition"
else
  echo "  FAILED: a macro body refusal is not named at its line or with hosted's text"
  status=1
fi
check_refusal_rows_mutation() {
  rm -f "$WORK/mut-exercise$EXE"
  if ! "$IYI" build -o "$WORK_NATIVE/mut-exercise$EXE" "$REPO_NATIVE/bench/selfhost_formatter_exercise.iyi" > "$WORK/mut-build.log" 2>&1; then
    echo "INVALID MUTANT: formatter exercise failed to build" >&3
    return 0
  fi
  local rc=0
  check_refusal_rows "$WORK/mut-exercise$EXE" || rc=$?
  [ "$rc" -eq 2 ] && return 0
  return "$rc"
}
prove_mutation "a macro body's text is placed on the header's first line" "$FMT" \
  "    value = subformat(source, @token.line_number, true, @token.column_number)" \
  "    value = subformat(source, 1, true, @token.column_number)" \
  -- check_refusal_rows_mutation || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "every macro body's refusal says hosted keeps it as written" "$FMT" \
  "    parser.macro_body_kept = kept" \
  "    parser.macro_body_kept = true" \
  -- check_refusal_rows_mutation || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
# A one-line macro's body starts after its header: its refusal names the file's column (1:35), not the
# column in the body's own text.
prove_mutation "a one-line macro body's refusal names the column in the body's text" "$FMT" \
  "    parser.macro_body_column = column" \
  "    parser.macro_body_column = 1" \
  -- check_refusal_rows_mutation || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
# An `asm` is refused until the port writes it as hosted does (native_elf/addr_main.iyi); visiting its children
# wrote the output's variable alone, `address`, in place of the statement.
prove_mutation "an asm statement is formatted by visiting its children" "$FMT" \
  '    raise "the port formatter cannot format `asm` yet"' \
  "    true" \
  -- check_refusal_rows_mutation || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# `a -1` with `a` a variable is a subtraction; the variables in scope follow hosted's (formatter_macro_def.fixture).
run_fixture_proof "a -1 is not re-read as a subtraction" \
  "        if @token.type == TokenKind::NUMBER
          @lexer.current_pos = @token.start + 1" \
  "        if false
          @lexer.current_pos = @token.start + 1" \
  "bench/fixtures/formatter_macro_def.fixture"
run_fixture_proof "a def's variables stay in scope after it" \
  "    @vars.pop" \
  "    nil" \
  "bench/fixtures/formatter_macro_def.fixture"
run_fixture_proof "a parameter is not a variable" \
  "      @vars.last.add(node.name)" \
  "      nil" \
  "bench/fixtures/formatter_macro_def.fixture"
run_fixture_proof "a multiple assignment declares no variable" \
  "      @vars.last.add(target.name) if target.is_a?(Var)
      accept(target)" \
  "      accept(target)" \
  "bench/fixtures/formatter_macro_def.fixture"
run_fixture_proof "an uninitialized declaration declares no variable" \
  "    @vars.last.add(var.name) if var.is_a?(Var)" \
  "    nil" \
  "bench/fixtures/formatter_macro_def.fixture"
# Multiple assignments and uninitialized declarations as hosted writes them (formatter_multi_assign.fixture).
run_fixture_proof "a multiple assignment's target comma loses its space" \
  'write(", ") unless i == node.targets.size - 1' \
  'write(",") unless i == node.targets.size - 1' \
  "bench/fixtures/formatter_multi_assign.fixture"
run_fixture_proof "the space before a multiple assignment's value comma is kept" \
  "        unless i == node.values.size - 1
          skip_space_or_newline" \
  "        unless i == node.values.size - 1
          nil" \
  "bench/fixtures/formatter_multi_assign.fixture"
run_fixture_proof "a break after a multiple assignment's = is joined" \
  "    if @token.type == TokenKind::NEWLINE
      next_token_skip_space_or_newline
      write_line
      old_indent = @indent" \
  "    if false
      next_token_skip_space_or_newline
      write_line
      old_indent = @indent" \
  "bench/fixtures/formatter_multi_assign.fixture"
run_fixture_proof "a multiple assignment's if value is not aligned under its keyword" \
  "      if @token.keyword?(Keyword::IF) || @token.keyword?(Keyword::CASE) || value.is_a?(MacroIf)
        @indent = @column
        accept(value)" \
  "      if false
        @indent = @column
        accept(value)" \
  "bench/fixtures/formatter_multi_assign.fixture"
# The skip_space_or_newline calls before `=` and after `uninitialized` are hosted's, but no input reaches them
# with anything to skip: write_token skips the spaces before `=`, write_keyword those after `uninitialized`,
# and the parser takes no newline between the variable and `=` or after `uninitialized`. Removing either is an
# equivalent mutant, so neither has a proof; the break after `=` has one below.
run_fixture_proof "the break after an uninitialized declaration's = is kept" \
  "    write_token(\" \", TokenKind::OP_EQ, \" \")
    skip_space_or_newline
    write_keyword(Keyword::UNINITIALIZED, \" \")" \
  "    write_token(\" \", TokenKind::OP_EQ, \" \")
    write_keyword(Keyword::UNINITIALIZED, \" \")" \
  "bench/fixtures/formatter_multi_assign.fixture"
run_fixture_proof "T[N] is written as StaticArray" \
  "    if node.suffix == Generic::Suffix::Bracket" \
  "    if false" \
  "bench/fixtures/formatter_multi_assign.fixture"
# A call's arguments on their own lines and a line broken after a binary operator, as hosted writes them
# (formatter_call_args_newline.fixture, formatter_binop_wrap.fixture).
run_fixture_proof "a break after a call's ( is joined" \
  "    skip_space(consume_newline: false)
    if @token.type == TokenKind::NEWLINE
      old_indent = @indent" \
  "    skip_space(consume_newline: false)
    if false
      old_indent = @indent" \
  "bench/fixtures/formatter_call_args_newline.fixture"
run_fixture_proof "a break after a call argument's comma is joined" \
  "          elsif @token.type == TokenKind::NEWLINE
            old_indent = @indent
            @indent = needed_indent
            consume_newlines" \
  "          elsif false
            old_indent = @indent
            @indent = needed_indent
            consume_newlines" \
  "bench/fixtures/formatter_call_args_newline.fixture"
run_fixture_proof "a call's ) on its own line is joined" \
  "    check(TokenKind::OP_RPAREN)
    if ends_with_newline" \
  "    check(TokenKind::OP_RPAREN)
    if false" \
  "bench/fixtures/formatter_call_args_newline.fixture"
run_fixture_proof "a trailing comma before a call's ) on its own line is dropped" \
  "      if @token.type == TokenKind::NEWLINE && has_newlines
        write(\",\")" \
  "      if false
        write(\",\")" \
  "bench/fixtures/formatter_call_args_newline.fixture"
run_fixture_proof "the line a named argument breaks keeps a trailing space" \
  "      elsif @token.type != TokenKind::NEWLINE
        write(\" \")" \
  "      else
        write(\" \")" \
  "bench/fixtures/formatter_call_args_newline.fixture"
run_fixture_proof "a break before a &block argument is joined" \
  "      if @token.type == TokenKind::NEWLINE
        write_line
        write_indent(needed_indent)
        has_newlines = true" \
  "      if false
        write_line
        write_indent(needed_indent)
        has_newlines = true" \
  "bench/fixtures/formatter_call_args_newline.fixture"
run_fixture_proof "a break before a call's &.x block is joined" \
  "          if wrote_newline || @token.type == TokenKind::NEWLINE" \
  "          if wrote_newline" \
  "bench/fixtures/formatter_call_args_newline.fixture"
run_fixture_proof "a break after || or && is joined" \
  "    if found_comment || @token.type == TokenKind::NEWLINE
      if @inside_call_or_assign == 0
        next_indent = @inside_cond == 0 ? @indent + 2 : @indent" \
  "    if false
      if @inside_call_or_assign == 0
        next_indent = @inside_cond == 0 ? @indent + 2 : @indent" \
  "bench/fixtures/formatter_binop_wrap.fixture"
run_fixture_proof "a condition's wrapped && is indented two past the condition" \
  "next_indent = @inside_cond == 0 ? @indent + 2 : @indent" \
  "next_indent = @indent + 2" \
  "bench/fixtures/formatter_binop_wrap.fixture"
run_fixture_proof "an assigned value's wrapped || is not under its left side" \
  "      @inside_call_or_assign = @inside_call_or_assign + 1
      accept(node.value)" \
  "      accept(node.value)" \
  "bench/fixtures/formatter_binop_wrap.fixture"
run_fixture_proof "a wrapped || inside a call's arguments is not under its left side" \
  "    @inside_call_or_assign = @inside_call_or_assign + 1
    unless node.args.empty?" \
  "    unless node.args.empty?" \
  "bench/fixtures/formatter_binop_wrap.fixture"
run_fixture_proof "a block body inside an assigned call keeps the value's column" \
  "    @inside_call_or_assign = 0
    format_block_parts" \
  "    format_block_parts" \
  "bench/fixtures/formatter_binop_wrap.fixture"
run_fixture_proof "a wrapped binary operator call ignores the assigned value's column" \
  "          if @inside_call_or_assign == 0
            next_indent = @indent + 2" \
  "          if true
            next_indent = @indent + 2" \
  "bench/fixtures/formatter_binop_wrap.fixture"
# Several values after return, next, break and yield, a def that yields, parameter lists on their lines and a
# parameter's continuation (formatter_control_values.fixture). The parser makes one tuple of several values as
# hosted's parse_control_expression does; the formatter writes them back as a list unless the source wrote the
# tuple's braces. Keeping a single splat value out of a tuple is hosted's too, but the formatter writes `*a` either
# way, so that condition has no proof here.
CV="bench/fixtures/formatter_control_values.fixture"
BA="bench/fixtures/formatter_backslash_assign.fixture"
AC="bench/fixtures/formatter_args_comments.fixture"
prove_mutation "several values after return keep only the first" "$PARSER_SRC" \
  "    return first if a.size == 1 && !first.is_a?(Splat)" \
  "    return first" \
  -- check_fixture_mutation "$CV" || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
run_fixture_proof "several values after return are written with a tuple's braces" \
  "      if exp.is_a?(TupleLiteral) && opening_curly_brace_count < leading_tuple_depth(exp)" \
  "      if false" \
  "$CV"
run_fixture_proof "a second { after return is not counted" \
  "      elsif b == 123_u8
        if pos + 1 < source.bytesize" \
  "      elsif false
        if pos + 1 < source.bytesize" \
  "$CV"
run_fixture_proof "a {{ after return's { is counted as a tuple's" \
  "          break if after == 123_u8 || after == 37_u8" \
  "          nil" \
  "$CV"
run_fixture_proof "return( loses its parentheses" \
  "    if @token.type == TokenKind::OP_LPAREN
      has_parentheses = true" \
  "    if false
      has_parentheses = true" \
  "$CV"
run_fixture_proof "a space before return's ) is kept" \
  "        skip_space if has_parentheses" \
  "        nil" \
  "$CV"
run_fixture_proof "a wrapped value after return is not under its start" \
  "    @inside_call_or_assign = @inside_call_or_assign + 1
    result = format_args_simple(args, nil, @indent + 2, false)" \
  "    result = format_args_simple(args, nil, @indent + 2, false)" \
  "$CV"
run_fixture_proof "yield( loses its parentheses" \
  "    if @token.type == TokenKind::OP_LPAREN
      format_parenthesized_args(node.exps)" \
  "    if false
      format_parenthesized_args(node.exps)" \
  "$CV"
run_fixture_proof "a yield's ) on its own line is joined" \
  "    if @token.type == TokenKind::NEWLINE
      ends_with_newline = true" \
  "    if false
      ends_with_newline = true" \
  "$CV"
run_fixture_proof "a def that yields gets no (&)" \
  '      write("(&)")' \
  "      nil" \
  "$CV"
run_fixture_proof "a def with parameters that yields gets no &" \
  "    elsif yields
      write_indent(@indent) if wrote_newline" \
  "    elsif false
      write_indent(@indent) if wrote_newline" \
  "$CV"
run_fixture_proof "a yield in a def's body is not seen" \
  "    @found = true" \
  "    nil" \
  "$CV"
run_fixture_proof "a yield in a def's macro code is not seen" \
  "node.block_arg.nil? && (node.macro_yields || body_yields?(node.body))" \
  "node.block_arg.nil? && body_yields?(node.body)" \
  "$CV"
run_fixture_proof "a parameter's lines do not continue from the column after (" \
  "    @indent = @column + 1
    write_token(TokenKind::OP_LPAREN)" \
  "    write_token(TokenKind::OP_LPAREN)" \
  "$CV"
run_fixture_proof "a break after a def's ( is joined" \
  "    if @token.type == TokenKind::NEWLINE
      @indent = old_indent + 2" \
  "    if false
      @indent = old_indent + 2" \
  "$CV"
run_fixture_proof "a parameter list broken after ( loses its trailing comma" \
  'write(",") if has_more || (wrote_newline && @token.type == TokenKind::OP_COMMA) || write_trailing_comma' \
  'write(",") if has_more || (wrote_newline && @token.type == TokenKind::OP_COMMA)' \
  "$CV"
run_fixture_proof "a comment after a parameter's comma loses its line" \
  "      if found_comment
        just_wrote_newline = true" \
  "      if false
        just_wrote_newline = true" \
  "$CV"
run_fixture_proof "a yielding def's & follows the last parameter without a space" \
  "    elsif @token.type == TokenKind::OP_RPAREN && has_more && !just_wrote_newline" \
  "    elsif false" \
  "$CV"
run_fixture_proof "empty parameter parentheses are kept" \
  "    if args.empty? && block_arg.nil? && double_splat.nil?" \
  "    if false" \
  "$CV"
run_fixture_proof "a nested tuple's or hash's { opens {{" \
  '        write(" ")
        write_space_at_end = true' \
  "        write_space_at_end = true" \
  "$CV"
run_fixture_proof "a %-literal after { opens {%" \
  '         @token.type == TokenKind::OP_PERCENT || @token.raw.starts_with?("%"))
        write(" ")' \
  '         @token.type == TokenKind::OP_PERCENT)
        write(" ")' \
  "$CV"
run_fixture_proof "a {{ after a tuple's { is written against it" \
  "      if prefix == TokenKind::OP_LCURLY && i == 0 && !wrote_newline &&
         (@token.type == TokenKind::OP_LCURLY || @token.type == TokenKind::OP_LCURLY_LCURLY ||" \
  "      if prefix == TokenKind::OP_LCURLY && i == 0 && !wrote_newline &&
         (@token.type == TokenKind::OP_LCURLY ||" \
  "$CV"
# Backslash line continuations and a setter's or an index's value (formatter_backslash_assign.fixture).
run_fixture_proof "a backslash line continuation is joined" \
  '      if @token.passed_backslash_newline
        write(write_comma ? ", " : " ")' \
  '      if false
        write(write_comma ? ", " : " ")' \
  "$BA"
run_fixture_proof "a backslash continuation's indent outlives its statement" \
  "      accept_at(@indent, exp)
      skip_space(consume_newline: false)" \
  "      accept(exp)
      skip_space(consume_newline: false)" \
  "$BA"
run_fixture_proof "a binary operator call's right side gets a space after a backslash" \
  '          write(" ") unless passed_backslash_newline' \
  '          write(" ")' \
  "$BA"
run_fixture_proof "a call's argument gets a space after a backslash" \
  '      write(" ") unless passed_backslash_newline
      skip_space
      format_call_args(node, base_indent)' \
  '      write(" ")
      skip_space
      format_call_args(node, base_indent)' \
  "$BA"
run_fixture_proof "a backslash after an argument's comma is kept" \
  "        if @token.passed_backslash_newline
          write_line" \
  "        if false
          write_line" \
  "$BA"
run_fixture_proof "a setter's wrapped value is not under its start" \
  '      write(" ")
      @inside_call_or_assign = @inside_call_or_assign + 1
      accept(value)' \
  '      write(" ")
      accept(value)' \
  "$BA"
run_fixture_proof "a setter's value on the next line is joined" \
  "  private def accept_assign_value_after_equals(value : ASTNode) : Nil
    if @token.type == TokenKind::NEWLINE" \
  "  private def accept_assign_value_after_equals(value : ASTNode) : Nil
    if false" \
  "$BA"
run_fixture_proof "a setter's if value is not aligned under its keyword" \
  "    elsif @token.keyword?(Keyword::IF) || @token.keyword?(Keyword::CASE) || value.is_a?(MacroIf)
      write(\" \")
      accept_at(@column, value)" \
  "    elsif false
      write(\" \")
      accept_at(@column, value)" \
  "$BA"
run_fixture_proof "an index assignment's value bypasses the assigned value's rules" \
  "        skip_space
        accept_assign_value_after_equals(node.args.last)" \
  "        skip_space
        write(\" \")
        accept(node.args.last)" \
  "$BA"
# The rest of hosted's backslash bookkeeping is ported as written but has no proof: equivalent mutants on every input
# tried (formatter_backslash_assign.fixture's chained continuations). write_line clears the flag before skip_space adds
# the indent, so its `unless @passed_backslash_newline` never sees it set; the flag resets in format_binary, the binary
# operator call, skip_space(indent) and skip_space_or_newline(indent) all happen inside an indent that is restored
# right after, as each statement's own is (accept_at). write_line's `@indent - 2` is seen where a parameter list's
# line ends after a backslash break (`def g(a, \` / `b,` / `c)`).
run_fixture_proof "a backslash continuation's indent outlives its line" \
  '    @last_write = ""
    if @passed_backslash_newline
      @passed_backslash_newline = false
      @indent = @indent - 2' \
  '    @last_write = ""
    if @passed_backslash_newline
      @passed_backslash_newline = false' \
  "$BA"
run_fixture_proof "a backslash break between parameters shifts the def's body" \
  "    # A backslash break between parameters ends with them: hosted's body is indented as without it.
    @passed_backslash_newline = false" \
  "    # A backslash break between parameters ends with them: hosted's body is indented as without it." \
  "$BA"
# Comments after an argument's comma or an operand's operator, and a blank line before named arguments
# (formatter_args_comments.fixture).
run_fixture_proof "a comment after a call's trailing comma loses the comma" \
  "      found_comment = skip_space(column + 2, true) || found_comment" \
  "      found_comment = skip_space(column + 2) || found_comment" \
  "$AC"
run_fixture_proof "a comment after the comma before &.x loses the comma" \
  "          wrote_newline = skip_space(block_indent, true)" \
  "          wrote_newline = skip_space(block_indent)" \
  "$AC"
run_fixture_proof "a comment after || does not break the line" \
  "    if found_comment || @token.type == TokenKind::NEWLINE
      if @inside_call_or_assign == 0
        next_indent = @inside_cond == 0 ? @indent + 2 : @indent" \
  "    if @token.type == TokenKind::NEWLINE
      if @inside_call_or_assign == 0
        next_indent = @inside_cond == 0 ? @indent + 2 : @indent" \
  "$AC"
run_fixture_proof "a comment after a binary operator call does not break the line" \
  "        if found_comment || @token.type == TokenKind::NEWLINE
          # Hosted: two past" \
  "        if @token.type == TokenKind::NEWLINE
          # Hosted: two past" \
  "$AC"
run_fixture_proof "a blank line before named arguments is dropped" \
  "      if do_consume_newlines
        consume_newlines" \
  "      if false
        consume_newlines" \
  "$AC"
# Heredoc bodies after the opener's line, in order (formatter_heredoc_lines.fixture).
HL="bench/fixtures/formatter_heredoc_lines.fixture"
run_fixture_proof "a heredoc's body is not written after its opener's line" \
  "    if @token.type == TokenKind::NEWLINE && !@heredocs.empty? && !@consuming_heredocs" \
  "    if false && @token.type == TokenKind::NEWLINE && !@heredocs.empty? && !@consuming_heredocs" \
  "$HL"
run_fixture_proof "a heredoc's body starts on its opener's line" \
  "      write_line
      consume_heredocs" \
  "      consume_heredocs" \
  "$HL"
run_fixture_proof "two heredocs opened on one line are written in reverse" \
  "    heredocs.each_with_index do |heredoc, index|
      @lexer.heredocs_waiting = heredocs.size - 1 - index
      @last_is_heredoc = true" \
  "    heredocs.reversed.each_with_index do |heredoc, index|
      @lexer.heredocs_waiting = heredocs.size - 1 - index
      @last_is_heredoc = true" \
  "$HL"
run_fixture_proof "a heredoc's terminator does not end its line" \
  "      write(@token.raw)
      write_line
      next_token
    end
    @consuming_heredocs = false" \
  "      write(@token.raw)
      next_token
    end
    @consuming_heredocs = false" \
  "$HL"
run_fixture_proof "the line break after a heredoc's opener takes the blank lines after it" \
  "      @lexer.heredocs_waiting = @heredocs.size
      write(@token.raw)" \
  "      @lexer.heredocs_waiting = 0
      write(@token.raw)" \
  "$HL"
run_fixture_proof "a heredoc line's removed indent before an interpolation is not taken first" \
  "      if @token.type == TokenKind::STRING && @token.raw.bytesize == node.heredoc_indent && blank?(@token.raw)" \
  "      if false" \
  "$HL"
# A backslash between string literals (formatter_string_continuation.fixture).
SC="bench/fixtures/formatter_string_continuation.fixture"
run_fixture_proof "a string's backslash continuation is not followed" \
  "        if space_slash_newline?" \
  "        if false" \
  "$SC"
run_fixture_proof "a continued string's next literal is not under its first quote" \
  "          @string_continuation = @string_continuation + 1
          @indent = column" \
  "          @string_continuation = @string_continuation + 1" \
  "$SC"
run_fixture_proof "a literal after a comment is taken into the continued string" \
  "          continued = !found_comment && @token.type == TokenKind::DELIMITER_START" \
  "          continued = @token.type == TokenKind::DELIMITER_START" \
  "$SC"
run_fixture_proof "an interpolated string's continuation is not followed" \
  "      if @token.type == TokenKind::DELIMITER_END
        break if is_heredoc" \
  "      if false
        break if is_heredoc" \
  "$SC"
run_fixture_proof "an interpolated string's continued literal is not under its first quote" \
  "        @indent = column if @string_continuation == 0" \
  "        nil" \
  "$SC"
run_fixture_proof "a string written as an interpolation loses its braces" \
  "          # A string written as an interpolation (\`#{\"x\"}\`, or \`#{__DIR__}\`).
          delimiter_state = @token.delimiter_state
          write(@token.raw)" \
  "          # A string written as an interpolation (\`#{\"x\"}\`, or \`#{__DIR__}\`).
          delimiter_state = @token.delimiter_state" \
  "$SC"
run_fixture_proof "a literal written as an interpolation in a string loses its braces" \
  "          # folds into this string; its own tokens are written in the braces.
          delimiter_state = @token.delimiter_state
          write(@token.raw)" \
  "          # folds into this string; its own tokens are written in the braces.
          delimiter_state = @token.delimiter_state" \
  "$SC"
# A when with several values (formatter_when_values.fixture): the space after a comma, a line break and a comment
# after it, the next value under the first.
WV="bench/fixtures/formatter_when_values.fixture"
run_fixture_proof "a when's next value is not written under the first after a line break" \
  "        write_indent(base_indent) if next_needs_indent" \
  "        nil" \
  "$WV"
run_fixture_proof "a line break after a when's comma is dropped" \
  "            if found_comment || @token.type == TokenKind::NEWLINE
              write_line unless found_comment" \
  "            if found_comment
              write_line unless found_comment" \
  "$WV"
# Macro control in a lib body (formatter_lib_macro.fixture): a branch's text is read as a lib body, its funs without
# a body, by a formatter that knows it is in a lib (`fun write(Int32, UInt8*, UInt64)`); a fun's `...`, `T*` as
# written, a macro for's body, a C struct's fields that share a type, and a `begin` block's `end`.
LM="bench/fixtures/formatter_lib_macro.fixture"
run_fixture_proof "a lib's macro body is read as top-level code" \
  "    nodes = @inside_lib > 0 ? parser.parse_lib_body : parser.parse" \
  "    nodes = parser.parse" \
  "$LM"
run_fixture_proof "a lib's macro body is formatted as if outside the lib" \
  "    formatter.inside_lib = @inside_lib" \
  "    formatter.inside_lib = 0" \
  "$LM"
run_fixture_proof "a lib fun's parameter given only as a type is read as a name" \
  "    if @inside_lib > 0 && @token.type != TokenKind::IDENT" \
  "    if false" \
  "$LM"
run_fixture_proof "a fun's variadic ... is dropped" \
  "    format_def_args(node.args, nil, nil, nil, false, node.varargs)" \
  "    format_def_args(node.args, nil, nil, nil, false)" \
  "$LM"
run_fixture_proof "T* is written as a generic" \
  "    if node.suffix == Generic::Suffix::Asterisk" \
  "    if false" \
  "$LM"
prove_mutation "the parser does not mark T* as written" "$PARSER_SRC" \
  "[type] of ASTNode, nil, Generic::Suffix::Asterisk)" \
  "[type] of ASTNode)" \
  -- check_fixture_mutation "$LM" || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
run_fixture_proof "a macro for's body is written as it was typed" \
  "    format_macro_contents(node.body)" \
  "    accept(node.body)" \
  "$LM"
run_fixture_proof "a C struct's fields that share a type are refused" \
  "    if @token.type == TokenKind::OP_COMMA
      @exp_needs_indent = false" \
  "    if false
      @exp_needs_indent = false" \
  "$LM"
run_fixture_proof "a begin block loses its end" \
  "      write(\"begin\")
      has_begin = true" \
  "      write(\"begin\")" \
  "$LM"
run_fixture_proof "a C struct takes no blank line around it" \
  "    when Def, ClassDef, LibDef, CStructOrUnionDef, TraitDef, EnumDef, ImplDef, Macro" \
  "    when Def, ClassDef, LibDef, TraitDef, EnumDef, ImplDef, Macro" \
  "$LM"
# Literals over several lines (formatter_literal_lines.fixture), as hosted's format_literal_elements.
LL="bench/fixtures/formatter_literal_lines.fixture"
run_fixture_proof "a literal's elements after a newline are joined onto one line" \
  "        if @token.type == TokenKind::NEWLINE
          if last && !found_comment && !wrote_comma" \
  "        if false
          if last && !found_comment && !wrote_comma" \
  "$LL"
run_fixture_proof "a literal's newline after the opener is dropped" \
  "    if found_comment || @token.type == TokenKind::NEWLINE
      offset = @indent + 2" \
  "    if found_comment
      offset = @indent + 2" \
  "$LL"
# A regex literal's flags (`/a/i`, `/a b/x`, an interpolated `/#{pat}d/i`) are written after its closing slash, as
# hosted's format_regex_modifiers.
RX="bench/fixtures/bodies_regex_literal.iyi"
run_fixture_proof "a regex literal's flags are written after its closing slash" \
  "      if char == 'i' || char == 'm' || char == 'x'" \
  "      if false" \
  "$RX"
run_fixture_proof "an interpolated regex literal is written as an interpolation" \
  "    if @token.type == TokenKind::DELIMITER_START && node.value.is_a?(StringInterpolation)" \
  "    if false" \
  "$RX"
run_fixture_proof "an interpolated regex literal's flags follow its closing slash" \
  "        format_regex_modifiers if is_regex" \
  "        nil" \
  "$RX"
# `with <scope> yield` (bodies_with_yield.iyi), a metaclass restriction `T.class`
# (bodies_undefined_virtual_metaclass.iyi) and a generic module's type variables (bodies_module_getter_generic.iyi),
# as hosted's visit(Yield), visit(Metaclass) and format_type_vars.
run_fixture_proof "a with yield's scope is written without the space after with" \
  '      write_keyword(Keyword::WITH, " ")' \
  '      write_keyword(Keyword::WITH)' \
  "bench/fixtures/bodies_with_yield.iyi"
run_fixture_proof "a metaclass restriction has no visit" \
  "  def visit(node : Metaclass) : Bool" \
  "  def visit_unported(node : Metaclass) : Bool" \
  "bench/fixtures/bodies_undefined_virtual_metaclass.iyi"
run_fixture_proof "a generic module's type variables are not written" \
  "    format_type_vars(node.type_vars, node.splat_index)" \
  "    nil" \
  "bench/fixtures/bodies_module_getter_generic.iyi"
# A wrapped operand's column is 2 at column 0 inside an argument list or an assigned value (`column == 0 ? 2`), as
# hosted's; no input reaches it there (every such operand starts at an indent of at least 2), so it has no proof.
echo "  $MUTATIONS_RUN mutation proofs run"

echo
if [ "$status" -eq 0 ]; then
  echo "== ALL SELFHOST FORMATTER CHECKS PASSED"
else
  echo "== SELFHOST FORMATTER CHECKS FAILED"
fi
exit $status
