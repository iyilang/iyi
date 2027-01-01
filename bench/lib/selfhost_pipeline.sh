#!/usr/bin/env bash
# The typed pipeline, one program at a time (SPEC 2.1, S3): the tool built from source with
# `--pipeline typed` (src/compiler/compiler.iyi `Compiler#compile` and `typed_module`, src/compiler/lower/program.iyi),
# measured against the hosted compiler on the fixtures the four lowering gates read, and on the
# programs of more than one unit (lowunit_*), which only this pipeline assembles: an imported unit's
# code runs in the program, and the lowering gates read one file.
#
# For each fixture (bench/fixtures/lower_*, lowcall_*, lowprim_*, lowglob_*, lowunit_*, and pointerof_call_refused, which
# hosted refuses too and so is not named lower_*: lower_core_1 lowers every one of those and compares it with hosted's):
#   - the tool runs with --probe-phase and reaches a phase: parse, declarations, bodies, lower,
#     verify, native, link. A refusal names its phase on stdout and exits 1 with no output file.
#   - a fixture that reaches link is run; its stdout and exit status must equal the hosted
#     executable (built with --prelude empty, except lowglob_cvar_lazy, lowglob_cvar_lazy_aggregate,
#     lowglob_cvar_lazy_inherited and lowglob_cvar_lazy_tls, which use the lowglob_abi prelude). That is run-equal.
#   - a fixture that reaches link and differs is a failure. A refused fixture must exit nonzero
#     and write no output.
# The floor (bench/selfhost_pipeline.floor) records the phase each fixture reaches. A phase may
# only rise; SELFHOST_PIPELINE_RAISE=1 writes the phases this host measured for its own rows: the
# plain rows on macOS arm64, the @linux-x86_64 rows on Linux x86_64. A row that is not the host's
# is never written, and neither is the table floor off macOS arm64. The rows under ROOTS are the
# prelude programs and the compiler's own tools, measured with --prelude and the iyi prelude on
# IYI_PATH; they are recorded and must not fall.
# On Linux x86_64 and on Windows x86_64 the fixtures, hello and parse are also built for the host's own
# target (--target x86_64-unknown-linux-gnu: a static ELF with no libc, or one linked with glibc by the host's
# cc when it calls C beyond the C subset; --target x86_64-pc-windows-msvc: a PE image that imports by the linker's
# table) and run against the hosted executable. Those rows are "<repo file>@linux-x86_64 <phase>" and
# "<repo file>@windows-x86_64 <phase>" in the same floor, under the same rule. A Windows fixture that calls a C
# function stops at native there: the PE linker's import table lists no C library function a fixture calls.
#
# Mutation proofs patch the tool's own code (the typed branch, the program assembly, the tool's
# refusal path), rebuild the tool, and require the check to fail. prove_mutation refuses a patch
# that changes nothing.
#
# The gate is seven gates in CI. bench/selfhost_pipeline_1_exercise.sh to bench/selfhost_pipeline_6_exercise.sh run
# this script with MUTATION_PART=1/6 to 6/6 (bench/lib/mutation.sh) and PIPELINE_TABLE=skip: each part runs every
# check but section 6's refusal table, and but the mutation proofs the other parts' shares hold.
# bench/selfhost_pipeline_table_exercise.sh runs it with PIPELINE_TABLE=only: the tool is built and section 6 alone is
# made (bench/lib/selfhost_pipeline_table.sh). Between the seven, every proof and every check is made at least once,
# and the table once. It was one gate, which took 10,800 s of its 10,800 on a slow Linux runner (run 49898366247,
# cancelled at the job limit), then two parts, then three parts and the table. Run 50583358814 measured those: the
# table gate took 644 s on Linux and 417 s on Windows, so the proofs are the cost, and the thirds were not even:
# Linux 6,200 s and 5,363 s for parts 1 and 2 and more than 9,000 s for part 3 (not finished); Windows 4,459 s for
# part 2, 7,190 s for part 3, and part 1 cancelled at the 150 minutes of its job. Run by itself the script makes every
# check and proof, and is the one that raises the floors and the table.
#
#   bash bench/lib/selfhost_pipeline.sh
set -u
status=0
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then
  echo "  FAIL: a functional Python interpreter is required for fixture termination status" >&2
  exit 1
fi
REPO_NATIVE="$(native_path "$REPO")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
. "$REPO/bench/floor_base.sh" || exit 1
IYI="${IYI_COMPILER:-$REPO/bin/iyi}"
. "$REPO/bench/lib/mutation.sh"
. "$REPO/bench/lib/work_bound.sh"
# The six parts' deal of the proofs (bench/lib/mutation.sh MUTATION_DEAL): the checksums modulo 50, which part holds each.
# By checksum modulo 5 alone, as five parts, the parts took in run 50611946162 3,489 to 6,799 s on Linux (part 4 the
# longest) and 3,195 to 5,631 s on Windows (part 1 did not finish in its shard), so some checksums of each part, and
# one more of part 5, make a sixth part, and six move between the five: one of part 4 to part 1, two to part 2, and
# one each of parts 1, 2 and 3 to part 5.
case "${MUTATION_PART:-}" in
  */6) MUTATION_DEAL="6 6 6 6 6 1 2 3 4 6 1 2 3 4 5 1 2 3 4 5 1 2 3 4 5 1 2 3 4 5 1 2 3 4 5 1 2 3 2 5 1 2 3 2 5 5 5 5 1 5" ;;
esac
. "$REPO/bench/lib/pipeline_report.sh"
# macOS's TMPDIR ends with a `/`; a work directory spelled with `//` is a path hosted names collapsed (the R-3 sentence through a
# linked working directory prints it so), so the directory is made under the name without the trailing separator.
WORK_ROOT="${TMPDIR:-/tmp}"
WORK_ROOT="${WORK_ROOT%/}"
WORK="$(mktemp -d "${WORK_ROOT:-/}/iyi-pipeline.XXXXXX")" || exit 1
ARTIFACT_DIR="${PIPELINE_ARTIFACT_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/iyi-pipeline-artifacts.XXXXXX")}"
mkdir -p "$ARTIFACT_DIR"
echo "  table sidecars: $ARTIFACT_DIR"
trap 'rm -rf "$WORK"' EXIT
WORK_NATIVE="$(native_path "$WORK")" || exit 1
CAN_RUN_MACHO=0
if [ "$HOST_OS" = darwin ] && [ "$HOST_ARCH" = arm64 ]; then
  CAN_RUN_MACHO=1
else
  host_limited "selfhost_pipeline: arm64 Mach-O execution, signature checks, and run-equal floors require macOS arm64; cross-host emission and IR checks remain enabled"
fi
# x86_64 Linux programs are built and run on a Linux x86_64 host, and x86_64 Windows programs on a Windows x86_64
# host, beside the darwin-target checks: the host's own target, OWN_TARGET, with the rows OWN_ROWS.
CAN_RUN_ELF=0
CAN_RUN_OWN=0
LINUX_TARGET=x86_64-unknown-linux-gnu
OWN_TARGET=""
OWN_ROWS="@$HOST_ID"
if [ "$HOST_ID" = linux-x86_64 ]; then CAN_RUN_ELF=1; CAN_RUN_OWN=1; OWN_TARGET=$LINUX_TARGET; fi
if [ "$HOST_ID" = windows-x86_64 ]; then CAN_RUN_OWN=1; OWN_TARGET=x86_64-pc-windows-msvc; fi
FLOOR="$REPO/bench/selfhost_pipeline.floor"
TOOL_SRC="$REPO/src/compiler/tools/compile_native.iyi"
PROGRAM_SRC="$REPO/src/compiler/lower/program.iyi"
LOWER_SRC="$REPO/src/compiler/lower/lower.iyi"
COMPILER_SRC="$REPO/src/compiler/compiler.iyi"
LOADER_SRC="$REPO/src/compiler/loader.iyi"
WORKING_DIR_SRC="$REPO/src/compiler/foundation/working_dir.iyi"
ROOTS="samples/iyi/hello.iyi src/compiler/tools/parse.iyi src/compiler/tools/compile_native.iyi"
# PIPELINE_TABLE: "all" (the default) makes every check, as run by itself; "skip" leaves out section 6's refusal table,
# which bench/selfhost_pipeline_1_exercise.sh to _3_ do; "only" builds the tool and makes section 6 alone, which is
# bench/selfhost_pipeline_table_exercise.sh.
PIPELINE_TABLE="${PIPELINE_TABLE:-all}"
case "$PIPELINE_TABLE" in
  all|skip|only) ;;
  *) echo "bench/lib/selfhost_pipeline.sh: PIPELINE_TABLE=$PIPELINE_TABLE: want all, skip or only" >&2; exit 2 ;;
esac

# The compile_native root is the compiler's own tool. Built from source as section 3 builds it (--pipeline typed
# --prelude --probe-phase, for darwin), it reaches link; measured on 2026-12-01 (peak RSS, wall time):
#   main box, Linux x86_64 (8 GB cap), at b25822e45   root 3.49 GiB, 49.8 s; the tool 2.90 GiB; hosted root 2.13 GiB
#   tmac, macOS arm64 (16 GB), at 015d50091            root 3.21 GiB, 46.8 s; the tool 2.87 GiB; hosted root 2.00 GiB
# Section 6 builds it once more with --keep-going, and the gate's steps run one at a time, so its peak is the root's.
# 12 GB is over three times the larger peak. A host reports whole GB rounded down: GitHub's 16 GB ubuntu-24.04
# reports 15 and the project's Macs 16, so both run the root (and so does the 16 GB windows-2025, where this gate is
# a known failure in bench/selfhost_gates.known); GitHub's 7 GB macos-15, where the root would leave the runner and
# the system under 4 GB, skips it and still exercises hello and parse.
ROOT_MIN_GB="${SELFHOST_PIPELINE_ROOT_MIN_GB:-12}"
if [ -n "${SELFHOST_PIPELINE_HOST_GB:-}" ]; then
  HOST_GB="$SELFHOST_PIPELINE_HOST_GB"
elif [ "$HOST_OS" = darwin ]; then
  HOST_GB="$({ /usr/sbin/sysctl -n hw.memsize 2>/dev/null || sysctl -n hw.memsize; } | awk '{printf "%.0f", int($1 / 1073741824)}')"
elif [ "$HOST_OS" = windows ]; then
  HOST_GB="$(powershell.exe -NoProfile -NonInteractive -Command '[math]::Floor((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)' | tr -d '\r\n')"
else
  HOST_GB="$(awk '/^MemTotal:/ {printf "%.0f", int($2 / 1048576); found=1} END {if (!found) exit 1}' /proc/meminfo)"
fi
case "$HOST_GB:$ROOT_MIN_GB" in
  *[!0-9:]*|:*|*:) echo "FAIL: cannot determine valid host or required memory in GB" >&2; exit 1 ;;
esac
SKIP_COMPILE_NATIVE=0
[ "$HOST_GB" -lt "$ROOT_MIN_GB" ] && SKIP_COMPILE_NATIVE=1
COMPILE_NATIVE_ROOT="src/compiler/tools/compile_native.iyi"

# Whether this host owns the floor row named by $1 (section 4 explains the rows; section 6 needs it to write the table floor).
row_is_ours() {
  case "$1" in
    *@"$HOST_ID") return 0 ;;
    *@*) return 1 ;;
    *) [ "$HOST_ID" = darwin-arm64 ] ;;
  esac
}

rank() {
  case "$1" in
    none) echo 0 ;; parse) echo 1 ;; declarations) echo 2 ;; bodies) echo 3 ;; lower) echo 4 ;;
    verify) echo 5 ;; native) echo 6 ;; link) echo 7 ;; run-equal) echo 8 ;; *) echo -1 ;;
  esac
}

# The phase a tool probe reached: the last `reached:` line. A refusal that exits the process (refuse_port)
# prints no `reached:` line, so the last passed phase is read instead.
probe_phase() {
  awk '/^reached:/ { r = $2; found = 1 } /^\[phase\] [a-z]+: pass$/ { p = $2; sub(":", "", p) } END { if (found) print r; else print p }' "$1"
}

# Builds the host executable at $2$EXE. A failed hosted build is never a
# caught mutation; keep the actual compiler diagnostics.
build_tool() {
  if ! gate_run "$IYI" build -o "$(native_path "$2$EXE")" "$(native_path "$1")" > "$2.build.log" 2>&1; then
    echo "  INVALID: hosted build failed for $1" >&2
    cat "$2.build.log" >&2
    return 2
  fi
}

# site_build OUT: the tool, for a check of a macro's place. A `{{ }}` in a top-level expression is expanded where the
# declarations pass reads it, before anything after it is declared. Sites the body typer expands (LATE_SITES=1, for the proofs
# of the rules that hide what stands after a site) are expanded with the whole program declared, and only there the rules show.
site_build() {
  if [ "${LATE_SITES:-0}" = 1 ]; then
    mutation_with_line "$REPO/src/compiler/semantic/main_visitor.iyi" \
      '    @program.nested_site_expansions[node.object_id]?' '    nil' \
      build_tool "$TOOL_SRC" "$1"
  else
    build_tool "$TOOL_SRC" "$1"
  fi
}

# cast_members_check <check...>: runs a check with the lowering's rule that takes any value but a tuple under a union member
# it implements switched back to references alone. That rule also takes what the rules proved with this check take.
cast_members_check() {
  mutation_with_line "$REPO/src/compiler/lower/cast.iyi" \
    '  if !member && !(value_type.is_a?(TupleInstanceType) || value_type.is_a?(NamedTupleInstanceType))' \
    '  if !member && TypeQueries.reference_like?(value_type)' \
    mutation_with_line "$REPO/src/compiler/lower/cast.iyi" \
    '      if !(vt.is_a?(TupleInstanceType) || vt.is_a?(NamedTupleInstanceType)) && vt.implements?(ut)' \
    '      if TypeQueries.reference_like?(vt) && vt.implements?(ut)' \
    "$@"
}

# A shell status alone cannot distinguish exit 145 from signal 17 or a
# deliberate exit 124 from timeout. Record the child termination separately.
# The stem's native path is $WORK_NATIVE/STEM, not cygpath's: MSYS cygpath resolves a path with no file to its
# `.exe` sibling, so with STEM.exe written, `native_path "$WORK/STEM"` names the executable and the runner's
# STEM.status landed beside it as STEM.exe.status.
run_fixture() {
  local executable="$1" stem="$2" seconds="${RUN_FIXTURE_TIMEOUT:-30}"
  shift 2
  RUN_KIND=error
  RUN_STATUS=
  if ! "$PY" - "$(native_path "$executable")" "$WORK_NATIVE/$stem" "$seconds" "$@" <<'PY'
import os
import signal
import subprocess
import sys

executable, stem, seconds = sys.argv[1:4]
with open(stem + ".out", "wb") as out, open(stem + ".err", "wb") as err:
    try:
        child = subprocess.Popen([executable] + sys.argv[4:], stdout=out, stderr=err,
                                 start_new_session=(os.name != "nt"))
        try:
            rc = child.wait(timeout=float(seconds))
            result = f"exit {rc}" if rc >= 0 else f"signal {-rc}"
        except subprocess.TimeoutExpired:
            if os.name == "nt":
                child.kill()
            else:
                os.killpg(child.pid, signal.SIGKILL)
            child.wait()
            result = "timeout"
    except OSError as exc:
        result = f"error {exc}"
# newline="\n": Windows' text mode would end the line "\r\n", and `read` keeps the "\r" in the status.
with open(stem + ".status", "w", encoding="utf-8", newline="\n") as status_file:
    print(result, file=status_file)
PY
  then
    echo "  INVALID: fixture runner failed for $executable" >&2
    return 1
  fi
  read -r RUN_KIND RUN_STATUS <"$WORK/$stem.status"
  case "$RUN_KIND" in exit|signal|timeout) return 0 ;; esac
  echo "  INVALID: could not execute $executable: $(cat "$WORK/$stem.status")" >&2
  return 1
}

# Keep normal high statuses distinct from signals and timeouts in the runner
# itself, independently of any particular compiler fixture.
runner_python="$(command -v "$PY")"
for runner_exit in 124 127 145 230 255; do
  if ! run_fixture "$runner_python" "runner.exit.$runner_exit" -c \
      'import sys; sys.exit(int(sys.argv[1]))' "$runner_exit" ||
     [ "$RUN_KIND" != exit ] || [ "$RUN_STATUS" != "$runner_exit" ]; then
    echo "  FAIL: runner misclassified normal exit $runner_exit as $RUN_KIND $RUN_STATUS" >&2
    exit 1
  fi
done
if [ "$HOST_OS" != windows ]; then
  if ! run_fixture "$runner_python" runner.signal -c \
      'import os, signal; os.kill(os.getpid(), signal.SIGTERM)' ||
     [ "$RUN_KIND" != signal ] || [ "$RUN_STATUS" != 15 ]; then
    echo "  FAIL: runner did not identify SIGTERM ($RUN_KIND $RUN_STATUS)" >&2
    exit 1
  fi
fi
if ! RUN_FIXTURE_TIMEOUT=0.25 run_fixture "$runner_python" runner.timeout -c 'import time; time.sleep(5)' ||
   [ "$RUN_KIND" != timeout ]; then
  echo "  FAIL: runner did not identify timeout ($RUN_KIND $RUN_STATUS)" >&2
  exit 1
fi

echo "== 1. The tool builds from source with bin/iyi and links no LLVM"
if ! build_tool "$TOOL_SRC" "$WORK/tool"; then
  exit 1
fi
case "$HOST_OS" in
  darwin) otool -L "$WORK/tool$EXE" >"$WORK/dependencies.log" 2>&1 || { cat "$WORK/dependencies.log" >&2; exit 1; } ;;
  linux) readelf -d "$WORK/tool$EXE" >"$WORK/dependencies.log" 2>&1 || { cat "$WORK/dependencies.log" >&2; exit 1; } ;;
  windows)
    DUMPBIN="$(find_dumpbin || true)"
    [ -n "$DUMPBIN" ] || { echo "  FAIL: dumpbin is required for the dependency check" >&2; exit 1; }
    "$DUMPBIN" -nologo -dependents "$(native_path "$WORK/tool$EXE")" >"$WORK/dependencies.log" 2>&1 || { cat "$WORK/dependencies.log" >&2; exit 1; }
    ;;
esac
if grep -qi llvm "$WORK/dependencies.log"; then
  echo "  FAIL: the tool links LLVM"
  cat "$WORK/dependencies.log"
  exit 1
fi
echo "  the tool builds and links no LLVM"

if [ "$PIPELINE_TABLE" = only ]; then
  echo
  . "$REPO/bench/lib/selfhost_pipeline_table.sh"
  echo
  if [ "$status" -eq 0 ]; then
    echo "== ALL CHECKS PASSED"
  else
    echo "== SOME CHECKS FAILED"
  fi
  exit "$status"
fi

echo
echo "== 2. Each fixture: the typed pipeline against the hosted executable"
: >"$WORK/measured"
record_phase() { printf '%s %s\n' "$1" "$2" >>"$WORK/measured"; }
measured_phase() {
  awk -v key="$1" '$1 == key { print $2; found=1; exit } END { if (!found) print "missing" }' "$WORK/measured"
}
run_equal=0
refused=0
failed=0
total=0
fixtures=""
for g in lower_ lowcall_ lowprim_ lowglob_ lowunit_ pointerof_call_refused; do
  for f in "$REPO"/bench/fixtures/${g}*.iyi; do
    [ "$(basename "$f")" = "lowglob_cvar_lazy_ir.iyi" ] && continue # Structural IR fixture, not a standalone program.
    [ -f "$f" ] && fixtures="$fixtures $f"
  done
done
for fixture in $fixtures; do
  name="$(basename "$fixture" .iyi)"
  rel="bench/fixtures/$name.iyi"
  total=$((total + 1))
  out="$WORK/$name$EXE"
  gate_run "$WORK/tool$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/$name$EXE" --pipeline typed --probe-phase > "$WORK/$name.probe" 2> "$WORK/$name.err"
  ts=$?
  reached="$(probe_phase "$WORK/$name.probe")"
  if [ "$ts" -eq 0 ] && [ "$reached" = "link" ] && [ -f "$out" ]; then
    # A framework is a darwin link: another host's linker refuses `-framework`, so the hosted reference is built
    # where the typed executable runs. The typed pipeline's link above still counts on every host.
    if [ "$CAN_RUN_MACHO" -eq 0 ] && grep -q '^@\[Link(framework: ' "$fixture"; then
      host_limited "selfhost_pipeline: $name links a darwin framework; the hosted reference links on macOS arm64 only"
      echo "  $name: link (arm64 Mach-O execution not available on $HOST_ID)"
      record_phase "$rel" link; continue
    fi
    prelude=empty
    hosted_path="$REPO_NATIVE/src"
    if [ "$name" = lowglob_cvar_lazy ] || [ "$name" = lowglob_cvar_lazy_aggregate ] || [ "$name" = lowglob_cvar_lazy_inherited ] || [ "$name" = lowglob_cvar_lazy_tls ]; then
      prelude=iyi/prelude
      path_sep=:
      [ "$HOST_OS" = windows ] && path_sep=';'
      hosted_path="$REPO_NATIVE/bench/fixtures/lowglob_abi$path_sep$hosted_path"
    fi
    if ! IYI_PATH="$hosted_path" gate_run "$IYI" build --prelude "$prelude" -o "$WORK_NATIVE/$name.hosted$EXE" "$(native_path "$fixture")" > "$WORK/$name.hosted.log" 2>&1; then
      echo "  $name: FAILED, the hosted compiler does not build the fixture"
      cat "$WORK/$name.hosted.log"
      failed=$((failed + 1)); record_phase "$rel" link; continue
    fi
    if [ "$CAN_RUN_MACHO" -eq 0 ]; then
      echo "  $name: link (arm64 Mach-O execution not available on $HOST_ID)"
      record_phase "$rel" link; continue
    fi
    if ! codesign -v --strict "$out" > /dev/null 2>&1; then
      echo "  $name: FAILED, native signature invalid"
      failed=$((failed + 1)); record_phase "$rel" link; continue
    fi
    run_fixture "$out" "$name.typed" || :
    tkind="$RUN_KIND"; tstat="$RUN_STATUS"
    run_fixture "$WORK/$name.hosted$EXE" "$name.hosted" || :
    hkind="$RUN_KIND"; hstat="$RUN_STATUS"
    if [ "$tkind" = exit ] && [ "$hkind" = exit ] &&
       pipeline_outputs_equal "$tstat" "$hstat" "$WORK/$name.typed.out" "$WORK/$name.hosted.out" &&
       cmp -s "$WORK/$name.typed.err" "$WORK/$name.hosted.err"; then
      echo "  $name: run-equal (status $hstat, stdout and stderr identical)"
      run_equal=$((run_equal + 1)); record_phase "$rel" run-equal
    else
      echo "  $name: FAILED, typed $tkind $tstat, hosted $hkind $hstat, or output differs"
      echo "  typed stdout/stderr:"; cat "$WORK/$name.typed.out" "$WORK/$name.typed.err"
      echo "  hosted stdout/stderr:"; cat "$WORK/$name.hosted.out" "$WORK/$name.hosted.err"
      failed=$((failed + 1)); record_phase "$rel" link
    fi
  elif [ "$ts" -eq 1 ] && [ "$reached" != "link" ] && [ ! -e "$out" ] &&
       { grep -q '^iyi-compile-native: ' "$WORK/$name.err" || port_refusal "$ts" "$WORK/$name.err"; }; then
    refusal="$(awk '/: fail: / { print; exit }' "$WORK/$name.probe" | cut -c1-140)"
    [ -z "$refusal" ] && refusal="$(awk 'NR==1' "$WORK/$name.err" | cut -c1-140)"
    echo "  $name: refused after $reached, exit $ts, no output: $refusal"
    refused=$((refused + 1)); record_phase "$rel" "${reached:-none}"
  else
    echo "  $name: FAILED, exit $ts, reached $reached, output file present: $([ -e "$out" ] && echo yes || echo no)"
    cat "$WORK/$name.probe" "$WORK/$name.err"
    failed=$((failed + 1)); record_phase "$rel" "${reached:-none}"
  fi
done
echo "  fixtures: $run_equal run-equal of $total, $refused refused with no output, $failed failed"

echo
echo "== 2b. A float to a 128-bit integer: the hosted build's answers are compiler-rt's"
# bench/fixtures/fixint128/values.iyi exits with the number of the first of its 50 conversions whose answer is not
# compiler-rt's. On Linux and darwin LLVM calls compiler-rt (or libgcc) for each, which is what the expected values
# were measured against; an MSVC link has neither, and the conversion is the module's own `__iyi_fix*ti`
# (codegen/primitives.cr, iyi_fixint_fun), so on Windows this is what holds that copy to compiler-rt.
fixint_check() {
  local fixint_status
  if ! IYI_PATH="$REPO_NATIVE/src" gate_run "$IYI" build --prelude empty -o "$WORK_NATIVE/fixint128$EXE" "$(native_path "$REPO/bench/fixtures/fixint128/values.iyi")" > "$WORK/fixint128.log" 2>&1; then
    echo "  INVALID: the hosted compiler does not build bench/fixtures/fixint128/values.iyi"
    cat "$WORK/fixint128.log"
    return 2
  fi
  gate_run "$WORK/fixint128$EXE" > /dev/null 2>&1
  fixint_status=$?
  if [ "$fixint_status" -ne 0 ]; then
    echo "  conversion $fixint_status of bench/fixtures/fixint128/values.iyi is not compiler-rt's answer"
    return 1
  fi
}
if fixint_check; then
  echo "  50 conversions, checked and saturating, from Float32 and Float64: every answer is compiler-rt's"
  # The program's answer is what the section reads: one expected value moved off compiler-rt's must fail it.
  prove_mutation "a conversion's answer is not compared with compiler-rt's" "$REPO/bench/fixtures/fixint128/values.iyi" \
    'expect(1, d_chk_i(1.5) == 1_i128)' 'expect(1, d_chk_i(1.5) == 2_i128)' -- fixint_check || status=1
else
  echo "  FAIL: the hosted build's 128-bit conversions are not compiler-rt's"
  status=1
fi

echo
echo "== 3. The prelude programs and the compiler's own tools: the phase each reaches"
for root in $ROOTS; do
  if [ "$SKIP_COMPILE_NATIVE" -eq 1 ] && [ "$root" = "$COMPILE_NATIVE_ROOT" ]; then
    echo "  SKIPPED by host: $root needs $ROOT_MIN_GB GB, this host has $HOST_GB GB"
    continue
  fi
  rel="$root"
  name="$(basename "$root" .iyi)"
  gate_run "$WORK/tool$EXE" "$REPO_NATIVE/$root" -o "$WORK_NATIVE/$name.root$EXE" --pipeline typed --prelude --probe-phase > "$WORK/$name.root.probe" 2> "$WORK/$name.root.err"
  root_status=$?
  rphase="$(probe_phase "$WORK/$name.root.probe")"
  refusal="$(pipeline_first_refusal "$WORK/$name.root.probe")"
  [ -n "$refusal" ] || refusal="$(awk 'NR==1 { print; exit }' "$WORK/$name.root.err")"
  echo "  $name strict: reached ${rphase:-none}: ${refusal:-no refusal}"
  if [ "$root_status" -eq 0 ] && [ "$rphase" = "link" ] && [ -e "$WORK/$name.root$EXE" ]; then
    if ! gate_run "$IYI" build -o "$WORK_NATIVE/$name.root.hosted$EXE" "$REPO_NATIVE/$root" > "$WORK/$name.root.hosted.log" 2>&1; then
      echo "  $root: FAILED, the hosted compiler does not build the root"
      cat "$WORK/$name.root.hosted.log"
      failed=$((failed + 1))
    elif [ "$CAN_RUN_MACHO" -eq 0 ]; then
      echo "  $root: link (arm64 Mach-O execution not available on $HOST_ID)"
    elif ! codesign -v --strict "$WORK/$name.root$EXE" > /dev/null 2>&1; then
      echo "  $root: FAILED, native signature invalid"
      failed=$((failed + 1))
    else
      run_fixture "$WORK/$name.root$EXE" "$name.root.typed" || :
      tkind="$RUN_KIND"; tstat="$RUN_STATUS"
      run_fixture "$WORK/$name.root.hosted$EXE" "$name.root.hosted" || :
      hkind="$RUN_KIND"; hstat="$RUN_STATUS"
      if [ "$tkind" = exit ] && [ "$hkind" = exit ] &&
         pipeline_outputs_equal "$tstat" "$hstat" "$WORK/$name.root.typed.out" "$WORK/$name.root.hosted.out" &&
         cmp -s "$WORK/$name.root.typed.err" "$WORK/$name.root.hosted.err"; then
        rphase="run-equal"
        echo "  $root: run-equal (status $hstat, stdout and stderr identical)"
      else
        echo "  $root: FAILED, typed $tkind $tstat, hosted $hkind $hstat, or output differs"
        echo "  typed stdout/stderr:"; cat "$WORK/$name.root.typed.out" "$WORK/$name.root.typed.err"
        echo "  hosted stdout/stderr:"; cat "$WORK/$name.root.hosted.out" "$WORK/$name.root.hosted.err"
        failed=$((failed + 1))
      fi
    fi
  elif [ "$root_status" -ne 1 ] || [ "$rphase" = "link" ] || [ -e "$WORK/$name.root$EXE" ] ||
       { ! grep -q '^iyi-compile-native: ' "$WORK/$name.root.err" && ! port_refusal "$root_status" "$WORK/$name.root.err"; }; then
    echo "  $root: FAILED, exit $root_status, reached ${rphase:-none}, or unexpected output"
    cat "$WORK/$name.root.probe" "$WORK/$name.root.err"
    failed=$((failed + 1))
  fi
  record_phase "$rel" "${rphase:-none}"
done

# hosted_fixture NAME FIXTURE: the hosted executable $WORK/NAME.hosted, built as section 2 builds it.
hosted_fixture() {
  local name="$1" fixture="$2" prelude=empty hosted_path="$REPO_NATIVE/src"
  [ -x "$WORK/$name.hosted$EXE" ] && return 0
  if [ "$name" = lowglob_cvar_lazy ] || [ "$name" = lowglob_cvar_lazy_aggregate ] || [ "$name" = lowglob_cvar_lazy_inherited ] || [ "$name" = lowglob_cvar_lazy_tls ]; then
    prelude=iyi/prelude
    hosted_path="$REPO_NATIVE/bench/fixtures/lowglob_abi:$hosted_path"
  fi
  IYI_PATH="$hosted_path" gate_run "$IYI" build --prelude "$prelude" -o "$WORK_NATIVE/$name.hosted$EXE" "$(native_path "$fixture")" > "$WORK/$name.hosted.log" 2>&1
}
# elf_static FILE: an x86_64 ELF executable with no interpreter and no dynamic section, so it loads nothing.
elf_static() {
  readelf -hW "$1" 2>/dev/null | grep -q 'Machine: *Advanced Micro Devices X86-64' &&
    ! readelf -lW "$1" 2>/dev/null | grep -Eq '^ *(INTERP|DYNAMIC) '
}
# own_image FILE: what the host's own target's link writes. Linux: elf_static. Windows: a PE image that imports
# only names the linker's table lists, each from its DLL of the dependency floor, and is entered at the start
# code's first instructions (fixtures/native_pe/check_pe.py; `and rsp, -16; sub rsp, 32; call`).
own_image() {
  if [ "$CAN_RUN_ELF" -eq 1 ]; then elf_static "$1"; return; fi
  "$PY" "$(native_path "$REPO/bench/fixtures/native_pe/check_pe.py")" "$(native_path "$1")" \
    --table "$(native_path "$REPO/src/compiler/native/link/pe_imports.iyi")" --entry-code 4883e4f04883ec20e8 >"$1.check_pe" 2>&1
}
# own_run_equal TYPED HOSTED STEM: both run, and exit status, stdout and stderr are equal.
own_run_equal() {
  local tkind tstat hkind hstat
  run_fixture "$1" "$3.typed" || :
  tkind="$RUN_KIND"; tstat="$RUN_STATUS"
  run_fixture "$2" "$3.hosted" || :
  hkind="$RUN_KIND"; hstat="$RUN_STATUS"
  OWN_RUN="typed $tkind $tstat, hosted $hkind $hstat"
  [ "$tkind" = exit ] && [ "$hkind" = exit ] &&
    pipeline_outputs_equal "$tstat" "$hstat" "$WORK/$3.typed.out" "$WORK/$3.hosted.out" &&
    cmp -s "$WORK/$3.typed.err" "$WORK/$3.hosted.err"
}
# own_run_equal_panic TYPED HOSTED STEM: both run and end the same way: exit status, stdout and the first line of stderr
# are equal (a panic's later lines name addresses and frames that differ by target).
own_run_equal_panic() {
  local tkind tstat hkind hstat
  run_fixture "$1" "$3.typed" || :
  tkind="$RUN_KIND"; tstat="$RUN_STATUS"
  run_fixture "$2" "$3.hosted" || :
  hkind="$RUN_KIND"; hstat="$RUN_STATUS"
  OWN_RUN="typed $tkind $tstat, hosted $hkind $hstat"
  [ "$tkind" = exit ] && [ "$hkind" = exit ] &&
    pipeline_outputs_equal "$tstat" "$hstat" "$WORK/$3.typed.out" "$WORK/$3.hosted.out" &&
    [ "$(head -n 1 "$WORK/$3.typed.err")" = "$(head -n 1 "$WORK/$3.hosted.err")" ]
}
own_run_equal_count=0
own_link_refused=0
own_refused=0
own_failed=0
own_total=0
echo
echo "== 3b. The same fixtures, hello and parse, built for the host's own target on this host"
if [ "$CAN_RUN_OWN" -eq 0 ]; then
  host_limited "selfhost_pipeline: x86_64 Linux programs are built and run on Linux x86_64 only, and x86_64 Windows programs on Windows x86_64 only"
else
  : >"$WORK/own.link-refusals"
  for fixture in $fixtures; do
    name="$(basename "$fixture" .iyi)"
    rel="bench/fixtures/$name.iyi$OWN_ROWS"
    own_total=$((own_total + 1))
    out="$WORK/$name.own$EXE"
    gate_run "$WORK/tool$EXE" "$(native_path "$fixture")" -o "$(native_path "$out")" --pipeline typed --probe-phase --target "$OWN_TARGET" > "$WORK/$name.own.probe" 2> "$WORK/$name.own.err"
    ts=$?
    reached="$(probe_phase "$WORK/$name.own.probe")"
    if [ "$ts" -eq 0 ] && [ "$reached" = "link" ] && [ -f "$out" ]; then
      if ! hosted_fixture "$name" "$fixture"; then
        echo "  $name: FAILED, the hosted compiler does not build the fixture"
        cat "$WORK/$name.hosted.log"
        own_failed=$((own_failed + 1)); record_phase "$rel" link
      elif ! own_image "$out"; then
        echo "  $name: FAILED, the executable is not what the link for $OWN_TARGET writes"
        own_failed=$((own_failed + 1)); record_phase "$rel" link
      elif own_run_equal "$out" "$WORK/$name.hosted$EXE" "$name.own"; then
        own_run_equal_count=$((own_run_equal_count + 1)); record_phase "$rel" run-equal
      else
        echo "  $name: FAILED, $OWN_RUN, or output differs"
        echo "  typed stdout/stderr:"; cat "$WORK/$name.own.typed.out" "$WORK/$name.own.typed.err"
        echo "  hosted stdout/stderr:"; cat "$WORK/$name.own.hosted.out" "$WORK/$name.own.hosted.err"
        own_failed=$((own_failed + 1)); record_phase "$rel" link
      fi
    elif [ "$ts" -eq 1 ] && [ "$reached" != "link" ] && [ ! -e "$out" ] &&
         { grep -q '^iyi-compile-native: ' "$WORK/$name.own.err" || port_refusal "$ts" "$WORK/$name.own.err"; }; then
      refusal="$(awk '/: fail: / { print; exit }' "$WORK/$name.own.probe")"
      case "$refusal" in
        "link: fail: undefined symbol "*", referenced from object "*)
          own_link_refused=$((own_link_refused + 1))
          printf '%s\n' "$refusal" | awk '{ print $5 }' | tr -d ',' >>"$WORK/own.link-refusals" ;;
        *) own_refused=$((own_refused + 1)) ;;
      esac
      record_phase "$rel" "${reached:-none}"
    else
      echo "  $name: FAILED, exit $ts, reached $reached, output file present: $([ -e "$out" ] && echo yes || echo no)"
      cat "$WORK/$name.own.probe" "$WORK/$name.own.err"
      own_failed=$((own_failed + 1)); record_phase "$rel" "${reached:-none}"
    fi
  done
  echo "  fixtures for $OWN_TARGET: $own_run_equal_count run-equal of $own_total, $own_link_refused refused at the link by an undefined C symbol, $own_refused refused earlier, $own_failed failed"
  echo "  the C symbols the link refused, and the fixtures each stopped: $(sort "$WORK/own.link-refusals" | uniq -c | sort -rn | awk '{ printf "%s%s %s", sep, $2, $1; sep = ", " }')"
  # hello and parse. The compile_native root stays darwin's row: the tool calls C through its own lib block.
  for root in samples/iyi/hello.iyi src/compiler/tools/parse.iyi; do
    name="$(basename "$root" .iyi)"
    out="$WORK/$name.own.root$EXE"
    gate_run "$WORK/tool$EXE" "$REPO_NATIVE/$root" -o "$(native_path "$out")" --pipeline typed --prelude --probe-phase --target "$OWN_TARGET" > "$WORK/$name.own.root.probe" 2> "$WORK/$name.own.root.err"
    root_status=$?
    rphase="$(probe_phase "$WORK/$name.own.root.probe")"
    refusal="$(pipeline_first_refusal "$WORK/$name.own.root.probe")"
    [ -n "$refusal" ] || refusal="$(awk 'NR==1 { print; exit }' "$WORK/$name.own.root.err")"
    echo "  $name for $OWN_TARGET: reached ${rphase:-none}: ${refusal:-no refusal}"
    if [ "$root_status" -eq 0 ] && [ "$rphase" = "link" ] && [ -e "$out" ]; then
      if [ ! -x "$WORK/$name.root.hosted$EXE" ] && ! gate_run "$IYI" build -o "$WORK_NATIVE/$name.root.hosted$EXE" "$REPO_NATIVE/$root" > "$WORK/$name.root.hosted.log" 2>&1; then
        echo "  $root: FAILED, the hosted compiler does not build the root"
        cat "$WORK/$name.root.hosted.log"
        own_failed=$((own_failed + 1))
      elif ! own_image "$out"; then
        echo "  $root: FAILED, the executable is not what the link for $OWN_TARGET writes"
        own_failed=$((own_failed + 1))
      elif own_run_equal "$out" "$WORK/$name.root.hosted$EXE" "$name.own.root"; then
        rphase="run-equal"
        echo "  $root: run-equal for $OWN_TARGET ($OWN_RUN, stdout and stderr identical)"
      else
        echo "  $root: FAILED, $OWN_RUN, or output differs"
        own_failed=$((own_failed + 1))
      fi
    elif [ "$root_status" -ne 1 ] || [ "$rphase" = "link" ] || [ -e "$out" ] ||
         { ! grep -q '^iyi-compile-native: ' "$WORK/$name.own.root.err" && ! port_refusal "$root_status" "$WORK/$name.own.root.err"; }; then
      echo "  $root: FAILED, exit $root_status, reached ${rphase:-none}, or unexpected output"
      cat "$WORK/$name.own.root.probe" "$WORK/$name.own.root.err"
      own_failed=$((own_failed + 1))
    fi
    record_phase "$root$OWN_ROWS" "${rphase:-none}"
  done
fi

echo
echo "== 4. The floor: no phase falls"
# A row "<repo file>" is darwin's verdict, a row "<repo file>@linux-x86_64" is x86_64 Linux's and a row
# "<repo file>@windows-x86_64" is x86_64 Windows'. A host owns the
# rows it runs the program for: it holds them as they are written and is the only one that writes them. Every
# other host builds a plain row's program for darwin as far as the link and holds the row to that, without writing
# it: what it measured is how far a cross-build goes, not what the program does on darwin.
# other_rows FLOOR: the rows of FLOOR that are not this host's, each as it is written.
other_rows() {
  local line
  while IFS= read -r line; do
    case "$line" in ''|'#'*) continue ;; esac
    row_is_ours "${line%% *}" || printf '%s\n' "$line"
  done <"$1"
}
# raised_floor FLOOR MEASURED: the floor a raise writes from FLOOR and this run's MEASURED rows. This host's rows are
# the measured ones, each keeping the higher of its phase and its old row's; its row for the root this host is too
# small to measure stays; and every row that is not this host's is copied as it is, whatever MEASURED says of it.
raised_floor() {
  local floor=$1 measured=$2 k keep prev
  echo "# selfhost pipeline floor: <repo file> <phase reached>, and <repo file>@linux-x86_64 or <repo file>@windows-x86_64"
  echo "# <phase reached> for the same file built for that host's own target on it. A phase may only rise, and a host"
  echo "# writes only its own rows."
  echo "# Raise with SELFHOST_PIPELINE_RAISE=1 bash bench/lib/selfhost_pipeline.sh (keeps the higher phase)."
  {
    while read -r k keep; do
      row_is_ours "$k" || continue
      prev="$(awk -v k="$k" '$1 == k { print $2 }' "$floor" 2>/dev/null)"
      if [ -n "$prev" ] && [ "$(rank "$prev")" -gt "$(rank "$keep")" ]; then keep="$prev"; fi
      echo "$k $keep"
    done <"$measured"
    if [ "$SKIP_COMPILE_NATIVE" -eq 1 ] && row_is_ours "$COMPILE_NATIVE_ROOT"; then
      awk -v root="$COMPILE_NATIVE_ROOT" '$1 == root {print}' "$floor"
    fi
    other_rows "$floor"
  } | sort
}
owns_rows=0
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_OWN" -eq 1 ]; then owns_rows=1; fi
if [ "${SELFHOST_PIPELINE_RAISE:-0}" = "1" ] && [ "$owns_rows" -ne 1 ]; then
  echo "  FAIL: the pipeline floor can only be raised on macOS arm64, on Linux x86_64 and on Windows x86_64: $HOST_ID runs no row's program"
  status=1
elif [ "${SELFHOST_PIPELINE_RAISE:-0}" = "1" ]; then
  raised_floor "$FLOOR" "$WORK/measured" >"$FLOOR.new"
  mv "$FLOOR.new" "$FLOOR"
  echo "  floor written: $(while read -r k measured_value; do row_is_ours "$k" && echo "$k"; done <"$WORK/measured" | wc -l | awk '{print $1}') rows of $HOST_ID's"
fi
# floor_falls MEASURED: one line for each row of the floor that MEASURED is below.
floor_falls() {
  local key phase host_row want got_phase
  while read -r key phase; do
    case "$key" in ""|\#*) continue ;; esac
    # A row of this host's own target is held as it is written. A plain row on a host that is not darwin is held
    # to the link at most, which is as far as that host takes it; another target's row is not read here.
    host_row=0
    case "$key" in
      *@"$HOST_ID") host_row=1 ;;
      *@*) continue ;;
    esac
    if [ "$SKIP_COMPILE_NATIVE" -eq 1 ] && [ "$key" = "$COMPILE_NATIVE_ROOT" ]; then continue; fi
    want=$(rank "$phase")
    # The recorded run-equal floor remains intact; on other kernels only its
    # link prerequisite is observable.
    if [ "$host_row" -eq 0 ] && [ "$CAN_RUN_MACHO" -eq 0 ] && [ "$phase" = run-equal ]; then want=$(rank link); fi
    got_phase="$(awk -v key="$key" '$1 == key { print $2; found=1; exit } END { if (!found) print "missing" }' "$1")"
    if [ "$(rank "$got_phase")" -lt "$want" ]; then
      echo "  $key: FALLS below the floor ($got_phase < $phase)"
    fi
  done < "$FLOOR"
}
floor_falls "$WORK/measured" >"$WORK/floor.falls"
cat "$WORK/floor.falls"
if [ -s "$WORK/floor.falls" ]; then
  status=1
else
  echo "  every host-applicable measured phase is at or above its floor"
fi
# The check itself, on a copy of the measurement: a program this host ran equal and holds at run-equal, measured one
# phase lower, must be reported as falling. darwin tries one of its rows and Linux x86_64 one of its own.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_OWN" -eq 1 ]; then
  control_key=""
  while read -r k measured_value; do
    [ "$measured_value" = run-equal ] || continue
    case "$k" in
      *"$OWN_ROWS") [ "$CAN_RUN_OWN" -eq 1 ] || continue ;;
      *@*) continue ;;
      *) [ "$CAN_RUN_OWN" -ne 1 ] || continue ;;
    esac
    [ "$(awk -v k="$k" '$1 == k { print $2 }' "$FLOOR")" = run-equal ] || continue
    control_key="$k"
    break
  done <"$WORK/measured"
  if [ -z "$control_key" ]; then
    echo "  FAIL: no program of this host's ran equal, so the floor check has nothing to be tried on"
    status=1
  else
    awk -v key="$control_key" '$1 == key { $2 = "link" } { print }' "$WORK/measured" >"$WORK/control.measured"
    if floor_falls "$WORK/control.measured" | grep -Fxq "  $control_key: FALLS below the floor (link < run-equal)"; then
      echo "  caught on a copy: $control_key measured at link falls below its run-equal row"
    else
      echo "  FAIL: the floor check does not report $control_key measured below its row"
      status=1
    fi
  fi
fi
# The raise itself, on copies: this host's row rises to what was measured, and every row that is not this host's
# comes out byte for byte as it went in. The copy holds two such rows that the copied measurement puts higher: one
# of a host that does not exist, and, where this host does not own the plain rows, a plain row lowered to `none`
# (a framework fixture is a real one: darwin holds it at native and this host's cross-build reaches the link).
if [ "$owns_rows" -eq 1 ] && [ -n "${control_key:-}" ]; then
  awk -v key="$control_key" '$1 == key { $2 = "link" } { print }' "$FLOOR" >"$WORK/raise.floor"
  echo "bench/fixtures/raise_proof.iyi@another-host parse" >>"$WORK/raise.floor"
  cp "$WORK/measured" "$WORK/raise.measured"
  echo "bench/fixtures/raise_proof.iyi@another-host run-equal" >>"$WORK/raise.measured"
  plain_key=""
  if ! row_is_ours plain; then
    plain_key="$(awk '$1 !~ /@/ && $2 != "none" && $2 != "missing" { print $1; exit }' "$WORK/measured")"
    awk -v key="$plain_key" '$1 == key { $2 = "none" } { print }' "$WORK/raise.floor" >"$WORK/raise.floor.plain"
    mv "$WORK/raise.floor.plain" "$WORK/raise.floor"
  fi
  raised_floor "$WORK/raise.floor" "$WORK/raise.measured" >"$WORK/raise.new"
  other_rows "$WORK/raise.floor" | sort >"$WORK/raise.others.before"
  other_rows "$WORK/raise.new" | sort >"$WORK/raise.others.after"
  if [ -s "$WORK/raise.others.before" ] && cmp -s "$WORK/raise.others.before" "$WORK/raise.others.after" &&
     grep -Fxq "$control_key run-equal" "$WORK/raise.new" &&
     grep -Fxq "bench/fixtures/raise_proof.iyi@another-host parse" "$WORK/raise.new" &&
     { [ -z "$plain_key" ] || grep -Fxq "$plain_key none" "$WORK/raise.new"; } &&
     { row_is_ours plain || [ -n "$plain_key" ]; }; then
    echo "  raise on a copy: $control_key rises from link to run-equal, and the $(wc -l <"$WORK/raise.others.before" | awk '{print $1}') rows that are not $HOST_ID's are byte-identical${plain_key:+ ($plain_key stays at none)}"
  else
    echo "  FAIL: a raise on a copy of the floor does not raise $control_key, or rewrites a row that is not $HOST_ID's"
    diff "$WORK/raise.others.before" "$WORK/raise.others.after" | head -n 10
    status=1
  fi
fi
while read -r k measured_value; do
  if [ "$(rank "$measured_value")" -ge 0 ] && ! awk -v k="$k" '$1 == k { found = 1 } END { exit !found }' "$FLOOR" 2>/dev/null; then
    if row_is_ours "$k"; then
      echo "  $k: not in the floor (raise the floor with SELFHOST_PIPELINE_RAISE=1)"
    else
      echo "  $k: not in the floor (its row is darwin's: raise the floor with SELFHOST_PIPELINE_RAISE=1 on macOS arm64)"
    fi
    status=1
  fi
done <"$WORK/measured"
# The rows the floor holds below what the program needs, each with the gap that stops it: an exact list. A listed
# file must measure exactly its listed phase, so one that rises fails until its row is removed here and its floor row
# raised (SELFHOST_PIPELINE_RAISE=1).
KNOWN="$REPO/bench/selfhost_pipeline.known"
while read -r key phase reason; do
  case "$key" in ""|\#*) continue ;; esac
  got_phase="$(measured_phase "$key")"
  if [ "$got_phase" != "$phase" ]; then
    echo "  $key: KNOWN AT $phase ($reason), now $got_phase: remove its row from bench/selfhost_pipeline.known and raise the floor"
    status=1
  fi
done < "$KNOWN"
if [ "$failed" -gt 0 ] || { [ "$CAN_RUN_MACHO" -eq 1 ] && [ "$run_equal" -eq 0 ]; }; then
  echo "  FAIL: $failed fixture(s) failed, $run_equal run-equal"
  status=1
fi
if [ "$own_failed" -gt 0 ] || { [ "$CAN_RUN_OWN" -eq 1 ] && [ "$own_run_equal_count" -eq 0 ]; }; then
  echo "  FAIL: $own_failed fixture(s) failed for $OWN_TARGET, $own_run_equal_count run-equal"
  status=1
fi

echo
if [ "$PIPELINE_TABLE" = skip ]; then
  echo "== 6. The refusal table: made by bench/selfhost_pipeline_table_exercise.sh, not by this part"
else
  . "$REPO/bench/lib/selfhost_pipeline_table.sh"
fi
echo
echo "== 4b. Imported unit class-variable array"
target_fixture_check() {
  local tool="$1" fixture="$2" stem="$3" expected_site="${4:-}" expected_refusal_message="${5:-}" rc=0
  rm -f "$WORK/$stem$EXE"
  gate_run "$tool" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/$stem$EXE" --pipeline typed --prelude --probe-phase >"$WORK/$stem.log" 2>"$WORK/$stem.build.err" || rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ "${_PM_ARMED:-0}" = 1 ] && [ -n "$expected_site" ] && [ -n "$expected_refusal_message" ] && [ ! -e "$WORK/$stem$EXE" ] &&
       expected_refusal "$rc" "$WORK/$stem.build.err" "$expected_site" "$expected_refusal_message"; then
      echo "decisive: compiler produced the expected injected refusal"
      return 1
    fi
    echo "  INVALID: compiler could not build $fixture (exit $rc)" >&2
    cat "$WORK/$stem.log" "$WORK/$stem.build.err" >&2
    return 2
  fi
  if [ ! -f "$WORK/$stem$EXE" ]; then
    echo "  FAIL: $fixture reported success without an executable" >&2
    return 1
  fi
  [ "$CAN_RUN_MACHO" -eq 1 ] || return 0
  if ! codesign -v --strict "$WORK/$stem$EXE" >/dev/null 2>&1; then
    echo "  INVALID: $fixture has an invalid native signature" >&2
    return 2
  fi
  run_fixture "$WORK/$stem$EXE" "$stem.run" || return 2
  if [ "$RUN_KIND" != exit ]; then
    echo "  INVALID: $fixture terminated by $RUN_KIND $RUN_STATUS" >&2
    cat "$WORK/$stem.run.out" "$WORK/$stem.run.err" >&2
    return 2
  fi
  rc="$RUN_STATUS"
  [ "$rc" -eq 0 ] && return 0
  case "$stem:$rc" in
    unit_array:1|unit_array:2|unit_array:3)
      if [ ! -s "$WORK/$stem.run.out" ] && [ ! -s "$WORK/$stem.run.err" ]; then
        echo "decisive: imported array assertion exited $rc"
        return 1
      fi ;;
    virtual_ivar:*)
      if grep -Eq 'wrong constructor value|wrong initialized value' "$WORK/$stem.run.out" "$WORK/$stem.run.err"; then
        echo "decisive: virtual instance-variable assertion failed"
        return 1
      fi ;;
    nested_import:*)
      if grep -Fq 'wrong imported initializer' "$WORK/$stem.run.out" "$WORK/$stem.run.err"; then
        echo "decisive: nested import initializer assertion failed"
        return 1
      fi ;;
    emptied_branch:*)
      if grep -Fq 'wrong emptied-branch value' "$WORK/$stem.run.out" "$WORK/$stem.run.err"; then
        echo "decisive: emptied-branch assertion failed"
        return 1
      fi ;;
    trait_late:*)
      if grep -Fq 'wrong late implementer' "$WORK/$stem.run.out" "$WORK/$stem.run.err"; then
        echo "decisive: late trait implementer assertion failed"
        return 1
      fi ;;
    virtual_late:*)
      if grep -Fq 'wrong late subclass' "$WORK/$stem.run.out" "$WORK/$stem.run.err"; then
        echo "decisive: late virtual subclass assertion failed"
        return 1
      fi ;;
    module_dispatch:*)
      if grep -Fq 'wrong module dispatch' "$WORK/$stem.run.out" "$WORK/$stem.run.err"; then
        echo "decisive: module includer dispatch assertion failed"
        return 1
      fi ;;
    module_diamond:*)
      if grep -Fq 'wrong module diamond' "$WORK/$stem.run.out" "$WORK/$stem.run.err"; then
        echo "decisive: module diamond dispatch assertion failed"
        return 1
      fi ;;
    folded_branch_value:*|folded_branch_store:*|folded_branch_paths:*)
      if grep -Fq 'wrong folded-branch' "$WORK/$stem.run.out" "$WORK/$stem.run.err"; then
        echo "decisive: folded branch assertion failed"
        return 1
      fi ;;
  esac
  echo "  INVALID: $fixture failed without its expected assertion (exit $rc)" >&2
  cat "$WORK/$stem.run.out" "$WORK/$stem.run.err" >&2
  return 2
}
imported_array_check() { target_fixture_check "$1" pipeline_unit_cvar_array unit_array "${2:-}" "${3:-}"; }
virtual_ivar_check() { target_fixture_check "$1" pipeline_virtual_ivar virtual_ivar "${2:-}" "${3:-}"; }
nested_import_check() { target_fixture_check "$1" pipeline_import_nested nested_import "${2:-}" "${3:-}"; }
emptied_branch_check() { target_fixture_check "$1" pipeline_emptied_branch_call emptied_branch "${2:-}" "${3:-}"; }
trait_late_check() { target_fixture_check "$1" pipeline_trait_late_implementer trait_late "${2:-}" "${3:-}"; }
virtual_late_check() { target_fixture_check "$1" pipeline_virtual_late_subclass virtual_late "${2:-}" "${3:-}"; }
virtual_twice_check() { target_fixture_check "$1" pipeline_virtual_late_twice virtual_twice "${2:-}" "${3:-}"; }
# The twice-met dedup is proven in keep-going (probe/table) mode: there the late-instance retry does not run
# (Compiler#compile retries only a non-keep-going refusal), so counting the twice-met class as two defs stands
# as the dispatch-on-argument refusal instead of being recovered by a preseeded retry in normal mode. The
# baseline tool types both fixtures clean in this mode (its table counts are §6's).
twice_met_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/twice_met_tool" || return 2
  local rc=0
  rm -f "$WORK/twice_met$EXE"
  gate_run "$WORK/twice_met_tool$EXE" "$REPO_NATIVE/bench/fixtures/$1.iyi" -o "$WORK_NATIVE/twice_met$EXE" --pipeline typed --prelude --probe-phase --keep-going \
    > "$WORK/twice_met.log" 2>&1 || rc=$?
  if [ "$rc" -eq 1 ] && grep -Fq -- "$2" "$WORK/twice_met.log"; then
    echo "decisive: the twice-met class is refused as dispatch on an argument in keep-going mode"
    return 1
  fi
  if [ "$rc" -eq 0 ]; then
    echo "decisive: the mutant typed $1 clean in keep-going mode, with no dispatch refusal"
    return 0
  fi
  cat "$WORK/twice_met.log"
  return 2
}
module_dispatch_check() { target_fixture_check "$1" pipeline_module_dispatch module_dispatch "${2:-}" "${3:-}"; }
virtual_twice_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/virtual_twice_tool" || return 2
  virtual_twice_check "$WORK/virtual_twice_tool$EXE" "${1:-}" "${2:-}"
}
module_dispatch_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/module_dispatch_tool" || return 2
  module_dispatch_check "$WORK/module_dispatch_tool$EXE" "${1:-}" "${2:-}"
}
module_diamond_check() { target_fixture_check "$1" pipeline_module_diamond module_diamond "${2:-}" "${3:-}"; }
# A diamond of modules (see pipeline_module_diamond): each level doubles the paths through the types, so a
# walk with no visited set takes 2^k where the visited one takes the types. The check is a ratio, so it holds
# on fast and slow hosts alike: a 24-level diamond must build within DIAMOND_RATIO times a 12-level one's
# build. The builds' fixed cost (the tool over the prelude) is most of the smaller one; the visited walks give
# 4 to 10 (0.27 s against 2.16 s passed on a CI Mac), a re-asking walk gives over 40 at these sizes (the
# abstract-def checker's 24 levels alone passed 90 s, one instance-variable table rebuild 50 s), and its larger
# run is stopped at the bound rather than waited for: 1 when the bound is passed (decisive), 2 when a build fails.
DIAMOND_SMALL=12
DIAMOND_LARGE=24
DIAMOND_RATIO=16
DIAMOND_REPORT=""
diamond_programs() {
  local diam_k
  for diam_k in "$DIAMOND_SMALL" "$DIAMOND_LARGE"; do
    awk -v k="$diam_k" 'BEGIN {
      print "module M0"; print "  abstract def say : Int32"; print "end"
      for (i = 1; i <= k; i++) for (s = 0; s < 2; s++) {
        print "module " (s == 0 ? "A" : "B") i
        if (i == 1) print "  include M0"
        else { print "  include A" i - 1; print "  include B" i - 1 }
        print "end"
      }
      for (j = 1; j <= 4; j++) {
        print "class Leaf" j; print "  include A" k; print "  include B" k
        print "  def say : Int32"; print "    " j; print "  end"; print "end"
      }
      print "def run(m : M0)"; print "  m.say"; print "end"; print "puts run(Leaf2.new)"
    }' > "$WORK_NATIVE/diamond$diam_k.iyi"
  done
}
diamond_time() {
  # diamond_time TOOL LEVELS DEADLINE: the tool's seconds building the LEVELS-level diamond; `timeout` past
  # DEADLINE seconds, `fail` when the build fails.
  "$PY" - "$(native_path "$1")" "$WORK_NATIVE/diamond$2.iyi" "$WORK_NATIVE/diamond$2$EXE" "$3" "$WORK_NATIVE/diamond$2.build.log" <<'PY'
import subprocess
import sys
import time

tool, program, exe, deadline, log = sys.argv[1:6]
with open(log, 'wb') as out:
    started = time.monotonic()
    child = subprocess.Popen([tool, program, "-o", exe, "--pipeline", "typed", "--prelude"], stdout=out, stderr=subprocess.STDOUT)
    try:
        rc = child.wait(timeout=float(deadline))
    except subprocess.TimeoutExpired:
        child.kill()
        child.wait()
        print('timeout')
        sys.exit(0)
    print('%.2f' % (time.monotonic() - started) if rc == 0 else 'fail')
PY
}
diamond_ratio_check() {
  local tool="$1" small large limit
  diamond_programs
  small="$(diamond_time "$tool" "$DIAMOND_SMALL" 900)"
  case "$small" in
    timeout|fail|'') echo "  $DIAMOND_SMALL-level diamond: $small"; cat "$WORK_NATIVE/diamond$DIAMOND_SMALL.build.log" 2>/dev/null; DIAMOND_REPORT="$DIAMOND_SMALL levels $small"; return 2 ;;
  esac
  limit="$(awk -v s="$small" -v r="$DIAMOND_RATIO" 'BEGIN { printf "%.2f", s * r }')"
  large="$(diamond_time "$tool" "$DIAMOND_LARGE" "$limit")"
  case "$large" in
    timeout)
      echo "decisive: $DIAMOND_LARGE-level diamond not built within ${DIAMOND_RATIO}x the ${small}s of $DIAMOND_SMALL levels"
      DIAMOND_REPORT="$DIAMOND_SMALL levels ${small}s, $DIAMOND_LARGE levels not within ${limit}s"
      return 1 ;;
    fail|'') echo "  $DIAMOND_LARGE-level diamond: $large"; cat "$WORK_NATIVE/diamond$DIAMOND_LARGE.build.log" 2>/dev/null; DIAMOND_REPORT="$DIAMOND_SMALL levels ${small}s, $DIAMOND_LARGE levels $large"; return 2 ;;
  esac
  DIAMOND_REPORT="$DIAMOND_SMALL levels ${small}s, $DIAMOND_LARGE levels ${large}s (bound ${limit}s)"
  return 0
}
module_diamond_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/module_diamond_tool" || return 2
  diamond_ratio_check "$WORK/module_diamond_tool$EXE"
}
array_baseline=0
virtual_baseline=0
nested_baseline=0
emptied_baseline=0
trait_late_baseline=0
virtual_late_baseline=0
module_dispatch_baseline=0
module_diamond_baseline=0

if imported_array_check "$WORK/tool$EXE"; then
  array_baseline=1
  if [ "$CAN_RUN_MACHO" -eq 1 ]; then echo "  imported array initializes and retains its contents"; else echo "  imported array emitted as arm64 Mach-O"; fi
else
  echo "  FAIL: imported class-variable array"
  status=1
fi

if gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/pipeline_virtual_ivar.iyi" > "$WORK/virtual_ivar.hosted" 2>&1 && virtual_ivar_check "$WORK/tool$EXE"; then
  virtual_baseline=1
  if [ "$CAN_RUN_MACHO" -eq 1 ]; then echo "  virtual instance-variable declarations run on hosted and native"; else echo "  hosted virtual instance variables run; native target emitted"; fi
else
  echo "  FAIL: virtual instance-variable declaration"
  cat "$WORK/virtual_ivar.hosted"
  status=1
fi

echo "== 4c. Imported digest's atomic class variable"
if gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/pipeline_import_digest.iyi" > "$WORK/digest.hosted" 2>&1 &&
   target_fixture_check "$WORK/tool$EXE" pipeline_import_digest digest; then
  if [ "$CAN_RUN_MACHO" -eq 1 ]; then echo "  imported digest initializer runs on hosted and native"; else echo "  hosted digest runs; native target emitted"; fi
else
  echo "  FAIL: imported digest initializer"
  cat "$WORK/digest.hosted"
  status=1
fi

echo "== 4d. Nested imports preserve dependency initialization"
if gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/pipeline_import_nested.iyi" > "$WORK/nested_import.hosted" 2>&1 && nested_import_check "$WORK/tool$EXE"; then
  nested_baseline=1
  if [ "$CAN_RUN_MACHO" -eq 1 ]; then echo "  nested class and module imports initialize their shared dependency"; else echo "  hosted nested imports run; native target emitted"; fi
else
  echo "  FAIL: nested import initializer"
  cat "$WORK/nested_import.hosted"
  status=1
fi

echo "== 4e. Calls in a branch a type filter emptied"
if gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/pipeline_emptied_branch_call.iyi" > "$WORK/emptied_branch.hosted" 2>&1 && emptied_branch_check "$WORK/tool$EXE"; then
  emptied_baseline=1
  if [ "$CAN_RUN_MACHO" -eq 1 ]; then echo "  calls that cannot run are lowered, and the program runs on hosted and native"; else echo "  hosted runs the program; native target emitted"; fi
else
  echo "  FAIL: a call in a branch a type filter emptied"
  cat "$WORK/emptied_branch.hosted"
  status=1
fi

echo "== 4f. Calls through a trait value or on a virtual receiver reach implementers and subclasses made after the call was typed"
# Run-equal on macOS arm64: the native stdout must equal the hosted run's stdout (the hosted link
# writes its warnings to stderr).
if gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/pipeline_trait_late_implementer.iyi" > "$WORK/trait_late.hosted" 2> "$WORK/trait_late.hosted.err" && trait_late_check "$WORK/tool$EXE" &&
   { [ "$CAN_RUN_MACHO" -eq 0 ] || cmp -s "$WORK/trait_late.hosted" "$WORK/trait_late.run.out"; }; then
  trait_late_baseline=1
  if [ "$CAN_RUN_MACHO" -eq 1 ]; then echo "  each call dispatches over every implementer, run-equal with hosted"; else echo "  hosted runs the program; native target emitted"; fi
else
  echo "  FAIL: a call through a trait value whose implementers grew after it was typed"
  echo "  hosted:"; cat "$WORK/trait_late.hosted" "$WORK/trait_late.hosted.err"
  [ -f "$WORK/trait_late.run.out" ] && { echo "  native:"; cat "$WORK/trait_late.run.out"; }
  status=1
fi
if gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/pipeline_virtual_late_subclass.iyi" > "$WORK/virtual_late.hosted" 2> "$WORK/virtual_late.hosted.err" && virtual_late_check "$WORK/tool$EXE" &&
   { [ "$CAN_RUN_MACHO" -eq 0 ] || cmp -s "$WORK/virtual_late.hosted" "$WORK/virtual_late.run.out"; }; then
  virtual_late_baseline=1
  if [ "$CAN_RUN_MACHO" -eq 1 ]; then echo "  each virtual call dispatches over every subclass, run-equal with hosted"; else echo "  hosted runs the program; native target emitted"; fi
else
  echo "  FAIL: a call on a virtual receiver whose subclasses grew after it was typed"
  echo "  hosted:"; cat "$WORK/virtual_late.hosted" "$WORK/virtual_late.hosted.err"
  [ -f "$WORK/virtual_late.run.out" ] && { echo "  native:"; cat "$WORK/virtual_late.run.out"; }
  status=1
fi
# A late subclass's new lookup meets BoxKid (a subclass of Box(Int32) and of the generic Box) twice with the same def:
# one class met twice, which hosted's dispatch also tests twice. Counted as two defs it is refused as dispatch on an
# argument.
if gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/pipeline_virtual_late_twice.iyi" > "$WORK/virtual_twice.hosted" 2> "$WORK/virtual_twice.hosted.err" && virtual_twice_check "$WORK/tool$EXE" &&
   { [ "$CAN_RUN_MACHO" -eq 0 ] || cmp -s "$WORK/virtual_twice.hosted" "$WORK/virtual_twice.run.out"; }; then
  if [ "$CAN_RUN_MACHO" -eq 1 ]; then echo "  a class met twice dispatches once, run-equal with hosted"; else echo "  hosted runs the program; native target emitted"; fi
  prove_mutation "a class met twice with the same def is dispatch on an argument" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        next if known.object_id == arm.definition.object_id' '        next if false && known.object_id == arm.definition.object_id' -- twice_met_mutation_check pipeline_virtual_late_twice \
    'the call tag dispatched on an argument on Base+, whose subclass Box(Int8)+ is made after the call was typed' || status=1
else
  echo "  FAIL: a late subclass's call that meets one class twice"
  echo "  hosted:"; cat "$WORK/virtual_twice.hosted" "$WORK/virtual_twice.hosted.err"
  [ -f "$WORK/virtual_twice.run.out" ] && { echo "  native:"; cat "$WORK/virtual_twice.run.out"; }
  status=1
fi
echo "== 4f3. A call through a module-typed value dispatches over its includers"
if gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/pipeline_module_dispatch.iyi" > "$WORK/module_dispatch.hosted" 2> "$WORK/module_dispatch.hosted.err" && module_dispatch_check "$WORK/tool$EXE" &&
   { [ "$CAN_RUN_MACHO" -eq 0 ] || cmp -s "$WORK/module_dispatch.hosted" "$WORK/module_dispatch.run.out"; }; then
  module_dispatch_baseline=1
  if [ "$CAN_RUN_MACHO" -eq 1 ]; then echo "  each call through a module-typed value dispatches over its includers, run-equal with hosted"; else echo "  hosted runs the program; native target emitted"; fi
  prove_mutation "a call through a module-typed value keeps the includers it was first typed over" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'    changed = true\n    while changed' \
    $'    changed = false\n    while changed' -- module_dispatch_mutation_check \
    src/compiler/lower/pending.iyi '^lower: visit\(a call to say through Speak whose targets miss its includer Box\(Int32\) \(hosted semantic\/call\.cr Call#on_new_subclass\)\) \(hosted codegen\.cr\) is not ported yet$' || status=1
else
  echo "  FAIL: a call through a module-typed value whose includers grew after it was typed"
  echo "  hosted:"; cat "$WORK/module_dispatch.hosted" "$WORK/module_dispatch.hosted.err"
  [ -f "$WORK/module_dispatch.run.out" ] && { echo "  native:"; cat "$WORK/module_dispatch.run.out"; }
  status=1
fi
echo "== 4f4. A diamond of modules over an abstract def builds in the sizes of the types, not the paths"
if gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/pipeline_module_diamond.iyi" > "$WORK/module_diamond.hosted" 2> "$WORK/module_diamond.hosted.err" && module_diamond_check "$WORK/tool$EXE" &&
   { [ "$CAN_RUN_MACHO" -eq 0 ] || cmp -s "$WORK/module_diamond.hosted" "$WORK/module_diamond.run.out"; }; then
  module_diamond_baseline=1
  if [ "$CAN_RUN_MACHO" -eq 1 ]; then echo "  each leaf answers through the diamond, run-equal with hosted"; else echo "  hosted runs the program; native target emitted"; fi
  if diamond_ratio_check "$WORK/tool$EXE"; then
    echo "  builds scale with the levels, not the paths: $DIAMOND_REPORT"
  else
    echo "  FAIL: a diamond build re-asks shared types per path ($DIAMOND_REPORT)"
    status=1
  fi
  prove_mutation "the abstract-def subtype walk re-asks a shared subtype per path" "$REPO/src/compiler/semantic/abstract_def_checker.iyi" \
    '      next if seen.includes?(subtype.object_id)' '      next if false && seen.includes?(subtype.object_id)' -- module_diamond_mutation_check || status=1
  prove_mutation "a type's instance-variable table is rebuilt per path to it" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    memo[object_id] = all_ivars' '    nil' -- module_diamond_mutation_check || status=1
  prove_mutation "the ancestors a name is looked up in are searched once per path to them" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'    memo = SeenIds.new if memo.nil? && parents.size > 1\n    parents.each do |parent|\n      if answer = parent.type_var?(name)' \
    $'    parents.each do |parent|\n      if answer = parent.type_var?(name)' -- module_diamond_mutation_check || status=1
else
  echo "  FAIL: a call through a diamond of modules over an abstract def"
  echo "  hosted:"; cat "$WORK/module_diamond.hosted" "$WORK/module_diamond.hosted.err"
  [ -f "$WORK/module_diamond.run.out" ] && { echo "  native:"; cat "$WORK/module_diamond.run.out"; }
  status=1
fi
echo "== 4f2. Folded branch values keep their joined type"
for name in folded_branch_value folded_branch_store folded_branch_paths; do
  fixture="pipeline_$name"
  if gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$name.hosted" 2> "$WORK/$name.hosted.err" &&
     target_fixture_check "$WORK/tool$EXE" "$fixture" "$name" &&
     { [ "$CAN_RUN_MACHO" -ne 1 ] || cmp -s "$WORK/$name.hosted" "$WORK/$name.run.out"; }; then
    if [ "$CAN_RUN_MACHO" -eq 1 ]; then echo "  $name: hosted and native outputs match"; else echo "  $name: hosted runs; native target emitted"; fi
  else
    echo "  FAIL: $name"
    cat "$WORK/$name.hosted" "$WORK/$name.hosted.err"
    status=1
  fi
done
for bad in pipeline_import_cycle pipeline_import_missing; do
  rm -f "$WORK/$bad$EXE"
  gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/$bad.iyi" > "$WORK/$bad.hosted" 2>&1; hs=$?
  # Bounded, as every fixture run is: a loader that misses the cycle re-parses the import chain without end.
  if ! RUN_FIXTURE_TIMEOUT=300 run_fixture "$WORK/tool$EXE" "$bad.native-run" "$REPO_NATIVE/bench/fixtures/$bad.iyi" \
       -o "$WORK_NATIVE/$bad$EXE" --pipeline typed --prelude --probe-phase; then
    echo "  FAIL: $bad: the native tool could not be run"
    status=1; continue
  fi
  cat "$WORK/$bad.native-run.out" "$WORK/$bad.native-run.err" > "$WORK/$bad.native"
  if [ "$RUN_KIND" = timeout ]; then
    echo "  FAIL: $bad: the native tool did not finish within 300 s"
    status=1; continue
  fi
  ns=$RUN_STATUS
  [ "$RUN_KIND" = exit ] || ns=$((128 + RUN_STATUS))
  if [ "$bad" = pipeline_import_cycle ]; then expected="import cycle"; else expected="can't find module 'pipeline_nonexistent_dependency'"; fi
  if [ "$hs" -eq 0 ] || [ "$hs" -ge 126 ] || [ "$ns" -ne 1 ] || [ -e "$WORK/$bad$EXE" ] || ! grep -Fq "$expected" "$WORK/$bad.hosted" || ! grep -Fq "$expected" "$WORK/$bad.native"; then
    echo "  FAIL: $bad did not reject on both compilers"
    status=1
  else
    echo "  $bad rejected by hosted and native"
  fi
done

echo "== 4g. Equally strict overloads: the one written last runs"
# As in 4f, the hosted run's stdout is compared; its link writes warnings to stderr on macOS.
if gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/pipeline_overload_equivalent.iyi" > "$WORK/overload_equivalent.hosted" 2> "$WORK/overload_equivalent.hosted.err" &&
   target_fixture_check "$WORK/tool$EXE" pipeline_overload_equivalent overload_equivalent; then
  if [ "$CAN_RUN_MACHO" -eq 1 ]; then
    if cmp -s "$WORK/overload_equivalent.hosted" "$WORK/overload_equivalent.run.out"; then
      echo "  the overload written last runs on hosted and native: $(tr '\n' ' ' < "$WORK/overload_equivalent.hosted")"
    else
      echo "  FAIL: equally strict overloads print differently"
      diff "$WORK/overload_equivalent.hosted" "$WORK/overload_equivalent.run.out" | head -20
      status=1
    fi
  else
    echo "  hosted runs the program; native target emitted"
  fi
else
  echo "  FAIL: equally strict overloads"
  cat "$WORK/overload_equivalent.hosted" "$WORK/overload_equivalent.hosted.err"
  status=1
fi

echo "== 4h. Names a file imports, read in a \`&.\` block and in an implementation's return type"
# A \`&.\` block's body is typed where the callee yields and an abstract def's implementation is
# checked after every file is visited; both read the names the writing file imports, as hosted does.
for pair in pipeline_import_shorthand:import_shorthand pipeline_import_return:import_return; do
  fixture="${pair%%:*}"
  stem="${pair##*:}"
  if gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$stem.hosted" 2> "$WORK/$stem.hosted.err" &&
     target_fixture_check "$WORK/tool$EXE" "$fixture" "$stem"; then
    if [ "$CAN_RUN_MACHO" -eq 1 ]; then
      if cmp -s "$WORK/$stem.hosted" "$WORK/$stem.run.out"; then
        echo "  $fixture runs on hosted and native: $(tr '\n' ' ' < "$WORK/$stem.hosted")"
      else
        echo "  FAIL: $fixture prints differently"
        diff "$WORK/$stem.hosted" "$WORK/$stem.run.out" | head -20
        status=1
      fi
    else
      echo "  $fixture: hosted runs the program; native target emitted"
    fi
  else
    echo "  FAIL: $fixture"
    cat "$WORK/$stem.hosted" "$WORK/$stem.hosted.err"
    status=1
  fi
done

echo "== 4h2. A C union under the prelude"
# A C union's fields overlap at its first element, and the GC pointer map of one that can hold a pointer marks every
# word (hosted gc_scan_offsets); a C struct holds a union field. Before the map was ported every C union panicked.
extern_union_check() { target_fixture_check "$1" pipeline_extern_union extern_union "${2:-}" "${3:-}"; }
extern_union_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/extern_union_tool" || return 2
  extern_union_check "$WORK/extern_union_tool$EXE" "${1:-}" "${2:-}"
}
if gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/pipeline_extern_union.iyi" > "$WORK/extern_union.hosted" 2> "$WORK/extern_union.hosted.err" &&
   extern_union_check "$WORK/tool$EXE"; then
  if [ "$CAN_RUN_MACHO" -eq 1 ] && ! cmp -s "$WORK/extern_union.hosted" "$WORK/extern_union.run.out"; then
    echo "  FAIL: pipeline_extern_union prints differently"
    diff "$WORK/extern_union.hosted" "$WORK/extern_union.run.out" | head -20
    status=1
  else
    echo "  pipeline_extern_union: hosted prints $(tr '\n' ' ' < "$WORK/extern_union.hosted")and the typed pipeline builds it$([ "$CAN_RUN_MACHO" -eq 1 ] && echo ' and prints the same')"
    prove_mutation "a C union's pointer map is walked field by field" "$REPO/src/compiler/lower/layouts.iyi" \
      $'    if TypeQueries.extern_union?(type)\n      # Hosted: a C union' $'    if false\n      # Hosted: a C union' -- extern_union_mutation_check \
      src/compiler/ir/layout.iyi '^field [0-9]+ is out of range for %"union\.LibW::(Word|Slot)"' || status=1
  fi
else
  echo "  FAIL: pipeline_extern_union"
  cat "$WORK/extern_union.hosted" "$WORK/extern_union.hosted.err"
  status=1
fi

echo "== 4h3. A type's initialisers run where the type is written, in the entry and in an imported unit"
# Hosted visits a class or a module where it is written (codegen.cr visit(ClassDef)) and splices each imported unit's
# whole tree (semantic.cr splice_iyi_module_initialisers): the constants, class variables and calls of a type's body
# run in the order written, among the code around it. The typed pipeline hoists a type's declarations and keeps what
# runs at its place (compiler.iyi class_parts, module_parts). lowglob_const_class_order nests classes and modules in
# one file; lowunit_init_order imports two units, each with a class written after top-level constants (the order that
# ran the class's constant first), and its own class's constant reads a constant of an imported unit (which the
# hoisted class read before the unit's code ran, a read the empty prelude cannot make lazily). Each runs as hosted.
class_order_check() {
  local tool="$1" name="$2" out="$WORK/$2.order$EXE" rc=0 target=()
  [ "$CAN_RUN_ELF" -eq 1 ] && target=(--target "$OWN_TARGET")
  rm -f "$out"
  gate_run "$tool" "$REPO_NATIVE/bench/fixtures/$name.iyi" -o "$(native_path "$out")" --pipeline typed ${target[@]+"${target[@]}"} > "$WORK/$name.order.log" 2> "$WORK/$name.order.err" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "  INVALID: the typed pipeline did not build $name (exit $rc)" >&2
    cat "$WORK/$name.order.log" "$WORK/$name.order.err" >&2
    return 2
  fi
  [ -f "$out" ] || { echo "  INVALID: $name reported success without an executable" >&2; return 2; }
  if ! hosted_fixture "$name" "$REPO/bench/fixtures/$name.iyi"; then
    echo "  INVALID: the hosted compiler does not build $name" >&2
    cat "$WORK/$name.hosted.log" >&2
    return 2
  fi
  own_run_equal "$out" "$WORK/$name.hosted$EXE" "$name.order" && return 0
  echo "  $name: $OWN_RUN; typed prints $(tr '\n' ' ' < "$WORK/$name.order.typed.out")and hosted $(tr '\n' ' ' < "$WORK/$name.order.hosted.out")"
  return 1
}
class_order_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/class_order_tool" || return 2
  class_order_check "$WORK/class_order_tool$EXE" "$1"
}
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if class_order_check "$WORK/tool$EXE" lowglob_const_class_order && class_order_check "$WORK/tool$EXE" lowunit_init_order; then
    echo "  lowglob_const_class_order prints $(tr '\n' ' ' < "$WORK/lowglob_const_class_order.order.typed.out")and lowunit_init_order $(tr '\n' ' ' < "$WORK/lowunit_init_order.order.typed.out")as hosted does"
    prove_mutation "a class body's initialisers run before the program's code" "$COMPILER_SRC" \
      '      if Compiler.runs_in_class_body?(child)' '      if false' -- class_order_mutation_check lowglob_const_class_order || status=1
    prove_mutation "a class written in a module runs its initialisers before the module's own" "$COMPILER_SRC" \
      $'        declarations.concat(annotations)\n        declarations << child unless Compiler.split_nested_type(child, declarations, runtime, flags, host_flags, sites)' \
      $'        declarations.concat(annotations)\n        declarations << child' -- class_order_mutation_check lowunit_init_order || status=1
    prove_mutation "a class written at a file's top level runs its initialisers before the program's code" "$COMPILER_SRC" \
      '      if parts[1].empty?' '      if true' -- class_order_mutation_check lowglob_const_class_order || status=1
    prove_mutation "a constant a macro call writes in a class body runs before the program's code" "$COMPILER_SRC" \
      '      elsif (written = Compiler.expansion_parts(child, annotations, flags, host_flags, sites))' \
      '      elsif false && (written = Compiler.expansion_parts(child, annotations, flags, host_flags, sites))' -- class_order_mutation_check lowglob_const_class_order || status=1
    prove_mutation "an annotated macro call in a class body runs what it writes before the program's code" "$COMPILER_SRC" \
      '      elsif (written = Compiler.expansion_parts(child, annotations, flags, host_flags, sites))' \
      '      elsif annotations.empty? && (written = Compiler.expansion_parts(child, annotations, flags, host_flags, sites))' -- class_order_mutation_check lowglob_const_class_order || status=1
  else
    echo "  FAIL: a type's initialisers do not run in hosted's order"
    status=1
  fi
else
  host_limited "selfhost_pipeline: the class-order fixtures run on macOS arm64 and x86_64 Linux only"
fi

echo "== 4i. Sample gaps: self as the receiver, proc restrictions, aliases, @top_level, traits, uninitialized ivars, forall in a generated new, proc aliases, captured blocks in a generated new, inherited constants, defaulted free variables, heredocs in macro text, statement-level macro expressions at the top level and in a def body, a file that is one macro site, a top-level macro raise, a macro condition on a type's path, a loop's refusal met before its variables widen, blocks never yielded, typed block parameters never read, typeof in a declared type"
# Each fixture runs as hosted runs it; its broken copy is refused by both compilers, with a message both
# contain (hosted's sentence where the port writes the same one), so a fix that accepts too much is caught.
for triple in "pipeline_self_receiver:self_receiver:Array(Child)" \
              "pipeline_abstract_new:abstract_new:can't instantiate abstract generic class Shape(Int32)" \
              "pipeline_self_assign:self_assign:expression has no effect" \
              "pipeline_proc_restriction:proc_restriction:to be Proc(Int32, Bool), not Proc(String, Bool)" \
              "pipeline_alias_new:alias_new:Std::Slice::Slice(UInt8).new" \
              "pipeline_top_level_constant:top_level_constant:undefined method 'kind' for Box.class" \
              "pipeline_trait_class_method:trait_class_method:expected argument #1 to 'Maker.make' to be Int32, not String" \
              "pipeline_uninitialized_ivar:uninitialized_ivar:can't declare variable of generic non-instantiated type Array(T)" \
              "pipeline_forall_new:forall_new:undefined method 'tag' for Bare.class" \
              "pipeline_proc_alias:proc_alias:no overload matches 'Proc(Ctx, String)#call' with type Int32" \
              "pipeline_block_new:block_new:undefined method 'upcase' for Int32" \
              "pipeline_inherited_constant:inherited_constant:undefined constant Kid::DEPTH" \
              "pipeline_default_free_var:default_free_var:undefined method 'size' for Nil" \
              "pipeline_macro_heredoc:macro_heredoc:undefined method 'nope' for String" \
              "pipeline_macro_statement:macro_statement:undefined macro variable 'foo'" \
              "pipeline_macro_def_statement:macro_def_statement:undefined macro variable 'foo'" \
              "pipeline_macro_lone_if:macro_lone_if:undefined method 'nope' for String" \
              "pipeline_macro_lone_for:macro_lone_for:undefined method 'nope' for String" \
              "pipeline_macro_raise:macro_raise:boom" \
              "pipeline_macro_type_path:macro_type_path:undefined constant A::B" \
              "pipeline_loop_refusal:loop_refusal:method ::f must return Array(Int32 | String) but it is returning Array(Int32)" \
              "pipeline_unyielded_block:unyielded_block:'plain' is not expected to be invoked with a block, but a block was given" \
              "pipeline_unread_typed_block:unread_typed_block:expected block to return Bool, not String" \
              "pipeline_block_forward:block_forward:wrong number of block parameters (given 1, expected 0)" \
              "pipeline_typeof_declaration:typeof_declaration:undefined local variable or method 'nope' for top-level"; do
  fixture="${triple%%:*}"
  rest="${triple#*:}"
  stem="${rest%%:*}"
  expected="${rest#*:}"
  if gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$stem.hosted" 2> "$WORK/$stem.hosted.err" &&
     target_fixture_check "$WORK/tool$EXE" "$fixture" "$stem"; then
    if [ "$CAN_RUN_MACHO" -eq 1 ]; then
      if cmp -s "$WORK/$stem.hosted" "$WORK/$stem.run.out"; then
        echo "  $fixture runs on hosted and native: $(tr '\n' ' ' < "$WORK/$stem.hosted")"
      else
        echo "  FAIL: $fixture prints differently"
        diff "$WORK/$stem.hosted" "$WORK/$stem.run.out" | head -20
        status=1
      fi
    else
      echo "  $fixture: hosted runs the program; native target emitted"
    fi
  else
    echo "  FAIL: $fixture"
    cat "$WORK/$stem.hosted" "$WORK/$stem.hosted.err"
    status=1
  fi
  bad="${fixture}_broken"
  rm -f "$WORK/$bad$EXE"
  gate_run "$IYI" build -o "$WORK_NATIVE/$bad.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$bad.iyi" > "$WORK/$bad.hosted" 2>&1; hs=$?
  if ! run_fixture "$WORK/tool$EXE" "$bad.native-run" "$REPO_NATIVE/bench/fixtures/$bad.iyi" \
       -o "$WORK_NATIVE/$bad$EXE" --pipeline typed --prelude --probe-phase; then
    echo "  FAIL: $bad: the native tool could not be run"
    status=1; continue
  fi
  cat "$WORK/$bad.native-run.out" "$WORK/$bad.native-run.err" > "$WORK/$bad.native"
  ns=$RUN_STATUS
  [ "$RUN_KIND" = exit ] || ns=$((128 + RUN_STATUS))
  if [ "$hs" -eq 0 ] || [ "$hs" -ge 126 ] || [ "$ns" -ne 1 ] || [ -e "$WORK/$bad$EXE" ] ||
     ! grep -Fq -- "$expected" "$WORK/$bad.hosted" || ! grep -Fq -- "$expected" "$WORK/$bad.native"; then
    echo "  FAIL: $bad was not refused by both compilers with '$expected'"
    echo "  hosted (exit $hs):"; head -8 "$WORK/$bad.hosted"
    echo "  native (exit $ns):"; head -8 "$WORK/$bad.native"
    status=1
  else
    echo "  $bad refused by hosted and native: $expected"
  fi
done

echo "== 4i-b. Refusals hosted makes after its typing: new on an abstract type that is not virtual, an assignment with no effect"
# Section 4i runs pipeline_abstract_new and pipeline_self_assign and refuses their broken copies; the plain class's
# broken copy (pipeline_abstract_new_plain_broken) has no program of its own. Each mutation below accepts one of the
# three again: the port then builds a program hosted refuses.
# port_refuses_fixture TOOL FIXTURE TEXT: 0 when TOOL refuses bench/fixtures/FIXTURE.iyi with TEXT and writes
# nothing, 1 when it writes the executable, 2 otherwise.
port_refuses_fixture() {
  local rc=0
  rm -f "$WORK/$2.refused$EXE"
  "$1" "$REPO_NATIVE/bench/fixtures/$2.iyi" -o "$WORK_NATIVE/$2.refused$EXE" --pipeline typed --prelude --probe-phase \
    > "$WORK/$2.refused.log" 2>&1 || rc=$?
  if [ -e "$WORK/$2.refused$EXE" ]; then
    echo "decisive: $2 is built"
    return 1
  fi
  [ "$rc" -eq 1 ] && grep -Fq -- "$3" "$WORK/$2.refused.log" && return 0
  cat "$WORK/$2.refused.log"
  return 2
}
after_typing_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/after_typing_tool" || return 2
  port_refuses_fixture "$WORK/after_typing_tool$EXE" "$@"
}
plain_abstract="can't instantiate abstract class Plain"
if gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_abstract_new_plain_broken.hosted$EXE" \
     "$REPO_NATIVE/bench/fixtures/pipeline_abstract_new_plain_broken.iyi" > "$WORK/pipeline_abstract_new_plain_broken.hosted" 2>&1 ||
   ! grep -Fq -- "$plain_abstract" "$WORK/pipeline_abstract_new_plain_broken.hosted"; then
  echo "  FAIL: hosted did not refuse pipeline_abstract_new_plain_broken with '$plain_abstract'"
  status=1
elif port_refuses_fixture "$WORK/tool$EXE" pipeline_abstract_new_plain_broken "$plain_abstract"; then
  echo "  pipeline_abstract_new_plain_broken refused by hosted and native: $plain_abstract"
else
  echo "  FAIL: the port did not refuse pipeline_abstract_new_plain_broken with '$plain_abstract'"
  status=1
fi
prove_mutation "an abstract type that is not virtual is allocated" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '            if instance.abstract?' '            if false' -- \
  after_typing_mutation_check pipeline_abstract_new_plain_broken "$plain_abstract" || status=1
prove_mutation "a generic class's instance is not abstract" "$REPO/src/compiler/types/types.iyi" \
  '    @generic_type.abstract?' '    false' -- \
  after_typing_mutation_check pipeline_abstract_new_broken "can't instantiate abstract generic class Shape(Int32)" || status=1
prove_mutation "an assignment of a variable to itself is typed as any other" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return value.is_a?(Var) && target.name == value.name if target.is_a?(Var)' '    return false if target.is_a?(Var)' -- \
  after_typing_mutation_check pipeline_self_assign_broken "expression has no effect" || status=1

echo "== 4i-dyn. A declaration written inside an expression is refused: a def in a block, a class in an if, a constant in a block"
# Hosted's declarations pass counts the expressions a node is written in (semantic_visitor.cr nesting_exp?) and refuses
# a def, class, constant or other declaration written in one, `can't declare def dynamically`, whether or not the
# expression ever runs. The port's declarations pass kept no such count and declared them all.
DYNAMIC_DECL_ROWS="def:def class:class const:constant"
dynamic_decl_rows_refused() {
  local row fixture text
  for row in $DYNAMIC_DECL_ROWS; do
    fixture="pipeline_dynamic_decl_${row%%:*}_broken"
    text="can't declare ${row#*:} dynamically"
    port_refuses_fixture "$1" "$fixture" "$text" || return $?
  done
  return 0
}
for row in $DYNAMIC_DECL_ROWS; do
  fixture="pipeline_dynamic_decl_${row%%:*}_broken"
  text="can't declare ${row#*:} dynamically"
  if gate_run "$IYI" build -o "$WORK_NATIVE/$fixture.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$fixture.hosted" 2>&1 ||
     ! grep -Fq -- "Error: $text" "$WORK/$fixture.hosted"; then
    echo "  FAIL: hosted did not refuse $fixture with '$text'"
    status=1
  elif port_refuses_fixture "$WORK/tool$EXE" "$fixture" "$text"; then
    echo "  $fixture refused by hosted and native: $text"
  else
    echo "  FAIL: the port did not refuse $fixture with '$text'"
    status=1
  fi
done
dynamic_decl_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/dynamic_decl_tool" || return 2
  dynamic_decl_rows_refused "$WORK/dynamic_decl_tool$EXE"
}
prove_mutation "a declaration written inside an expression is declared" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    @in_expression = @in_expression + 1 if TopLevelVisitor.nesting_expression?(node)
    true' \
  '    true' -- dynamic_decl_mutation_check || status=1

echo "== 4i-cast. A cast whose operand shares no type with its target is refused, in lowered code and in a block no yield runs"
cast_impossible_rows_refused() {
  local row
  for row in "$@"; do
    port_refuses_fixture "$WORK/cast_impossible_tool$EXE" "${row%%:*}" "${row#*:}" || return $?
  done
  return 0
}
cast_impossible_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/cast_impossible_tool" || return 2
  cast_impossible_rows_refused "$@"
}
for fixture in pipeline_cast_impossible_broken pipeline_cast_impossible_union_broken pipeline_cast_unread_block_broken; do
  case "$fixture" in
    pipeline_cast_impossible_broken) text="can't cast Int32 to Float64" ;;
    pipeline_cast_impossible_union_broken) text="can't cast (Int32 | String) to Float64" ;;
    *) text="can't cast Int32 to String" ;;
  esac
  if gate_run "$IYI" build -o "$WORK_NATIVE/$fixture.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$fixture.hosted" 2>&1 ||
     ! grep -Fq -- "Error: $text" "$WORK/$fixture.hosted"; then
    echo "  FAIL: hosted did not refuse $fixture with '$text'"
    status=1
  elif port_refuses_fixture "$WORK/tool$EXE" "$fixture" "$text"; then
    echo "  $fixture refused by hosted and native: $text"
  else
    echo "  FAIL: the port did not refuse $fixture with '$text'"
    status=1
  fi
done
prove_mutation "a cast of a number to another number type is refused where it is typed" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    refuse_impossible_cast(node)' \
  '    nil' -- \
  cast_impossible_mutation_check "pipeline_cast_impossible_union_broken:can't cast (Int32 | String) to Float64" || status=1
prove_mutation "a cast in a block no yield runs is accepted" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    message = impossible_cast_message(node, @typeof_nest > 0)
    message = nil if message && loop_assigned_object?(node)' \
  '    return nil
    message = impossible_cast_message(node, @typeof_nest > 0)
    message = nil if message && loop_assigned_object?(node)' -- \
  cast_impossible_mutation_check "pipeline_cast_unread_block_broken:can't cast Int32 to String" || status=1
# The other shapes of an assignment with no effect, each refused by both: a parameter, an instance and a class
# variable in a def, `x ||= x`, a block parameter, and a def a literal-false branch calls before live code does.
for shape in param ivar cvar or_assign block_arg dead_then_live; do
  bad="pipeline_self_assign_${shape}_broken"
  if gate_run "$IYI" build -o "$WORK_NATIVE/$bad.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$bad.iyi" > "$WORK/$bad.hosted" 2>&1 ||
     ! grep -Fq -- "expression has no effect" "$WORK/$bad.hosted"; then
    echo "  FAIL: hosted did not refuse $bad with 'expression has no effect'"
    status=1
  elif port_refuses_fixture "$WORK/tool$EXE" "$bad" "expression has no effect"; then
    echo "  $bad refused by hosted and native: expression has no effect"
  else
    echo "  FAIL: the port did not refuse $bad with 'expression has no effect'"
    status=1
  fi
done
# port_builds_fixture TOOL FIXTURE TEXT: 0 when TOOL builds bench/fixtures/FIXTURE.iyi, 1 when it refuses it with
# TEXT, 2 otherwise.
port_builds_fixture() {
  local rc=0
  rm -f "$WORK/$2.built$EXE"
  "$1" "$REPO_NATIVE/bench/fixtures/$2.iyi" -o "$WORK_NATIVE/$2.built$EXE" --pipeline typed --prelude --probe-phase \
    > "$WORK/$2.built.log" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] && [ -e "$WORK/$2.built$EXE" ] && return 0
  if [ "$rc" -eq 1 ] && [ ! -e "$WORK/$2.built$EXE" ] && grep -Fq -- "$3" "$WORK/$2.built.log"; then
    echo "decisive: $2 is refused: $3"
    return 1
  fi
  cat "$WORK/$2.built.log"
  return 2
}
builds_mutation_check() {
  site_build "$WORK/builds_tool" || return 2
  port_builds_fixture "$WORK/builds_tool$EXE" "$@"
}
# A class variable's initializer that assigns it to itself builds on both (pipeline_self_assign_type_body reads the
# variable while initializing it, so neither runs it).
if ! gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_self_assign_type_body.hosted$EXE" \
     "$REPO_NATIVE/bench/fixtures/pipeline_self_assign_type_body.iyi" > "$WORK/pipeline_self_assign_type_body.hosted" 2>&1; then
  echo "  FAIL: hosted did not build pipeline_self_assign_type_body"
  cat "$WORK/pipeline_self_assign_type_body.hosted"
  status=1
elif port_builds_fixture "$WORK/tool$EXE" pipeline_self_assign_type_body "expression has no effect"; then
  echo "  pipeline_self_assign_type_body built by hosted and native"
else
  echo "  FAIL: the port did not build pipeline_self_assign_type_body"
  status=1
fi
prove_mutation "a type body's class variable initializer is checked as an assignment in a def" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return false if (target.is_a?(InstanceVar) || target.is_a?(ClassVar)) && typing_def.nil?' '    return false if false' -- \
  builds_mutation_check pipeline_self_assign_type_body "expression has no effect" || status=1

echo "== 4i-b2. Checks hosted makes of code nothing uses, and an instance variable's declaration is no unsafe value"
# Each fixture below is refused by hosted with the sentence after it, though nothing in it uses what is wrong:
#   - an alias's value: TypeDeclarationVisitor#visit(Alias) resolves every alias (type_lookup.cr 310);
#   - `private` on a trait: top_level_visitor.cr visit(VisibilityModifier);
#   - a selective import of a name its module does not mark `pub`: top_level_visitor.cr visit(UsingDecl), R-2b;
#   - `.or` and `!` on a value with no error member, in a def nothing calls: check_error_union_operand.
#   - a type its unit declares unmarked and then reopens `pub`: still private, so no lookup finds it, though its
#     name is exported and the import is not refused (top_level_visitor.cr sets `private` and never back).
# The port refuses each with the same sentence. Each mutation below accepts one again.
while IFS='|' read -r bad text; do
  [ -n "$bad" ] || continue
  if gate_run "$IYI" build -o "$WORK_NATIVE/$bad.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$bad.iyi" > "$WORK/$bad.hosted" 2>&1 ||
     ! grep -Fq -- "$text" "$WORK/$bad.hosted"; then
    echo "  FAIL: hosted did not refuse $bad with '$text'"
    head -8 "$WORK/$bad.hosted"
    status=1
  elif port_refuses_fixture "$WORK/tool$EXE" "$bad" "$text"; then
    echo "  $bad refused by hosted and native: $text"
  else
    echo "  FAIL: the port did not refuse $bad with '$text'"
    status=1
  fi
done <<'UNUSED_CHECKS'
pipeline_check_alias_not_generic|Int32 is not a generic type, it's a struct
pipeline_check_private_trait|can't apply visibility modifier
pipeline_check_import_unexported|PipelineCheckExports::Lib does not export `Inner`, `Util`. an import brings in only what a module marks `pub` — add `pub` to the declaration if it is meant to be part of the module's surface (SPEC.md R-2b)
pipeline_check_or_no_error|`.or` has no error to recover: no member of Int32 implements `Error`. `.or` is for a union with an error member — see SPEC.md III.1.3
pipeline_check_bang_no_error|`!` has no error to propagate: no member of Int32 implements `Error`. `!` is for a union with an error member — see SPEC.md III.1
pipeline_check_import_reopened_late|undefined constant Late
pipeline_import_glob_module_broken|undefined constant Helper
pipeline_macro_annotation_hidden|does not export
pipeline_macro_env_broken|wrong number of arguments for macro '::env' (given 0, expected 1)
pipeline_macro_env_arity_broken|wrong number of arguments for macro '::env' (given 2, expected 1)
pipeline_macro_ann_unknown_broken|undefined constant Nope
pipeline_hook_arity_broken|wrong number of parameters for macro 'inherited' (given 1, expected 0)
pipeline_hook_method_added_arity_broken|wrong number of parameters for macro 'method_added' (given 0, expected 1)
pipeline_hook_effect_class_broken|@[Effect] is only permitted on defs in runtime library files
pipeline_hook_effect_enum_broken|@[Effect] is only permitted on defs in runtime library files
pipeline_cvar_subclass_broken|can't infer the type of class variable '@@n' of B
pipeline_enum_flags_all_broken|flags enum can't redefine All member. None and All are autogenerated
pipeline_enum_flags_none_broken|flags enum can't redefine None member to non-0
pipeline_cvar_subclass_macro_broken|can't infer the type of class variable '@@n' of Q
pipeline_cvar_subclass_made_broken|can't infer the type of class variable '@@n' of Q
pipeline_cvar_subclass_begin_broken|can't infer the type of class variable '@@n' of Q
pipeline_macro_first_arity_broken|wrong number of arguments for macro 'ArrayLiteral#first' (given 1, expected 0)
pipeline_decl_path_alias_instance_broken|Real(Int32) can't be used as a namespace
pipeline_decl_path_site_cvar_broken|class variable '@@cv' of Sub::A is not nilable (it's Int32) so it must have an initializer
pipeline_include_argument_later_broken|undefined constant Foo
pipeline_include_argument_plain_later_broken|undefined constant Foo
pipeline_inherited_recursion_broken|macro expansion nested more than 64 deep
UNUSED_CHECKS
prove_mutation "an alias's value is not resolved where it is declared" "$REPO/src/compiler/lower/program.iyi" \
  '      program.remove_alias(written)' '      nil' -- \
  after_typing_mutation_check pipeline_check_alias_not_generic "Int32 is not a generic type, it's a struct" || status=1
prove_mutation "a visibility modifier applies to anything" "$REPO/src/compiler/semantic/top_level.iyi" \
  "    raise_at(node, \"can't apply visibility modifier\")" '    false' -- \
  after_typing_mutation_check pipeline_check_private_trait "can't apply visibility modifier" || status=1
prove_mutation "an annotation its module does not export is reached by a qualified name" "$REPO/src/compiler/semantic/top_level.iyi" \
  '        kind.visibility = Visibility::Private' '        nil' -- \
  after_typing_mutation_check pipeline_macro_annotation_hidden 'does not export' || status=1
prove_mutation "a selective import reaches a name its module does not export" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return if declared_unexported.empty? && absent.empty?' '    return' -- \
  after_typing_mutation_check pipeline_check_import_unexported 'PipelineCheckExports::Lib does not export `Inner`, `Util`.' || status=1
prove_mutation "\`!\` and \`.or\` on a value with no error member are typed as any other" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      verb = construct == "!" ? "propagate" : "recover"' '      return nil' -- \
  after_typing_mutation_check pipeline_check_bang_no_error '`!` has no error to propagate' || status=1
# A type its unit writes `pub` once and reopens without `pub` stays exported (hosted's add-only exported names,
# types.cr 1121-1136): the selective import of pipeline_import_reopened_pub builds on both.
if ! gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_import_reopened_pub.hosted$EXE" \
     "$REPO_NATIVE/bench/fixtures/pipeline_import_reopened_pub.iyi" > "$WORK/pipeline_import_reopened_pub.hosted" 2>&1; then
  echo "  FAIL: hosted did not build pipeline_import_reopened_pub"
  cat "$WORK/pipeline_import_reopened_pub.hosted"
  status=1
elif port_builds_fixture "$WORK/tool$EXE" pipeline_import_reopened_pub "does not export"; then
  echo "  pipeline_import_reopened_pub built by hosted and native"
else
  echo "  FAIL: the port did not build pipeline_import_reopened_pub"
  status=1
fi
prove_mutation "a unit's exports are its types that are not private" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return exported_name?(unit, name) if unit.iyi_unit' '    return !found.private? if unit.iyi_unit' -- \
  after_typing_mutation_check pipeline_import_glob_module_broken 'undefined constant Helper' || status=1
prove_mutation "a \`pub\` reopening makes a private type public again" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    if (vis = node.visibility) && !type.private?' '    if vis = node.visibility' -- \
  after_typing_mutation_check pipeline_check_import_reopened_late "undefined constant Late" || status=1
# Instance and class variables declared with a Pointer type and never read or written hold no value the unsafe check
# refuses (hosted types the declaration Nil and leaves its `@p` or `@@p` untyped, main_visitor.cr 474-492): both
# build pipeline_unsafe_ivar_decl. Each mutation reads one of the two declarations as a value again.
if ! gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_unsafe_ivar_decl.hosted$EXE" \
     "$REPO_NATIVE/bench/fixtures/pipeline_unsafe_ivar_decl.iyi" > "$WORK/pipeline_unsafe_ivar_decl.hosted" 2>&1; then
  echo "  FAIL: hosted did not build pipeline_unsafe_ivar_decl"
  cat "$WORK/pipeline_unsafe_ivar_decl.hosted"
  status=1
elif port_builds_fixture "$WORK/tool$EXE" pipeline_unsafe_ivar_decl "is not marked unsafe"; then
  echo "  pipeline_unsafe_ivar_decl built by hosted and native"
else
  echo "  FAIL: the port did not build pipeline_unsafe_ivar_decl"
  status=1
fi
prove_mutation "an instance variable's declaration is read as an unsafe value" "$REPO/src/compiler/semantic/unsafe_check.iyi" \
  '    return true unless node.var.is_a?(InstanceVar) || node.var.is_a?(ClassVar)' '    return true unless node.var.is_a?(ClassVar)' -- \
  builds_mutation_check pipeline_unsafe_ivar_decl "\`@p\` is a \`(Pointer(Int32) | Nil)\`" || status=1
prove_mutation "a class variable's declaration is read as an unsafe value" "$REPO/src/compiler/semantic/unsafe_check.iyi" \
  '    return true unless node.var.is_a?(InstanceVar) || node.var.is_a?(ClassVar)' '    return true unless node.var.is_a?(InstanceVar)' -- \
  builds_mutation_check pipeline_unsafe_ivar_decl "\`@@registry\` is a \`(Pointer(Int64) | Nil)\`" || status=1

echo "== 4i-c. Blocks never yielded, typed block parameters never read, captured blocks forwarded, a block given to a def that takes none or none to one that needs it, typeof in a declared type"
# Section 4i runs pipeline_unyielded_block, pipeline_unread_typed_block, pipeline_block_forward and
# pipeline_typeof_declaration and refuses their broken copies. The other shapes below are refused by both: a typed
# block parameter never read still types the block's body, its writes and a forwarded `&proc`; a call without a
# block to a def that needs one; a block given to a def whose `_by` sibling is the block form, named in the
# refusal; a captured block naming more parameters than its inputs; a generated `new` whose initialize never reads
# its typed block parameter, given a block of the wrong result or no block, a generic class's on its instance too; a
# typed block parameter never read whose
# lone tuple input unpacks across the block's parameters, whose inputs a splat parameter takes as one tuple, whose
# inputs are fewer than the parameters besides a splat, and whose output is a free variable the arguments bound.
# Each mutation below undoes one part: the port then refuses a program hosted builds, builds one hosted refuses,
# or refuses the broken copy in other words than hosted's.
for pair in "unread_typed_block_body:undefined method 'zork' for Int32" \
            "unread_typed_block_write:expected argument #1 to 'only' to be Int32, not (Int32 | String)" \
            "unread_typed_block_proc:no overload matches 'Proc(String, String)#call' with type Int32" \
            "unread_typed_block_unpack:expected block to return Int32, not String" \
            "unread_typed_block_splat:expected block to return Int32, not String" \
            "unread_typed_block_splat_arity:too many block parameters (given 2+, expected maximum 1)" \
            "unread_typed_block_free:expected block to return Int32, not String" \
            "yield_too_many_block_params:too many block parameters (given 2, expected maximum 1)" \
            "unread_typed_block_unbound_after:undefined method 'zork' for Int32" \
            "dispatch_block_array:Array(Int32), not Array(Bool | Int32)" \
            "unyielded_block_missing:'need' is expected to be invoked with a block, but no block was given" \
            "unyielded_block_new:'Needs.new' is expected to be invoked with a block, but no block was given" \
            "unyielded_block_new_generic:'Holds(Int32).new' is expected to be invoked with a block, but no block was given" \
            "unyielded_block_by:\`rank_by\` is the block form" \
            "block_forward_arity:wrong number of block parameters (given 2, expected 1)" \
            "block_forward_new:expected block to return Int32, not String"; do
  bad="pipeline_${pair%%:*}_broken"
  expected="${pair#*:}"
  if gate_run "$IYI" build -o "$WORK_NATIVE/$bad.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$bad.iyi" > "$WORK/$bad.hosted" 2>&1 ||
     ! grep -Fq -- "$expected" "$WORK/$bad.hosted"; then
    echo "  FAIL: hosted did not refuse $bad with '$expected'"
    status=1
  elif port_refuses_fixture "$WORK/tool$EXE" "$bad" "$expected"; then
    echo "  $bad refused by hosted and native: $expected"
  else
    echo "  FAIL: the port did not refuse $bad with '$expected'"
    status=1
  fi
done
# port_refuses_with TOOL FIXTURE TEXT: 0 when TOOL refuses bench/fixtures/FIXTURE.iyi with TEXT, 1 when it builds
# it or refuses it without TEXT, 2 when it could not be run.
port_refuses_with() {
  local rc=0
  rm -f "$WORK/$2.with$EXE"
  "$1" "$REPO_NATIVE/bench/fixtures/$2.iyi" -o "$WORK_NATIVE/$2.with$EXE" --pipeline typed --prelude --probe-phase \
    > "$WORK/$2.with.log" 2>&1 || rc=$?
  [ "$rc" -eq 1 ] && [ ! -e "$WORK/$2.with$EXE" ] && grep -Fq -- "$3" "$WORK/$2.with.log" && return 0
  if [ "$rc" -eq 0 ] || [ "$rc" -eq 1 ]; then
    echo "decisive: $2 is not refused with: $3"
    return 1
  fi
  cat "$WORK/$2.with.log"
  return 2
}
refuses_with_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/refuses_with_tool" || return 2
  port_refuses_with "$WORK/refuses_with_tool$EXE" "$@"
}
prove_mutation_all "a block parameter the normalizer drops leaves its def taking no block" \
  "$REPO/src/compiler/semantic/normalizer.iyi" \
  '        res.macro_yields = true' '        res.macro_yields = false' -- \
  builds_mutation_check pipeline_unyielded_block "is not expected to be invoked with a block" || status=1
prove_mutation "a block the def never yields is read as typed" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      if final_blk_t = ((written_dead || untyped_reason?(blk).nil?) ? type_of?(blk) : child_type(blk))' '      if final_blk_t = (written_dead ? type_of?(blk) : child_type(blk))' -- \
  builds_mutation_check pipeline_unyielded_block "BUG: node has no type" || status=1
prove_mutation "a block given to a def that takes none is refused as no overload" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    mismatch = !candidates.empty? && candidates.all? { |d| CallMatch.yields?(d) != given_block }' '    mismatch = false' -- \
  refuses_with_mutation_check pipeline_unyielded_block_broken "'plain' is not expected to be invoked with a block" || status=1
prove_mutation "a block given to a def that needs one is refused as no overload" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    mismatch = !candidates.empty? && candidates.all? { |d| CallMatch.yields?(d) != given_block }' '    mismatch = false' -- \
  refuses_with_mutation_check pipeline_unyielded_block_missing_broken "'need' is expected to be invoked with a block, but no block was given" || status=1
prove_mutation "a block given to a def that takes none never names the def's _by sibling" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          unless paired_defs.empty?' '          if false' -- \
  refuses_with_mutation_check pipeline_unyielded_block_by_broken "\`rank_by\` is the block form" || status=1
# A call on a value narrowed to the generic GB (`case o when GB`, or by a module GB includes) is looked up through GB's
# including types, and hosted looks it up again only when GB gets a new instance. GD(Int32) (`GD(T) < GB(T)`) made
# after the call was typed, under the GB(Int32) that K (`K < GB(Int32)`) made before, gets no arm there:
# pipeline_virtual_late_generic_twice (late) and pipeline_virtual_generic_pick (pick) print nothing for it (`no`,
# `no k`). With (GB | Oth+) the call observes Oth, which GD(Int32) does not notify (pipeline_virtual_generic_union_virtual,
# `no k oth oth2`). Hosted's output for those three differs between its default and its --release build (the dispatch ends
# in an unreachable: `no` / `no k` against `no k` / `no k k`), so it is not defined, and the port refuses all three by name
# rather than print `gd`. pipeline_virtual_generic_module_narrow, whose call an overload restricts to a module GB includes, has
# an arm on GB(Int32)+ for the missed type, which hosted runs for it (`no k gb`): the port keeps that arm and runs it as
# hosted does (below). The first mutation drops the refusal, and all three build; the second lets a call observing a
# non-generic class see every later instance, and the union one builds.
GENERIC_MISSED_REFUSAL="is made after the call was typed and after the generic class hosted's lookup observes got its last instance"
GENERIC_MISSED_FIXTURES="pipeline_virtual_late_generic_twice pipeline_virtual_generic_pick pipeline_virtual_generic_union_virtual"
generic_missed_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/generic_missed_tool" || return 2
  local fixture rc built=0
  for fixture in $GENERIC_MISSED_FIXTURES; do
    rc=0
    port_refuses_with "$WORK/generic_missed_tool$EXE" "$fixture" "$GENERIC_MISSED_REFUSAL" || rc=$?
    [ "$rc" -eq 2 ] && return 2
    [ "$rc" -eq 1 ] && built=$((built + 1))
  done
  if [ "$built" -eq 3 ]; then
    echo "decisive: no generic-notice fixture is refused"
    return 1
  fi
  echo "  the mutant still refuses $((3 - built)) of the generic-notice fixtures"
  return 0
}
generic_missed_ok=1
for pair in 'pipeline_virtual_late_generic_twice|no' 'pipeline_virtual_generic_pick|no\nk' 'pipeline_virtual_generic_union_virtual|no\nk\noth\noth2'; do
  fixture=${pair%%|*} hosted_out=${pair#*|}
  gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$fixture.hosted" 2> "$WORK/$fixture.hosted.err" || true
  # Hosted's dispatch has no arm for the missed value (GD(Int32)): on Linux it falls through and prints the
  # remaining values; on darwin the unreachable arm traps, so stdout is the expected output up to the missed
  # value and the run dies by trap. Either proves the miss (printing `gd` there would fail both forms).
  hosted_got="$(cat "$WORK/$fixture.hosted")"
  hosted_want="$(printf "$hosted_out")"
  hosted_missed=0
  if [ "$hosted_got" != "$hosted_want" ]; then
    case "$hosted_want" in
      "$hosted_got"$'\n'*)
        [ -n "$hosted_got" ] && grep -Eq 'TRAP|killed by signal' "$WORK/$fixture.hosted.err" && hosted_missed=1 ;;
    esac
    if [ "$hosted_missed" -eq 0 ]; then
      echo "  FAIL: hosted no longer misses GD(Int32) in $fixture; revisit the refusal (NEEDS.md)"
      cat "$WORK/$fixture.hosted" "$WORK/$fixture.hosted.err"
      status=1 generic_missed_ok=0
    fi
  fi
  if [ "$hosted_got" = "$hosted_want" ] || [ "$hosted_missed" -eq 1 ]; then
    if port_refuses_with "$WORK/tool$EXE" "$fixture" "$GENERIC_MISSED_REFUSAL"; then
      echo "  $fixture refused by name, where hosted's dispatch has no arm for GD(Int32)"
    else
      echo "  FAIL: $fixture is not refused by name: $GENERIC_MISSED_REFUSAL"
      status=1 generic_missed_ok=0
    fi
  fi
done
if [ "$generic_missed_ok" -eq 1 ]; then
  prove_mutation "a call on a generic class runs with a type hosted's lookup never saw" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      unless missed.empty?
        known = @call_dispatch_targets[node]? || [] of DispatchTarget' \
    '      unless true
        known = @call_dispatch_targets[node]? || [] of DispatchTarget' -- \
    generic_missed_mutation_check || status=1
  prove_mutation "a call observing a non-generic class sees a generic instance made outside it" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'    seen_at = typed_at\n    if notifier.is_a?(GenericClassType)' \
    $'    seen_at = typed_at\n    return missed unless notifier.is_a?(GenericClassType)\n    if notifier.is_a?(GenericClassType)' -- \
    refuses_with_mutation_check pipeline_virtual_generic_union_virtual "$GENERIC_MISSED_REFUSAL" || status=1
  # A value narrowed to GB, alone or in a union, is looked up over GB's including types, and the call observes GB: what the
  # end of the typing compares to tell such a type.
  prove_mutation "a call on a generic class value is not noted for a later instance" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        @subclass_call_sites << SubclassCallSite.new(node, nil, rec_type, -1, caller_scope, written_receiver, @program.type_clock, typing_def, @inert_depth > 0)' '        nil' -- \
    refuses_with_mutation_check pipeline_virtual_late_generic_twice "$GENERIC_MISSED_REFUSAL" || status=1
  prove_mutation "a generic class in a union receiver is not replaced by its including types" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      members << (member.is_a?(GenericClassType) ? TypeIndirection.remove_indirection(member) : member)' '      members << member' -- \
    refuses_with_mutation_check pipeline_virtual_generic_union_virtual "$GENERIC_MISSED_REFUSAL" || status=1
fi
# closure_run_check TOOL STEM: 0 when TOOL builds bench/fixtures/STEM.iyi for a target this host runs and it prints as
# hosted's build does, 1 when it prints otherwise, 2 when either compiler fails.
closure_run_check() {
  local out="$WORK/$2.runcheck$EXE" rc=0 target=()
  [ "$CAN_RUN_ELF" -eq 1 ] && target=(--target "$OWN_TARGET")
  rm -f "$out"
  "$1" "$REPO_NATIVE/bench/fixtures/$2.iyi" -o "$(native_path "$out")" --pipeline typed --prelude \
    ${target[@]+"${target[@]}"} > "$WORK/$2.runcheck.log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ] || [ ! -f "$out" ]; then
    echo "  INVALID: the typed pipeline did not build $2 (exit $rc)" >&2
    cat "$WORK/$2.runcheck.log" >&2
    return 2
  fi
  if [ ! -x "$WORK/$2.runcheck.hosted$EXE" ] &&
     ! gate_run "$IYI" build -o "$WORK_NATIVE/$2.runcheck.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$2.iyi" \
       > "$WORK/$2.runcheck.hosted.log" 2>&1; then
    echo "  INVALID: the hosted compiler does not build $2" >&2
    cat "$WORK/$2.runcheck.hosted.log" >&2
    return 2
  fi
  if [ "${3:-}" = panic ]; then
    own_run_equal_panic "$out" "$WORK/$2.runcheck.hosted$EXE" "$2.runcheck" && return 0
  else
    own_run_equal "$out" "$WORK/$2.runcheck.hosted$EXE" "$2.runcheck" && return 0
  fi
  echo "  $2: $OWN_RUN; typed prints $(tr '\n' ' ' < "$WORK/$2.runcheck.typed.out")and hosted $(tr '\n' ' ' < "$WORK/$2.runcheck.hosted.out")"
  return 1
}
# closure_run_refusal_check FIXTURE: as closure_run_mutation_check for a mutant that makes the typed pipeline refuse the
# fixture with any sentence (a macro method answering nil where the answer was a node, an undefined constant): the
# refusal is the difference the proof looks for. A crash (BUG:) is not a refusal.
closure_run_refusal_check() {
  site_build "$WORK/closure_run_tool" || return 2
  local rc=0
  closure_run_check "$WORK/closure_run_tool$EXE" "$1" "${2:-}" 2> "$WORK/$1.runcheck.mutant.err" || rc=$?
  if [ "$rc" -eq 2 ] && grep -q '^  INVALID: the typed pipeline did not build' "$WORK/$1.runcheck.mutant.err" &&
     ! grep -q 'BUG:' "$WORK/$1.runcheck.log"; then
    echo "  $1: the mutant's typed pipeline refuses it: $(grep -m1 -E '^(iyi: panic: |Error: )' "$WORK/$1.runcheck.log")"
    return 1
  fi
  cat "$WORK/$1.runcheck.mutant.err" >&2
  return "$rc"
}
# A made-after type that an arm of the call on a virtual owner covers (a value narrowed by a module GB includes: the arm on
# GB(Int32)+) is dispatched to that arm by hosted, which prints `gb` for GD(Int32). The call keeps its targets (the lowering's
# cover check leaves it as typed) and the arms of the types hosted's lookup saw.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_virtual_generic_module_narrow; then
    echo "  pipeline_virtual_generic_module_narrow runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_virtual_generic_module_narrow.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_virtual_generic_module_narrow does not run as hosted's"
    status=1
  fi
  prove_mutation "a type made after a call is refused though an arm on a virtual owner covers it" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '          covered = known.any? { |target| target.receiver.is_a?(VirtualType) && type.implements?(target.receiver.as(VirtualType).base_type) }' \
    '          covered = false' -- \
    closure_run_refusal_check pipeline_virtual_generic_module_narrow || status=1
  prove_mutation "a call that keeps an arm for a made-after type is checked for cover" \
    "$REPO/src/compiler/lower/call.iyi" \
    '  return if low.analysed.missed_notice_calls.includes?(node.object_id)' '  nil' -- \
    closure_run_refusal_check pipeline_virtual_generic_module_narrow || status=1
else
  host_limited "selfhost_pipeline: the run check of pipeline_virtual_generic_module_narrow needs a host that runs the programs it builds"
fi
# The same narrowed call when GD(String) makes GB(String) after GD(Int32) exists
# (pipeline_virtual_generic_two_instances): GB's new instance makes hosted look the call up again, it dispatches every
# value right (`no k gd gd`), and the port runs it equal. The mutation ignores GB's later instances, and the port
# refuses it.
generic_two_check() { target_fixture_check "$1" pipeline_virtual_generic_two_instances generic_two "${2:-}" "${3:-}"; }
generic_two_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/generic_two_tool" || return 2
  generic_two_check "$WORK/generic_two_tool$EXE" "${1:-}" "${2:-}"
}
if gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/pipeline_virtual_generic_two_instances.iyi" > "$WORK/generic_two.hosted" 2> "$WORK/generic_two.hosted.err" &&
   [ "$(cat "$WORK/generic_two.hosted")" = "$(printf 'no\nk\ngd\ngd')" ] && generic_two_check "$WORK/tool$EXE" &&
   { [ "$CAN_RUN_MACHO" -eq 0 ] || cmp -s "$WORK/generic_two.hosted" "$WORK/generic_two.run.out"; }; then
  if [ "$CAN_RUN_MACHO" -eq 1 ]; then echo "  a narrowed call that hosted looks up again runs, run-equal with hosted"; else echo "  hosted runs the program; native target emitted"; fi
  prove_mutation "a generic class's later instance does not count as hosted's new lookup" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'        announced = instance.as(GenericClassInstanceType).announced_at\n        seen_at = announced if announced > seen_at' \
    $'        announced = instance.as(GenericClassInstanceType).announced_at\n        seen_at = announced if false' -- generic_two_mutation_check \
    src/compiler/semantic/main_visitor.iyi "^not ported: the call name on .*, whose including type .* $GENERIC_MISSED_REFUSAL" || status=1
else
  echo "  FAIL: a narrowed call that hosted looks up again after GB's new instance"
  echo "  hosted:"; cat "$WORK/generic_two.hosted" "$WORK/generic_two.hosted.err"
  [ -f "$WORK/generic_two.run.out" ] && { echo "  native:"; cat "$WORK/generic_two.run.out"; }
  status=1
fi
# The narrowed call typed only in the definition probe's `show<Base+>`, while every call passes a concrete value
# (pipeline_virtual_generic_concrete_calls): hosted never generates that instance and prints `no k gd`, and the port
# runs it equal. The mutation counts a site no live code reaches, and the port refuses it.
generic_concrete_check() { target_fixture_check "$1" pipeline_virtual_generic_concrete_calls generic_concrete "${2:-}" "${3:-}"; }
generic_concrete_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/generic_concrete_tool" || return 2
  generic_concrete_check "$WORK/generic_concrete_tool$EXE" "${1:-}" "${2:-}"
}
if gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/pipeline_virtual_generic_concrete_calls.iyi" > "$WORK/generic_concrete.hosted" 2> "$WORK/generic_concrete.hosted.err" &&
   [ "$(cat "$WORK/generic_concrete.hosted")" = "$(printf 'no\nk\ngd')" ] && generic_concrete_check "$WORK/tool$EXE" &&
   { [ "$CAN_RUN_MACHO" -eq 0 ] || cmp -s "$WORK/generic_concrete.hosted" "$WORK/generic_concrete.run.out"; }; then
  if [ "$CAN_RUN_MACHO" -eq 1 ]; then echo "  a narrowed call typed only in a definition probe runs, run-equal with hosted"; else echo "  hosted runs the program; native target emitted"; fi
  prove_mutation "a narrowed call typed only in a definition probe is refused" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '          next if @inert_ledger.inert.includes?(typed_in.as(Def).object_id)' \
    '          next if false && @inert_ledger.inert.includes?(typed_in.as(Def).object_id)' -- generic_concrete_mutation_check \
    src/compiler/semantic/main_visitor.iyi "^not ported: the call name on .*, whose including type GD\\(Int32\\) $GENERIC_MISSED_REFUSAL" || status=1
else
  echo "  FAIL: a narrowed call typed only in a definition probe"
  echo "  hosted:"; cat "$WORK/generic_concrete.hosted" "$WORK/generic_concrete.hosted.err"
  [ -f "$WORK/generic_concrete.run.out" ] && { echo "  native:"; cat "$WORK/generic_concrete.run.out"; }
  status=1
fi
# The same classes met by a plain late dispatch over Base+, with no narrowing to the generic GB
# (pipeline_virtual_late_generic_plain), and by Base#name's definition probe in the fixtures above: the call observes
# Base, hosted dispatches it right (`gd`, `sub`) and the port runs it equal. The mutation counts SubGB, met twice
# with one def, as dispatch on an argument (train7's refusal of the shape).
generic_plain_check() { target_fixture_check "$1" pipeline_virtual_late_generic_plain generic_plain "${2:-}" "${3:-}"; }
if gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/pipeline_virtual_late_generic_plain.iyi" > "$WORK/generic_plain.hosted" 2> "$WORK/generic_plain.hosted.err" &&
   [ "$(cat "$WORK/generic_plain.hosted")" = "$(printf 'gd\nsub')" ] && generic_plain_check "$WORK/tool$EXE" &&
   { [ "$CAN_RUN_MACHO" -eq 0 ] || cmp -s "$WORK/generic_plain.hosted" "$WORK/generic_plain.run.out"; }; then
  if [ "$CAN_RUN_MACHO" -eq 1 ]; then echo "  a plain late dispatch next to a generic sibling runs, run-equal with hosted"; else echo "  hosted runs the program; native target emitted"; fi
  prove_mutation "a plain late dispatch that meets a class twice is refused" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        next if known.object_id == arm.definition.object_id' '        next if false && known.object_id == arm.definition.object_id' -- twice_met_mutation_check pipeline_virtual_late_generic_plain \
    'the call tag dispatched on an argument on Base+, whose subclass GD(Int32) is made after the call was typed' || status=1
else
  echo "  FAIL: a plain late dispatch next to a generic sibling instance"
  echo "  hosted:"; cat "$WORK/generic_plain.hosted" "$WORK/generic_plain.hosted.err"
  [ -f "$WORK/generic_plain.run.out" ] && { echo "  native:"; cat "$WORK/generic_plain.run.out"; }
  status=1
fi
# A call narrowed to a generic class whose instances are made after its definition probe typed it, a new instance of
# the generic class after each (pipeline_virtual_late_generic_widen): hosted re-looks it up each time
# (Call#on_new_subclass) and the port's retry with the instances made first runs it equal. The mutation drops the
# preseeding, and the widened call is refused again by name.
generic_widen_check() { target_fixture_check "$1" pipeline_virtual_late_generic_widen generic_widen "${2:-}" "${3:-}"; }
generic_widen_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/generic_widen_tool" || return 2
  generic_widen_check "$WORK/generic_widen_tool$EXE" "${1:-}" "${2:-}"
}
# The last line is Class.crystal_type_id: its value differs by host (312 on Linux, 294 on darwin), so only the
# lines above it are pinned; the run-equal comparison below holds the native run to this host's own value.
if gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/pipeline_virtual_late_generic_widen.iyi" > "$WORK/generic_widen.hosted" 2> "$WORK/generic_widen.hosted.err" &&
   [ "$(sed '$d' "$WORK/generic_widen.hosted")" = "$(printf 'no\nno\ngb\nGB(Int32)\nno\ngb\nGB(Int32)\ngd\nGD(String)\nno\ngb\nGB(Int32)\ngd\nGD(String)\ngb\nGB(Float64)')" ] &&
   case "$(sed -n '$p' "$WORK/generic_widen.hosted")" in ''|*[!0-9]*) false ;; *) true ;; esac && generic_widen_check "$WORK/tool$EXE" &&
   { [ "$CAN_RUN_MACHO" -eq 0 ] || cmp -s "$WORK/generic_widen.hosted" "$WORK/generic_widen.run.out"; }; then
  if [ "$CAN_RUN_MACHO" -eq 1 ]; then echo "  a call narrowed to a generic class widens over instances made after it was typed, run-equal with hosted"; else echo "  hosted runs the program; native target emitted"; fi
  prove_mutation "the generic instances a refused run found are not made before the bodies pass" "$REPO/src/compiler/lower/program.iyi" \
    '  typed.visitor.preseed_late_instances(LateInstances.seed) unless LateInstances.seed.empty?' '  typed.visitor.preseed_late_instances([] of String) unless LateInstances.seed.empty?' -- generic_widen_mutation_check \
    src/compiler/semantic/main_visitor.iyi "^not ported: the call class on .*changes type from GB\\(T\\)\\.class to Base\\+\\.class.*$" || status=1
else
  echo "  FAIL: a call narrowed to a generic class over instances made after it was typed"
  echo "  hosted:"; cat "$WORK/generic_widen.hosted" "$WORK/generic_widen.hosted.err"
  [ -f "$WORK/generic_widen.run.out" ] && { echo "  native:"; cat "$WORK/generic_widen.run.out"; }
  status=1
fi
prove_mutation "a typed block parameter the body never reads leaves its block untyped" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '(y_nodes = @current_yield_nodes) && y_nodes.empty?' '(y_nodes = @current_yield_nodes) && y_nodes.empty? && false' -- \
  refuses_with_mutation_check pipeline_unread_typed_block_broken "expected block to return Bool, not String" || status=1
prove_mutation "a block made from a forwarded proc is not typed against an unread block parameter" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if (blk = block) && !target_def.uses_block_arg? && untyped_reason?(blk).nil?' \
  '    if (blk = block) && !target_def.uses_block_arg? && type_of?(blk).nil? && untyped_reason?(blk).nil?' -- \
  refuses_with_mutation_check pipeline_unread_typed_block_proc_broken "no overload matches 'Proc(String, String)#call' with type Int32" || status=1
prove_mutation "a typeof in a local's declared type is looked up as a constant" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if node.var.is_a?(Var) && (TypeOfFinder.within?(node.declared_type) || bare_generic_argument?(node.declared_type))' '    if false' -- \
  builds_mutation_check pipeline_typeof_declaration "undefined constant typeof(x)" || status=1
FORWARD_REFUSED="read before assignment to local variable 'block'"
prove_mutation "an untyped captured block parameter is not typed as a proc" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          if notation = block_notation(target_def, rec_type) || ProcNotation.new' '          if notation = block_notation(target_def, rec_type)' -- \
  builds_mutation_check pipeline_block_forward "$FORWARD_REFUSED" || status=1
prove_mutation "a captured block parameter with no output returns the block's value" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                    resolved_output = @program.nil_type if notation.output.nil?' '                    resolved_output = nil' -- \
  builds_mutation_check pipeline_block_forward "only_nil" || status=1
prove_mutation "a captured block may name more parameters than its inputs" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                elsif splat_names.nil? && blk.args.size > input_types.size' '                elsif false' -- \
  refuses_with_mutation_check pipeline_block_forward_arity_broken "wrong number of block parameters (given 2, expected 1)" || status=1
prove_mutation "a generated new forwards an unread typed block parameter" "$REPO/src/compiler/semantic/top_level.iyi" \
  '      new_def.block_arg = node.block_arg if node.uses_block_arg?' '      new_def.block_arg = node.block_arg' -- \
  builds_mutation_check pipeline_block_forward "$FORWARD_REFUSED" || status=1
prove_mutation "a generic class's new made from its parent's initialize forwards an unread typed block parameter" \
  "$REPO/src/compiler/semantic/new.iyi" \
  '    made.block_arg = init.block_arg if init.uses_block_arg?' '    made.block_arg = init.block_arg' -- \
  builds_mutation_check pipeline_block_forward "$FORWARD_REFUSED" || status=1
prove_mutation "a new's lookup walks past the class's own news, so a call without a block finds a parent's" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return if initializer && !result.empty?' '      return if false' -- \
  refuses_with_mutation_check pipeline_unyielded_block_new_broken "'Needs.new' is expected to be invoked with a block" || status=1
prove_mutation "a generic instance's new lookup walks past its generic type's own news" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return if initializer && !result.empty?' '      return if false' -- \
  refuses_with_mutation_check pipeline_unyielded_block_new_generic_broken "'Holds(Int32).new' is expected to be invoked with a block" || status=1
prove_mutation "a lone tuple input is not unpacked across an unread block's parameters" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if inputs.size == 1 && blk.args.size > 1 && blk.splat_index.nil?' '    if false' -- \
  refuses_with_mutation_check pipeline_unread_typed_block_unpack_broken "expected block to return Int32, not String" || status=1
prove_mutation "a yield with fewer values than its block's parameters is not refused" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        if blk.args.size > values.size' '        if false' -- \
  refuses_with_mutation_check pipeline_yield_too_many_block_params_broken "too many block parameters (given 2, expected maximum 1)" || status=1
prove_mutation "an unread block's splat parameter takes one input, not a tuple of them" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return inputs[0, splat_index] + [tuple_type_of(@program, packed)] +' '      return inputs[0, splat_index] + [packed[0]] +' -- \
  refuses_with_mutation_check pipeline_unread_typed_block_splat_broken "expected block to return Int32, not String" || status=1
# Two guards leave a generated new's variable only its initialize's block output names to the call: the generated-new one
# (the generated def carries no block parameter) and the one for a variable no text of the def names (hosted
# FreeNameFinder), which covers it as well. The mutation drops both, so the variable is undefined.
prove_mutation "a generated new's free variable only its initialize's block output names is undefined" \
  "$REPO/src/compiler/semantic/match.iyi" \
  $'          if signature.block && definition.block_arg.nil? && ts.program.generated_new?(definition)\n            named = false\n            definition.args.each do |arg|\n              if arg_restriction = arg.restriction\n                named = true if FreeBindings.mentions?(arg_restriction, [free_names[j]])\n              end\n            end\n            deferred = true unless named\n          end\n          deferred = true unless FreeNameFinder.mentioned_in?(definition, free_names[j])' \
  $'' -- \
  builds_mutation_check pipeline_block_forward "undefined constant T" || status=1
prove_mutation "a yielded block's output is named as written, not by the free variable's binding" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'return refuse_yielding_call(node, "expected block to return #{block_output_name(out_node, bound)}, not #{bt.to_s}")' \
  'return refuse_yielding_call(node, "expected block to return #{out_node}, not #{bt.to_s}")' -- \
  refuses_with_mutation_check pipeline_unread_typed_block_free_broken "expected block to return Int32, not String" || status=1

echo "== 4i-d. Variables a proc literal or captured block captures and assigns again"
# Hosted types every read of such a variable as the union of all its assignments (main_visitor.cr
# check_mutably_closured): the reads it binds to the variable's MetaVar, by the order it meets them. The port types
# reads by the flow; the closure analysis records the reads hosted binds (ClosuredHints) and the program is compiled
# again with them given the union. pipeline_closure_widen holds shapes where the flow already agrees, built by both;
# pipeline_closure_reassigned and pipeline_closure_fold hold shapes where it does not (a proc or captured block writes
# a new type, a write after the capture, a loop, a declared local, a path that leaves the variable unassigned, a
# parameter, a virtual union, a fold of `(GMeta | Ty+ | Nil)` into `(Ty+ | Nil)`), built by both and run below.
# pipeline_closure_widen_unbound holds a read hosted leaves unbound (a block's write makes the variable mutably
# closured and marks nothing): it is typed by the flow, narrower than the closure's slot, as hosted types it, and the
# lowering reads the slot as that member of its union (run below).
# pipeline_closure_widen also holds a union assigned one of its own members in a closure (refused while the port
# compared an unmerged `((Int32 | Nil) | Int32)` with its reads), declared locals a proc writes (the proc wrote a
# local of its own, and the program printed the first value), and `+=` in a proc literal (its body was never
# normalized). The run check builds it for a target this host runs and compares its output with hosted's.
if gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/pipeline_closure_widen.iyi" > "$WORK/closure_widen.hosted" 2> "$WORK/closure_widen.hosted.err" &&
   target_fixture_check "$WORK/tool$EXE" pipeline_closure_widen closure_widen; then
  if [ "$CAN_RUN_MACHO" -eq 1 ] && ! cmp -s "$WORK/closure_widen.hosted" "$WORK/closure_widen.run.out"; then
    echo "  FAIL: pipeline_closure_widen prints differently"
    diff "$WORK/closure_widen.hosted" "$WORK/closure_widen.run.out" | head -20
    status=1
  else
    echo "  pipeline_closure_widen built by hosted and native: $(tr '\n' ' ' < "$WORK/closure_widen.hosted")"
  fi
else
  echo "  FAIL: pipeline_closure_widen"
  cat "$WORK/closure_widen.hosted" "$WORK/closure_widen.hosted.err"
  status=1
fi
CLOSURE_ANY="is captured by a proc literal or captured block and assigned again"
# from_source COMMAND...: a body's reads take the union where the body stands when they can (ClosuredHints.adopt_in_place). A
# proof about the compilation from source that follows otherwise switches that off first.
from_source() {
  mutation_with_line "$REPO/src/compiler/semantic/closured_hints.iyi" '    @@in_place && @@retries' '    false' "$@"
}
prove_mutation "a closured variable assigned before its capture is refused as if assigned after" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '        if binding.variable.mutably' '        if true' -- \
  builds_mutation_check pipeline_closure_widen "not ported: variable 's' is captured" || status=1
prove_mutation "a closured variable's type is its last assignment, not the merge of all of them" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '          binding.variable.type = TypeMerge.combined_union_of(program, TypeMerge.compact_types(program, binding.held_types(program)))' '          binding.variable.type = binding.assigned_types.last' -- \
  builds_mutation_check pipeline_closure_widen "not ported: variable 'z' is captured" || status=1
prove_mutation "a closured variable's union is the unfolded merge of its assignments" \
  "$REPO/src/compiler/semantic/closured_hints.iyi" \
  '    merged = TypeMerge.combined_union_of(program, TypeMerge.compact_types(program, @values.values))' \
  '    merged = program.type_merge(@values.values)' -- \
  builds_mutation_check pipeline_closure_fold "$CLOSURE_ANY" || status=1
prove_mutation "a declared local's closured type is its declared type, not the union of its values" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '      bind_local(variable, value_type, value_type || declared, true)' '      bind_local(variable, value_type, declared, true)' -- \
  builds_mutation_check pipeline_closure_declared "not ported: variable 'wide' is captured" || status=1
# The reads hosted binds: the port types them with the union only when the closure analysis recorded them, the
# program is compiled again for them, the walk follows hosted's yielded-block rule (assign_to_meta_var: a block's write
# to a variable from outside it makes it mutably closured), and the union settles over every write, later ones too.
prove_mutation "a recorded closured read keeps its flow type" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return hints.read_type(key, flow, @program, typing_def, param_type?(node.name))' '      return nil' -- \
  builds_mutation_check pipeline_closure_reassigned "$CLOSURE_ANY" || status=1
prove_mutation "a program with recorded closured reads is not compiled again" "$REPO/src/compiler/compiler.iyi" \
  '  CLOSURED_RUNS = 8' '  CLOSURED_RUNS = 1' -- \
  from_source builds_mutation_check pipeline_closure_reassigned "$CLOSURE_ANY" || status=1
prove_mutation "a yielded block's write to a variable from outside it leaves it not mutably closured" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '          binding.h_mutably = true if home.node.node_id != @frame.node.node_id' '          binding.h_mutably = false' -- \
  builds_mutation_check pipeline_closure_reassigned "not ported: variable 'b' $CLOSURE_ANY" || status=1
prove_mutation "a closured read typed before a later write widens the union is not typed again" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        closured_widened = pass.closured && ClosuredHints.active.widened_since?(pass.closured_mark)' \
  '        closured_widened = false' -- \
  builds_mutation_check pipeline_closure_reassigned "$CLOSURE_ANY" || status=1
# The port read a declared local a proc or a `defer` cleanup writes at its declared type; hosted's meta var holds the
# values it is assigned, so `wide` and `three` of pipeline_closure_declared (and pipeline_closure_defer's
# wide_declared and wide_three) read without the Nil (and Bool) their declarations allow.
READ_AT_DECLARED=$'        stored = decl_type if uses && uses.mutably\n        flow = stored'
prove_mutation "a declared local a later proc literal writes is read at its declared type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        flow = stored' "$READ_AT_DECLARED" -- \
  builds_mutation_check pipeline_closure_declared "$CLOSURE_ANY" || status=1
prove_mutation "a proc literal's body is not normalized" "$REPO/src/compiler/syntax/transformer.iyi" \
  '    node.def.body = node.def.body.transform(self)' '    node.def.body = node.def.body' -- \
  builds_mutation_check pipeline_closure_widen "unsupported node: OpAssign" || status=1
# closure_run_mutation_check FIXTURE: as closure_run_check with a tool built from the mutated tree. The unmutated tree
# builds FIXTURE and runs it as hosted's (checked above), so a mutant the typed pipeline refuses to build as not ported
# (a type the mutant gives that the lowering has no path for) is a divergence too, not an invalid proof.
closure_run_mutation_check() {
  site_build "$WORK/closure_run_tool" || return 2
  local rc=0
  closure_run_check "$WORK/closure_run_tool$EXE" "$1" "${2:-}" 2> "$WORK/$1.runcheck.mutant.err" || rc=$?
  if [ "$rc" -eq 2 ] && grep -q '^  INVALID: the typed pipeline did not build' "$WORK/$1.runcheck.mutant.err" &&
     grep -q 'is not ported yet$' "$WORK/$1.runcheck.log"; then
    echo "  $1: the mutant's typed pipeline refuses it: $(grep -m1 'is not ported yet$' "$WORK/$1.runcheck.log")"
    return 1
  fi
  cat "$WORK/$1.runcheck.mutant.err" >&2
  return "$rc"
}
# closure_run_verifier_mutation_check FIXTURE [panic]: as closure_run_mutation_check for a mutant whose IR the verifier refuses
# ("block entry has a terminator before its last instruction"): the refusal is the difference the proof looks for.
closure_run_verifier_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/closure_run_tool" || return 2
  local rc=0
  closure_run_check "$WORK/closure_run_tool$EXE" "$1" "${2:-}" 2> "$WORK/$1.runcheck.mutant.err" || rc=$?
  if [ "$rc" -eq 2 ] && grep -q 'the IR verifier refused the module' "$WORK/$1.runcheck.log"; then
    echo "  $1: the mutant's IR fails the verifier: $(grep -m1 'the IR verifier refused the module' "$WORK/$1.runcheck.log")"
    return 1
  fi
  cat "$WORK/$1.runcheck.mutant.err" >&2
  return "$rc"
}
# closure_run_bug_mutation_check FIXTURE [panic]: as closure_run_mutation_check for a mutant the lowering stops on with one of
# its own checks ("BUG: a never-made call has no NoReturn operand"): the crash is the difference the proof looks for.
closure_run_bug_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/closure_run_tool" || return 2
  local rc=0
  closure_run_check "$WORK/closure_run_tool$EXE" "$1" "${2:-}" 2> "$WORK/$1.runcheck.mutant.err" || rc=$?
  if [ "$rc" -eq 2 ] && grep -q '^  INVALID: the typed pipeline did not build' "$WORK/$1.runcheck.mutant.err" &&
     grep -q 'BUG: ' "$WORK/$1.runcheck.log"; then
    echo "  $1: the mutant's lowering stops: $(grep -m1 'BUG: ' "$WORK/$1.runcheck.log" | cut -c1-160)"
    return 1
  fi
  cat "$WORK/$1.runcheck.mutant.err" >&2
  return "$rc"
}
# block_entry_run_mutation_check FIXTURE: as closure_run_mutation_check, where a mutant that refuses the program by name
# ("not ported: a yielded block reads ...", the refusal the port gave before it typed a block with its exit types) is a
# divergence as well.
block_entry_run_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/closure_run_tool" || return 2
  local rc=0
  closure_run_check "$WORK/closure_run_tool$EXE" "$1" 2> "$WORK/$1.runcheck.mutant.err" || rc=$?
  if [ "$rc" -eq 2 ] && grep -q '^  INVALID: the typed pipeline did not build' "$WORK/$1.runcheck.mutant.err" &&
     grep -q 'not ported: ' "$WORK/$1.runcheck.log"; then
    echo "  $1: the mutant's typed pipeline refuses it: $(grep -m1 'not ported: ' "$WORK/$1.runcheck.log" | cut -c1-160)"
    return 1
  fi
  cat "$WORK/$1.runcheck.mutant.err" >&2
  return "$rc"
}
# refused_with TOOL FIXTURE WORDS: 0 when TOOL refuses the fixture (no executable, no BUG:) with WORDS in its output while
# the hosted compiler builds it, 1 when it builds it or refuses otherwise, 2 when hosted does not build it.
refused_with() {
  local tool="$1" fixture="$2" words="$3" out="$WORK/$2.rw$EXE" rc=0 target=()
  [ "$CAN_RUN_ELF" -eq 1 ] && target=(--target "$OWN_TARGET")
  rm -f "$out"
  if [ ! -x "$WORK/$fixture.rw.hosted$EXE" ] &&
     ! gate_run "$IYI" build -o "$WORK_NATIVE/$fixture.rw.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$fixture.rw.hosted.log" 2>&1; then
    echo "  INVALID: the hosted compiler does not build $fixture" >&2
    return 2
  fi
  gate_run "$tool" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$(native_path "$out")" --pipeline typed --prelude \
    ${target[@]+"${target[@]}"} > "$WORK/$fixture.rw.log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ] && [ ! -f "$out" ] && ! grep -q 'BUG:' "$WORK/$fixture.rw.log" && grep -Fq -- "$words" "$WORK/$fixture.rw.log"; then
    return 0
  fi
  echo "  $fixture: not refused with: $words" >&2
  head -4 "$WORK/$fixture.rw.log" >&2
  return 1
}
# refused_mutation FIXTURE WORDS: refused_with for a tool built from the mutated tree.
refused_mutation() {
  build_tool "$TOOL_SRC" "$WORK/refused_tool" || return 2
  refused_with "$WORK/refused_tool$EXE" "$1" "$2"
}
# refusal_words_mutation FIXTURE WORDS: 1 when a tool built from the mutated tree no longer refuses FIXTURE with WORDS (it
# builds it or says something else), 0 when it still does, 2 when the tool does not build.
refusal_words_mutation() {
  local target=()
  [ "$CAN_RUN_ELF" -eq 1 ] && target=(--target "$OWN_TARGET")
  build_tool "$TOOL_SRC" "$WORK/words_tool" || return 2
  gate_run "$WORK/words_tool$EXE" "$REPO_NATIVE/bench/fixtures/$1.iyi" -o "$WORK_NATIVE/$1.words$EXE" --pipeline typed --prelude \
    ${target[@]+"${target[@]}"} > "$WORK/$1.words.log" 2>&1
  grep -Fq -- "$2" "$WORK/$1.words.log" && return 0
  return 1
}
# closure_run_env_mutation_check FIXTURE: as closure_run_mutation_check for a mutant that refuses the fixture's `env`
# call by name (`cannot determine the package of this compile-time macro`), which is what shows the fix is read.
closure_run_env_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/closure_run_tool" || return 2
  local rc=0
  closure_run_check "$WORK/closure_run_tool$EXE" "$1" 2> "$WORK/$1.runcheck.mutant.err" || rc=$?
  if [ "$rc" -eq 2 ] && grep -q 'cannot determine the package of this compile-time macro' "$WORK/$1.runcheck.log"; then
    echo "  $1: the mutant's typed pipeline refuses it: $(grep -m1 'cannot determine the package' "$WORK/$1.runcheck.log")"
    return 1
  fi
  cat "$WORK/$1.runcheck.mutant.err" >&2
  return "$rc"
}
# closure_panic_check TOOL [STEM]: 0 when TOOL builds bench/fixtures/STEM.iyi (default pipeline_closure_defer_panic) for a
# target this host runs and it exits as hosted's build does, with the same stdout (a panic's report names the executable
# and its addresses, so stderr is not compared), 1 when it exits otherwise, 2 when either compiler fails.
closure_panic_check() {
  local stem=${2:-pipeline_closure_defer_panic} out="$WORK/closure_panic$EXE" rc=0 target=() tkind tstat
  [ "$CAN_RUN_ELF" -eq 1 ] && target=(--target "$OWN_TARGET")
  rm -f "$out"
  "$1" "$REPO_NATIVE/bench/fixtures/$stem.iyi" -o "$(native_path "$out")" --pipeline typed --prelude \
    ${target[@]+"${target[@]}"} > "$WORK/closure_panic.log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ] || [ ! -f "$out" ]; then
    echo "  INVALID: the typed pipeline did not build $stem (exit $rc)" >&2
    cat "$WORK/closure_panic.log" >&2
    return 2
  fi
  rm -f "$WORK/closure_panic.hosted$EXE"
  if ! gate_run "$IYI" build -o "$WORK_NATIVE/closure_panic.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$stem.iyi" \
       > "$WORK/closure_panic.hosted.log" 2>&1; then
    echo "  INVALID: the hosted compiler does not build $stem" >&2
    cat "$WORK/closure_panic.hosted.log" >&2
    return 2
  fi
  run_fixture "$out" closure_panic.typed || return 2
  tkind="$RUN_KIND"; tstat="$RUN_STATUS"
  run_fixture "$WORK/closure_panic.hosted$EXE" closure_panic.hosted || return 2
  CLOSURE_PANIC="typed $tkind $tstat, hosted $RUN_KIND $RUN_STATUS"
  [ "$RUN_KIND" = exit ] && [ "$RUN_STATUS" = 7 ] || { echo "  INVALID: hosted's $stem: $CLOSURE_PANIC" >&2; return 2; }
  [ "$tkind" = exit ] && [ "$tstat" = 7 ] && cmp -s "$WORK/closure_panic.typed.out" "$WORK/closure_panic.hosted.out" && return 0
  echo "  $stem: $CLOSURE_PANIC"
  return 1
}
# closure_panic_mutation_check STEM: as closure_panic_check with a tool built from the mutated tree; a mutant whose typed
# pipeline refuses STEM as not ported diverges too.
closure_panic_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/closure_panic_tool" || return 2
  local rc=0
  closure_panic_check "$WORK/closure_panic_tool$EXE" "$1" 2> "$WORK/$1.panic.mutant.err" || rc=$?
  if [ "$rc" -eq 2 ] && grep -q '^  INVALID: the typed pipeline did not build' "$WORK/$1.panic.mutant.err" &&
     grep -q 'not ported' "$WORK/closure_panic.log"; then
    echo "  $1: the mutant's typed pipeline refuses it: $(grep -m1 'not ported' "$WORK/closure_panic.log")"
    return 1
  fi
  cat "$WORK/$1.panic.mutant.err" >&2
  return "$rc"
}
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_closure_widen; then
    echo "  pipeline_closure_widen runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_closure_widen.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_closure_widen does not run as hosted's"
    status=1
  fi
  if closure_run_check "$WORK/tool$EXE" pipeline_closure_declared; then
    echo "  pipeline_closure_declared runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_closure_declared.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_closure_declared does not run as hosted's"
    status=1
  fi
  # A read hosted leaves unbound: a proc closes over `x`, `[x].class` is read, and a block (not a closure) then assigns it
  # again, so hosted marks the variable mutably closured without binding that read, and prints Int32 for it, not the
  # union its slot holds. The walk tells the reads hosted binds from the ones it leaves unbound; the program was refused by
  # name while the port typed every read narrower than the union as odd.
  if closure_run_check "$WORK/tool$EXE" pipeline_closure_widen_unbound; then
    echo "  pipeline_closure_widen_unbound runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_closure_widen_unbound.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_closure_widen_unbound does not run as hosted's"
    status=1
  fi
  prove_mutation "a block's write marks a closured variable as a closure's write does" \
    "$REPO/src/compiler/semantic/closures.iyi" \
    '      if mine.node.node_id != theirs.node.node_id' '      if true' -- \
    closure_run_mutation_check pipeline_closure_widen_unbound || status=1
  prove_mutation "a read the walk knows hosted leaves unbound is typed by the flow, not refused" \
    "$REPO/src/compiler/semantic/closures.iyi" \
    '            if !decided || binding.bound_odd_read?(whole)' '            if true' -- \
    block_entry_run_mutation_check pipeline_closure_widen_unbound || status=1
  # A closured variable's reads are recorded with their types (capture): the hints a later typing takes come from them.
  prove_mutation "a closured variable's reads are not recorded" "$REPO/src/compiler/semantic/closures.iyi" \
    '      if binding = capture(node.name, false, own ? nil : read_type)' '      if binding = capture(node.name, false)' -- \
    closure_run_mutation_check pipeline_closure_reassigned || status=1
  # A yielded block that reads a variable it widens later, and one that assigns it from a variable it widens later: hosted
  # binds the block's entry variable to its exit variable (main_visitor.cr visit(Block)), so the port types the block
  # again with the joined type at its start and the program, which the port refused by name before, runs as hosted's.
  for fixture in pipeline_closure_block_stale pipeline_closure_yield_widen; do
    if closure_run_check "$WORK/tool$EXE" "$fixture"; then
      echo "  $fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$fixture.runcheck.typed.out")"
    else
      echo "  FAIL: $fixture does not run as hosted's"
      status=1
    fi
    prove_mutation "a block that leaves a captured variable with another type is typed again with it at its start ($fixture)" \
      "$REPO/src/compiler/semantic/main_visitor.iyi" \
      "          revisit = true unless entry_holds?(entry, after)" "          revisit = false" -- \
      block_entry_run_mutation_check "$fixture" || status=1
  done
  prove_mutation "a declared local is no binding of its frame, so a proc's write to it makes a local of the proc's own" \
    "$REPO/src/compiler/semantic/closures.iyi" \
    $'    return true unless var_node.is_a?(Var)\n    variable = var_node.as(Var)' \
    $'    return true unless var_node.is_a?(Var) && false\n    variable = var_node.as(Var)' -- \
    closure_run_mutation_check pipeline_closure_widen || status=1
  for fixture in pipeline_closure_reassigned pipeline_closure_fold pipeline_closure_capture_indirect pipeline_closure_capture_parser pipeline_closure_capture_nested pipeline_closure_capture_sibling pipeline_closure_block_loop; do
    if closure_run_check "$WORK/tool$EXE" "$fixture"; then
      echo "  $fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$fixture.runcheck.typed.out")"
    else
      echo "  FAIL: $fixture does not run as hosted's"
      status=1
    fi
  done
  # A block is its writer's code: typed while the callee's `defer` handler was live, what it read or wrote by a name the
  # callee's local shares joined the callee's handler variables (std_http_parallel's `group` against the program's
  # `early`), and the cleanup's read was typed with the block's types, refused by name.
  if closure_run_check "$WORK/tool$EXE" pipeline_yield_handler_scope; then
    echo "  pipeline_yield_handler_scope runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_yield_handler_scope.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_yield_handler_scope does not run as hosted's"
    status=1
  fi
  prove_mutation "a block typed at a yield stands in the callee's handler" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'    @handler_vars = [] of LocalTable\n    @handler_writes = [] of Set(String)\n    @handler_inside_ensure = false\n    @handler_inside_defer = false\n' '' -- \
    closure_run_refusal_check pipeline_yield_handler_scope || status=1
  prove_mutation "a captured block checks its entry types when reused" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    return false if made.names.any? { |name| made.entry[name]? != @vars[name]? }' '    nil' -- \
    closure_run_mutation_check pipeline_closure_capture_indirect || status=1
  # Two more broken copies of #415 (T20Batch): a captured block that is never typed again when what it captured widened, and one
  # typed again that keeps the function literal of its first typing. Both print `Array(Nil)` where hosted prints
  # `Array(String | Nil)` on the same fixture.
  prove_mutation "a captured block is never refreshed when a variable it captured widened" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'    return unless typed_in_passes? || @speculation.const_typing > 0\n    if b = block' \
    $'    return\n    if b = block' -- \
    closure_run_mutation_check pipeline_closure_capture_indirect || status=1
  prove_mutation "a captured block typed again keeps its first function literal" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'          made.generation = made.generation + 1\n          b.fun_literal = nil' \
    $'          made.generation = made.generation + 1' -- \
    closure_run_mutation_check pipeline_closure_capture_indirect || status=1
  # The union starts from the flow type of its reads: a parameter's type (it has no assignment) and a Nil where a read
  # found the variable unassigned on a path (hosted nil_if_read). Without them pipeline_closure_reassigned builds and prints
  # other types than hosted's.
  prove_mutation "a closured read's flow type does not join the union" \
    "$REPO/src/compiler/semantic/closured_hints.iyi" '    if seen = flow' '    if seen = nil.as(Type?)' -- \
    from_source closure_run_mutation_check pipeline_closure_reassigned || status=1
else
  host_limited "selfhost_pipeline: the run checks of pipeline_closure_widen, pipeline_closure_widen_unbound, pipeline_closure_declared, pipeline_closure_reassigned and pipeline_closure_fold need a host that runs the programs they build"
fi

# A closured variable a macro writes, a `%x` or a name of its own text: its reads were keyed by no place, so the program
# was refused by name where hosted builds it (203 of 831 programs of a closure generator). ClosuredHints keys them by the
# expansion and the place in its text, a `%x` by which of the text's temporaries it is, and names its group by the first
# expansion that writes it, for the number in `__temp_N` is the run's and the instance's. pipeline_closure_macro_broken
# asks a read what only one of its types answers, which both refuse.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_closure_macro; then
    echo "  pipeline_closure_macro runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_closure_macro.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_closure_macro does not run as hosted's"
    status=1
  fi
else
  host_limited "selfhost_pipeline: pipeline_closure_macro's run check needs a host that runs the programs it builds"
fi
MACRO_UNION="undefined method '&+' for String"
if gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_closure_macro_broken.hosted$EXE" \
     "$REPO_NATIVE/bench/fixtures/pipeline_closure_macro_broken.iyi" > "$WORK/pipeline_closure_macro_broken.hosted" 2>&1 ||
   ! grep -Fq -- "$MACRO_UNION" "$WORK/pipeline_closure_macro_broken.hosted"; then
  echo "  FAIL: hosted did not refuse pipeline_closure_macro_broken with '$MACRO_UNION'"
  status=1
elif port_refuses_fixture "$WORK/tool$EXE" pipeline_closure_macro_broken "$MACRO_UNION"; then
  echo "  pipeline_closure_macro_broken refused by hosted and native: $MACRO_UNION"
else
  echo "  FAIL: the port did not refuse pipeline_closure_macro_broken with '$MACRO_UNION'"
  status=1
fi
prove_mutation "a place a macro wrote has no key" "$REPO/src/compiler/semantic/closured_hints.iyi" \
  '      return macro_key(where, name) if where.macro_expansion' '      return nil if where.macro_expansion' -- \
  builds_mutation_check pipeline_closure_macro "in a closure a macro wrote" || status=1
prove_mutation "a hinted %x is asked for by its __temp_N alone" \
  "$REPO/src/compiler/semantic/closured_hints.iyi" \
  '    @temporaries = true if noted.starts_with?("%")' '' -- \
  builds_mutation_check pipeline_closure_macro "$CLOSURE_ANY" || status=1
prove_mutation "a macro's %x is told by the number of the run that expands it" \
  "$REPO/src/compiler/semantic/closured_hints.iyi" \
  '    return name unless name.starts_with?("__temp_")' '    return name' -- \
  builds_mutation_check pipeline_closure_macro "$CLOSURE_ANY" || status=1

# An exhaustive `case` over an enum in a closure typed again (a proc literal in a `while` beside a block given to a
# method): the arm replaced by a `raise` was remembered by the visitor that replaced it alone, and the next one to type
# the same expansion found no `Unreachable` and faulted ("expected to find Unreachable node") on a program hosted builds.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_case_retyped panic; then
    echo "  pipeline_case_retyped runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_case_retyped.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_case_retyped does not run as hosted's"
    status=1
  fi
else
  host_limited "selfhost_pipeline: pipeline_case_retyped's run check needs a host that runs the programs it builds"
fi
RETYPED_CASE="case is not exhaustive for enum E"
if gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_case_retyped_broken.hosted$EXE" \
     "$REPO_NATIVE/bench/fixtures/pipeline_case_retyped_broken.iyi" > "$WORK/pipeline_case_retyped_broken.hosted" 2>&1 ||
   ! grep -Fq -- "$RETYPED_CASE" "$WORK/pipeline_case_retyped_broken.hosted"; then
  echo "  FAIL: hosted did not refuse pipeline_case_retyped_broken with '$RETYPED_CASE'"
  status=1
elif port_refuses_fixture "$WORK/tool$EXE" pipeline_case_retyped_broken "$RETYPED_CASE"; then
  echo "  pipeline_case_retyped_broken refused by hosted and native: $RETYPED_CASE"
else
  echo "  FAIL: the port did not refuse pipeline_case_retyped_broken with '$RETYPED_CASE'"
  status=1
fi
prove_mutation "each visitor remembers for itself which Unreachable arms it replaced" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @unreachable_raised = outer ? outer.unreachable_raised : NodeMap(Bool).new' \
  '    @unreachable_raised = NodeMap(Bool).new' -- \
  builds_mutation_check pipeline_case_retyped "expected to find Unreachable node" || status=1

# TypeNode#<, <=, >, >= and nilable? on a def's free variable, a generic owner's parameter, a path and `@type`
# (pipeline_macro_typenode; hosted macros/methods.cr:2407, 2536-2556): each node's type is keyed (MacroTypeKeys) and
# the operators ask it. The port refused each by name; the run check compares the program's output with hosted's.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_macro_typenode; then
    echo "  pipeline_macro_typenode runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_macro_typenode.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_macro_typenode does not run as hosted's"
    status=1
  fi
  prove_mutation "TypeNode#> and #>= ask whether the receiver implements the argument" "$REPO/src/compiler/macros/methods.iyi" \
    '          answer = type_implements?(other, tn)' '          answer = type_implements?(tn, other)' -- \
    closure_run_mutation_check pipeline_macro_typenode || status=1
  prove_mutation "TypeNode#nilable? asks whether the type implements Nil" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    facts.nilable = DeriveType.plain(nil_type, false).macro_implements?(mine)' \
    '    facts.nilable = mine.macro_implements?(DeriveType.plain(nil_type, false))' -- \
    closure_run_mutation_check pipeline_macro_typenode || status=1
  prove_mutation "TypeNode#< and #> hold between a type and itself" "$REPO/src/compiler/macros/methods.iyi" \
    '        if (method == "<" || method == ">") && tn.same_type?(other)' \
    '        if (method == "<" || method == ">") && false' -- \
    closure_run_mutation_check pipeline_macro_typenode || status=1
  prove_mutation "a generic instance does not implement what its generic implements" "$REPO/src/compiler/types/types.iyi" \
    '    generic = @generic_type.macro_implements?(other)' '    generic = false' -- \
    closure_run_mutation_check pipeline_macro_typenode || status=1
  prove_mutation "a proc whose result is Nil takes only a Nil result" "$REPO/src/compiler/types/types.iyi" \
    $'macro_same?(their.arg_types[i])\n      i = i + 1\n    end\n    @return_type.is_a?(NoReturnType) || their.return_type.is_a?(VoidType) || their.return_type.is_a?(NilType)' \
    $'macro_same?(their.arg_types[i])\n      i = i + 1\n    end\n    @return_type.is_a?(NoReturnType) || their.return_type.is_a?(VoidType)' -- \
    closure_run_mutation_check pipeline_macro_typenode || status=1
  prove_mutation "a virtual type is the same type as its base" "$REPO/src/compiler/types/types.iyi" \
    '    other.is_a?(VirtualType) && @base_type.macro_same?(other.as(VirtualType).base_type)' \
    '    @base_type.macro_same?(other.is_a?(VirtualType) ? other.as(VirtualType).base_type : other)' -- \
    closure_run_mutation_check pipeline_macro_typenode || status=1
  prove_mutation "a generic instance's parent is Struct, not its generic's parents" "$REPO/src/compiler/types/types.iyi" \
    $'  def macro_parents : Array(Type)\n    parents\n  end' \
    $'  def macro_parents : Array(Type)\n    [@program.struct_type] of Type\n  end' -- \
    closure_run_mutation_check pipeline_macro_typenode || status=1
else
  host_limited "selfhost_pipeline: pipeline_macro_typenode's run check needs a host that runs the programs it builds"
fi

# TypeNode#union_types and ArrayLiteral#select / #reject (pipeline_macro_union_types; hosted macros/methods.cr:2409-2410,
# 2739-2747, 3577-3584, 3893-3905), and a typeof's own locals (hosted main_visitor.cr:3190-3216): a union's members are
# nodes of their own types, a type that is no union lists itself, a derive's union lists Nil first with a nilable
# reference type, and the same local declared in two typeofs is no redeclaration. std_json's `read_union` reads
# `T.union_types` (corpus 2072).
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_macro_union_types; then
    echo "  pipeline_macro_union_types runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_macro_union_types.runcheck.typed.out" | cut -c1-160)"
  else
    echo "  FAIL: pipeline_macro_union_types does not run as hosted's"
    status=1
  fi
  prove_mutation "TypeNode#union_types of a type that is no union lists nothing" "$REPO/src/compiler/macros/methods.iyi" \
    '            return ArrayLiteral.new([tn] of ASTNode)' '            return ArrayLiteral.new([] of ASTNode)' -- \
    closure_run_mutation_check pipeline_macro_union_types || status=1
  prove_mutation "a union's member nodes carry no type of their own" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
    'shape.facts.as(MacroTypeFacts), shape.member_facts)' 'MacroTypeFacts.new, shape.member_facts)' -- \
    builds_mutation_check pipeline_macro_union_types "macro method 'TypeNode#<' is not ported" || status=1
  prove_mutation "a tuple member of a union is not a tuple node" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
    'shape.kind == "tuple" || shape.kind == "named_tuple", shape.facts' 'false, shape.facts' -- \
    builds_mutation_check pipeline_macro_union_types "undefined method 'size' for TypeNode of type Tuple(Int32)" || status=1
  prove_mutation "a type bound to a macro variable prints its virtual type with the +" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
    'MacroFreeBinding.new(name, type.devirtualize.spelled, "type", [] of String, splat)' \
    'MacroFreeBinding.new(name, type.spelled, "type", [] of String, splat)' -- \
    closure_run_mutation_check pipeline_macro_union_types || status=1
  prove_mutation "a derive's union lists Nil last whatever the other member is" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    return members unless derive_nil_first?(other)' '    return members' -- \
    closure_run_mutation_check pipeline_macro_union_types || status=1
  prove_mutation "a derive's union lists the members it was written with" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      derive_union_order(members).each do |member|' '      members.each do |member|' -- \
    closure_run_mutation_check pipeline_macro_union_types || status=1
  prove_mutation "a typeof keeps the locals it declared" "$REPO/src/compiler/semantic/type_nodes.iyi" \
    '  visitor.typeof_end' '  visitor.typeof_begin' -- \
    builds_mutation_check pipeline_macro_union_types "variable 'member' already declared with type NoReturn" || status=1
  prove_mutation "ArrayLiteral#reject keeps what the block answers true for" "$REPO/src/compiler/macros/interpreter.iyi" \
    '        results << element if MacroMethods.truthy?(value) == (method == "select")' \
    '        results << element if MacroMethods.truthy?(value)' -- \
    closure_run_mutation_check pipeline_macro_union_types || status=1
else
  host_limited "selfhost_pipeline: pipeline_macro_union_types's run check needs a host that runs the programs it builds"
fi

# A union type written in a spawned block (pipeline_spawn_union_type): the witness walk meets the Union node of
# `{} of Int32 | String => Bool` and walks the types it joins, as hosted's walks do (std_json_exercise, corpus 2072).
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_spawn_union_type; then
    echo "  pipeline_spawn_union_type runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_spawn_union_type.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_spawn_union_type does not run as hosted's"
    status=1
  fi
  prove_mutation "the spawn witness walk does not know a union type written in the block" "$REPO/src/compiler/semantic/spawn_placement.iyi" \
    '    elsif node.is_a?(Union)' '    elsif node.is_a?(Union) && false' -- \
    closure_run_mutation_check pipeline_spawn_union_type || status=1
else
  host_limited "selfhost_pipeline: pipeline_spawn_union_type's run check needs a host that runs the programs it builds"
fi

# The order of `union_types` for a nilable hierarchy type (pipeline_macro_union_derive_order, a derive's field types;
# pipeline_macro_union_nil_order_abstract and _subclass, `A?` passed as a type; _pipe, `A | Nil` passed as a type; _array, the
# element type of an array written `of Union(Nil, A)`). Hosted lists Nil last for a generic class instance whose generic is
# abstract or has a subclass declared before the derive, and for a class that is abstract or has subclasses when it is a derive's
# field type. The same classes written as a type argument list `X?` and `Union(X, Nil)` as [Nil, X] (the plain class), and `X | Nil`,
# a variable's type, an array's element type and an instance variable's as [X, Nil] (the virtual type). The port holds the plain
# class for most of them: it answers the order where the call wrote `X?` or `Union(X, Nil)` as the type argument, and where its
# member is virtual (`X | Nil`), and refuses the macro method by name where it cannot tell (T19Macro2).
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_macro_union_derive_order; then
    echo "  pipeline_macro_union_derive_order runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_macro_union_derive_order.runcheck.typed.out" | cut -c1-160)"
  else
    echo "  FAIL: pipeline_macro_union_derive_order does not run as hosted's"
    status=1
  fi
  prove_mutation "a derive's union of an abstract generic class instance lists Nil first" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      return false if generic.abstract?' '      return false if generic.abstract? && false' -- \
    closure_run_mutation_check pipeline_macro_union_derive_order || status=1
  prove_mutation "a derive's union of a generic class instance with a subclass lists Nil first" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      return false if generic.is_a?(ClassType) && !generic.as(ClassType).subclasses.empty?' \
    '      return false if false && generic.is_a?(ClassType) && !generic.as(ClassType).subclasses.empty?' -- \
    closure_run_mutation_check pipeline_macro_union_derive_order || status=1
  for order_fixture in pipeline_macro_union_nil_order_abstract pipeline_macro_union_nil_order_subclass pipeline_macro_union_nil_order_pipe \
    pipeline_macro_union_nil_order_array pipeline_macro_union_nil_order_ivar; do
    if closure_run_check "$WORK/tool$EXE" "$order_fixture"; then
      echo "  $order_fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$order_fixture.runcheck.typed.out" | cut -c1-160)"
    else
      echo "  FAIL: $order_fixture does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a union written as a type argument list lists Nil first" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
    '    return [nil_member, other] of Type if written' '    return [other, nil_member] of Type if written' -- \
    closure_run_mutation_check pipeline_macro_union_nil_order_abstract || status=1
  prove_mutation "a union of a virtual hierarchy type lists Nil last now" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
    '    return [other, nil_member] of Type if other.virtual?' '    return [nil_member, other] of Type if other.virtual?' -- \
    closure_run_mutation_check pipeline_macro_union_nil_order_pipe || status=1
  # A container's union is virtual (TypeQueries.virtual_type), so its order is known; with that rule switched off it is not.
  unknown_order_check() {
    mutation_with_line "$REPO/src/compiler/types/types.iyi" \
      '      if members.any? { |member| virtual_type(member) != member }' '      if false' \
      after_typing_mutation_check pipeline_macro_union_nil_order_array "macro method 'TypeNode#union_types' is not ported"
  }
  prove_mutation "a hierarchy union of unknown order is answered as such" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
    $'    return [nil_member, other] of Type if written\n    nil' $'    return [nil_member, other] of Type if written\n    [nil_member, other] of Type' -- \
    unknown_order_check || status=1
else
  host_limited "selfhost_pipeline: pipeline_macro_union_derive_order's run check needs a host that runs the programs it builds"
fi

# TypeNode#union?, TypeNode#annotation (a class, an enum, a lib), Def#annotation and MetaMacroVar#annotation
# (pipeline_macro_annotations; hosted macros/methods.cr:2399, 2453, 2023, 1593): each answers from the type, def or
# instance variable the annotations were written on. The port refused each by name (std_json, std_annotations).
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_macro_annotations; then
    echo "  pipeline_macro_annotations runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_macro_annotations.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_macro_annotations does not run as hosted's"
    status=1
  fi
  prove_mutation "TypeNode#union? is answered false" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    facts.is_union = mine.macro_union?' '    facts.is_union = false' -- \
    closure_run_refusal_check pipeline_macro_annotations || status=1
  prove_mutation "TypeNode#annotation finds no annotation" "$REPO/src/compiler/macros/methods.iyi" \
    '              return seen_annotation || NilLiteral.new' '              return NilLiteral.new' -- \
    closure_run_refusal_check pipeline_macro_annotations || status=1
  prove_mutation "a def keeps none of its annotations" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      node.annotations = resolve_annotation_keys(@pending_annotations)' \
    '      node.annotations = nil' -- \
    closure_run_refusal_check pipeline_macro_annotations || status=1
  prove_mutation "an instance variable keeps none of its annotations" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      @program.record_ivar_annotations(@current_type, ivar_name, resolve_annotation_keys(annotations), true)' \
    '      nil' -- \
    closure_run_refusal_check pipeline_macro_annotations || status=1
  prove_mutation "a lib keeps none of its annotations" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        lib_type.add_annotation(kind, ann)' '        nil' -- \
    closure_run_refusal_check pipeline_macro_annotations || status=1
  prove_mutation "an annotation imported through an alias is no annotation type" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        found = remove_alias(found)' '        nil' -- \
    closure_run_refusal_check pipeline_macro_annotations || status=1
  prove_mutation "a variable's default value is read from its own class only" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
    'found = entry.value if found.nil? && entry.name == name && entry.owner.object_id == link.object_id' \
    'found = entry.value if found.nil? && entry.name == name && entry.owner.object_id == owner.object_id' -- \
    closure_run_mutation_check pipeline_macro_annotations || status=1
  prove_mutation "a variable's last initializer is its default value" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
    'found = entry.value if found.nil? && entry.name == name && entry.owner.object_id == link.object_id' \
    'found = entry.value if entry.name == name && entry.owner.object_id == link.object_id' -- \
    closure_run_mutation_check pipeline_macro_annotations || status=1
  LATE_SITES=1
  prove_mutation "a struct's generated initialize is listed at a top-level site" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        next if top_site && (@program.generated_initialize?(method) || @program.typing_new?(method))' '        nil' -- \
    closure_run_mutation_check pipeline_macro_annotations || status=1
  LATE_SITES=0
  prove_mutation "an inherited variable takes the annotations of the most derived class that writes it" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
    '    class_chain(owner).reverse_each do |step|' '    class_chain(owner).each do |step|' -- \
    closure_run_mutation_check pipeline_macro_annotations || status=1
  prove_mutation "a module keeps none of its annotations" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        type.add_annotation(kind, written)' '        nil' -- \
    closure_run_refusal_check pipeline_macro_annotations || status=1
  prove_mutation "a generic instance does not delegate its annotations" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'    if generic = mine.generic_base\n      mine = generic' $'    if generic = mine.generic_base\n      nil' -- \
    closure_run_refusal_check pipeline_macro_annotations || status=1
  prove_mutation "an assigned variable keeps none of its annotations" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      @program.record_ivar_annotations(@current_type, node.target.as(InstanceVar).name, resolve_annotation_keys(@pending_annotations), false)' '      nil' -- \
    closure_run_refusal_check pipeline_macro_annotations || status=1
  prove_mutation "an empty named tuple prints as braces" "$REPO/src/compiler/syntax/ast.iyi" \
    '      sb << "::NamedTuple.new"' '      sb << "{}"' -- \
    closure_run_mutation_check pipeline_macro_annotations || status=1
  prove_mutation "an annotation the program declares makes no type" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      scope.add_type(name, kind)' '      nil' -- \
    closure_run_refusal_check pipeline_macro_annotations || status=1
  prove_mutation "an instance variable has no default value" "$REPO/src/compiler/macros/methods.iyi" \
    '      return BoolLiteral.new(!initial.nil?) if method == "has_default_value?"' \
    '      return BoolLiteral.new(false) if method == "has_default_value?"' -- \
    closure_run_refusal_check pipeline_macro_annotations || status=1
else
  host_limited "selfhost_pipeline: pipeline_macro_annotations's run check needs a host that runs the programs it builds"
fi

# A `skip_file` in a macro call's expansion ends the body that holds the call (pipeline_macro_call_skip; hosted
# top_level_visitor.cr visit(Expressions) deletes the call and every statement after it): a class body loses what follows
# the call, the file loses what follows the last one. The port refused every such call by name.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_macro_call_skip; then
    echo "  pipeline_macro_call_skip runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_macro_call_skip.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_macro_call_skip does not run as hosted's"
    status=1
  fi
  prove_mutation "a skip_file keeps the statements after its call" "$REPO/src/compiler/semantic/top_level.iyi" \
    '          node.expressions = node.expressions[0, i]' '          nil' -- \
    closure_run_refusal_check pipeline_macro_call_skip || status=1
else
  host_limited "selfhost_pipeline: pipeline_macro_call_skip's run check needs a host that runs the programs it builds"
fi

# A def on the site's line: to its right it is after the site (refused by name), to its left before it (hosted prints
# 1, as the port does). The one-line forms are not what the formatter writes, so the files are .fixture files that are
# copied to fixtures here and removed after.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for sl in pipeline_macro_methods_sameline pipeline_macro_sameline_before; do
    cp "$REPO/bench/fixtures/$sl.fixture" "$REPO/bench/fixtures/$sl.iyi"
  done
  if closure_run_check "$WORK/tool$EXE" pipeline_macro_methods_sameline; then
    echo "  pipeline_macro_methods_sameline runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_macro_methods_sameline.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_macro_methods_sameline does not run as hosted's"
    status=1
  fi
  if closure_run_check "$WORK/tool$EXE" pipeline_macro_sameline_before; then
    echo "  pipeline_macro_sameline_before runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_macro_sameline_before.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_macro_sameline_before does not run as hosted's"
    status=1
  fi
  LATE_SITES=1
  prove_mutation "a def to the right of the site on its line is before it" "$REPO/src/compiler/macros/methods.iyi" \
    '      return at.column_number > site.column_number' '      return false' -- \
    closure_run_mutation_check pipeline_macro_methods_sameline || status=1
  prove_mutation "a def to the left of the site on its line is after it" "$REPO/src/compiler/macros/methods.iyi" \
    '      return at.column_number > site.column_number' '      return true' -- \
    closure_run_mutation_check pipeline_macro_sameline_before || status=1
  LATE_SITES=0
  for sl in pipeline_macro_methods_sameline pipeline_macro_sameline_before; do
    rm -f "$REPO/bench/fixtures/$sl.iyi"
  done
else
  host_limited "selfhost_pipeline: the same-line site checks need a host that runs the programs they build"
fi

# A node read from the program prints as written (pipeline_macro_interp_text; hosted macros/methods.cr stringify): an
# annotation, a def and a variable's default value holding `"a#{1}"` give that text, and a string a macro hands back has
# the `#` of `#{`, `#$` and `#@` escaped, so the program that reads the expansion does not interpolate (the port gave a1).
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_macro_interp_text; then
    echo "  pipeline_macro_interp_text runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_macro_interp_text.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_macro_interp_text does not run as hosted's"
    status=1
  fi
  prove_mutation "a macro string's interpolation opener is written bare" "$REPO/src/compiler/syntax/ast.iyi" \
    '    if byte >= 0x20_u8 && byte < 0x7F_u8 && byte != 34_u8 && byte != 92_u8 && !(byte == 35_u8 && index + 1 < size && value.byte_at(index + 1) == 123_u8)' \
    '    if byte >= 0x20_u8 && byte < 0x7F_u8 && byte != 34_u8 && byte != 92_u8' -- \
    closure_run_mutation_check pipeline_macro_interp_text || status=1
else
  host_limited "selfhost_pipeline: pipeline_macro_interp_text's run check needs a host that runs the programs it builds"
fi

# A `{{ }}` written inside a top-level expression is expanded where the declarations pass reads it, in source order, so a `<<` on a
# constant's array that a later site makes is not seen by it (T19Macro2; hosted top_level_visitor.cr): pipeline_macro_push_const
# (a call's argument) and pipeline_macro_push_positions (each place a top-level expression holds one). The port expanded it where the
# body typer reached it, after the later top-level sites, and refused a `<<` on a constant's array by name.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for push_fixture in pipeline_macro_push_const pipeline_macro_push_positions; do
    if closure_run_check "$WORK/tool$EXE" "$push_fixture"; then
      echo "  $push_fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$push_fixture.runcheck.typed.out" | cut -c1-160)"
    else
      echo "  FAIL: $push_fixture does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a site inside a top-level expression is expanded again where it is typed anywhere" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    @program.nested_site_expansions[node.object_id] = pieces.empty? ? Nop.new : (pieces.size == 1 ? pieces[0] : Expressions.new(pieces))' \
    '    nil' -- \
    closure_run_mutation_check pipeline_macro_push_const || status=1
else
  host_limited "selfhost_pipeline: the macro push run checks need a host that runs the programs they build"
fi

# `@type` at the top level is the program, `main` as a name (T19Macro2; hosted interpreter.cr:736-738, Type#to_s):
# pipeline_macro_type_program reads it in a top-level call, def and macro and in a `with ... yield` block.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_macro_type_program; then
    echo "  pipeline_macro_type_program runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_macro_type_program.runcheck.typed.out" | cut -c1-160)"
  else
    echo "  FAIL: pipeline_macro_type_program does not run as hosted's"
    status=1
  fi
  prove_mutation "the program's name is its printed form then" "$REPO/src/compiler/macros/methods.iyi" \
    '        name = "main" if name == "<Program>"' '        nil' -- \
    closure_run_mutation_check pipeline_macro_type_program || status=1
  prove_mutation "the program's id is its printed form too" "$REPO/src/compiler/macros/strings.iyi" \
    '    elsif node.is_a?(TypeNode) && node.as(TypeNode).name == "<Program>"' '    elsif false' -- \
    closure_run_mutation_check pipeline_macro_type_program || status=1
else
  host_limited "selfhost_pipeline: pipeline_macro_type_program's run check needs a host that runs the programs it builds"
fi

# An operand that never returns ends the construct that holds it (T19Macro2; hosted cleanup_transformer.cr transform(If),
# transform(While), transform(Call), transform(TupleLiteral)): pipeline_noreturn_operands. The port lowered the rest of the
# construct after the `unreachable`, and the IR verifier refused the module.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_noreturn_operands panic; then
    echo "  pipeline_noreturn_operands runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_noreturn_operands.runcheck.typed.out" | cut -c1-160)"
  else
    echo "  FAIL: pipeline_noreturn_operands does not run as hosted's"
    status=1
  fi
  prove_mutation "a condition that ended the block is branched on here" "$REPO/src/compiler/lower/lower.iyi" \
    '  return close_dead_blocks(low, [then_block, else_block]) if block_ended?(low)' '  nil' -- \
    closure_run_bug_mutation_check pipeline_noreturn_operands panic || status=1
  # The loop, tuple and interpolation forms of the same rule (T20Batch): each fixture is built and run as hosted's, and the
  # statements that no other path covers are proved one by one.
  for noreturn_fixture in pipeline_noreturn_loops pipeline_noreturn_tuples pipeline_noreturn_calls pipeline_noreturn_interp pipeline_noreturn_cut pipeline_noreturn_literals; do
    if closure_run_check "$WORK/tool$EXE" "$noreturn_fixture" panic; then
      echo "  $noreturn_fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$noreturn_fixture.runcheck.typed.out" | cut -c1-160)"
    else
      echo "  FAIL: $noreturn_fixture does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a loop whose condition ended the block is branched on here" "$REPO/src/compiler/lower/lower.iyi" \
    '  # As in codegen_branch: a condition that never returns is the whole loop (transform(While)).
  if block_ended?(low)' '  # As in codegen_branch: a condition that never returns is the whole loop (transform(While)).
  if false' -- \
    closure_run_verifier_mutation_check pipeline_noreturn_loops panic || status=1
  prove_mutation "a tuple literal goes on after an element that never returns" "$REPO/src/compiler/lower/lower.iyi" \
    '    codegen_node(low, element)
    if tuple_literal_ends?(low, element)' '    codegen_node(low, element)
    if false' -- \
    closure_run_verifier_mutation_check pipeline_noreturn_tuples panic || status=1
  prove_mutation "a named tuple literal goes on after an entry that never returns" "$REPO/src/compiler/lower/lower.iyi" \
    '    codegen_node(low, entry.value)
    if tuple_literal_ends?(low, entry.value)' '    codegen_node(low, entry.value)
    if false' -- \
    closure_run_verifier_mutation_check pipeline_noreturn_tuples panic || status=1
  prove_mutation "a call whose receiver never returns is made" "$REPO/src/compiler/lower/call.iyi" \
    '    return true if low.analysed.type_of?(obj).is_a?(NoReturnType)' '    nil' -- \
    closure_run_bug_mutation_check pipeline_noreturn_calls panic || status=1
  prove_mutation "a call whose named argument never returns is made" "$REPO/src/compiler/lower/call.iyi" \
    '    return true if named.any? { |arg| low.analysed.type_of?(arg.value).is_a?(NoReturnType) }' '    nil' -- \
    closure_run_bug_mutation_check pipeline_noreturn_calls panic || status=1
  prove_mutation "what only the port cannot build is refused in code the cleanup drops" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    if @inert_depth > 0 && message.starts_with?("not ported: ")' '    if false' -- \
    closure_run_refusal_check pipeline_noreturn_cut panic || status=1
  prove_mutation "the \`!\` of a call that is never made gives what holds it no type" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      set_type(node, @program.no_return_type)
      return refuse(node, "not ported: the `!`' '      return refuse(node, "not ported: the `!`' -- \
    closure_run_refusal_check pipeline_noreturn_cut panic || status=1
  prove_mutation "dropped code a type filter emptied is refused with the branch it is in" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    if @inert_depth > 0 && message.starts_with?("not ported: ")' '    if @dead_depth == 0 && @inert_depth > 0 && message.starts_with?("not ported: ")' -- \
    closure_run_refusal_check pipeline_noreturn_cut panic || status=1
else
  host_limited "selfhost_pipeline: pipeline_noreturn_operands' run check needs a host that runs the programs it builds"
fi

# An array or hash literal whose every element is a call with an argument that never returns (T20Batch; hosted
# cleanup_transformer.cr transform(Expressions), transform(Assign)): hosted leaves the literal untyped, so the statement holding
# it panics with "can't execute ...". The port would raise the argument's own panic, so it refuses both literals by name (18
# programs of the NoReturn battery printed the wrong panic). Each mutation drops one refusal: that literal builds. A literal
# another element or its `of` gives a type runs (pipeline_noreturn_literals, above): the last mutation refuses it.
NORETURN_LITERAL_REFUSAL="that is a call with a NoReturn argument"
for literal_fixture in pipeline_noreturn_literal_array pipeline_noreturn_literal_hash pipeline_noreturn_literal_case; do
  if gate_run "$IYI" build -o "$WORK_NATIVE/$literal_fixture.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$literal_fixture.iyi" > "$WORK/$literal_fixture.hosted" 2>&1; then
    if port_refuses_with "$WORK/tool$EXE" "$literal_fixture" "$NORETURN_LITERAL_REFUSAL"; then
      echo "  $literal_fixture built by hosted, refused by the port: $NORETURN_LITERAL_REFUSAL"
    else
      echo "  FAIL: the port did not refuse $literal_fixture with '$NORETURN_LITERAL_REFUSAL'"
      status=1
    fi
  else
    echo "  FAIL: hosted did not build $literal_fixture"
    status=1
  fi
done
prove_mutation "an array literal element that is a call with a NoReturn argument is typed as written" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    refuse_noreturn_entry(node, "an array literal element")' '    nil' -- \
  refuses_with_mutation_check pipeline_noreturn_literal_array "$NORETURN_LITERAL_REFUSAL" || status=1
prove_mutation "an array literal in an arm of a case is expanded with the case" \
  "$REPO/src/compiler/semantic/literal_expander.iyi" \
  $'  def transform(node : ArrayLiteral) : ASTNode\n    return node if visited_apart?(node)' \
  '  def transform(node : ArrayLiteral) : ASTNode' -- \
  refuses_with_mutation_check pipeline_noreturn_literal_case "$NORETURN_LITERAL_REFUSAL" || status=1
prove_mutation "a hash literal entry that is a call with a NoReturn argument is typed as written" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    refuse_noreturn_entry(node, "a hash literal entry")' '    nil' -- \
  refuses_with_mutation_check pipeline_noreturn_literal_hash "$NORETURN_LITERAL_REFUSAL" || status=1
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  prove_mutation "a literal another element gives its type is refused for one call with a NoReturn argument" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    return if made.is_a?(GenericClassInstanceType) && made.as(GenericClassInstanceType).type_args.none? { |arg| arg.is_a?(NoReturnType) }' '    nil' -- \
    closure_run_refusal_check pipeline_noreturn_literals panic || status=1
fi

# An interpolation is String whatever its parts, so an element that is one is no such call (pipeline_noreturn_interp, above).
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  prove_mutation "an interpolation with a part that never returns is a literal's untyped element" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        next if entry.is_a?(Call) && entry.as(Call).name == "interpolation" && (made = entry.as(Call).obj).is_a?(Path) && made.as(Path).global' '        nil' -- \
    closure_run_refusal_check pipeline_noreturn_interp panic || status=1
fi

# A range's `to_a` is the array its `map` walks (T19PrvMacro; hosted macros/methods.cr:1667-1670): pipeline_macro_range_to_a, the
# loop of defs iyi-web's router writes per method and mask. The port refused it by name.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for reads_fixture in pipeline_macro_range_to_a; do
    if closure_run_check "$WORK/tool$EXE" "$reads_fixture"; then
      echo "  $reads_fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$reads_fixture.runcheck.typed.out" | cut -c1-160)"
    else
      echo "  FAIL: $reads_fixture does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a range's to_a is the elements reversed" "$REPO/src/compiler/macros/interpreter.iyi" \
    '    ArrayLiteral.new(found)' \
    '    ArrayLiteral.new(found.reversed)' -- \
    closure_run_mutation_check pipeline_macro_range_to_a || status=1
else
  host_limited "selfhost_pipeline: the range to_a run checks need a host that runs the programs they build"
fi

# `&`, `|` and `^` of two integer literals (T19Apps; hosted macros/methods.cr:773-778): iyi-web's router keeps a route's arguments by
# a bit mask. The port refused each by name. A primitive's `instance_vars` is empty (pipeline_macro_primitive_ivars): the typed routes
# of iyi-web (`path: Int32`) list it.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for reads_fixture in pipeline_macro_int_bitops pipeline_macro_primitive_ivars; do
    if closure_run_check "$WORK/tool$EXE" "$reads_fixture"; then
      echo "  $reads_fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$reads_fixture.runcheck.typed.out" | cut -c1-160)"
    else
      echo "  FAIL: $reads_fixture does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "an integer literal's & is its |" "$REPO/src/compiler/semantic/math_interpreter.iyi" \
    '      wrap(left.bits & right.bits, kind)' \
    '      wrap(left.bits | right.bits, kind)' -- \
    closure_run_mutation_check pipeline_macro_int_bitops || status=1
  prove_mutation "a primitive has no instance variables to list" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
    '    return true if type.is_a?(NonGenericClassType)' \
    '    return type.macro_class? if type.is_a?(NonGenericClassType)' -- \
    closure_run_refusal_check pipeline_macro_primitive_ivars || status=1
  prove_mutation "a tuple, a union, a pointer or a proc has no instance variables to list" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
    '    if owner.is_a?(EnumType) || owner.is_a?(MetaclassType) || owner.is_a?(TupleInstanceType) || owner.is_a?(NamedTupleInstanceType) || owner.is_a?(PointerInstanceType) || owner.is_a?(ProcInstanceType) || owner.is_a?(UnionType)' \
    '    if false' -- \
    closure_run_refusal_check pipeline_macro_primitive_ivars || status=1
else
  host_limited "selfhost_pipeline: the integer bit operation run checks need a host that runs the programs they build"
fi

# An array's and a tuple's `sort` orders the elements by hosted's interpret_compare (T19PrvMacro; macros/methods.cr:3610-3611), and a
# negated number is its negation (NumberLiteral#-): pipeline_macro_array_sort. The port refused `sort` by name and read `-e` as `e`.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for reads_fixture in pipeline_macro_array_sort; do
    if closure_run_check "$WORK/tool$EXE" "$reads_fixture"; then
      echo "  $reads_fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$reads_fixture.runcheck.typed.out" | cut -c1-160)"
    else
      echo "  FAIL: $reads_fixture does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a sort compares nothing" "$REPO/src/compiler/macros/interpreter.iyi" \
    '    return order.as(Int32) unless order.nil?' \
    '    return 0 unless order.nil?' -- \
    closure_run_mutation_check pipeline_macro_array_sort || status=1
  prove_mutation "a negated number keeps its sign" "$REPO/src/compiler/macros/numbers.iyi" \
    '      return literal(MathInterpreter.classify(number.kind, MathInterpreter.negate(MathInterpreter.exact_of(value_of(number)))))' \
    '      return literal(MathInterpreter.classify(number.kind, MathInterpreter.exact_of(value_of(number))))' -- \
    closure_run_mutation_check pipeline_macro_array_sort || status=1
else
  host_limited "selfhost_pipeline: the array sort run checks need a host that runs the programs they build"
fi

# What a macro reads of an interpolation (T19PrvMacro; hosted macros/methods.cr): an annotation's argument, a variable's or an
# argument's default value that holds one is printed as written, not folded (pipeline_macro_interp_ann, _interp_args,
# _interp_default, _interp_arg). The port refused each by name.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for reads_fixture in pipeline_macro_interp_ann pipeline_macro_interp_args pipeline_macro_interp_default pipeline_macro_interp_arg; do
    if closure_run_check "$WORK/tool$EXE" "$reads_fixture"; then
      echo "  $reads_fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$reads_fixture.runcheck.typed.out" | cut -c1-160)"
    else
      echo "  FAIL: $reads_fixture does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "an annotation's argument is read as its text" "$REPO/src/compiler/macros/methods.iyi" \
    '        item = written.args[written_index]
        return item' \
    '        item = written.args[written_index]
        return StringLiteral.new(node_stringify(item))' -- \
    closure_run_mutation_check pipeline_macro_interp_ann || status=1
  prove_mutation "an annotation's arguments are an array" "$REPO/src/compiler/macros/nodes.iyi" \
    '      return TupleLiteral.new(node.args.map { |arg| arg.as(ASTNode) }) if method == "args"' '      return list(node.args) if method == "args"' -- \
    closure_run_mutation_check pipeline_macro_interp_args || status=1
  prove_mutation "a variable's default value is read as its text" "$REPO/src/compiler/macros/methods.iyi" \
    '      return initial.as(ASTNode) unless initial.nil?' \
    '      return StringLiteral.new(node_stringify(initial.as(ASTNode))) unless initial.nil?' -- \
    closure_run_mutation_check pipeline_macro_interp_default || status=1
  prove_mutation "an argument's default value is read as its text" "$REPO/src/compiler/macros/nodes.iyi" \
    '      when "default_value" then or_nop(node.default_value)' \
    '      when "default_value" then StringLiteral.new(node.default_value.to_s)' -- \
    closure_run_mutation_check pipeline_macro_interp_arg || status=1
else
  host_limited "selfhost_pipeline: the interpolation run checks need a host that runs the programs they build"
fi

# What a macro's `<<` on an array a loop walks does (T19PrvMacro; hosted macros/interpreter.cr visit_macro_for_array_like, the
# ArrayLiteral map): `for` visits what the body appends, a `map` walks the size the literal had when it began
# (pipeline_macro_push_for, _push_map). The port refused each by name.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for reads_fixture in pipeline_macro_push_for pipeline_macro_push_map; do
    if closure_run_check "$WORK/tool$EXE" "$reads_fixture"; then
      echo "  $reads_fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$reads_fixture.runcheck.typed.out" | cut -c1-160)"
    else
      echo "  FAIL: $reads_fixture does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a loop's walk reads the size it started with" "$REPO/src/compiler/macros/interpreter.iyi" \
    $'      i = 0\n      while i < elems.size && !halted?\n        @vars[mf.vars[0].name] = elems[i]' \
    $'      i = 0\n      stop = elems.size\n      while i < stop && !halted?\n        @vars[mf.vars[0].name] = elems[i]' -- \
    closure_run_mutation_check pipeline_macro_push_for || status=1
  prove_mutation "a map reads the array live" "$REPO/src/compiler/macros/interpreter.iyi" \
    '    limit = mapped ? elements.size : -1' '    limit = -1' -- \
    closure_run_mutation_check pipeline_macro_push_map || status=1
else
  host_limited "selfhost_pipeline: the push run checks need a host that runs the programs they build"
fi

# An annotation's index is a number cut to an Int32 (T19PrvMacro; hosted Annotation#[], methods.cr:3203-3205): a float is cut toward
# zero, an index of more digits is hosted's overflow (pipeline_macro_annotation_index). The port refused it by name.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for reads_fixture in pipeline_macro_annotation_index; do
    if closure_run_check "$WORK/tool$EXE" "$reads_fixture"; then
      echo "  $reads_fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$reads_fixture.runcheck.typed.out" | cut -c1-160)"
    else
      echo "  FAIL: $reads_fixture does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a float index is rounded" "$REPO/src/compiler/macros/methods.iyi" \
    '      return found.to_i32' '      return (found + 0.5).to_i32' -- \
    closure_run_mutation_check pipeline_macro_annotation_index || status=1
else
  host_limited "selfhost_pipeline: the annotation index run checks need a host that runs the programs they build"
fi

# What a top-level site reads of the declarations (T19PrvMacro; hosted semantic_visitor.cr visit(Require), visit(ImportDecl)): the
# ones hosted has read where the site stands. A def or an annotation written after it in its file, or in a file a require or
# import loads after it, is not there (pipeline_macro_methods_later, _ann_later, _cross_file, _std_later), and a def that
# took the place of an earlier one is read as the earlier (_methods_replaced). The port refused each by name.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for reads_fixture in pipeline_macro_methods_later pipeline_macro_ann_later pipeline_macro_cross_file pipeline_macro_std_later pipeline_macro_methods_replaced; do
    if closure_run_check "$WORK/tool$EXE" "$reads_fixture"; then
      echo "  $reads_fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$reads_fixture.runcheck.typed.out" | cut -c1-160)"
    else
      echo "  FAIL: $reads_fixture does not run as hosted's"
      status=1
    fi
  done
  LATE_SITES=1
  prove_mutation "a def after the site is read" "$REPO/src/compiler/macros/methods.iyi" \
    '          seen_methods = visible_defs(lookup.call(!@@site.nil?), "TypeNode#methods on #{tn.name}")' \
    '          seen_methods = lookup.call(!@@site.nil?)' -- \
    closure_run_mutation_check pipeline_macro_methods_later || status=1
  prove_mutation "a def that took an earlier one's place is not read as the earlier" "$REPO/src/compiler/macros/methods.iyi" \
    '        held = held.as(Def).previous' '        held = nil' -- \
    closure_run_mutation_check pipeline_macro_methods_replaced || status=1
  prove_mutation "an annotation written after the site is read" "$REPO/src/compiler/macros/methods.iyi" \
    $'                when 0\n                  seen_annotation = written' \
    $'                when 0, 1\n                  seen_annotation = written' -- \
    closure_run_mutation_check pipeline_macro_ann_later || status=1
  prove_mutation "a file loaded after the site is read before it" "$REPO/src/compiler/macros/type_facts.iyi" \
    '      return 1 if a[i] > b[i]' '      return 0 if a[i] > b[i]' -- \
    closure_run_mutation_check pipeline_macro_cross_file || status=1
  prove_mutation "no file is placed by its require" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      @program.load_order.loaded(file, here.as(String), at, nth)' '      nil' -- \
    closure_run_refusal_check pipeline_macro_std_later || status=1
  LATE_SITES=0
else
  host_limited "selfhost_pipeline: the site order run checks need a host that runs the programs they build"
fi

# A generic module's includers are the types that include its instances, in the order written (T19PrvMacro; hosted
# GenericModuleInstanceType#add_including_type): pipeline_macro_includers_generic, _includers_order. The port refused it by name.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for reads_fixture in pipeline_macro_includers_generic pipeline_macro_includers_order; do
    if closure_run_check "$WORK/tool$EXE" "$reads_fixture"; then
      echo "  $reads_fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$reads_fixture.runcheck.typed.out" | cut -c1-160)"
    else
      echo "  FAIL: $reads_fixture does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a generic module's includes are not logged" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'    type.include_log << GenericInclude.new(owner, node.location) if type.is_a?(GenericModuleType)\n' '' -- \
    closure_run_mutation_check pipeline_macro_includers_generic || status=1
  LATE_SITES=1
  prove_mutation "an include written after the site is listed" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        case MacroMethods.site_order(written.location)' '        case 0' -- \
    closure_run_mutation_check pipeline_macro_includers_order || status=1
  LATE_SITES=0
else
  host_limited "selfhost_pipeline: the generic includers run checks need a host that runs the programs they build"
fi

# A variable's annotations and default value are the ones hosted gives it (T19PrvMacro; hosted get_instance_var_initializer, the
# first typed declaration's annotations): pipeline_macro_ivar_annotations, _default_first, _ivar_generic. The port refused each by name.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for reads_fixture in pipeline_macro_ivar_annotations pipeline_macro_default_first pipeline_macro_ivar_generic; do
    if closure_run_check "$WORK/tool$EXE" "$reads_fixture"; then
      echo "  $reads_fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$reads_fixture.runcheck.typed.out" | cut -c1-160)"
    else
      echo "  FAIL: $reads_fixture does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a variable's annotations are its first explicit declaration's" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      @ivar_explicit[key] = annotations' '      @ivar_explicit[key] ||= annotations' -- \
    closure_run_mutation_check pipeline_macro_ivar_annotations || status=1
  prove_mutation "an assignment's annotations answer before an explicit declaration's" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    @ivar_explicit[key]? || @ivar_guessed[key]?' '    @ivar_guessed[key]? || @ivar_explicit[key]?' -- \
    closure_run_mutation_check pipeline_macro_default_first || status=1
  prove_mutation "a variable written once in a generic is not certain" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
    '    return IvarInitial.new(written.empty? ? nil : written[0].value, true) if written.size <= 1' \
    '    nil' -- \
    closure_run_refusal_check pipeline_macro_ivar_generic || status=1
else
  host_limited "selfhost_pipeline: the variable annotation run checks need a host that runs the programs they build"
fi

# An annotation a macro writes as a call's argument makes the call a raise (T19PrvMacro; hosted cleanup_transformer.cr:711-720,
# untyped_call_raise): pipeline_macro_ann_value builds and panics where the call is reached, as hosted's does. The port refused it by name.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_macro_ann_value panic; then
    echo "  pipeline_macro_ann_value panics as hosted's does: $(head -n 1 "$WORK/pipeline_macro_ann_value.runcheck.typed.err" | cut -c1-120)"
  else
    echo "  FAIL: pipeline_macro_ann_value does not panic as hosted's does"
    status=1
  fi
  prove_mutation "an annotation written as a call's argument has no raise" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '"can'"'"'t execute `#{shown}` at #{place}: `#{untyped}` has no type"))' \
    '"can'"'"'t execute `#{shown}` at #{place}: `#{untyped}` has no value"))' -- \
    closure_run_mutation_check pipeline_macro_ann_value panic || status=1
else
  host_limited "selfhost_pipeline: the annotation as an argument run checks need a host that runs the programs they build"
fi

# `offsetof(T, @x)` and `offsetof(Tuple, i)` are an Int32 of the layout (T19PrvMacro; hosted main_visitor.cr:3316-3365):
# pipeline_offsetof. The port refused it by name.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for reads_fixture in pipeline_offsetof; do
    if closure_run_check "$WORK/tool$EXE" "$reads_fixture"; then
      echo "  $reads_fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$reads_fixture.runcheck.typed.out" | cut -c1-160)"
    else
      echo "  FAIL: $reads_fixture does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a class's offsets start after a type id" "$REPO/src/compiler/lower/lower.iyi" \
    '      at = low.typer.offset_of(low.typer.llvm_struct_type(type.devirtualize), found + (low.typer.iyi_layout ? 0 : 1))' \
    '      at = low.typer.offset_of(low.typer.llvm_struct_type(type.devirtualize), found + 1)' -- \
    closure_run_refusal_check pipeline_offsetof || status=1
else
  host_limited "selfhost_pipeline: the offsetof run checks need a host that runs the programs they build"
fi

# An annotation a module writes `pub` is exported like any pub type (pipeline_macro_annotation_pub).
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_macro_annotation_pub; then
    echo "  pipeline_macro_annotation_pub runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_macro_annotation_pub.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_macro_annotation_pub does not run as hosted's"
    status=1
  fi
  prove_mutation "a pub annotation is not exported" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'    record_export(scope, name, node.visibility)\n    if found = existing' \
    '    if found = existing' -- \
    closure_run_refusal_check pipeline_macro_annotation_pub || status=1
else
  host_limited "selfhost_pipeline: pipeline_macro_annotation_pub's run check needs a host that runs the programs it builds"
fi

# The names of a method that reads `@type` in a macro are those of the module that wrote it, in the copy a class that
# inherits it is given too (pipeline_macro_inherited_names; hosted Def#macro_owner, method_lookup.cr:545). The file with the
# classes has a name of its own for each: read there, they answered with the wrong one.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_macro_inherited_names; then
    echo "  pipeline_macro_inherited_names runs as hosted's: $(wc -l < "$WORK/pipeline_macro_inherited_names.runcheck.typed.out" | tr -d ' ') lines"
  else
    echo "  FAIL: pipeline_macro_inherited_names does not run as hosted's"
    status=1
  fi
  prove_mutation "an inherited method's names are read in the class that inherits it" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      @written_owners[definition.node_id] = owner' '      nil' -- \
    closure_run_refusal_check pipeline_macro_inherited_names || status=1
  prove_mutation "a copy's typed clone forgets where the method is written" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      @written_owners[clone.node_id] = written' '      nil' -- \
    closure_run_refusal_check pipeline_macro_inherited_names || status=1
  prove_mutation "the copy of a method has no previous definition" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'      cloned.previous = match.definition.previous\n' '' -- \
    closure_run_refusal_check pipeline_macro_inherited_names || status=1
else
  host_limited "selfhost_pipeline: pipeline_macro_inherited_names's run check needs a host that runs the programs it builds"
fi

# `env` in a macro written in the compiling package (pipeline_macro_env; hosted macros/methods.cr:174-243): nil for a
# variable nobody set. The compile's confinement (root file's package, the search path's library roots) is what lets
# the engine answer it.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_macro_env; then
    echo "  pipeline_macro_env runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_macro_env.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_macro_env does not run as hosted's"
    status=1
  fi
  prove_mutation "a compile sets no macro confinement" "$REPO/src/compiler/compiler.iyi" \
    '    @loader.macro_engine.confinement = macro_confinement(root_filename)' \
    '    @loader.macro_engine.confinement = nil' -- \
    closure_run_env_mutation_check pipeline_macro_env || status=1
  prove_mutation "a bare env is an undefined macro variable" "$REPO/src/compiler/macros/interpreter.iyi" \
    '      if v.name == "env"' '      if false' -- \
    refusal_words_mutation pipeline_macro_env_broken "wrong number of arguments for macro '::env' (given 0, expected 1)" || status=1
else
  host_limited "selfhost_pipeline: pipeline_macro_env's run check needs a host that runs the programs it builds"
fi

# The macro hooks (pipeline_hook_inherited, _module, _method_added, _finished; hosted top_level_visitor.cr run_hooks,
# include_in, visit(Def), process_finished_hooks): `inherited` runs the superclass's hooks and every ancestor's above it
# when a class is made, before its body; `included` and `extended` run the module's own hooks right after the type took
# it; `method_added` runs for each instance def; `finished` runs once every file is read, in the type it is written in,
# after the program's own code. The port refused each by name, or never ran it. The program prints as hosted's build does.
# A hook macro with another parameter count, an annotation before an instance variable that names no type, a second
# argument to `env` are refused by both (UNUSED_CHECKS above); an annotation a macro writes where a value is read
# (pipeline_macro_ann_value) builds in hosted and panics when it runs, which the reads section above compares.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for hook_fixture in pipeline_hook_inherited pipeline_hook_module pipeline_hook_method_added pipeline_hook_finished pipeline_hook_finished_nested pipeline_hook_finished_import; do
    if closure_run_check "$WORK/tool$EXE" "$hook_fixture"; then
      echo "  $hook_fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$hook_fixture.runcheck.typed.out")"
    else
      echo "  FAIL: $hook_fixture does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "the ancestors above the superclass run no inherited hook" "$REPO/src/compiler/semantic/top_level.iyi" \
    '          holder = base.as(ClassType).superclass' '          nil' -- \
    closure_run_mutation_check pipeline_hook_inherited || status=1
  prove_mutation "a reopened class runs the inherited hooks again" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    if created_new_type && (inherited_from = superclass)' '    if inherited_from = superclass' -- \
    closure_run_mutation_check pipeline_hook_inherited || status=1
  prove_mutation "an inherited hook's expansion follows the class body" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      body.as(Expressions).expressions = before + list + after' '      body.as(Expressions).expressions = list + before + after' -- \
    closure_run_mutation_check pipeline_hook_inherited || status=1
  prove_mutation "an include runs the extended hooks" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    run_module_hooks(node.name, type, "included", node)' '    run_module_hooks(node.name, type, "extended", node)' -- \
    closure_run_refusal_check pipeline_hook_module || status=1
  prove_mutation "the hooks a def set off are dropped" "$REPO/src/compiler/semantic/top_level.iyi" \
    '          hooked.each_with_index { |hook_node, offset| node.expressions.insert(i + 1 + offset, hook_node) }' \
    '          hooked.each_with_index { |hook_node, offset| nil }' -- \
    closure_run_mutation_check pipeline_hook_method_added || status=1
  prove_mutation "a def a method_added hook writes runs the hook" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    if !@method_added_running && target_type.hook?("method_added")' '    if target_type.hook?("method_added")' -- \
    closure_run_mutation_check pipeline_hook_method_added || status=1
  prove_mutation "a finished hook is never expanded" "$REPO/src/compiler/semantic/top_level.iyi" \
    '  while prog.finished_done < prog.finished_macros.size' '  while false && prog.finished_done < prog.finished_macros.size' -- \
    closure_run_refusal_check pipeline_hook_finished || status=1
  prove_mutation "a finished hook runs before the program's code" "$REPO/src/compiler/compiler.iyi" \
    '      runtime.each { |node| top_level << node }' '      runtime.each { |node| top_level.insert(0, node) }' -- \
    closure_run_mutation_check pipeline_hook_finished || status=1
  prove_mutation "a finished hook written in a type is read in the program" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    visitor.current_type = found.scope' '    nil' -- \
    closure_run_refusal_check pipeline_hook_finished || status=1
  prove_mutation "a finished hook an expansion writes is never read" "$REPO/src/compiler/semantic/top_level.iyi" \
    '  while prog.finished_done < prog.finished_macros.size' '  while prog.finished_done < 1' -- \
    closure_run_mutation_check pipeline_hook_finished_nested || status=1
  prove_mutation "a class body that is one statement reads no file's imports" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'      accept_type_body(node.body)\n      @current_type = old_type\n\n      cls = t.as(ModuleType)' \
    $'      node.body.accept(self)\n      @current_type = old_type\n\n      cls = t.as(ModuleType)' -- \
    closure_run_refusal_check pipeline_hook_finished_import || status=1
  prove_mutation "a module body that is one statement reads no file's imports" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'      accept_type_body(node.body)\n      @current_type = old_type\n\n      mod = t.as(ModuleType)' \
    $'      node.body.accept(self)\n      @current_type = old_type\n\n      mod = t.as(ModuleType)' -- \
    closure_run_refusal_check pipeline_hook_finished_import || status=1
else
  host_limited "selfhost_pipeline: the macro hooks' run checks need a host that runs the programs they build"
fi
# What a macro reads of a type besides its name (pipeline_macro_links; hosted macros/methods.cr TypeNode#superclass,
# #abstract?, #subclasses, #all_subclasses, #includers, #constants, #constant, #has_constant?, #has_method?,
# #all_methods, #class, #instance and Def#visibility): at a top-level site, in a type body (where a class whose body holds
# the site is not yet its superclass's subclass) and in a def. The port refused each by name. A site that would read a
# type, constant or def declared after it is refused by name, as methods already was.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for links_fixture in pipeline_macro_links pipeline_macro_links2 pipeline_macro_text pipeline_cvar_subclass_flow; do
    if closure_run_check "$WORK/tool$EXE" "$links_fixture"; then
      echo "  $links_fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$links_fixture.runcheck.typed.out" | cut -c1-240)"
    else
      echo "  FAIL: $links_fixture does not run as hosted's"
      status=1
    fi
  done
  LATE_SITES=1
  prove_mutation "TypeNode#abstract? answers false" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    facts.abstract = type.abstract?' \
    '    facts.abstract = false' -- \
    closure_run_mutation_check pipeline_macro_links || status=1
  prove_mutation "a superclass is no superclass" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'      return node(sc, scope)\n' \
    $'      return NilLiteral.new\n' -- \
    closure_run_refusal_check pipeline_macro_links || status=1
  prove_mutation "a subclass whose body holds the site is listed" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      next if open.any? { |held| held.object_id == sub.object_id }' \
    '      nil' -- \
    closure_run_mutation_check pipeline_macro_links || status=1
  prove_mutation "all_subclasses stops at the direct ones" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      collect_subclasses(sub, all, found, open) if all' \
    '      collect_subclasses(sub, false, found, open) if all' -- \
    closure_run_mutation_check pipeline_macro_links || status=1
  prove_mutation "a module has no includers" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'    return [] of Type if self.is_a?(ClassType) || self.is_a?(EnumType)\n    @written_includers || [] of Type' \
    '    [] of Type' -- \
    closure_run_mutation_check pipeline_macro_links || status=1
  prove_mutation "constants lists none of the table" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'      when 0\n        names << name\n' \
    $'      when 0\n        nil\n' -- \
    closure_run_mutation_check pipeline_macro_links || status=1
  prove_mutation "a constant reads as nil" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    return entry.as(Const).value if entry.is_a?(Const)' \
    '    return NilLiteral.new if entry.is_a?(Const)' -- \
    closure_run_mutation_check pipeline_macro_links || status=1
  prove_mutation "has_constant? answers false" "$REPO/src/compiler/macros/methods.iyi" \
    '          return BoolLiteral.new(names_has_constant.includes?(MacroStrings.macro_id(args[0])))' \
    '          return BoolLiteral.new(false)' -- \
    closure_run_mutation_check pipeline_macro_links || status=1
  prove_mutation "has_method? answers the opposite" "$REPO/src/compiler/macros/methods.iyi" \
    '        return BoolLiteral.new(!seen_has_method.empty?)' \
    '        return BoolLiteral.new(seen_has_method.empty?)' -- \
    closure_run_mutation_check pipeline_macro_links || status=1
  prove_mutation "all_methods leaves out the ancestors' defs" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      defs.concat(holder.as(ModuleType).macro_methods(top_site))' \
    '      nil' -- \
    closure_run_mutation_check pipeline_macro_links || status=1
  prove_mutation "a type's class is the type" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    meta ? node(meta, scope) : nil' \
    '    node(type, scope)' -- \
    closure_run_mutation_check pipeline_macro_links || status=1
  prove_mutation "the defs typing adds are listed at a top-level site" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        next if top_site && (@program.generated_initialize?(method) || @program.typing_new?(method))' \
    '        nil' -- \
    closure_run_mutation_check pipeline_macro_links || status=1
  prove_mutation "has_method? finds the defs typing adds at a top-level site" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      found.reject { |held| top_site && (type.program.generated_initialize?(held) || type.program.typing_new?(held)) }' \
    '      found' -- \
    closure_run_mutation_check pipeline_macro_links || status=1
  prove_mutation "a primitive's metaclass has an allocate" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        next if method.name == "allocate" && method.body.is_a?(Primitive) && macro_primitive_metaclass?' \
    '        nil' -- \
    closure_run_mutation_check pipeline_macro_links || status=1
  prove_mutation "Def#visibility is always public" "$REPO/src/compiler/macros/nodes.iyi" \
    '    return SymbolLiteral.new("private") if shown == Visibility::Private' \
    '    nil' -- \
    closure_run_mutation_check pipeline_macro_links || status=1
  prove_mutation "a metaclass's instance is the metaclass" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    return node(type.as(MetaclassType).instance_type, scope) if type.is_a?(MetaclassType)' \
    '    return node(type, scope) if type.is_a?(MetaclassType)' -- \
    closure_run_mutation_check pipeline_macro_links || status=1
  prove_mutation "a subclass declared after the site is listed" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'      when 0\n        seen << member\n' \
    $'      else\n        seen << member\n' -- \
    closure_run_mutation_check pipeline_macro_links || status=1
  prove_mutation "a constant declared after the site is read" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'    when 1\n      return NilLiteral.new\n' \
    $'    when 1\n      nil\n' -- \
    closure_run_mutation_check pipeline_macro_links || status=1
  prove_mutation "a constant declared after the site is listed" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'      when 0\n        names << name\n' \
    $'      else\n        names << name\n' -- \
    closure_run_mutation_check pipeline_macro_links || status=1
  prove_mutation "a hook's site is the macro's own place" "$REPO/src/compiler/semantic/inline_macros.iyi" \
    '  report = engine.site_report(hook.body, scope_name, nil, facts, path_lookup, normalizer.program_facts, true, nil, finished ? nil : at.location, finished)' \
    '  report = engine.site_report(hook.body, scope_name, nil, facts, path_lookup, normalizer.program_facts, true, nil, nil, finished)' -- \
    closure_run_mutation_check pipeline_macro_links || status=1
  prove_mutation "a symbol that is not a plain name is written bare" "$REPO/src/compiler/syntax/ast.iyi" \
    $'    return true if value.bytesize == 0\n' \
    $'    return false if value.bytesize == 0\n' -- \
    closure_run_mutation_check pipeline_macro_text || status=1
  prove_mutation "an operator symbol is quoted" "$REPO/src/compiler/syntax/ast.iyi" \
    '    when "&", "|", "^", "~", "**", "&**", ">>", "<<", "%", "[]", "<=>", "===", "[]?", "[]=", "_"' \
    '    when "&", "|", "^", "~", "**", "&**", ">>", "<<", "%", "<=>", "===", "[]?", "[]=", "_"' -- \
    closure_run_mutation_check pipeline_macro_text || status=1
  prove_mutation "a string value is interpolated unquoted" "$REPO/src/compiler/macros/interpreter.iyi" \
    $'          if ev.is_a?(MacroId)\n            interp_sb << ev.as(MacroId).value\n' \
    $'          if ev.is_a?(StringLiteral)\n            interp_sb << ev.as(StringLiteral).value\n          elsif ev.is_a?(MacroId)\n            interp_sb << ev.as(MacroId).value\n' -- \
    closure_run_mutation_check pipeline_macro_text || status=1
  prove_mutation "a tuple whose first element is written with braces has no space inside its own" "$REPO/src/compiler/syntax/ast.iyi" \
    '    space = first.is_a?(TupleLiteral) || first.is_a?(NamedTupleLiteral) || first.is_a?(HashLiteral)' \
    '    space = false' -- \
    closure_run_mutation_check pipeline_macro_text || status=1
  prove_mutation "a finished hook leaves out the type whose body holds it" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    return [] of Type if scope.nil? || !MacroMethods.top_site? || MacroMethods.all_declared?' \
    '    return [] of Type if scope.nil? || !MacroMethods.top_site?' -- \
    closure_run_mutation_check pipeline_macro_links2 || status=1
  prove_mutation "a subclass written under a generic is left out of its own body" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'      next unless written_generic?(held)\n' \
    $'      next if true\n' -- \
    closure_run_mutation_check pipeline_macro_links2 || status=1
  prove_mutation "the new a written initialize makes is not listed at a top-level site" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        next if top_site && (@program.generated_initialize?(method) || @program.typing_new?(method))' \
    '        next if top_site && (@program.generated_initialize?(method) || @program.generated_new?(method))' -- \
    closure_run_mutation_check pipeline_macro_links2 || status=1
  prove_mutation "the new a subclass of a generic instance inherits is listed at a top-level site" "$REPO/src/compiler/semantic/new.iyi" \
    $'    program.record_generated_new(made)\n    program.record_typing_new(made)\n' \
    $'    program.record_generated_new(made)\n' -- \
    closure_run_mutation_check pipeline_macro_links2 || status=1
  prove_mutation "has_method? misses the new a written initialize makes" "$REPO/src/compiler/semantic/top_level.iyi" \
    '(type.program.generated_initialize?(held) || type.program.typing_new?(held))' \
    '(type.program.generated_initialize?(held) || type.program.generated_new?(held))' -- \
    closure_run_mutation_check pipeline_macro_links2 || status=1
  prove_mutation "initialize reads protected at a top-level site" "$REPO/src/compiler/macros/methods.iyi" \
    '        return SymbolLiteral.new("public") if top_site? && @@defaulted_public.includes?(def_node.node_id)' \
    '        nil' -- \
    closure_run_mutation_check pipeline_macro_links2 || status=1
  prove_mutation "initialize reads public in a def" "$REPO/src/compiler/macros/methods.iyi" \
    '        return SymbolLiteral.new("public") if top_site? && @@defaulted_public.includes?(def_node.node_id)' \
    '        return SymbolLiteral.new("public") if @@defaulted_public.includes?(def_node.node_id)' -- \
    closure_run_mutation_check pipeline_macro_links2 || status=1
  prove_mutation "an enum's predicates are listed before its defs" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'        if place = @predicate_name_places[held.name]\n' \
    $'        if false && (place = @predicate_name_places[held.name])\n' -- \
    closure_run_mutation_check pipeline_macro_links2 || status=1
  prove_mutation "none? of a flags enum is listed with the members" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'        else\n          group = 3\n' \
    $'        else\n          group = 1\n' -- \
    closure_run_mutation_check pipeline_macro_links2 || status=1
  prove_mutation "an enum's methods at a def's site are listed unsorted" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
    '    owner.macro_methods(false).each { |method| methods << method }' \
    '    owner.defs.each_value { |overloads| overloads.each { |method| methods << method } }' -- \
    closure_run_mutation_check pipeline_macro_links2 || status=1
  LATE_SITES=0
  prove_mutation "a class variable assignment in an if is read as the body's" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    node.is_a?(Expressions) || node.is_a?(Call) || node.is_a?(VisibilityModifier)' \
    '    node.is_a?(Expressions) || node.is_a?(Call) || node.is_a?(VisibilityModifier) || node.is_a?(If)' -- \
    closure_run_refusal_check pipeline_cvar_subclass_flow || status=1
  prove_mutation "a symbol operator &- is lexed as &--" "$REPO/src/compiler/syntax/lexer.iyi" \
    '      when '\''-'\'' then next_char_and_symbol("&-")' \
    '      when '\''-'\'' then next_char_and_symbol("&--")' -- \
    closure_run_mutation_check pipeline_macro_text || status=1
  prove_mutation "an enum's predicate is declared to return a relative Bool" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        predicate = Def.new(pname, body: body, return_type: Path.global("Bool"))' \
    '        predicate = Def.new(pname, body: body, return_type: Path.new("Bool"))' -- \
    closure_run_mutation_check pipeline_macro_text || status=1
else
  host_limited "selfhost_pipeline: the macro type relatives' run checks need a host that runs the programs they build"
fi
prove_mutation "a hook macro takes any parameters" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    if given != expected' '    if false' -- \
  after_typing_mutation_check pipeline_hook_arity_broken "wrong number of parameters for macro 'inherited' (given 1, expected 0)" || status=1
prove_mutation "a method_added hook takes any parameters" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    if given != expected' '    if false' -- \
  after_typing_mutation_check pipeline_hook_method_added_arity_broken "wrong number of parameters for macro 'method_added' (given 0, expected 1)" || status=1
prove_mutation "@[Effect] is read on a class" "$REPO/src/compiler/semantic/top_level.iyi" \
  '      refuse_effect_annotation(ann) if annotation_type.object_id == @program.types["Effect"].object_id' '      nil' -- \
  after_typing_mutation_check pipeline_hook_effect_class_broken "@[Effect] is only permitted on defs in runtime library files" || status=1
prove_mutation "@[Effect] is read on an enum" "$REPO/src/compiler/semantic/top_level.iyi" \
  '      refuse_effect_annotation(ann) if !effect_allowed && kind.object_id == @program.types["Effect"].object_id' '      nil' -- \
  after_typing_mutation_check pipeline_hook_effect_enum_broken "@[Effect] is only permitted on defs in runtime library files" || status=1
prove_mutation "@[Effect] on a class is refused before its arguments are validated" "$REPO/src/compiler/semantic/top_level.iyi" \
  '      refuse_effect_annotation(ann) if annotation_type.object_id == @program.types["Effect"].object_id' \
  '      raise("@[Effect] is only permitted on defs in runtime library files (src/iyi or src/std)") if annotation_type.object_id == @program.types["Effect"].object_id' -- \
  refuses_with_mutation_check pipeline_effect_class_noargs_refused "@[Effect] requires at least one argument specifying the effect kind" || status=1
prove_mutation "@[Effect] on an enum is refused before its arguments are validated" "$REPO/src/compiler/semantic/top_level.iyi" \
  '      refuse_effect_annotation(ann) if !effect_allowed && kind.object_id == @program.types["Effect"].object_id' \
  '      raise("@[Effect] is only permitted on defs in runtime library files (src/iyi or src/std)") if !effect_allowed && kind.object_id == @program.types["Effect"].object_id' -- \
  refuses_with_mutation_check pipeline_effect_enum_kind_refused "unknown or disallowed effect kind :nope" || status=1
prove_mutation "an annotation before an instance variable names any type" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    check_pending_annotations(!node.target.is_a?(Path)) if node.target.is_a?(InstanceVar) || node.target.is_a?(ClassVar) || node.target.is_a?(Path)' '    nil' -- \
  after_typing_mutation_check pipeline_macro_ann_unknown_broken "undefined constant Nope" || status=1
prove_mutation "env takes any number of arguments" "$REPO/src/compiler/macros/interpreter.iyi" \
  '    if node.args.size != count' '    if false' -- \
  after_typing_mutation_check pipeline_macro_env_arity_broken "wrong number of arguments for macro '::env' (given 2, expected 1)" || status=1
prove_mutation "an array's first takes a count" "$REPO/src/compiler/macros/collections.iyi" \
  '    when "empty?", "first", "last", "size", "shuffle", "uniq"
      {0, 0}' \
  '    when "empty?", "first", "last", "size", "shuffle", "uniq"
      {0, 1}' -- \
  after_typing_mutation_check pipeline_macro_first_arity_broken "wrong number of arguments for macro 'ArrayLiteral#first' (given 1, expected 0)" || status=1
prove_mutation "a class body's value no guess reads is assigned to a class variable only the superclass declares" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          if @scope.nil? && @body_cvar_assigns.includes?(node.object_id) && mod_type.class_vars[cvar_node.name]?.nil? && @program.uninferable_class_vars.includes?("#{mod_type.full_name} #{cvar_node.name}")' \
  '          if false' -- \
  after_typing_mutation_check pipeline_cvar_subclass_broken "can't infer the type of class variable '@@n' of B" || status=1
prove_mutation "a flags enum may write All" "$REPO/src/compiler/semantic/top_level.iyi" \
  '          elsif mname == "All"' \
  '          elsif false' -- \
  after_typing_mutation_check pipeline_enum_flags_all_broken "flags enum can't redefine All member. None and All are autogenerated" || status=1
prove_mutation "a flags enum may write None as a non-zero member" "$REPO/src/compiler/semantic/top_level.iyi" \
  '          if mname == "None" && value.decimal != "0"' \
  '          if false' -- \
  after_typing_mutation_check pipeline_enum_flags_none_broken "flags enum can't redefine None member to non-0" || status=1
prove_mutation "a macro site's expansion is not read as the body's own" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return nil unless @body_cvar_sites.includes?(node.object_id)' \
  '    return nil' -- \
  after_typing_mutation_check pipeline_cvar_subclass_made_broken "can't infer the type of class variable '@@n' of Q" || status=1
prove_mutation "a class body of several statements, a begin among them, is not read" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    node.is_a?(Expressions) || node.is_a?(Call) || node.is_a?(VisibilityModifier)' \
  '    node.is_a?(Call) || node.is_a?(VisibilityModifier)' -- \
  after_typing_mutation_check pipeline_cvar_subclass_begin_broken "can't infer the type of class variable '@@n' of Q" || status=1

# A `defer` whose cleanup writes a local the scope reads (hosted MetaVar#iyi_defer_only?, main_visitor.cr 4183): a
# variable only cleanups close over keeps the scope's narrowing, since a cleanup runs as the scope is left, and a
# cleanup's own reads take every type the scope assigns the variable (iyi_defer_read?). The port refused each shape of
# pipeline_closure_defer by name; it builds it, and the run check compares its output with hosted's. Its broken copy
# reads a declared local a later cleanup assigns before the scope assigns it again, as the union of the values it is
# assigned, which both refuse. pipeline_closure_defer_panic panics, so the cleanup's proc runs and reports what it read
# by its exit status.
# pipeline_proc_redeclare_broken declares in a proc literal a name its scope binds (hosted's proc visitor starts with
# the scope's meta vars), which both refuse.
for pair in "closure_defer:undefined method 'size' for Int32 (compile-time type is (Int32 | String))" \
            "proc_redeclare:variable 'x' already declared"; do
  bad="pipeline_${pair%%:*}_broken"
  expected="${pair#*:}"
  if gate_run "$IYI" build -o "$WORK_NATIVE/$bad.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$bad.iyi" > "$WORK/$bad.hosted" 2>&1 ||
     ! grep -Fq -- "$expected" "$WORK/$bad.hosted"; then
    echo "  FAIL: hosted did not refuse $bad with '$expected'"
    status=1
  elif port_refuses_fixture "$WORK/tool$EXE" "$bad" "$expected"; then
    echo "  $bad refused by hosted and native: $expected"
  else
    echo "  FAIL: the port did not refuse $bad with '$expected'"
    status=1
  fi
done
if port_builds_fixture "$WORK/tool$EXE" pipeline_closure_defer "not ported: variable 'd' is captured"; then
  echo "  pipeline_closure_defer built by native"
else
  echo "  FAIL: the port did not build pipeline_closure_defer"
  status=1
fi
# A declared local a proc writes, narrowed in one cleanup and read in another: hosted builds it, and so does the port.
CLOSURE_DECLARED_NARROW="is narrowed in a defer cleanup and captured by a proc literal"
if port_builds_fixture "$WORK/tool$EXE" pipeline_closure_defer_declared_narrow "$CLOSURE_DECLARED_NARROW"; then
  echo "  pipeline_closure_defer_declared_narrow built by native"
else
  echo "  FAIL: the port did not build pipeline_closure_defer_declared_narrow"
  status=1
fi
prove_mutation "a proc literal's body may declare a name its scope binds" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if (target = node.var).is_a?(Var) && local_already_declared?(target.as(Var).name, node)' \
  '    if (target = node.var).is_a?(Var) && false' -- \
  refuses_with_mutation_check pipeline_proc_redeclare_broken "variable 'x' already declared" || status=1
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_closure_defer; then
    echo "  pipeline_closure_defer runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_closure_defer.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_closure_defer does not run as hosted's"
    status=1
  fi
  prove_mutation "a declared local a later defer cleanup writes is read at its declared type" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        flow = stored' "$READ_AT_DECLARED" -- \
    closure_run_mutation_check pipeline_closure_defer || status=1
  if closure_panic_check "$WORK/tool$EXE"; then
    echo "  pipeline_closure_defer_panic exits as hosted's: $CLOSURE_PANIC"
  else
    echo "  FAIL: pipeline_closure_defer_panic does not exit as hosted's"
    status=1
  fi
else
  host_limited "selfhost_pipeline: pipeline_closure_defer's run checks need a host that runs the programs it builds"
fi

# A `defer` cleanup's proc reads a variable the scope assigns again, which has no declared type (hosted check_mutably_closured,
# iyi_defer_read?): the proc's reads take every type the variable is assigned, the scope's reads and the inline run of the
# cleanup as the scope is left keep the flow's type, and a read of the cleanup's own narrowing is typed from the variable.
# The two runs of a cleanup share their position, so the hints name the proc's reads apart (ClosuredHints.cleanup_key). The port
# refused each shape of pipeline_closure_defer_union (and r01, n17 of the corpus) by name; it builds it, and the run check
# compares its output with hosted's. pipeline_closure_defer_union_panic panics, so the procs run, and prints what they read.
if port_builds_fixture "$WORK/tool$EXE" pipeline_closure_defer_union "not ported: variable"; then
  echo "  pipeline_closure_defer_union built by native"
else
  echo "  FAIL: the port did not build pipeline_closure_defer_union"
  status=1
fi
prove_mutation "a defer cleanup proc's reads are hinted by the key of the scope's inline copy" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '    cleanup_read?(binding) ? ClosuredHints.cleanup_key(key.as(String), own) : key' '    key' -- \
  closure_run_refusal_check pipeline_closure_defer_union || status=1
prove_mutation "a read in a defer cleanup's proc is typed with the key of the scope's inline copy" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      key = ClosuredHints.cleanup_key(key, @cleanup_entries.includes?(node.name)) if cleanup' '      nil' -- \
  builds_mutation_check pipeline_closure_defer_union "$CLOSURE_ANY" || status=1
prove_mutation "a cleanup's reads of a variable it narrows are all bound to the union" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      note_cleanup_entry(name) if cleanup' '      nil' -- \
  builds_mutation_check pipeline_closure_defer_union "undefined method 'size' for Int32 (compile-time type is (Int32 | String))" || status=1
# The proof runs the executable the mutant's pipeline builds, so it needs a host that runs what the tool builds without
# a target (a Windows host builds an ELF there).
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  prove_mutation "a cleanup's reads after its own write are union reads" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        note_cleanup_entry(v.name)' '        nil' -- \
    closure_panic_mutation_check pipeline_closure_defer_union_panic || status=1
fi
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_closure_defer_union; then
    echo "  pipeline_closure_defer_union runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_closure_defer_union.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_closure_defer_union does not run as hosted's"
    status=1
  fi
  if closure_run_check "$WORK/tool$EXE" pipeline_closure_defer_later_write; then
    echo "  pipeline_closure_defer_later_write runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_closure_defer_later_write.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_closure_defer_later_write does not run as hosted's"
    status=1
  fi
  if closure_run_check "$WORK/tool$EXE" pipeline_closure_defer_swap; then
    echo "  pipeline_closure_defer_swap runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_closure_defer_swap.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_closure_defer_swap does not run as hosted's"
    status=1
  fi
  if closure_panic_check "$WORK/tool$EXE" pipeline_closure_defer_union_panic; then
    echo "  pipeline_closure_defer_union_panic exits as hosted's: $CLOSURE_PANIC"
  else
    echo "  FAIL: pipeline_closure_defer_union_panic does not exit as hosted's"
    status=1
  fi
else
  host_limited "selfhost_pipeline: pipeline_closure_defer_union's run checks need a host that runs the programs it builds"
fi

# A `defer` cleanup's inline run sees every write the scope makes after the `defer`, a block's, a loop's, a proc's or a nested
# `defer`'s too (hosted types the ensure's variables as the union of the body's). The port left a block's write out of the
# flow the cleanup read, so pipeline_closure_defer_later_write printed `Array(Float64)` where hosted prints
# `Array(Float64 | Nil)`, and read a Float64 as the Char it typed.
if port_builds_fixture "$WORK/tool$EXE" pipeline_closure_defer_later_write "not ported: variable"; then
  echo "  pipeline_closure_defer_later_write built by native"
else
  echo "  FAIL: the port did not build pipeline_closure_defer_later_write"
  status=1
fi
prove_mutation "a block's write is not seen from the ensure of the handler its call stands in" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    give_type(vars.last, name, type) unless vars.empty?' '    nil' -- \
  closure_run_mutation_check pipeline_closure_defer_later_write || status=1
prove_mutation "a block's writes before its last are not the cleanup's" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          @types[name] = @visitor.program.type_merge(held, type)' '          @types[name] = type' -- \
  closure_run_mutation_check pipeline_closure_defer_later_write || status=1
prove_mutation "a block's write the flow after the call already holds is the handler's too" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return if held_now && @program.type_merge(held_now, type) == held_now' '      return' -- \
  closure_run_mutation_check pipeline_closure_defer_later_write || status=1
# A cleanup that narrows a variable no write follows its capture of: hosted narrows it from the MetaVar's type, every value
# assigned (the `Array(Int32 | String)` pipeline_closure_defer_narrow prints as the panic runs the cleanup's proc), and the
# port, which narrowed what the flow holds at the `defer`, types the program again with the union.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_closure_defer_narrow panic; then
    echo "  pipeline_closure_defer_narrow runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_closure_defer_narrow.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_closure_defer_narrow does not run as hosted's"
    status=1
  fi
  prove_mutation "a defer cleanup's narrowing of a variable is typed from the flow at the defer" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        existing = cleanup_narrowed_from(name, existing)' '        nil' -- \
    closure_run_mutation_check pipeline_closure_defer_narrow panic || status=1
  if closure_run_check "$WORK/tool$EXE" pipeline_closure_defer_branch_write panic; then
    echo "  pipeline_closure_defer_branch_write runs as hosted's"
  else
    echo "  FAIL: pipeline_closure_defer_branch_write does not run as hosted's"
    status=1
  fi
  prove_mutation "a variable a cleanup writes in a branch stays the cleanup's own entry" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    entries.reject { |name| renewed.includes?(name) }' '    entries' -- \
    closure_run_mutation_check pipeline_closure_defer_branch_write panic || status=1
  prove_mutation "the conditions of a case in a cleanup all read its subject as the cleanup's own entry" \
    "$REPO/src/compiler/semantic/closured_hints.iyi" \
    '    own ? "#{key}~own" : "#{key}~cleanup"' '    "#{key}~cleanup"' -- \
    closure_run_mutation_check pipeline_closure_defer_branch_write panic || status=1
  prove_mutation "a loop or a block in a cleanup leaves the cleanup's own entries" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    @cleanup_entries = [] of String
    @cleanup_renewed << ""' '    nil' -- \
    closure_run_mutation_check pipeline_closure_defer_branch_write panic || status=1
  prove_mutation "a pass that types a cleanup again starts with the entries the last one left" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '          @cleanup_entries = pass.cleanup_entries
' '' -- closure_run_mutation_check pipeline_closure_defer_branch_write panic || status=1
  prove_mutation "a typeof in a proc closes over the variable it names" "$REPO/src/compiler/semantic/closures.iyi" \
    '        return binding if @in_typeof' '        nil' -- \
    closure_run_refusal_check pipeline_closure_defer_branch_write || status=1
else
  host_limited "selfhost_pipeline: pipeline_closure_defer_narrow's run checks need a host that runs the programs it builds"
fi

# A cleanup narrows a variable an ordinary proc literal writes after the `defer`: hosted refuses this one (undefined method
# 'size' for Float64, from the type of every value assigned), and the port with the same words. The next
# one both build: its cleanup's branches read the variable as every value assigned.
if gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_closure_defer_narrow_proc_refused.hosted$EXE" \
     "$REPO_NATIVE/bench/fixtures/pipeline_closure_defer_narrow_proc_refused.iyi" > "$WORK/closure_defer_narrow_proc.hosted" 2>&1 ||
   ! grep -Fq -- "undefined method 'size' for Float64" "$WORK/closure_defer_narrow_proc.hosted"; then
  echo "  FAIL: hosted did not refuse pipeline_closure_defer_narrow_proc_refused with undefined method 'size'"
  status=1
elif port_refuses_fixture "$WORK/tool$EXE" pipeline_closure_defer_narrow_proc_refused "undefined method 'size' for Float64"; then
  echo "  pipeline_closure_defer_narrow_proc_refused refused by hosted and native: undefined method 'size' for Float64"
else
  echo "  FAIL: the port did not refuse pipeline_closure_defer_narrow_proc_refused as hosted does"
  status=1
fi
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_closure_defer_narrow_held; then
    echo "  pipeline_closure_defer_narrow_held runs as hosted's"
  else
    echo "  FAIL: pipeline_closure_defer_narrow_held does not run as hosted's"
    status=1
  fi
else
  host_limited "selfhost_pipeline: the run check of pipeline_closure_defer_narrow_held needs a host that runs the programs it builds"
fi

# A def typed for two argument lists has one hinted union per instance, as hosted has a MetaVar per instance: in
# pipeline_closure_defer_shared the instances assign a variable different types, in pipeline_closure_defer_shared_same the same
# ones (the instances of std_websocket_exercise's `upgrade` are such). One union for all of them gives the second the first's Nil.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for stem in pipeline_closure_defer_shared pipeline_closure_defer_shared_same; do
    if closure_run_check "$WORK/tool$EXE" "$stem"; then
      echo "  $stem runs as hosted's: $(tr '\n' ' ' < "$WORK/$stem.runcheck.typed.out")"
    else
      echo "  FAIL: $stem does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a hinted variable of a def typed for several argument lists takes one union for all of them" \
    "$REPO/src/compiler/semantic/closured_hints.iyi" \
    '    name = instance ? "#{group}|#{instance.object_id}" : group' '    name = group' -- \
    closure_run_refusal_check pipeline_closure_defer_branch_write || status=1
else
  host_limited "selfhost_pipeline: the run checks of pipeline_closure_defer_shared need a host that runs the programs it builds"
fi

# A local first set behind a `defer` whose cleanup keeps a block, and not on every way: nil on the others.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_closure_defer_kept_unset; then
    echo "  pipeline_closure_defer_kept_unset runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_closure_defer_kept_unset.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_closure_defer_kept_unset does not run as hosted's"
    status=1
  fi
else
  host_limited "selfhost_pipeline: the run check of pipeline_closure_defer_kept_unset needs a host that runs the programs it builds"
fi

# A macro a def calls writes a declared local after it was read (sem_local_declared_macro_write refuses it in the typing
# driver, which types once): hosted types the reads the declaration reaches with every value written to the local, the
# macro's included. The port meets that write only while typing, notes the declaration (ClosuredHints#declared), and the
# program is compiled again with the statements settled from it (declared_settle_index).
DECLARED_MACRO_UNSEEN="local 'c' is read as Int32 before a write the port met only while typing widens it"
if port_builds_fixture "$WORK/tool$EXE" pipeline_declared_macro_write "$DECLARED_MACRO_UNSEEN"; then
  echo "  pipeline_declared_macro_write built by native"
else
  echo "  FAIL: the port did not build pipeline_declared_macro_write"
  status=1
fi
prove_mutation "a declaration a macro's write widened is settled from when the program is typed again" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      settles = scan.unforeseen' '      settles = false' -- \
  builds_mutation_check pipeline_declared_macro_write "$DECLARED_MACRO_UNSEEN" || status=1
prove_mutation "a declaration a write met only while typing widens is noted for the next typing" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '            ClosuredHints.found.declared[key] = true' '            nil' -- \
  builds_mutation_check pipeline_declared_macro_write "$DECLARED_MACRO_UNSEEN" || status=1
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_declared_macro_write; then
    echo "  pipeline_declared_macro_write runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_declared_macro_write.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_declared_macro_write does not run as hosted's"
    status=1
  fi
else
  host_limited "selfhost_pipeline: pipeline_declared_macro_write's run check needs a host that runs the programs it builds"
fi

# A yield used as an if/unless/while condition narrows none of the values it yields: hosted main_visitor.cr
# visit(Yield) ends with `@type_filters = nil`. The port kept the truthy filter a yielded local leaves behind, so
# `unless yield value` read `value` as Nil (std's delete_if, so Array#compact_in_place, stored nil), `if yield value`
# read a nil `value` as Int32, and pipeline_yield_cond_broken's `w.size` on a String? built and died with SIGILL.
# pipeline_yield_cond runs as hosted's; its broken copy is refused by both; the mutation keeps the filter.
YIELD_COND_SIZE="undefined method 'size' for Nil"
YIELD_COND_FILTER=$'Var left behind must not reach an enclosing if/unless/while).\n    @type_filters = nil'
if gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_yield_cond_broken.hosted$EXE" \
     "$REPO_NATIVE/bench/fixtures/pipeline_yield_cond_broken.iyi" > "$WORK/pipeline_yield_cond_broken.hosted" 2>&1 ||
   ! grep -Fq -- "$YIELD_COND_SIZE" "$WORK/pipeline_yield_cond_broken.hosted"; then
  echo "  FAIL: hosted did not refuse pipeline_yield_cond_broken with '$YIELD_COND_SIZE'"
  status=1
elif port_refuses_fixture "$WORK/tool$EXE" pipeline_yield_cond_broken "$YIELD_COND_SIZE"; then
  echo "  pipeline_yield_cond_broken refused by hosted and native: $YIELD_COND_SIZE"
else
  echo "  FAIL: the port did not refuse pipeline_yield_cond_broken with '$YIELD_COND_SIZE'"
  status=1
fi
prove_mutation "a yield used as a condition narrows the values it yields" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  "$YIELD_COND_FILTER" 'Var left behind must not reach an enclosing if/unless/while).' -- \
  after_typing_mutation_check pipeline_yield_cond_broken "$YIELD_COND_SIZE" || status=1
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_yield_cond; then
    echo "  pipeline_yield_cond runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_yield_cond.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_yield_cond does not run as hosted's"
    status=1
  fi
  prove_mutation "a yield used as a condition narrows the values it yields (run)" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    "$YIELD_COND_FILTER" 'Var left behind must not reach an enclosing if/unless/while).' -- \
    closure_run_mutation_check pipeline_yield_cond || status=1
else
  host_limited "selfhost_pipeline: pipeline_yield_cond's run check needs a host that runs the programs it builds"
fi

# Metaclasses and procs stored in a mixed union (SilentHunt group D): hosted store_in_union writes a metaclass as its
# type id and a proc as its {fn, ctx} pair (codegen/unions.cr, store_value); a call on a union of metaclasses
# dispatches one arm per metaclass, and a plain metaclass's arm passes no self while a generic instance's passes its
# id (codegen/types.cr passed_as_self?); a proc declared `Proc(Int32, Nil)` returns its value as it is
# (upcast_distinct(GenericClassInstanceType)); `@type`'s name prints a union's virtual member devirtualized.
# pipeline_metaclass_proc_union runs as hosted's; each mutation undoes one part.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_metaclass_proc_union; then
    echo "  pipeline_metaclass_proc_union runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_metaclass_proc_union.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_metaclass_proc_union does not run as hosted's"
    status=1
  fi
  prove_mutation "a metaclass is stored in a mixed union as its type id" \
    "$REPO/src/compiler/lower/cast.iyi" \
    ' || value_type.is_a?(EnumType) || value_type.is_a?(MetaclassType) || value_type.is_a?(VirtualMetaclassType)' \
    ' || value_type.is_a?(EnumType)' -- \
    closure_run_mutation_check pipeline_metaclass_proc_union || status=1
  prove_mutation "a proc is stored in a mixed union as its pair" \
    "$REPO/src/compiler/lower/cast.iyi" \
    '  if value_type.is_a?(ProcInstanceType) || value_type.is_a?(NilableProcType)
    store_aligned(low, value, field)' \
    '  if false
    store_aligned(low, value, field)' -- \
    closure_run_mutation_check pipeline_metaclass_proc_union || status=1
  prove_mutation "a proc is upcast to another proc type as it is" \
    "$REPO/src/compiler/lower/cast.iyi" \
    '  return proc_as(low, value, f, t) if t.is_a?(ProcInstanceType) && f.is_a?(ProcInstanceType)' '  nil' -- \
    closure_run_mutation_check pipeline_metaclass_proc_union || status=1
  prove_mutation "a dispatch arm on a plain metaclass is a class method call" \
    "$REPO/src/compiler/lower/call.iyi" \
    '      if node.obj && arm.receiver.is_a?(MetaclassType)' '      if false' -- \
    closure_run_mutation_check pipeline_metaclass_proc_union || status=1
  prove_mutation "a union's or generic instance's name prints its virtual members devirtualized" \
    "$REPO/src/compiler/semantic/top_level.iyi" \
    '    name.includes?("+") || holds_generic? ? printed_name : name' '    name' -- \
    closure_run_mutation_check pipeline_metaclass_proc_union || status=1
  # Passing a plain metaclass's id as self prints the same, so the arms are checked in the module: `g == Int32` on
  # `Int32.class | Box(Int32).class` defines `==` for Int32.class with no self and for Box(Int32).class with its id as
  # self, under hosted's names (--single-module --emit llvm-ir).
  metaclass_arm_defs() { grep -o '^define [^@]*@"[^"]*==<Int32\.class>:Bool"([^)]*)' "$1" | sed 's/^define [^@]*@/@/' | sort; }
  metaclass_arm_run() {
    local target=()
    [ "$CAN_RUN_ELF" -eq 1 ] && target=(--target "$OWN_TARGET")
    rm -f "$WORK/metaclass_arm.ll"
    "$1" "$REPO_NATIVE/bench/fixtures/pipeline_metaclass_proc_union.iyi" -o "$WORK_NATIVE/metaclass_arm.ll" \
      ${target[@]+"${target[@]}"} --pipeline typed --prelude --emit ir -O0 > "$WORK/metaclass_arm.log" 2>&1 || return 2
    metaclass_arm_defs "$WORK/metaclass_arm.ll" > "$WORK/metaclass_arm.port.defs"
    cmp -s "$WORK/metaclass_arm.port.defs" "$WORK/metaclass_arm.hosted.defs" && return 0
    echo "decisive: pipeline_metaclass_proc_union defines$(tr -s ' \n' ' ' < "$WORK/metaclass_arm.port.defs" | cut -c1-200)"
    return 1
  }
  metaclass_arm_mutation() {
    build_tool "$TOOL_SRC" "$WORK/metaclass_arm_tool" || return 2
    metaclass_arm_run "$WORK/metaclass_arm_tool$EXE"
  }
  mkdir -p "$WORK/metaclass_arm_h"
  if gate_run "$IYI" build --single-module --emit llvm-ir --no-debug -o "$WORK_NATIVE/metaclass_arm_h/hosted$EXE" \
       "$REPO_NATIVE/bench/fixtures/pipeline_metaclass_proc_union.iyi" > "$WORK/metaclass_arm.hosted.log" 2>&1 &&
     metaclass_arm_defs "$WORK/metaclass_arm_h/hosted.ll" > "$WORK/metaclass_arm.hosted.defs" &&
     [ "$(wc -l < "$WORK/metaclass_arm.hosted.defs")" -eq 2 ]; then
    rc=0; metaclass_arm_run "$WORK/tool$EXE" || rc=$?
    if [ "$rc" -eq 0 ]; then
      echo "  pipeline_metaclass_proc_union defines the metaclass arms as hosted's: $(tr '\n' ' ' < "$WORK/metaclass_arm.port.defs")"
      prove_mutation "a dispatch arm on a plain metaclass passes no self" \
        "$REPO/src/compiler/lower/call.iyi" \
        $'      passed_self = nil\n      arm_class_owner' '      arm_class_owner' -- \
        metaclass_arm_mutation || status=1
    else
      echo "  FAIL: pipeline_metaclass_proc_union does not define the metaclass arms as hosted's (rc $rc)"
      cat "$WORK/metaclass_arm.hosted.defs" "$WORK/metaclass_arm.port.defs" "$WORK/metaclass_arm.log" 2>/dev/null | awk 'NR<=20'
      status=1
    fi
  else
    echo "  FAIL: hosted's module of pipeline_metaclass_proc_union does not define two metaclass arms of =="
    awk 'NR<=12' "$WORK/metaclass_arm.hosted.log"
    status=1
  fi
else
  host_limited "selfhost_pipeline: pipeline_metaclass_proc_union's run check needs a host that runs the program it builds"
fi

# Type names as hosted's to_s spells them (pipeline_type_names): a type variable read as a value is its bound type's
# metaclass, devirtualized (main_visitor.cr visit(Path), check_type_in_type_args), so `T.to_s` and `T.new` work on a
# generic instance, a tuple and a virtual type; a module's metaclass is `M:Module`; a named tuple key that is not a
# plain name is quoted; Pointer(T) drops a union argument's parentheses; a def on a virtual metaclass is
# `*TnA+^Object::==`. The program runs as hosted's, and the names of its module that spell those types (every symbol
# naming a Tn type or a NamedTuple) are hosted's. A type variable bound to a union reads as the union's metaclass
# (pipeline_union_type_var, run check with the other union-metaclass shapes below).
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_type_names; then
    echo "  pipeline_type_names runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_type_names.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_type_names does not run as hosted's"
    status=1
  fi
  # The symbols of a module that name a Tn type or a NamedTuple, sorted; the port's text writes a quote in a name as
  # `\"`, LLVM's as `\22`.
  type_names_symbols() {
    "$PY" - "$1" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8", errors="replace").read()
names = {n.replace('\\"', '\\22') for n in re.findall(r'@"(?:[^"\\]|\\.)*"', text) if "Tn" in n or "NamedTuple" in n}
print("\n".join(sorted(names)))
PY
  }
  type_names_ir_run() {
    local target=()
    [ "$CAN_RUN_ELF" -eq 1 ] && target=(--target "$OWN_TARGET")
    rm -f "$WORK/type_names.ll"
    "$1" "$REPO_NATIVE/bench/fixtures/pipeline_type_names.iyi" -o "$WORK_NATIVE/type_names.ll" \
      ${target[@]+"${target[@]}"} --pipeline typed --prelude --emit ir -O0 > "$WORK/type_names.log" 2>&1 || return 2
    type_names_symbols "$WORK/type_names.ll" > "$WORK/type_names.port.names"
    cmp -s "$WORK/type_names.port.names" "$WORK/type_names.hosted.names" && return 0
    echo "decisive: pipeline_type_names names$(diff "$WORK/type_names.hosted.names" "$WORK/type_names.port.names" | grep '^>' | head -2 | tr '\n' ' ' | cut -c1-200)"
    return 1
  }
  type_names_ir_mutation() {
    build_tool "$TOOL_SRC" "$WORK/type_names_tool" || return 2
    type_names_ir_run "$WORK/type_names_tool$EXE"
  }
  mkdir -p "$WORK/type_names_h"
  if gate_run "$IYI" build --single-module --emit llvm-ir --no-debug -o "$WORK_NATIVE/type_names_h/hosted$EXE" \
       "$REPO_NATIVE/bench/fixtures/pipeline_type_names.iyi" > "$WORK/type_names.hosted.log" 2>&1 &&
     type_names_symbols "$WORK/type_names_h/hosted.ll" > "$WORK/type_names.hosted.names" &&
     grep -Fq 'TnA+^Object::==' "$WORK/type_names.hosted.names" && grep -Fq 'TnMod:Module' "$WORK/type_names.hosted.names"; then
    rc=0; type_names_ir_run "$WORK/tool$EXE" || rc=$?
    if [ "$rc" -eq 0 ]; then
      echo "  pipeline_type_names spells its $(wc -l < "$WORK/type_names.port.names" | tr -d ' ') type-naming symbols as hosted's"
      prove_mutation "a module's metaclass is spelled M.class in a symbol" \
        "$REPO/src/compiler/types/rendering.iyi" '#{mt.module_metaclass? ? ":Module" : ".class"}' '.class' -- \
        type_names_ir_mutation || status=1
      prove_mutation "a named tuple key is spelled unquoted in a symbol" \
        "$REPO/src/compiler/types/rendering.iyi" '        key = quote_for_named_argument(e.name)' '        key = e.name' -- \
        type_names_ir_mutation || status=1
      prove_mutation "a def on a virtual metaclass is named as an instance method of Base+.class" \
        "$REPO/src/compiler/lower/fun.iyi" '      elsif st.is_a?(VirtualMetaclassType)' '      elsif false' -- \
        type_names_ir_mutation || status=1
      prove_mutation "Pointer(T) keeps a union argument's parentheses in a symbol" \
        "$REPO/src/compiler/types/rendering.iyi" \
        'render(shown(ptr.element_type, codegen), skip_union_parens: true,' 'render(ptr.element_type, skip_union_parens: false,' -- \
        type_names_ir_mutation || status=1
    else
      echo "  FAIL: pipeline_type_names does not spell its type-naming symbols as hosted's (rc $rc)"
      diff "$WORK/type_names.hosted.names" "$WORK/type_names.port.names" 2>/dev/null | awk 'NR<=12'
      awk 'NR<=8' "$WORK/type_names.log"
      status=1
    fi
  else
    echo "  FAIL: hosted's module of pipeline_type_names does not name TnA+^Object::== and TnMod:Module"
    awk 'NR<=12' "$WORK/type_names.hosted.log"
    status=1
  fi
  prove_mutation "a type variable bound to a generic instance is read as the instance, not its metaclass" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    meta = bound.is_a?(VirtualMetaclassType) ? bound.as(VirtualMetaclassType).metaclass.as(Type) : type_node_metaclass(bound)' \
    '    meta = bound.is_a?(ModuleType) ? bound.as(ModuleType).metaclass.as(Type) : nil' -- \
    builds_mutation_check pipeline_type_names "undefined method 'new' for Array(Int32)" || status=1
  prove_mutation "a type variable bound to a virtual type is read as the virtual metaclass" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" '      set_type(node, meta.devirtualize)' '      set_type(node, meta)' -- \
    builds_mutation_check pipeline_type_names "called type_id for TnA+.class" || status=1
  prove_mutation "a named tuple key is printed unquoted" \
    "$REPO/src/compiler/foundation/named_key.iyi" '  needs_quotes_for_named_argument?(name) ? name.inspect : name' '  name' -- \
    closure_run_mutation_check pipeline_type_names || status=1
else
  host_limited "selfhost_pipeline: pipeline_type_names's run check needs a host that runs the program it builds"
fi

# A lib call in a branch the type filters narrowed out, whose argument reads the narrowed-out local (std/process.iyi's
# darwin ProcessChild#start: `if directory = chdir` in the instance whose chdir is Nil). Hosted gives the call its
# fun's declared type and refuses nothing (lib.cr, `unless obj_and_args_types_set?`), and the lib is not used, so its
# library is not linked. The port refused it as "can't deduce argument type" once a narrowed-out branch surfaced what
# it refused, and compile_native's self-build stopped at execute.iyi. pipeline_dead_lib_call builds and runs as
# hosted's; each mutation below undoes one part, and the port refuses the fixture.
DEAD_LIB_REFUSED="can't deduce argument type"
if port_builds_fixture "$WORK/tool$EXE" pipeline_dead_lib_call "$DEAD_LIB_REFUSED"; then
  echo "  pipeline_dead_lib_call built by native"
else
  echo "  FAIL: the port did not build pipeline_dead_lib_call"
  status=1
fi
prove_mutation "a narrowed-out lib call whose argument has no type is refused" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  "      return refuse(node, \"can't deduce argument type\") unless @dead_depth > 0" \
  "      return refuse(node, \"can't deduce argument type\")" -- \
  builds_mutation_check pipeline_dead_lib_call "$DEAD_LIB_REFUSED" || status=1
# The call has no type either: the mutant types it as the live call is, and the local it assigns is Nil where hosted's
# is UInt64 (`Array(Nil)` for `Array(UInt64 | Nil)`); only a host that runs the program sees the difference.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  prove_mutation "a narrowed-out lib call whose argument has no type has no type either" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    "      return refuse(node, \"can't deduce argument type\") unless @dead_depth > 0" \
    "      return untyped(node, \"can't deduce argument type\")" -- \
    closure_run_mutation_check pipeline_dead_lib_call || status=1
fi
prove_mutation "a narrowed-out lib call whose argument has no type uses its lib" \
  "$REPO/src/compiler/semantic/lib_call.iyi" \
  '    if target.error.nil? && !target.untyped_args' '    if target.error.nil?' -- \
  builds_mutation_check pipeline_dead_lib_call "the program links with -liyi_dead_call_absent" || status=1
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_dead_lib_call; then
    echo "  pipeline_dead_lib_call runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_dead_lib_call.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_dead_lib_call does not run as hosted's"
    status=1
  fi
else
  host_limited "selfhost_pipeline: pipeline_dead_lib_call's run check needs a host that runs the program it builds"
fi

# An interpolation of string literals and string constants is one literal (hosted cleanup transform(StringInterpolation)),
# read from the pieces hosted's literal expander combined in the node's own array. The port combined them into a list
# of its own and left the node holding the run of merged prefixes, so `"{\"e\":\"#{K}\"}"` printed every prefix of
# itself and std_acme's JWK checks failed. pipeline_interpolation_constant runs as hosted's; the mutation undoes it.
# spawnshare_cleanup runs as hosted's too: its spawns are placed in the pool or kept in their units as hosted places
# them (bench/selfhost_spawn_share_exercise.sh proves the placements).
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for fixture in pipeline_interpolation_constant spawnshare_cleanup; do
    if closure_run_check "$WORK/tool$EXE" "$fixture"; then
      echo "  $fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$fixture.runcheck.typed.out")"
    else
      echo "  FAIL: $fixture does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "an interpolation keeps the pieces its expansion merged" \
    "$REPO/src/compiler/semantic/literal_expander.iyi" \
    '    node.expressions = pieces' '    nil' -- \
    closure_run_mutation_check pipeline_interpolation_constant || status=1
else
  host_limited "selfhost_pipeline: pipeline_interpolation_constant's run check needs a host that runs the programs it builds"
fi

# `with <scope> yield` (hosted call.cr:285-301 lookup_matches_with_scope_in, main_visitor.cr:1324/1682, codegen/call.cr:94,
# 428): a receiverless call in the block is looked up in the scope first and passed the yield's scope value as self;
# one the scope does not answer falls back to the writer's scope. pipeline_with_yield covers a scope method that wins
# over self's of the same name, a private one, arguments, a scope with no such def (program and writer fallbacks), a
# struct, a class method, a virtual scope, nested with blocks and a block nested in a with block; bodies_with_yield is
# the bodies_3 fixture it once refused. pipeline_with_yield_scopes covers where the scope does not simply win: a
# restricted block parameter (no scope), a virtual scope whose abstract base has no def (its subtypes answer), a
# struct scope the block changes (its own address), an exact match outside the scope beating the scope's autocast
# one, a partial match in the scope (falls back), a captured block and a def's own block (no scope), and a union
# scope (answers nothing). All run as hosted's; each mutation undoes one rule.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for wy in pipeline_with_yield pipeline_with_yield_scopes bodies_with_yield; do
    if closure_run_check "$WORK/tool$EXE" "$wy"; then
      echo "  $wy runs as hosted's: $(tr '\n' ' ' < "$WORK/$wy.runcheck.typed.out")"
    else
      echo "  FAIL: $wy does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a receiverless call the with scope answers takes the scope as receiver" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        return with_scope_call(node) if answered' '        nil' -- \
    builds_mutation_check pipeline_with_yield "undefined local variable or method 'v' for WyScope (with ... yield) and top-level (current scope)" || status=1
  prove_mutation "the with scope's lookup does not fall back to the program's defs" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    found = lookup_call_arms(lookup_in, ws, node.name, node.args, node, ArmWalk::Parents, infer, false, autocast)' \
    '    found = lookup_call_arms(lookup_in, ws, node.name, node.args, node, ArmWalk::Parents, infer, true, autocast)' -- \
    builds_mutation_check pipeline_with_yield "undefined method 'u' for WyScope" || status=1
  prove_mutation "a block written in a with block looks in the same scope" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        writer_owner.with_scope = old_with_scope' '        nil' -- \
    closure_run_mutation_check pipeline_with_yield || status=1
  prove_mutation "a block written in a with block reaches the yield's scope value" \
    "$REPO/src/compiler/lower/call.iyi" \
    '      block_vars[name] = var if name == "self" || name == "%scope" || writer_vars.has_key?(name)' \
    '      block_vars[name] = var if name == "self" || writer_vars.has_key?(name)' -- \
    builds_mutation_check pipeline_with_yield "variable %scope is read before it is assigned" || status=1
  prove_mutation "a def that keeps a restricted block parameter gives its block no scope" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    if (cd = @current_def) && (cd_block = cd.block_arg) && cd_block.restriction' \
    '    if (cd = @current_def) && (cd_block = cd.block_arg) && cd_block.restriction && false' -- \
    closure_run_mutation_check pipeline_with_yield_scopes || status=1
  prove_mutation "a virtual scope's subtypes answer for its abstract base" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    return false unless ws.is_a?(VirtualType)' '    return false' -- \
    closure_run_mutation_check pipeline_with_yield_scopes || status=1
  prove_mutation "a struct scope is its own address" \
    "$REPO/src/compiler/lower/block.iyi" \
    '    if self_by_pointer?(st)' '    if false' -- \
    closure_run_mutation_check pipeline_with_yield_scopes || status=1
  prove_mutation "the scope is asked without autocast first" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    return true if with_scope_covers?(node, ws, false)' '    return true if with_scope_covers?(node, ws, true)' -- \
    closure_run_mutation_check pipeline_with_yield_scopes || status=1
  prove_mutation "an autocast retry asks the scope before the block's own scope" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    !own.cover_all?' '    false' -- \
    builds_mutation_check pipeline_with_yield_scopes "undefined method 'h'" || status=1
  prove_mutation "a partial match in the scope does not answer" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'    found = lookup_call_arms(lookup_in, ws, node.name, node.args, node, ArmWalk::Parents, infer, false, autocast)\n    return true if found.cover_all?' \
    $'    found = lookup_call_arms(lookup_in, ws, node.name, node.args, node, ArmWalk::Parents, infer, false, autocast)\n    return true unless found.matches.empty?' -- \
    builds_mutation_check pipeline_with_yield_scopes "expected argument #1 to" || status=1
  prove_mutation "a captured block in a with block has no scope" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'                @with_scope = nil\n                saved_init_found_self = @init_found_self' '                saved_init_found_self = @init_found_self' -- \
    builds_mutation_check pipeline_with_yield_scopes "variable %scope is read before it is assigned" || status=1
  prove_mutation "a def's body starts with no with scope" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'    old_with_scope = @with_scope\n    @with_scope = nil' '    old_with_scope = @with_scope' -- \
    builds_mutation_check pipeline_with_yield_scopes "variable %scope is read before it is assigned" || status=1
  prove_mutation "a union scope answers nothing" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    return false if ws.is_a?(UnionType)' '    return true if ws.is_a?(UnionType)' -- \
    closure_run_mutation_check pipeline_with_yield_scopes || status=1
else
  host_limited "selfhost_pipeline: pipeline_with_yield's run checks need a host that runs the programs it builds"
fi

# `typeof(x)` as a value: hosted visit(TypeOf) (codegen.cr:1317) is the devirtualized metaclass's type id, and a union's
# metaclass is a GenericClassInstanceMetaclassType (types.cr UnionType#metaclass), passed as self to its class methods
# (codegen/types.cr passed_as_self?). An alias of a union names that metaclass in an expression, and Nil's metaclass
# takes class methods like any plain one. pipeline_typeof_value builds and runs as hosted's; each mutation undoes one
# part.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_typeof_value; then
    echo "  pipeline_typeof_value runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_typeof_value.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_typeof_value does not run as hosted's"
    status=1
  fi
  prove_mutation "typeof as a value is lowered" \
    "$REPO/src/compiler/lower/lower.iyi" '  if node.is_a?(TypeOf)' '  if false' -- \
    closure_run_mutation_check pipeline_typeof_value || status=1
  prove_mutation "a union's metaclass is passed as self" \
    "$REPO/src/compiler/lower/call.iyi" \
    '  if TypeQueries.passed_metaclass?(owner)' \
    '  if owner.is_a?(GenericClassInstanceMetaclassType)' -- \
    closure_run_mutation_check pipeline_typeof_value || status=1
  prove_mutation "an alias of a union is not cached before the type system resolves it" \
    "$REPO/src/compiler/semantic/top_level.iyi" \
    '        @aliased_type = t unless @program.merge_hook.nil? && (@value.is_a?(Union) || @value.is_a?(Metaclass))' \
    '        @aliased_type = t' -- \
    closure_run_mutation_check pipeline_typeof_value || status=1
  prove_mutation "an alias named as a type argument is its aliased type" \
    "$REPO/src/compiler/semantic/top_level.iyi" \
    'type_args = g.type_vars.map { |t| remove_alias_if_simple(lookup_type_node(t, current_type)) }' \
    'type_args = g.type_vars.map { |t| lookup_type_node(t, current_type) }' -- \
    closure_run_mutation_check pipeline_typeof_value || status=1
  prove_mutation "a union's or generic instance's name prints its virtual members devirtualized" \
    "$REPO/src/compiler/semantic/top_level.iyi" \
    '    name.includes?("+") || holds_generic? ? printed_name : name' '    name' -- \
    closure_run_mutation_check pipeline_typeof_value || status=1
  prove_mutation "Nil's metaclass takes class methods" \
    "$REPO/src/compiler/lower/call.iyi" \
    '  unless inst.is_a?(NonGenericClassType) || inst.is_a?(NonGenericModuleType) || inst.is_a?(EnumType) || inst.is_a?(TraitType) || inst.is_a?(GenericClassType)' \
    '  unless (inst.is_a?(NonGenericClassType) || inst.is_a?(NonGenericModuleType) || inst.is_a?(EnumType) || inst.is_a?(TraitType) || inst.is_a?(GenericClassType)) && !inst.is_a?(NilType)' -- \
    closure_run_mutation_check pipeline_typeof_value || status=1
else
  host_limited "selfhost_pipeline: pipeline_typeof_value's run checks need a host that runs the program it builds"
fi
# Two overloads an alias makes equal (`alias AB = A | B` over two subclasses of Ty is `Ty+`, beside `def g(x : Ty)`): hosted
# keeps only the later def; the port compares the restrictions once the alias resolves, as hosted does, and prints the same.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_alias_overload_merged; then
    echo "  pipeline_alias_overload_merged runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_alias_overload_merged.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_alias_overload_merged does not run as hosted's"
    status=1
  fi
else
  host_limited "selfhost_pipeline: pipeline_alias_overload_merged's run check needs a host that runs the program it builds"
fi
TYPEOF_UNION_REFUSED="doesn't have a metaclass"
prove_mutation "a union has a metaclass" \
  "$REPO/src/compiler/semantic/type_nodes.iyi" '  if type.is_a?(UnionType)' '  if false' -- \
  builds_mutation_check pipeline_typeof_value "$TYPEOF_UNION_REFUSED" || status=1
# Typed as the union itself, the alias's value is passed where its metaclass's id is expected; the IR verifier refuses it.
prove_mutation "an alias of a union names the union's metaclass in an expression" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    elsif @in_type_args == 0 && (t.is_a?(GenericInstanceType) || t.is_a?(UnionType)) && (meta = type_node_metaclass(t))' \
  '    elsif @in_type_args == 0 && t.is_a?(GenericInstanceType) && (meta = type_node_metaclass(t))' -- \
  builds_mutation_check pipeline_typeof_value "the IR verifier refused the module" || status=1
# Typed as the virtual type itself, `AW` (Square | Circle, merged to Shape+) has no type id of its own.
prove_mutation "an alias of a virtual type names its base's metaclass in an expression" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    elsif @in_type_args == 0 && t.is_a?(VirtualType) && (meta = type_node_metaclass(t.as(VirtualType).base_type))' \
  '    elsif false && t.is_a?(VirtualType) && (meta = type_node_metaclass(t.as(VirtualType).base_type))' -- \
  builds_mutation_check pipeline_typeof_value "called type_id for Shape+" || status=1

# The shapes where hosted's union metaclass (a GenericClassInstanceMetaclassType) behaves unlike a port metaclass and
# the port does not follow are refused by name. `.new` on it and on Nil, and a slot of the type `Class`, are refused with hosted's sentences. Each
# mutation below accepts one again: the port then builds a program whose output or acceptance differs from hosted's.
for refused in "pipeline_typeof_union_widen:can't use Class as the type of instance variable '@t' of Holder" \
               "pipeline_typeof_union_new_broken:can't create instance of a union type" \
               "pipeline_nil_new_broken:undefined method 'new' for Nil.class" \
               "pipeline_virtual_new_module_refused:wrong number of arguments for 'Kid#initialize' (given 0, expected 1)" \
               "pipeline_bare_class_method_self_refused:whose return type names self" \
               "pipeline_bare_class_method_self_class_refused:whose return type names self" \
               "pipeline_bare_class_method_allocate_refused:can't create instance of generic class Box(T) without specifying its type vars" \
               "pipeline_bare_class_method_self_allocate_refused:can't create instance of generic class Box(T) without specifying its type vars" \
               "pipeline_ivar_bare_call_refused:can't infer the type of instance variable '@b' of K" \
               "pipeline_ivar_bare_call_annotated_refused:can't infer the type of instance variable '@b' of K" \
               "pipeline_ivar_bare_new_refused:can't infer the type of instance variable '@b' of K" \
               "pipeline_cvar_bare_call_refused:can't infer the type of class variable '@@b' of K" \
               "pipeline_ivar_bare_array_refused:can't infer the type of instance variable '@b' of K" \
               "pipeline_ivar_bare_var_refused:can't infer the type of instance variable '@b' of K"; do
  stem=${refused%%:*} text=${refused#*:}
  if port_refuses_fixture "$WORK/tool$EXE" "$stem" "$text"; then
    echo "  $stem refused by name: $text"
  else
    echo "  FAIL: the port did not refuse $stem with '$text'"
    status=1
  fi
done
for broken in pipeline_typeof_union_new_broken:"can't create instance of a union type" \
              pipeline_nil_new_broken:"undefined method 'new' for Nil.class"; do
  stem=${broken%%:*} text=${broken#*:}
  if gate_run "$IYI" build -o "$WORK_NATIVE/$stem.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$stem.iyi" > "$WORK/$stem.hosted" 2>&1 ||
     ! grep -Fq -- "$text" "$WORK/$stem.hosted"; then
    echo "  FAIL: hosted did not refuse $stem with '$text'"
    status=1
  fi
done
# The shapes of a union's metaclass and of a generic module instance's metaclass that hosted runs, and the port runs as
# hosted's (train13): a union metaclass as a member of a union, a generic module instance's metaclass passed as self,
# a metaclass downcast, a type variable bound to a union read as a value, and a union metaclass against each written
# restriction (hosted GenericClassInstanceMetaclassType#restrict). Each mutation below changes one rule: the port then
# refuses the fixture by name or prints what hosted does not.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for fixture in pipeline_union_metaclass_value pipeline_module_metaclass pipeline_metaclass_downcast \
                 pipeline_union_type_var pipeline_union_metaclass_restrict pipeline_union_metaclass_holder \
                 pipeline_typeof_union_isa pipeline_typeof_union_restriction pipeline_union_metaclass_leaf_store; do
    if closure_run_check "$WORK/tool$EXE" "$fixture"; then
      echo "  $fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$fixture.runcheck.typed.out" | cut -c1-90)"
    else
      echo "  FAIL: $fixture does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a union's metaclass is not stored as a member of a union that holds it" \
    "$REPO/src/compiler/lower/cast.iyi" \
    $'  return if to.is_a?(UnionType) && to.as(UnionType).union_types.any? { |member| TypeIndirection.one_form?(member, from) }\n' '' -- \
    builds_mutation_check pipeline_union_metaclass_value "store of the union metaclass" || status=1
  prove_mutation "a union's metaclass is restricted by the common descendent, not hosted's Type#restrict" \
    "$REPO/src/compiler/types/restrictions.iyi" \
    $'    if type.is_a?(UnionMetaclassType)\n      return union_metaclass_restricted' $'    if false\n      return union_metaclass_restricted' -- \
    closure_run_mutation_check pipeline_union_metaclass_value || status=1
  prove_mutation "a generic module instance's metaclass is not passed as self" \
    "$REPO/src/compiler/types/types.iyi" \
    'type.is_a?(GenericClassInstanceMetaclassType) || type.is_a?(GenericModuleInstanceMetaclassType) || type.is_a?(UnionMetaclassType)' \
    'type.is_a?(GenericClassInstanceMetaclassType) || type.is_a?(UnionMetaclassType)' -- \
    builds_mutation_check pipeline_module_metaclass "a class method call on Mo(Int32).class" || status=1
  prove_mutation "two generic metaclasses meet by their instances" \
    "$REPO/src/compiler/types/intersect.iyi" \
    'if generic_metaclass?(t1) && !generic_metaclass?(t2) && (t2.is_a?(MetaclassType)' 'if generic_metaclass?(t1) && (t2.is_a?(MetaclassType)' -- \
    closure_run_mutation_check pipeline_module_metaclass || status=1
  prove_mutation "a generic module instance's metaclass has no class methods of its own" \
    "$REPO/src/compiler/types/types.iyi" \
    'generic_instance_type.generic_type.as(ModuleType).metaclass.defs' 'Hash(String, Array(Def)).new' -- \
    closure_run_mutation_check pipeline_module_metaclass || status=1
  prove_mutation "the match of a call on a generic module's metaclass is remembered past the instances that include the module" \
    "$REPO/src/compiler/semantic/call_memo.iyi" \
    '      if (asked.clock < 0 || asked.clock == clock) && asked.answers?' '      if asked.answers?' -- \
    closure_run_mutation_check pipeline_module_metaclass || status=1
  prove_mutation "a downcast from a metaclass is refused" \
    "$REPO/src/compiler/lower/cast.iyi" \
    'if from_type.is_a?(MetaclassType) || from_type.is_a?(VirtualMetaclassType)' 'if false' -- \
    builds_mutation_check pipeline_metaclass_downcast "downcast Base+.class to Foo.class" || status=1
  prove_mutation "a metaclass restriction takes a union's metaclass whatever its instance restricts to" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    $'    return RestrictResult.matched(arg_type) if restricted.as(Type) == instance\n' $'    return RestrictResult.matched(arg_type)\n' -- \
    closure_run_mutation_check pipeline_union_metaclass_restrict || status=1
  prove_mutation "only Class takes a union's metaclass as a path" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    ' || name == "Class" || name == "Value" || name == "Object"' ' || name == "Class"' -- \
    closure_run_mutation_check pipeline_union_metaclass_restrict || status=1
  prove_mutation "a restriction that is the union metaclass's own type does not take it" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    'allowed.as(Type) == arg_type || name == "Class"' 'name == "Class"' -- \
    builds_mutation_check pipeline_union_metaclass_restrict "no overload matches 'Pointer((Int32 | String).class)#[]='" || status=1
  prove_mutation "a written metaclass takes a union's metaclass as any other" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    $'    if node.is_a?(Metaclass)\n      return ArgRestriction.restrict_metaclass(ts, scope, node.as(Metaclass), arg_type, owner, free, bound, self_type)\n    end\n    if node.is_a?(Union)\n      taken' \
    $'    if node.is_a?(Union)\n      taken' -- \
    builds_mutation_check pipeline_typeof_union_restriction "against the restriction Union.class is not ported" || status=1
  prove_mutation "a union restriction takes a union's metaclass only through Class, Value and Object" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    'member == arg_type || (n = member.full_name) == "Class"' '(n = member.full_name) == "Class"' -- \
    closure_run_mutation_check pipeline_union_metaclass_holder || status=1
  prove_mutation "a holder union's metaclass member is not restricted by Value and Object" \
    "$REPO/src/compiler/types/restrictions.iyi" \
    'return type if name == "Class" || name == "Value" || name == "Object"' 'return type if name == "Class"' -- \
    closure_run_mutation_check pipeline_union_metaclass_holder || status=1
  prove_mutation "a dispatch arm on a union's metaclass held by a union is a plain metaclass call" \
    "$REPO/src/compiler/lower/call.iyi" \
    'arm.receiver.is_a?(MetaclassType) && !TypeQueries.passed_metaclass?(arm.receiver)' 'arm.receiver.is_a?(MetaclassType) && true' -- \
    builds_mutation_check pipeline_union_metaclass_holder "BUG: no metaclass for (Int32 | String)" || status=1
  prove_mutation "is_a?(Class) holds for a union's metaclass" \
    "$REPO/src/compiler/types/intersect.iyi" \
    'return t1 if t1 == t2 || t2 == union_class' 'return t1 if t1 == t2 || t2 == union_class || TypeQueries.class_itself?(t2)' -- \
    closure_run_mutation_check pipeline_typeof_union_isa || status=1
  prove_mutation "a type variable bound to a union has no metaclass" \
    "$REPO/src/compiler/semantic/type_nodes.iyi" \
    '    return type.as(UnionType).metaclass' '    return nil' -- \
    builds_mutation_check pipeline_union_type_var "(Int32 | String) doesn't have a metaclass" || status=1
  prove_mutation "a union's metaclass over a class with no subclass is held as virtual" \
    "$REPO/src/compiler/types/types.iyi" \
    '      return type.as(UnionMetaclassType).instance_type.as(UnionType).union_types.any? { |member| virtual_type(member).object_id != member.object_id }' \
    '      return type.as(UnionMetaclassType).instance_type.as(UnionType).union_types.any? { |member| true }' -- \
    closure_run_refusal_check pipeline_union_metaclass_leaf_store || status=1
  prove_mutation "a generic class's instance metaclass is held as a virtual one though it has no subclass" \
    "$REPO/src/compiler/types/types.iyi" \
    '      return virtual_type(instance).object_id != instance.object_id' '      return true' -- \
    closure_run_refusal_check pipeline_union_metaclass_leaf_store || status=1
else
  host_limited "selfhost_pipeline: the union metaclass run checks need a host that runs the program it builds"
fi
# A metaclass whose instance has a virtual type of its own (a class with subclasses, a generic class that has any) is held by
# hosted as the virtual metaclass, so a type variable naming it, `Array(T)`'s and `Hash`'s and `Pointer(T)`'s, restricts
# nothing to it: `[t, 1, t]` for a union's metaclass `t` over such a class is "expected (Foo | Nil).class, not
# (Foo | Nil).class", and `[GB(Int32)]` for a generic with a subclass is the same. The port refused neither and built
# a program hosted refuses. The leaf shapes hosted takes are the run check pipeline_union_metaclass_leaf_store above.
for pair in "union_metaclass_virtual_store:expected argument #2 to 'Pointer((Foo | Nil).class | Int32)#[]=' to be ((Foo | Nil).class | Int32), not (Foo | Nil).class" \
            "union_metaclass_virtual_union:expected argument #2 to 'Pointer((Foo | Nil).class | Int32)#[]=' to be ((Foo | Nil).class | Int32), not ((Foo | Nil).class | Int32)" \
            "generic_metaclass_virtual_store:expected argument #2 to 'Pointer(GB(Int32).class | Int32)#[]=' to be (GB(Int32).class | Int32), not GB(Int32).class" \
            "generic_metaclass_virtual_single:expected argument #2 to 'Pointer(GB(Int32).class)#[]=' to be GB(Int32).class, not GB(Int32).class"; do
  bad="pipeline_${pair%%:*}_broken"
  expected="${pair#*:}"
  if gate_run "$IYI" build -o "$WORK_NATIVE/$bad.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$bad.iyi" > "$WORK/$bad.hosted" 2>&1 ||
     ! grep -Fq -- "$expected" "$WORK/$bad.hosted"; then
    echo "  FAIL: hosted did not refuse $bad with '$expected'"
    status=1
  elif port_refuses_fixture "$WORK/tool$EXE" "$bad" "$expected"; then
    echo "  $bad refused by hosted and native: $expected"
  else
    echo "  FAIL: the port did not refuse $bad with '$expected'"
    status=1
  fi
done
prove_mutation "a union's metaclass held by a type variable is taken though hosted holds it virtual" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '      if TypeQueries.virtualizing_metaclass?(arg_type) && TypeRestrictions.names_metaclass?(arg_type, allowed.as(Type))' \
  '      if false' -- \
  refuses_with_mutation_check pipeline_union_metaclass_virtual_store_broken "expected argument #2 to 'Pointer((Foo | Nil).class | Int32)#[]='" || status=1
prove_mutation "a union holding a union's metaclass takes it member by member" \
  "$REPO/src/compiler/types/restrictions.iyi" \
  '    return nil if TypeQueries.virtualizing_metaclass?(type) && names_metaclass?(type, restriction) && !restriction.is_a?(UnionType)' '    nil' -- \
  refuses_with_mutation_check pipeline_union_metaclass_virtual_union_broken "expected argument #2 to 'Pointer((Foo | Nil).class | Int32)#[]='" || status=1
prove_mutation "a union holding a metaclass hosted holds as virtual is taken by itself" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '      return arg if arg == allowed && !TypeQueries.virtualizing_any?(arg)' '      return arg if arg == allowed' -- \
  refuses_with_mutation_check pipeline_union_metaclass_virtual_union_broken "expected argument #2 to 'Pointer((Foo | Nil).class | Int32)#[]='" || status=1
prove_mutation "a generic instance's metaclass is restricted to itself though hosted holds it virtual" \
  "$REPO/src/compiler/types/restrictions.iyi" \
  '    if type.is_a?(GenericClassInstanceMetaclassType) && TypeQueries.virtualizing_metaclass?(type)' '    if false' -- \
  refuses_with_mutation_check pipeline_generic_metaclass_virtual_store_broken "expected argument #2 to 'Pointer(GB(Int32).class | Int32)#[]='" || status=1
prove_mutation "a virtual metaclass is taken for the metaclass of the generic instance it stands for" \
  "$REPO/src/compiler/types/restrictions.iyi" \
  '    if restriction.is_a?(VirtualMetaclassType) && type.is_a?(GenericClassInstanceMetaclassType)' '    if false' -- \
  refuses_with_mutation_check pipeline_generic_metaclass_virtual_single_broken "expected argument #2 to 'Pointer(GB(Int32).class)#[]='" || status=1
prove_mutation "a store of such a metaclass is refused as no overload taking the argument" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          virtual_gap = TypeRestrictions.virtual_gap?(arg_t, exp_t)' '          virtual_gap = false' -- \
  refuses_with_mutation_check pipeline_union_metaclass_virtual_store_broken "expected argument #2 to 'Pointer((Foo | Nil).class | Int32)#[]='" || status=1
prove_mutation "a union metaclass over a class that has a subclass is held as a plain one" \
  "$REPO/src/compiler/types/types.iyi" \
  '      return type.as(UnionMetaclassType).instance_type.as(UnionType).union_types.any? { |member| virtual_type(member).object_id != member.object_id }' \
  '      return false' -- \
  refuses_with_mutation_check pipeline_union_metaclass_virtual_store_broken "expected argument #2 to 'Pointer((Foo | Nil).class | Int32)#[]='" || status=1
# A union's metaclass passed as a named argument to a parameter written as a metaclass is restricted by the written metaclass's own
# rule, as a positional argument is (method_lookup.cr:372): `Object.class` takes it, and the fallback overload is never reached.
# A written `Union(A, B)` takes it as `A | B` does. (No proof for the named path's own union-metaclass arm: without it the
# argument is restricted by the parameter's resolved type, which answers every restriction here alike.)
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_typeof_union_named_restriction; then
    echo "  pipeline_typeof_union_named_restriction runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_typeof_union_named_restriction.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_typeof_union_named_restriction does not run as hosted's"
    status=1
  fi
  prove_mutation "a written Union(A, B) is not taken as A | B against a union's metaclass" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    '    if node.is_a?(Generic) && (union = ArgRestriction.written_union?(node.as(Generic)))
      return ArgRestriction.restrict_union_metaclass(ts, scope, union, arg_type, owner, free, bound, self_type)' '    if false
      return ArgRestriction.restrict_union_metaclass(ts, scope, node, arg_type, owner, free, bound, self_type)' -- \
    closure_run_mutation_check pipeline_typeof_union_named_restriction || status=1
else
  host_limited "selfhost_pipeline: the run check of pipeline_typeof_union_named_restriction needs a host that runs the programs it builds"
fi
prove_mutation "new on a union's metaclass is refused" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          return refuse(node, "can'"'"'t create instance of a union type") if instance.is_a?(UnionType)' '          nil' -- \
  after_typing_mutation_check pipeline_typeof_union_new_broken "can't create instance of a union type" || status=1
prove_mutation "new on Nil is refused" \
  "$REPO/src/compiler/semantic/new.iyi" \
  '"NamedTuple", "Nil", "Bool"' '"NamedTuple", "Bool"' -- \
  after_typing_mutation_check pipeline_nil_new_broken "undefined method 'new' for Nil.class" || status=1
# A class method a generic class writes, called through its bare name, has the uninstantiated generic as its self (hosted
# refuses a declared `self` return and an `allocate`, which the instance the call infers would otherwise satisfy).
for stem in pipeline_bare_class_method_self_refused pipeline_bare_class_method_self_class_refused \
            pipeline_bare_class_method_allocate_refused pipeline_bare_class_method_self_allocate_refused; do
  if gate_run "$IYI" build -o "$WORK_NATIVE/$stem.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$stem.iyi" > "$WORK/$stem.hosted" 2>&1; then
    echo "  FAIL: hosted builds $stem"
    status=1
  fi
done
bare_class_method_refusals() {
  build_tool "$TOOL_SRC" "$WORK/bare_class_method_tool" || return 2
  local rc=0
  port_refuses_fixture "$WORK/bare_class_method_tool$EXE" pipeline_bare_class_method_self_refused "whose return type names self" || rc=1
  port_refuses_fixture "$WORK/bare_class_method_tool$EXE" pipeline_bare_class_method_self_class_refused "whose return type names self" || rc=1
  port_refuses_fixture "$WORK/bare_class_method_tool$EXE" pipeline_bare_class_method_allocate_refused "without specifying its type vars" || rc=1
  port_refuses_fixture "$WORK/bare_class_method_tool$EXE" pipeline_bare_class_method_self_allocate_refused "without specifying its type vars" || rc=1
  return $rc
}
# A variable assigned only a call through the uninstantiated generic's name has no guess in hosted, which refuses it.
for stem in pipeline_ivar_bare_call_refused pipeline_ivar_bare_call_annotated_refused pipeline_ivar_bare_new_refused \
            pipeline_cvar_bare_call_refused pipeline_ivar_bare_array_refused pipeline_ivar_bare_var_refused; do
  if gate_run "$IYI" build -o "$WORK_NATIVE/$stem.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$stem.iyi" > "$WORK/$stem.hosted" 2>&1 ||
     ! grep -Fq -- "can't infer the type of" "$WORK/$stem.hosted"; then
    echo "  FAIL: hosted did not refuse $stem with \"can't infer the type of\""
    status=1
  fi
done
bare_variable_refusals() {
  build_tool "$TOOL_SRC" "$WORK/bare_variable_tool" || return 2
  local rc=0
  port_refuses_fixture "$WORK/bare_variable_tool$EXE" pipeline_ivar_bare_call_refused "can't infer the type of instance variable '@b' of K" || rc=1
  port_refuses_fixture "$WORK/bare_variable_tool$EXE" pipeline_ivar_bare_call_annotated_refused "can't infer the type of instance variable '@b' of K" || rc=1
  port_refuses_fixture "$WORK/bare_variable_tool$EXE" pipeline_ivar_bare_new_refused "can't infer the type of instance variable '@b' of K" || rc=1
  port_refuses_fixture "$WORK/bare_variable_tool$EXE" pipeline_cvar_bare_call_refused "can't infer the type of class variable '@@b' of K" || rc=1
  port_refuses_fixture "$WORK/bare_variable_tool$EXE" pipeline_ivar_bare_array_refused "can't infer the type of instance variable '@b' of K" || rc=1
  port_refuses_fixture "$WORK/bare_variable_tool$EXE" pipeline_ivar_bare_var_refused "can't infer the type of instance variable '@b' of K" || rc=1
  return $rc
}
prove_mutation "an instance variable assigned only a call no guess reads is declared by the assignment" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '      add_ivar_guess(name, type, target.location)
    else
      @og.ivar_unguessed << name unless @og.ivar_unguessed.includes?(name)
' \
  '      add_ivar_guess(name, type, target.location)
    else
      add_ivar_guess(name, @program.nil_type, target.location)
' -- \
  bare_variable_refusals || status=1
prove_mutation "a name that is no argument of the scanned def is guessed" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '      if @block_param == name && @args.has_key?(name)
        return type_node_system(@program).instances.proc_of([] of Type, @program.types["Void"])
      end
      return nil
' \
  '      if @block_param == name && @args.has_key?(name)
        return type_node_system(@program).instances.proc_of([] of Type, @program.types["Void"])
      end
      return @args.has_key?(name) ? nil : @program.nil_type
' -- \
  bare_variable_refusals || status=1
prove_mutation "an array literal of unguessed elements is guessed" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '    element = guess_elements(literal.elements)
    element ? instance_of(@program.types["Array"], [element] of Type) : nil
' \
  '    element = guess_elements(literal.elements)
    element ? instance_of(@program.types["Array"], [element] of Type) : @program.nil_type
' -- \
  bare_variable_refusals || status=1
prove_mutation "a new without receiver in a class method of the bare generic is guessed" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '        made = @type_override_instance || (current.is_a?(NonGenericClassType) ? current : nil)' \
  '        made = @type_override_instance || current' -- \
  bare_variable_refusals || status=1
prove_mutation "a new on the bare generic's name is guessed" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '    return nil if found.is_a?(GenericClassType) || found.is_a?(GenericModuleType)
' \
  '    nil
' -- \
  bare_variable_refusals || status=1
prove_mutation "an unbound declared return of a class method of the bare generic is a guess" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '      return nil if guessed && !obj.is_a?(Generic) && TypeQueries.unbound?(guessed)
' \
  '      nil
' -- \
  bare_variable_refusals || status=1
# Programs hosted builds that the port refused, each run against hosted's:
# - the words of a `%w`, a `%W` and a `%i` literal,
# - a `/` that divides where the port read a regex literal,
# - instance variables guessed from a hash, a range, a constant, a branch or a class method's body,
# - a constant whose value is an operator on floats or calls,
# - a class variable read through a virtual self (each class has its own copy) or that holds a proc or a large value,
# - a literal that names a generic class or splats a tuple into a tuple.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for stem in pipeline_percent_words pipeline_regex_slash pipeline_ivar_guess pipeline_const_operator pipeline_class_var_virtual pipeline_class_var_values pipeline_generic_literals; do
    if closure_run_check "$WORK/tool$EXE" "$stem"; then
      echo "  $stem runs as hosted's"
    else
      echo "  FAIL: $stem does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a class variable a virtual self reads is the copy of the class above" "$REPO/src/compiler/lower/class_var.iyi" \
    '    return virtual_class_var_pointer(low, cvar, virtual.as(Type))' '    nil' -- \
    closure_run_mutation_check pipeline_class_var_virtual || status=1
  prove_mutation "every class a virtual self may be reads the copy of the class above" "$REPO/src/compiler/lower/class_var.iyi" \
    '    context = LowerContext.new(fn, ft, owner, LowerVars.new)' \
    '    context = LowerContext.new(fn, ft, base, LowerVars.new)' -- \
    closure_run_mutation_check pipeline_class_var_virtual || status=1
  prove_mutation "a slash after a call's name opens a regex literal" "$REPO/src/compiler/syntax/parser.iyi" \
    '        # `k.v/2` divides; after a space a `/` may open a regex argument.
        @wants_regex = false
' '' -- closure_run_refusal_check pipeline_regex_slash || status=1
  prove_mutation "a slash after an index opens a regex literal" "$REPO/src/compiler/syntax/parser.iyi" \
    '        end_location = token_end_location
        @wants_regex = false
        next_token

        if @token.type == TokenKind::OP_QUESTION' '        end_location = token_end_location
        next_token

        if @token.type == TokenKind::OP_QUESTION' -- closure_run_refusal_check pipeline_regex_slash || status=1
  prove_mutation "a hash literal gives an instance variable no type" "$REPO/src/compiler/semantic/instance_vars.iyi" \
    '      return guess_hash(node.as(HashLiteral))' '      return nil' -- closure_run_refusal_check pipeline_ivar_guess || status=1
  prove_mutation "one value for several instance variables gives them no type" "$REPO/src/compiler/semantic/instance_vars.iyi" \
    '      types = guessed.tuple_types if guessed.is_a?(TupleInstanceType)' '      nil' -- closure_run_refusal_check pipeline_ivar_guess || status=1
  prove_mutation "a constant gives an instance variable no type" "$REPO/src/compiler/semantic/instance_vars.iyi" \
    '      type = guess_type(const.value)' '      type = nil.as(Type?)' -- closure_run_refusal_check pipeline_ivar_guess || status=1
  prove_mutation "a branch's nil is left out of an instance variable's type" "$REPO/src/compiler/semantic/instance_vars.iyi" \
    '        merged = merge_guesses(merged, guess_type(otherwise))' '        nil' -- closure_run_refusal_check pipeline_ivar_guess || status=1
  prove_mutation "a literal that names a generic class calls it with no arguments" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      tree = @literal_expander.expand_named_array(node, name, name)' '      return nil' -- closure_run_refusal_check pipeline_generic_literals || status=1
  prove_mutation "a map literal that names a generic class calls it with no arguments" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      tree = @literal_expander.expand_hash(node.as(HashLiteral), name, true)' '      return nil' -- \
    closure_run_refusal_check pipeline_generic_literals || status=1
  prove_mutation "a word of a %w literal ends at each piece the lexer reads" "$REPO/src/compiler/syntax/parser.iyi" \
    '          pieces << Piece.new(@token.value, @token.line_number)
        elsif' '          elements << StringLiteral.new(@token.value)
        elsif' -- closure_run_refusal_check pipeline_percent_words || status=1
  prove_mutation "a %i literal is an array of strings" "$REPO/src/compiler/syntax/parser.iyi" \
    'Path.global("Symbol")' 'Path.global("String")' -- closure_run_refusal_check pipeline_percent_words || status=1
  prove_mutation "a splatted tuple gives a tuple literal its first member's value again" "$REPO/src/compiler/lower/lower.iyi" \
    '        values << to_lhs(low, aggregate_field(low, spread, from, i), member)' \
    '        values << to_lhs(low, aggregate_field(low, spread, from, 0), member)' -- closure_run_mutation_check pipeline_generic_literals || status=1
  prove_mutation "a class variable that holds a proc is refused" "$REPO/src/compiler/lower/class_var.iyi" \
    '  if cvar.type.is_a?(NilableProcType) || cvar.type.is_a?(ProcInstanceType)
    return' '  if cvar.type.is_a?(NilableProcType)
    return' -- closure_run_refusal_check pipeline_class_var_values || status=1
  prove_mutation "the class of a class value whose class has subclasses is unknown" "$REPO/src/compiler/types/unification.iyi" \
    '    if type.is_a?(VirtualMetaclassType) || type.is_a?(GenericClassInstanceMetaclassType)' \
    '    if type.is_a?(GenericClassInstanceMetaclassType)' -- closure_run_refusal_check pipeline_class_var_values || status=1
  prove_mutation "a constant initialised at run time keeps the zero of its global" "$REPO/src/compiler/lower/const.iyi" \
    '      global.initializer = ir.int? ? low.builder.const_int(ir, 0_i64) : (ir.float? ? low.builder.const_float(ir, 0.0) : low.builder.const_null(ir))
      assign(low, global, t, t, val)' '      global.initializer = ir.int? ? low.builder.const_int(ir, 0_i64) : (ir.float? ? low.builder.const_float(ir, 0.0) : low.builder.const_null(ir))' -- \
    closure_run_mutation_check pipeline_const_operator || status=1
else
  host_limited "selfhost_pipeline: the run checks of the programs hosted builds need a host that runs the programs it builds"
fi
# An instance variable assigned a block parameter, an argument with no restriction or default, or a call that takes a block
# has no guess in hosted, and one whose first assignment in an initialize is written in a block is refused
# (type_guess_visitor.cr guess_type(Var), guess_type_from_method; main_visitor.cr type_assign in an initialize).
IVAR_GUESS_ROWS=(
  "pipeline_ivar_block_param_refused:can't infer the type of instance variable '@v' of K"
  "pipeline_ivar_plain_arg_refused:can't infer the type of instance variable '@v' of K"
  "pipeline_ivar_block_call_refused:can't infer the type of instance variable '@v' of K"
  "pipeline_ivar_block_first_refused:instance variable '@v' of K must be Int32, not Nil"
  "pipeline_ivar_if_first_refused:instance variable '@v' of K must be Int32, not Nil"
  "pipeline_ivar_while_first_refused:instance variable '@v' of K must be String, not Nil"
  "pipeline_ivar_proc_first_refused:instance variable '@v' of K must be Int32, not Nil"
  "pipeline_ivar_and_first_refused:instance variable '@v' of K must be Int32, not Nil"
  "pipeline_ivar_double_splat_refused:can't infer the type of instance variable '@opts' of K"
)
for row in "${IVAR_GUESS_ROWS[@]}"; do
  stem=${row%%:*} text=${row#*:}
  if gate_run "$IYI" build -o "$WORK_NATIVE/$stem.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$stem.iyi" > "$WORK/$stem.hosted" 2>&1 ||
     ! grep -Fq -- "Error: $text" "$WORK/$stem.hosted"; then
    echo "  FAIL: hosted did not refuse $stem with \"$text\""
    status=1
  elif port_refuses_fixture "$WORK/tool$EXE" "$stem" "$text"; then
    echo "  $stem refused by hosted and native: $text"
  else
    echo "  FAIL: the port did not refuse $stem with \"$text\""
    status=1
  fi
done
ivar_guess_refusals() {
  build_tool "$TOOL_SRC" "$WORK/ivar_guess_tool" || return 2
  local rc=0 row
  for row in "$@"; do
    port_refuses_fixture "$WORK/ivar_guess_tool$EXE" "${row%%:*}" "${row#*:}" || rc=1
  done
  return $rc
}
# Two rules refuse a variable an initialize leaves without a value on some path: the first-assignment rule the proofs below
# mutate (block_first_ivar_assign?) and the flow rule (check_initialize_assign / check_initialize_end, hosted's own), whose
# refusal is refuse_ivar_nil. They refuse the same fixtures, so a mutant of the first one alone changes no verdict: this
# check switches the flow rule's refusal off in the mutated copy first (prove_mutation restores the proof's own copy).
ivar_first_refusals() {
  local file="$REPO/src/compiler/semantic/main_visitor.iyi"
  local rule='    refuse(node, nil_variable("instance variable '"'"'#{name}'"'"' of #{ivar_owner_label(scope_type, name)} must be #{ivar.type.to_s}, not Nil", reason, nodes))'
  grep -qF -- "$rule" "$file" || { echo "  INVALID MUTANT: the flow rule's refusal is not where the check switches it off" >&2; return 2; }
  mutation_with_line "$file" "$rule" "    nil" ivar_guess_refusals "$@"
}
prove_mutation "an argument with no restriction and no default is guessed" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '      if @block_param == name && @args.has_key?(name)
        return type_node_system(@program).instances.proc_of([] of Type, @program.types["Void"])
      end
      return nil
' \
  '      if @block_param == name && @args.has_key?(name)
        return type_node_system(@program).instances.proc_of([] of Type, @program.types["Void"])
      end
      return @args.has_key?(name) ? @program.nil_type : nil
' -- \
  ivar_guess_refusals "pipeline_ivar_plain_arg_refused:can't infer the type of instance variable '@v' of K" || status=1
prove_mutation "a call on an expression that takes a block is guessed" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '    return nil if node.block || node.block_arg
' \
  '    nil
' -- \
  ivar_guess_refusals "pipeline_ivar_block_call_refused:can't infer the type of instance variable '@v' of K" || status=1
prove_mutation "an instance variable written only in a branch of its initialize takes no Nil" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return ivar_branch_unassigned?(visitor, branch.then, name) || ivar_branch_unassigned?(visitor, branch.else, name)' \
  '    return false' -- \
  ivar_first_refusals "pipeline_ivar_if_first_refused:instance variable '@v' of K must be Int32, not Nil" || status=1
prove_mutation "an instance variable first assigned in a block of its initialize is read as a path of the body" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if @jump_block.nil? && @literal_def.nil?' \
  '    if true' -- \
  ivar_first_refusals "pipeline_ivar_block_first_refused:instance variable '@v' of K must be Int32, not Nil" || status=1
prove_mutation "an instance variable first assigned in a proc literal of its initialize takes no Nil" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    d = @literal_def.nil? ? @current_def : @literal_enclosing' \
  '    d = @current_def' -- \
  ivar_first_refusals "pipeline_ivar_proc_first_refused:instance variable '@v' of K must be Int32, not Nil" || status=1
prove_mutation "an instance variable written only in the right operand of && takes no Nil" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return !ivar_scan_exits?(visitor, right, name)' \
  '    return false' -- \
  ivar_first_refusals "pipeline_ivar_and_first_refused:instance variable '@v' of K must be Int32, not Nil" || status=1
prove_mutation "an unrestricted double splat assigned to an instance variable is guessed" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '    if (double = node.double_splat) && (written = double.restriction)
' \
  '    if double = node.double_splat
      written = double.restriction || DoubleSplat.new(Path.new("Nil"))
' -- \
  ivar_guess_refusals "pipeline_ivar_double_splat_refused:can't infer the type of instance variable '@opts' of K" || status=1
prove_mutation "an instance variable written only in a loop of its initialize takes no Nil" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return !ivar_scan_found?(visitor, cond, name) && !cond.is_a?(BoolLiteral)' \
  '    return false' -- \
  ivar_first_refusals "pipeline_ivar_while_first_refused:instance variable '@v' of K must be String, not Nil" || status=1
# What every path of an initialize assigns takes no Nil: hosted builds it, and so does the port.
if ! gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_ivar_flow_accepted.hosted$EXE" \
     "$REPO_NATIVE/bench/fixtures/pipeline_ivar_flow_accepted.iyi" > "$WORK/pipeline_ivar_flow_accepted.hosted" 2>&1; then
  echo "  FAIL: hosted did not build pipeline_ivar_flow_accepted"
  cat "$WORK/pipeline_ivar_flow_accepted.hosted"
  status=1
elif port_builds_fixture "$WORK/tool$EXE" pipeline_ivar_flow_accepted "must be Int32, not Nil"; then
  echo "  pipeline_ivar_flow_accepted built by hosted and native"
else
  echo "  FAIL: the port did not build pipeline_ivar_flow_accepted"
  status=1
fi
# A variable assigned a proc literal that holds `self` is nilable to hosted, and takes no refusal.
if ! gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_ivar_self_met_accepted.hosted$EXE" \
     "$REPO_NATIVE/bench/fixtures/pipeline_ivar_self_met_accepted.iyi" > "$WORK/pipeline_ivar_self_met_accepted.hosted" 2>&1; then
  echo "  FAIL: hosted did not build pipeline_ivar_self_met_accepted"
  cat "$WORK/pipeline_ivar_self_met_accepted.hosted"
  status=1
elif port_builds_fixture "$WORK/tool$EXE" pipeline_ivar_self_met_accepted "must be K, not Nil"; then
  echo "  pipeline_ivar_self_met_accepted built by hosted and native"
else
  echo "  FAIL: the port did not build pipeline_ivar_self_met_accepted"
  status=1
fi
# A block parameter stored in an instance variable has a guess in hosted, a written or an unrestricted one.
if ! gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_ivar_block_arg_accepted.hosted$EXE" \
     "$REPO_NATIVE/bench/fixtures/pipeline_ivar_block_arg_accepted.iyi" > "$WORK/pipeline_ivar_block_arg_accepted.hosted" 2>&1; then
  echo "  FAIL: hosted did not build pipeline_ivar_block_arg_accepted"
  cat "$WORK/pipeline_ivar_block_arg_accepted.hosted"
  status=1
elif port_builds_fixture "$WORK/tool$EXE" pipeline_ivar_block_arg_accepted "can't infer the type of instance variable"; then
  echo "  pipeline_ivar_block_arg_accepted built by hosted and native"
else
  echo "  FAIL: the port did not build pipeline_ivar_block_arg_accepted"
  status=1
fi
prove_mutation "a block parameter assigned to an instance variable is no argument of the def" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '      @args[block_param.name] = block_param.restriction' \
  '      nil' -- \
  builds_mutation_check pipeline_ivar_block_arg_accepted "can't infer the type of instance variable" || status=1
# A class-body initializer keeps a variable from being bound Nil.
if ! gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_ivar_initializer_accepted.hosted$EXE" \
     "$REPO_NATIVE/bench/fixtures/pipeline_ivar_initializer_accepted.iyi" > "$WORK/pipeline_ivar_initializer_accepted.hosted" 2>&1; then
  echo "  FAIL: hosted did not build pipeline_ivar_initializer_accepted"
  cat "$WORK/pipeline_ivar_initializer_accepted.hosted"
  status=1
elif port_builds_fixture "$WORK/tool$EXE" pipeline_ivar_initializer_accepted "must be Int32, not Nil"; then
  echo "  pipeline_ivar_initializer_accepted built by hosted and native"
else
  echo "  FAIL: the port did not build pipeline_ivar_initializer_accepted"
  status=1
fi
prove_mutation "a guessed instance variable with a class-body initializer has none" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '    og.owner.instance_vars[name] = MetaTypeVar.new(name, type, og.initializers[name]?, guess.location)' \
  '    og.owner.instance_vars[name] = MetaTypeVar.new(name, type, nil, guess.location)' -- \
  builds_mutation_check pipeline_ivar_initializer_accepted "must be Int32, not Nil" || status=1
prove_mutation "a generic's instance takes no initializer of the variable it copies" "$REPO/src/compiler/types/types.iyi" \
  'mv = MetaTypeVar.new(name, TypeQueries.declared_type(source_type, @type_vars), source.initializer)' \
  'mv = MetaTypeVar.new(name, TypeQueries.declared_type(source_type, @type_vars))' -- \
  builds_mutation_check pipeline_ivar_initializer_accepted "must be Int32, not Nil" || status=1
# A previous_def in an initialize assigns the instance variables.
if ! gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_ivar_previous_def_accepted.hosted$EXE" \
     "$REPO_NATIVE/bench/fixtures/pipeline_ivar_previous_def_accepted.iyi" > "$WORK/pipeline_ivar_previous_def_accepted.hosted" 2>&1; then
  echo "  FAIL: hosted did not build pipeline_ivar_previous_def_accepted"
  cat "$WORK/pipeline_ivar_previous_def_accepted.hosted"
  status=1
elif port_builds_fixture "$WORK/tool$EXE" pipeline_ivar_previous_def_accepted "must be Int32, not Nil"; then
  echo "  pipeline_ivar_previous_def_accepted built by hosted and native"
else
  echo "  FAIL: the port did not build pipeline_ivar_previous_def_accepted"
  status=1
fi
prove_mutation "a previous_def of an initialize assigns no instance variable" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if node.is_a?(Call) && node.as(Call).obj.nil? && (node.as(Call).super? || node.as(Call).previous_def?)' \
  '    if node.is_a?(Call) && node.as(Call).obj.nil? && (node.as(Call).super? && false)' -- \
  builds_mutation_check pipeline_ivar_previous_def_accepted "must be Int32, not Nil" || status=1
prove_mutation "a sequence of an initialize leaves a variable unassigned when one statement does" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return node.as(Expressions).expressions.all? { |child| ivar_path_unassigned?(visitor, child, name) }' \
  '    return node.as(Expressions).expressions.any? { |child| ivar_path_unassigned?(visitor, child, name) }' -- \
  builds_mutation_check pipeline_ivar_flow_accepted ", not Nil" || status=1
prove_mutation "a declared self of a bare-called class method is typed as the instance" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          if (declared = target_def.return_type) && written_self_type?(declared)' '          if false && (declared = target_def.return_type) && written_self_type?(declared)' -- \
  bare_class_method_refusals || status=1
prove_mutation "an allocate on a bare generic scope allocates an instance" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'          if instance.is_a?(GenericClassType)\n            # Hosted call.cr bubbling_exception' $'          if false\n            # Hosted call.cr bubbling_exception' -- \
  bare_class_method_refusals || status=1
# Proc literals inside proc literals (hosted codegen_fun's closure_parent_context, fun.cr:508-517; malloc_closure's
# parent slot, codegen.cr:2715-2730) and a closure over a primitive self (malloc_closure stores the value, setup_closure_vars
# loads it): pipeline_nested_proc reads and writes an outer literal's and the def's locals and arguments through each
# context's parent, and self through the chain; the closure fixtures once refused run as hosted's too.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for np in pipeline_nested_proc closure_self_refuse_nested closure_self_refuse_primitive closure_refuse_nested_in_defer; do
    if closure_run_check "$WORK/tool$EXE" "$np"; then
      echo "  $np runs as hosted's: $(tr '\n' ' ' < "$WORK/$np.runcheck.typed.out" | cut -c1-120)"
    else
      echo "  FAIL: $np does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a closure over a primitive self stores its value" \
    "$REPO/src/compiler/lower/closure.iyi" \
    '  return held if primitive_kind(st) != "" && !low.typer.passed_indirectly?(st)' '  nil' -- \
    builds_mutation_check pipeline_nested_proc "closure over self of Int32" || status=1
  # An enum, Nil and a Proc are not passed by value in hosted either, so a closure over their self stores and loads the
  # value as for a primitive (hosted malloc_closure, codegen.cr:2661-2668; setup_closure_vars, fun.cr:945-946):
  # pipeline_closure_self_enum (an enum and a flags enum, one literal inside another), _nil and _proc run as hosted's.
  for cs in pipeline_closure_self_enum pipeline_closure_self_nil pipeline_closure_self_proc; do
    if closure_run_check "$WORK/tool$EXE" "$cs"; then
      echo "  $cs runs as hosted's: $(tr '\n' ' ' < "$WORK/$cs.runcheck.typed.out" | cut -c1-120)"
    else
      echo "  FAIL: $cs does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a closure over an enum's self stores its value" \
    "$REPO/src/compiler/lower/closure.iyi" \
    '  if (st.is_a?(EnumType) || st.is_a?(NilType)' '  if (false || st.is_a?(NilType)' -- \
    builds_mutation_check pipeline_closure_self_enum "closure over self of Color" || status=1
  prove_mutation "a closure over Nil's self stores its value" \
    "$REPO/src/compiler/lower/closure.iyi" \
    '|| st.is_a?(NilType) ||' '|| false ||' -- \
    builds_mutation_check pipeline_closure_self_nil "closure over self of Nil" || status=1
  prove_mutation "a closure over a proc's self stores its value" \
    "$REPO/src/compiler/lower/closure.iyi" \
    '|| st.is_a?(ProcInstanceType))' '|| false)' -- \
    builds_mutation_check pipeline_closure_self_proc "closure over self of Proc(Int32)" || status=1
  # Without the parent the inner literal reaches no context holding the program's `x`.
  prove_mutation "a literal with locals of its own keeps its outer literal's context as parent" \
    "$REPO/src/compiler/lower/fun.iyi" \
    '      allocate_closure(low, own, parent)' '      allocate_closure(low, own)' -- \
    builds_mutation_check pipeline_nested_proc "variable x is read before it is assigned" || status=1
else
  host_limited "selfhost_pipeline: pipeline_nested_proc's run checks need a host that runs the programs it builds"
fi
# lower_decl_has_constant, lower_decl_required_module and lower_macro_nested call LibTop.__crystal_main from a `fun main`
# of their own: written for `--prelude empty`, where that is the top-level code. Under the default prelude hosted maps a
# fun of that name (and `__iyi_main`) to the program's own entry (External#mangled_name, the one `abi_name("main")`
# names), so `main` runs `__iyi_main` and the program ends on a signal, as hosted's build of it does (the iyi runtime's
# entry has not set the program up). The port builds it with the same call, not a link against the C name the prelude's
# program does not define (`undefined reference to __crystal_main`).
if [ "$CAN_RUN_ELF" -eq 1 ]; then
  # main_call_check TOOL STEM: 0 when TOOL builds bench/fixtures/STEM.iyi for this host under the default prelude and
  # the program ends as hosted's build of it does (the same status, the same stdout and stderr); 1 when the port refuses
  # the build or the runs differ; 2 when hosted does not build it or the port fails otherwise.
  main_call_check() {
    local out="$WORK/$2.maincall$EXE" rc=0 hosted="$WORK/$2.maincall.hosted$EXE"
    rm -f "$out"
    "$1" "$REPO_NATIVE/bench/fixtures/$2.iyi" -o "$(native_path "$out")" --pipeline typed --prelude --target "$OWN_TARGET" \
      > "$WORK/$2.maincall.log" 2>&1 || rc=$?
    if [ "$rc" -ne 0 ] || [ ! -f "$out" ]; then
      if [ "$rc" -eq 1 ] && grep -Fq -- "which is not in the C subset" "$WORK/$2.maincall.log"; then
        echo "  decisive: $2 is refused: $(grep -m1 -F -- 'which is not in the C subset' "$WORK/$2.maincall.log" | cut -c1-120)"
        return 1
      fi
      echo "  INVALID: the typed pipeline did not build $2 (exit $rc)" >&2
      cat "$WORK/$2.maincall.log" >&2
      return 2
    fi
    if [ ! -x "$hosted" ] && ! gate_run "$IYI" build -o "$(native_path "$hosted")" "$REPO_NATIVE/bench/fixtures/$2.iyi" > "$WORK/$2.maincall.hosted.log" 2>&1; then
      echo "  INVALID: the hosted compiler does not build $2" >&2
      cat "$WORK/$2.maincall.hosted.log" >&2
      return 2
    fi
    run_fixture "$out" "$2.maincall.typed" || :
    local tkind="$RUN_KIND" tstat="$RUN_STATUS"
    run_fixture "$hosted" "$2.maincall.hosted" || :
    MAIN_CALL_RUN="typed $tkind $tstat, hosted $RUN_KIND $RUN_STATUS"
    [ "$tkind" = "$RUN_KIND" ] && [ "$tstat" = "$RUN_STATUS" ] &&
      cmp -s "$WORK/$2.maincall.typed.out" "$WORK/$2.maincall.hosted.out" &&
      cmp -s "$WORK/$2.maincall.typed.err" "$WORK/$2.maincall.hosted.err"
  }
  main_call_mutation_check() {
    build_tool "$TOOL_SRC" "$WORK/main_call_tool" || return 2
    main_call_check "$WORK/main_call_tool$EXE" "$@"
  }
  for mc in lower_decl_has_constant lower_decl_required_module lower_macro_nested; do
    if main_call_check "$WORK/tool$EXE" "$mc"; then
      echo "  $mc: built under the default prelude and ends as hosted's does ($MAIN_CALL_RUN)"
    else
      echo "  FAIL: $mc does not build and end as hosted's does${MAIN_CALL_RUN:+ ($MAIN_CALL_RUN)}"
      status=1
    fi
  done
  prove_mutation "a call to the C name of the program's entry is the entry, as hosted's External#mangled_name" \
    "$REPO/src/compiler/lower/call.iyi" \
    '  callee = real == "__crystal_main" || real == "__iyi_main" ? abi_name(low, "main") : real' '  callee = real' -- \
    main_call_mutation_check lower_decl_has_constant || status=1
  prove_mutation "the entry is called by its C name \`__crystal_main\`, whichever prelude is loaded" \
    "$REPO/src/compiler/lower/call.iyi" \
    '  callee = real == "__crystal_main" || real == "__iyi_main" ?' '  callee = real == "__iyi_main" ?' -- \
    main_call_mutation_check lower_macro_nested || status=1
  # A program that calls a C function nothing defines goes to libc and the link fails, as hosted's does
  # (pipeline_link_undefined). The refusal names the undefined symbol (not the GNU-stack warning ld prints first, which
  # it once named instead), and the sentence names that symbol as the C name beyond the subset, not the runtime's first
  # undefined name, pthread_attr_init, which the subset defines.
  # port_link_refuses TOOL FIXTURE TEXT: 0 when TOOL, building FIXTURE for this host (no --probe-phase: the probe stops
  # before the link), refuses it with TEXT; 1 when it builds it or refuses it otherwise.
  port_link_refuses() {
    local rc=0
    rm -f "$WORK/$2.link$EXE"
    "$1" "$REPO_NATIVE/bench/fixtures/$2.iyi" -o "$WORK_NATIVE/$2.link$EXE" --pipeline typed --prelude --target "$OWN_TARGET" \
      > "$WORK/$2.link.log" 2>&1 || rc=$?
    [ "$rc" -eq 1 ] && [ ! -e "$WORK/$2.link$EXE" ] && grep -Fq -- "$3" "$WORK/$2.link.log" && return 0
    echo "decisive: $2 is not refused with: $3"
    return 1
  }
  port_link_mutation_check() {
    build_tool "$TOOL_SRC" "$WORK/port_link_tool" || return 2
    port_link_refuses "$WORK/port_link_tool$EXE" "$@"
  }
  LINK_UNDEFINED="undefined reference to \`iyi_no_such_c_function'"
  LINK_CALLS="the program calls iyi_no_such_c_function, which is not in the C subset"
  for text in "$LINK_UNDEFINED" "$LINK_CALLS"; do
    if port_link_refuses "$WORK/tool$EXE" pipeline_link_undefined "$text"; then
      echo "  pipeline_link_undefined: the libc link refusal says: $text"
    else
      echo "  FAIL: pipeline_link_undefined is not refused with: $text"
      cat "$WORK/pipeline_link_undefined.link.log"
      status=1
    fi
  done
  # Hosted links with mold or lld when one is on PATH (compiler.cr modern_linker_flag), and lld names the symbol its own way
  # (`undefined symbol: iyi_no_such_c_function`), where GNU ld says `undefined reference to`: either is the linker refusing it.
  if gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_link_undefined.hosted$EXE" "$REPO_NATIVE/bench/fixtures/pipeline_link_undefined.iyi" \
       > "$WORK/pipeline_link_undefined.hosted.log" 2>&1 ||
     ! grep -Fq -e "$LINK_UNDEFINED" -e "undefined symbol: iyi_no_such_c_function" "$WORK/pipeline_link_undefined.hosted.log"; then
    echo "  FAIL: hosted does not fail pipeline_link_undefined at its link with: $LINK_UNDEFINED"
    cat "$WORK/pipeline_link_undefined.hosted.log"
    status=1
  fi
  prove_mutation "a failed libc link names the linker's first line, a warning, not its error" \
    "$REPO/src/compiler/native/link/libc_link.iyi" \
    '    if line.includes?("undefined reference") ||' '    if false ||' -- \
    port_link_mutation_check pipeline_link_undefined "$LINK_UNDEFINED" || status=1
  prove_mutation "the name that sends a program to libc is the first undefined name, the runtime's pthread_attr_init" \
    "$REPO/src/compiler/native/driver.iyi" \
    '  names.each { |name| return name unless members.has_key?(name) }' '  names.each { |name| return name }' -- \
    port_link_mutation_check pipeline_link_undefined "$LINK_CALLS" || status=1
fi
# A captured block whose output names a free variable no argument binds inside a nilable or generic output
# (pipeline_block_free_nilable: `&block : Int32 -> R?` forall R, as std Mutex#wait_for and Iterator#compact_map
# write it) binds it from the block's type, as hosted does (call.cr 1345-1356). Parameters after a named splat take
# named arguments (pipeline_named_splat_tail). A def whose restriction names a private type is not probed, so an
# uncalled def or an unselected overload naming one builds (pipeline_private_restriction_unprobed; hosted
# definition_typing.cr resolves the probe's types with lookup_type?). All run as hosted's; each mutation undoes one.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for sg in pipeline_block_free_nilable pipeline_named_splat_tail pipeline_private_restriction_unprobed pipeline_proc_free_arms; do
    if closure_run_check "$WORK/tool$EXE" "$sg"; then
      echo "  $sg runs as hosted's: $(tr '\n' ' ' < "$WORK/$sg.runcheck.typed.out")"
    else
      echo "  FAIL: $sg does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a captured block's output that names an unbound free variable is looked up before the block binds it" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '                    unbound_output = FreeBindings.unbound?(output, free_names, @def_free_types[target_def]? || Hash(String, Type).new)' \
    '                    unbound_output = false' -- \
    builds_mutation_check pipeline_block_free_nilable "undefined constant R" || status=1
  prove_mutation "a captured block's unbound nilable output types the block as the output" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '                    free_output = unbound_output' '                    free_output = false' -- \
    builds_mutation_check pipeline_block_free_nilable "undefined constant R" || status=1
  prove_mutation "parameters after a named splat are refused" \
    "$REPO/src/compiler/semantic/match.iyi" \
    '    splat_restriction = CallMatch.splat_restriction_of(definition, splat)' \
    $'    return MatchAttempt.failed("parameters after a named splat are not ported") if splat && count > splat.as(Int32) + 1 && !definition.args[splat.as(Int32)].name.empty?\n    splat_restriction = CallMatch.splat_restriction_of(definition, splat)' -- \
    builds_mutation_check pipeline_named_splat_tail "parameters after a named splat are not ported" || status=1
  prove_mutation "a definition probe refuses a restriction that names a private type" \
    "$REPO/src/compiler/semantic/definition_typing.iyi" \
    '    @program.private_paths_unresolved = true' '    @program.private_paths_unresolved = false' -- \
    builds_mutation_check pipeline_private_restriction_unprobed "private constant Shelf::Inn referenced" || status=1
  prove_mutation "an overload's restriction that names a private type is refused while ordering the overloads" \
    "$REPO/src/compiler/semantic/top_level.iyi" \
    '    program.private_paths_unresolved = true' '    program.private_paths_unresolved = false' -- \
    builds_mutation_check pipeline_private_restriction_unprobed "private constant Shelf::Inn referenced" || status=1
  prove_mutation "a proc argument is not restricted by a written proc type that names a free variable" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    $'    if node.is_a?(ProcNotation)\n      return ArgRestriction.restrict_proc(' $'    if false\n      return ArgRestriction.restrict_proc(' -- \
    builds_mutation_check pipeline_block_free_nilable "expected argument #1 to 'Guard(Array(Int32))#held' to be (T -> R | ::Nil)" || status=1
  prove_mutation "a proc argument binds no free variable of a written proc type" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    '    if node.is_a?(ProcNotation) && arg_type.is_a?(ProcInstanceType)' '    if false' -- \
    builds_mutation_check pipeline_block_free_nilable "undefined constant R" || status=1
  prove_mutation "a proc argument of another arity matches a written proc type that names a free variable" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    '    return RestrictResult.no_match if at != proc_type.arg_types.size' '    nil' -- \
    closure_run_mutation_check pipeline_proc_free_arms || status=1
  prove_mutation "a proc argument's input type need only restrict to the written input, not equal it" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    '      return RestrictResult.no_match if restricted.nil? || restricted.as(Type) != given' \
    '      return RestrictResult.no_match if restricted.nil?' -- \
    closure_run_mutation_check pipeline_proc_free_arms || status=1
  prove_mutation "a captured block's type that an alternative of its unbound output takes is refused" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      return true if members.any? { |member| member.subtype_of?(allowed) }' '      nil' -- \
    builds_mutation_check pipeline_block_free_nilable "expected block to return" || status=1
else
  host_limited "selfhost_pipeline: pipeline_block_free_nilable's run checks need a host that runs the programs it builds"
fi
# A call that evaluates a private type's path in an overload's restriction (pipeline_private_restriction_refused) or in
# a defaulted parameter's (pipeline_private_default_refused), in a restricted splat's elements
# (pipeline_private_splat_refused), or in a generic's arguments for a subclass of one of its instances
# (pipeline_private_generic_parent_refused), for a union's member (pipeline_private_generic_union_refused), for a
# subclass of a virtual argument (pipeline_private_generic_virtual_refused, pipeline_private_generic_module_refused), or
# in a metaclass's instance for a union with a class object among its members (pipeline_private_union_element_refused) is
# refused with hosted's sentence, although another overload would match: hosted raises at the path
# (restrictions.cr 923-975), it does not try the next def.
PRIVATE_RESTRICTION_REFUSAL="private constant Shelf::Inn referenced"
for stem in pipeline_private_restriction_refused pipeline_private_default_refused pipeline_private_splat_refused \
  pipeline_private_generic_parent_refused pipeline_private_union_element_refused pipeline_private_generic_union_refused \
  pipeline_private_generic_virtual_refused pipeline_private_generic_module_refused; do
  if gate_run "$IYI" build -o "$WORK_NATIVE/$stem.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$stem.iyi" > "$WORK/$stem.hosted.log" 2>&1 ||
     ! grep -Fq -- "$PRIVATE_RESTRICTION_REFUSAL" "$WORK/$stem.hosted.log"; then
    echo "  FAIL: hosted does not refuse $stem with: $PRIVATE_RESTRICTION_REFUSAL"
    cat "$WORK/$stem.hosted.log"
    status=1
  elif port_refuses_with "$WORK/tool$EXE" "$stem" "$PRIVATE_RESTRICTION_REFUSAL"; then
    echo "  $stem refused by both: $PRIVATE_RESTRICTION_REFUSAL"
  else
    echo "  FAIL: $stem is not refused with hosted's sentence: $PRIVATE_RESTRICTION_REFUSAL"
    status=1
  fi
done
# The converse: a private path hosted never evaluates does not refuse. Written type arguments are restricted left to
# right and stop at the first mismatch (pipeline_private_generic_prefix_mismatch: `Hash(Int32, Shelf::Inn)` against
# `Hash(String, Int32)`), and an instance reached only through a plain module is skipped (pipeline_private_generic_
# nongeneric_module: `Gm(Shelf::Inn)` against a `Gm(Int32)` a plain module includes). Both build and print `U`.
for stem in pipeline_private_generic_prefix_mismatch pipeline_private_generic_nongeneric_module; do
  if ! gate_run "$IYI" build -o "$WORK_NATIVE/$stem.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$stem.iyi" > "$WORK/$stem.hosted.log" 2>&1; then
    echo "  FAIL: hosted did not build $stem"
    cat "$WORK/$stem.hosted.log"
    status=1
  elif port_builds_fixture "$WORK/tool$EXE" "$stem" "$PRIVATE_RESTRICTION_REFUSAL"; then
    echo "  $stem built by hosted and native, as hosted builds it"
  else
    echo "  FAIL: the port did not build $stem as hosted builds it"
    status=1
  fi
done
prove_mutation "a private path in an overload's restriction passes the call to the next overload" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          return Matches.new([] of Match, false, error) if attempt.hard' '          nil' -- \
  refuses_with_mutation_check pipeline_private_restriction_refused "$PRIVATE_RESTRICTION_REFUSAL" || status=1
prove_mutation "a private path in a restricted splat's element restriction passes the call to the next overload" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '            return CallMatch.restriction_failure(ts, defining, owner, allowed_found.error.to_s, splat_restriction, element)' \
  '            return MatchAttempt.failed(allowed_found.error.to_s)' -- \
  refuses_with_mutation_check pipeline_private_splat_refused "$PRIVATE_RESTRICTION_REFUSAL" || status=1
prove_mutation "a private path in a generic restriction's argument passes a subclass's call on" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '    return !ArgRestriction.lookup_bound(ts, defining, node.name, owner, nil).is_a?(LookupError) if node.is_a?(Generic)' \
  '    return false if node.is_a?(Generic)' -- \
  refuses_with_mutation_check pipeline_private_generic_parent_refused "$PRIVATE_RESTRICTION_REFUSAL" || status=1
prove_mutation "a private path in a generic restriction's argument passes a union's call on" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '    return !ArgRestriction.lookup_bound(ts, defining, node.name, owner, nil).is_a?(LookupError) if node.is_a?(Generic)' \
  '    return false if node.is_a?(Generic)' -- \
  refuses_with_mutation_check pipeline_private_generic_union_refused "$PRIVATE_RESTRICTION_REFUSAL" || status=1
prove_mutation "a private path in a generic restriction's argument passes a virtual argument's call on" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '    return !ArgRestriction.lookup_bound(ts, defining, node.name, owner, nil).is_a?(LookupError) if node.is_a?(Generic)' \
  '    return false if node.is_a?(Generic)' -- \
  refuses_with_mutation_check pipeline_private_generic_virtual_refused "$PRIVATE_RESTRICTION_REFUSAL" || status=1
prove_mutation "a defaulted parameter's restriction is not evaluated" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '        if (message = defaulted.error) && CallMatch.private_path_message?(message.to_s)' '        if (message = defaulted.error) && false' -- \
  refuses_with_mutation_check pipeline_private_default_refused "$PRIVATE_RESTRICTION_REFUSAL" || status=1
prove_mutation "a metaclass restriction's private instance is not evaluated for a union with a class object in it" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '    return arg_type.is_a?(ProcInstanceType) if node.is_a?(ProcNotation)' \
  $'    return arg_type.is_a?(MetaclassType) || arg_type.is_a?(VirtualMetaclassType) if node.is_a?(Metaclass)\n    return arg_type.is_a?(ProcInstanceType) if node.is_a?(ProcNotation)' -- \
  refuses_with_mutation_check pipeline_private_union_element_refused "$PRIVATE_RESTRICTION_REFUSAL" || status=1
# A captured block that its unbound output cannot take (pipeline_block_free_unmatched) or that binds the output's free
# variable to two types (pipeline_block_free_conflict) is refused by both, with hosted's sentence.
BLOCK_UNMATCHED_REFUSAL="expected block to return Array(R) | ::Nil, not Int32"
BLOCK_GENERIC_REFUSAL="expected block to return Array(R), not Int32"
BLOCK_PARTIAL_REFUSAL="expected block to return ::Tuple(R, String), not Tuple(Int32, Int32)"
BLOCK_CONFLICT_REFUSAL="expected block to return Tuple(R, R) | ::Nil, not Tuple(Int32, String)"
for pair in "pipeline_block_free_unmatched|$BLOCK_UNMATCHED_REFUSAL" "pipeline_block_free_generic|$BLOCK_GENERIC_REFUSAL" "pipeline_block_free_partial|$BLOCK_PARTIAL_REFUSAL" "pipeline_block_free_conflict|$BLOCK_CONFLICT_REFUSAL"; do
  stem=${pair%%|*}
  refusal=${pair#*|}
  if gate_run "$IYI" build -o "$WORK_NATIVE/$stem.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$stem.iyi" > "$WORK/$stem.hosted.log" 2>&1 ||
     ! grep -Fq -- "$refusal" "$WORK/$stem.hosted.log"; then
    echo "  FAIL: hosted does not refuse $stem with: $refusal"
    cat "$WORK/$stem.hosted.log"
    status=1
  elif port_refuses_with "$WORK/tool$EXE" "$stem" "$refusal"; then
    echo "  $stem refused by both: $refusal"
  else
    echo "  FAIL: $stem is not refused with hosted's sentence: $refusal"
    status=1
  fi
done
# Refusal group R, double splat: `**opts` collects the named arguments no parameter names into a named tuple, and `**nt`
# at a call expands a named tuple into named arguments (hosted default_arguments.cr 111-141 and 212-224, call.cr 175-225,
# method_lookup.cr 359-445). Parameters after a named splat, `super` with named arguments, and a splat expression that is
# not a variable (evaluated once, hosted main_visitor.cr 1596-1603) go with it. The four run fixtures print as hosted's
# build does; each mutation undoes one rule.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for ds in pipeline_double_splat pipeline_double_splat_restricted pipeline_named_super pipeline_splat_once pipeline_named_tuple_type_path; do
    if closure_run_check "$WORK/tool$EXE" "$ds"; then
      echo "  $ds runs as hosted's: $(tr '\n' ' ' < "$WORK/$ds.runcheck.typed.out" | cut -c1-120)"
    else
      echo "  FAIL: $ds does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a free variable bound to a named tuple is read as the named tuple, not its metaclass" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'    meta = bound.is_a?(VirtualMetaclassType) ? bound.as(VirtualMetaclassType).metaclass.as(Type) : type_node_metaclass(bound)' \
    $'    meta = bound.is_a?(VirtualMetaclassType) ? bound.as(VirtualMetaclassType).metaclass.as(Type) : nil' -- \
    builds_mutation_check pipeline_named_tuple_type_path "a named tuple type path is typed as the named tuple, not its metaclass" || status=1
  prove_mutation "a double splat takes the names a parameter claims too" \
    "$REPO/src/compiler/semantic/default_arguments.iyi" \
    $'Var.new(named_temps[named_i])) if param_index(rec_def, named.name) < 0' \
    $'Var.new(named_temps[named_i])) if true' -- \
    builds_mutation_check pipeline_double_splat "read before assignment to local variable" || status=1
  prove_mutation "a double splat's named tuple is never assigned" \
    "$REPO/src/compiler/semantic/default_arguments.iyi" \
    $'      body << Assign.new(Var.new(dsplat.name).at(dsplat), NamedTupleLiteral.new(entries).at(dsplat)).at(dsplat)' \
    $'      nil' -- \
    builds_mutation_check pipeline_double_splat "read before assignment to local variable 'opts'" || status=1
  prove_mutation "a def with a double splat is called as written, not expanded" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'elsif named || definition.splat_index || definition.double_splat || (node.args' \
    $'elsif named || definition.splat_index || (node.args' -- \
    builds_mutation_check pipeline_double_splat "read before assignment to local variable 'opts'" || status=1
  prove_mutation "a named argument finds its parameter by the internal name" \
    "$REPO/src/compiler/semantic/match.iyi" \
    $'      return i if definition.args[i].external_name == name' \
    $'      return i if definition.args[i].name == name' -- \
    builds_mutation_check pipeline_double_splat "no overload matches 'external'" || status=1
  prove_mutation "a double splat's entries are not the call's named arguments" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'      node.named_args = entries.empty? ? nil : entries' \
    $'      nil' -- \
    builds_mutation_check pipeline_double_splat "wrong number of arguments for 'with_positional'" || status=1
  prove_mutation "a restricted double splat takes a named argument its restriction does not accept" \
    "$REPO/src/compiler/semantic/match.iyi" \
    $'              return MatchAttempt.none if restricted.nil?\n              value = restricted.as(Type)\n              exact = false unless cast_taken || CallMatch.covers?(named_arg.type, value)' \
    $'              value = (restricted || value).as(Type)\n              exact = false unless cast_taken || CallMatch.covers?(named_arg.type, value)' -- \
    closure_run_mutation_check pipeline_double_splat_restricted || status=1
  prove_mutation "a restricted double splat takes a call with no named arguments" \
    "$REPO/src/compiler/semantic/match.iyi" \
    $'    return MatchAttempt.none if dsplat_restriction && !dsplat_collects && !found_unmatched' \
    $'    nil' -- \
    closure_run_mutation_check pipeline_double_splat_restricted || status=1
  prove_mutation "a \`**T\` double splat takes any named tuple" \
    "$REPO/src/compiler/semantic/match.iyi" \
    $'      return MatchAttempt.none if collected_restricted.nil?' \
    $'      collected_restricted = dsplat_tuple if collected_restricted.nil?' -- \
    closure_run_mutation_check pipeline_double_splat_restricted || status=1
  prove_mutation "a \`**T\` double splat binds no free variable before matching" \
    "$REPO/src/compiler/semantic/match.iyi" \
    $'        return MatchAttempt.none unless FreeBindings.bind(dsplat_restriction.as(DoubleSplat).exp, ts.named_tuple_of(collected), unbound, bound, ts, defining, owner, self_type)' \
    $'        nil' -- \
    builds_mutation_check pipeline_double_splat_restricted "undefined constant T" || status=1
  prove_mutation "a \`**opts : T\` double splat binds no free variable before matching" \
    "$REPO/src/compiler/semantic/match.iyi" \
    $'            elsif restriction = dsplat_restriction\n              unbound.clear\n              match_free.each { |name| unbound << name unless bound.has_key?(name) }\n              return MatchAttempt.none unless FreeBindings.bind(restriction, named_arg.type, unbound, bound, ts, defining, owner, self_type)' \
    $'            elsif restriction = dsplat_restriction\n              nil' -- \
    builds_mutation_check pipeline_double_splat_restricted "undefined constant T" || status=1
  prove_mutation "a double splat's free variables are not bound in the body" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    $'    if !ts.nil? && !named.nil? && dsplat && dsplat.restriction' \
    $'    if false && !ts.nil? && !named.nil? && dsplat && dsplat.restriction' -- \
    builds_mutation_check pipeline_double_splat_restricted "undefined constant T" || status=1
  prove_mutation "a def's double splat is not read for the free variables of its body" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'    return unless definition.splat_index || definition.double_splat' \
    $'    return unless definition.splat_index' -- \
    builds_mutation_check pipeline_double_splat_restricted "undefined constant T" || status=1
  prove_mutation "a named parameter binds no free variable of the class it constructs" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    $'          next unless param.external_name == entry.name\n          if restriction = param.restriction\n            return nil if !FreeBindings.bind(restriction, entry.type, free, bound, ts, scope, owner, self_type)' \
    $'          next unless param.external_name == entry.name + "\\0"\n          if restriction = param.restriction\n            return nil if !FreeBindings.bind(restriction, entry.type, free, bound, ts, scope, owner, self_type)' -- \
    builds_mutation_check pipeline_double_splat_restricted 'infer `T` from its arguments' || status=1
  prove_mutation "overloads that differ in a double splat's restriction replace each other" \
    "$REPO/src/compiler/semantic/top_level.iyi" \
    $'      return false unless restrictions_match?(a_double.restriction, b_double.restriction, a.free_vars, b.free_vars)' \
    $'      nil' -- \
    builds_mutation_check pipeline_double_splat_restricted "no overload matches 'pick', a: Int32" || status=1
  prove_mutation "a generic's new infers no type variables from named arguments" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'    infer_class_vars = node.block_arg.nil?' \
    $'    infer_class_vars = node.named_args.nil? && node.block_arg.nil?' -- \
    builds_mutation_check pipeline_double_splat_restricted "no overload matches 'NamedTuple(T).new'" || status=1
  prove_mutation "Tuple.new infers its tuple" \
    "$REPO/src/compiler/semantic/match.iyi" \
    $'a bare `*args` nothing.\n    instance.as(GenericClassType)' \
    $'a bare `*args` nothing.\n    instance.as(GenericClassType).splat_index.nil? ? instance.as(GenericClassType) : nil' -- \
    builds_mutation_check pipeline_double_splat_restricted "no overload matches 'Tuple(*T).new'" || status=1
  prove_mutation "a macro's TypeNode has no keys" \
    "$REPO/src/compiler/macros/methods.iyi" \
    $'        if tn.sized && tn.name.starts_with?("NamedTuple(")' \
    $'        if false' -- \
    builds_mutation_check pipeline_double_splat_restricted "undefined method 'keys' for TypeNode" || status=1
  prove_mutation "a splat expression that is not a variable is evaluated at each element" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'  def call_needs_splat_expansion?(node : Call) : Bool\n    node.args.each do |arg|' \
    $'  def call_needs_splat_expansion?(node : Call) : Bool\n    return false if true\n    node.args.each do |arg|' -- \
    closure_run_mutation_check pipeline_splat_once || status=1
  prove_mutation "a super's named arguments take the overloads of the nearest ancestor only" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'    if arms.cover_all?\n      if arms.matches.size > 1\n        @super_arms' \
    $'    if !arms.matches.empty?\n      if false\n        @super_arms' -- \
    closure_run_mutation_check pipeline_named_super || status=1
  prove_mutation "a super in a def expanded for named arguments reads the expansion's name" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'    current = current.origin || current unless current.nil? || @literal_def' \
    $'    nil' -- \
    builds_mutation_check pipeline_named_super "undefined method 'key:k' for Object" || status=1
else
  host_limited "selfhost_pipeline: the double splat fixtures' run checks need a host that runs the programs it builds"
fi
# The refusals hosted gives a double splat or a named argument that matches nothing, in its sentence (call.cr 190-222,
# call_error.cr 525-587 and 1003-1027 and 1879-1927).
for pair in \
  "pipeline_double_splat_not_tuple|argument to double splat must be a named tuple, not Int32" \
  "pipeline_double_splat_union|double splatting a union (NamedTuple(a: Int32) | NamedTuple(b: Int32)) is not yet supported" \
  "pipeline_double_splat_duplicate|duplicate key: a" \
  "pipeline_named_missing|missing argument: b" \
  "pipeline_named_extra|no parameter named 'c'" \
  "pipeline_named_already|argument for parameter 'a' already specified" \
  "pipeline_named_no_overload|no overload matches 'f', a: String" \
  "pipeline_named_no_overload_splat|no overload matches 'f' with types , a: Int32, b: String" \
  "pipeline_named_dsplat_covers|no overload matches 'f' with types , b: Int32" \
  "pipeline_super_dsplat_empty|no overload matches 'P#m' with type" \
  "pipeline_super_dsplat_empty_pos|wrong number of arguments for 'P#m' (given 0, expected 2)" \
  "pipeline_super_dsplat_one_pos|wrong number of arguments for 'P#m' (given 1, expected 2)" \
  "pipeline_dsplat_forall_mismatch|no overload matches 'f' with types Int32, a: Int32" \
  "pipeline_super_named_extra|no parameter named 'z'" \
  "pipeline_super_named_missing|missing argument: b" \
  "pipeline_super_named_no_overload|no overload matches 'P#m' with types Int32, z: String" \
  "pipeline_named_tail_missing|missing argument: k"; do
  stem=${pair%%|*}
  refusal=${pair#*|}
  if gate_run "$IYI" build -o "$WORK_NATIVE/$stem.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$stem.iyi" > "$WORK/$stem.hosted.log" 2>&1 ||
     ! grep -Fq -- "$refusal" "$WORK/$stem.hosted.log"; then
    echo "  FAIL: hosted does not refuse $stem with: $refusal"
    cat "$WORK/$stem.hosted.log"
    status=1
  elif port_refuses_with "$WORK/tool$EXE" "$stem" "$refusal"; then
    echo "  $stem refused by both: $refusal"
  else
    echo "  FAIL: $stem is not refused with hosted's sentence: $refusal"
    status=1
  fi
done
prove_mutation "a captured block that its unbound output does not take is accepted" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                                 unbound_output_takes?(output, bt, free_names, bound, rec_type, target_def)' \
  '                                 true' -- \
  refuses_with_mutation_check pipeline_block_free_generic "$BLOCK_GENERIC_REFUSAL" || status=1
prove_mutation "a captured block that binds its output's free variable and does not fit the rest is accepted" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                                 !met.type.nil? || !met.error.nil?' \
  '                                 true' -- \
  refuses_with_mutation_check pipeline_block_free_partial "$BLOCK_PARTIAL_REFUSAL" || status=1
# Two checks say it, one where the output did not bind and one of what the output's alternatives take: the copy breaks both.
prove_mutation_all "a captured block that binds its output's free variable to two types is accepted" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'refuse(call_node || blk, "expected block to return #{output}, not #{bt.to_s}")' 'bt.to_s' -- \
  refuses_with_mutation_check pipeline_block_free_conflict "$BLOCK_CONFLICT_REFUSAL" || status=1

# A narrowing of Base+ by a generic class or a sibling holds the generic class's virtual type, as hosted's does
# (pipeline_generic_narrow_class, co/w2b): `class` on it lowers and runs as hosted's.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_generic_narrow_class; then
    echo "  pipeline_generic_narrow_class runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_generic_narrow_class.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_generic_narrow_class does not run as hosted's"
    status=1
  fi
else
  host_limited "selfhost_pipeline: pipeline_generic_narrow_class's run check needs a host that runs the program it builds"
fi
# The std exercises' typing long tail (std_file_utils, std_tar, std_zip, std_xml, std_netip, std_steppable,
# std_random): a path through an imported alias, `super` in a named-argument expansion, a constant calling its
# owner's class method, a tuple unpacked across a block's parameters, a named argument by its external name, `T`
# and `N` inside StaticArray(T, N)'s methods, an annotation named through an import, and a top-level macro expansion
# read in its own file. pipeline_std_tail runs as hosted's; each mutation undoes one rule.
# pipeline_static_array_size_refused: a free variable at a StaticArray's size is refused by name, never matched by
# a later overload.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for st in pipeline_std_tail pipeline_macro_site_file; do
    if closure_run_check "$WORK/tool$EXE" "$st"; then
      echo "  $st runs as hosted's: $(tr '\n' ' ' < "$WORK/$st.runcheck.typed.out")"
    else
      echo "  FAIL: $st does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a later path item is looked up in an alias's target" \
    "$REPO/src/compiler/types/lookup.iyi" \
    '      if owner.is_a?(AliasType)' '      if false' -- \
    closure_run_refusal_check pipeline_lookup_imports || status=1
  prove_mutation "super in a default-argument expansion looks up the written def's name" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'    current = current.origin || current unless current.nil? || @literal_def' \
    $'    nil' -- \
    builds_mutation_check pipeline_std_tail "undefined method 'initialize:encoding' for Object" || status=1
  prove_mutation "a receiverless call with no scope is on the current type's metaclass" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      rec_type = node.global ? @program : scope_self || (@current_type.is_a?(SemanticProgram) ? @current_type : @current_type.metaclass)' \
    '      rec_type = node.global ? @program : scope_self || @current_type' -- \
    builds_mutation_check pipeline_std_tail "undefined method 'twice'" || status=1
  prove_mutation "one tuple yielded to several block parameters is typed unpacked" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        values = block_parameter_types(blk, values)' '        nil' -- \
    builds_mutation_check pipeline_std_tail "too many block parameters (given 3, expected maximum 1)" || status=1
  prove_mutation "one tuple yielded to several block parameters is lowered unpacked" \
    "$REPO/src/compiler/lower/block.iyi" \
    '  elsif exp_types.size == 1 && (unpacked = exp_types[0]).is_a?(TupleInstanceType) && block.args.size > 1' \
    '  elsif false && (unpacked = exp_types[0]).is_a?(TupleInstanceType)' -- \
    closure_run_mutation_check pipeline_std_tail || status=1
  prove_mutation "a named argument names its parameter by the external name" \
    "$REPO/src/compiler/semantic/match.iyi" \
    '      return i if definition.args[i].external_name == name' '      return i if definition.args[i].name == name' -- \
    builds_mutation_check pipeline_std_tail "no overload matches 'span'" || status=1
  prove_mutation "N inside StaticArray's methods is its size" \
    "$REPO/src/compiler/types/types.iyi" \
    '      bound[names[1]] = @size_parameter || NumberValueType.new(program, @size_literal) if names.size == 2' '      nil' -- \
    builds_mutation_check pipeline_std_tail "not N" || status=1
  prove_mutation "T inside StaticArray's methods is its element type" \
    "$REPO/src/compiler/types/types.iyi" \
    '      bound[names[0]] = @element_type' '      nil' -- \
    builds_mutation_check pipeline_std_tail "T, not Int32" || status=1
  prove_mutation "a StaticArray restriction matches its size" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    '    if inst.is_a?(StaticArrayInstanceType) && node.type_vars.size == 2' '    if false' -- \
    builds_mutation_check pipeline_static_array_free_size_use "expected argument #1 to 'f01' to be StaticArray(Int32, N), not StaticArray(Int32, 2)" || status=1
  prove_mutation "a bare Flags in an annotation is the program's annotation" \
    "$REPO/src/compiler/semantic/top_level.iyi" \
    '    if !path.global && path.names.size == 1 && (path.names[0] == "Primitive" || path.names[0] == "Flags")' \
    '    if false' -- \
    builds_mutation_check pipeline_std_tail "Flags is not an annotation" || status=1
  prove_mutation "an annotation named through an import's alias is the annotation" \
    "$REPO/src/compiler/semantic/top_level.iyi" \
    '    found = @program.remove_alias(found) if found.is_a?(AliasType)' '    nil' -- \
    builds_mutation_check pipeline_std_tail "Experimental is not an annotation" || status=1
  LATE_SITES=1
  prove_mutation "a top-level macro expansion is read in its site's file" \
    "$REPO/src/compiler/semantic/inline_macros.iyi" \
    '    parse_file = at.filename if parse_file.empty? || at.pragma_file' '    parse_file = "" if parse_file.empty? || at.pragma_file' -- \
    builds_mutation_check pipeline_macro_site_file "undefined constant Signal::TERM" || status=1
  LATE_SITES=0
else
  host_limited "selfhost_pipeline: pipeline_std_tail's run checks need a host that runs the programs it builds"
fi
# `pb(i).as?(GB)` (2274-co-v2d): a hosted defect with undefined behaviour. Hosted answers a NilableType's static not-nil
# id, no dispatch arm matches it and its dispatch ends in `unreachable` (hosted's output is whatever the -O0 block layout
# falls into); the port's dispatch matched no arm either (rc=132). Refused by name at the primitive.
NARROW_TYPE_ID_REFUSAL="whose not-nil type is a generic class or union (hosted defect, undefined behaviour there: codegen/type_id.cr NilableType answers the static id of the generic class, which no dispatch arm matches, and the dispatch ends in unreachable; 2274-co-v2d)"
if ! gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_generic_narrow_type_id.hosted$EXE" "$REPO_NATIVE/bench/fixtures/pipeline_generic_narrow_type_id.iyi" > "$WORK/pipeline_generic_narrow_type_id.hosted.log" 2>&1; then
  echo "  FAIL: hosted does not build pipeline_generic_narrow_type_id"
  cat "$WORK/pipeline_generic_narrow_type_id.hosted.log"
  status=1
elif port_refuses_with "$WORK/tool$EXE" pipeline_generic_narrow_type_id "$NARROW_TYPE_ID_REFUSAL"; then
  echo "  pipeline_generic_narrow_type_id refused by name, where hosted builds it"
else
  echo "  FAIL: pipeline_generic_narrow_type_id is not refused by name: $NARROW_TYPE_ID_REFUSAL"
  status=1
fi
prove_mutation "crystal_type_id on a nilable generic class is a silent divergence, not a refusal by name" \
  "$REPO/src/compiler/lower/call.iyi" \
  '    if inner.is_a?(GenericClassType) || inner.is_a?(UnionType)' '    if false' -- \
  refuses_with_mutation_check pipeline_generic_narrow_type_id "$NARROW_TYPE_ID_REFUSAL" || status=1
# A named tuple type read as a value (`T.to_s` with `T` bound to a named tuple, pipeline_named_tuple_type_path) prints
# the type's name, as hosted's does (the run check above); the codegen_path refusal guards a typing that would print
# a type id's fields instead, and no tested shape reaches it. The mutation above undoes the free-variable metaclass
# read in MainVisitor#visit(Path), and the typed pipeline then refuses the fixture with that sentence.
prove_mutation "a call that leaves one parameter out is not told which" \
  "$REPO/src/compiler/semantic/call_error.iyi" \
  $'    if defs.size == 1 && (named || defs[0].splat_index)' \
  $'    if false' -- \
  refuses_with_mutation_check pipeline_named_missing "missing argument: b" || status=1
prove_mutation "a named argument for a parameter the positional ones fill is not told so" \
  "$REPO/src/compiler/semantic/call_error.iyi" \
  $'        already << entry.name if found < given' \
  $'        nil' -- \
  refuses_with_mutation_check pipeline_named_already "argument for parameter 'a' already specified" || status=1
prove_mutation "a named argument no parameter takes is not told so" \
  "$REPO/src/compiler/semantic/call_error.iyi" \
  $'      elsif d.double_splat.nil?\n        extra << entry.name' \
  $'      elsif false\n        extra << entry.name' -- \
  refuses_with_mutation_check pipeline_named_extra "no parameter named 'c'" || status=1
prove_mutation "a parameter after a splat is missing from a call that gives the splat's arguments" \
  "$REPO/src/compiler/semantic/call_error.iyi" \
  $'    covered[splat.as(Int32)] = true if splat && given > splat.as(Int32)' \
  $'    nil' -- \
  refuses_with_mutation_check pipeline_named_tail_missing "missing argument: k" || status=1
prove_mutation "the named arguments of a no-overload error are not named" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    named_list.each { |entry| text = text + ", #{entry.name}: #{entry.type.to_s}" }\n    text' \
  $'    text' -- \
  refuses_with_mutation_check pipeline_named_no_overload_splat "no overload matches 'f' with types , a: Int32, b: String" || status=1
prove_mutation "a double splat is not a written argument in a no-overload error" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    written = !arg_types_strs.empty? || @double_splat_calls.includes?(call_node.object_id)' \
  $'    written = !arg_types_strs.empty?' -- \
  refuses_with_mutation_check pipeline_named_no_overload_splat "no overload matches 'f' with types , a: Int32, b: String" || status=1
prove_mutation "a double splat counts as no written argument for the missing ones" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    (written = @written_args[call_node.object_id]?) ? written.size : args.size' \
  $'    args.size' -- \
  refuses_with_mutation_check pipeline_named_dsplat_covers "no overload matches 'f' with types , b: Int32" || status=1
prove_mutation "a forall def's free variables are read as undefined constants in its error" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'if (free_names = variables) && FreeBindings.mentions?(r, free_names)' \
  $'if (free_names = variables) && false' -- \
  refuses_with_mutation_check pipeline_dsplat_forall_mismatch "no overload matches 'f' with types Int32, a: Int32" || status=1
prove_mutation "the overload listing omits a def's double splat" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      args_strs << entry' \
  $'      nil' -- \
  refuses_with_mutation_check pipeline_super_named_no_overload "P#m(a : Int32, **o : Int32)" || status=1

# A free variable that is bound already restricts the argument it meets by the type it is bound to (hosted
# Type#restrict(Path)): `f(u, 1)` against `(x : T, y : T)` with `u : Int32 | String` takes the 1 as an Int32, a Dog meets
# the Animal T is bound to, and `T?` binds the whole union of an argument that is one (pipeline_free_bound_union).
# A splat restricted by a free variable (`*xs : T`) binds it from its elements and restricts each by it, and an element
# the restriction narrows is not an exact match, so the fallback takes the rest (pipeline_free_bound_splat). A default
# is assigned through its parameter's restriction (hosted AssignWithRestriction): a number literal it does not take is
# cast to its type (`b : T = 5` with T bound to Int64, pipeline_default_restricted_literal), any other value is "can't
# restrict" (pipeline_default_restricted_broken). The runs print the arm each call takes, with a fallback overload
# answering what the first does not, so a missed match is a different line; each mutation undoes one rule.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for sg in pipeline_free_bound_union pipeline_free_bound_splat pipeline_default_restricted_literal; do
    if closure_run_check "$WORK/tool$EXE" "$sg"; then
      echo "  $sg runs as hosted's: $(tr '\n' ' ' < "$WORK/$sg.runcheck.typed.out" | cut -c1-120)"
    else
      echo "  FAIL: $sg does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "an argument is not restricted by the type its free variable is bound to when the argument is matched" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    '      restricted = ArgRestriction.restrict_to_bound(ts, arg_type, existing.as(Type))' \
    '      restricted = nil.as(Type?)' -- \
    closure_run_mutation_check pipeline_free_bound_union || status=1
  prove_mutation "an argument is not restricted by the type its free variable is bound to when the variables are bound" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    '          return !ts.nil? && !ArgRestriction.restrict_to_bound(ts.as(TypeSystem), arg_type, existing.as(Type)).nil?' \
    '          return false' -- \
    closure_run_mutation_check pipeline_free_bound_union || status=1
  prove_mutation "an instance of a generic is restricted by the bound instance only as the same type" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    '    ArgRestriction.restrict_type(ts, arg_type, bound_type)' \
    '    ts.restrict(arg_type, bound_type)' -- \
    closure_run_mutation_check pipeline_free_bound_union || status=1
  prove_mutation "a free name in a union restriction does not take the union of the members the others leave" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    '    return if left.empty?' '    return if left.size != 1' -- \
    closure_run_mutation_check pipeline_free_bound_union || status=1
  prove_mutation "a free name in a union restriction does not take a Nil that the union also writes" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    '      met = ArgRestriction.restrict_argument(system, home, alternative, arg_type, owner, all_free, bound, self_type)' \
    $'      next if arg_type.is_a?(NilType) && FreeBindings.bare_free_name(alternative, all_free)\n      met = ArgRestriction.restrict_argument(system, home, alternative, arg_type, owner, all_free, bound, self_type)' -- \
    closure_run_mutation_check pipeline_free_bound_union || status=1
  prove_mutation "a bare free name in a union restriction is matched in written order, before the generic that names it, for a union argument" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    '      next unless FreeBindings.bare_free_name(alternative, open).nil?' '      nil' -- \
    closure_run_mutation_check pipeline_free_bound_union || status=1
  prove_mutation "a union restriction takes an argument only when every member of it is taken" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    $'    return RestrictResult.no_match if matched.empty?\n    RestrictResult.matched(TypeUnification' \
    $'    return RestrictResult.no_match if matched.empty? || (whole && rest.nil? && taken.any? { |met| !met })\n    RestrictResult.matched(TypeUnification' -- \
    closure_run_mutation_check pipeline_free_bound_union || status=1
  prove_mutation "a splat restricted by a free variable binds nothing" \
    "$REPO/src/compiler/semantic/restrictions.iyi" \
    '      elsif splat_restriction && !ts.nil?' '      elsif splat_restriction && ts.nil?' -- \
    closure_run_refusal_check pipeline_free_bound_splat || status=1
  prove_mutation "a class method on the bare generic binds nothing from its splat" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    class_vars = generic ? generic.type_vars : nil' '    class_vars = nil.as(Array(String)?)' -- \
    closure_run_refusal_check pipeline_free_bound_splat || status=1
  prove_mutation "an element a splat restriction narrows is an exact match" \
    "$REPO/src/compiler/semantic/match.iyi" \
    '            exact = false unless cast_taken || CallMatch.covers?(element, restricted.as(Type))' '            exact = true if false' -- \
    closure_run_mutation_check pipeline_free_bound_splat || status=1
  prove_mutation "a number literal a default's restriction does not take keeps its own type" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        return set_type(node.value, cast)' \
    '        return val_type' -- \
    closure_run_mutation_check pipeline_default_restricted_literal || status=1
  prove_mutation "a default's assignment does not carry its parameter's restriction" \
    "$REPO/src/compiler/semantic/default_arguments.iyi" \
    '      assign.restriction = restriction.clone' '      assign.restriction = nil' -- \
    closure_run_mutation_check pipeline_default_restricted_literal || status=1
else
  host_limited "selfhost_pipeline: pipeline_free_bound_union's run checks need a host that runs the programs it builds"
fi
SPLAT_COVER_REFUSAL="no overload matches 'ints' with types Int32, (Int32 | String)"
if ! gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_free_bound_splat_broken.hosted$EXE" \
     "$REPO_NATIVE/bench/fixtures/pipeline_free_bound_splat_broken.iyi" > "$WORK/pipeline_free_bound_splat_broken.hosted" 2>&1 &&
   grep -Fq -- "$SPLAT_COVER_REFUSAL" "$WORK/pipeline_free_bound_splat_broken.hosted"; then
  if port_refuses_with "$WORK/tool$EXE" pipeline_free_bound_splat_broken "$SPLAT_COVER_REFUSAL"; then
    echo "  pipeline_free_bound_splat_broken refused by hosted and native: $SPLAT_COVER_REFUSAL"
  else
    echo "  FAIL: the port did not refuse pipeline_free_bound_splat_broken with '$SPLAT_COVER_REFUSAL'"
    status=1
  fi
else
  echo "  FAIL: hosted did not refuse pipeline_free_bound_splat_broken with '$SPLAT_COVER_REFUSAL'"
  status=1
fi
prove_mutation "the cover of a call does not read a splat parameter's restriction" \
  "$REPO/src/compiler/semantic/cover.iyi" \
  '          param = splat if i >= splat' '          param = i' -- \
  refuses_with_mutation_check pipeline_free_bound_splat_broken "$SPLAT_COVER_REFUSAL" || status=1
prove_mutation "an element a splat restriction narrows is an exact match, so the call needs no cover" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '            exact = false unless cast_taken || CallMatch.covers?(element, restricted.as(Type))' '            exact = true if false' -- \
  refuses_with_mutation_check pipeline_free_bound_splat_broken "$SPLAT_COVER_REFUSAL" || status=1
TWO_FREE_REFUSAL="can't specify more than one free var in union restriction"
if ! gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_free_union_two_broken.hosted$EXE" \
     "$REPO_NATIVE/bench/fixtures/pipeline_free_union_two_broken.iyi" > "$WORK/pipeline_free_union_two_broken.hosted" 2>&1 &&
   grep -Fq -- "$TWO_FREE_REFUSAL" "$WORK/pipeline_free_union_two_broken.hosted"; then
  if port_refuses_with "$WORK/tool$EXE" pipeline_free_union_two_broken "$TWO_FREE_REFUSAL"; then
    echo "  pipeline_free_union_two_broken refused by hosted and native: $TWO_FREE_REFUSAL"
  else
    echo "  FAIL: the port did not refuse pipeline_free_union_two_broken with '$TWO_FREE_REFUSAL'"
    status=1
  fi
else
  echo "  FAIL: hosted did not refuse pipeline_free_union_two_broken with '$TWO_FREE_REFUSAL'"
  status=1
fi
prove_mutation "a union restriction that writes two unbound free variables is taken as the first overload" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '        if CallMatch.two_free_names_in_union?(written.as(ASTNode), match_free, opened)' '        if false' -- \
  refuses_with_mutation_check pipeline_free_union_two_broken "$TWO_FREE_REFUSAL" || status=1
DEFAULT_RESTRICT_REFUSAL="can't restrict Nil to T"
if ! gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_default_restricted_broken.hosted$EXE" \
     "$REPO_NATIVE/bench/fixtures/pipeline_default_restricted_broken.iyi" > "$WORK/pipeline_default_restricted_broken.hosted" 2>&1 &&
   grep -Fq -- "$DEFAULT_RESTRICT_REFUSAL" "$WORK/pipeline_default_restricted_broken.hosted"; then
  if port_refuses_with "$WORK/tool$EXE" pipeline_default_restricted_broken "$DEFAULT_RESTRICT_REFUSAL"; then
    echo "  pipeline_default_restricted_broken refused by hosted and native: $DEFAULT_RESTRICT_REFUSAL"
  else
    echo "  FAIL: the port did not refuse pipeline_default_restricted_broken with '$DEFAULT_RESTRICT_REFUSAL'"
    status=1
  fi
else
  echo "  FAIL: hosted did not refuse pipeline_default_restricted_broken with '$DEFAULT_RESTRICT_REFUSAL'"
  status=1
fi
prove_mutation "a default a restriction does not take is assigned as it is" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    refuse(node, "can\'t restrict #{val_type.to_s} to #{restriction}")\n    nil' \
  '    val_type' -- \
  refuses_with_mutation_check pipeline_default_restricted_broken "$DEFAULT_RESTRICT_REFUSAL" || status=1
prove_mutation "a default's assignment does not carry its parameter's restriction, so a value it does not take is kept" \
  "$REPO/src/compiler/semantic/default_arguments.iyi" \
  '      assign.restriction = restriction.clone' '      assign.restriction = nil' -- \
  refuses_with_mutation_check pipeline_default_restricted_broken "$DEFAULT_RESTRICT_REFUSAL" || status=1

# A call no overload matches in the written order is retried by hosted with the arguments restricted from another one (the
# free names an argument meets bound to another type): pipeline_free_widen_retry runs as hosted's, `first(nil, n)` binding T to
# Int32 and the nil taking the other alternative of `T?`.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_free_widen_retry; then
    echo "  pipeline_free_widen_retry runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_free_widen_retry.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_free_widen_retry does not run as hosted's"
    status=1
  fi
  prove_mutation "a retry that binds the free names in another order reads the names it bound in the def's body" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      kept = call_node ? @kept_free_bound[call_node]? : nil' '      kept = nil' -- \
    closure_run_refusal_check pipeline_free_widen_retry || status=1
  prove_mutation "a call is retried in another order though no argument was cast" \
    "$REPO/src/compiler/semantic/match.iyi" \
    '    return nil unless changed || rotation > 0' '    return nil unless changed' -- \
    closure_run_refusal_check pipeline_free_widen_retry || status=1
  prove_mutation "a retry restricts the arguments as the written order did, binding the names again" \
    "$REPO/src/compiler/semantic/match.iyi" \
    '        retried = CallMatch.attempt_in_order(ts, cast.as(FreeCast).signature, definition, owner, defining, block_checked, self_type, cast.as(FreeCast).bound)' \
    '        retried = CallMatch.attempt_in_order(ts, cast.as(FreeCast).signature, definition, owner, defining, block_checked, self_type)' -- \
    closure_run_refusal_check pipeline_free_widen_retry || status=1
else
  host_limited "selfhost_pipeline: the run check of pipeline_free_widen_retry needs a host that runs the programs it builds"
fi

echo "== 4j. Unsafe code: an operation the compiler does not check, in a module not marked @[Unsafe]"
# Hosted's UnsafeCheck (src/compiler/iyi/semantic/unsafe_check.cr, SPEC.md III.13) refuses each fixture below,
# one per rule, in a module without `@[Unsafe("why")]`; the port refuses it with hosted's sentence. The sentence
# names the module by its path from the working directory, so it is matched in two halves around that name. The
# controls write the same operations in a marked module, or hand a Pointer to defs written for any type, and run
# as hosted runs them.
UNSAFE_TAIL='` is not marked unsafe. If this module handles raw memory, say why above its first statement: `@[Unsafe("...")]` (SPEC.md III.13)'
UNSAFE_FIRST_WHAT='`uninitialized Int32` is a value nothing has written, and a reference read from it points anywhere, and `'
UNSAFE_FIRST_TAIL='` is not marked unsafe. Give it a value, or make it nilable, or, if this module handles raw memory, say why above its first statement: `@[Unsafe("...")]` (SPEC.md III.13)'
# unsafe_native_refusal TOOL FIXTURE WHAT TAIL: 0 when TOOL refuses FIXTURE with both halves and writes nothing,
# 1 when it writes the executable (the program was accepted), 2 otherwise.
unsafe_native_refusal() {
  local tool="$1" fixture="$2" what="$3" tail="$4" ns
  rm -f "$WORK/$fixture$EXE"
  run_fixture "$tool" "$fixture.native-run" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" \
    -o "$WORK_NATIVE/$fixture$EXE" --pipeline typed --prelude --probe-phase || return 2
  cat "$WORK/$fixture.native-run.out" "$WORK/$fixture.native-run.err" > "$WORK/$fixture.native"
  [ -e "$WORK/$fixture$EXE" ] && return 1
  ns=$RUN_STATUS
  [ "$RUN_KIND" = exit ] || ns=$((128 + RUN_STATUS))
  if [ "$ns" -eq 1 ] && grep -Fq -- "$what" "$WORK/$fixture.native" &&
     { [ -z "$tail" ] || grep -Fq -- "$tail" "$WORK/$fixture.native"; }; then
    return 0
  fi
  return 2
}
while IFS='|' read -r fixture what tail; do
  [ -n "$fixture" ] || continue
  [ "$tail" = std ] && tail="$UNSAFE_TAIL"
  gate_run "$IYI" build -o "$WORK_NATIVE/$fixture.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$fixture.hosted" 2>&1; hs=$?
  if [ "$hs" -eq 0 ] || [ "$hs" -ge 126 ] || ! grep -Fq -- "$what" "$WORK/$fixture.hosted" ||
     { [ -n "$tail" ] && ! grep -Fq -- "$tail" "$WORK/$fixture.hosted"; }; then
    echo "  FAIL: hosted did not refuse $fixture with: $what"
    head -8 "$WORK/$fixture.hosted"
    status=1; continue
  fi
  rc=0; unsafe_native_refusal "$WORK/tool$EXE" "$fixture" "$what" "$tail" || rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "  $fixture refused by hosted and native: $what"
  else
    echo "  FAIL: the native tool did not refuse $fixture with hosted's message (rc $rc)"
    head -8 "$WORK/$fixture.native" 2>/dev/null
    status=1
  fi
done <<'UNSAFE_REFUSALS'
pipeline_unsafe_uninitialized|`uninitialized Int32` is a value nothing has written, and a reference read from it points anywhere, and `|` is not marked unsafe. Give it a value, or make it nilable, or, if this module handles raw memory, say why above its first statement: `@[Unsafe("...")]` (SPEC.md III.13)
pipeline_unsafe_pointerof|`pointerof(answer)` takes an address, raw memory the compiler does not check, and `|std
pipeline_unsafe_to_unsafe|`"iyi".to_unsafe` answers `Pointer(UInt8)`, raw memory the compiler does not check, and `|` is not marked unsafe. Read a byte with `byte_at(i)`, see the bytes with `Bytes.of(text)`, or, if this module handles raw memory, say why above its first statement: `@[Unsafe("...")]` (SPEC.md III.13)
pipeline_unsafe_pointer_value|`buffer` is a `Pointer(UInt8)`, raw memory the compiler does not check, and `|` is not marked unsafe (3 more places in this module do the same). If this module handles raw memory, say why above its first statement: `@[Unsafe("...")]` (SPEC.md III.13)
pipeline_unsafe_lib|`lib LibProbe` declares C functions the compiler does not check, and `|std
pipeline_unsafe_lib_call|`__iyi_main` is a C function the compiler does not check, and `|` is not marked unsafe (1 more place in this module does the same). If this module handles raw memory, say why above its first statement: `@[Unsafe("...")]` (SPEC.md III.13)
pipeline_unsafe_fun|`fun probe_answer` is a C function the compiler does not check, and `|` is not marked unsafe (1 more place in this module does the same). If this module handles raw memory, say why above its first statement: `@[Unsafe("...")]` (SPEC.md III.13)
pipeline_unsafe_asm|`asm` is machine code the compiler does not check, and `|std
pipeline_unsafe_contract|`Array(Int32)#unsafe_fetch` promises "index is in 0...size", and its caller keeps that promise, and `|` is not marked unsafe. Use `[]`, which checks the index, or, if this module handles raw memory, say why above its first statement: `@[Unsafe("...")]` (SPEC.md III.13)
pipeline_unsafe_contract_def|`Shelf#pick` promises "index is in 0...size", and its caller keeps that promise, and `|std
pipeline_unsafe_primitive|@[Primitive] makes `probe_plus` the compiler's own code, which nothing checks, and `|std
pipeline_unsafe_share|@[Share] on `Counter` is a claim the compiler takes on trust, and `|` is not marked unsafe. Make its fields Share (`Atomic`, `Mutex`, `List`) and `Counter` is Share without it (SPEC.md III.4.4), or, if this module handles raw memory, say why above its first statement: `@[Unsafe("...")]` (SPEC.md III.13)
pipeline_unsafe_extern|@[Extern] makes `Pair` a C struct the compiler does not check, and `|std
pipeline_unsafe_reach|@[UnsafeReach] on `LIMIT` is the claim the compiler takes on trust, and `|` is not marked unsafe. Say @[SafeReach("...")], which the compiler proves, or make the state Share - a `Mutex`, an `Atomic`, a `List` - or, if this module handles raw memory, say why above its first statement: `@[Unsafe("...")]` (SPEC.md III.13)
pipeline_unsafe_generic|`pipeline_unsafe_generic_unit` is not marked unsafe|
pipeline_unsafe_mark_reason|a module's @[Unsafe] says why the module handles raw memory, as one string: `@[Unsafe("frames are read straight off the socket buffer")]` (SPEC.md III.13)|
pipeline_unsafe_mark_misplaced|@[Unsafe("why")] marks a module and is the first statement of its file, above its `module` header; on a def it is the promise each caller keeps, `@[Unsafe(call: "index is in 0...size")]` (SPEC.md III.13)|
pipeline_unsafe_type_contract|@[Unsafe(call: "...")] is the promise a def's caller keeps, and `Box` is a type: write it on the def, or mark the module with `@[Unsafe("why")]` above its header (SPEC.md III.13)|
UNSAFE_REFUSALS
for pair in pipeline_unsafe_marked:unsafe_marked pipeline_unsafe_borrowed:unsafe_borrowed; do
  fixture="${pair%%:*}"
  stem="${pair##*:}"
  if gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$stem.hosted" 2> "$WORK/$stem.hosted.err" &&
     target_fixture_check "$WORK/tool$EXE" "$fixture" "$stem"; then
    if [ "$CAN_RUN_MACHO" -eq 1 ]; then
      if cmp -s "$WORK/$stem.hosted" "$WORK/$stem.run.out"; then
        echo "  $fixture runs on hosted and native: $(tr '\n' ' ' < "$WORK/$stem.hosted")"
      else
        echo "  FAIL: $fixture prints differently"
        diff "$WORK/$stem.hosted" "$WORK/$stem.run.out" | head -20
        status=1
      fi
    else
      echo "  $fixture: hosted runs the program; native target emitted"
    fi
  else
    echo "  FAIL: $fixture"
    cat "$WORK/$stem.hosted" "$WORK/$stem.hosted.err"
    status=1
  fi
done
# The broken copy: the pipeline with the check skipped writes the first refusal fixture's executable.
unsafe_skip_check() {
  build_tool "$TOOL_SRC" "$WORK/unsafe_tool" || return 2
  unsafe_native_refusal "$WORK/unsafe_tool$EXE" pipeline_unsafe_uninitialized "$UNSAFE_FIRST_WHAT" "$UNSAFE_FIRST_TAIL"
}
prove_mutation "the unsafe check is skipped" "$COMPILER_SRC" 'check_unsafe(typed)' 'nil' -- unsafe_skip_check || status=1

echo "== 4k. The link loads what the called libs' @[Link] annotations name, as hosted's link line does"
# lower/program.iyi link_annotations and link_program, hosted link.cr link_annotations and lib_flags_posix. Each case
# is fixture|kind|detail:
#   loads     the tool links it, and the executable names each framework in detail (an install path in a load
#             command, read on every host); on macOS arm64 it runs equal with hosted.
#   platform  the own linker leaves detail to the system's (native/link/ask.iyi): on macOS arm64 cc links it and it runs
#             equal with hosted; a cross link is refused by detail's name, and nothing is written.
#   nowhere   as platform, and on macOS arm64 cc does not find the library either: refused by its name, nothing written.
#   unlinked  the framework in detail is not linked: on macOS arm64 the link refuses one of its functions, as the
#             hosted build fails; a cross link (it cannot ask a libSystem) writes an executable that does not name it.
#   bothrefuse  hosted's build fails and the tool exits 1 before writing anything, each saying detail (any host).
LINK_CASES="pipeline_framework_link|loads|CoreFoundation Security
pipeline_link_libsystem|loads|
pipeline_link_unused|loads|
pipeline_link_pointerof_var|loads|CoreFoundation
pipeline_link_cocoa|platform|the framework Cocoa
pipeline_link_library|platform|-lz
pipeline_link_ldflags|nowhere|-lzzznonexistent
pipeline_link_private|unlinked|Security
pipeline_link_fun_annotation|bothrefuse|funs can only be annotated with: NoInline, AlwaysInline, Naked, ReturnsTwice, Raises, CallConvention
pipeline_link_fun_raises|loads|"

# link_case_check TOOL FIXTURE KIND DETAIL: 0 as expected, 1 decisive (printed), 2 invalid.
link_case_check() {
  local tool="$1" fixture="$2" kind="$3" detail="$4" exe="$WORK/$2$EXE" rc=0 first fw driver=cc
  # What the own linker links needs no other: there is none by this name.
  [ "$kind" != loads ] || driver=no-such-linker
  rm -f "$exe"
  CC="$driver" gate_run "$tool" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/$fixture$EXE" --pipeline typed --prelude --probe-phase \
    >"$WORK/$fixture.log" 2>"$WORK/$fixture.build.err" || rc=$?
  first="$(awk 'NR == 1 { print; exit }' "$WORK/$fixture.build.err")"
  if [ "$kind" = bothrefuse ]; then
    if [ "$rc" -eq 0 ]; then echo "decisive: $fixture built, and hosted refuses it: $detail"; return 1; fi
    if [ "$rc" -ne 1 ] || [ -e "$exe" ] || ! grep -Fq -- "$detail" "$WORK/$fixture.build.err"; then
      echo "decisive: $fixture: refused (exit $rc) without '$detail': $first"
      return 1
    fi
    return 0
  fi
  if [ "$rc" -ne 0 ]; then
    case "$rc:$first" in
      "1:iyi-compile-native: link: "*) ;;
      *) echo "  INVALID: $fixture: the tool failed before the link (exit $rc)" >&2
         cat "$WORK/$fixture.log" "$WORK/$fixture.build.err" >&2
         return 2 ;;
    esac
    if [ -e "$exe" ]; then
      echo "  INVALID: $fixture: a refused link wrote an executable" >&2
      return 2
    fi
  elif [ ! -f "$exe" ]; then
    echo "  INVALID: $fixture: the tool reported success without an executable" >&2
    return 2
  fi
  case "$kind" in
    loads)
      if [ "$rc" -ne 0 ]; then echo "decisive: $fixture: the link was refused: ${first#iyi-compile-native: }"; return 1; fi
      for fw in $detail; do
        grep -aFq "/System/Library/Frameworks/$fw.framework/$fw" "$exe" ||
          { echo "decisive: $fixture: the executable loads no $fw"; return 1; }
      done
      [ "$CAN_RUN_MACHO" -eq 1 ] || return 0
      if ! codesign -v --strict "$exe" >/dev/null 2>&1; then
        echo "  INVALID: $fixture has an invalid native signature" >&2
        return 2
      fi
      run_fixture "$exe" "$fixture.run" || return 2
      if [ "$RUN_KIND" != exit ] || [ "$RUN_STATUS" -ne 0 ] || ! cmp -s "$WORK/$fixture.hosted" "$WORK/$fixture.run.out"; then
        echo "decisive: $fixture does not run equal with hosted ($RUN_KIND $RUN_STATUS)"
        diff "$WORK/$fixture.hosted" "$WORK/$fixture.run.out"
        return 1
      fi ;;
    platform | nowhere)
      if [ "$CAN_RUN_MACHO" -ne 1 ]; then
        if [ "$rc" -eq 0 ]; then echo "decisive: $fixture linked instead of refusing: $detail"; return 1; fi
        if [ "$first" != "iyi-compile-native: link: the program links with $detail, and only a linker of aarch64-apple-darwin links that: --cross-compile writes the object and the command that links it there" ]; then
          echo "decisive: $fixture: refused as '${first#iyi-compile-native: }', not by $detail"
          return 1
        fi
      elif [ "$kind" = nowhere ]; then
        if [ "$rc" -eq 0 ]; then echo "decisive: $fixture linked instead of refusing: $detail"; return 1; fi
        case "$first" in
          "iyi-compile-native: link: the program links with $detail, and cc does not find ${detail#-l}: "*) ;;
          *) echo "decisive: $fixture: refused as '${first#iyi-compile-native: }', not by $detail"; return 1 ;;
        esac
      else
        if [ "$rc" -ne 0 ]; then echo "decisive: $fixture: the link was refused: ${first#iyi-compile-native: }"; return 1; fi
        run_fixture "$exe" "$fixture.run" || return 2
        if [ "$RUN_KIND" != exit ] || [ "$RUN_STATUS" -ne 0 ] || ! cmp -s "$WORK/$fixture.hosted" "$WORK/$fixture.run.out"; then
          echo "decisive: $fixture does not run equal with hosted ($RUN_KIND $RUN_STATUS)"
          diff "$WORK/$fixture.hosted" "$WORK/$fixture.run.out"
          return 1
        fi
      fi ;;
    unlinked)
      if [ "$CAN_RUN_MACHO" -eq 1 ]; then
        if [ "$rc" -eq 0 ]; then echo "decisive: $fixture linked, and the hosted build of it fails"; return 1; fi
        case "$first" in
          "iyi-compile-native: link: the program calls Sec"*", which no library this compiler links itself has, so cc links it, which failed"*) ;;
          *) echo "decisive: $fixture: refused as '${first#iyi-compile-native: }', not by an undefined $detail function"; return 1 ;;
        esac
      else
        if [ "$rc" -ne 0 ]; then echo "decisive: $fixture: the cross link was refused: ${first#iyi-compile-native: }"; return 1; fi
        if grep -aFq "/System/Library/Frameworks/$detail.framework/$detail" "$exe"; then
          echo "decisive: $fixture: the executable loads $detail"
          return 1
        fi
      fi ;;
  esac
  return 0
}

# link_cases_check TOOL: every case; 2 when one is invalid, else 1 when one is decisive.
link_cases_check() {
  local tool="$1" worst=0 r fixture kind detail
  while IFS='|' read -r fixture kind detail; do
    r=0
    link_case_check "$tool" "$fixture" "$kind" "$detail" || r=$?
    if [ "$r" -eq 2 ]; then worst=2; elif [ "$r" -eq 1 ] && [ "$worst" -eq 0 ]; then worst=1; fi
  done <<EOF
$LINK_CASES
EOF
  return "$worst"
}

link_baseline=1
while IFS='|' read -r fixture kind detail; do
  case "$CAN_RUN_MACHO:$kind" in
    1:loads | 1:platform)
      if ! gate_run "$IYI" run "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$fixture.hosted" 2> "$WORK/$fixture.hosted.err"; then
        echo "  FAIL: hosted does not run $fixture"
        cat "$WORK/$fixture.hosted" "$WORK/$fixture.hosted.err"
        link_baseline=0
      fi ;;
    1:unlinked)
      if gate_run "$IYI" build -o "$WORK_NATIVE/$fixture.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$fixture.hosted" 2>&1; then
        echo "  FAIL: hosted links $fixture, whose framework its link line does not name"
        link_baseline=0
      fi ;;
    *:bothrefuse)
      if gate_run "$IYI" build -o "$WORK_NATIVE/$fixture.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$fixture.hosted" 2>&1 ||
         ! grep -Fq -- "$detail" "$WORK/$fixture.hosted"; then
        echo "  FAIL: hosted does not refuse $fixture with '$detail'"
        cat "$WORK/$fixture.hosted"
        link_baseline=0
      fi ;;
  esac
done <<EOF
$LINK_CASES
EOF
if [ "$link_baseline" -eq 1 ] && link_cases_check "$WORK/tool$EXE"; then
  if [ "$CAN_RUN_MACHO" -eq 1 ]; then
    echo "  every case as expected: the loading ones run equal with hosted, and hosted fails pipeline_link_private's link"
  else
    echo "  every case as expected on the arm64 cross link"
  fi
  link_mutation_check() {
    build_tool "$TOOL_SRC" "$WORK/link_tool" || return 2
    link_cases_check "$WORK/link_tool$EXE"
  }
  prove_mutation "the link drops the frameworks the called libs name" "$PROGRAM_SRC" \
    '      ask.frameworks << framework if own && !ask.frameworks.includes?(framework)' '      nil' -- link_mutation_check || status=1
  prove_mutation "the walk does not enter a type's nested types" "$PROGRAM_SRC" \
    '    collect_link_annotations(type.as(NamedType).types, records, false) if type.is_a?(NamedType)' '    nil' -- link_mutation_check || status=1
  prove_mutation "a lib no call reaches is linked" "$PROGRAM_SRC" \
    '    if type.is_a?(LibType) && type.as(LibType).used' '    if type.is_a?(LibType)' -- link_mutation_check || status=1
  prove_mutation "a library libSystem already is is refused" "$PROGRAM_SRC" \
    '    if library && libsystem_library?(library)' '    if library && false' -- link_mutation_check || status=1
  prove_mutation "a top-level private lib is linked" "$PROGRAM_SRC" \
    '    next if top && type.private?' '    nil' -- link_mutation_check || status=1
  prove_mutation "a library is handed to the linker as a framework" "$PROGRAM_SRC" \
    '      ask.add(found || ["-l#{library}"], false)' \
    '      ask.frameworks << library' -- link_mutation_check || status=1
  prove_mutation "a fun takes any annotation" "$REPO/src/compiler/semantic/top_level.iyi" \
    '            raise_at(ann, "funs can only be annotated with: NoInline, AlwaysInline, Naked, ReturnsTwice, Raises, CallConvention")' \
    '            nil' -- link_mutation_check || status=1
  prove_mutation "pointerof of a lib variable leaves the lib unused" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '                    owner.as(LibType).used = true' '                    nil' -- link_mutation_check || status=1
  prove_mutation "a used lib's ldflags is ignored at the link" "$PROGRAM_SRC" \
    '      ask.add(words, words.all? { |word| libc_own_link_arg?(word) }) # ldflags-linked' \
    '      nil' -- link_mutation_check || status=1
else
  echo "  FAIL: the link of the called libs' @[Link] annotations"
  status=1
fi

echo
echo "== 4k. An MSVC target's link: a library is one of the floor's DLLs, and the C runtime's import libraries load nothing"
# lower/program.iyi link_ask and native/link/msvc_link.iyi floor_import_library?, cross-linked for
# x86_64-pc-windows-msvc on every host. Each case is fixture|kind|detail:
#   refused  the own linker leaves detail to Microsoft's, which no host but Windows has and which finds no such file
#            there: refused by its name, and nothing is written.
#   writes   the tool writes the PE executable.
#   runs     the tool writes the PE executable, and on a Windows host it prints exactly detail.
MSVC_LINK_CASES="pipeline_link_msvc_library|refused|z.lib
pipeline_link_msvc_crt|writes|
pipeline_msvc_raise_marks|runs|1o033
pipeline_msvc_libc|runs|[1, 2, 5, 9] 14 42 65 1.5"

# msvc_link_cases_check TOOL: every case; 2 when one is invalid, else 1 when one is decisive (printed).
msvc_link_cases_check() {
  local tool="$1" worst=0 r fixture kind detail rc first exe why="only a linker of x86_64-pc-windows-msvc links that: --cross-compile"
  [ "$HOST_ID" != windows-x86_64 ] || why="z.lib is not found: put its directory in IYI_LIBRARY_PATH"
  while IFS='|' read -r fixture kind detail; do
    r=0 rc=0 exe="$WORK/$fixture.msvc.exe"
    rm -f "$exe"
    # No case needs a linker but the own one: there is none by this name.
    CC=no-such-linker gate_run "$tool" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/$fixture.msvc.exe" --pipeline typed --prelude --probe-phase \
      --target x86_64-pc-windows-msvc >"$WORK/$fixture.msvc.log" 2>"$WORK/$fixture.msvc.err" || rc=$?
    first="$(awk 'NR == 1 { print; exit }' "$WORK/$fixture.msvc.err")"
    case "$rc:$first" in
      0:*)
        if [ ! -f "$exe" ]; then
          echo "  INVALID: $fixture: the tool reported success without an executable" >&2
          r=2
        elif [ "$kind" = refused ]; then
          echo "decisive: $fixture linked instead of refusing: $detail"
          r=1
        elif [ "$kind" = runs ] && [ "$HOST_ID" = windows-x86_64 ]; then
          rc=0
          gate_run "$exe" >"$WORK/$fixture.msvc.out" 2>&1 || rc=$?
          if [ "$rc" -ne 0 ] || [ "$(tr -d '\r' <"$WORK/$fixture.msvc.out")" != "$detail" ]; then
            echo "decisive: $fixture ran with exit $rc and printed '$(tr -d '\r' <"$WORK/$fixture.msvc.out")', not '$detail'"
            r=1
          fi
        fi ;;
      "1:iyi-compile-native: link: "*)
        if [ -e "$exe" ]; then
          echo "  INVALID: $fixture: a refused link wrote an executable" >&2
          r=2
        elif [ "$kind" != refused ]; then
          echo "decisive: $fixture: the link was refused: ${first#iyi-compile-native: }"
          r=1
        elif [ "${first#"iyi-compile-native: link: the program links with $detail, and $why"}" = "$first" ]; then
          echo "decisive: $fixture: refused as '${first#iyi-compile-native: }', not by $detail"
          r=1
        fi ;;
      "1:"*"MSVC"*)
        echo "decisive: $fixture was refused before the link: $first"
        r=1 ;;
      *)
        echo "  INVALID: $fixture: the tool failed before the link (exit $rc)" >&2
        cat "$WORK/$fixture.msvc.log" "$WORK/$fixture.msvc.err" >&2
        r=2 ;;
    esac
    if [ "$r" -eq 2 ]; then worst=2; elif [ "$r" -eq 1 ] && [ "$worst" -eq 0 ]; then worst=1; fi
  done <<EOF
$MSVC_LINK_CASES
EOF
  return "$worst"
}

if msvc_link_cases_check "$WORK/tool$EXE"; then
  echo "  every case as expected: z is refused by name, the C runtime's import libraries and C's functions link"
  msvc_link_mutation_check() {
    build_tool "$TOOL_SRC" "$WORK/msvc_link_tool" || return 2
    msvc_link_cases_check "$WORK/msvc_link_tool$EXE"
  }
  prove_mutation "an MSVC target links a DLL the floor does not have" "$PROGRAM_SRC" \
    '        ask.add(["#{library}.lib"], floor_import_library?("#{library}.lib")) # msvc-library-linked' '        nil' -- msvc_link_mutation_check || status=1
  prove_mutation "an MSVC target's import-library ldflags is refused" "$PROGRAM_SRC" \
    '      windows_words(written).each { |word| ask.add([word], floor_import_library?(word)) }' \
    '      windows_words(written).each { |word| ask.add([word], false) }' -- msvc_link_mutation_check || status=1
  prove_mutation "a program compiled to run is refused for a raise mark hosted's order settles" "$PROGRAM_SRC" \
    'typed.spawns, held_to_hosted: false)' 'typed.spawns)' -- msvc_link_mutation_check || status=1
  prove_mutation "the PE import table leaves C's qsort out" "$REPO/src/compiler/native/link/pe_imports.iyi" \
    ' "qsort",' '' -- msvc_link_mutation_check || status=1
else
  echo "  FAIL: an MSVC target's link of the called libs' @[Link] annotations"
  status=1
fi

echo
echo "== 4k. Declarations in the order hosted reads the program, and R-3"
# Hosted declares a file where the require or import that first reaches it is written (semantic_visitor.cr
# visit(Require), visit(ImportDecl)), runs a file a require loads first at that require, though an import names it
# later, and lets a macro written again take the first one's place (types.cr add_macro). A `private def` or `private
# macro` at the top level is its file's (program.cr check_private): found from that file before the program's, by no
# other file, and replacing none. Each fixture below exits with a status only that order gives (its header says why);
# sections 2 and 3b hold them as rows. Here each is held to that status on this host's own target, so the mutations
# below are caught on Linux as on darwin.
DECL_RUNS="lower_decl_subclass:7 lower_decl_has_constant:93 lower_decl_required_module:123 lower_macro_redefined:2 lower_decl_private:143 lower_decl_private_macro:12 lower_macro_nested:125 lower_macro_type_subclass:118 lower_macro_type_generic:236 lower_subclass_order:8 lower_virtual_metaclass_macro:70 lower_virtual_metaclass_name:179 lower_virtual_metaclass_generic:148 lower_metaclass_is_a:117 lower_restrict_splat_self:43 lower_generic_subclass_order:71 lower_builtin_instance_ids:109 lower_generic_module_is_a:33 lower_generic_module_virtual_call:66 pipeline_generic_module_late_instance:74 pipeline_generic_restriction_bind:254 pipeline_metaclass_virtual_union:147 lower_alias_generic_overload:188 lower_alias_resolved_overload:26 lower_alias_resolved_calls:42"
DECL_TARGET=()
[ "$CAN_RUN_ELF" -eq 1 ] && DECL_TARGET=(--target "$LINUX_TARGET")
# decl_run TOOL FIXTURE STATUS: 0 when TOOL builds FIXTURE for this host and it exits STATUS; 1 when the tool refuses
# it by name or the program exits with another status; 2 when either fails another way.
decl_run() {
  local tool="$1" fixture="$2" want="$3" rc=0
  rm -f "$WORK/$fixture.decl$EXE"
  gate_run "$tool" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/$fixture.decl$EXE" ${DECL_TARGET[@]+"${DECL_TARGET[@]}"} \
    --pipeline typed --probe-phase > "$WORK/$fixture.decl.log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then
    # A refusal by name: the driver's `iyi-compile-native:` line, or a type error the port reports as hosted does
    # (`Error: ...`, as port_refusal in bench/lib/mutation.sh reads refuse_port).
    if [ "$rc" -eq 1 ] && [ ! -e "$WORK/$fixture.decl$EXE" ] && grep -Eq '^(iyi-compile-native|Error): ' "$WORK/$fixture.decl.log"; then
      echo "decisive: $fixture refused: $(grep -E '^(iyi-compile-native|Error): ' "$WORK/$fixture.decl.log" | head -1 | cut -c1-160)"
      return 1
    fi
    return 2
  fi
  run_fixture "$WORK/$fixture.decl$EXE" "$fixture.decl" || return 2
  [ "$RUN_KIND" = exit ] || return 2
  [ "$RUN_STATUS" = "$want" ] && return 0
  echo "decisive: $fixture exits $RUN_STATUS, hosted's status is $want"
  return 1
}
# decl_mutation FIXTURE STATUS: decl_run with the tool rebuilt from the patched source.
decl_mutation() {
  build_tool "$TOOL_SRC" "$WORK/decl_tool" || return 2
  decl_run "$WORK/decl_tool$EXE" "$1" "$2"
}
decl_baseline=0
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  decl_baseline=1
  for pair in $DECL_RUNS; do
    fixture="${pair%%:*}"
    want="${pair##*:}"
    if ! gate_run "$IYI" build --prelude empty -o "$WORK_NATIVE/$fixture.decl.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$fixture.decl.hosted.log" 2>&1 ||
       ! run_fixture "$WORK/$fixture.decl.hosted$EXE" "$fixture.decl.hosted" || [ "$RUN_KIND" != exit ] || [ "$RUN_STATUS" != "$want" ]; then
      echo "  FAIL: the hosted build of $fixture does not exit $want ($RUN_KIND $RUN_STATUS)"
      cat "$WORK/$fixture.decl.hosted.log"
      status=1; decl_baseline=0; continue
    fi
    rc=0; decl_run "$WORK/tool$EXE" "$fixture" "$want" || rc=$?
    if [ "$rc" -eq 0 ]; then
      echo "  $fixture exits $want, as hosted"
    else
      echo "  FAIL: $fixture does not exit $want as hosted does (rc $rc)"
      cat "$WORK/$fixture.decl.log"
      status=1; decl_baseline=0
    fi
  done
else
  host_limited "selfhost_pipeline: the declaration-order programs run on macOS arm64 and Linux x86_64 only"
fi
# The type ids under the iyi prelude (llvm_id.cr): pipeline_prelude_type_ids prints the ids of a named tuple, a static
# array, a proc, classes, structs, generic instances and metaclasses (a virtual one too), the prelude's pointer
# instances and a named tuple's metaclass, and the metaclass tests, which the prelude's own named tuples, static arrays,
# procs and pointers decide with the program's. Its output must be hosted's.
# prelude_ids_run TOOL: 0 when TOOL's executable prints what hosted's prints ($WORK/prelude_ids.hosted.out); 1 when
# TOOL refuses the program by name or its executable prints otherwise; 2 when either fails another way.
prelude_ids_run() {
  local tool="$1" rc=0
  rm -f "$WORK/prelude_ids$EXE"
  (cd "$REPO" && gate_run "$tool" "$REPO_NATIVE/bench/fixtures/pipeline_prelude_type_ids.iyi" -o "$WORK_NATIVE/prelude_ids$EXE" \
    ${DECL_TARGET[@]+"${DECL_TARGET[@]}"} --pipeline typed --prelude --probe-phase) > "$WORK/prelude_ids.log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ "$rc" -eq 1 ] && [ ! -e "$WORK/prelude_ids$EXE" ] && grep -q '^iyi-compile-native: ' "$WORK/prelude_ids.log"; then
      echo "decisive: pipeline_prelude_type_ids refused: $(grep '^iyi-compile-native: ' "$WORK/prelude_ids.log" | head -1 | cut -c1-160)"
      return 1
    fi
    return 2
  fi
  run_fixture "$WORK/prelude_ids$EXE" prelude_ids || return 2
  [ "$RUN_KIND" = exit ] || return 2
  pipeline_outputs_equal "$RUN_STATUS" 0 "$WORK/prelude_ids.out" "$WORK/prelude_ids.hosted.out" && return 0
  echo "decisive: pipeline_prelude_type_ids prints $(tr '\n' ' ' < "$WORK/prelude_ids.out" | cut -c1-160)"
  return 1
}
# prelude_ids_mutation: prelude_ids_run with the tool rebuilt from the patched source.
prelude_ids_mutation() {
  build_tool "$TOOL_SRC" "$WORK/prelude_ids_tool" || return 2
  prelude_ids_run "$WORK/prelude_ids_tool$EXE"
}
# A non-virtual `.class` lowers to a load of its metaclass's type-id global, and pipeline_prelude_type_ids reads that
# value only through its static type: `crystal_type_id` and `==` on such a metaclass fold. (A metaclass stored in a
# union keeps that id at run time; pipeline_metaclass_proc_union runs such reads.) So the tuple and named tuple loads
# are checked in the module: the metaclass ids pipeline_prelude_type_ids loads (each global, with its count) are
# hosted's (--single-module --emit llvm-ir).
prelude_class_loads() { grep -o 'load i32, ptr @"[^"]*Tuple[^"]*\.class:type_id"' "$1" | sort | uniq -c; }
prelude_class_run() {
  local tool="$1"
  rm -f "$WORK/prelude_class.ll"
  (cd "$REPO" && gate_run "$tool" "$REPO_NATIVE/bench/fixtures/pipeline_prelude_type_ids.iyi" -o "$WORK_NATIVE/prelude_class.ll" \
    ${DECL_TARGET[@]+"${DECL_TARGET[@]}"} --pipeline typed --prelude --emit ir -O0) > "$WORK/prelude_class.log" 2>&1 || return 2
  prelude_class_loads "$WORK/prelude_class.ll" > "$WORK/prelude_class.port.loads"
  cmp -s "$WORK/prelude_class.port.loads" "$WORK/prelude_class.hosted.loads" && return 0
  echo "decisive: pipeline_prelude_type_ids's module loads$(tr -s ' \n' ' ' < "$WORK/prelude_class.port.loads" | cut -c1-200)"
  return 1
}
prelude_class_mutation() {
  build_tool "$TOOL_SRC" "$WORK/prelude_class_tool" || return 2
  prelude_class_run "$WORK/prelude_class_tool$EXE"
}
prelude_ids_baseline=0
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if (cd "$REPO" && gate_run "$IYI" build -o "$WORK_NATIVE/prelude_ids.hosted$EXE" "$REPO_NATIVE/bench/fixtures/pipeline_prelude_type_ids.iyi") \
       > "$WORK/prelude_ids.hosted.log" 2>&1 && run_fixture "$WORK/prelude_ids.hosted$EXE" prelude_ids.hosted &&
     [ "$RUN_KIND" = exit ] && [ "$RUN_STATUS" = 0 ]; then
    rc=0; prelude_ids_run "$WORK/tool$EXE" || rc=$?
    if [ "$rc" -eq 0 ]; then
      prelude_ids_baseline=1
      echo "  pipeline_prelude_type_ids prints the type ids hosted prints"
    else
      echo "  FAIL: pipeline_prelude_type_ids does not print what hosted prints (rc $rc)"
      cat "$WORK/prelude_ids.log"
      status=1
    fi
  else
    echo "  FAIL: the hosted build of pipeline_prelude_type_ids does not run ($RUN_KIND $RUN_STATUS)"
    cat "$WORK/prelude_ids.hosted.log"
    status=1
  fi
fi
prelude_class_baseline=0
if [ "$prelude_ids_baseline" -eq 1 ]; then
  mkdir -p "$WORK/prelude_class_h"
  if (cd "$REPO" && gate_run "$IYI" build --single-module --emit llvm-ir --no-debug -o "$WORK_NATIVE/prelude_class_h/hosted$EXE" \
       "$REPO_NATIVE/bench/fixtures/pipeline_prelude_type_ids.iyi") > "$WORK/prelude_class.hosted.log" 2>&1 &&
     prelude_class_loads "$WORK/prelude_class_h/hosted.ll" > "$WORK/prelude_class.hosted.loads" &&
     grep -Fq '@"NamedTuple(a: Int32, b: Char).class:type_id"' "$WORK/prelude_class.hosted.loads"; then
    rc=0; prelude_class_run "$WORK/tool$EXE" || rc=$?
    if [ "$rc" -eq 0 ]; then
      prelude_class_baseline=1
      echo "  pipeline_prelude_type_ids's module loads the tuple and named tuple metaclass ids hosted's loads"
    else
      echo "  FAIL: pipeline_prelude_type_ids's module does not load hosted's tuple metaclass ids (rc $rc)"
      cat "$WORK/prelude_class.hosted.loads" "$WORK/prelude_class.port.loads" "$WORK/prelude_class.log" 2>/dev/null | awk 'NR<=20'
      status=1
    fi
  else
    echo "  FAIL: hosted's module of pipeline_prelude_type_ids loads no NamedTuple(a: Int32, b: Char).class id"
    awk 'NR<=12' "$WORK/prelude_class.hosted.log"
    status=1
  fi
fi
# Class and the metaclasses of generic instances (pipeline_class_metaclass: `==`, is_a? of a metaclass and of an
# uninstantiated generic, Class and virtual metaclasses as Object and Value, method calls on Class itself, Class's id),
# the ids of generic instances made in hosted's declaration order (pipeline_generic_ids: aliases, `uninitialized`,
# prelude instances the program alone names), matches against an uninstantiated generic class (pipeline_generic_match:
# `as?`, `when`, a restricted def; the ids they number), calls on a value narrowed to a generic class
# (pipeline_generic_narrow: they dispatch over its including types), the same narrowing of a Base+ a merge makes
# (pipeline_generic_merge_narrow), a generic struct merged into a virtual struct (pipeline_virtual_generic_struct),
# responds_to? answered by generic classes (pipeline_responds_unbound), mutating calls dispatched over a union or
# virtual struct field (pipeline_union_storage_dispatch) and mutating calls on a struct field read through parentheses,
# `if`, `case`, `&&`, an assignment or declaration, an `.as` cast, a macro expansion, a yielding block call or a getter
# dispatched over a union of owners (pipeline_receiver_address), and the same through a with-yield scope or a macro
# call (pipeline_with_receiver_address), and structs stored into a union that holds a virtual struct, with methods and
# fields of the abstract struct used through a virtual struct (pipeline_virtual_struct_union). Each prints what hosted's
# prints; its header says why.
# `new` called on a virtual metaclass value allocates in an arm per class (pipeline_allocate_virtual: a generic
# instance's metaclass and a concrete base's own arm included), and a bare free variable on numeric arguments that
# meet the numeric autocast (pipeline_autocast_free_var: `g(4, wide)` is Int64, `g(4, 6_i64)` Int32), and a chain of 600 defs
# each typing the next (pipeline_instantiation_depth_chain: hosted has no limit on the nesting short of its stack) and a
# type nested 300 deep, the deepest hosted builds (pipeline_nest_300_builds, pipeline_nest_pointer_deepest_builds), and
# `NamedTuple(x: Int32)` written as a type in an expression (pipeline_named_tuple_type), and an Array(NoReturn)'s block
# methods (pipeline_noreturn_yield), and a generic class's `new` with named-only parameters after a bare `*`
# (pipeline_generic_new_named_only), objects built in memory the caller owns (pipeline_pre_initialize), a top-level
# enum with class variable assignments in its body (pipeline_enum_class_var), a `self.new` a generic class writes called
# through its bare name (pipeline_generic_written_new, pipeline_generic_written_new_slice) or any other class method it writes
# (pipeline_generic_class_method; one that names only some of the type variables: pipeline_generic_class_method_partial), a dispatch whose arms bind a
# free variable from the block they share (pipeline_dispatch_block_free_var), a block parameter past the inputs of its
# restriction that is read (pipeline_unread_typed_block_unbound), and a free variable bound to the size of a StaticArray
# (pipeline_static_array_free_size and its spellings: global, nested, union, alias, deep; read in the body, in a type,
# and in a macro: pipeline_static_array_free_size_use; written by two parameters: pipeline_static_array_free_size_same),
# and a yield with a value that has no type, which checks nothing against its block (pipeline_yield_untyped_value).
# A macro's `run` builds the program it names, starts it with the arguments and splices what it prints
# (pipeline_macro_run: a program that runs another, `@caller`, the value as code, text and a condition; the compile
# builds the programs with the tool itself, `--prelude --release` as hosted builds them).
# A program that requires the prelude itself runs it first, as a build's own load does (pipeline_prelude_explicit_require),
# and objects built in `ReferenceStorage(T)`, storage the size of an instance of T, with `T.instance_vars` and `class?` /
# `struct?` of each variable's type asked by macro (pipeline_reference_storage, pipeline_reference_storage_param,
# pipeline_macro_type_instance_vars).
PRELUDE_RUNS="pipeline_macro_run pipeline_macro_run_pragma pipeline_macro_run_loop pipeline_macro_run_class pipeline_macro_pragma_text pipeline_class_metaclass pipeline_generic_ids pipeline_generic_match pipeline_generic_narrow
pipeline_generic_merge_narrow pipeline_virtual_generic_struct pipeline_responds_unbound pipeline_union_storage_dispatch
pipeline_abstract_def_generics pipeline_recursion_ring pipeline_array_index_nil pipeline_macro_type_equal pipeline_recursion_default_spelling pipeline_receiver_address pipeline_with_receiver_address pipeline_virtual_struct_union pipeline_virtual_bare_call pipeline_inherited_copy pipeline_leaf_bare_call pipeline_module_bare_dispatch pipeline_virtual_speakers pipeline_closure_names_later pipeline_declared_lists pipeline_private_partial pipeline_module_abstract_includer pipeline_recursion_free_block pipeline_allocate_virtual pipeline_autocast_free_var pipeline_instantiation_depth_chain pipeline_nest_300_builds pipeline_nest_lookup_300_builds pipeline_block_nest_16_builds pipeline_block_nest_lexical_builds pipeline_splat_nest_builds pipeline_nest_pointer_deepest_builds pipeline_named_tuple_type pipeline_noreturn_yield pipeline_generic_new_named_only pipeline_pre_initialize pipeline_enum_class_var
pipeline_generic_written_new pipeline_generic_written_new_slice pipeline_generic_class_method pipeline_dispatch_block_free_var pipeline_unread_typed_block_unbound
pipeline_static_array_free_size pipeline_static_array_free_size_global pipeline_static_array_free_size_nested pipeline_static_array_free_size_union pipeline_static_array_free_size_alias pipeline_static_array_free_size_deep
pipeline_static_array_free_size_use pipeline_static_array_free_size_same pipeline_yield_untyped_value pipeline_ivar_bare_call_declared pipeline_generic_class_method_partial pipeline_prelude_explicit_require pipeline_tuple_size_300_builds pipeline_tuple_type_301_builds pipeline_effect_own_builds pipeline_reference_storage pipeline_reference_storage_param pipeline_reference_storage_dead_restriction pipeline_macro_type_instance_vars pipeline_cover_union_args pipeline_regalloc_copies"
# prelude_run TOOL FIXTURE: 0 when TOOL's executable of FIXTURE prints what hosted's prints
# ($WORK/FIXTURE.prelude.hosted.out); 1 when TOOL refuses it by name or its executable prints otherwise; 2 when either
# fails another way.
prelude_run() {
  local tool="$1" fixture="$2" rc=0
  rm -f "$WORK/$fixture.prelude$EXE"
  rm -f "$WORK/$fixture.counter"
  (cd "$REPO" && IYI_GATE_RUN_COUNTER="$WORK_NATIVE/$fixture.counter" gate_run "$tool" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/$fixture.prelude$EXE" \
    ${DECL_TARGET[@]+"${DECL_TARGET[@]}"} --pipeline typed --prelude --probe-phase) > "$WORK/$fixture.prelude.log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ "$rc" -eq 1 ] && [ ! -e "$WORK/$fixture.prelude$EXE" ] && grep -q '^iyi-compile-native: ' "$WORK/$fixture.prelude.log"; then
      echo "decisive: $fixture refused: $(grep '^iyi-compile-native: ' "$WORK/$fixture.prelude.log" | head -1 | cut -c1-160)"
      return 1
    fi
    # A refusal with a place in the source (`Error: ...`, then `  source: FILE:LINE:COLUMN`), behind the lines of --probe-phase.
    sed '/^\[phase\] /d' "$WORK/$fixture.prelude.log" > "$WORK/$fixture.prelude.refusal"
    if [ ! -e "$WORK/$fixture.prelude$EXE" ] && port_refusal "$rc" "$WORK/$fixture.prelude.refusal" &&
       grep -q "^  source: .*$fixture\.iyi:" "$WORK/$fixture.prelude.refusal"; then
      echo "decisive: $fixture refused: $(head -1 "$WORK/$fixture.prelude.refusal" | cut -c1-160)"
      return 1
    fi
    return 2
  fi
  run_fixture "$WORK/$fixture.prelude$EXE" "$fixture.prelude" || return 2
  if [ "$RUN_KIND" = signal ]; then
    echo "decisive: $fixture ends by signal $RUN_STATUS, hosted's exits 0"
    return 1
  fi
  if [ "$RUN_KIND" = timeout ]; then
    echo "decisive: $fixture does not finish, hosted's exits 0"
    return 1
  fi
  [ "$RUN_KIND" = exit ] || return 2
  # A fixture whose macros run a counting program (IYI_GATE_RUN_COUNTER) is also judged by how many runs the compile made:
  # a second run whose answer is dropped changes no output.
  if [ -f "$WORK/$fixture.counter.hosted" ] && ! cmp -s "$WORK/$fixture.counter" "$WORK/$fixture.counter.hosted"; then
    echo "decisive: $fixture ran its programs $(cat "$WORK/$fixture.counter" 2>/dev/null) times, hosted's build $(cat "$WORK/$fixture.counter.hosted") times"
    return 1
  fi
  pipeline_outputs_equal "$RUN_STATUS" 0 "$WORK/$fixture.prelude.out" "$WORK/$fixture.prelude.hosted.out" && return 0
  echo "decisive: $fixture prints $(tr '\n' ' ' < "$WORK/$fixture.prelude.out" | cut -c1-160)"
  return 1
}
# prelude_mutation FIXTURE: prelude_run with the tool rebuilt from the patched source.
prelude_mutation() {
  build_tool "$TOOL_SRC" "$WORK/prelude_tool" || return 2
  prelude_run "$WORK/prelude_tool$EXE" "$1"
}
# prelude_mutation with the typing's second rule against retyping a block off, for the proof of the first. A yield of a
# value with no type in unreachable code is kept from retyping a block a live yield typed by two rules: type_yielded_block
# binds none of such a yield's values (`binds`), and visit(Yield) does not retype a block typed before. The fixtures'
# live yield comes first, so either rule alone gives hosted's result and a proof that removes one is not decisive; this
# check turns `binds` off in the mutated copy (prove_mutation restores the file from its own copy).
prelude_mutation_no_binds() {
  local file="$REPO/src/compiler/semantic/main_visitor.iyi"
  local rule="    binds = !(@dead_depth > 0 && yielded.any? { |value| value.nil? })"
  grep -qF -- "$rule" "$file" || { echo "  INVALID MUTANT: the binds rule is not where the check switches it off" >&2; return 2; }
  # A clean baseline may call this too: the file is put back as it was found.
  mutation_with_line "$file" "$rule" "    binds = true" prelude_mutation "$@"
}
# Fixtures whose hosted output is undefined behaviour (hosted frees what a ReferenceStorage field's object points at): the
# port is memory-safe, so each prints bench/fixtures/NAME.expected, never hosted's output.
# pipeline_large_static_array and pipeline_proc_large_result end hosted with signal 11.
EXPECTED_RUNS="pipeline_reference_storage_holder pipeline_large_static_array pipeline_proc_large_result"
# expected_run TOOL FIXTURE: 0 when TOOL's executable of FIXTURE exits 0 printing bench/fixtures/FIXTURE.expected; 1 when TOOL
# refuses it by name, its executable ends by a signal or prints otherwise; 2 when either fails another way.
expected_run() {
  local tool="$1" fixture="$2" rc=0
  rm -f "$WORK/$fixture.expected$EXE"
  (cd "$REPO" && gate_run "$tool" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/$fixture.expected$EXE" \
    ${DECL_TARGET[@]+"${DECL_TARGET[@]}"} --pipeline typed --prelude --probe-phase) > "$WORK/$fixture.expected.log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ "$rc" -eq 1 ] && [ ! -e "$WORK/$fixture.expected$EXE" ] && grep -q '^iyi-compile-native: ' "$WORK/$fixture.expected.log"; then
      echo "decisive: $fixture refused: $(grep '^iyi-compile-native: ' "$WORK/$fixture.expected.log" | head -1 | cut -c1-160)"
      return 1
    fi
    return 2
  fi
  run_fixture "$WORK/$fixture.expected$EXE" "$fixture.expected" || return 2
  if [ "$RUN_KIND" = signal ]; then
    echo "decisive: $fixture ends by signal $RUN_STATUS"
    return 1
  fi
  [ "$RUN_KIND" = exit ] || return 2
  if [ "$RUN_STATUS" = 0 ] && cmp -s "$WORK/$fixture.expected.out" "$REPO/bench/fixtures/$fixture.expected"; then
    return 0
  fi
  echo "decisive: $fixture prints $(tr '\n' ' ' < "$WORK/$fixture.expected.out" | cut -c1-160)"
  return 1
}
# large_array_run TOOL: expected_run of pipeline_large_static_array, and its executable is under 1,000,000 bytes.
large_array_run() {
  local size
  expected_run "$1" pipeline_large_static_array || return
  size=$(wc -c < "$WORK/pipeline_large_static_array.expected$EXE" | tr -d ' ')
  [ "$size" -lt 1000000 ] && return 0
  echo "decisive: pipeline_large_static_array is $size bytes"
  return 1
}
large_array_mutation() {
  build_tool "$TOOL_SRC" "$WORK/prelude_tool" || return 2
  large_array_run "$WORK/prelude_tool$EXE"
}
# expected_mutation FIXTURE: expected_run with the tool rebuilt from the patched source.
expected_mutation() {
  build_tool "$TOOL_SRC" "$WORK/prelude_tool" || return 2
  expected_run "$WORK/prelude_tool$EXE" "$1"
}
prelude_runs_baseline=0
allocate_abstract_baseline=0
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  prelude_runs_baseline=1
  for fixture in $PRELUDE_RUNS; do
    rm -f "$WORK/$fixture.counter"
    if ! (cd "$REPO" && IYI_GATE_RUN_COUNTER="$WORK_NATIVE/$fixture.counter" gate_run "$IYI" build -o "$WORK_NATIVE/$fixture.prelude.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi") \
         > "$WORK/$fixture.prelude.hosted.log" 2>&1 || ! run_fixture "$WORK/$fixture.prelude.hosted$EXE" "$fixture.prelude.hosted" ||
       [ "$RUN_KIND" != exit ] || [ "$RUN_STATUS" != 0 ]; then
      echo "  FAIL: the hosted build of $fixture does not run ($RUN_KIND $RUN_STATUS)"
      cat "$WORK/$fixture.prelude.hosted.log"
      status=1; prelude_runs_baseline=0; continue
    fi
    rm -f "$WORK/$fixture.counter.hosted"
    [ ! -f "$WORK/$fixture.counter" ] || cp "$WORK/$fixture.counter" "$WORK/$fixture.counter.hosted"
    rc=0; prelude_run "$WORK/tool$EXE" "$fixture" || rc=$?
    if [ "$rc" -eq 0 ]; then
      echo "  $fixture prints what hosted prints"
    else
      echo "  FAIL: $fixture does not print what hosted prints (rc $rc)"
      cat "$WORK/$fixture.prelude.log"
      status=1; prelude_runs_baseline=0
    fi
  done
  for fixture in $EXPECTED_RUNS; do
    rc=0
    case "$fixture" in
      pipeline_large_static_array) large_array_run "$WORK/tool$EXE" || rc=$? ;;
      *) expected_run "$WORK/tool$EXE" "$fixture" || rc=$? ;;
    esac
    if [ "$rc" -eq 0 ]; then
      echo "  $fixture prints what its .expected file says"
    else
      echo "  FAIL: $fixture does not print what its .expected file says (rc $rc)"
      cat "$WORK/$fixture.expected.log"
      status=1; prelude_runs_baseline=0
    fi
  done
  # The abstract base's own arm of `new` on a virtual metaclass is the raise hosted's cleanup puts in place of the
  # `allocate` primitive: the program prints `a` and panics as hosted's does (status, stdout and stderr).
  allocate_abstract_baseline=1
  if closure_run_check "$WORK/tool$EXE" pipeline_allocate_abstract panic; then
    echo "  pipeline_allocate_abstract runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_allocate_abstract.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_allocate_abstract does not run as hosted's"
    status=1; allocate_abstract_baseline=0
  fi
fi

# A `run` that fails says what hosted says, to the byte: the command quoted as a shell reads it, the status, and each
# stream the program wrote, each line indented (macro_run_failure, macro_run_silent); a program that is not there, a call
# with no name, an argument that is undefined, and one outside the macro's package (macro_run_missing, macro_run_noargs,
# macro_run_undefined, macro_run_outside). Hosted's text is its first `Error:` to the end of its output and the port's the
# refusal (its phase and `macro control expansion` words dropped) to the end of its.
MACRO_RUN_REFUSALS="macro_run_failure macro_run_silent macro_run_missing macro_run_noargs macro_run_undefined macro_run_outside macro_run_dep/app/dep_env macro_run_dep/app/dep_read macro_run_dep/app/dep_exists macro_run_dep/app/dep_run macro_run_dep/app/dep_spoof macro_run_dep/app/dep_escape macro_run_dep/app/dep_two_env macro_run_dep/app/dep_two_read pipeline_macro_run_derive"
# macro_run_refusal TOOL FIXTURE: 0 when TOOL refuses FIXTURE with hosted's sentence ($WORK/FIXTURE.mrr.hosted.log) and writes
# nothing; 1 when it builds it or says another sentence; 2 otherwise.
macro_run_refusal() {
  local tool="$1" fixture="$2" rc=0 stem="${2//\//_}"
  rm -f "$WORK/$stem.mrr$EXE"
  (cd "$REPO" && IYI_CACHE_DIR="$WORK_NATIVE/mrcache" gate_run "$tool" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/$stem.mrr$EXE" \
     --pipeline typed --prelude --probe-phase) > "$WORK/$stem.mrr.log" 2>&1 || rc=$?
  if [ -e "$WORK/$stem.mrr$EXE" ]; then
    echo "decisive: $fixture is not refused"
    return 1
  fi
  [ "$rc" -eq 1 ] || return 2
  "$PY" - "$WORK/$stem.mrr.hosted.log" "$WORK/$stem.mrr.log" <<'PY' || { echo "decisive: $fixture is refused with another sentence than hosted's"; return 1; }
import re, sys
hosted = open(sys.argv[1], encoding="utf-8", errors="replace").read()
port = open(sys.argv[2], encoding="utf-8", errors="replace").read()
h = re.search(r"^Error: (.*)\Z", hosted, re.S | re.M)
marker = "iyi-compile-native: "
i = port.rfind(marker)
if not h or i < 0:
    sys.exit(2)
tail = re.sub(r"^[a-z]+: (macro control expansion: )?", "", port[i + len(marker):])
sys.exit(0 if h.group(1).rstrip() == tail.rstrip() else 1)
PY
  return 0
}
macro_run_baseline=1
for fixture in $MACRO_RUN_REFUSALS; do
  stem="${fixture//\//_}"
  hs=0
  (cd "$REPO" && IYI_CACHE_DIR="$WORK_NATIVE/mrcache" gate_run "$IYI" build -o "$WORK_NATIVE/$stem.mrr.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi") \
    > "$WORK/$stem.mrr.hosted.log" 2>&1 || hs=$?
  if [ "$hs" -ne 1 ]; then
    echo "  FAIL: hosted does not refuse $fixture"
    head -8 "$WORK/$stem.mrr.hosted.log"
    status=1; macro_run_baseline=0; continue
  fi
  rc=0; macro_run_refusal "$WORK/tool$EXE" "$fixture" || rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "  $fixture refused by hosted and native with one sentence"
  else
    echo "  FAIL: the native tool does not refuse $fixture with hosted's sentence (rc $rc)"
    grep -v '^\[phase\]' "$WORK/$stem.mrr.log" | head -6
    status=1; macro_run_baseline=0
  fi
done

# macro_run_cache TOOL: 0 when TOOL's builds of a program a macro runs, made one after another with one cache directory,
# each print what hosted's print (the program imports `sel` from the module search path):
#   1. the path A:B, A holding no sel.iyi (B's is loaded);  2. the same path once A holds one (A's is loaded: the build
#   that loaded B's looked in A first, and a cached program must not outlive that);  3. ./A from one directory and
#   4. ./A from another (the same spelling is two directories). Prints the steps that differ and returns 1.
# Hosted's own build cannot take steps 3 and 4 on Windows: the program the macro runs is built with that relative entry
# and does not find the prelude ("can't find file 'iyi/prelude'", measured on tssh at 4d761da1a), so the Windows host
# makes the first two.
# macro_run_cache_told KIND STEP: which build of the cache check ended without a program, and what it printed.
macro_run_cache_told() {
  echo "  no program from the $1 build of step $2:"
  tail -n 12 "$WORK/mrc_$1.log"
}
macro_run_cache() {
  local tool="$1" kind d="$WORK/mrc" dn="$WORK_NATIVE/mrc" sep=: step got want rc=0 steps="1 2 3 4" expect="B A A C "
  [ "$HOST_OS" = windows ] && sep=';' steps="1 2" expect="B A "
  # The program is run here, so it is built for this host's own target (the default target is darwin's).
  local own_target=()
  [ -n "$OWN_TARGET" ] && own_target=(--target "$OWN_TARGET")
  rm -rf "$d"; mkdir -p "$d/A" "$d/B" "$d/other/A" "$d/app"
  printf 'module sel\n\npub def pick : String\n  "B"\nend\n' > "$d/B/sel.iyi"
  printf 'module sel\n\npub def pick : String\n  "C"\nend\n' > "$d/other/A/sel.iyi"
  printf 'import sel::{pick}\nputs "puts #{pick.inspect}"\n' > "$d/app/g.iyi"
  printf '{{ run("./g") }}\n' > "$d/app/m.iyi"
  for kind in hosted port; do
    local answers=""
    for step in $steps; do
      local cwd="$dn" ip="$dn/A$sep$dn/B$sep$REPO_NATIVE/src" exe="$WORK_NATIVE/mrc_$kind$EXE"
      if [ "$step" = 2 ]; then
        printf 'module sel\n\npub def pick : String\n  "A"\nend\n' > "$d/A/sel.iyi"
      elif [ "$step" -ge 3 ]; then
        ip="./A$sep$REPO_NATIVE/src"
        [ "$step" = 4 ] && cwd="$dn/other"
      fi
      rm -f "$WORK/mrc_$kind$EXE"
      if [ "$kind" = hosted ]; then
        (cd "$cwd" && IYI_PATH="$ip" IYI_CACHE_DIR="$dn/cache_$kind" gate_run "$IYI" build -o "$exe" "$dn/app/m.iyi") > "$WORK/mrc_$kind.log" 2>&1 || { macro_run_cache_told "$kind" "$step"; return 2; }
      else
        (cd "$cwd" && IYI_PATH="$ip" IYI_CACHE_DIR="$dn/cache_$kind" gate_run "$tool" "$dn/app/m.iyi" -o "$exe" \
           ${own_target[@]+"${own_target[@]}"} --pipeline typed --prelude --probe-phase) > "$WORK/mrc_$kind.log" 2>&1 || { macro_run_cache_told "$kind" "$step"; return 2; }
      fi
      answers="$answers$(gate_run "$WORK/mrc_$kind$EXE" 2>&1 | tr -d '\r\n') "
    done
    if [ "$kind" = hosted ]; then want="$answers"; else got="$answers"; fi
    rm -rf "$d/A/sel.iyi"
  done
  [ "$want" = "$expect" ] || { echo "  hosted's builds print: $want, expected: $expect"; return 2; }
  [ "$got" = "$want" ] && return 0
  echo "decisive: the builds print: $got, hosted's print: $want"
  return 1
}
macro_run_cache_mutation() {
  build_tool "$TOOL_SRC" "$WORK/mc_tool" || return 2
  macro_run_cache "$WORK/mc_tool$EXE"
}
# macro_run_mutation FIXTURE: macro_run_refusal with the tool rebuilt from the patched source.
macro_run_mutation() {
  build_tool "$TOOL_SRC" "$WORK/mr_tool" || return 2
  macro_run_refusal "$WORK/mr_tool$EXE" "$1"
}
# The cache check runs once its function is defined (the refusal loop above and its baseline flag come first).
rc=0; macro_run_cache "$WORK/tool$EXE" || rc=$?
if [ "$rc" -eq 0 ]; then
  echo "  macro run cache: a search path that gains an earlier file, and a path spelled the same from two directories, answer as hosted"
else
  echo "  FAIL: the native tool's cached run programs go stale (rc $rc)"
  status=1; macro_run_baseline=0
fi
# R-3 (SPEC.md): a `.iyi` file may not replace a method or a macro another file or the prelude wrote. Each refusal
# fixture is refused by hosted and by the port with one sentence: hosted's first `Error:` line is the port's
# `declarations` refusal. pipeline_r3_own replaces only its own definitions, which R-3 allows, and is declared. Both
# compilers run from the checkout, as the sentence names a file by its path from the working directory.
R3_REFUSALS="pipeline_r3_method pipeline_r3_macro pipeline_r3_prelude pipeline_r3_module pipeline_r3_module_method"
# r3_refusal TOOL FIXTURE: 0 when TOOL refuses FIXTURE in its declarations with hosted's sentence
# ($WORK/FIXTURE.r3.hosted) and writes nothing; 1 when it writes the executable or says another sentence; 2 otherwise.
r3_refusal() {
  local tool="$1" fixture="$2" rc=0
  rm -f "$WORK/$fixture.r3$EXE"
  (cd "$REPO" && gate_run "$tool" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/$fixture.r3$EXE" --pipeline typed --prelude --probe-phase) \
    > "$WORK/$fixture.r3.log" 2>&1 || rc=$?
  if [ -e "$WORK/$fixture.r3$EXE" ]; then
    echo "decisive: $fixture is not refused"
    return 1
  fi
  [ "$rc" -eq 1 ] || return 2
  sed -n 's/^iyi-compile-native: declarations: /Error: /p' "$WORK/$fixture.r3.log" > "$WORK/$fixture.r3.native"
  [ -s "$WORK/$fixture.r3.native" ] || return 2
  cmp -s "$WORK/$fixture.r3.native" "$WORK/$fixture.r3.hosted" && return 0
  echo "decisive: $fixture is refused with: $(cut -c1-160 "$WORK/$fixture.r3.native")"
  return 1
}
# r3_own TOOL: 0 when TOOL declares pipeline_r3_own, 1 when it refuses it in its declarations, 2 otherwise.
r3_own() {
  local tool="$1"
  (cd "$REPO" && gate_run "$tool" "$REPO_NATIVE/bench/fixtures/pipeline_r3_own.iyi" -o "$WORK_NATIVE/pipeline_r3_own.r3$EXE" --pipeline typed --prelude --probe-phase) \
    > "$WORK/pipeline_r3_own.r3.log" 2>&1
  grep -q '^\[phase\] declarations: pass$' "$WORK/pipeline_r3_own.r3.log" && return 0
  if grep -q '^declarations: fail: ' "$WORK/pipeline_r3_own.r3.log"; then
    echo "decisive: pipeline_r3_own is refused: $(sed -n 's/^declarations: fail: //p' "$WORK/pipeline_r3_own.r3.log" | head -1 | cut -c1-160)"
    return 1
  fi
  return 2
}
r3_mutation() {
  build_tool "$TOOL_SRC" "$WORK/r3_tool" || return 2
  if [ "$1" = own ]; then r3_own "$WORK/r3_tool$EXE"; else r3_refusal "$WORK/r3_tool$EXE" "$1"; fi
}
r3_baseline=1
for fixture in $R3_REFUSALS; do
  hs=0
  (cd "$REPO" && gate_run "$IYI" build -o "$WORK_NATIVE/$fixture.r3.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi") > "$WORK/$fixture.r3.hosted.log" 2>&1 || hs=$?
  grep '^Error: ' "$WORK/$fixture.r3.hosted.log" | head -1 > "$WORK/$fixture.r3.hosted"
  if [ "$hs" -ne 1 ] || ! grep -q '(SPEC.md R-3)$' "$WORK/$fixture.r3.hosted"; then
    echo "  FAIL: hosted does not refuse $fixture by R-3"
    head -8 "$WORK/$fixture.r3.hosted.log"
    status=1; r3_baseline=0; continue
  fi
  rc=0; r3_refusal "$WORK/tool$EXE" "$fixture" || rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "  $fixture refused by hosted and native: $(cut -c8-90 "$WORK/$fixture.r3.hosted")..."
  else
    echo "  FAIL: the native tool does not refuse $fixture with hosted's sentence (rc $rc)"
    cat "$WORK/$fixture.r3.hosted"
    grep -v '^\[phase\]' "$WORK/$fixture.r3.log" | head -4
    status=1; r3_baseline=0
  fi
done
if gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_r3_own.hosted$EXE" "$REPO_NATIVE/bench/fixtures/pipeline_r3_own.iyi" > "$WORK/pipeline_r3_own.hosted.log" 2>&1 &&
   r3_own "$WORK/tool$EXE"; then
  echo "  pipeline_r3_own declared by hosted and native: a file replaces its own definitions, and private ones replace none"
else
  echo "  FAIL: pipeline_r3_own is not declared by both compilers"
  cat "$WORK/pipeline_r3_own.hosted.log"
  grep -v '^\[phase\]' "$WORK/pipeline_r3_own.r3.log" | head -4
  status=1; r3_baseline=0
fi
# A private top-level def is its file's: pipeline_private_other calls the one its required file wrote, which hosted
# refuses as undefined, and the port refuses in its bodies with hosted's sentence and writes nothing.
private_hs=0
(cd "$REPO" && gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_private_other.hosted$EXE" "$REPO_NATIVE/bench/fixtures/pipeline_private_other.iyi") \
  > "$WORK/pipeline_private_other.hosted.log" 2>&1 || private_hs=$?
grep '^Error: ' "$WORK/pipeline_private_other.hosted.log" | head -1 > "$WORK/pipeline_private_other.hosted"
rm -f "$WORK/pipeline_private_other.pv$EXE"
(cd "$REPO" && gate_run "$WORK/tool$EXE" "$REPO_NATIVE/bench/fixtures/pipeline_private_other.iyi" -o "$WORK_NATIVE/pipeline_private_other.pv$EXE" \
  --pipeline typed --prelude --probe-phase) > "$WORK/pipeline_private_other.pv.log" 2>&1
sed -n 's/^iyi-compile-native: bodies: /Error: /p' "$WORK/pipeline_private_other.pv.log" | head -1 > "$WORK/pipeline_private_other.native"
if [ "$private_hs" -eq 1 ] && grep -qx "Error: undefined local variable or method 'hidden' for top-level" "$WORK/pipeline_private_other.hosted" &&
   [ ! -e "$WORK/pipeline_private_other.pv$EXE" ] && cmp -s "$WORK/pipeline_private_other.native" "$WORK/pipeline_private_other.hosted"; then
  echo "  pipeline_private_other refused by hosted and native: $(cut -c8- "$WORK/pipeline_private_other.hosted")"
else
  echo "  FAIL: pipeline_private_other is not refused by both compilers with hosted's sentence"
  cat "$WORK/pipeline_private_other.hosted"
  grep -v '^\[phase\]' "$WORK/pipeline_private_other.pv.log" | head -4
  status=1
fi
# A proc pointer to a private top-level def calls the def its file wrote: hosted builds pipeline_private_proc_pointer,
# and the port types it (its bodies pass) before it refuses the pointer's lowering by name.
# private_pointer TOOL: 0 when TOOL's bodies pass on the fixture, 1 when its bodies refuse it, 2 otherwise.
private_pointer() {
  "$1" "$REPO_NATIVE/bench/fixtures/pipeline_private_proc_pointer.iyi" -o "$WORK_NATIVE/pipeline_private_proc_pointer.pp$EXE" \
    --pipeline typed --prelude --probe-phase > "$WORK/pipeline_private_proc_pointer.pp.log" 2>&1
  grep -q '^\[phase\] bodies: pass$' "$WORK/pipeline_private_proc_pointer.pp.log" && return 0
  if grep -q '^bodies: fail: ' "$WORK/pipeline_private_proc_pointer.pp.log"; then
    echo "decisive: pipeline_private_proc_pointer is refused: $(sed -n 's/^bodies: fail: //p' "$WORK/pipeline_private_proc_pointer.pp.log" | head -1 | cut -c1-160)"
    return 1
  fi
  return 2
}
pointer_mutation() {
  build_tool "$TOOL_SRC" "$WORK/pointer_tool" || return 2
  private_pointer "$WORK/pointer_tool$EXE"
}
pointer_baseline=0
if gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_private_proc_pointer.hosted$EXE" "$REPO_NATIVE/bench/fixtures/pipeline_private_proc_pointer.iyi" \
     > "$WORK/pipeline_private_proc_pointer.hosted.log" 2>&1 && private_pointer "$WORK/tool$EXE"; then
  pointer_baseline=1
  echo "  pipeline_private_proc_pointer built by hosted and typed by native"
else
  echo "  FAIL: pipeline_private_proc_pointer is not built by hosted and typed by native"
  cat "$WORK/pipeline_private_proc_pointer.hosted.log"
  grep -v '^\[phase\]' "$WORK/pipeline_private_proc_pointer.pp.log" | head -4
  status=1
fi
# A private top-level def's default forms forward to its full form, which hosted instantiates for the program, not the
# file (call.cr lookup_matches_checking_expansion): pipeline_private_default_expand defines `say` under the file's
# scope for each call it writes and once more without the file for the forwarded calls. Hosted keys each typed def by
# the def itself, so two files' private defs of one parameter list are typed apart, file instances
# (pipeline_private_default_file: each file's default form reaches its own def) and program instances
# (pipeline_private_default_program: each is typed from its own body while the other's is typed) alike. The port's
# module defines the same `say` functions as hosted's (each file written by its base name), and the executables of the
# first two print what hosted's print. The program instances of both files share one name, a hosted bug the port
# copies (src/compiler/lower/NEEDS.md), so pipeline_private_default_program's calls recurse without end and are not run.
PRIVATE_EXPANDS="pipeline_private_default_expand pipeline_private_default_file pipeline_private_default_program"
# private_expand_names IR: the `say` functions IR defines, one per line, sorted, each file written by its base name. An
# MSVC target escapes a symbol's punctuation as `.XX.` (`*` is `.2A.`, `<` is `.3C.`) and leaves it unquoted, and a
# Windows path is spelled with `\`, so names are read back unescaped and cut at the last `/` or `\`.
private_expand_names() {
  perl -ne 'next unless /^define [^@]*@(?:"([^"]*)"|([^\s(]+))\(/; my $n = defined $1 ? $1 : $2;
    $n =~ s/\.([0-9A-F]{2})\./chr hex $1/ge; next unless $n =~ /^\*(?:.*\.iyi::)?say</;
    $n =~ s#^\*.*[/\\]([^/\\]*\.iyi::say<)#*$1#; print "$n\n"' "$1" | LC_ALL=C sort -u
}
# private_expand_run TOOL FIXTURE: 0 when TOOL's module of FIXTURE defines hosted's `say` functions, 1 when it defines
# others, 2 when it does not build the module.
private_expand_run() {
  rm -f "$WORK/$2.expand.ll"
  "$1" "$REPO_NATIVE/bench/fixtures/$2.iyi" -o "$WORK_NATIVE/$2.expand.ll" \
    ${DECL_TARGET[@]+"${DECL_TARGET[@]}"} --pipeline typed --prelude --emit ir -O0 > "$WORK/$2.expand.log" 2>&1 || return 2
  private_expand_names "$WORK/$2.expand.ll" > "$WORK/$2.expand.port.names"
  cmp -s "$WORK/$2.expand.port.names" "$WORK/$2.expand.hosted.names" && return 0
  echo "decisive: $2 defines $(tr '\n' ' ' < "$WORK/$2.expand.port.names")"
  return 1
}
private_expand_mutation() {
  build_tool "$TOOL_SRC" "$WORK/private_expand_tool" || return 2
  private_expand_run "$WORK/private_expand_tool$EXE" "$1"
}
# The names each fixture's hosted module must define for its check to mean anything, one per line.
private_expand_expected() {
  case "$1" in
    pipeline_private_default_expand) printf '%s\n' '*say<String, Bool, Int32>:Int32' '*pipeline_private_default_expand.iyi::say<String, Bool, Int32>:Int32' ;;
    pipeline_private_default_file) printf '%s\n' '*say<Int32, Int32>:Int32' '*say<Int32, String>:Int32' '*other.iyi::say<Int32>:Int32' ;;
    pipeline_private_default_program) printf '%s\n' '*say<Int32, Int32>:Int32' '*other.iyi::say<Int32, Int32>:Int32' '*pipeline_private_default_program.iyi::say<Int32>:Int32' ;;
  esac
}
private_expand_ok=""
for fixture in $PRIVATE_EXPANDS; do
  mkdir -p "$WORK/$fixture.expand_h"
  hosted_ok=0
  if gate_run "$IYI" build --single-module --emit llvm-ir --no-debug -o "$WORK_NATIVE/$fixture.expand_h/hosted$EXE" \
       "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$fixture.expand.hosted.log" 2>&1 &&
     private_expand_names "$WORK/$fixture.expand_h/hosted.ll" > "$WORK/$fixture.expand.hosted.names"; then
    private_expand_expected "$fixture" > "$WORK/$fixture.expand.expected"
    if grep -Fxvf "$WORK/$fixture.expand.hosted.names" "$WORK/$fixture.expand.expected" > /dev/null; then hosted_ok=0; else hosted_ok=1; fi
  fi
  if [ "$hosted_ok" -ne 1 ]; then
    echo "  FAIL: hosted's module of $fixture does not define $(private_expand_expected "$fixture" | tr '\n' ' ')"
    cat "$WORK/$fixture.expand.hosted.names" 2>/dev/null
    awk 'NR<=12' "$WORK/$fixture.expand.hosted.log"
    status=1
    continue
  fi
  rc=0; private_expand_run "$WORK/tool$EXE" "$fixture" || rc=$?
  if [ "$rc" -eq 0 ]; then
    private_expand_ok="$private_expand_ok $fixture"
    echo "  $fixture defines hosted's functions: $(tr '\n' ' ' < "$WORK/$fixture.expand.port.names")"
  else
    echo "  FAIL: $fixture does not define hosted's functions (rc $rc)"
    cat "$WORK/$fixture.expand.hosted.names" "$WORK/$fixture.expand.port.names" 2>/dev/null
    awk 'NR<=12' "$WORK/$fixture.expand.log"
    status=1
  fi
done
case " $private_expand_ok " in *" pipeline_private_default_expand "*)
  prove_mutation "a default form's forwarded call to a private top-level def reaches the file's instance" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    program_instance = node.expansion && node.obj.nil? && !@program.private_def_scope(original_def).nil?' \
    '    program_instance = false' -- \
    private_expand_mutation pipeline_private_default_expand || status=1
  prove_mutation "a private def's file instance and its program instance share one typing key" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    if file_scope = @program.private_def_scope(target_def)' \
    '    if (file_scope = @program.private_def_scope(target_def)) && false' -- \
    private_expand_mutation pipeline_private_default_expand || status=1
  ;;
esac
case " $private_expand_ok " in *" pipeline_private_default_file "*)
  prove_mutation "two files' private defs of one parameter list share one typing key" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      key << "|file=" << file_scope.name' '      key << "|file"' -- \
    private_expand_mutation pipeline_private_default_file || status=1
  ;;
esac
case " $private_expand_ok " in *" pipeline_private_default_program "*)
  prove_mutation "two files' program instances of their private defs share one typing key" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    elsif (written = target_def.origin) && (program_scope = @program.private_def_scope(written))' \
    '    elsif (written = target_def.origin) && (program_scope = @program.private_def_scope(written)) && false' -- \
    private_expand_mutation pipeline_private_default_program || status=1
  ;;
esac
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for fixture in pipeline_private_default_expand pipeline_private_default_file; do
    if closure_run_check "$WORK/tool$EXE" "$fixture"; then
      echo "  $fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$fixture.runcheck.typed.out")"
    else
      echo "  FAIL: $fixture does not run as hosted's"
      status=1
    fi
  done
else
  host_limited "selfhost_pipeline: the run checks of pipeline_private_default_expand and pipeline_private_default_file need a host that runs the programs they build"
fi
# A macro defined below the top-level code that calls it is refused (hosted semantic_visitor.cr 2117-2122): each
# fixture is refused by hosted, and in the port's bodies with hosted's sentence, and the port writes nothing.
LATE_MACROS="pipeline_macro_later pipeline_macro_later_private pipeline_macro_later_array pipeline_macro_later_hash pipeline_macro_later_hkey pipeline_macro_later_wrap pipeline_macro_later_block pipeline_macro_later_path pipeline_macro_later_proc"
# late_refusal TOOL FIXTURE: 0 when TOOL refuses FIXTURE in its bodies with hosted's sentence ($WORK/FIXTURE.late.hosted)
# and writes nothing; 1 when it writes the executable or says another sentence; 2 otherwise.
late_refusal() {
  local tool="$1" fixture="$2" rc=0
  rm -f "$WORK/$fixture.late$EXE"
  gate_run "$tool" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/$fixture.late$EXE" --pipeline typed --prelude --probe-phase \
    > "$WORK/$fixture.late.log" 2>&1 || rc=$?
  if [ -e "$WORK/$fixture.late$EXE" ]; then
    echo "decisive: $fixture is not refused"
    return 1
  fi
  [ "$rc" -eq 1 ] || return 2
  sed -n 's/^iyi-compile-native: bodies: /Error: /p' "$WORK/$fixture.late.log" | head -1 > "$WORK/$fixture.late.native"
  [ -s "$WORK/$fixture.late.native" ] || return 2
  cmp -s "$WORK/$fixture.late.native" "$WORK/$fixture.late.hosted" && return 0
  echo "decisive: $fixture is refused with: $(cut -c1-160 "$WORK/$fixture.late.native")"
  return 1
}
late_mutation() {
  build_tool "$TOOL_SRC" "$WORK/late_tool" || return 2
  late_refusal "$WORK/late_tool$EXE" "$1"
}
late_baseline=1
for fixture in $LATE_MACROS; do
  hs=0
  gate_run "$IYI" build -o "$WORK_NATIVE/$fixture.late.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$fixture.late.hosted.log" 2>&1 || hs=$?
  grep '^Error: ' "$WORK/$fixture.late.hosted.log" | head -1 > "$WORK/$fixture.late.hosted"
  if [ "$hs" -ne 1 ] || ! grep -qx "Error: macro 'pm' must be defined before this point but is defined later" "$WORK/$fixture.late.hosted"; then
    echo "  FAIL: hosted does not refuse $fixture as a macro defined later"
    head -8 "$WORK/$fixture.late.hosted.log"
    status=1; late_baseline=0; continue
  fi
  rc=0; late_refusal "$WORK/tool$EXE" "$fixture" || rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "  $fixture refused by hosted and native: $(cut -c8- "$WORK/$fixture.late.hosted")"
  else
    echo "  FAIL: the native tool does not refuse $fixture with hosted's sentence (rc $rc)"
    grep -v '^\[phase\]' "$WORK/$fixture.late.log" | head -4
    status=1; late_baseline=0
  fi
done

TOP_LEVEL_SRC="$REPO/src/compiler/semantic/top_level.iyi"
if [ "$decl_baseline" -eq 1 ]; then
  prove_mutation "a required file is declared before the file that requires it" "$COMPILER_SRC" \
    '      units << mod_info unless mod_info.filename.ends_with?("/iyi/prelude.iyi") || mod_info.filename == entry.filename' \
    '      units.insert(units.size - 1, mod_info) unless mod_info.filename.ends_with?("/iyi/prelude.iyi") || mod_info.filename == entry.filename' \
    -- decl_mutation lower_decl_has_constant 93 || status=1
  prove_mutation "a file a require loads first runs as an initialiser when an import names it later" "$LOADER_SRC" \
    '      info.loads.each_value { |list| list.each { |fn| imported.delete(fn) } }' '      nil' \
    -- decl_mutation lower_decl_required_module 123 || status=1
  prove_mutation "a macro written again does not take the first one's place" "$TOP_LEVEL_SRC" \
    '        if macro_overrides?(a_macro, l[i])' '        if false' \
    -- decl_mutation lower_macro_redefined 2 || status=1
  prove_mutation "a private top-level def is the program's" "$TOP_LEVEL_SRC" \
    '      @program.add_private_def(node, written.filename)' '      target_type.add_def(node)' \
    -- decl_mutation lower_decl_private 143 || status=1
  prove_mutation "a private top-level macro is the program's" "$TOP_LEVEL_SRC" \
    '      holder = @program.file_module(written.filename)' '      nil' \
    -- decl_mutation lower_decl_private_macro 12 || status=1
  # A def that reads `@type` in a macro is copied onto each subclass a virtual call reaches; without the copy, or
  # without the parser's mark on such a def, `@type` expands for the base only (Kid's tag 1, Grandkid's width 4).
  # Without the copy's `self` restriction naming the base, Grandkid's `pick(Base)` finds no copy and expands for Base.
  prove_mutation "a macro def is not copied onto a subclass a virtual call reaches" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      if copies_macro_defs && found.empty?' '      if false' \
    -- decl_mutation lower_macro_type_subclass 118 || status=1
  prove_mutation "a def reading @type in a macro is not marked as a macro def" "$REPO/src/compiler/syntax/parser.iyi" \
    '      @is_macro_def = true if @in_macro_expression && @token.value == "@type"' '      nil' \
    -- decl_mutation lower_macro_type_subclass 118 || status=1
  prove_mutation "a macro def's self restriction names the subclass while its copy is looked up" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      @self_restrictions[match.definition.node_id] = base if match.definition.macro_def' '      nil' \
    -- decl_mutation lower_macro_type_subclass 118 || status=1
  # A generic instance's copy goes on its generic type once the walk is done, where Box(UInt8)'s `@type.methods` sees
  # it; put on the instance, or not put anywhere, Box's methods stay 1. (Adding each copy during the walk instead of
  # after it changes no program here: only another instance of the same generic could find an earlier copy as its
  # own, and it would take that copy instead of a new one, which expands for its receiver all the same.)
  prove_mutation "a generic instance's macro-def copy is put on the instance, not its generic type" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    change_owner = subtype.as(GenericInstanceType).generic_type if subtype.is_a?(GenericInstanceType)' '    nil' \
    -- decl_mutation lower_macro_type_generic 236 || status=1
  prove_mutation "the macro-def copies are not added to their subtypes after the walk" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    copies.each { |copy| @program.lay_copy(copy[0], copy[1]) }' '    nil' \
    -- decl_mutation lower_macro_type_generic 236 || status=1
  # A class joins its superclass's subclasses after its body; joined at the declaration, a subclass nested in the
  # body takes the later type id (Outer 3 and Outer::In 2 below Base, Foo above Foo::Bar: 140).
  prove_mutation "a class joins its superclass's subclasses at the declaration" "$TOP_LEVEL_SRC" \
    '      subclass_of = superclass' '      superclass.register_subclass_after_body(type)' \
    -- decl_mutation lower_subclass_order 8 || status=1
  # The macro def is copied onto each subclass's metaclass too; without that copy `@type` is Base for all (28), and
  # a String-returning class method on a Base+.class an `if` picks names Base three times (188).
  prove_mutation "a macro def is not copied onto a subclass's metaclass a virtual metaclass call reaches" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    copies_macro_defs = base_matches.matches.any?' '    copies_macro_defs = !metaclass && base_matches.matches.any?' \
    -- decl_mutation lower_virtual_metaclass_macro 70 || status=1
  prove_mutation "a macro def returning its type's name is not copied onto a subclass's metaclass" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    copies_macro_defs = base_matches.matches.any?' '    copies_macro_defs = !metaclass && base_matches.matches.any?' \
    -- decl_mutation lower_virtual_metaclass_name 179 || status=1
  # `is_a?` with a metaclass restriction filters the value's type by the metaclass (codegen.cr codegen_type_filter);
  # restricted by its instance type instead, Own.class leaves no common descendent with Base+.class and the test is
  # false, both where an `if` folds it (static_is_a) and where it is lowered (codegen_is_a).
  prove_mutation "an if folds is_a? with a metaclass restriction as its instance type" "$REPO/src/compiler/types/indirection.iyi" \
    '    filtered = TypeIntersect.common_descendent(program, ot, remove_indirection(tested))' \
    '    filtered = TypeIntersect.common_descendent(program, ot, tested.is_a?(Compiler::Semantic::TopLevel::MetaclassType) ? tested.as(Compiler::Semantic::TopLevel::MetaclassType).instance_type : tested)' \
    -- decl_mutation lower_metaclass_is_a 117 || status=1
  prove_mutation "is_a? with a metaclass restriction is lowered as its instance type" "$REPO/src/compiler/lower/lower.iyi" \
    '  filtered = TypeIntersect.common_descendent(low.analysed.program, ot, const_t.as(Type))' \
    '  filtered = TypeIntersect.common_descendent(low.analysed.program, ot, const_t.is_a?(MetaclassType) ? const_t.as(MetaclassType).instance_type : const_t.as(Type))' \
    -- decl_mutation lower_metaclass_is_a 117 || status=1
  # `self` in a splatted restriction of a macro def copied onto Kid is Base, as outside a splat; read as the copy's
  # owner, the tuple does not match on Kid and the other overload answers (49).
  prove_mutation "a splatted restriction reads self as the copy's owner" "$REPO/src/compiler/semantic/restrictions.iyi" \
    '        inner = ArgRestriction.restrict_argument(ts, scope, type_var, types[i], owner, free, bound, self_type)' \
    '        inner = ArgRestriction.restrict_argument(ts, scope, type_var, types[i], owner, free, bound)' \
    -- decl_mutation lower_restrict_splat_self 43 || status=1
  # A class written under a generic instance joins the instance's subclasses when its superclass is resolved; left
  # out, it is numbered after the generic family.
  prove_mutation "a class written under a generic instance does not join the instance's subclasses" "$TOP_LEVEL_SRC" \
    '      owner.set_superclass(resolved, owner.superclass_display) unless old == resolved' \
    '      owner.set_superclass(resolved, owner.superclass_display, false) unless old == resolved' \
    -- decl_mutation lower_generic_subclass_order 71 || status=1
  # A proc literal's type and a named tuple are the program's one instance of their spelling, recorded under their
  # generic (hosted program.proc_of, named_tuple_of); made apart, each is numbered after Object in the metaclass walk.
  prove_mutation "a proc literal's type is made apart from Proc's instances" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      set_type(node, TypeQueries.proc_of(@program, arg_types, final))' \
    '      set_type(node, ProcInstanceType.new(@program, arg_types, final))' \
    -- decl_mutation lower_builtin_instance_ids 109 || status=1
  prove_mutation "a named tuple is made apart from NamedTuple's instances" "$REPO/src/compiler/types/instances.iyi" \
    '    TypeQueries.named_tuple_of(@program, entries)' \
    '    NamedTupleInstanceType.new(@program, entries)' \
    -- decl_mutation lower_builtin_instance_ids 109 || status=1
  # An instance of a generic module implements its generic type (hosted GenericInstanceType#implements?, types.cr
  # 2457-2460), so what that generic includes (Plain), and its own parents at its arguments (Type#implements?: Cmp(Int32));
  # a Base+ narrowed by the uninstantiated generic module is the subclasses that include an instance of it
  # (type_intersect.cr 200). Without each, Kid, Gb(Int32) and Lone lose marks.
  prove_mutation "an instance of a generic module does not implement its generic type" "$REPO/src/compiler/types/types.iyi" \
    '    @generic_type.subtype_of?(target)' '    false' \
    -- decl_mutation lower_generic_module_is_a 33 || status=1
  prove_mutation "an instance of a generic module does not implement its own parents at its arguments" "$REPO/src/compiler/types/types.iyi" \
    '      return true if parent.subtype_of?(target)' '      next if parent.subtype_of?(target)' \
    -- decl_mutation lower_generic_module_is_a 33 || status=1
  prove_mutation "a virtual type narrowed by an uninstantiated generic module meets none of its subclasses" "$REPO/src/compiler/types/intersect.iyi" \
    '    if module_like?(t2) || t2.is_a?(GenericModuleType) || t2.is_a?(GenericTraitType)' \
    '    if module_like?(t2) || t2.is_a?(GenericTraitType)' \
    -- decl_mutation lower_generic_module_is_a 33 || status=1
  # A Base+ narrowed by a module a generic class includes holds Gb itself; a call looks each member up on its own (hosted
  # call.cr lookup_matches_in(UnionType), Gb over its including types in Gb's place, Hb(Int8) alone too), and a later
  # instance adds its arm; a metaclass id is stored into a union (`Int32 | Kid.class`). A restriction `Named(T)` with a
  # free T is met through a type's parents (restrictions.cr 1006-1013), T bound to the ancestor instance's argument.
  # (The merge of the narrowed value's classes into Base+.class is held by lower_core_1's function check.)
  # Proven in keep-going mode, like the twice-met dedup above: in normal mode the merged receiver still
  # dispatches `nm` right for every live value (the mutant exits 74, as the baseline does), but the probe
  # that types the call over Base records undefined method 'nm' for Base, which keep-going stands as a refusal.
  union_merge_mutation_check() {
    build_tool "$TOOL_SRC" "$WORK/union_merge_tool" || return 2
    local rc=0
    rm -f "$WORK/union_merge$EXE"
    gate_run "$WORK/union_merge_tool$EXE" "$REPO_NATIVE/bench/fixtures/pipeline_generic_module_late_instance.iyi" -o "$WORK_NATIVE/union_merge$EXE" ${DECL_TARGET[@]+"${DECL_TARGET[@]}"} \
      --pipeline typed --probe-phase --keep-going > "$WORK/union_merge.log" 2>&1 || rc=$?
    if [ "$rc" -eq 1 ] && grep -Fq "undefined method 'nm' for Base" "$WORK/union_merge.log"; then
      echo "decisive: the merged receiver refuses nm in keep-going mode"
      return 1
    fi
    if [ "$rc" -eq 0 ]; then
      echo "decisive: the mutant typed pipeline_generic_module_late_instance clean in keep-going mode"
      return 0
    fi
    cat "$WORK/union_merge.log"
    return 2
  }
  prove_mutation "a call on a narrowed union holding a generic class merges its members into Base+" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    TypeIntersect.union_or_nil(@program, members).as(Type)' '    @program.type_merge(members)' \
    -- union_merge_mutation_check || status=1
  # A generic restriction's free variables bind as hosted's restrict walk binds them (restrictions.cr Type#restrict
  # (Generic), UnionType#restrict, VirtualType#restrict): parameters left to right, a union's first member that meets
  # it, the parents in order with non-generic modules left out, the written generic told by its full name; a virtual
  # argument through its subclasses; `Named(V)` with the owner's V through a type's parents; and a path is no
  # restriction of a generic written with the other def's free variables (Path#restriction_of?(Generic)).
  prove_mutation "a union argument does not bind a generic restriction's free variables" "$REPO/src/compiler/semantic/restrictions.iyi" \
    '        return true if FreeBindings.bind_generic(node, member, free, bound, ts, seen, scope, owner, self_type)' '        next' \
    -- decl_mutation pipeline_generic_restriction_bind 254 || status=1
  prove_mutation "a generic restriction is told from another generic by its last name only" "$REPO/src/compiler/semantic/restrictions.iyi" \
    '    return true if full == written || (!name_node.as(Path).global && full.ends_with?("::" + written))' \
    '    return generic.name == name_node.as(Path).names.last' \
    -- decl_mutation pipeline_generic_restriction_bind 254 || status=1
  prove_mutation "a generic restriction's parent walk goes into non-generic modules" "$REPO/src/compiler/semantic/restrictions.iyi" \
    '      next if parent.is_a?(NonGenericModuleType) || (parent.is_a?(TraitType) && !parent.is_a?(GenericTraitType))
      # Each parent in turn' \
    '      # Each parent in turn' \
    -- decl_mutation pipeline_generic_restriction_bind 254 || status=1
  prove_mutation "a virtual argument does not meet a generic restriction through its subclasses" "$REPO/src/compiler/semantic/restrictions.iyi" \
    '    if arg_type.is_a?(VirtualType)
      # Hosted VirtualType#restrict(Generic)' '    if false
      # Hosted VirtualType#restrict(Generic)' \
    -- decl_mutation pipeline_generic_restriction_bind 254 || status=1
  prove_mutation "a non-instance argument does not meet a generic restriction without free names through its parents" "$REPO/src/compiler/semantic/restrictions.iyi" \
    '      return ArgRestriction.restrict_generic_or_parents(ts, scope, written, arg, owner, free, bound, self_type)' \
    '      return arg.is_a?(GenericInstanceType) ? ArgRestriction.restrict_generic(ts, scope, written, arg, owner, free, bound, self_type) : RestrictResult.no_match' \
    -- decl_mutation pipeline_generic_restriction_bind 254 || status=1
  prove_mutation "a path is a restriction of a generic written with the other def's free variables" "$TOP_LEVEL_SRC" \
    '        return false if writes_free?(second, second_vars)' \
    '        return true if writes_free?(second, second_vars)
        return false if false' \
    -- decl_mutation pipeline_generic_restriction_bind 254 || status=1
  prove_mutation "an instance of another generic does not meet a generic restriction through its parents" "$REPO/src/compiler/semantic/restrictions.iyi" \
    '    if base_type.full_name != inst.generic_type.full_name
      return ArgRestriction.restrict_generic_parents(ts, scope, node, inst, owner, free, bound, self_type)' \
    '    if base_type.full_name != inst.generic_type.full_name
      return RestrictResult.no_match' \
    -- decl_mutation pipeline_generic_restriction_bind 254 || status=1
  prove_mutation "a union receiver's generic class is looked up as itself, not over its including types in its place" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      return receiver_pass_arms(node, expanded, infer_class_vars, first_pass) unless expanded.object_id == receiver.object_id' \
    '      nil' \
    -- decl_mutation lower_generic_module_virtual_call 66 || status=1
  prove_mutation "a generic restriction with a free variable is not met through a type's parents" "$REPO/src/compiler/semantic/restrictions.iyi" \
    $'    if node.is_a?(Generic) && FreeBindings.mentions?(node, free)\n      return ArgRestriction.restrict_generic_parents(ts, scope, node.as(Generic), arg_type, owner, free, bound, self_type)' \
    $'    if node.is_a?(Generic) && FreeBindings.mentions?(node, free)\n      return RestrictResult.no_match' \
    -- decl_mutation lower_generic_module_virtual_call 66 || status=1
  prove_mutation "a free variable of a generic restriction is bound positionally against another generic's instance" "$REPO/src/compiler/semantic/restrictions.iyi" \
    '      return FreeBindings.bind_instance(node, inst, free, bound, ts, scope, owner, self_type) if FreeBindings.names_generic?(node, inst.generic_type, ts, scope)' \
    '      return FreeBindings.bind_instance(node, inst, free, bound, ts, scope, owner, self_type)' \
    -- decl_mutation lower_generic_module_virtual_call 66 || status=1
  prove_mutation "a metaclass is not stored into a union" "$REPO/src/compiler/lower/cast.iyi" \
    '  if kind == "int" || kind == "char" || kind == "symbol" || kind == "float" || value_type.is_a?(EnumType) || value_type.is_a?(MetaclassType) || value_type.is_a?(VirtualMetaclassType)' \
    '  if kind == "int" || kind == "char" || kind == "symbol" || kind == "float" || value_type.is_a?(EnumType)' \
    -- decl_mutation lower_generic_module_virtual_call 66 || status=1
  prove_mutation "a generic restriction's instance that fails part way drops what it bound" "$REPO/src/compiler/semantic/restrictions.iyi" \
    '      return FreeBindings.bind_instance(node, inst, free, bound, ts, scope, owner, self_type) if FreeBindings.names_generic?(node, inst.generic_type, ts, scope)' \
    '      if FreeBindings.names_generic?(node, inst.generic_type, ts, scope)
        trial = bound.dup
        return false unless FreeBindings.bind_instance(node, inst, free, trial, ts, scope, owner, self_type)
        trial.each { |name, bound_type| bound[name] = bound_type }
        return true
      end' \
    -- decl_mutation pipeline_generic_restriction_bind 254 || status=1
  # No proof for which walk reads a superclass's parents: restrict_argument sends a written generic to the same walk
  # (never_made?, writes_generic?), so the two calls answer alike.
  # A metaclass id under a virtual metaclass member of a mixed union keeps its own id (hosted store_value).
  prove_mutation "a metaclass under a virtual metaclass member is not stored into a mixed union" "$REPO/src/compiler/lower/cast.iyi" \
    '  TypeQueries.instance_type(value_type).implements?(member.as(VirtualMetaclassType).instance_type.base_type)' \
    '  false' \
    -- cast_members_check decl_mutation pipeline_metaclass_virtual_union 147 || status=1
  # A restriction naming an alias of a generic instance (`alias NI = Named(Int32)`) compares as that instance, more
  # specific than the bare generic (restrictions.cr, Path against Path through lookup_path); taking it as the bare
  # generic, as the alias reads before the type system is installed, lets the later def replace the earlier.
  prove_mutation "an alias of a generic instance restricts as the bare generic" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      return path_lookup(path, owner).is_a?(AliasType)' '      return false' \
    -- decl_mutation lower_alias_generic_overload 188 || status=1
  # Path#restriction_of?(Union) is true when the path is a restriction of any member (restrictions.cr:580-585): `BI`
  # comes before `BI?`, in both def orders.
  prove_mutation "an alias is a restriction of no union that contains it" "$REPO/src/compiler/semantic/top_level.iyi" \
    '          return true if hosted_restriction_of?(first, member, owner, first_vars, second_vars, resolver)' \
    '          return false if hosted_restriction_of?(first, member, owner, first_vars, second_vars, resolver)' \
    -- decl_mutation lower_alias_resolved_overload 26 || status=1
  # An instance of a generic subclass is a restriction of its parent's instance through its parents
  # (Type#restriction_of?): V1(Int32) < VB(Int32).
  prove_mutation "a generic instance reaches no other generic's instance through its parents" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      return parents(a).any? { |parent| restriction_of?(parent, b) } unless a.base == b.base' \
    '      return false unless a.base == b.base' \
    -- decl_mutation lower_alias_resolved_overload 26 || status=1
  # An alias against the same instance spelled another way (`::Box(Int32)`, `M::Box(Int32)`) names the same type, so
  # the later def replaces the earlier (Path#restriction_of?(Generic) through owner.lookup_type?).
  prove_mutation "a path is compared with a written generic without looking the generic up" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        second_type = resolver.node(second, owner, nil, true, false)' \
    '        second_type = resolver.node(second, owner, nil, true, false) if false' \
    -- decl_mutation lower_alias_resolved_overload 26 || status=1
  # An alias's target is looked up in the alias's own namespace (AliasType#process_value): `M::BF = ::Box(Foo)` names
  # Box(M::Foo).
  prove_mutation "an alias's target is looked up from the top level" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    resolved = node(alias_type.value, alias_type.namespace || @program, nil, false, false)' \
    '    resolved = node(alias_type.value, @program, nil, false, false)' \
    -- decl_mutation lower_alias_resolved_overload 26 || status=1
  # `B2(Int32)` with `alias B2 = Box` is Box(Int32): type_lookup.cr removes a simple alias from a generic's name.
  prove_mutation "an alias as a generic's name stays the alias" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      base_type = remove_alias(base_type) if base_type.is_a?(AliasType)' \
    '      base_type = remove_alias(base_type) if base_type.is_a?(AliasType) && false' \
    -- decl_mutation lower_alias_resolved_calls 42 || status=1
  # `Union(Foo, Bar)` is Foo | Bar (GenericUnionType#instantiate).
  prove_mutation "an alias of Union(...) compares as a generic instance" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      if base.base.is_a?(GenericClassType) && base.base.full_name == "Union"' '      if false' \
    -- decl_mutation lower_alias_resolved_calls 42 || status=1
  # Two proc instances compare by their inputs and output (GenericInstanceType#restriction_of?, T and R).
  prove_mutation "two aliases of procs are not compared" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      return false if a.args.size != b.args.size' \
    '      raise "two procs compared" if a.base == @program.proc_type' \
    -- decl_mutation lower_alias_resolved_calls 42 || status=1
  # A call's instance matches an alias of the same generic's instance when each type argument restricts to itself
  # (GenericInstanceType#restrict(GenericInstanceType)): a Box(Bar) takes `alias BU = Box(Foo | Bar)`.
  prove_mutation "an instance named through an alias matches only itself" "$REPO/src/compiler/semantic/restrictions.iyi" \
    $'    ArgRestriction.restrict_instance(ts, arg, allowed) || (ArgRestriction.stands_under?(arg, allowed, 0) ? arg : nil)\n  end' \
    $'    nil\n  end' \
    -- decl_mutation lower_alias_resolved_calls 42 || status=1
elif [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  echo "  INVALID: the declaration-order mutations have no passing baseline" >&2
  status=1
fi
# Recursive aliases and what hosted keeps of them. Hosted keeps a recursive alias as the type wherever it is named after it is
# resolved (`[] of Rec` is `Array(Rec)`, a value of it is typed `Rec`, `typeof` of one prints `Rec`), looks a call on such a
# value up in the type the alias stands for, takes an argument of any member of it where a proc or a generic argument is
# written with it, and keeps two different recursive aliases apart as overload restrictions (neither is a restriction of the
# other, AliasType#restrict). Built and run as hosted's below, each decisive mutant refused or different.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for fixture in pipeline_recursive_alias pipeline_alias_recursive_overload; do
    if closure_run_check "$WORK/tool$EXE" "$fixture"; then
      echo "  $fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$fixture.runcheck.typed.out" | cut -c1-100)"
    else
      echo "  FAIL: $fixture does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a recursive alias named as a type after it is resolved is removed" \
    "$REPO/src/compiler/semantic/top_level.iyi" \
    '    return type unless resolved.simple?' '    nil' -- \
    closure_run_refusal_check pipeline_recursive_alias || status=1
  prove_mutation "the metaclass of a recursive alias's value is its own" \
    "$REPO/src/compiler/types/unification.iyi" \
    '    return type.as(AliasType).alias_metaclass if type.is_a?(AliasType) && !type.as(AliasType).simple?' '    nil' -- \
    closure_run_refusal_check pipeline_recursive_alias || status=1
  prove_mutation "a generic argument written with a recursive alias keeps it" \
    "$REPO/src/compiler/semantic/top_level.iyi" \
    '              type_args << remove_alias_if_simple(arg)' '              type_args << remove_alias(arg)' -- \
    closure_run_refusal_check pipeline_recursive_alias || status=1
  prove_mutation "an instance is a subtype of the recursive alias it is a member of" \
    "$REPO/src/compiler/types/types.iyi" \
    $'      return subtype_of?(stands) unless stands.object_id == other.object_id\n' '' -- \
    closure_run_refusal_check pipeline_recursive_alias || status=1
  prove_mutation "a call on a value typed as a recursive alias looks the union up" \
    "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        rec_type = ot.is_a?(AliasType) ? @program.remove_alias(ot) : ot' '        rec_type = ot' -- \
    closure_run_refusal_check pipeline_recursive_alias || status=1
  prove_mutation "two different recursive aliases are unrelated restrictions" \
    "$REPO/src/compiler/semantic/top_level.iyi" \
    '      return false unless pair = cycle_expanded(a, b)' '      return true unless pair = cycle_expanded(a, b)' -- \
    closure_run_mutation_check pipeline_alias_recursive_overload || status=1
else
  host_limited "selfhost_pipeline: the run checks of pipeline_recursive_alias and pipeline_alias_recursive_overload need a host that runs the programs they build"
fi
# `ReferenceStorage(T)` holds an instance of a class: hosted refuses a value type or a struct as T when the type is written
# (GenericReferenceStorageType#new_generic_instance), and a malformed `@[Primitive(:ReferenceStorageType)]` declaration with
# its own sentences (top_level_visitor.cr visit(ClassDef)). The port refuses each with hosted's sentence.
for pair in "reference_storage_value_refused:Can't instantiate ReferenceStorage(T) with T = Int32 (T must be a reference type)" \
            "reference_storage_struct_refused:Can't instantiate ReferenceStorage(T) with T = PipelineReferenceStorageStructRefused::Pt (T must be a reference type)" \
            "reference_storage_ivar_refused:Can't instantiate ReferenceStorage(T) with T = Int32 (T must be a reference type)" \
            "reference_storage_metaclass_refused:Can't instantiate ReferenceStorage(T) with T = PipelineReferenceStorageMetaclassRefused::Plain.class (T must be a reference type)" \
            "reference_storage_virtual_refused:Can't instantiate ReferenceStorage(T) with T = PipelineReferenceStorageVirtualRefused::Animal+ (T must be a reference type)" \
            "primitive_unknown_refused:BUG: Unknown primitive type \"Nothing\"" \
            "primitive_args_refused:expected Primitive annotation to have one argument" \
            "primitive_symbol_refused:expected Primitive argument to be a symbol literal" \
            "primitive_class_refused:BUG: Expected ReferenceStorageType to be a struct type" \
            "primitive_abstract_refused:BUG: Expected ReferenceStorageType to be a non-abstract type" \
            "primitive_plain_refused:BUG: Expected ReferenceStorageType to be a generic type" \
            "primitive_pair_refused:BUG: Expected ReferenceStorageType to have a single generic type parameter" \
            "primitive_splat_refused:BUG: Expected ReferenceStorageType to have no splat parameter" \
            "primitive_parent_refused:BUG: Expected reference_storage_type to inherit from Value"; do
  bad="pipeline_${pair%%:*}"
  expected="${pair#*:}"
  if gate_run "$IYI" build -o "$WORK_NATIVE/$bad.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$bad.iyi" > "$WORK/$bad.hosted" 2>&1 ||
     ! grep -Fq -- "$expected" "$WORK/$bad.hosted"; then
    echo "  FAIL: hosted did not refuse $bad with '$expected'"
    cat "$WORK/$bad.hosted"
    status=1
  elif port_refuses_with "$WORK/tool$EXE" "$bad" "$expected"; then
    echo "  $bad refused by hosted and native: $expected"
  else
    echo "  FAIL: the port did not refuse $bad with '$expected'"
    status=1
  fi
done
TOP_LEVEL="$REPO/src/compiler/semantic/top_level.iyi"
prove_mutation "a ReferenceStorage of a value type is built" "$TOP_LEVEL" \
  '    t.is_a?(TypeParameterType) || (t.macro_class? && !t.struct? && !t.is_a?(GenericClassType))' \
  '    t.is_a?(TypeParameterType) || true' -- \
  refuses_with_mutation_check pipeline_reference_storage_value_refused "Can't instantiate ReferenceStorage(T) with T = Int32 (T must be a reference type)" || status=1
prove_mutation "a ReferenceStorage of a struct is built" "$TOP_LEVEL" \
  '    t.is_a?(TypeParameterType) || (t.macro_class? && !t.struct? && !t.is_a?(GenericClassType))' \
  '    t.is_a?(TypeParameterType) || (t.macro_class? && !t.is_a?(GenericClassType))' -- \
  refuses_with_mutation_check pipeline_reference_storage_struct_refused "Can't instantiate ReferenceStorage(T) with T = PipelineReferenceStorageStructRefused::Pt (T must be a reference type)" || status=1
prove_mutation "a ReferenceStorage of a metaclass is built" "$TOP_LEVEL" \
  '    t.is_a?(TypeParameterType) || (t.macro_class? && !t.struct? && !t.is_a?(GenericClassType))' \
  '    t.is_a?(TypeParameterType) || (t.class? && !t.struct? && !t.is_a?(GenericClassType))' -- \
  refuses_with_mutation_check pipeline_reference_storage_metaclass_refused "Can't instantiate ReferenceStorage(T) with T = PipelineReferenceStorageMetaclassRefused::Plain.class (T must be a reference type)" || status=1
prove_mutation "a ReferenceStorage of a virtual type is built" "$TOP_LEVEL" \
  '    t.is_a?(TypeParameterType) || (t.macro_class? && !t.struct? && !t.is_a?(GenericClassType))' \
  '    t.is_a?(TypeParameterType) || t.virtual? || (t.macro_class? && !t.struct? && !t.is_a?(GenericClassType))' -- \
  refuses_with_mutation_check pipeline_reference_storage_virtual_refused "Can't instantiate ReferenceStorage(T) with T = PipelineReferenceStorageVirtualRefused::Animal+ (T must be a reference type)" || status=1
prove_mutation "a primitive annotation with other than one argument is accepted" "$TOP_LEVEL" \
  '      if ann.args.size != 1
        raise_at(ann, "expected Primitive annotation to have one argument")' '      if false
        raise_at(ann, "expected Primitive annotation to have one argument")' -- \
  refuses_with_mutation_check pipeline_primitive_args_refused "expected Primitive annotation to have one argument" || status=1
prove_mutation "a primitive annotation's argument need not be a symbol" "$TOP_LEVEL" \
  '      unless arg.is_a?(SymbolLiteral)
        raise_at(arg, "expected Primitive argument to be a symbol literal")' '      if false
        raise_at(arg, "expected Primitive argument to be a symbol literal")' -- \
  refuses_with_mutation_check pipeline_primitive_symbol_refused "expected Primitive argument to be a symbol literal" || status=1
prove_mutation "an unknown primitive type is accepted" "$TOP_LEVEL" \
  '      unless value == "ReferenceStorageType"' '      unless value == "ReferenceStorageType" || true' -- \
  refuses_with_mutation_check pipeline_primitive_unknown_refused 'BUG: Unknown primitive type "Nothing"' || status=1
prove_mutation "a ReferenceStorage declared as a class is accepted" "$TOP_LEVEL" \
  '        if !node.struct
          raise("BUG: Expected ReferenceStorageType to be a struct type")' '        if false
          raise("BUG: Expected ReferenceStorageType to be a struct type")' -- \
  refuses_with_mutation_check pipeline_primitive_class_refused "BUG: Expected ReferenceStorageType to be a struct type" || status=1
prove_mutation "an abstract ReferenceStorage is accepted" "$TOP_LEVEL" \
  '        elsif node.abstract
          raise("BUG: Expected ReferenceStorageType to be a non-abstract type")' '        elsif false
          raise("BUG: Expected ReferenceStorageType to be a non-abstract type")' -- \
  refuses_with_mutation_check pipeline_primitive_abstract_refused "BUG: Expected ReferenceStorageType to be a non-abstract type" || status=1
prove_mutation "a ReferenceStorage with no type variable is refused with another sentence" "$TOP_LEVEL" \
  'raise("BUG: Expected ReferenceStorageType to be a generic type")' 'raise("BUG: Expected a ReferenceStorageType to be a generic type")' -- \
  refuses_with_mutation_check pipeline_primitive_plain_refused "BUG: Expected ReferenceStorageType to be a generic type" || status=1
prove_mutation "a ReferenceStorage with two type variables is accepted" "$TOP_LEVEL" \
  '        elsif tvs.size != 1' '        elsif false' -- \
  refuses_with_mutation_check pipeline_primitive_pair_refused "BUG: Expected ReferenceStorageType to have a single generic type parameter" || status=1
prove_mutation "a ReferenceStorage with a splat type variable is accepted" "$TOP_LEVEL" \
  '        elsif node.splat_index
          raise("BUG: Expected ReferenceStorageType to have no splat parameter")' '        elsif false
          raise("BUG: Expected ReferenceStorageType to have no splat parameter")' -- \
  refuses_with_mutation_check pipeline_primitive_splat_refused "BUG: Expected ReferenceStorageType to have no splat parameter" || status=1
prove_mutation "a ReferenceStorage that is not a Value is accepted" "$TOP_LEVEL" \
  '      if created_new_type && reference_storage && sc_cls.object_id != @program.value_type.object_id' '      if false && created_new_type && reference_storage && sc_cls.object_id != @program.value_type.object_id' -- \
  refuses_with_mutation_check pipeline_primitive_parent_refused "BUG: Expected reference_storage_type to inherit from Value" || status=1
# A recursion whose type arguments grow one level per call is stopped by hosted at the nesting bound of 300 (a tuple, a
# named tuple or a generic instance nested deeper is "too nested"), and by the port at the same bound, with hosted's
# sentence, in the time of 300 calls. A type nested exactly 300 deep builds in both (pipeline_nest_300_builds).
for pair in "nest_runaway_tuple_refused:tuple type too nested" \
            "nest_runaway_named_tuple_refused:named tuple type too nested" \
            "nest_runaway_generic_refused:generic type too nested" \
            "nest_runaway_new_refused:generic type too nested" \
            "nest_runaway_pointer_refused:generic type too nested" \
            "nest_pointer_deeper_refused:generic type too nested" \
            "nest_runaway_tuple_generic_refused:generic type too nested" \
            "nest_runaway_ivar_refused:generic type too nested" \
            "nest_lookup_alias_refused:generic type too nested" \
            "nest_lookup_ivar_refused:generic type too nested" \
            "nest_lookup_ivar_pointer_refused:generic type too nested" \
            "nest_lookup_ivar_static_array_refused:generic type too nested" \
            "nest_lookup_return_refused:generic type too nested" \
            "nest_lookup_include_refused:generic type too nested" \
            "nest_lookup_superclass_refused:generic type too nested" \
            "nest_lookup_trait_refused:generic type too nested" \
            "nest_runaway_block_refused:recursive block expansion" \
            "block_nest_17_refused:recursive block expansion" \
            "nest_runaway_splat_refused:recursive splat expansion" \
            "nest_runaway_splat_double_refused:recursive splat expansion" \
            "nest_runaway_mixed_refused:type too nested" \
            "nest_grows_loop_refused:generic type too nested" \
            "nest_grows_block_refused:generic type too nested" \
            "nest_grows_closure_refused:type too nested" \
            "nest_grows_beside_refused:2 errors, one per definition that does not type" \
            "nest_grows_return_refused:tuple type too nested" \
            "nest_grows_ring_refused:generic type too nested" \
            "recursion_ring_refused:undefined method 'nope' for Int32" \
            "failed_chain_refused:undefined method 'nope' for Int32" \
            "closure_once_refused:undefined method 'nope' for Int32" \
            "plain_type_args_refused:String is not a generic type, it's a class" \
            "plain_type_args_local_refused:Int32 is not a generic type, it's a struct" \
            "recursion_failed_call_refused:expected argument #1 to 'third' to be Nil, not Int32" \
            "recursion_failed_loop_refused:expected argument #1 to 'Int32#+' to be" \
            "recursion_declared_refused:method ::second must return Shape but it is returning (Shape | Nil)" \
            "forall_block_refused:method ::first_text must return Array(Int32) but it is returning String"; do
  bad="pipeline_${pair%%:*}"
  expected="${pair#*:}"
  if gate_run "$IYI" build -o "$WORK_NATIVE/$bad.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$bad.iyi" > "$WORK/$bad.hosted" 2>&1 ||
     ! grep -Fq -- "$expected" "$WORK/$bad.hosted"; then
    echo "  FAIL: hosted did not refuse $bad with '$expected'"
    cat "$WORK/$bad.hosted"
    status=1
  elif port_refuses_with "$WORK/tool$EXE" "$bad" "$expected"; then
    echo "  $bad refused by hosted and native: $expected"
  else
    echo "  FAIL: the port did not refuse $bad with '$expected'"
    status=1
  fi
done
# The bound itself: nothing stops a runaway earlier than the stack depth without it (the refusal is then "instantiation
# depth exceeded"), and one level less than hosted's refuses a type hosted builds. Each check below is its own refusal.
prove_mutation "the nesting of a type is not bounded" "$REPO/src/compiler/semantic/type_nodes.iyi" \
  '  nest > 300' '  nest > 100000' -- \
  refuses_with_mutation_check pipeline_nest_runaway_tuple_refused "tuple type too nested" || status=1
prove_mutation "a type nested 300 deep is too nested" "$REPO/src/compiler/semantic/type_nodes.iyi" \
  '  nest > 300' '  nest > 299' -- \
  prelude_mutation pipeline_nest_300_builds || status=1
prove_mutation "a tuple literal's nesting is not checked" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return refuse(node, "tuple type too nested: #{tuple.to_s}") if generic_type_too_nested?(tuple.generic_nest)' \
  '    return refuse(node, "tuple type too nested: #{tuple.to_s}") if false' -- \
  refuses_with_mutation_check pipeline_nest_runaway_tuple_refused "tuple type too nested" || status=1
prove_mutation "a named tuple literal's nesting is not checked" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return refuse(node, "named tuple type too nested: #{named.to_s}") if generic_type_too_nested?(named.generic_nest)' \
  '    return refuse(node, "named tuple type too nested: #{named.to_s}") if false' -- \
  refuses_with_mutation_check pipeline_nest_runaway_named_tuple_refused "named tuple type too nested" || status=1
prove_mutation "a tuple type written as a generic is not checked for its nesting" "$REPO/src/compiler/semantic/type_nodes.iyi" \
  '  return false if too_nested_generic?(visitor, node, instance)' '  return false if false' -- \
  refuses_with_mutation_check pipeline_nest_runaway_tuple_generic_refused "generic type too nested" || status=1
# Every other generic instance (a class, a module, a trait, a Pointer, a StaticArray) is refused where the type system
# makes it, whatever asked for it: a written type, an alias target, an instance variable's annotation, a return
# annotation, an include, a superclass, an impl, a pointerof, an inferred `new` receiver (as hosted's GenericType#instantiate).
prove_mutation "an instance's nesting is not bounded where it is made" "$REPO/src/compiler/types/types.iyi" \
  '    return if inst.generic_nest <= 300' '    return if inst.generic_nest <= 100000' -- \
  refuses_with_mutation_check pipeline_nest_runaway_new_refused "generic type too nested" || status=1
prove_mutation "an instance nested 300 deep is too nested where it is made" "$REPO/src/compiler/types/types.iyi" \
  '    return if inst.generic_nest <= 300' '    return if inst.generic_nest <= 299' -- \
  prelude_mutation pipeline_nest_lookup_300_builds || status=1
prove_mutation "an instance nested 301 deep is not too nested where it is made" "$REPO/src/compiler/types/types.iyi" \
  '    return if inst.generic_nest <= 300' '    return if inst.generic_nest <= 301' -- \
  refuses_with_mutation_check pipeline_nest_lookup_alias_refused "generic type too nested" || status=1
prove_mutation "a generic class instance's nesting is not checked" "$REPO/src/compiler/types/instances.iyi" \
  $'    inst = GenericClassInstanceType.new(@program, generic_type, tv_map, type_args)\n    TypeQueries.refuse_too_nested(inst)' \
  $'    inst = GenericClassInstanceType.new(@program, generic_type, tv_map, type_args)' -- \
  refuses_with_mutation_check pipeline_nest_lookup_ivar_refused "generic type too nested" || status=1
prove_mutation "a generic module instance's nesting is not checked" "$REPO/src/compiler/types/instances.iyi" \
  $'    inst = GenericModuleInstanceType.new(@program, generic_type, tv_map, type_args)\n    TypeQueries.refuse_too_nested(inst)' \
  $'    inst = GenericModuleInstanceType.new(@program, generic_type, tv_map, type_args)' -- \
  refuses_with_mutation_check pipeline_nest_lookup_include_refused "generic type too nested" || status=1
prove_mutation "a generic trait instance's nesting is not checked" "$REPO/src/compiler/types/instances.iyi" \
  $'    inst = GenericTraitInstanceType.new(@program, generic_type, vars, type_args)\n    TypeQueries.refuse_too_nested(inst)' \
  $'    inst = GenericTraitInstanceType.new(@program, generic_type, vars, type_args)' -- \
  refuses_with_mutation_check pipeline_nest_lookup_trait_refused "generic type too nested" || status=1
prove_mutation "a pointer type's nesting is not checked where it is made" "$REPO/src/compiler/types/types.iyi" \
  $'    inst = PointerInstanceType.new(program, element_type)\n    refuse_too_nested(inst)' \
  $'    inst = PointerInstanceType.new(program, element_type)' -- \
  refuses_with_mutation_check pipeline_nest_lookup_ivar_pointer_refused "generic type too nested" || status=1
prove_mutation "a static array type's nesting is not checked where it is made" "$REPO/src/compiler/types/types.iyi" \
  $'    inst = StaticArrayInstanceType.new(program, element_type, size, written, parameter)\n    refuse_too_nested(inst)' \
  $'    inst = StaticArrayInstanceType.new(program, element_type, size, written, parameter)' -- \
  refuses_with_mutation_check pipeline_nest_lookup_ivar_static_array_refused "generic type too nested" || status=1
# Hosted's two other bounds on an expansion that never ends (Call#raise_if_block_too_nested, check_recursive_splat_call).
prove_mutation "the nesting of a def's bodies typed for a block is not bounded" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      if nest > 15' '      if nest > 100000' -- \
  refuses_with_mutation_check pipeline_nest_runaway_block_refused "recursive block expansion" || status=1
prove_mutation "16 bodies of a def typed for a block are too nested" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      if nest > 15' '      if nest > 14' -- \
  prelude_mutation pipeline_block_nest_16_builds || status=1
prove_mutation "17 bodies of a def typed for a block are not too nested" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      if nest > 15' '      if nest > 16' -- \
  refuses_with_mutation_check pipeline_block_nest_17_refused "recursive block expansion" || status=1
prove_mutation "a yield stays inside its def while its block is typed" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      @block_nests[yielding_id] = (@block_nests[yielding_id]? || 0) - 1' '      @block_nests[yielding_id] = (@block_nests[yielding_id]? || 0) - 0' -- \
  prelude_mutation pipeline_block_nest_lexical_builds || status=1
prove_mutation "a splat def's recursion with growing types is not bounded" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return false if expansions.size < 5' '    return false if expansions.size < 100000' -- \
  refuses_with_mutation_check pipeline_nest_runaway_splat_refused "recursive splat expansion" || status=1
prove_mutation "a splat def's recursion is bounded whatever its types" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return false unless TypeQueries.has_in_type_vars?(expansions[i], expansions[i - 1])' '      return false if false' -- \
  prelude_mutation pipeline_splat_nest_builds || status=1
prove_mutation "a type that takes no arguments is written with some" "$TOP_LEVEL" \
  '      return "#{base.to_s} is not a generic type, it'"'"'s a #{base.type_desc}"' '      return nil' -- \
  refuses_with_mutation_check pipeline_plain_type_args_refused "String is not a generic type, it's a class" || status=1
prove_mutation "a generic without arguments takes none of its instances" "$TOP_LEVEL" \
  '      return 1 if other.starts_with?("U")' '      return -1 if other.starts_with?("U")' -- \
  prelude_mutation pipeline_abstract_def_generics || status=1
# A loop, a block, a closed over variable or a recursion whose types nest deeper in every pass is refused when the depth has
# grown in more passes than there are names to hand a type on (NestGrowth): hosted goes on to 300 levels, and the text of
# such a type, by which the port knows it, doubles in each. pipeline_recursion_ring has one that grows for four passes and is settled.
prove_mutation "a type that nests deeper in every pass is never too nested" "$REPO/src/compiler/types/types.iyi" \
  '    return nil unless @passes > @nests.size + 1' '    return nil' -- \
  refuses_with_mutation_check pipeline_nest_grows_return_refused "tuple type too nested" || status=1
prove_mutation "a type that nests deeper in three passes is too nested" "$REPO/src/compiler/types/types.iyi" \
  '    return nil unless @passes > @nests.size + 1' '    return nil unless @passes > 2' -- \
  prelude_mutation pipeline_recursion_ring || status=1
prove_mutation "a loop's growing type is typed until its passes end" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      endless = growth.endless
      @vars = next_vars' '      break if pass == 12
      @vars = next_vars' -- \
  refuses_with_mutation_check pipeline_nest_grows_loop_refused "generic type too nested" || status=1
prove_mutation "a block's growing type is typed until its passes end" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      endless = growth.endless
      entry_now = blk_vars.dup' '      entry_now = blk_vars.dup' -- \
  refuses_with_mutation_check pipeline_nest_grows_block_refused "generic type too nested" || status=1
prove_mutation "a closed over variable's growing type is not named where its passes end" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        endless = closured_widened ? ClosuredHints.active.note_growth(pass.closured_mark, pass.growth) : nil' '        endless = closured_widened && ClosuredHints.active.note_growth(pass.closured_mark, pass.growth) ? "it does not settle" : nil' -- \
  refuses_with_mutation_check pipeline_nest_grows_closure_refused "type too nested" || status=1
prove_mutation "a closure that settles is refused with one that does not" "$REPO/src/compiler/semantic/closured_hints.iyi" \
  '      return meta.endless if meta.endless' '      return @@endless if @@endless' -- \
  refuses_with_mutation_check pipeline_nest_grows_beside_refused "2 errors, one per definition that does not type" || status=1
# compiled_once_check TOOL FIXTURE MESSAGE: 1 when TOOL typed the program from source more than once before it refused it. The
# phases of each typing are printed after those of the one before.
compiled_once_check() {
  local runs
  port_refuses_with "$@" || return
  runs=$(grep -c '^\[phase\] parse: start' "$WORK/$2.with.log")
  [ "$runs" -eq 1 ] && return 0
  echo "decisive: $2.iyi is compiled $runs times before it is refused"
  return 1
}
compiled_once_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/once_tool" || return 2
  compiled_once_check "$WORK/once_tool$EXE" "$@"
}
if compiled_once_check "$WORK/tool$EXE" pipeline_closure_once_refused "undefined method 'nope' for Int32"; then
  echo "  pipeline_closure_once_refused: one typing of the program, though a body of it was typed again on the spot"
else
  echo "  FAIL: a refusal nothing takes back is followed by another typing"; status=1
fi
prove_mutation "a refusal no other typing takes back is followed by one" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '            ClosuredHints.certain = !collect.unsure' '            nil' -- \
  compiled_once_mutation_check pipeline_closure_once_refused "undefined method 'nope' for Int32" || status=1
# The defs of a recursion are settled by passes of the outermost of them over all of them, and one that failed is not typed
# again. The ring and the chain are typed for less than twice the work of a program of 4,000 assignments, the prelude being most
# of all three; with either rule off the work doubles with every def, and it does not end.
RING_TIMES=8
work_lines "$WORK/lines.iyi"
# work_as_lines TOOL TIMES FIXTURE [OPTION...]: TOOL's IR of FIXTURE for at most TIMES the work it does on 4,000 assignments,
# as work_bounded answers; its output is in $WORK/as_lines.out and .err.
work_as_lines() {
  local tool="$1" times="$2" fixture="$3" cost
  shift 3
  set -- -o "$WORK_NATIVE/as_lines.ll" --pipeline typed --emit ir "$@"
  cost="$(work_cost 2 "$tool" "$WORK_NATIVE/lines.iyi" "$@")" || return 2
  work_bounded "$times" "$cost" "$WORK/as_lines" "$tool" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" "$@"
}
# ring_time_check TOOL FIXTURE: 1 when TOOL is not done with it within the bound.
ring_time_check() {
  local rc=0
  work_as_lines "$1" "$RING_TIMES" "$2" --prelude || rc=$?
  if [ "$rc" -eq 1 ]; then
    echo "decisive: $2.iyi did more than $RING_TIMES times the work of 4,000 assignments"
    return 1
  fi
  if [ "$rc" -ne 0 ] || [ "$(cat "$WORK/as_lines.status")" -gt 1 ]; then
    cat "$WORK/as_lines.out" "$WORK/as_lines.err"
    return 2
  fi
  return 0
}
ring_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/ring_tool" || return 2
  ring_time_check "$WORK/ring_tool$EXE" "$1"
}
prove_mutation "each def of a recursion settles by itself" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    leans = @speculation.lean < frame_place && !@speculation.ring_final && block.nil? && !cache_key.nil?' '    leans = false' -- \
  ring_mutation_check pipeline_recursion_ring || status=1
prove_mutation "a def that failed is typed again by each pass that reaches it" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    unless instance.untold
      instance.untold = true' '    return false if key.bytesize > 0
    unless instance.untold
      instance.untold = true' -- \
  ring_mutation_check pipeline_failed_chain_refused || status=1
prove_mutation "a def that failed is typed again by the next call of it" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        @def_instances[made_key] = DefInstance.new(target_def, nil) if met && block.nil? && own_typed' '        nil' -- \
  ring_mutation_check pipeline_failed_chain_refused || status=1
prove_mutation "what a kept def refused is not told in the pass that settles" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      raise_refusal(again) if @speculation.depth == 0 && (!@total || probe_live?)' '      nil' -- \
  refuses_with_mutation_check pipeline_recursion_failed_call_refused "expected argument #1 to 'third' to be Nil, not Int32" || status=1
prove_mutation "a def whose loop kept its first error is not known to have failed" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @speculation.met = refusal if @speculation.met.nil?
    nil
  end

  # The type a declared type names' '    nil
  end

  # The type a declared type names' -- \
  refuses_with_mutation_check pipeline_recursion_failed_loop_refused "expected argument #1 to 'Int32#+' to be" || status=1
prove_mutation "a ring left to a def with a declared type is settled where that def ends" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          leave_settling if recursive_frame.held > 0' '          nil' -- \
  prelude_mutation pipeline_recursion_ring || status=1
prove_mutation "what a def with a declared type met before the passes of the one around it is typed again" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          @speculation.unsettled = true if recursive_frame.answers.any? { |read| read.flow_name != final.flow_name }' '          leave_settling if recursive_frame.answers.any? { |read| read.flow_name != final.flow_name }' -- \
  refuses_with_mutation_check pipeline_recursion_declared_refused "method ::second must return Shape but it is returning (Shape | Nil)" || status=1
prove_mutation "what a def of a recursion met before its passes is an error" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return nil if frame.cyclic
    frame.held' '    return nil
    frame.held' -- \
  prelude_mutation pipeline_recursion_ring || status=1
prove_mutation "a def reached again under its other spelling is no part of the recursion around it" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          @speculation.lean = place if place < @speculation.lean
          break' '          break' -- \
  prelude_mutation pipeline_recursion_default_spelling || status=1
# A macro compares a type it was given with one it writes (pipeline_macro_type_equal): by what the program says of the two, and
# by how they print where it knows one of them by its generic only.
# Both broken copies compile the fixture and only its output tells: they are proven where a program of it runs.
if [ "$prelude_runs_baseline" -eq 1 ]; then
  prove_mutation "a type a macro was given is compared as the node it is" "$REPO/src/compiler/macros/methods.iyi" \
    '    return a.as(TypeNode).same_type?(b.as(TypeNode)) if a.is_a?(TypeNode) && b.is_a?(TypeNode)' \
    '    return a.as(TypeNode).same_type?(b.as(TypeNode)) && a.as(TypeNode).type_args == b.as(TypeNode).type_args if a.is_a?(TypeNode) && b.is_a?(TypeNode)' -- \
    prelude_mutation pipeline_macro_type_equal || status=1
  prove_mutation "a written instance is compared as its generic" "$REPO/src/compiler/macros/ast.iyi" \
    '      return @name != generic' '      return false' -- \
    prelude_mutation pipeline_macro_type_equal || status=1
fi
prove_mutation "a macro names the alias a type parameter is bound to" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
  '    type ? type.program.remove_alias(type) : nil' '    type' -- \
  prelude_mutation pipeline_macro_type_equal || status=1
prove_mutation "a generic of the program is no type a macro may write" "$REPO/src/compiler/macros/interpreter.iyi" \
  '      known = written_type_node(g)' '      known = nil' -- \
  prelude_mutation pipeline_macro_type_equal || status=1
# Hosted bounds the tuples a program builds (TupleLiteral#update, NamedTupleLiteral#update): at most 300 elements, in a
# literal and in the splat parameter a call's arguments make (hosted expands the parameter into a literal), so `def f(*a); f(*a, 1); end` is refused
# at its 301st argument in a second (it ran for minutes, and gigabytes, before the port counted). The type a program writes
# (`Tuple(Int32, ..., Int32)`) is not bounded, only the nesting of one is (pipeline_tuple_type_301_builds). The sentences are
# hosted's, with the size in them; 300 elements build in both (pipeline_tuple_size_300_builds).
for pair in "tuple_size_301_refused:tuple size cannot be greater than 300 (size is 301)" \
            "tuple_size_return_refused:tuple size cannot be greater than 300 (size is 301)" \
            "tuple_size_splat_refused:tuple size cannot be greater than 300 (size is 301)" \
            "tuple_size_splat_grow_refused:tuple size cannot be greater than 300 (size is 301)" \
            "tuple_size_splat_double_refused:tuple size cannot be greater than 300 (size is 512)" \
            "named_tuple_size_301_refused:named tuple size cannot be greater than 300 (size is 301)" \
            "named_tuple_size_dsplat_refused:named tuple size cannot be greater than 300 (size is 301)"; do
  bad="pipeline_${pair%%:*}"
  expected="${pair#*:}"
  if gate_run "$IYI" build -o "$WORK_NATIVE/$bad.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$bad.iyi" > "$WORK/$bad.hosted" 2>&1 ||
     ! grep -Fq -- "$expected" "$WORK/$bad.hosted"; then
    echo "  FAIL: hosted did not refuse $bad with '$expected'"
    cat "$WORK/$bad.hosted"
    status=1
  elif port_refuses_with "$WORK/tool$EXE" "$bad" "$expected"; then
    echo "  $bad refused by hosted and native: $expected"
  else
    echo "  FAIL: the port did not refuse $bad with '$expected'"
    status=1
  fi
done
prove_mutation "a tuple's size is not bounded" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return refuse(node, "tuple size cannot be greater than 300 (size is #{types.size})") if types.size > 300' \
  '    return refuse(node, "tuple size cannot be greater than 300 (size is #{types.size})") if false' -- \
  refuses_with_mutation_check pipeline_tuple_size_301_refused "tuple size cannot be greater than 300 (size is 301)" || status=1
prove_mutation "a tuple of 300 elements is too big" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return refuse(node, "tuple size cannot be greater than 300 (size is #{types.size})") if types.size > 300' \
  '    return refuse(node, "tuple size cannot be greater than 300 (size is #{types.size})") if types.size > 299' -- \
  prelude_mutation pipeline_tuple_size_300_builds || status=1
prove_mutation "a named tuple's size is not bounded" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return refuse(node, "named tuple size cannot be greater than 300 (size is #{entries.size})") if entries.size > 300' \
  '    return refuse(node, "named tuple size cannot be greater than 300 (size is #{entries.size})") if false' -- \
  refuses_with_mutation_check pipeline_named_tuple_size_301_refused "named tuple size cannot be greater than 300 (size is 301)" || status=1
prove_mutation "a named tuple of 300 keys is too big" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return refuse(node, "named tuple size cannot be greater than 300 (size is #{entries.size})") if entries.size > 300' \
  '    return refuse(node, "named tuple size cannot be greater than 300 (size is #{entries.size})") if entries.size > 299' -- \
  prelude_mutation pipeline_tuple_size_300_builds || status=1
# `@[Effect]` belongs to the runtime library (hosted Effects.in_runtime_library_file?): a def carries it only in a file the runtime
# owns, and the annotation's own arguments are validated before that question is asked, in a user's file too. Each refusal
# has hosted's sentence (pipeline_effect_*_refused); an annotation a program declares under the name is its own
# (pipeline_effect_own_builds).
EFFECT_ONLY="@[Effect] is only permitted on defs in runtime library files (src/iyi or src/std)"
for pair in "user:$EFFECT_ONLY" \
            "macro:$EFFECT_ONLY" \
            "file_write_ok:$EFFECT_ONLY" \
            "noargs:@[Effect] requires at least one argument specifying the effect kind" \
            "class_noargs:@[Effect] requires at least one argument specifying the effect kind" \
            "enum_kind:unknown or disallowed effect kind :nope" \
            "named:@[Effect] takes no named arguments" \
            "nosymbol:expected first argument of @[Effect] to be a Symbol literal" \
            "kind:unknown or disallowed effect kind :clocks" \
            "shared_write:unknown or disallowed effect kind :shared_write" \
            "many:too many arguments for @[Effect(:clock)] (expected 1)" \
            "file_write_noop:@[Effect(:file_write)] requires an operation argument (create, delete, rename, mkdir, link, symlink, touch, chmod)" \
            "file_write_many:too many arguments for @[Effect(:file_write)] (expected 2)" \
            "file_write_symbol:expected second argument of @[Effect(:file_write)] to be a Symbol literal" \
            "file_write_op:unknown file_write operation :truncate (expected create, delete, rename, mkdir, link, symlink, touch, or chmod)"; do
  bad="pipeline_effect_${pair%%:*}_refused"
  expected="${pair#*:}"
  if gate_run "$IYI" build -o "$WORK_NATIVE/$bad.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$bad.iyi" > "$WORK/$bad.hosted" 2>&1 ||
     ! grep -Fq -- "$expected" "$WORK/$bad.hosted"; then
    echo "  FAIL: hosted did not refuse $bad with '$expected'"
    cat "$WORK/$bad.hosted"
    status=1
  elif port_refuses_with "$WORK/tool$EXE" "$bad" "$expected"; then
    echo "  $bad refused by hosted and native: $expected"
  else
    echo "  FAIL: the port did not refuse $bad with '$expected'"
    status=1
  fi
done
# Which files are the runtime's: five rules, each a tree of its own under $WORK/effect_rules (a toolchain is a directory with
# `iyi/prelude.iyi` and `std/`; a fake prelude file is enough for the rules that look for one beside a file). A case is a program
# in that tree built by hosted and by the tool, which must agree: both build it, or both refuse it with the sentence.
# The tree is built under the resolved name of the work directory: hosted compares a file's path as spelled with the
# prelude's directory as resolved (Effects.real_posix), so under a symlinked temporary directory (macOS: /var is
# /private/var) rules 1 and 2 would test the symlink, not the rule.
EFFECT_DIR="$(cd "$WORK" && pwd -P)/effect_rules"
EFFECT_SEP=":"
[ "$HOST_OS" = windows ] && EFFECT_SEP=";"
effect_rules_setup() {
  local d="$EFFECT_DIR" def="@[Effect(:clock)]
def stamp : Int32
  1
end
puts stamp"
  rm -rf "$d"; mkdir -p "$d/e/u" "$d/e/t3/std" "$d/e/t3n/std/a/std" "$d/e/t3n/iyi" "$d/e/t3/iyi" "$d/e/t3d/std" "$d/e/t3d/iyi/prelude.iyi" \
    "$d/e/t4/iyi" "$d/ov/std" "$d/tc/iyi" "$d/tc/std/r2/std"
  cp -R "$REPO/src/iyi/." "$d/tc/iyi/" || return 1
  mkdir -p "$d/tc/iyi/r1/iyi"
  printf '%s\n' "$def" > "$d/e/u/m.iyi"
  printf 'require "./u/m"\n' > "$d/e/main_user.iyi"
  printf '%s\n' "$def" > "$d/e/t3/std/x.iyi"; echo "# a prelude beside" > "$d/e/t3/iyi/prelude.iyi"
  printf 'require "./t3/std/x"\n' > "$d/e/main_rule3_std.iyi"
  printf '%s\n' "$def" > "$d/e/t3n/std/a/std/b.iyi"; echo "# a prelude beside the first std only" > "$d/e/t3n/iyi/prelude.iyi"
  printf 'require "./t3n/std/a/std/b"\n' > "$d/e/main_rule3_last.iyi"
  printf '%s\n' "$def" > "$d/e/t3d/std/b.iyi"
  printf 'require "./t3d/std/b"\n' > "$d/e/main_rule3_dir.iyi"
  printf '%s\n' "$def" > "$d/e/t4/iyi/y.iyi"; echo "# a prelude in the directory" > "$d/e/t4/iyi/prelude.iyi"
  printf 'require "./t4/iyi/y"\n' > "$d/e/main_rule4_iyi.iyi"
  { cat "$REPO/src/std/mutex.iyi"; printf '\n@[Effect(:clock)]\npub def ov_extra : Int32\n  1\nend\n'; } > "$d/ov/std/mutex.iyi"
  printf 'module std/ghost\n\n@[Effect(:clock)]\npub def ghost_f : Int32\n  1\nend\n' > "$d/ov/std/ghost.iyi"
  printf 'import std/mutex::{ov_extra}\nputs ov_extra\n' > "$d/e/main_rule4b_overlay.iyi"
  printf 'import std/ghost::{ghost_f}\nputs ghost_f\n' > "$d/e/main_rule4b_ghost.iyi"
  printf 'module iyi/r1/iyi/f\n\n@[Effect(:clock)]\npub def rf : Int32\n  1\nend\n' > "$d/tc/iyi/r1/iyi/f.iyi"
  printf 'import iyi/r1/iyi/f::{rf}\nputs rf\n' > "$d/e/main_rule1_prelude.iyi"
  printf 'module std/r2/std/g\n\n@[Effect(:clock)]\npub def rg : Int32\n  1\nend\n' > "$d/tc/std/r2/std/g.iyi"
  printf 'import std/r2/std/g::{rg}\nputs rg\n' > "$d/e/main_rule2_std.iyi"
  printf '%s\n' "$def" > "$d/tc/std/r2/entry.iyi"
}
# effect_rule_case TOOL NAME: 0 when hosted and TOOL agree on main_NAME.iyi, and with what the case expects.
effect_rule_case() {
  local tool="$1" name="$2" ip="$REPO_NATIVE/src" cwd="$EFFECT_DIR/e" entry="main_$2.iyi" expect=builds hrc=0 prc=0
  case "$name" in
    user|rule3_last|rule3_dir) expect="$EFFECT_ONLY" ;;
    rule4b_ghost) expect="$EFFECT_ONLY"; ip="$(native_path "$EFFECT_DIR/ov")$EFFECT_SEP$REPO_NATIVE/src" ;;
    rule4b_overlay) ip="$(native_path "$EFFECT_DIR/ov")$EFFECT_SEP$REPO_NATIVE/src" ;;
    rule1_prelude|rule2_std) ip="$(native_path "$EFFECT_DIR/tc")" ;;
    rule2_relative) ip="$(native_path "$EFFECT_DIR/tc")"; cwd="$EFFECT_DIR/tc/std/r2"; entry="entry.iyi" ;;
  esac
  (cd "$cwd" && IYI_PATH="$ip" gate_run "$IYI" build -o "$WORK_NATIVE/effect.$name.hosted$EXE" "$entry") > "$WORK/effect.$name.hosted.log" 2>&1 || hrc=$?
  (cd "$cwd" && IYI_PATH="$ip" gate_run "$tool" "$entry" -o "$WORK_NATIVE/effect.$name.port$EXE" --pipeline typed --prelude --probe-phase) \
    > "$WORK/effect.$name.port.log" 2>&1 || prc=$?
  if [ "$expect" = builds ]; then
    [ "$hrc" -eq 0 ] && [ "$prc" -eq 0 ] && return 0
  else
    [ "$hrc" -ne 0 ] && grep -Fq -- "$expect" "$WORK/effect.$name.hosted.log" && [ "$prc" -eq 1 ] &&
      grep -Fq -- "$expect" "$WORK/effect.$name.port.log" && return 0
  fi
  if [ "$hrc" -le 1 ] && [ "$prc" -le 1 ]; then
    echo "decisive: effect rule case $name: hosted exits $hrc, the tool exits $prc (the case expects: $expect)"
    return 1
  fi
  cat "$WORK/effect.$name.hosted.log" "$WORK/effect.$name.port.log"
  return 2
}
EFFECT_CASES="user rule3_std rule3_last rule3_dir rule4_iyi rule4b_overlay rule4b_ghost rule1_prelude rule2_std rule2_relative"
effect_rules_mutation() {
  build_tool "$TOOL_SRC" "$WORK/effect_tool" || return 2
  local name rc
  for name in "$@"; do
    rc=0; effect_rule_case "$WORK/effect_tool$EXE" "$name" || rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
  done
  return 0
}
if effect_rules_setup; then
  for name in $EFFECT_CASES; do
    if effect_rule_case "$WORK/tool$EXE" "$name"; then
      echo "  effect rule case $name: hosted and native agree"
    else
      echo "  FAIL: effect rule case $name"
      status=1
    fi
  done
else
  echo "  FAIL: the effect rule trees could not be made"
  status=1
fi
EFFECT_FILE="$REPO/src/compiler/semantic/top_level.iyi"
prove_mutation "an @[Effect] in a user's file is accepted" "$EFFECT_FILE" \
  '          unless location && runtime_library_file?(location.filename)' '          unless location' -- \
  refuses_with_mutation_check pipeline_effect_user_refused "$EFFECT_ONLY" || status=1
prove_mutation "an @[Effect]'s arguments are not validated" "$EFFECT_FILE" \
  '          validate_effect_annotation(ann)' '          nil' -- \
  refuses_with_mutation_check pipeline_effect_noargs_refused "@[Effect] requires at least one argument specifying the effect kind" || status=1
prove_mutation "an @[Effect] takes named arguments" "$EFFECT_FILE" \
  '    if (named = ann.named_args) && !named.empty?' '    if false && (named = ann.named_args) && !named.empty?' -- \
  refuses_with_mutation_check pipeline_effect_named_refused "@[Effect] takes no named arguments" || status=1
prove_mutation "an unknown effect kind is accepted" "$EFFECT_FILE" \
  '    unless EFFECT_KINDS.includes?(kind)' '    unless EFFECT_KINDS.includes?(kind) || kind == "clocks"' -- \
  refuses_with_mutation_check pipeline_effect_kind_refused "unknown or disallowed effect kind :clocks" || status=1
prove_mutation "shared_write is an effect kind an annotation may name" "$EFFECT_FILE" \
  '"observation_channel", "primitive"]' '"observation_channel", "primitive", "shared_write"]' -- \
  refuses_with_mutation_check pipeline_effect_shared_write_refused "unknown or disallowed effect kind :shared_write" || status=1
prove_mutation "file_write is a kind like any other" "$EFFECT_FILE" \
  '    if kind == "file_write"' '    if kind == "file_writes"' -- \
  refuses_with_mutation_check pipeline_effect_file_write_many_refused "too many arguments for @[Effect(:file_write)] (expected 2)" || status=1
prove_mutation "a kind other than file_write takes any number of arguments" "$EFFECT_FILE" \
  '    elsif ann.args.size > 1' '    elsif ann.args.size > 5' -- \
  refuses_with_mutation_check pipeline_effect_many_refused "too many arguments for @[Effect(:clock)] (expected 1)" || status=1
prove_mutation "a file under the prelude's directory is not the runtime's" "$EFFECT_FILE" \
  '      return true if posix.starts_with?("#{TopLevelVisitor.posix_spelling(dir)}/")' '      return true if false' -- \
  effect_rules_mutation rule1_prelude || status=1
prove_mutation "a file under std beside the prelude's directory is not the runtime's" "$EFFECT_FILE" \
  '      return true if posix.starts_with?("#{TopLevelVisitor.posix_spelling(Loader.dirname(dir))}/std/")' '      return true if false' -- \
  effect_rules_mutation rule2_std || status=1
prove_mutation "a file under a std with a prelude beside it is not the runtime's" "$EFFECT_FILE" \
  '      return true if File.file?("#{posix[0, std_at]}/iyi/prelude.iyi")' '      return true if false' -- \
  effect_rules_mutation rule3_std || status=1
prove_mutation "a prelude directory is a prelude file" "$EFFECT_FILE" \
  '      return true if File.file?("#{posix[0, std_at]}/iyi/prelude.iyi")' '      return true if File.exists?("#{posix[0, std_at]}/iyi/prelude.iyi")' -- \
  effect_rules_mutation rule3_dir || status=1
prove_mutation "a file under an iyi with a prelude beside it is not the runtime's" "$EFFECT_FILE" \
  '      return true if File.file?("#{posix[0, iyi_at]}/iyi/prelude.iyi")' '      return true if false' -- \
  effect_rules_mutation rule4_iyi || status=1
prove_mutation "an overlay of a runtime module is not the runtime's" "$EFFECT_FILE" \
  '        return true if toolchains.any? { |toolchain| File.file?(Loader.join(Loader.join(toolchain, "std"), subpath)) }' '        return false' -- \
  effect_rules_mutation rule4b_overlay || status=1
prove_mutation "a std file no toolchain has a module for is the runtime's" "$EFFECT_FILE" \
  '        return true if toolchains.any? { |toolchain| File.file?(Loader.join(Loader.join(toolchain, "std"), subpath)) }' '        return true' -- \
  effect_rules_mutation rule4b_ghost || status=1
prove_mutation "the file of a def is read as written, not as expanded" "$EFFECT_FILE" \
  '    posix = TopLevelVisitor.posix_spelling(TopLevelVisitor.expanded_source(@program.artifact_sources[filename]? || filename))' '    posix = TopLevelVisitor.posix_spelling(filename)' -- \
  effect_rules_mutation rule2_relative || status=1
# `&blk : Box -> String`: hosted refuses an uninstantiated generic as a block parameter's input (call.cr
# match_block_arg), and the port refuses it with the same sentence.
BLOCK_GENERIC_REFUSED="can't use Box as a Proc argument type yet, use a more specific type"
if gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_block_generic_input_broken.hosted$EXE" \
     "$REPO_NATIVE/bench/fixtures/pipeline_block_generic_input_broken.iyi" > "$WORK/block_generic_broken.hosted" 2>&1 ||
   ! grep -Fq -- "$BLOCK_GENERIC_REFUSED" "$WORK/block_generic_broken.hosted"; then
  echo "  FAIL: hosted did not refuse pipeline_block_generic_input_broken with: $BLOCK_GENERIC_REFUSED"
  cat "$WORK/block_generic_broken.hosted"
  status=1
elif port_refuses_with "$WORK/tool$EXE" pipeline_block_generic_input_broken "$BLOCK_GENERIC_REFUSED"; then
  echo "  pipeline_block_generic_input_broken refused by hosted and native: $BLOCK_GENERIC_REFUSED"
else
  echo "  FAIL: the port did not refuse pipeline_block_generic_input_broken"
  status=1
fi
prove_mutation "an uninstantiated generic is taken as a block parameter's input" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '            if input_type.is_a?(GenericClassType) || input_type.is_a?(GenericModuleType)' \
  '            if (input_type.is_a?(GenericClassType) || input_type.is_a?(GenericModuleType)) && false' -- \
  refuses_with_mutation_check pipeline_block_generic_input_broken "$BLOCK_GENERIC_REFUSED" || status=1
if [ "$prelude_ids_baseline" -eq 1 ]; then
  prove_mutation "a built-in instance is not recorded among its generic's instances" "$REPO/src/compiler/types/types.iyi" \
    '    generic.instantiated_types << inst' \
    '    generic.builtin_instances[key] = inst' \
    -- prelude_ids_mutation || status=1
  # Hosted's declarations walk makes the pointer instances the prelude's written types name in source order; made
  # kind by kind (every fun, then every instance variable), the concurrency lib's Void* comes before hash.iyi's
  # Pointer(Int32), and every later pointer id and Pointer(Int32).class move.
  prove_mutation "the declarations' written types are not resolved in source order" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    @type_declaration_sites << site' \
    '    nil' \
    -- prelude_ids_mutation || status=1
  # `.class` on a named tuple is the metaclass of its instance (hosted scope.metaclass): typed as a module type's only,
  # the primitive has no type and the program is refused; lowered as the generic's, the module loads
  # NamedTuple(T)'s metaclass id where hosted's loads the instance's (prelude_class_run).
  prove_mutation "a generic instance's class primitive is typed only for a module type" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        if meta = type_node_metaclass(sc)' \
    '        if (meta = type_node_metaclass(sc)) && !sc.is_a?(GenericInstanceType)' \
    -- prelude_ids_mutation || status=1
fi
if [ "$prelude_class_baseline" -eq 1 ]; then
  prove_mutation "a generic instance's class primitive is lowered to its generic's metaclass" "$REPO/src/compiler/lower/primitives.iyi" \
    '      meta = t1.is_a?(GenericClassInstanceType) ? t1.as(GenericClassInstanceType).metaclass : TypeUnification.metaclass_of(t1)' \
    '      meta = t1.is_a?(GenericClassInstanceType) ? TypeUnification.metaclass_of(t1.as(GenericClassInstanceType).generic_type) : TypeUnification.metaclass_of(t1)' \
    -- prelude_class_mutation || status=1
fi
if [ "$prelude_runs_baseline" -eq 1 ]; then
  # The prelude a build loads first is not a file the program's own `require` of it reaches: counting that require as
  # reaching it leaves the prelude's code with no place, and the program is refused.
  prove_mutation "a require of the prelude the build already loaded places the prelude's code nowhere" "$REPO/src/compiler/loader.iyi" \
    '      info.loads.each_value { |list| list.each { |fn| reached[fn] = true } }' \
    '      info.imports.each { |fn| reached[fn] = true }' \
    -- prelude_mutation pipeline_prelude_explicit_require || status=1
  # A yield of a NoReturn expression never happens (hosted cleanup): its block parameter has no variable, and the
  # yield is cut at the expression. Without the cut the lowering finds no variable for the parameter.
  prove_mutation "a yield of a NoReturn expression is lowered as any other" "$REPO/src/compiler/lower/block.iyi" \
    '  if node.exps.any? { |exp| (exp_type = low.analysed.type_of?(exp)).nil? || exp_type.is_a?(NoReturnType) }' \
    '  if false && node.exps.any? { |exp| (exp_type = low.analysed.type_of?(exp)).nil? || exp_type.is_a?(NoReturnType) }' \
    -- prelude_mutation pipeline_noreturn_yield || status=1
  prove_mutation "a NoReturn local is refused an alloca" "$REPO/src/compiler/lower/block.iyi" \
    $'  if t.is_a?(NoReturnType)\n    return\n  end\n  if t.is_a?(VoidType)' $'  if t.is_a?(NoReturnType) || t.is_a?(VoidType)' \
    -- prelude_mutation pipeline_noreturn_yield || status=1
  # A bare `*` is no splat for the inference of a generic class's type variables: without it `Box.new(7)` of an
  # `initialize(@value : T, *, @label = "box")` is "no overload matches".
  prove_mutation "a def with a bare * infers no type variables" "$REPO/src/compiler/semantic/match.iyi" \
    $'a bare `*args` nothing.\n    instance.as(GenericClassType)' \
    $'a bare `*args` nothing.\n    definition.splat_index.nil? ? instance.as(GenericClassType) : nil' \
    -- prelude_mutation pipeline_generic_new_named_only || status=1
  # `pre_initialize` clears the memory it is given and runs the declared defaults of the class and its superclasses.
  prove_mutation "pre_initialize leaves the memory as it was" "$REPO/src/compiler/lower/primitives.iyi" \
    '  zero_memory(low, ptr, struct_ir)
  run_instance_vars_initializers(low, base, ptr)
  return nil if block_ended?(low)' '  run_instance_vars_initializers(low, base, ptr)
  return nil if block_ended?(low)' \
    -- prelude_mutation pipeline_pre_initialize || status=1
  prove_mutation "pre_initialize runs no declared default" "$REPO/src/compiler/lower/primitives.iyi" \
    '  zero_memory(low, ptr, struct_ir)
  run_instance_vars_initializers(low, base, ptr)
  return nil if block_ended?(low)' '  zero_memory(low, ptr, struct_ir)
  return nil if block_ended?(low)' \
    -- prelude_mutation pipeline_pre_initialize || status=1
  prove_mutation "the defaults of a pre-initialized class are not prepared" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      prepare_allocation_initializers(base_instance)
    end
    set_type(node, instance)' '    end
    set_type(node, instance)' \
    -- prelude_mutation pipeline_pre_initialize || status=1
  # `ReferenceStorage(T)` is declared a storage of T (`@type_id` its one variable, `reference_storage` on its generic), laid out as
  # the instance struct of T, and holds what an instance of T holds (the collector scans a `Pointer(ReferenceStorage(T)).malloc`
  # block). `==` and `hash` read each variable's type through the macro (`class?`: a class by identity, any other by `==`).
  prove_mutation "a ReferenceStorage value is laid out as the one variable it is declared with" "$REPO/src/compiler/lower/typer.iyi" \
    '    if type.is_a?(GenericClassInstanceType) && type.as(GenericClassInstanceType).reference_storage?' \
    '    if type.is_a?(GenericClassInstanceType) && type.as(GenericClassInstanceType).reference_storage? && false' \
    -- prelude_mutation pipeline_reference_storage || status=1
  prove_mutation "a ReferenceStorage declares no @type_id" "$TOP_LEVEL" \
    '        storage.instance_vars["@type_id"] = MetaTypeVar.new("@type_id", @program.int32_type)' \
    '        storage.instance_vars["@type_id_none"] = MetaTypeVar.new("@type_id_none", @program.int32_type)' \
    -- prelude_mutation pipeline_reference_storage || status=1
  prove_mutation "a ReferenceStorage generic is not marked" "$TOP_LEVEL" \
    '        storage.reference_storage = true' '        storage.reference_storage = false' \
    -- prelude_mutation pipeline_reference_storage || status=1
  prove_mutation "a ReferenceStorage holds no inner pointers" "$REPO/src/compiler/lower/layouts.iyi" \
    '    reference = type.as(GenericClassInstanceType).reference_type' \
    '    return false
    reference = type.as(GenericClassInstanceType).reference_type' \
    -- prelude_mutation pipeline_reference_storage || status=1
  # A holder's `ReferenceStorage(T)` field is the whole instance of T: its pointer words are the holder's to scan.
  prove_mutation "a ReferenceStorage field's pointers are not scanned" "$REPO/src/compiler/lower/layouts.iyi" \
    '    if field_type.is_a?(GenericClassInstanceType) && field_type.as(GenericClassInstanceType).reference_storage?' \
    '    if field_type.is_a?(GenericClassInstanceType) && field_type.as(GenericClassInstanceType).reference_storage? && false' \
    -- expected_mutation pipeline_reference_storage_holder || status=1
  prove_mutation "a proc of a large struct is called as one of no result" "$REPO/src/compiler/lower/proc_cast.iyi" \
    '  return false if low.typer.passed_indirectly?(from.return_type) || low.typer.passed_indirectly?(to.return_type) # result-in-memory-nobody-gave' \
    '  return true if low.typer.passed_indirectly?(from.return_type) || low.typer.passed_indirectly?(to.return_type) # result-in-memory-nobody-gave' \
    -- expected_mutation pipeline_proc_large_result || status=1
  prove_mutation "a proc of a large struct kept in a union is that of no result it is not" "$REPO/src/compiler/lower/cast.iyi" \
    '      return store_in_union(low, target, pointer, held, proc_as(low, to_rhs(low, value, value_type), value_type, held))' \
    '      return store_in_union(low, target, pointer, held, to_rhs(low, value, value_type))' \
    -- expected_mutation pipeline_proc_large_result || status=1
  prove_mutation "a union of procs held as one is called as each was made" "$REPO/src/compiler/lower/cast.iyi" \
    '  return value if others.empty?' '  return value' \
    -- expected_mutation pipeline_proc_large_result || status=1
  prove_mutation "the value a program ends with is made and returned" "$REPO/src/compiler/lower/lower.iyi" \
    '  valueless = typer.passed_indirectly?(program_type) && typer.moved_whole?(typer.llvm_type(program_type))' \
    '  valueless = false' \
    -- large_array_mutation || status=1
  prove_mutation "a large union is cleared for nil a word at a time" "$REPO/src/compiler/lower/cast.iyi" \
    '    if low.typer.moved_whole?(area)' \
    '    if false' \
    -- large_array_mutation || status=1
  prove_mutation "a ReferenceStorage of a type parameter is refused when written" "$TOP_LEVEL" \
    '    t.is_a?(TypeParameterType) || (t.macro_class? && !t.struct? && !t.is_a?(GenericClassType))' \
    '    (t.macro_class? && !t.struct? && !t.is_a?(GenericClassType))' \
    -- prelude_mutation pipeline_reference_storage_param || status=1
  # An uncalled def's restriction, or one a call does not match, is never instantiated.
  prove_mutation "a restriction of a ReferenceStorage of an integer is refused where its def is declared" "$TOP_LEVEL" \
    '            if !@strict_instantiation && base_type.is_a?(GenericClassType)' \
    '            if false && !@strict_instantiation && base_type.is_a?(GenericClassType)' \
    -- prelude_mutation pipeline_reference_storage_dead_restriction || status=1
  prove_mutation "a restriction of a ReferenceStorage of a class with subclasses is refused where its def is declared" "$TOP_LEVEL" \
    'reference_storage_argument?(hook.virtual_of(type_args[0]))' 'reference_storage_argument?(type_args[0])' \
    -- prelude_mutation pipeline_reference_storage_dead_restriction || status=1
  prove_mutation "a restriction of a ReferenceStorage of an integer is refused where a call is matched" "$REPO/src/compiler/types/lookup.iyi" \
    '    if base_type.is_a?(GenericClassType) && base_type.as(GenericClassType).reference_storage && !base_type.as(GenericClassType).reference_storage_argument?(type_args[0])' \
    '    if false && base_type.is_a?(GenericClassType) && base_type.as(GenericClassType).reference_storage && !base_type.as(GenericClassType).reference_storage_argument?(type_args[0])' \
    -- prelude_mutation pipeline_reference_storage_dead_restriction || status=1
  prove_mutation "a variable's ReferenceStorage of an integer is no longer refused" "$TOP_LEVEL" \
    '    @strict_instantiation = true' '    @strict_instantiation = false' \
    -- refuses_with_mutation_check pipeline_reference_storage_ivar_refused "Can't instantiate ReferenceStorage(T) with T = Int32 (T must be a reference type)" || status=1
  prove_mutation "T.instance_vars is not answered for a parameter's class" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
    '    if has_instance_vars?(owner)' '    if false && has_instance_vars?(owner)' \
    -- prelude_mutation pipeline_macro_type_instance_vars || status=1
  prove_mutation "a macro's T.instance_vars is read from the facts of a keyed type" "$REPO/src/compiler/macros/methods.iyi" \
    '        if (ivars_lookup = facts.instance_vars_lookup) && method == "instance_vars" && args.empty?' \
    '        if (ivars_lookup = facts.instance_vars_lookup) && method == "instance_vars!" && args.empty?' \
    -- prelude_mutation pipeline_macro_type_instance_vars || status=1
  prove_mutation "class? and struct? of a type node are not answered" "$REPO/src/compiler/macros/methods.iyi" \
    '      if method == "class?" || method == "struct?"' '      if method == "class?!" || method == "struct?!"' \
    -- prelude_mutation pipeline_macro_type_instance_vars || status=1
  prove_mutation "the type of an instance variable carries no facts" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
    '      fact.type_shape = -> : MacroMemberNode { member_shape(held, true) }' \
    '      fact.type_shape = nil' \
    -- prelude_mutation pipeline_macro_type_instance_vars || status=1
  prove_mutation "the type of an instance variable is printed virtual" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
    '               MacroFreeBinding.new(name, type.devirtualize.spelled, "type", [] of String, splat)' \
    '               MacroFreeBinding.new(name, type.spelled, "type", [] of String, splat)' \
    -- prelude_mutation pipeline_macro_type_instance_vars || status=1
  prove_mutation "a virtual type is a class for class?" "$TOP_LEVEL" \
    '    if type.virtual?
      # Hosted TypeNode#class?' '    if false && type.virtual?
      # Hosted TypeNode#class?' \
    -- prelude_mutation pipeline_macro_type_instance_vars || status=1
  prove_mutation "a class type is no class for class?" "$TOP_LEVEL" \
    '      facts.is_class = class_like.as(Bool) && !is_value' '      facts.is_class = false' \
    -- prelude_mutation pipeline_macro_type_instance_vars || status=1
  prove_mutation "a struct type is no struct for struct?" "$TOP_LEVEL" \
    '      facts.is_struct = is_value' '      facts.is_struct = false' \
    -- prelude_mutation pipeline_macro_type_instance_vars || status=1
  prove_mutation "a primitive type is a class for class? and struct?" "$TOP_LEVEL" \
    '    return true unless primitives.includes?(name)' '    return true' \
    -- prelude_mutation pipeline_macro_type_instance_vars || status=1
  prove_mutation "a class that shares a primitive's name is no class for class?" "$TOP_LEVEL" \
    '    found.nil? || found.object_id != object_id' '    false' \
    -- prelude_mutation pipeline_macro_type_instance_vars || status=1
  # A literal class variable of a top-level enum is left to the declarations pass; read as a member the unit assembly
  # makes a constant of it and the lowering refuses "an assignment to a path that names a type or a module".
  prove_mutation "an enum's class variable assignment is converted as a member" "$REPO/src/compiler/compiler.iyi" \
    '        if m.is_a?(Assign) && m.as(Assign).target.is_a?(ClassVar)' '        if false && m.is_a?(Assign) && m.as(Assign).target.is_a?(ClassVar)' \
    -- prelude_mutation pipeline_enum_class_var || status=1
  # A `self.new` or other class method the class writes, called through the bare generic name, is typed on the bare class
  # (its `self` is the plain metaclass) with the class's type variables bound as free variables; a generated one builds
  # the instance the call inferred.
  prove_mutation "a written class method's type variables are not bound as free variables" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '            bound[name] = type unless bound.has_key?(name)' '            bound[name] = type if false' \
    -- prelude_mutation pipeline_generic_class_method || status=1
  prove_mutation "a written new through the bare generic name is typed on the inferred instance" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        rec_type = receiver if @program.generated_new?(original_def)' '        rec_type = receiver' \
    -- prelude_mutation pipeline_generic_class_method || status=1
  prove_mutation "a class method of a bare generic infers no type variables" "$REPO/src/compiler/semantic/match.iyi" \
    '    return nil if defining.nil? || defining.as(ModuleType).object_id != owner.object_id' $'    return nil unless definition.name == "new"\n    return nil if defining.nil? || defining.as(ModuleType).object_id != owner.object_id' \
    -- prelude_mutation pipeline_generic_class_method || status=1
  # The arms of a dispatch bind their free variable from the block once it is typed over every arm's input: without the
  # settling passes the first arm's `U` is the block's result for its own input alone.
  prove_mutation "a dispatch's shared block is not typed over every arm's input" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    until block_settled?(targets, signatures, final)' '    until true || block_settled?(targets, signatures, final)' \
    -- refuses_with_mutation_check pipeline_dispatch_block_array_broken "Array(Int32), not Array(Bool | Int32)" || status=1
  # A block parameter that takes no value: its reads are untyped (as a local the filters narrowed away), the block is
  # typed apart from the flow of the def that never calls it.
  prove_mutation "an unread block's unbound parameter is read as a typed local" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    @dead_depth = @dead_depth + 1 if unread_unbound' '    @dead_depth = @dead_depth + 0 if unread_unbound' \
    -- prelude_mutation pipeline_unread_typed_block_unbound || status=1
  prove_mutation "an unread block's parameter past the inputs is read before assignment" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    type_yielded_block(blk, blk, given, unbound)' '    type_yielded_block(blk, blk, given, nil)' \
    -- prelude_mutation pipeline_unread_typed_block_unbound || status=1
  # A yield with a value that has no type counts no block parameters (hosted gather_yield_block_arg_types returns first).
  prove_mutation "a yield with an untyped value refuses a block with too many parameters" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      if values.size == yielded.size' '      if values.size <= yielded.size' \
    -- prelude_mutation pipeline_yield_untyped_value || status=1
  # A yield of an untyped value after a live one leaves the block's typing to the live one.
  prove_mutation "a yield with an untyped value types the block again after a live yield" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      if block_typed_before && yielded.any? { |given| given.nil? }' '      if false && yielded.any? { |given| given.nil? }' \
    -- prelude_mutation_no_binds pipeline_yield_untyped_value || status=1
  # A class method that names only some of the generic's type variables binds those from its arguments.
  prove_mutation "a bare-called class method that infers no instance binds none of the type variables its arguments name" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      elsif call_node.block_arg.nil? && call_arg_types.size == args.size' '      elsif false && call_node.block_arg.nil? && call_arg_types.size == args.size' \
    -- prelude_mutation pipeline_generic_class_method_partial || status=1
  # A free variable written at a StaticArray's size is bound to the number of the argument's size.
  prove_mutation "a free StaticArray size is bound to another number" "$REPO/src/compiler/semantic/restrictions.iyi" \
    '        bound[name] = NumberValueType.new(inst.program, static.size_literal)' '        bound[name] = NumberValueType.new(inst.program, NumberLiteral.new((static.size_int + 1_i64).to_s))' \
    -- prelude_mutation pipeline_static_array_free_size || status=1
  prove_mutation "a free StaticArray size read in the body is another number" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    literal = number.literal.clone_without_location.at(node).as(NumberLiteral)' '    literal = NumberLiteral.new((number.static_size + 1_i64).to_s).at(node).as(NumberLiteral)' \
    -- prelude_mutation pipeline_static_array_free_size_use || status=1
  prove_mutation "a StaticArray written in the body with a free size has another size" "$REPO/src/compiler/semantic/type_nodes.iyi" \
    '      StaticSize.new(named.static_size, named.literal)' '      StaticSize.new(named.static_size + 1_i64, NumberLiteral.new((named.static_size + 1_i64).to_s))' \
    -- prelude_mutation pipeline_static_array_free_size_use || status=1
  prove_mutation "a StaticArray return type with a free size has another size" "$REPO/src/compiler/semantic/restrictions.iyi" \
    'size = number.literal if number.is_a?(NumberValueType)' 'size = NumberLiteral.new((number.static_size + 1_i64).to_s) if number.is_a?(NumberValueType)' \
    -- prelude_mutation pipeline_static_array_free_size_use || status=1
  prove_mutation "a macro reads a free StaticArray size as a type, not a number" "$REPO/src/compiler/macros/interpreter.iyi" \
    '    return NumberLiteral.new(binding.printed) if binding.kind == "number"' '    return NumberLiteral.new(binding.printed) if false && binding.kind == "number"' \
    -- prelude_mutation pipeline_static_array_free_size_use || status=1
  prove_mutation "two parameters writing one free size take arrays of any sizes" "$REPO/src/compiler/semantic/restrictions.iyi" \
    '      return prior.nil? || number == prior ? RestrictResult.matched(number)' '      return prior.nil? || number != prior ? RestrictResult.matched(number)' \
    -- prelude_mutation pipeline_static_array_free_size_same || status=1
  # The nesting of instantiations the port refuses is bounded at 1024, above hosted's stack (near 900 defs); at 512
  # the chain of 600 is refused with "instantiation depth exceeded".
  prove_mutation "an instantiation 512 deep is refused" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    if @typing_stack.size >= 1024' '    if @typing_stack.size >= 512' \
    -- prelude_mutation pipeline_instantiation_depth_chain || status=1
  # Two calls with the same argument types and different matched types are two instances: keyed by the argument
  # types alone, `g(4, 6_i64)` after `g(4, wide)` reads the Int64 instance.
  prove_mutation "an instance is keyed by the argument types before the numeric cast" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      if cast.object_id != type.object_id && (number = cast.name_number(@program))' \
    '      if false && cast.object_id != type.object_id && (number = cast.name_number(@program))' \
    -- prelude_mutation pipeline_autocast_free_var || status=1
  # The program a `run` names is built by the tool as hosted builds it, with the iyi prelude; asked without, the program
  # cannot be built and the compile that runs it is refused.
  prove_mutation "a macro's program is built without the prelude" "$REPO/src/compiler/macros/runner.iyi" \
    '[source, "-o", output, "--pipeline", "typed", "--prelude", "--target", target, "--release"]' \
    '[source, "-o", output, "--pipeline", "typed", "--target", target, "--release"]' \
    -- prelude_mutation pipeline_macro_run || status=1
  if [ "$macro_run_baseline" -eq 1 ]; then
    # Code a macro outside the package writes is judged as the macro that wrote it; judged as the call's package, the
    # dependency's `env`, `read_file`, `file_exists?` and `run` are all allowed.
    prove_mutation "a macro's expansion is judged as the package that called it" "$REPO/src/compiler/macros/engine.iyi" \
      '      return loc.macro_origin unless loc.macro_origin.empty?' '      nil' \
      -- macro_run_mutation macro_run_dep/app/dep_env || status=1
    # A macro a derive calls is the derive's code; `run` is available to it when only the derive's own expansion is.
    prove_mutation "a macro a derive calls may run a program" "$REPO/src/compiler/semantic/top_level.iyi" \
      'scope.macro_name_facts, @program.top_level_locals, in_derive: InlineMacroLedger.expanding_derive?, inside_type: @current_type.macro_scope_name != "<Program>")' \
      'scope.macro_name_facts, @program.top_level_locals, in_derive: false, inside_type: @current_type.macro_scope_name != "<Program>")' \
      -- macro_run_mutation pipeline_macro_run_derive || status=1
    # A location pragma in a program's output names a file for display only: the dependency's text is still its own.
    prove_mutation "a location pragma gives a macro's text the file it names" "$REPO/src/compiler/macros/engine.iyi" \
      '      if loc.macro_origin.empty?' '      if loc.macro_expansion && loc.macro_origin.empty?' \
      -- macro_run_mutation macro_run_dep/app/dep_spoof || status=1
    # The file name in a location pragma is a string literal (the lexer reads it as one): `\a` and `\b` are control characters,
    # and a backslash before any other character drops (Windows paths printed into a pragma read as hosted reads them).
    prove_mutation "a location pragma's file name reads the control escapes of a string literal" "$REPO/src/compiler/syntax/lexer.iyi" \
      $'          when \'a\'\n            string_token_escape_value("\\a")' $'          when \'A\'\n            string_token_escape_value("\\a")' \
      -- macro_run_mutation macro_run_dep/app/dep_escape || status=1
    prove_mutation "a location pragma's file name drops a backslash before a character with no escape" "$REPO/src/compiler/syntax/lexer.iyi" \
      $'            @token.value = current_char.to_s\n            unless delimiter_state.kind.array? && char.ascii_whitespace?' $'            @token.value = "\\\\" + current_char.to_s\n            unless delimiter_state.kind.array? && char.ascii_whitespace?' \
      -- macro_run_mutation macro_run_dep/app/dep_escape || status=1
    # Every place of a dependency macro's text is the macro's, however many location pragmas the text holds: a second pragma
    # found the lexer out of the expansion's place and gave what followed the calling file as its owner.
    prove_mutation "a second location pragma gives a macro's text the calling file as its owner" "$REPO/src/compiler/syntax/lexer.iyi" \
      '    @origin = @reads_expansion ? "" : @source_name' '    @origin = @macro_expansion ? "" : @source_name' \
      -- macro_run_mutation macro_run_dep/app/dep_two_env || status=1
    # A cached program is answered only while the files a search of the path looked at first are still absent, and only for
    # the directories the path names (not its spelling).
    prove_mutation "a cached run program is kept after an earlier file appears on the search path" "$REPO/src/compiler/command/build_inputs.iyi" \
      '    (kind == "d" ? directory_stamp(name) : file_stamp(name)) == stamp' \
      '    stamp == "absent" || (kind == "d" ? directory_stamp(name) : file_stamp(name)) == stamp' \
      -- macro_run_cache_mutation || status=1
    if [ "$HOST_OS" = windows ]; then
      host_limited "selfhost_pipeline: the cache key's spelling proof needs the relative search path entries hosted's build cannot take on Windows"
    else
      prove_mutation "a cached run program is keyed by the spelling of the search path" "$REPO/src/compiler/macros/runner.iyi" \
        '#{resolved.join(":")}' '#{search_path.join(":")}' \
        -- macro_run_cache_mutation || status=1
    fi
    # A location pragma in the text a program writes is read where the lexer reads a comment's start, not inside a comment.
    prove_mutation "a location pragma inside a comment of a macro's code is read" "$REPO/src/compiler/syntax/lexer.iyi" \
      $'    @pos = TextScan.plain_line_end(@source, @pos)\n    while current_char != \'\\n\' && current_char != \'\\0\'\n      next_char_no_column_increment' $'    while current_char != \'\\n\' && current_char != \'\\0\' && !location_pragma_ahead?\n      next_char_no_column_increment' \
      -- prelude_mutation pipeline_macro_pragma_text || status=1
  fi
  # The allocate primitive of a dispatch arm: without it the arm of `Gen(Int32).class` is the refusal `primitive allocate`.
  prove_mutation "the allocate primitive of a dispatch arm is not ported" "$REPO/src/compiler/lower/primitives.iyi" \
    '  if name == "allocate"' '  if name == "allocate_not_ported"' \
    -- prelude_mutation pipeline_allocate_virtual || status=1
  # A concrete base's own arm allocates the base and upcasts it to its virtual type; without the allocation the arm
  # holds an undefined pointer and `Open.new.tag` crashes.
  prove_mutation "a virtual type is allocated as an undefined value" "$REPO/src/compiler/lower/primitives.iyi" \
    '    return upcast(low, primitive_allocate(low, base), base, inst)' \
    '    return low.builder.const_undef(low.typer.llvm_type(inst))' \
    -- prelude_mutation pipeline_allocate_virtual || status=1
  if [ "$allocate_abstract_baseline" -eq 1 ]; then
    # An abstract base's primitive with its `extra` is no primitive: its def's body is the raise. Read as the primitive
    # it allocates the abstract class instead of panicking.
    prove_mutation "a primitive that has an extra is still a primitive" "$REPO/src/compiler/lower/helpers.iyi" \
      '    return nil unless body.as(Primitive).extra.nil?' '    return body.as(Primitive).name unless body.as(Primitive).extra.nil?' \
      -- closure_run_mutation_check pipeline_allocate_abstract panic || status=1
    # Typed without its `extra`, the abstract arm has no body to lower.
    prove_mutation "an abstract virtual allocation has no raise" "$REPO/src/compiler/semantic/main_visitor.iyi" \
      '            node.extra = extra' '            node.extra = nil' \
      -- closure_run_mutation_check pipeline_allocate_abstract panic || status=1
  fi
  # Class is Object's metaclass with Value as its superclass; made Value's metaclass, a generic instance's class
  # does not meet it and `Box(Int32) == Box(Int32)` takes Object#== (false).
  prove_mutation "Class is Value's metaclass" "$TOP_LEVEL_SRC" \
    '    klass = MetaclassType.new(self, self, "Class", obj)' '    klass = MetaclassType.new(self, self, "Class", val)' \
    -- prelude_mutation pipeline_class_metaclass || status=1
  # A metaclass's own metaclass is Class: without it `Int32.class` is a metaclass of its own, with another id.
  prove_mutation "a metaclass's metaclass is not Class" "$TOP_LEVEL_SRC" \
    '    @program.types["Class"].as(ModuleType)' '    super' \
    -- prelude_mutation pipeline_generic_ids || status=1
  # A metaclass's parents are hosted's (MetaclassType#parents: the superclass's metaclass, Class, Value for Class):
  # without them no metaclass is a Class, and `Class.same_as?` finds no overload for Object.class. (A generic
  # instance's metaclass against a virtual metaclass takes the generic branch first, and a restricted generic instance
  # takes its own metaclass, as hosted; each alone gives the other's answer, so neither is a mutation here.)
  prove_mutation "a metaclass has no parents" "$REPO/src/compiler/types/intersect.iyi" \
    '      return t.as(MetaclassType).parents' '      return [] of Type' \
    -- prelude_mutation pipeline_class_metaclass || status=1
  # `par(i).is_a?(K1)` (K1(T) < Par(T)) searches K1's instantiations, and an `if` narrows `o` by it; `base(i).is_a?(GB)`
  # is GB's instances and subclasses. Without the search the `if`'s branch is unreachable (the program traps); without
  # GB's instances the test is false for every receiver.
  prove_mutation "a virtual receiver's is_a? of a generic does not search its instantiations" "$REPO/src/compiler/types/intersect.iyi" \
    '    if base.is_a?(GenericInstanceType) && t2.is_a?(GenericClassType)' '    if false' \
    -- prelude_mutation pipeline_class_metaclass || status=1
  prove_mutation "a generic class does not stand for its instances and subclasses" "$REPO/src/compiler/types/indirection.iyi" \
    '    if type.is_a?(GenericClassType)' '    if false' \
    -- prelude_mutation pipeline_class_metaclass || status=1
  # A class method on a non-generic metaclass reads its own id for an implicit crystal_type_id (`Kid == Kid`).
  prove_mutation "an implicit crystal_type_id in a class method reads the instance type's id" "$REPO/src/compiler/lower/primitives.iyi" \
    '      meta = TypeQueries.metaclass?(ct.as(Type)) ? ct : TypeUnification.metaclass_of(ct.as(Type))' '      meta = ct' \
    -- prelude_mutation pipeline_class_metaclass || status=1
  # A method called on Class itself is Class's: named after Object, Class == Object reads Object.class's id twice.
  prove_mutation "a method called on Class is owned by Object" "$REPO/src/compiler/lower/fun.iyi" \
    '  return meta if TypeQueries.class_itself?(meta)' '  return meta if false' \
    -- prelude_mutation pipeline_class_metaclass || status=1
  prove_mutation "a class method reached from Object or Class is named without its defining owner" "$REPO/src/compiler/lower/fun.iyi" \
    '  return shown if defined_spell == shown && !(class_method && found.object_id != start.as(Type).object_id)' \
    '  return shown if defined_spell == shown' \
    -- prelude_mutation pipeline_class_metaclass || status=1
  prove_mutation "a receiverless call in a method of Class is refused" "$REPO/src/compiler/lower/call.iyi" \
    'ct.is_a?(GenericClassType) || TypeQueries.class_itself?(ct) || ' 'ct.is_a?(GenericClassType) || ' \
    -- prelude_mutation pipeline_class_metaclass || status=1
  prove_mutation "@type in a def typed on Class is Object" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      return scope.macro_scope_name if TypeQueries.class_itself?(scope)' '      nil' \
    -- prelude_mutation pipeline_class_metaclass || status=1
  # Array(String) copies Array's instance variables as it is made, so Pointer(String) is made right after it.
  prove_mutation "a generic instance made after the declarations copies its generic's instance variables late" "$REPO/src/compiler/types/instances.iyi" \
    '    inst.instance_vars if @program.declarations_resolved' '    nil' \
    -- prelude_mutation pipeline_generic_ids || status=1
  prove_mutation "an alias's value is not a declaration site" "$TOP_LEVEL_SRC" \
    '    @program.record_alias_site(alias_type, @program.record_type_declaration(scope, [node.value] of ASTNode))' '    nil' \
    -- prelude_mutation pipeline_generic_ids || status=1
  prove_mutation "an alias a top-level path call names is not made ahead of the declarations" "$TOP_LEVEL_SRC" \
    '        @program.record_top_level_alias(macro_scope.as(AliasType))' '        nil' \
    -- prelude_mutation pipeline_generic_ids || status=1
  # Anchored on its guard: the same record line also stands in visit(TypeDeclaration) for instance and class variables.
  prove_mutation "an instance variable's uninitialized type is not a declaration site" "$TOP_LEVEL_SRC" \
    '      @program.record_type_declaration(@current_type, [node.declared_type] of ASTNode) if node.var.is_a?(InstanceVar)' \
    '      nil' \
    -- prelude_mutation pipeline_generic_ids || status=1
  # Class is among Value's subclasses: without it Object+.class and Value+.class leave Class out, and
  # `Class.is_a?(Object.class)` is false.
  prove_mutation "Class is not among Value's subclasses" "$TOP_LEVEL_SRC" \
    '    val.register_subclass(klass)' '    nil' \
    -- prelude_mutation pipeline_class_metaclass || status=1
  # A virtual metaclass's parent is its base's superclass's metaclass: without it `Base+.class` is no Object and no
  # Value, and `Object === k` is false.
  prove_mutation "a virtual metaclass has no parents" "$REPO/src/compiler/types/intersect.iyi" \
    '      return [meta.nil? ? t.program.types["Class"] : meta.as(Type)] of Type' '      return [] of Type' \
    -- prelude_mutation pipeline_class_metaclass || status=1
  # A generic class's including types keep its unbound instances: the match numbers GB(T) before Class.
  prove_mutation "a generic class's including types leave its unbound instances out" "$REPO/src/compiler/types/intersect.iyi" \
    '    generic.instantiated_types.each { |instance| members << instance }' \
    '    generic.instantiated_types.each { |instance| members << instance unless TypeQueries.unbound?(instance) }' \
    -- prelude_mutation pipeline_generic_match || status=1
  # is_a? and as? filter by the written type; filtered by its including types, GB(T) becomes GB(T)+, which has no ids.
  prove_mutation "is_a? filters by the restriction's including types" "$REPO/src/compiler/lower/lower.iyi" \
    '  filtered = TypeIntersect.common_descendent(low.analysed.program, ot, const_t.as(Type))' \
    '  filtered = TypeIntersect.common_descendent(low.analysed.program, ot, TypeIndirection.remove_indirection(const_t.as(Type)))' \
    -- prelude_mutation pipeline_class_metaclass || status=1
  # The cast falls back to the written type when what it filtered is not the type the typing found: the check switches that off.
  prove_mutation "as? filters by the target's including types" "$REPO/src/compiler/lower/lower.iyi" \
    '  filtered = TypeIntersect.common_descendent(low.analysed.program, obj_type, to_raw.as(Type))' \
    '  filtered = TypeIntersect.common_descendent(low.analysed.program, obj_type, to_type)' \
    -- mutation_with_line "$REPO/src/compiler/lower/lower.iyi" \
    '    result_t = to_raw.as(Type) if !TypeIndirection.one_form?(found.as(Type), res_t.as(Type))' '' \
    prelude_mutation pipeline_generic_match || status=1
  # `o.as?(GB)` is a nilable GB laid out and identified as GB's including union: the id numbers that union before
  # Class; as a nilable reference union it numbers nothing, and laid out as GB itself it is an i1.
  prove_mutation "a generic class with Nil is a nilable reference union" "$REPO/src/compiler/types/unification.iyi" \
    ' && !not_nil_t.is_a?(GenericClassType) && ' ' && ' \
    -- prelude_mutation pipeline_generic_match || status=1
  # The id asked for a nilable generic class is its including union's (remove_indirection), numbering that
  # union before Class; asked for the generic itself, the union takes no number and Class's id is one less.
  prove_mutation "a nilable generic class's id is its generic's" "$REPO/src/compiler/lower/cast.iyi" \
    'low.type_ids.type_id(inner) if inner.is_a?(UnionType)' \
    'low.type_ids.type_id(rt.as(NilableType).not_nil_type) if inner.is_a?(UnionType)' \
    -- prelude_mutation pipeline_generic_match || status=1
  # `when GB`'s subject, read by `it`, is a temporary typed GB: laid out as an i1 it is no pointer.
  prove_mutation "a generic class with implementors is laid out as an i1" "$REPO/src/compiler/lower/typer.iyi" \
    '      return llvm_type(including, wants_size) unless including.object_id == type.object_id' '      nil' \
    -- prelude_mutation pipeline_generic_narrow || status=1
  # `.class` is the one call asked of the unbound instance GB(T): left out with the rest, its metaclass is not numbered.
  prove_mutation "an unbound instance is not asked its class" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    'next if node.name != "class" && ' 'next if ' \
    -- prelude_mutation pipeline_generic_narrow || status=1
  # GB's metaclass and its unbound instance GB(T)'s both print `GB(T).class`: numbered as one, Class's id is one less.
  prove_mutation "a generic class's metaclass is numbered under its instance's name" "$REPO/src/compiler/lower/type_id.iyi" \
    '      return "#{type.full_name} (generic)"' '      return type.full_name' \
    -- prelude_mutation pipeline_generic_narrow || status=1
  # A Base+ made by merging A with GB(Int32) and GD(String) narrowed by `when GB` keeps the subject in a temporary
  # typed GB: laid out as an i1 it is no pointer.
  prove_mutation "a merged Base+ narrowed by a generic class is laid out as an i1" "$REPO/src/compiler/lower/typer.iyi" \
    '      return llvm_type(including, wants_size) unless including.object_id == type.object_id' '      nil' \
    -- prelude_mutation pipeline_generic_merge_narrow || status=1
  # SB+'s layout asks each subtype whether it holds a pointer; refused, the virtual struct cannot be laid out.
  prove_mutation "has_inner_pointers? of a virtual struct is refused" "$REPO/src/compiler/lower/layouts.iyi" \
    '    return !type.struct? || type.as(VirtualType).hosted_subtypes.any? { |t| has_inner_pointers?(t) }' \
    $'    raise "BUG: has_inner_pointers? of a virtual struct is not ported" if type.struct?\n    return true' \
    -- prelude_mutation pipeline_virtual_generic_struct || status=1
  # SB+ stands for the union of its concrete types (hosted VirtualType#remove_indirection), which stores SG(Int32) and
  # SA and matches their ids; left virtual, a struct value has no virtual slot to go to.
  prove_mutation "a virtual struct stands for itself" "$REPO/src/compiler/types/indirection.iyi" \
    '      concrete = concrete_types(type.as(VirtualType).base_type)' '      return type' \
    -- prelude_mutation pipeline_virtual_generic_struct || status=1
  # A union or virtual struct `@s`, `obj.@s` and inlined getter `b.s` are the receiver's storage: a dispatched `bump`
  # changes the field (hosted 205); read as a copy, the field keeps 5.
  prove_mutation "a dispatched union instance variable is a copy" "$REPO/src/compiler/lower/call.iyi" \
    '    return instance_var_receiver_pointer(low, owner.as(Type), obj.as(InstanceVar).name, self_var.as(LowerVar).pointer, runtime_type)' \
    '    return nil' \
    -- prelude_mutation pipeline_union_storage_dispatch || status=1
  prove_mutation "a virtual struct field's storage is compared as SB+" "$REPO/src/compiler/lower/instance_var.iyi" \
    '  return nil unless TypeIndirection.one_form?(TypeIndirection.remove_indirection(instance_var_type(owner, name)), TypeIndirection.remove_indirection(st))' \
    '  return nil unless TypeIndirection.one_form?(instance_var_type(owner, name), st)' \
    -- prelude_mutation pipeline_union_storage_dispatch || status=1
  prove_mutation "a dispatched union obj.@x is a copy" "$REPO/src/compiler/lower/call.iyi" \
    '  return read_instance_var_receiver(low, obj.as(ReadInstanceVar), runtime_type) if obj.is_a?(ReadInstanceVar)' \
    '  return nil if obj.is_a?(ReadInstanceVar)' \
    -- prelude_mutation pipeline_union_storage_dispatch || status=1
  prove_mutation "a dispatched union getter result is a copy" "$REPO/src/compiler/lower/call.iyi" \
    '      receiver = lower_receiver(low, node, passed_by_value?(runtime_type))' \
    '      receiver = lower_receiver(low, node)' \
    -- prelude_mutation pipeline_union_storage_dispatch || status=1
  # A struct, a union of structs or a virtual struct stored in a union that holds `SB+` is one of its members, as hosted
  # stores it (the struct's own type id and bytes); a method of the abstract struct takes the union's address as its
  # self and reads its fields from the union's value area. Refused as a non-member, or taking the union by value, or
  # reading a field at the type id word, the port refuses or prints what hosted does not.
  prove_mutation "a struct under a virtual struct union member is refused" "$REPO/src/compiler/lower/cast.iyi" \
    '  return false unless member.is_a?(VirtualType) && member.struct?' '  return false' \
    -- cast_members_check prelude_mutation pipeline_virtual_struct_union || status=1
  prove_mutation "a virtual struct inside a union is refused under its base" "$REPO/src/compiler/lower/cast.iyi" \
    '  value = value_type.is_a?(VirtualType) ? value_type.as(VirtualType).base_type : value_type' '  value = value_type' \
    -- cast_members_check prelude_mutation pipeline_virtual_struct_union || status=1
  prove_mutation "a virtual struct's method takes its self by value" "$REPO/src/compiler/lower/instance_var.iyi" \
    '  return false unless s.is_a?(ClassType) || s.is_a?(GenericClassInstanceType) || s.is_a?(VirtualType)' '  return false unless s.is_a?(ClassType) || s.is_a?(GenericClassInstanceType)' \
    -- prelude_mutation pipeline_virtual_struct_union || status=1
  prove_mutation "a virtual struct's field is read at the union's type id" "$REPO/src/compiler/lower/instance_var.iyi" \
    '      if actual.is_a?(UnionType)' '      if false' \
    -- prelude_mutation pipeline_virtual_struct_union || status=1
  # A struct field read through parentheses, `if`, `case`, `&&`, an assignment or declaration, an `.as` cast, a macro
  # expansion, a yielding block call (its `return` and `next` too) or a getter dispatched over a union of owners is the
  # receiver's storage, as hosted passes the address through: each `bump` changes the field. Lowered as a value, the
  # receiver is a copy and the field keeps its value.
  prove_mutation "a parenthesized receiver is a copy" "$REPO/src/compiler/lower/lower.iyi" \
    '      codegen_part(low, last_address && low.needs_value, exprs[i])' '      codegen_part(low, false, exprs[i])' \
    -- prelude_mutation pipeline_receiver_address || status=1
  prove_mutation "an if or ternary receiver is a copy" "$REPO/src/compiler/lower/lower.iyi" \
    '  join_address = low.address_node == node.object_id' '  join_address = false' \
    -- prelude_mutation pipeline_receiver_address || status=1
  prove_mutation "a case receiver is a copy" "$REPO/src/compiler/lower/lower.iyi" \
    '      codegen_part(low, low.address_node == node.object_id, expanded)' '      codegen_node(low, expanded)' \
    -- prelude_mutation pipeline_receiver_address || status=1
  prove_mutation "an && receiver is a copy" "$REPO/src/compiler/lower/lower.iyi" \
    $'  if expanded = recorded\n    codegen_part(low, low.address_node == node.object_id, expanded)' \
    $'  if expanded = recorded\n    codegen_node(low, expanded)' \
    -- prelude_mutation pipeline_receiver_address || status=1
  prove_mutation "an assignment receiver is the assigned copy" "$REPO/src/compiler/lower/lower.iyi" \
    '  codegen_part(low, value_address, node.value)' '  codegen_node(low, node.value)' \
    -- prelude_mutation pipeline_receiver_address || status=1
  prove_mutation "a getter dispatched over a union of owners is a copy" "$REPO/src/compiler/lower/call.iyi" \
    'params, arm_values, arm_address)' 'params, arm_values, false)' \
    -- prelude_mutation pipeline_receiver_address || status=1
  prove_mutation "a cast receiver is a copy" "$REPO/src/compiler/lower/lower.iyi" \
    '  cast_address = low.address_node == node.object_id' '  cast_address = false' \
    -- prelude_mutation pipeline_receiver_address || status=1
  prove_mutation "a macro expansion receiver is a copy" "$REPO/src/compiler/lower/lower.iyi" \
    '    macro_address = low.address_node == node.object_id' '    macro_address = false' \
    -- prelude_mutation pipeline_receiver_address || status=1
  prove_mutation "a yielding block call receiver is a copy" "$REPO/src/compiler/lower/call.iyi" \
    '    visit_address(low, def_node.body)' '    visit_node(low, def_node.body)' \
    -- prelude_mutation pipeline_receiver_address || status=1
  prove_mutation "a with-yield scope or macro call receiver is a copy" "$REPO/src/compiler/lower/lower.iyi" \
    '    call_address = low.address_node == node.object_id' '    call_address = false' \
    -- prelude_mutation pipeline_with_receiver_address || status=1
  prove_mutation "a yield receiver is the block's copy" "$REPO/src/compiler/lower/block.iyi" \
    '  yield_address = low.address_node == node.object_id' '  yield_address = false' \
    -- prelude_mutation pipeline_receiver_address || status=1
  prove_mutation "a return or next value joins a block call as a copy" "$REPO/src/compiler/lower/block.iyi" \
    '    if phi.merges_address' '    if false' \
    -- prelude_mutation pipeline_receiver_address || status=1
  prove_mutation "a typed declaration receiver is the declared copy" "$REPO/src/compiler/lower/lower.iyi" \
    '  declared_address = low.address_node == node.object_id' '  declared_address = false' \
    -- prelude_mutation pipeline_receiver_address || status=1
  # A bare call asks the class it is on, then the scope around it (hosted call.cr lookup_matches_in_type).
  prove_mutation "a subclass that declares nothing runs the program's def for a bare call" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      found = silent ? @no_arms : lookup_call_arms(lookup_subtype, owner, node.name, node.args, node, ArmWalk::Modules, infer_class_vars, false, !first_pass)' \
    '      found = lookup_call_arms(lookup_subtype, owner, node.name, node.args, node, ArmWalk::Modules, infer_class_vars, true, !first_pass)' \
    -- prelude_mutation pipeline_virtual_bare_call || status=1
  prove_mutation "the program's def answers a bare call before the subclasses of an abstract class" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    base_matches = lookup_call_arms(lookup_base, virtual_owner, node.name, node.args, node, ArmWalk::Parents, infer_class_vars, false, !first_pass)' \
    '    base_matches = lookup_call_arms(lookup_base, virtual_owner, node.name, node.args, node, ArmWalk::Parents, infer_class_vars, true, !first_pass)' \
    -- prelude_mutation pipeline_virtual_bare_call || status=1
  prove_mutation "a subclass overrides the program's def a bare call falls to" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        return scoped.matches if scoped.cover_all?' '' \
    -- prelude_mutation pipeline_virtual_bare_call || status=1
  prove_mutation "a class that takes some of a bare call's types keeps the call from the program's def" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '(subtypes.empty? ? base_matches.empty? : !base.abstract? && !base_matches.cover_all?)' '(base_matches.empty? && (subtypes.empty? || !base.abstract?))' \
    -- prelude_mutation pipeline_virtual_bare_call || status=1
  prove_mutation "a bare call the class does not take passes the file's private defs over" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '(@program, @program, name, node.args, node, ArmWalk::Own, infer_class_vars, true, autocast)' '(@program, @program, name, node.args, node, ArmWalk::Own, infer_class_vars, false, autocast)' \
    -- prelude_mutation pipeline_virtual_bare_call || status=1
  prove_mutation "a file's private def that takes some of the types keeps a call from the program's" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'      return found if found.error || found.cover_all?\n    end\n    # Private defs' $'      return found if found.error || !found.empty?\n    end\n    # Private defs' \
    -- prelude_mutation pipeline_private_partial || status=1
  prove_mutation "a file's private def that takes some of the types keeps a number from being cast for the program's" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    if program_asked && widened.error.nil? && !widened.cover_all?' '    if program_asked && widened.error.nil? && widened.empty?' \
    -- prelude_mutation pipeline_private_partial || status=1
  prove_mutation "a module's value is covered as the classes that include the module, without their subclasses" "$REPO/src/compiler/semantic/cover.iyi" \
    '        append(including, result)' '        result << including' \
    -- prelude_mutation pipeline_module_abstract_includer || status=1
  prove_mutation "a class a module reaches twice is covered by a def that takes it" "$REPO/src/compiler/semantic/cover.iyi" \
    '        append(signature.arg_types[i], types)
        return false if repeated?(types)' '        append(signature.arg_types[i], types)' \
    -- prelude_mutation pipeline_module_abstract_includer || status=1
  prove_mutation "a def that takes an abstract class covers its generic subclass as written" "$REPO/src/compiler/semantic/cover.iyi" \
    'hosted_subtypes.each { |member| append(member, result) }' 'subtypes.each { |member| append(member, result) }' \
    -- prelude_mutation pipeline_module_abstract_includer || status=1
  prove_mutation "a union's virtual member is covered by its subtypes alone" "$REPO/src/compiler/semantic/cover.iyi" \
    '      type.as(UnionType).union_types.each { |member| append(member, result) }
    else' '      type.as(UnionType).union_types.each { |member| append_match(member, result) }
    else' \
    -- prelude_mutation pipeline_module_abstract_includer || status=1
  # A block that calls the def it is written in has no type while that def has none (SpeculationLedger#blanks).
  prove_mutation "a block with no type yet binds nothing to its def's free variable" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      return @speculation.blanks == blanks' '      return true' \
    -- prelude_mutation pipeline_recursion_free_block || status=1
  prove_mutation "a captured block with no type yet binds nothing to its def's free variable" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '(@dead_depth > 0 || @speculation.blanks != captured_blanks)' '@dead_depth > 0' \
    -- prelude_mutation pipeline_recursion_free_block || status=1
  prove_mutation "a bare call the class does not take casts no number for the defs around it" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'      return around if around.error || around.cover_all?\n    end' '    end' \
    -- prelude_mutation pipeline_virtual_bare_call || status=1
  prove_mutation "lowering looks for a subclass's arm in the program" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    'node.args, node, walk, false, false, converts)' 'node.args, node, walk, false, walk == ArmWalk::Modules, converts)' \
    -- prelude_mutation pipeline_virtual_bare_call || status=1
  prove_mutation "a def of the file's module is asked for the object a bare call is made in" "$REPO/src/compiler/lower/call.iyi" \
    '  defining = low.analysed.program.def_owner(arm.definition)' '  defining = low.analysed.program' \
    -- prelude_mutation pipeline_module_bare_dispatch || status=1
  prove_mutation "a bare call typed before a class has an instance stays without a type" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      owner = (receiver = call.obj) ? type_of?(receiver) : leaf.owner' \
    '      owner = (receiver = call.obj) ? type_of?(receiver) : nil' \
    -- prelude_mutation pipeline_leaf_bare_call || status=1
  prove_mutation "a class's copy of the def it inherits is one a call typed before it has to run" "$REPO/src/compiler/lower/call.iyi" \
    '      return level unless found.matches.all? { |match| low.analysed.program.inherited_copy?(match.definition) }' \
    '      return level unless found.matches.empty?' \
    -- prelude_mutation pipeline_inherited_copy || status=1
  prove_mutation "an abstract class answers a bare call with the program's def" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    'node.args, node, walk, false, false, converts)' 'node.args, node, walk, false, walk == ArmWalk::Parents, converts)' \
    -- prelude_mutation pipeline_virtual_bare_call || status=1
  # The subclasses that declare a name are kept until the program's shape or, with a generic below the class, its instances
  # change (MainVisitor#virtual_reach).
  prove_mutation "a class with a generic below it keeps its subclasses past the next instance" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      return known if known.clock < 0 || known.clock == @program.type_clock' \
    '      return known' \
    -- prelude_mutation pipeline_virtual_speakers || status=1
  prove_mutation "a generic below a class is not waited for" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    'may_grow?(TypeQueries.virtual_type(base)) ? @program.type_clock : -1' \
    '-1' \
    -- prelude_mutation pipeline_virtual_speakers || status=1
  prove_mutation "a subclass that declares nothing is passed over where the class does not answer whole" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    asked = speakers if speakers && base_matches.cover_all? && !copies_macro_defs' \
    '    asked = speakers if speakers' \
    -- prelude_mutation pipeline_virtual_speakers || status=1
  prove_mutation "the subclasses that declare a method answer for the class methods of its name" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    table = metaclass ? reach.class_speakers : reach.speakers' \
    '    table = reach.speakers' \
    -- prelude_mutation pipeline_virtual_speakers || status=1
  # A def says once which of its lists declare a local (PlainLists).
  prove_mutation "a list that declares a local with a value is plain" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      @kept += 1 if node.var.is_a?(Var) && node.value' \
    '      nil' \
    -- prelude_mutation pipeline_declared_lists || status=1
  prove_mutation "a list with a macro that declares a local is plain" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'    elsif node.is_a?(MacroIf) || node.is_a?(MacroFor) || node.is_a?(MacroExpression) || (node.is_a?(Call) && node.expanded)\n      @kept += 1' \
    '    elsif node.is_a?(MacroIf) || node.is_a?(MacroFor) || node.is_a?(MacroExpression) || (node.is_a?(Call) && node.expanded)' \
    -- prelude_mutation pipeline_declared_lists || status=1
elif [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  echo "  INVALID: the prelude fixture mutations have no passing baseline" >&2
  status=1
fi
if [ "$pointer_baseline" -eq 1 ]; then
  prove_mutation "a proc pointer's call is not placed at the pointer" "$REPO/src/compiler/semantic/literal_expander.iyi" \
    '    body = Call.new(obj, node.name, call_args, nil, nil, nil, false, nil, node.global).at(node)' \
    '    body = Call.new(obj, node.name, call_args, nil, nil, nil, false, nil, node.global)' \
    -- pointer_mutation || status=1
  prove_mutation "a proc pointer has no location" "$REPO/src/compiler/syntax/parser.iyi" \
    '      return parse_fun_pointer.at(location) unless @token.keyword == Keyword::DO' \
    '      return parse_fun_pointer unless @token.keyword == Keyword::DO' \
    -- pointer_mutation || status=1
fi
if [ "$late_baseline" -eq 1 ]; then
  prove_mutation "a macro defined after its top-level call is expanded" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        if written_in.lookup_call_macro?(node, in_body: true)' '        if false' \
    -- late_mutation pipeline_macro_later || status=1
  prove_mutation "the declaration pass does not read a top-level call's arguments" "$TOP_LEVEL_SRC" \
    '    node.args.each { |arg| accept_nested(arg) }' '    nil' \
    -- late_mutation pipeline_macro_later || status=1
  prove_mutation "the declaration pass does not read an assignment's value" "$TOP_LEVEL_SRC" \
    '    accept_nested(node.value) unless node.target.is_a?(Path)' '    nil' \
    -- late_mutation pipeline_macro_later_private || status=1
  prove_mutation "the declaration pass does not read an array literal's elements" "$TOP_LEVEL_SRC" \
    '    node.elements.each { |element| accept_nested(element) }' '    nil' \
    -- late_mutation pipeline_macro_later_array || status=1
  prove_mutation "the declaration pass does not read a hash literal's values" "$TOP_LEVEL_SRC" \
    '      accept_nested(entry.value)' '      nil' \
    -- late_mutation pipeline_macro_later_hash || status=1
  prove_mutation "a literal's expansion drops the declaration pass's record of its calls" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      carry_late_macro_calls(node, tree)' '      nil' \
    -- late_mutation pipeline_macro_later_array || status=1
  prove_mutation "the declaration pass does not read a hash literal's keys" "$TOP_LEVEL_SRC" \
    '      accept_nested(entry.key)' '      nil' \
    -- late_mutation pipeline_macro_later_hkey || status=1
  prove_mutation "a literal's copy of a macro call loses the record of the calls in its expansion" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      first_pass.accept(self)' '      nil' \
    -- late_mutation pipeline_macro_later_wrap || status=1
  # The main pass expands a macro called in a top-level block itself (lower_macro_nested runs the same without the
  # declaration pass's read), so the read shows in the record it leaves: a macro defined later is refused.
  prove_mutation "the declaration pass does not read a top-level call's block" "$TOP_LEVEL_SRC" \
    '      accept_nested(block.body)' '      nil' \
    -- late_mutation pipeline_macro_later_block || status=1
  # The same for a proc literal's body (hosted visit(ProcLiteral), top_level_visitor.cr 2659-2674).
  prove_mutation "the declaration pass does not read a proc literal's body" "$TOP_LEVEL_SRC" \
    '    accept_nested(node.def.body)' '    nil' \
    -- late_mutation pipeline_macro_later_proc || status=1
else
  echo "  INVALID: the macro-defined-later mutations have no passing baseline" >&2
  status=1
fi
# A require a macro writes in a body. Hosted refuses both fixtures (can't require inside type declarations; can't
# require inside def). pipeline_require_again_impl requires r in an impl body and again at the top level: the port
# parses the expansion as hosted does, inside a type (type_nest = 1, inline_macros.iyi expand_inline_macro), and its
# parser refuses the require with hosted's bare sentence; without that it read the
# require, found r no place, and refused it by another sentence (the loader's, for a file whose code has none).
# pipeline_require_in_def has the require in a def body: the port parses the expansion as the def's body, as hosted
# does, and its parser refuses the require there with hosted's bare sentence (a macro text's syntax error carries no
# place of its own: its site is named on a line after it); without that it reached lower and failed there on the Require.
# require_body_refusal TOOL FIXTURE PATTERN: 0 when TOOL refuses FIXTURE, writes nothing and says PATTERN (an ERE);
# 1 when it writes the executable or refuses with another sentence; 2 otherwise.
require_body_refusal() {
  local tool="$1" fixture="$2" pattern="$3" rc=0
  rm -f "$WORK/$fixture.req$EXE"
  gate_run "$tool" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/$fixture.req$EXE" --pipeline typed --prelude --probe-phase \
    > "$WORK/$fixture.req.log" 2>&1 || rc=$?
  if [ -e "$WORK/$fixture.req$EXE" ]; then
    echo "decisive: $fixture is not refused: the tool writes its executable"
    return 1
  fi
  [ "$rc" -eq 1 ] || return 2
  grep -Eq "$pattern" "$WORK/$fixture.req.log" && return 0
  echo "decisive: $fixture is refused with: $(grep '^iyi-compile-native: ' "$WORK/$fixture.req.log" | head -1 | cut -c1-160)"
  return 1
}
require_body_mutation() {
  build_tool "$TOOL_SRC" "$WORK/req_tool" || return 2
  require_body_refusal "$WORK/req_tool$EXE" "$@"
}
REQ_IMPL_PATTERN="^iyi-compile-native: declarations: can't require inside type declarations$"
REQ_DEF_PATTERN="^iyi-compile-native: bodies: can't require inside def$"
req_baseline=1
for spec in "pipeline_require_again_impl|can't require inside type declarations|$REQ_IMPL_PATTERN" \
  "pipeline_require_in_def|can't require inside def|$REQ_DEF_PATTERN"; do
  fixture="${spec%%|*}"; rest="${spec#*|}"; hosted_sentence="${rest%%|*}"; pattern="${rest#*|}"
  hs=0
  gate_run "$IYI" build -o "$WORK_NATIVE/$fixture.req.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$fixture.req.hosted.log" 2>&1 || hs=$?
  if [ "$hs" -ne 1 ] || ! grep -qx "Error: $hosted_sentence" "$WORK/$fixture.req.hosted.log"; then
    echo "  FAIL: hosted does not refuse $fixture: $hosted_sentence"
    head -8 "$WORK/$fixture.req.hosted.log"
    status=1; req_baseline=0; continue
  fi
  rc=0; require_body_refusal "$WORK/tool$EXE" "$fixture" "$pattern" || rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "  $fixture refused by hosted ($hosted_sentence) and by name in the typed pipeline"
  else
    echo "  FAIL: the native tool does not refuse $fixture by name (rc $rc)"
    grep -v '^\[phase\]' "$WORK/$fixture.req.log" | head -4
    status=1; req_baseline=0
  fi
done
if [ "$req_baseline" -eq 1 ]; then
  prove_mutation "a require a macro writes in a type is read as one at the top level" "$REPO/src/compiler/semantic/inline_macros.iyi" \
    '  parser.type_nest = 1 if in_type' '  nil' \
    -- require_body_mutation pipeline_require_again_impl "$REQ_IMPL_PATTERN" || status=1
  prove_mutation "a require a macro writes in a def body is placed" "$REPO/src/compiler/semantic/inline_macros.iyi" \
    '  parser.def_nest = 1 if in_def' '  nil' \
    -- require_body_mutation pipeline_require_in_def "$REQ_DEF_PATTERN" || status=1
else
  echo "  INVALID: the require-in-a-body mutations have no passing baseline" >&2
  status=1
fi
# A local assigned in macro text (hosted parses an expansion apart from the code around it, knowing only the locals
# assigned above the site: semantic_visitor.cr expand_macro, macros.cr parse_macro_source, top_level_visitor.cr @vars):
# a name assigned only in an expansion is a call in code parsed outside it, which hosted refuses as an undefined
# method (call_error.cr raise_undefined_method). The port refuses each MACRO_LOCAL_REFUSED fixture in its bodies with
# hosted's sentence at hosted's line and column, and writes nothing; one refused inside a macro's expansion
# (pipeline_macro_local_proc_body: a proc literal's body local stays a variable for a later macro, which hosted reads
# before assignment) is compared by its sentence, since hosted reports the expansion's line there. Each
# MACRO_LOCAL_RUNS fixture (a local read in the expansion that assigns it or assigned before it, a def named like an
# expansion's local, macro expansions that read the caller's locals, a macro call that reads only the locals assigned
# above it, the locals the declarations pass reads in a file with no inline site, a file or module body that is one
# inline site, and a bare `super` in macro text in a def) builds and runs as hosted's does, on the host's own target.
MACRO_LOCAL_REFUSED="pipeline_macro_local_if pipeline_macro_local_else pipeline_macro_local_near_def pipeline_macro_local_suffix_if pipeline_macro_local_def pipeline_macro_local_method pipeline_macro_local_def_macro pipeline_macro_local_proc_body"
MACRO_LOCAL_RUNS="pipeline_macro_local_branch pipeline_macro_local_macro_reads pipeline_macro_local_order pipeline_macro_local_declared pipeline_macro_local_for_only pipeline_macro_local_module_for pipeline_macro_local_super"
# pipeline_macro_local_declared's `out` argument is a call of the C library's `time`, which no DLL of a Windows
# program's floor exports (compiler/native/link/pe_imports: ucrtbase has `_time64`), so the own linker refuses it by
# name there. The fixture and the mutations that read it (prove_declared) run where the host is not Windows.
MACRO_LOCAL_DECLARED=1
if [ "$HOST_ID" = windows-x86_64 ]; then
  MACRO_LOCAL_DECLARED=0
  MACRO_LOCAL_RUNS="${MACRO_LOCAL_RUNS/ pipeline_macro_local_declared/}"
  host_limited "selfhost_pipeline: pipeline_macro_local_declared and its mutations call the C library's time, which no floor DLL of a Windows program exports; they run on macOS arm64 and Linux x86_64"
fi
prove_declared() {
  [ "$MACRO_LOCAL_DECLARED" -eq 1 ] || return 0
  prove_mutation "$@"
}
# The line and column of a refusal: hosted's `In FILE:LINE:COLUMN`, the port's `bodies: refused at FILE:LINE:COLUMN`.
refusal_position() {
  awk -v key="$2" 'index($0, key) == 1 { s = $(key == "In " ? 2 : 4); n = split(s, p, ":"); print p[n - 1] ":" p[n]; exit }' "$1"
}
# macro_local_refusal TOOL FIXTURE: 0 when TOOL refuses FIXTURE in its bodies at hosted's position with hosted's
# sentence ($WORK/FIXTURE.ml.hosted) and writes nothing; 1 when it writes the executable or refuses otherwise; 2 when
# it fails some other way.
macro_local_refusal() {
  local tool="$1" fixture="$2" rc=0
  rm -f "$WORK/$fixture.ml$EXE"
  gate_run "$tool" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/$fixture.ml$EXE" --pipeline typed --prelude --probe-phase \
    > "$WORK/$fixture.ml.log" 2>&1 || rc=$?
  if [ -e "$WORK/$fixture.ml$EXE" ]; then
    echo "decisive: $fixture is not refused"
    return 1
  fi
  [ "$rc" -eq 1 ] || return 2
  { refusal_position "$WORK/$fixture.ml.log" "bodies: refused at "
    sed -n 's/^iyi-compile-native: bodies: /Error: /p' "$WORK/$fixture.ml.log" | head -1; } > "$WORK/$fixture.ml.native"
  [ "$(grep -c . "$WORK/$fixture.ml.native")" -eq 2 ] || return 2
  if [ "$(grep -c . "$WORK/$fixture.ml.hosted")" -eq 1 ]; then
    tail -n 1 "$WORK/$fixture.ml.native" | cmp -s - "$WORK/$fixture.ml.hosted" && return 0
  else
    cmp -s "$WORK/$fixture.ml.native" "$WORK/$fixture.ml.hosted" && return 0
  fi
  echo "decisive: $fixture is refused with: $(tr '\n' ' ' < "$WORK/$fixture.ml.native" | cut -c1-160)"
  return 1
}
# macro_local_run TOOL FIXTURE: 0 when TOOL builds FIXTURE for the host's own target and its run's status and stdout
# equal hosted's ($WORK/FIXTURE.mlh.*); 1 when TOOL refuses it or the run differs; 2 when it fails some other way.
macro_local_run() {
  local tool="$1" fixture="$2" rc=0 target=""
  [ "$CAN_RUN_OWN" -eq 1 ] && target="$OWN_TARGET"
  rm -f "$WORK/$fixture.mlr$EXE"
  gate_run "$tool" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/$fixture.mlr$EXE" --pipeline typed --prelude --probe-phase \
    ${target:+--target "$target"} > "$WORK/$fixture.mlr.log" 2>&1 || rc=$?
  if [ ! -e "$WORK/$fixture.mlr$EXE" ]; then
    if [ "$rc" -eq 1 ] && grep -q '^iyi-compile-native: ' "$WORK/$fixture.mlr.log"; then
      echo "decisive: $fixture is refused: $(sed -n 's/^iyi-compile-native: //p' "$WORK/$fixture.mlr.log" | head -1 | cut -c1-160)"
      return 1
    fi
    return 2
  fi
  [ "$CAN_RUN_OWN" -eq 1 ] || [ "$CAN_RUN_MACHO" -eq 1 ] || return 0
  run_fixture "$WORK/$fixture.mlr$EXE" "$fixture.mlr" || return 2
  pipeline_outputs_equal "$RUN_KIND $RUN_STATUS" "$(cat "$WORK/$fixture.mlh.status")" "$WORK/$fixture.mlr.out" "$WORK/$fixture.mlh.out" && return 0
  echo "decisive: $fixture runs $RUN_KIND $RUN_STATUS: $(tr '\n' ' ' < "$WORK/$fixture.mlr.out" | cut -c1-120)"
  return 1
}
macro_local_refused_mutation() {
  build_tool "$TOOL_SRC" "$WORK/ml_tool" || return 2
  macro_local_refusal "$WORK/ml_tool$EXE" "$1"
}
macro_local_run_mutation() {
  build_tool "$TOOL_SRC" "$WORK/ml_tool" || return 2
  macro_local_run "$WORK/ml_tool$EXE" "$1"
}
macro_local_baseline=1
for fixture in $MACRO_LOCAL_REFUSED; do
  hs=0
  gate_run "$IYI" build -o "$WORK_NATIVE/$fixture.ml.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$fixture.ml.hosted.log" 2>&1 || hs=$?
  { refusal_position "$WORK/$fixture.ml.hosted.log" "In "; grep '^Error: ' "$WORK/$fixture.ml.hosted.log" | head -1; } > "$WORK/$fixture.ml.hosted"
  if [ "$hs" -ne 1 ] || ! grep -q "^Error: \(undefined \(local variable or \)\{0,1\}method '[a-z]*' for \|read before assignment to local variable '[a-z]*'$\)" "$WORK/$fixture.ml.hosted"; then
    echo "  FAIL: hosted does not refuse $fixture as an undefined method"
    head -8 "$WORK/$fixture.ml.hosted.log"
    status=1; macro_local_baseline=0; continue
  fi
  rc=0; macro_local_refusal "$WORK/tool$EXE" "$fixture" || rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "  $fixture refused by hosted and native at $(tr '\n' ' ' < "$WORK/$fixture.ml.hosted" | cut -c1-140)"
  else
    echo "  FAIL: the native tool does not refuse $fixture at hosted's position with hosted's sentence (rc $rc)"
    grep -v '^\[phase\]' "$WORK/$fixture.ml.log" | head -4
    status=1; macro_local_baseline=0
  fi
done
for fixture in $MACRO_LOCAL_RUNS; do
  if ! gate_run "$IYI" build -o "$WORK_NATIVE/$fixture.mlh$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$fixture.mlh.log" 2>&1 ||
     ! run_fixture "$WORK/$fixture.mlh$EXE" "$fixture.mlh" || [ "$RUN_KIND $RUN_STATUS" != "exit 0" ]; then
    echo "  FAIL: hosted does not build and run $fixture"
    head -8 "$WORK/$fixture.mlh.log"
    status=1; macro_local_baseline=0; continue
  fi
  echo "$RUN_KIND $RUN_STATUS" > "$WORK/$fixture.mlh.status"
  rc=0; macro_local_run "$WORK/tool$EXE" "$fixture" || rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "  $fixture built by native${OWN_TARGET:+ for $OWN_TARGET}, run-equal with hosted where this host runs it"
  else
    echo "  FAIL: the native tool does not build $fixture to run as hosted's does (rc $rc)"
    grep -v '^\[phase\]' "$WORK/$fixture.mlr.log" | head -4
    status=1; macro_local_baseline=0
  fi
done
if [ "$macro_local_baseline" -eq 1 ]; then
  prove_mutation "a bare call names the local it is spelled like" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    saved_call_ntf = @needs_type_filters' \
    '    if !node.global && !node.has_parentheses && node.obj.nil? && node.args.empty? && node.named_args.nil? && node.block.nil? && node.block_arg.nil?
      if vt = @vars[node.name]?
        local_read = Var.new(node.name).at(node)
        set_type(local_read, vt)
        @expansions[node] = local_read
        set_type(node, vt)
        return false
      end
    end
    saved_call_ntf = @needs_type_filters' \
    -- macro_local_refused_mutation pipeline_macro_local_if || status=1
  prove_mutation "a local spelled like the call is not the near name hosted finds" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    bare = similar_def_name?(rec_type, name, !call_node.block.nil?) if bare && @vars.has_key?(name)' '    nil' \
    -- macro_local_refused_mutation pipeline_macro_local_if || status=1
  prove_mutation "a def near the call's name is not found before the local" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    bare = similar_def_name?(rec_type, name, !call_node.block.nil?) if bare && @vars.has_key?(name)' \
    '    bare = false if bare && @vars.has_key?(name)' \
    -- macro_local_refused_mutation pipeline_macro_local_near_def || status=1
  prove_mutation "a macro's expansion is parsed without the caller's locals" "$REPO/src/compiler/macros/engine.iyi" \
    '    parser = Parser.new(rep.output, file, nil, scopes)' '    parser = Parser.new(rep.output, file)' \
    -- macro_local_run_mutation pipeline_macro_local_macro_reads || status=1
  prove_mutation "a top-level macro's expansion is parsed without the top-level locals" "$TOP_LEVEL_SRC" \
    '    expanded_ast = engine.expand_or_failure(a_macro.as(Macro), node, @program.normalizer, lookup, scope.macro_scope_name, scope.macro_name_facts, @program.top_level_locals, in_derive: InlineMacroLedger.expanding_derive?, inside_type: @current_type.macro_scope_name != "<Program>")' \
    '    expanded_ast = engine.expand_or_failure(a_macro.as(Macro), node, @program.normalizer, lookup, scope.macro_scope_name, scope.macro_name_facts, in_derive: InlineMacroLedger.expanding_derive?, inside_type: @current_type.macro_scope_name != "<Program>")' \
    -- macro_local_run_mutation pipeline_macro_local_macro_reads || status=1
  prove_mutation "a top-level block's parameters are not locals of its body" "$TOP_LEVEL_SRC" \
    '      block.args.each { |arg| declare_local(arg) }' '      nil' \
    -- macro_local_run_mutation pipeline_macro_local_macro_reads || status=1
  prove_mutation "a def body's macro text is parsed outside the def" "$REPO/src/compiler/semantic/inline_macros.iyi" \
    '  parser.def_nest = 1 if in_def' '  nil' \
    -- macro_local_run_mutation pipeline_macro_local_macro_reads || status=1
  prove_mutation "a macro call in a statement reads the locals the statement assigns after it" "$REPO/src/compiler/semantic/inline_macros.iyi" \
    '      collect_local_names(n, locals) if declarations.nil?' '      collect_local_names(n, locals)' \
    -- macro_local_run_mutation pipeline_macro_local_order || status=1
  prove_declared "a top-level assignment declares no local" "$TOP_LEVEL_SRC" \
    '    declare_local(node.target)
    accept_nested(node.value) unless node.target.is_a?(Path)' '    accept_nested(node.value) unless node.target.is_a?(Path)' \
    -- macro_local_run_mutation pipeline_macro_local_declared || status=1
  prove_declared "a top-level typed declaration declares no local" "$TOP_LEVEL_SRC" \
    '    declare_local(node.var)
    value = node.value' '    value = node.value' \
    -- macro_local_run_mutation pipeline_macro_local_declared || status=1
  prove_declared "a top-level multiple assignment declares no local" "$TOP_LEVEL_SRC" \
    '    node.targets.each { |target| declare_local(target) }' '    nil' \
    -- macro_local_run_mutation pipeline_macro_local_declared || status=1
  prove_declared "a top-level uninitialized variable declares no local" "$TOP_LEVEL_SRC" \
    '  def visit(node : UninitializedVar) : Bool
    declare_local(node.var)' '  def visit(node : UninitializedVar) : Bool
    nil' \
    -- macro_local_run_mutation pipeline_macro_local_declared || status=1
  prove_declared "a top-level out argument declares no local" "$TOP_LEVEL_SRC" \
    '    declare_local(node.exp)' '    nil' \
    -- macro_local_run_mutation pipeline_macro_local_declared || status=1
  prove_declared "a top-level block's locals outlive its body" "$TOP_LEVEL_SRC" \
    '      while locals.size > before
        locals.pop
      end' '      nil' \
    -- macro_local_run_mutation pipeline_macro_local_declared || status=1
  prove_declared "a top-level proc literal's parameters are not locals of its body" "$TOP_LEVEL_SRC" \
    '    added.each { |name| locals << name }' '    nil' \
    -- macro_local_run_mutation pipeline_macro_local_declared || status=1
  prove_declared "a top-level proc literal's parameters outlive its body" "$TOP_LEVEL_SRC" \
    '    added.each { |name| locals.delete(name) }' '    nil' \
    -- macro_local_run_mutation pipeline_macro_local_declared || status=1
  prove_declared "a macro call's expansion in a def is parsed outside the def" "$REPO/src/compiler/macros/engine.iyi" \
    '    parser.def_nest = 1 if in_def' '    nil' \
    -- macro_local_run_mutation pipeline_macro_local_declared || status=1
  prove_mutation "a variable no local holds is left to a later phase" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    refuse(node, "read before assignment to local variable '"'"'#{node.name}'"'"'")' '    untyped(node, "a variable no local holds")' \
    -- macro_local_refused_mutation pipeline_macro_local_proc_body || status=1
  prove_mutation "a file that is one inline site runs none of its code" "$REPO/src/compiler/compiler.iyi" \
    '      if ast.is_a?(MacroIf) || ast.is_a?(MacroFor) || ast.is_a?(MacroExpression)' '      if false' \
    -- macro_local_run_mutation pipeline_macro_local_for_only || status=1
  prove_mutation "a macro call's expansion in a def is normalized outside the def" "$REPO/src/compiler/macros/engine.iyi" \
    '    normalizing.current_def = in_def' '    nil' \
    -- macro_local_run_mutation pipeline_macro_local_super || status=1
  prove_mutation "a def body's macro text is normalized outside the def" "$REPO/src/compiler/semantic/inline_macros.iyi" \
    '  normalizing.current_def = in_def' '  nil' \
    -- macro_local_run_mutation pipeline_macro_local_super || status=1
else
  echo "  INVALID: the macro-local mutations have no passing baseline" >&2
  status=1
fi
if [ "$r3_baseline" -eq 1 ]; then
  prove_mutation "a method another file wrote is replaced without a word" "$TOP_LEVEL_SRC" \
    '"method", "#{TopLevelVisitor.hosted_type_name(target_type)}##{node.name}", node.location, replaced.location)' \
    '"method", "#{TopLevelVisitor.hosted_type_name(target_type)}##{node.name}", node.location, nil)' \
    -- r3_mutation pipeline_r3_method || status=1
  prove_mutation "a macro another file wrote is replaced without a word" "$TOP_LEVEL_SRC" \
    '"macro", "#{@current_type.to_s}.#{node.name}", node.location, replaced.location)' \
    '"macro", "#{@current_type.to_s}.#{node.name}", node.location, nil)' \
    -- r3_mutation pipeline_r3_macro || status=1
  prove_mutation "a prelude method is named as its file's, not the prelude's" "$TOP_LEVEL_SRC" \
    '    if file.starts_with?(prelude)' '    if false' \
    -- r3_mutation pipeline_r3_prelude || status=1
  prove_mutation "an imported module's method is named by its file, not its module path" "$TOP_LEVEL_SRC" \
    '      writer = @program.module_paths[file]? || TopLevelVisitor.relative_source(file)' \
    '      writer = TopLevelVisitor.relative_source(file)' \
    -- r3_mutation pipeline_r3_module || status=1
  prove_mutation "a module's class method is named by the port's metaclass name, not hosted's" "$TOP_LEVEL_SRC" \
    '    composed_name("", @instance_type.to_s, module_metaclass? ? ":Module" : ".class")' \
    '    composed_name("", @instance_type.to_s, ".class")' \
    -- r3_mutation pipeline_r3_module_method || status=1
  prove_mutation "a file may not replace its own definition" "$TOP_LEVEL_SRC" \
    '      return nil if file == here' '      nil' \
    -- r3_mutation own || status=1
  # Not mutated: hosted's exemption of a prelude file's own replacement. Today's prelude replaces none of its own
  # definitions, so refusing one changes no program (a gate run found that mutation uncaught).
else
  echo "  INVALID: the R-3 mutations have no passing baseline" >&2
  status=1
fi

echo "== 4l. A program's own \`fun main\`, and a fun written again under its name or its real name"
# Hosted TypeDeclarationVisitor#add_external (type_declaration_visitor.cr:183-192): a fun takes the place of the one
# declared before it under its real name, in a lib or at the top level. The earlier one is dead and emits no body
# (codegen.cr:870), and a later one with another signature is refused. So a program's own `fun main` replaces the
# prelude's, and the C entry is the program's: the prelude's runtime never starts and the top-level code never runs.
# Hosted Program#add_def (types.cr:1138) also puts the later fun where a call finds it. Each run fixture is built with
# the prelude for this host's own target and run with two arguments; it must exit with hosted's status and print
# nothing, as hosted's build does. Each refusal fixture is refused by both compilers, run from the checkout with its
# path from there: hosted's first `Error:` line is the first line of the port's `declarations` refusal (the line names
# the fun the later one would replace, and where it is, by the expanded path; hosted's body text follows it).
# pipeline_user_main_argv differs from the prelude's `main` only in argv's pointer depth, which the port can compare
# only once the types are resolved through the type system: before that, each is a bare `Pointer`.
USER_MAIN_RUNS="pipeline_user_main:46 pipeline_user_main_spelt:23 pipeline_fun_replaced:12"
USER_MAIN_REFUSALS="pipeline_user_main_signature pipeline_user_main_argv pipeline_fun_real_name"
# user_main_run TOOL FIXTURE STATUS: 0 when TOOL builds FIXTURE with the prelude for this host and it exits STATUS,
# printing nothing; 1 when the tool refuses it by name or the program exits with another status or prints; 2 when
# either fails another way.
user_main_run() {
  local tool="$1" fixture="$2" want="$3" rc=0
  rm -f "$WORK/$fixture.um$EXE"
  gate_run "$tool" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/$fixture.um$EXE" ${DECL_TARGET[@]+"${DECL_TARGET[@]}"} \
    --pipeline typed --prelude --probe-phase > "$WORK/$fixture.um.log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ "$rc" -eq 1 ] && [ ! -e "$WORK/$fixture.um$EXE" ] && grep -q '^iyi-compile-native: ' "$WORK/$fixture.um.log"; then
      echo "decisive: $fixture refused: $(grep '^iyi-compile-native: ' "$WORK/$fixture.um.log" | head -1 | cut -c1-160)"
      return 1
    fi
    return 2
  fi
  run_fixture "$WORK/$fixture.um$EXE" "$fixture.um" one two || return 2
  [ "$RUN_KIND" = exit ] || return 2
  if [ "$RUN_STATUS" != "$want" ] || [ -s "$WORK/$fixture.um.out" ]; then
    echo "decisive: $fixture exits $RUN_STATUS and prints $(wc -c < "$WORK/$fixture.um.out" | tr -d ' ') bytes, hosted's build exits $want and prints none"
    return 1
  fi
  return 0
}
# user_main_refusal TOOL FIXTURE: 0 when TOOL refuses FIXTURE in its declarations with hosted's first line
# ($WORK/FIXTURE.um.hosted) and writes nothing; 1 when it writes the executable or says another line; 2 otherwise.
user_main_refusal() {
  local tool="$1" fixture="$2" rc=0
  rm -f "$WORK/$fixture.um$EXE"
  (cd "$REPO" && gate_run "$tool" "bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/$fixture.um$EXE" --pipeline typed --prelude --probe-phase) \
    > "$WORK/$fixture.um.log" 2>&1 || rc=$?
  if [ -e "$WORK/$fixture.um$EXE" ]; then
    echo "decisive: $fixture is not refused"
    return 1
  fi
  [ "$rc" -eq 1 ] || return 2
  sed -n 's/^iyi-compile-native: declarations: /Error: /p' "$WORK/$fixture.um.log" > "$WORK/$fixture.um.native"
  [ -s "$WORK/$fixture.um.native" ] || return 2
  cmp -s "$WORK/$fixture.um.native" "$WORK/$fixture.um.hosted" && return 0
  echo "decisive: $fixture is refused with: $(cut -c1-160 "$WORK/$fixture.um.native")"
  return 1
}
# user_main_mutation run FIXTURE STATUS | refusal FIXTURE: the check with the tool rebuilt from the patched source.
user_main_mutation() {
  build_tool "$TOOL_SRC" "$WORK/um_tool" || return 2
  if [ "$1" = run ]; then user_main_run "$WORK/um_tool$EXE" "$2" "$3"; else user_main_refusal "$WORK/um_tool$EXE" "$2"; fi
}
um_runs=0
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  um_runs=1
  for pair in $USER_MAIN_RUNS; do
    fixture="${pair%%:*}"
    want="${pair##*:}"
    if ! gate_run "$IYI" build -o "$WORK_NATIVE/$fixture.um.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$fixture.um.hosted.log" 2>&1 ||
       ! run_fixture "$WORK/$fixture.um.hosted$EXE" "$fixture.um.hosted" one two || [ "$RUN_KIND" != exit ] || [ "$RUN_STATUS" != "$want" ] ||
       [ -s "$WORK/$fixture.um.hosted.out" ]; then
      echo "  FAIL: the hosted build of $fixture does not exit $want printing nothing ($RUN_KIND $RUN_STATUS)"
      cat "$WORK/$fixture.um.hosted.log"
      status=1; um_runs=0; continue
    fi
    rc=0; user_main_run "$WORK/tool$EXE" "$fixture" "$want" || rc=$?
    if [ "$rc" -eq 0 ]; then
      echo "  $fixture exits $want and prints nothing, as hosted"
    else
      echo "  FAIL: $fixture does not exit $want printing nothing as hosted does (rc $rc)"
      cat "$WORK/$fixture.um.log"
      status=1; um_runs=0
    fi
  done
else
  host_limited "selfhost_pipeline: the programs with their own fun main run on macOS arm64 and Linux x86_64 only"
fi
um_refusals=1
for fixture in $USER_MAIN_REFUSALS; do
  hs=0
  (cd "$REPO" && gate_run "$IYI" build -o "$WORK_NATIVE/$fixture.um.hosted$EXE" "bench/fixtures/$fixture.iyi") > "$WORK/$fixture.um.hosted.log" 2>&1 || hs=$?
  grep '^Error: ' "$WORK/$fixture.um.hosted.log" | head -1 > "$WORK/$fixture.um.hosted"
  if [ "$hs" -ne 1 ] || ! grep -q '^Error: fun redefinition with different signature (was `' "$WORK/$fixture.um.hosted"; then
    echo "  FAIL: hosted does not refuse $fixture as a fun redefined with another signature"
    head -8 "$WORK/$fixture.um.hosted.log"
    status=1; um_refusals=0; continue
  fi
  rc=0; user_main_refusal "$WORK/tool$EXE" "$fixture" || rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "  $fixture refused by hosted and native: $(cut -c8-110 "$WORK/$fixture.um.hosted")..."
  else
    echo "  FAIL: the native tool does not refuse $fixture with hosted's first line (rc $rc)"
    cat "$WORK/$fixture.um.hosted"
    grep -v '^\[phase\]' "$WORK/$fixture.um.log" | head -4
    status=1; um_refusals=0
  fi
done
if [ "$um_runs" -eq 1 ]; then
  prove_mutation "a fun another of its real name replaced still emits its body" "$LOWER_SRC" \
    '  return if rec.dead' '  return if false' \
    -- user_main_mutation run pipeline_user_main 46 || status=1
  prove_mutation "a fun is not dead when a later one of its real name replaces it" "$TOP_LEVEL_SRC" \
    '      existing.dead = true' '      nil' \
    -- user_main_mutation run pipeline_user_main 46 || status=1
  prove_mutation "a fun written again does not take the first one's place for a call" "$TOP_LEVEL_SRC" \
    '        if old.name == record.name && old.args.size == record.args.size && old.varargs == record.varargs' '        if false' \
    -- user_main_mutation run pipeline_fun_replaced 12 || status=1
elif [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  echo "  INVALID: the fun main mutations have no passing baseline" >&2
  status=1
fi
if [ "$um_refusals" -eq 1 ]; then
  prove_mutation "a fun with another signature takes the place of one of its real name" "$TOP_LEVEL_SRC" \
    '      next if existing.compatible_with?(record, self)' '      next if true' \
    -- user_main_mutation refusal pipeline_user_main_signature || status=1
  prove_mutation "a fun's argument types are not part of its signature" "$TOP_LEVEL_SRC" \
    '      return false unless same_fun_type?(@arg_types[i], other.arg_types[i], program)' '      nil' \
    -- user_main_mutation refusal pipeline_user_main_argv || status=1
  prove_mutation "a fun's return type is not part of its signature" "$TOP_LEVEL_SRC" \
    '    same_fun_type?(fun_return(program), other.fun_return(program), program)' '    true' \
    -- user_main_mutation refusal pipeline_fun_real_name || status=1
  prove_mutation "a fun is written with its real name where that is its name" "$REPO/src/compiler/syntax/ast.iyi" \
    '      sb << " = " << quote_for_named_argument(rn) unless rn == @name' '      sb << " = " << quote_for_named_argument(rn)' \
    -- user_main_mutation refusal pipeline_user_main_signature || status=1
  prove_mutation "the refusal names the earlier fun's file as written, not expanded" "$TOP_LEVEL_SRC" \
    '        where = "#{TopLevelVisitor.host_spelling(TopLevelVisitor.expanded_source(loc.filename))}:' '        where = "#{loc.filename}:' \
    -- user_main_mutation refusal pipeline_fun_real_name || status=1
else
  echo "  INVALID: the fun redefinition mutations have no passing baseline" >&2
  status=1
fi

echo "== 4m. A macro site or call the declarations pass cannot expand is refused by name"
# Each row: fixture|what hosted's refusal says (empty: hosted builds it)|what the tool's refusal says. A top-level
# `{% raise %}` is refused with hosted's message (compiler.iyi, before the top-level code is extracted). A skip_file the
# loader could not decide with files loaded below it (inline_macros.iyi splice_inline_sites) is refused by name where
# hosted ends the body there. A skip_file in a macro call written as a statement ends its body as hosted does (4m-b).
macro_refusal_rows() {
  printf '%s\n' \
    "pipeline_macro_raise_site|boom|can't expand the top-level " \
    "lower_macro_site_skip_const||the loader could not expand it (undefined constant K) and loaded the files"
}
# The tool's refusal of each row; the raise row's output must also carry hosted's message. 1 when a fixture is built
# or refused with other words.
macro_refusal_check() {
  local tool="$1" fixture hosted words rc=0
  while IFS='|' read -r fixture hosted words; do
    rm -f "$WORK/$fixture.mr$EXE"
    run_fixture "$tool" "$fixture.mr" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" \
      -o "$WORK_NATIVE/$fixture.mr$EXE" --pipeline typed || return 2
    cat "$WORK/$fixture.mr.out" "$WORK/$fixture.mr.err" > "$WORK/$fixture.mr.log"
    if [ -e "$WORK/$fixture.mr$EXE" ] || [ "$RUN_KIND" != exit ] || [ "$RUN_STATUS" -eq 0 ] ||
       ! grep -Fq -- "$words" "$WORK/$fixture.mr.log" ||
       { [ -n "$hosted" ] && ! grep -Fq -- "$hosted" "$WORK/$fixture.mr.log"; }; then
      echo "  $fixture: not refused with: $words $hosted" >&2
      head -5 "$WORK/$fixture.mr.log" >&2
      rc=1
    fi
  done < <(macro_refusal_rows)
  return $rc
}
macro_hosted_ok=1
while IFS='|' read -r fixture hosted words; do
  [ -n "$hosted" ] || continue
  gate_run "$IYI" build --prelude=empty -o "$WORK_NATIVE/$fixture.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$fixture.hosted" 2>&1; hs=$?
  if [ "$hs" -eq 0 ] || [ "$hs" -ge 126 ] || ! grep -Fq -- "$hosted" "$WORK/$fixture.hosted"; then
    echo "  FAIL: hosted did not refuse $fixture with: $hosted"
    head -8 "$WORK/$fixture.hosted"
    macro_hosted_ok=0; status=1
  fi
done < <(macro_refusal_rows)
if [ "$macro_hosted_ok" -eq 1 ] && macro_refusal_check "$WORK/tool$EXE"; then
  echo "  each site and call is refused by name"
  macro_raise_mutant() {
    build_tool "$TOOL_SRC" "$WORK/macro_raise_tool" || return 2
    macro_refusal_check "$WORK/macro_raise_tool$EXE"
  }
  prove_mutation "a top-level site the declarations pass could not expand is dropped" "$COMPILER_SRC" \
    'if reason = site.reason' 'if reason = nil' -- macro_raise_mutant || status=1
else
  echo "  FAIL: the macro refusals have no passing baseline"
  status=1
fi

echo
echo "== 4l. Classes under a generic instance read its type parameters through it"
# A class written under a generic instance (`class Fixed < Cell(Int32)`, `class Ren(U) < Cell(U)`) has the instance
# among its parents, and a def of the generic reached through it reads `T` there (hosted path_lookup.cr 159-162,
# method_lookup.cr 93): the `new` the class is given, the parent's defs, `super`, a virtual call over the instance's
# subclasses. Each fixture runs as hosted's build does, with the hosted exit status written in the fixture.
GENERIC_PARENT_RUNS="lower_generic_parent_fixed:33 lower_generic_parent_renamed:18 lower_generic_parent_inherited:28 lower_generic_parent_super:7 lower_generic_parent_virtual:28 lower_generic_parent_wrap:21 lower_generic_parent_grand:75 gparent_virtual_cast:19 lower_generic_parent_dispatch:35 gparent_new_walk:10"
# Refused as hosted refuses them: a name the defining generic class does not bind (`U` of its subclass B(U)) is
# undefined in its def, in sizeof and in a proc parameter.
GENERIC_PARENT_REFUSALS="gparent_undefined gparent_undefined_proc"
# generic_parent_run TOOL FIXTURE STATUS: 0 when TOOL builds FIXTURE for this host and it exits STATUS; 1 when the
# tool refuses it (a refusal or an error that names what it could not type, and no executable) or the program exits
# with another status; 2 when either fails another way.
generic_parent_run() {
  local tool="$1" fixture="$2" want="$3" rc=0 said
  rm -f "$WORK/$fixture.gp$EXE"
  gate_run "$tool" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/$fixture.gp$EXE" ${DECL_TARGET[@]+"${DECL_TARGET[@]}"} \
    --pipeline typed --probe-phase > "$WORK/$fixture.gp.log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then
    said=$(grep -m1 -E '^(iyi-compile-native|Error): ' "$WORK/$fixture.gp.log")
    if [ "$rc" -eq 1 ] && [ ! -e "$WORK/$fixture.gp$EXE" ] && [ -n "$said" ]; then
      echo "decisive: $fixture refused: $(echo "$said" | cut -c1-160)"
      return 1
    fi
    return 2
  fi
  run_fixture "$WORK/$fixture.gp$EXE" "$fixture.gp" || return 2
  [ "$RUN_KIND" = exit ] || return 2
  [ "$RUN_STATUS" = "$want" ] && return 0
  echo "decisive: $fixture exits $RUN_STATUS, hosted's status is $want"
  return 1
}
# generic_parent_mutation FIXTURE STATUS: generic_parent_run with the tool rebuilt from the patched source.
generic_parent_mutation() {
  build_tool "$TOOL_SRC" "$WORK/gp_tool" || return 2
  generic_parent_run "$WORK/gp_tool$EXE" "$1" "$2"
}
# generic_parent_refused TOOL FIXTURE: 0 when TOOL refuses FIXTURE with the message hosted's build gives; 1 when it
# builds it or words the refusal otherwise; 2 when hosted builds it.
generic_parent_refused() {
  local tool="$1" fixture="$2" expected actual
  expected=$(gate_run "$IYI" build --prelude empty -o "$WORK_NATIVE/$fixture.gpr.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" 2>&1 | grep -m1 '^Error: ' | sed 's/^Error: //')
  [ -n "$expected" ] || { echo "INVALID: the hosted build accepts $fixture"; return 2; }
  rm -f "$WORK/$fixture.gpr$EXE"
  gate_run "$tool" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/$fixture.gpr$EXE" ${DECL_TARGET[@]+"${DECL_TARGET[@]}"} \
    --pipeline typed --probe-phase > "$WORK/$fixture.gpr.log" 2>&1
  actual=$(grep -m1 -E '^(iyi-compile-native|Error): ' "$WORK/$fixture.gpr.log" | sed -E 's/^Error: //; s/^iyi-compile-native: [a-z_]+: //')
  if [ -e "$WORK/$fixture.gpr$EXE" ] || [ "$actual" != "$expected" ]; then
    echo "decisive: $fixture: expected '$expected', the tool gave '${actual:-no refusal}'"
    return 1
  fi
  return 0
}
generic_parent_refused_mutation() {
  build_tool "$TOOL_SRC" "$WORK/gp_tool" || return 2
  generic_parent_refused "$WORK/gp_tool$EXE" "$1"
}
generic_parent_baseline=0
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  generic_parent_baseline=1
  for pair in $GENERIC_PARENT_RUNS; do
    fixture="${pair%%:*}"
    want="${pair##*:}"
    if ! gate_run "$IYI" build --prelude empty -o "$WORK_NATIVE/$fixture.gp.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$fixture.gp.hosted.log" 2>&1 ||
       ! run_fixture "$WORK/$fixture.gp.hosted$EXE" "$fixture.gp.hosted" || [ "$RUN_KIND" != exit ] || [ "$RUN_STATUS" != "$want" ]; then
      echo "  FAIL: the hosted build of $fixture does not exit $want ($RUN_KIND $RUN_STATUS)"
      cat "$WORK/$fixture.gp.hosted.log"
      status=1; generic_parent_baseline=0; continue
    fi
    rc=0; generic_parent_run "$WORK/tool$EXE" "$fixture" "$want" || rc=$?
    if [ "$rc" -eq 0 ]; then
      echo "  $fixture exits $want, as hosted"
    else
      echo "  FAIL: $fixture does not exit $want as hosted does (rc $rc)"
      cat "$WORK/$fixture.gp.log"
      status=1; generic_parent_baseline=0
    fi
  done
  for fixture in $GENERIC_PARENT_REFUSALS; do
    rc=0; generic_parent_refused "$WORK/tool$EXE" "$fixture" || rc=$?
    if [ "$rc" -eq 0 ]; then
      echo "  $fixture is refused as hosted refuses it"
    else
      echo "  FAIL: $fixture is not refused as hosted refuses it (rc $rc)"
      status=1; generic_parent_baseline=0
    fi
  done
else
  host_limited "selfhost_pipeline: the generic-parent programs run on macOS arm64 and Linux x86_64 only"
fi
SEMANTIC_MAIN_SRC="$REPO/src/compiler/semantic/main_visitor.iyi"
RESTRICTIONS_SRC="$REPO/src/compiler/semantic/restrictions.iyi"
if [ "$generic_parent_baseline" -eq 1 ]; then
  # The non-generic class keeps the bare generic as its superclass: K's own `h : T` is refused as `T`.
  prove_mutation "a non-generic class under a generic instance keeps the bare generic as its superclass" "$TOP_LEVEL_SRC" \
    '      if node.superclass.is_a?(Generic) && @program.merge_hook.nil?' \
    '      if type.is_a?(GenericClassType) && node.superclass.is_a?(Generic) && @program.merge_hook.nil?' \
    -- generic_parent_mutation lower_generic_parent_inherited 28 || status=1
  # Cell's initialize, called from the `new` Fixed was given, reads `T` in Cell and refuses Int32.
  prove_mutation "a parent generic's def reads its type parameters unbound" "$RESTRICTIONS_SRC" \
    '    ArgRestriction.ancestor_instance(receiver, declared, Set(UInt64).new)' '    nil' \
    -- generic_parent_mutation lower_generic_parent_fixed 33 || status=1
  # SizeA(T)'s defs on a SizeC read `T` lexically in SizeA, unbound.
  prove_mutation "a parent generic's body reads its type parameters by name in the receiver" "$SEMANTIC_MAIN_SRC" \
    '        return ArgRestriction.defining_instance(defining, owner)' '        return nil' \
    -- generic_parent_mutation lower_generic_parent_grand 75 || status=1
  prove_mutation "super does not read a generic instance ancestor's defs" "$SEMANTIC_MAIN_SRC" \
    '      return generic.as(ModuleType) if generic.is_a?(ModuleType)' '      return nil' \
    -- generic_parent_mutation lower_generic_parent_super 7 || status=1
  # Under a virtual receiver the instance binds nothing and its generic is not the body's scope: each is refused
  # (`T`, `Inner`). A restriction or declared local over the virtual receiver binds through its instance
  # (restrictions.iyi lookup_bound; lower_generic_parent_dispatch below).
  prove_mutation "a virtual receiver's generic instance does not bind the body's type parameters" "$SEMANTIC_MAIN_SRC" \
    'TypeQueries.instance_type(owner).devirtualize.as?(GenericInstanceType)' 'TypeQueries.instance_type(owner).as?(GenericInstanceType)' \
    -- generic_parent_mutation lower_generic_parent_virtual 28 || status=1
  prove_mutation "a virtual receiver's body keeps the caller's scope" "$SEMANTIC_MAIN_SRC" \
    'owner : Type = TypeQueries.instance_type(rec_type).devirtualize' 'owner : Type = TypeQueries.instance_type(rec_type)' \
    -- generic_parent_mutation lower_generic_parent_virtual 28 || status=1
  # SizeA(T)'s defs on a SizeC (< SizeB(Int16) < SizeA(Int64)) read `T` as SizeB's Int16, the nearest ancestor
  # answering `T`: sizes 2, `is_a?` and `when` take the other branch.
  prove_mutation "a generic grandparent's def reads its type parameter from the nearest ancestor answering it" "$SEMANTIC_MAIN_SRC" \
    '    inherited_instance = inherited_body_instance(@scope)' '    inherited_instance = inherited_body_instance(nil)' \
    -- generic_parent_mutation lower_generic_parent_grand 75 || status=1
  # SizeP(T)#g typed for a SizeK reads SizeK's Inner and LIMIT (22) instead of SizeP's (11).
  prove_mutation "an inherited generic def resolves nested types and constants in the receiver" "$SEMANTIC_MAIN_SRC" \
    '    if inherited = ArgRestriction.defining_instance(owner, rec_type)' '    if inherited = ArgRestriction.defining_instance(owner, nil)' \
    -- generic_parent_mutation lower_generic_parent_grand 75 || status=1
  # `calc(x : T)` over DispGen(Int32)+ reads `T` unbound and refuses the Int32 argument.
  prove_mutation "a virtual generic receiver does not bind a restriction's type parameters" "$RESTRICTIONS_SRC" \
    '      binding = binding.as(VirtualType).base_type' '      binding = owner' \
    -- generic_parent_mutation lower_generic_parent_dispatch 35 || status=1
  # DispShape(Int32) is not abstract: its abstract `area` alone covers nothing and the call is refused.
  prove_mutation "a generic class instance is not abstract when its generic is" "$REPO/src/compiler/types/types.iyi" \
    '    @generic_type.abstract?' '    false' \
    -- generic_parent_mutation lower_generic_parent_dispatch 35 || status=1
  # NwExt's metaclass walks NwExtend first and stops at its `new(a, b)`; NwKid's never reaches NwMake's `self.new`.
  prove_mutation "a new is looked up in the metaclass's own parents" "$REPO/src/compiler/semantic/method_lookup.iyi" \
    '    return parents_of(type) if name != "new"' '    return parents_of(type)' \
    -- generic_parent_mutation gparent_new_walk 10 || status=1
elif [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  echo "  INVALID: the generic-parent mutations have no passing baseline" >&2
  status=1
fi

echo
echo "== 4m. Generic class instances merge as hosted"
# Two values of classes under one generic instance merge into the instance's virtual type (hosted type_merge.cr
# least_common_ancestor): a generic class instance is as deep as its generic class (hosted GenericClassInstanceType
# delegates depth to it), so `GKid(Int32)` (`GKid(T) < Gen(T)`) and `Box(Int32)` (`Box(T) < Base`) walk up to
# `Gen(Int32)` and `Base`, and `Plain < Gen(Int32)` walks up to the instance. Before the port read depth this way and
# held Plain's superclass as the instance (generic-parent), the three of lower_generic_merge_three merged into a union
# holding the bare generic Gen, and its executable died with an illegal instruction. The depth rule itself is proved
# by the lower_core gate (lower_generic_merge_box): at run time a union of the two dispatches to the same defs as the
# virtual type, so no run here tells them apart (a depth-0 mutant ran lower_generic_merge_three as hosted).
# Under `abstract struct PS` the merge is the virtual struct PS+, laid out as the union of its concrete types
# (lower_generic_merge_struct, _struct_pair); `BoxKid | Box(Int8)` dispatches BoxKid's def before Box(Int32)'s
# (_box_pair); two generic instance metaclasses merge into the virtual metaclass (_metaclass).
GENERIC_MERGE_RUNS="lower_generic_merge_kid:21 lower_generic_merge_plain:31 lower_generic_merge_box:41 lower_generic_merge_three:21 lower_generic_merge_struct:111 lower_generic_merge_struct_pair:149 lower_generic_merge_box_pair:122 lower_generic_merge_metaclass:21"
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for pair in $GENERIC_MERGE_RUNS; do
    fixture="${pair%%:*}"
    want="${pair##*:}"
    if ! gate_run "$IYI" build --prelude empty -o "$WORK_NATIVE/$fixture.gp.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$fixture.gp.hosted.log" 2>&1 ||
       ! run_fixture "$WORK/$fixture.gp.hosted$EXE" "$fixture.gp.hosted" || [ "$RUN_KIND" != exit ] || [ "$RUN_STATUS" != "$want" ]; then
      echo "  FAIL: the hosted build of $fixture does not exit $want ($RUN_KIND $RUN_STATUS)"
      cat "$WORK/$fixture.gp.hosted.log"
      status=1; continue
    fi
    rc=0; generic_parent_run "$WORK/tool$EXE" "$fixture" "$want" || rc=$?
    if [ "$rc" -eq 0 ]; then
      echo "  $fixture exits $want, as hosted"
    else
      echo "  FAIL: $fixture does not exit $want as hosted does (rc $rc)"
      cat "$WORK/$fixture.gp.log"
      status=1
    fi
  done
else
  host_limited "selfhost_pipeline: the generic-merge programs run on macOS arm64 and Linux x86_64 only"
fi

# instance_sizeof of a class an unfolded `typeof` names (hosted folds it only when the operand is no `typeof`, and codegen
# measures `llvm_struct_type(type.sizeof_type)` itself otherwise: the number the fold gives): the program builds and runs as
# hosted's. Any other unfolded operand (a struct, a metaclass, a module, a union) is an error of hosted's own.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" lower_instance_sizeof; then
    echo "  lower_instance_sizeof runs as hosted's: $(tr '\n' ' ' < "$WORK/lower_instance_sizeof.runcheck.typed.out" | cut -c1-100)"
  else
    echo "  FAIL: lower_instance_sizeof does not run as hosted's"
    status=1
  fi
  prove_mutation "an instance_sizeof of a typeof of a class is measured as the fold measures it" \
    "$REPO/src/compiler/lower/lower.iyi" \
    '  unless folded_instance_layout_of?(low, exp) || (exp.is_a?(TypeOf) && type.devirtualize.class? && !TypeQueries.metaclass?(type) && !type.struct?)' \
    '  unless folded_instance_layout_of?(low, exp)' -- \
    closure_run_refusal_check lower_instance_sizeof || status=1
else
  host_limited "selfhost_pipeline: the run check of lower_instance_sizeof needs a host that runs the programs it builds"
fi

# A module whose body is one inline macro site (`{% if %}`, `{% for %}`) is split into what is declared and what runs with the site
# kept as written, which the main pass expands: it builds and runs as hosted's. A mutant that walks the unexpanded branch fails
# to build (the main pass types the macro text), which is a divergence too.
module_site_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/closure_run_tool" || return 2
  local rc=0
  closure_run_check "$WORK/closure_run_tool$EXE" "$1" 2> "$WORK/$1.runcheck.mutant.err" || rc=$?
  if [ "$rc" -eq 2 ] && grep -q '^  INVALID: the typed pipeline did not build' "$WORK/$1.runcheck.mutant.err"; then
    echo "  $1: the mutant's typed pipeline fails on it: $(grep -m1 -E '^(iyi-compile-native|iyi: panic): ' "$WORK/$1.runcheck.log" | cut -c1-160)"
    return 1
  fi
  cat "$WORK/$1.runcheck.mutant.err" >&2
  return "$rc"
}
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_module_single_macro_body; then
    echo "  pipeline_module_single_macro_body runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_module_single_macro_body.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_module_single_macro_body does not run as hosted's"
    status=1
  fi
  prove_mutation "a module body that is one macro site is walked as unexpanded macro text" \
    "$REPO/src/compiler/compiler.iyi" \
    $'      if child.is_a?(MacroIf)\n        declarations.concat(annotations)' $'      if false && child.is_a?(MacroIf)\n        declarations.concat(annotations)' -- \
    module_site_mutation_check pipeline_module_single_macro_body || status=1
else
  host_limited "selfhost_pipeline: the run check of pipeline_module_single_macro_body needs a host that runs the programs it builds"
fi

echo
echo "== 5. Mutation proofs: the gate must catch each patch"
# The check rebuilds the tool from the patched source and requires: one fixture that links and runs equal, a
# fixture that must exit nonzero and write nothing (the refusal), and the typed build of a program with its
# top-level code. It returns 0 only on the unmutated behaviour.
pipeline_check() {
  build_tool "$TOOL_SRC" "$WORK/mut_tool" || return 2
  local sa=0 sb=0 run_status=0 refusal expected
  rm -f "$WORK/mut_a$EXE" "$WORK/mut_b$EXE"
  gate_run "$WORK/mut_tool$EXE" "$REPO_NATIVE/bench/fixtures/lower_exit.iyi" -o "$WORK_NATIVE/mut_a$EXE" --pipeline typed --probe-phase >"$WORK/mut_a.log" 2>"$WORK/mut_a.err" || sa=$?
  if [ "$sa" -ne 0 ]; then
    echo "  INVALID: compiler failed to build lower_exit (exit $sa)" >&2
    cat "$WORK/mut_a.log" "$WORK/mut_a.err" >&2
    return 2
  fi
  if [ ! -f "$WORK/mut_a$EXE" ]; then
    echo "decisive: lower_exit reported success without an executable"
    return 1
  fi
  if [ "$CAN_RUN_MACHO" -eq 1 ]; then
    if ! codesign -v --strict "$WORK/mut_a$EXE" >/dev/null 2>&1; then
      echo "  INVALID: lower_exit has an invalid signature" >&2
      return 2
    fi
    run_fixture "$WORK/mut_a$EXE" mut_a.run || return 2
    if [ "$RUN_KIND" != exit ] || grep -Eqi 'panic|segmentation fault|abort trap' "$WORK/mut_a.run.out" "$WORK/mut_a.run.err"; then
      echo "  INVALID: lower_exit terminated by $RUN_KIND $RUN_STATUS or panicked" >&2
      cat "$WORK/mut_a.run.out" "$WORK/mut_a.run.err" >&2
      return 2
    fi
    run_status="$RUN_STATUS"
    if [ "$run_status" -ne 42 ]; then
      echo "decisive: lower_exit returned $run_status instead of 42"
      return 1
    fi
  fi
  gate_run "$WORK/mut_tool$EXE" "$REPO_NATIVE/bench/fixtures/lower_probe_reuse.iyi" -o "$WORK_NATIVE/mut_b$EXE" --pipeline typed --probe-phase >"$WORK/mut_b.log" 2>"$WORK/mut_b.err" || sb=$?
  refusal="$(pipeline_first_refusal "$WORK/mut_b.log")"
  if [ "${_PM_ARMED:-0}" = 0 ]; then
    case "$refusal" in 'lower: fail: '*'crystal_type_id on (GB | Nil)'*) ;; *) echo "  INVALID: baseline did not reach the expected refusal of the type id of a nilable generic class" >&2; cat "$WORK/mut_b.log" "$WORK/mut_b.err" >&2; return 2 ;; esac
    expected="iyi-compile-native: lower: ${refusal#lower: fail: }"
    if [ "$sb" -ne 1 ] || [ -e "$WORK/mut_b$EXE" ] || ! grep -Fxq "$expected" "$WORK/mut_b.err"; then
      echo "  INVALID: baseline refusal did not match its exact compiler diagnostic" >&2
      cat "$WORK/mut_b.log" "$WORK/mut_b.err" >&2
      return 2
    fi
    printf '%s\n' "$expected" >"$WORK/pipeline.expected-refusal"
    printf '%s\n' "$refusal" >"$WORK/pipeline.expected-phase"
    return 0
  fi
  [ -f "$WORK/pipeline.expected-refusal" ] || { echo "  INVALID: missing refusal baseline" >&2; return 2; }
  expected="$(cat "$WORK/pipeline.expected-refusal")"
  if [ "$sb" -eq 1 ] && [ ! -e "$WORK/mut_b$EXE" ] && grep -Fxq "$expected" "$WORK/mut_b.err"; then
    return 0
  fi
  if [ "$sb" -eq 0 ] && { [ -e "$WORK/mut_b$EXE" ] || [ "$refusal" = "$(cat "$WORK/pipeline.expected-phase")" ]; }; then
    echo "decisive: the refusal of a proc literal that passes a large value exited successfully or produced an executable"
    return 1
  fi
  echo "  INVALID: mutated refusal did not match the baseline (exit $sb)" >&2
  cat "$WORK/mut_b.log" "$WORK/mut_b.err" >&2
  return 2
}

imported_array_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/unit_array_tool" || return 2
  imported_array_check "$WORK/unit_array_tool$EXE" "${1:-}" "${2:-}"
}
virtual_ivar_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/virtual_ivar_tool" || return 2
  virtual_ivar_check "$WORK/virtual_ivar_tool$EXE" "${1:-}" "${2:-}"
}
nested_import_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/nested_import_tool" || return 2
  nested_import_check "$WORK/nested_import_tool$EXE" "${1:-}" "${2:-}"
}
emptied_branch_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/emptied_branch_tool" || return 2
  emptied_branch_check "$WORK/emptied_branch_tool$EXE" "${1:-}" "${2:-}"
}
trait_late_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/trait_late_tool" || return 2
  trait_late_check "$WORK/trait_late_tool$EXE" "${1:-}" "${2:-}"
}
# once_typed_check <check...>: runs a check with the program typed once. A refusal of the lowering's types it again with the
# instances the first typing made, which gives a late call the arms the recalculation did not.
once_typed_check() {
  mutation_with_line "$COMPILER_SRC" \
    '    while !@refusal.nil? && !@config.keep_going && @closured_runs < CLOSURED_RUNS && @late_runs < LATE_RUNS' \
    '    while false' \
    "$@"
}
virtual_late_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/virtual_late_tool" || return 2
  virtual_late_check "$WORK/virtual_late_tool$EXE" "${1:-}" "${2:-}"
}
if [ "$CAN_RUN_MACHO" -eq 1 ]; then
  if [ "$array_baseline" -eq 1 ]; then
    # No program declares __iyi_new before the prelude's fun (lower.iyi codegen_fun_def defines it plainly): the
    # imported class variable here reached that only while a class body's initialisers ran before the prelude.
    # The unit module's class-variable initializer is typed by the initializer pre-pass (hosted
    # visit_class_vars_initializers, before the main pass); the class-body visit reuses that type, so
    # without the pre-pass the initializer's first node has no type when the class variable is typed.
    prove_mutation "a pre-typed class-variable initializer of a unit module is never typed" "$REPO/src/compiler/semantic/main_visitor.iyi" \
      $'    type_once(value, inner)\n    @program.current_imports = saved_imports' \
      $'    @program.current_imports = saved_imports' -- imported_array_mutation_check \
      src/compiler/semantic/main_visitor.iyi '^BUG: node has no type: 262144_u64$' || status=1
  else
    echo "  INVALID: imported array mutations have no passing baseline" >&2; status=1
  fi
  if [ "$virtual_baseline" -eq 1 ]; then
    prove_mutation "an initialized instance variable loses its virtual type" "$REPO/src/compiler/semantic/main_visitor.iyi" \
      $'          # including its virtual type; visiting its initializer must retain it.\n          ivar = mod_type.instance_vars[ivar_node.name]?' \
      $'          # including its virtual type; visiting its initializer must retain it.\n          ivar = nil' -- virtual_ivar_mutation_check \
      src/compiler/lower/pending.iyi '^a Circle is given to a tuple made with a Shape, which holds no class below it: ' || status=1
    prove_mutation "an uninitialized instance variable loses its virtual type" "$REPO/src/compiler/semantic/main_visitor.iyi" \
      $'          # Preserve the declaration pass\047s virtualized field type and metadata.\n          ivar = mod_type.instance_vars[ivar_node.name]?' \
      $'          # Preserve the declaration pass\047s virtualized field type and metadata.\n          ivar = nil' -- virtual_ivar_mutation_check \
      src/compiler/lower/pending.iyi '^a Circle is given to a tuple made with a Shape, which holds no class below it: ' || status=1
  else
    echo "  INVALID: virtual ivar mutations have no passing baseline" >&2; status=1
  fi
  if [ "$emptied_baseline" -eq 1 ]; then
    prove_mutation "a call that reads an untyped local is not lowered as a trap" "$REPO/src/compiler/lower/call.iyi" \
      '    if reads_untyped_local?(low, node)' \
      '    if false' -- emptied_branch_mutation_check \
      src/compiler/lower/call.iyi '^BUG: the analysed program has no type for the call to (==|area) \(hosted call\.cr: visit\(Call\)\)$' || status=1
    prove_mutation "an if whose condition cannot run is tested all the same" "$REPO/src/compiler/lower/lower.iyi" \
      $'    return if block_ended?(low)\n    cond_bool(low, cond_node, low.last.as(Value))' \
      '    cond_bool(low, cond_node, low.last.as(Value))' -- emptied_branch_mutation_check \
      src/compiler/lower/cond.iyi '^BUG: the analysed program has no type for a condition \(hosted cond\.cr: codegen_cond\)$' || status=1
  else
    echo "  INVALID: emptied-branch mutations have no passing baseline" >&2; status=1
  fi
  if [ "$trait_late_baseline" -eq 1 ]; then
    prove_mutation "a call through a trait value keeps the implementers it was first typed over" "$REPO/src/compiler/semantic/main_visitor.iyi" \
      $'    changed = true\n    while changed' \
      $'    changed = false\n    while changed' -- once_typed_check trait_late_mutation_check \
      src/compiler/lower/pending.iyi '^lower: visit\(a call to show through Show whose targets miss its implementer Box\(Int32\) \(hosted semantic/call\.cr Call#on_new_subclass\)\) \(hosted codegen\.cr\) is not ported yet$' || status=1
  else
    echo "  INVALID: late trait implementer mutation has no passing baseline" >&2; status=1
  fi
  if [ "$virtual_late_baseline" -eq 1 ]; then
    prove_mutation "a call on a virtual receiver keeps the subclasses it was first typed over" "$REPO/src/compiler/semantic/main_visitor.iyi" \
      '      if !trait_receiver && !node.expansion && virtual_receiver?(rec_type)' \
      '      if false' -- virtual_late_mutation_check \
      src/compiler/lower/pending.iyi '^lower: visit\(a call to show on Ref\+ whose targets miss its subclass Leaf\(Int32\) \(hosted semantic/call\.cr Call#on_new_subclass\)\) \(hosted codegen\.cr\) is not ported yet$' || status=1
  else
    echo "  INVALID: late virtual subclass mutation has no passing baseline" >&2; status=1
  fi
  if [ "$nested_baseline" -eq 1 ]; then
    # The declarations pass refuses an import whose file the loader left out, before the lowering meets it without its unit.
    prove_mutation "the loader omits class-scoped imports" "$REPO/src/compiler/loader.iyi" \
      'collect_import_paths(node.as(ClassDef).body, into, engine, filename, user_imports, [] of String, true, nil, unaided)' \
      'nil' -- nested_import_mutation_check \
      src/compiler/semantic/top_level.iyi '^`import pipeline_import_leaf_b` names a module this file does not reach ' || status=1
    prove_mutation "the loader omits module-scoped imports" "$REPO/src/compiler/loader.iyi" \
      'collect_import_paths(mod.body, into, engine, filename, user_imports, [] of String, true, inner, unaided)' \
      'nil' -- nested_import_mutation_check \
      src/compiler/semantic/top_level.iyi '^`import pipeline_import_leaf` names a module this file does not reach ' || status=1
  else
    echo "  INVALID: nested import mutations have no passing baseline" >&2; status=1
  fi
else
  host_limited "selfhost_pipeline: imported array, virtual ivar, and nested import runtime mutation assertions require macOS arm64"
fi
if [ "$nested_baseline" -eq 1 ]; then
  prove_mutation "a resolved import is refused during lowering" "$LOWER_SRC" \
    'if node.is_a?(ImportDecl)' 'if false && node.is_a?(ImportDecl)' -- nested_import_mutation_check \
    src/compiler/lower/pending.iyi '^lower: visit\(ImportDecl\) \(hosted codegen\.cr\) is not ported yet$' || status=1
else
  echo "  INVALID: import-refusal mutation has no passing baseline" >&2
  status=1
fi

# A generic subclass with no initialize takes its `new` from the superclass written as an instance (hosted new.cr:87-104,
# lower_new_inherited_generic: `Kid(T) < Cell(T)`). Without the copied `new`, Kid gets the argless pair, and a `new`
# lookup stops at a generic class's own (hosted lookup_new_in_ancestors?, method_lookup.cr:233), so compile_native
# refuses `Kid.new(8)`: "wrong number of arguments for 'Kid(T).new' (given 1, expected 0)". inherited_generic_check TOOL:
# 0 when the tool builds the fixture, 1 when it refuses it with that message, 2 otherwise.
inherited_generic_check() {
  local rc=0
  rm -f "$WORK/geninit$EXE"
  "$1" "$REPO_NATIVE/bench/fixtures/lower_new_inherited_generic.iyi" -o "$WORK_NATIVE/geninit$EXE" --pipeline typed --probe-phase >"$WORK/geninit.log" 2>"$WORK/geninit.err" || rc=$?
  [ "$rc" -eq 0 ] && [ -f "$WORK/geninit$EXE" ] && return 0
  if expected_refusal "$rc" "$WORK/geninit.err" src/compiler/semantic/main_visitor.iyi "^wrong number of arguments for 'Kid\\(T\\)\\.new' \\(given 1, expected 0\\)\$"; then
    echo "decisive: compile_native refuses Kid.new(8): the argless new is the only one Kid's lookup reads"
    return 1
  fi
  echo "  INVALID: lower_new_inherited_generic stopped otherwise (exit $rc)" >&2
  cat "$WORK/geninit.err" >&2
  return 2
}
inherited_generic_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/geninit_tool" || return 2
  inherited_generic_check "$WORK/geninit_tool$EXE"
}
case "$(measured_phase bench/fixtures/lower_new_inherited_generic.iyi)" in
  link|run-equal)
    prove_mutation "a generic subclass finds no initializer through a superclass written as an instance" "$REPO/src/compiler/semantic/new.iyi" \
      '    ancestor = listed.as(GenericInstanceType).generic_type if listed.is_a?(GenericInstanceType)' \
      '    nil' -- inherited_generic_mutation_check || status=1 ;;
  *)
    echo "  INVALID: the inherited generic new mutation has no passing baseline" >&2
    status=1 ;;
esac

# The lowering table names and counts no Primitive-annotated def. The hosted compiler lowers a primitive at its call
# site, so a probe of such a def's body is a refusal row for a def that is never a function of its own. The hello
# root with its prelude reaches them; the table must name none. Prelude-free fixtures reach only the stand-in's
# binary operators (lower/program.iyi), so this check runs the root.
# Table probes may end in the same named refusal after writing their table.
# A different failure or a crash is not a table comparison.
run_table_probe() {
  local tool="$1" input="$2" stem="$3" with_prelude="$4" rc=0
  rm -f "$WORK/$stem$EXE" "$WORK/$stem$EXE.refusals" "$WORK/$stem$EXE.names"
  if [ "$with_prelude" = yes ]; then
    gate_run "$tool" "$input" -o "$WORK_NATIVE/$stem$EXE" --pipeline typed --prelude --probe-phase --keep-going >"$WORK/$stem.log" 2>"$WORK/$stem.err" || rc=$?
  else
    gate_run "$tool" "$input" -o "$WORK_NATIVE/$stem$EXE" --pipeline typed --probe-phase --keep-going >"$WORK/$stem.log" 2>"$WORK/$stem.err" || rc=$?
  fi
  if grep -q 'BUG:' "$WORK/$stem.log" "$WORK/$stem.err"; then
    echo "  INVALID: $stem table probe reported a compiler BUG" >&2
    cat "$WORK/$stem.log" "$WORK/$stem.err" >&2
    return 2
  fi
  if [ "$rc" -eq 0 ] && [ -f "$WORK/$stem$EXE" ]; then
    return 0
  fi
  if [ "$rc" -eq 1 ] && [ ! -e "$WORK/$stem$EXE" ]; then
    awk '/^iyi-compile-native: / { print; exit }' "$WORK/$stem.err" >"$WORK/$stem.refusal"
    if [ -s "$WORK/$stem.refusal" ] && ! grep -Eq 'BUG:|iyi: panic:' "$WORK/$stem.refusal"; then
      if [ "${_PM_ARMED:-0}" = 0 ]; then
        cp "$WORK/$stem.refusal" "$WORK/$stem.baseline-refusal"
        return 0
      elif [ -f "$WORK/$stem.baseline-refusal" ] && cmp -s "$WORK/$stem.refusal" "$WORK/$stem.baseline-refusal"; then
        return 0
      fi
    fi
  fi
  echo "  INVALID: $stem table probe failed without the baseline refusal (exit $rc)" >&2
  cat "$WORK/$stem.log" "$WORK/$stem.err" >&2
  return 2
}
primitive_table_check() {
  build_tool "$TOOL_SRC" "$WORK/prim_tool" || return 2
  run_table_probe "$WORK/prim_tool$EXE" "$REPO_NATIVE/samples/iyi/hello.iyi" prim_hello yes || return 2
  if ! awk '/^table: hello defs-lowered-clean=/ { ok = 1 } END { exit !ok }' "$WORK/prim_hello.log"; then
    echo "  INVALID: primitive table probe emitted no summary" >&2
    cat "$WORK/prim_hello.log" "$WORK/prim_hello.err" >&2
    return 2
  fi
  awk '/^table: hello lowering .*visit\(Primitive/ { bad = 1 } END { exit bad }' "$WORK/prim_hello.log"
}

# A yielding def without a captured block is inlined by the hosted compiler, not
# emitted as a standalone function. Its caller and ordinary defs remain probeable.
yield_table_check() {
  build_tool "$TOOL_SRC" "$WORK/yield_tool" || return 2
  run_table_probe "$WORK/yield_tool$EXE" "$REPO_NATIVE/bench/fixtures/pipeline_yield_probe.iyi" yield_probe no || return 2
  if [ ! -f "$WORK/yield_probe$EXE.refusals" ]; then
    echo "  INVALID: yielding probe did not write its table" >&2
    return 2
  fi
  awk -F '\t' '
    $1 == "reached" && $2 ~ /identity$/ { ordinary = 1 }
    $1 == "reached" && $2 ~ /emit_once$/ { yielding = 1 }
    END { exit !(ordinary && !yielding) }
  ' "$WORK/yield_probe$EXE.refusals"
}
echo "  the yielding-def table check passes on the unmutated code:"
if yield_table_check; then
  echo "    unmutated: pass"
  prove_mutation "the table probes a noncapturing yielding def" "$PROGRAM_SRC" \
    'next if noncapturing_yield?(d)' 'next if false' -- yield_table_check || status=1
else
  echo "    unmutated: FAIL"
  status=1
fi

# `defs-probed` counts the labels the lowering probes; it is the denominator of defs-lowered-clean. On hello, with no
# lowering refusal, the two must be equal and nonzero. A probed count that drops its labels, or a clean count that
# takes in a noncapturing yielding def the probe skips, breaks the equality.
probed_table_check() {
  build_tool "$TOOL_SRC" "$WORK/probed_tool" || return 2
  run_table_probe "$WORK/probed_tool$EXE" "$REPO_NATIVE/samples/iyi/hello.iyi" probed_hello yes || return 2
  awk '$1 == "table:" && $2 == "hello" && $3 ~ /^defs-lowered-clean=/ {
         line = 1
         for (i = 3; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] }
       }
       END {
         if (!line) exit 2
         exit !(v["lowering-refusal-sites"] == 0 && v["defs-probed"] > 0 && v["defs-probed"] == v["defs-lowered-clean"])
       }' "$WORK/probed_hello.log"
  case $? in
    0) return 0 ;;
    2) echo "  INVALID: probed table probe emitted no lowering summary" >&2; cat "$WORK/probed_hello.log" >&2; return 2 ;;
    *) grep '^table: hello defs-lowered-clean=' "$WORK/probed_hello.log" >&2; return 1 ;;
  esac
}
echo "  the probed-def count matches the clean count on hello:"
if probed_table_check; then
  echo "    unmutated: pass"
  prove_mutation "the probed count drops its labels" "$PROGRAM_SRC" \
    '    probed_label[instance_label(d, inst.self_type, inst.arg_types)] = true' '    nil' -- probed_table_check || status=1
  prove_mutation "the clean count takes in a noncapturing yielding def" "$PROGRAM_SRC" \
    'next if noncapturing_yield?(inst.definition)' 'next if false' -- probed_table_check || status=1
else
  echo "    unmutated: FAIL"
  status=1
fi

echo "  captured yields retain their proc parameter and ordinary yields stay inline:"
if ! bash "$REPO/bench/selfhost_captured_yield_exercise.sh" "$WORK/tool$EXE"; then
  status=1
fi

# The recorded origin is the function being emitted, not necessarily an inlined
# callee. A nested refusal must identify the emitted inner function, not the probe.
origin_table_check() {
  build_tool "$TOOL_SRC" "$WORK/origin_tool" || return 2
  run_table_probe "$WORK/origin_tool$EXE" "$REPO_NATIVE/bench/fixtures/pipeline_refusal_origin.iyi" origin_probe no || return 2
  if [ ! -f "$WORK/origin_probe$EXE.refusals" ]; then
    echo "  INVALID: origin probe did not write its table" >&2
    return 2
  fi
  awk -F '\t' '$1 == "lowering" && $2 ~ /pipeline_outer$/ && $5 ~ /pipeline_inner/ { found = 1 } END { exit !found }' "$WORK/origin_probe$EXE.refusals"
}
echo "  the refusal-origin check passes on the unmutated code:"
if origin_table_check; then
  echo "    unmutated: pass"
  prove_mutation "a refusal is attributed to the probe instead of the emitted function" "$PROGRAM_SRC" \
    'origin = ctx.fun.name' 'origin = lowering_example(d, inst.self_type)' -- origin_table_check || status=1
else
  echo "    unmutated: FAIL"
  status=1
fi

# Promote the prelude-free exit fixture to a root and compare the two actual
# executables through the same helper the root loop uses.
root_comparison_check() {
  local ts=0 hs=0
  build_tool "$TOOL_SRC" "$WORK/root_tool" || return 2
  if ! gate_run "$WORK/root_tool$EXE" "$REPO_NATIVE/bench/fixtures/lower_exit.iyi" -o "$WORK_NATIVE/root_test$EXE" --pipeline typed --probe-phase > "$WORK/root_test.log" 2>&1; then
    echo "  INVALID: native root did not build" >&2; cat "$WORK/root_test.log" >&2; return 2
  fi
  [ "$(probe_phase "$WORK/root_test.log")" = "link" ] || { echo "  INVALID: native root did not reach link" >&2; return 2; }
  if ! gate_run "$IYI" build --prelude empty -o "$WORK_NATIVE/root_hosted$EXE" "$REPO_NATIVE/bench/fixtures/lower_exit.iyi" > "$WORK/root_hosted.log" 2>&1; then
    echo "  INVALID: hosted root did not build" >&2; cat "$WORK/root_hosted.log" >&2; return 2
  fi
  if [ "$CAN_RUN_MACHO" -eq 1 ]; then
    codesign -v --strict "$WORK/root_test$EXE" > /dev/null 2>&1 || { echo "  INVALID: native signature" >&2; return 2; }
    run_fixture "$WORK/root_test$EXE" root_test.run || return 2
    local tkind="$RUN_KIND"
    ts="$RUN_STATUS"
    run_fixture "$WORK/root_hosted$EXE" root_hosted.run || return 2
    local hkind="$RUN_KIND"
    hs="$RUN_STATUS"
    if [ "$tkind" != exit ] || [ "$hkind" != exit ]; then
      echo "  INVALID: root execution terminated typed $tkind $ts, hosted $hkind $hs" >&2
      cat "$WORK/root_test.run.out" "$WORK/root_test.run.err" "$WORK/root_hosted.run.out" "$WORK/root_hosted.run.err" >&2
      return 2
    fi
    cp "$WORK/root_test.run.out" "$WORK/root_test.out"
    cp "$WORK/root_hosted.run.out" "$WORK/root_hosted.out"
    cmp -s "$WORK/root_test.run.err" "$WORK/root_hosted.run.err" || return 1
  else
    # lower_exit specifies exit 42 and no stdout. This checks only the helper,
    # not target execution or run-equal parity.
    ts=42; hs=42
    : >"$WORK/root_test.out"; : >"$WORK/root_hosted.out"
  fi
  local cmp_status=0
  bash -c '. "$1"; pipeline_outputs_equal "$2" "$3" "$4" "$5"' _ "$REPO/bench/lib/pipeline_report.sh" "$ts" "$hs" "$WORK/root_test.out" "$WORK/root_hosted.out" || cmp_status=$?
  [ "$cmp_status" -eq 1 ] && return 1
  [ "$cmp_status" -eq 0 ] || { echo "  INVALID: comparison helper exited $cmp_status" >&2; return 2; }
  cmp_status=0
  bash -c '. "$1"; pipeline_outputs_equal "$2" 43 "$3" "$4"' _ "$REPO/bench/lib/pipeline_report.sh" "$ts" "$WORK/root_test.out" "$WORK/root_hosted.out" || cmp_status=$?
  [ "$cmp_status" -eq 1 ] && return 0
  [ "$cmp_status" -eq 0 ] && return 1
  echo "  INVALID: comparison helper exited $cmp_status" >&2
  return 2
}
if [ "$CAN_RUN_MACHO" -eq 0 ]; then
  host_limited "selfhost_pipeline: root execution parity requires macOS arm64; the comparison helper is checked with lower_exit's specified result"
fi
echo "  the root comparison helper passes on the unmutated code:"
if root_comparison_check; then
  echo "    unmutated: pass"
  prove_mutation "the linked-root comparison rejects equal statuses" "$REPO/bench/lib/pipeline_report.sh" \
    '[ "$typed_status" = "$hosted_status" ]' '[ "$typed_status" != "$hosted_status" ]' -- root_comparison_check || status=1
else
  echo "    unmutated: FAIL"
  status=1
fi

# The headline must carry the first real refusal, not a phase pass or a later line.
headline_check() {
  local line actual rc=0 expected
  build_tool "$TOOL_SRC" "$WORK/headline_tool" || return 2
  rm -f "$WORK/headline_test$EXE"
  gate_run "$WORK/headline_tool$EXE" "$REPO_NATIVE/bench/fixtures/lower_probe_reuse.iyi" -o "$WORK_NATIVE/headline_test$EXE" --pipeline typed --probe-phase >"$WORK/headline_test.log" 2>"$WORK/headline_test.err" || rc=$?
  actual="$(pipeline_first_refusal "$WORK/headline_test.log")"
  case "$actual" in 'lower: fail: '*'crystal_type_id on (GB | Nil)'*) ;; *) echo "  INVALID: expected refusal of the type id of a nilable generic class absent" >&2; cat "$WORK/headline_test.log" "$WORK/headline_test.err" >&2; return 2 ;; esac
  expected="iyi-compile-native: lower: ${actual#lower: fail: }"
  if [ "$rc" -ne 1 ] || [ -e "$WORK/headline_test$EXE" ] || ! grep -Fxq "$expected" "$WORK/headline_test.err"; then
    echo "  INVALID: headline probe did not produce its exact refusal" >&2
    cat "$WORK/headline_test.log" "$WORK/headline_test.err" >&2
    return 2
  fi
  line="$(bash -c '. "$1"; pipeline_first_refusal "$2"' _ "$REPO/bench/lib/pipeline_report.sh" "$WORK/headline_test.log")"
  [ "$line" = "$actual" ]
}
echo "  the refusal headline check passes on the unmutated code:"
if headline_check; then
  echo "    unmutated: pass"
else
  echo "    unmutated: FAIL"
  status=1
fi
prove_mutation "the headline reports a pass instead of a refusal" "$REPO/bench/lib/pipeline_report.sh" \
  '/: fail: /' '/: pass: /' -- headline_check || status=1

# The entry: a prelude-free program's top-level code is `__crystal_main` (lower.iyi main_function_name), and the C `main` is
# emitted once, by the pipeline only when the program has no `fun main` of its own. Checked on IR text from --emit ir, on two
# prelude-free fixtures (no main, and one with its own main). The check returns 0 only on the unmutated behaviour.
entry_check() {
  build_tool "$TOOL_SRC" "$WORK/entry_tool" || return 2
  rm -f "$WORK/entry_exit.ll" "$WORK/entry_fm.ll"
  if ! gate_run "$WORK/entry_tool$EXE" "$REPO_NATIVE/bench/fixtures/lower_exit.iyi" -o "$WORK_NATIVE/entry_exit.ll" --pipeline typed --emit ir -O0 >"$WORK/entry_exit.log" 2>&1; then
    echo "  INVALID: entry exit IR did not compile" >&2; cat "$WORK/entry_exit.log" >&2; return 2
  fi
  local rc=0
  gate_run "$WORK/entry_tool$EXE" "$REPO_NATIVE/bench/fixtures/lower_fun_main.iyi" -o "$WORK_NATIVE/entry_fm.ll" --pipeline typed --emit ir -O0 >"$WORK/entry_fm.log" 2>"$WORK/entry_fm.err" || rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ "${_PM_ARMED:-0}" = 1 ] && [ ! -e "$WORK/entry_fm.ll" ] &&
       expected_refusal "$rc" "$WORK/entry_fm.err" src/compiler/ir/module.iyi '^a function or global named main already exists$'; then
      echo "decisive: defining another main was rejected"
      return 1
    fi
    echo "  INVALID: entry main IR did not compile" >&2
    cat "$WORK/entry_fm.log" "$WORK/entry_fm.err" >&2
    return 2
  fi
  [ -f "$WORK/entry_exit.ll" ] && [ -f "$WORK/entry_fm.ll" ] || { echo "  INVALID: entry IR was not written" >&2; return 2; }
  local f
  for f in "$WORK/entry_exit.ll" "$WORK/entry_fm.ll"; do
    awk '/^define .*@__crystal_main\(/ { m = 1 } END { exit !m }' "$f" || return 1
    awk '/^define .*@__iyi_main\(/ { bad = 1 } END { exit bad }' "$f" || return 1
    awk '/^define .*@main\(/ { n++ } END { exit n != 1 }' "$f" || return 1
  done
  return 0
}
echo "  the mutation check passes on the unmutated code:"
if pipeline_check; then
  echo "    unmutated: pass"
  prove_mutation "a refusal exits 0 and writes nothing" "$COMPILER_SRC" \
    '@refusal = "#{phase}: #{message}"' '@refusal = nil' -- pipeline_check || status=1
  if [ "$CAN_RUN_MACHO" -eq 1 ]; then
    prove_mutation "the program's top-level code is dropped" "$PROGRAM_SRC" \
      "top_level.each { |t| nodes << t }" "nodes << Nop.new" -- pipeline_check || status=1
  else
    host_limited "selfhost_pipeline: detecting dropped top-level runtime code requires macOS arm64"
  fi
  prove_mutation "the tool swallows the typed pipeline's refusal and exits 0" "$TOOL_SRC" \
    "fail(refusal.as(String))" "nil" -- pipeline_check || status=1
else
  echo "    unmutated: FAIL (the mutation check cannot prove anything)"
  status=1
fi
echo "  the table check passes on the unmutated code:"
if primitive_table_check; then
  echo "    unmutated: pass"
  prove_mutation "the lowering table probes a Primitive-annotated def" "$PROGRAM_SRC" \
    $'next unless primitive_name(d.body).nil?\n    next if noncapturing_yield?(d)' $'next if false\n    next if noncapturing_yield?(d)' -- primitive_table_check || status=1
else
  echo "    unmutated: FAIL (the table check cannot prove anything)"
  status=1
fi
echo "  the entry check passes on the unmutated code:"
if entry_check; then
  echo "    unmutated: pass"
  prove_mutation "a prelude-free program's top-level code is named __iyi_main" "$LOWER_SRC" \
    'return "__crystal_main"' 'return "__iyi_main"' -- entry_check || status=1
  # The prelude branch cannot reach IR in the current typed pipeline.
  prove_mutation "a program that defines its own main gets a second main" "$LOWER_SRC" \
    "unless root_defines_main(root)" "unless false" -- entry_check || status=1
  prove_mutation "a program with no main of its own gets no main" "$LOWER_SRC" \
    "unless root_defines_main(root)" "if false" -- entry_check || status=1
else
  echo "    unmutated: FAIL (the entry check cannot prove anything)"
  status=1
fi

# A prelude-free program is Crystal's layout: the class id is field 0, and a string literal
# is the four-field struct. Forcing iyi layout (the old hard-coded true) fails this check.
layout_check() {
  build_tool "$TOOL_SRC" "$WORK/layout_tool" || return 2
  rm -f "$WORK/layout_box.ll" "$WORK/layout_str.ll"
  if ! gate_run "$WORK/layout_tool$EXE" "$REPO_NATIVE/bench/fixtures/lower_class_new.iyi" -o "$WORK_NATIVE/layout_box.ll" --pipeline typed --emit ir -O0 >"$WORK/layout_box.log" 2>&1; then
    echo "  INVALID: class layout IR did not compile" >&2; cat "$WORK/layout_box.log" >&2; return 2
  fi
  if ! gate_run "$WORK/layout_tool$EXE" "$REPO_NATIVE/bench/fixtures/lower_string_fields.iyi" -o "$WORK_NATIVE/layout_str.ll" --pipeline typed --emit ir -O0 >"$WORK/layout_str.log" 2>&1; then
    echo "  INVALID: string layout IR did not compile" >&2; cat "$WORK/layout_str.log" >&2; return 2
  fi
  [ -f "$WORK/layout_box.ll" ] && [ -f "$WORK/layout_str.ll" ] || { echo "  INVALID: layout IR was not written" >&2; return 2; }
  awk '/i64 -4/ { bad = 1 } /^%Tool = type \{ i32, i32 \}/ { shape = 1 } /getelementptr inbounds %Tool, ptr .*i32 0, i32 0/ { field = 1 } /load i32, ptr @"Tool:type_id"/ { id = 1 } /store i32 .*ptr/ { stored = 1 } END { exit !(shape && field && id && stored && !bad) }' "$WORK/layout_box.ll" || return 1
  awk '/private constant \{ i32,/ { hosted = 1 } /private constant \{ i64,/ { iyi = 1 } END { exit !(hosted && !iyi) }' "$WORK/layout_str.ll"
}
echo "  the layout check passes on the unmutated code:"
if layout_check; then
  echo "    unmutated: pass"
  prove_mutation "a prelude-free program uses iyi's object layout" "$PROGRAM_SRC" \
    'iyi_object_layout?(typed.prog)' \
    'true' -- layout_check || status=1
else
  echo "    unmutated: FAIL (the layout check cannot prove anything)"
  awk 'NR<=8' "$WORK/layout_box.ll" "$WORK/layout_str.ll"
  status=1
fi

# A top-level `{% if flag?(:no_such_flag) %}` require takes the else branch. The driver's
# output names loader_if_b and not loader_if_a. The mutation makes the loader read every
# `{% if %}`'s first branch, so the same output names a and the check fails.
loader_if_check() {
  local rc=0
  build_tool "$REPO/bench/selfhost_loader_if_exercise.iyi" "$WORK/loader_if_drv" || return 2
  gate_run "$WORK/loader_if_drv$EXE" "$REPO_NATIVE/bench/fixtures/loader_if_entry.iyi" > "$WORK/loader_if.out" 2> "$WORK/loader_if.err" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "  INVALID: loader driver exited $rc" >&2
    cat "$WORK/loader_if.out" "$WORK/loader_if.err" >&2
    return 2
  fi
  awk '/loader_if_b/ { b = 1 } /loader_if_a/ { a = 1 } END { exit !(b && !a) }' "$WORK/loader_if.out"
}
echo "  the loader if-require check passes on the unmutated code:"
if loader_if_check; then
  echo "    unmutated: pass"
  prove_mutation "the loader reads the first branch of every {% if %}" "$LOADER_SRC" \
    'if report.failure.nil? && !report.skipped' 'if false' -- loader_if_check || status=1
else
  echo "    unmutated: FAIL (the loader if-require check cannot prove anything)"
  status=1
fi

# Loader.collapse reads a required file's path as hosted File.expand_path does, lexically: `.` dropped, a `..` takes
# the segment before it, stays at a root (`/`, and on Windows `C:/` and a UNC share `//srv/share/`), and is kept at
# the start of a relative path. Each row: the path, then what the loader names it.
collapse_rows() {
  printf '%s\t%s\n' \
    'a/./b/../c' 'a/c' \
    './a/b/..' 'a' \
    'a/..' '.' \
    'a/../../b' '../b' \
    '../a/../b' '../b' \
    '/..' '/' \
    '/a/../../b' '/b' \
    '/a//b/' '/a/b'
  if [ "$HOST_OS" = windows ]; then
    printf '%s\t%s\n' \
      'C:/..' 'C:/' \
      'C:\a\..\..\b' 'C:/b' \
      '\\srv\share\p\..\..' '//srv/share/' \
      '\\srv\share\p\..\q' '//srv/share/q'
  fi
}
collapse_check() {
  local rc=0
  build_tool "$REPO/bench/selfhost_loader_if_exercise.iyi" "$WORK/collapse_drv" || return 2
  local -a inputs=()
  while IFS=$'\t' read -r path _; do inputs+=("$path"); done < <(collapse_rows)
  # Git Bash would rewrite a leading /a/ to the drive A: before the driver sees the path; the table means the path as written.
  MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' "$WORK/collapse_drv$EXE" --collapse "${inputs[@]}" > "$WORK/collapse.out" 2> "$WORK/collapse.err" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "  INVALID: collapse driver exited $rc" >&2
    cat "$WORK/collapse.err" >&2
    return 2
  fi
  collapse_rows | cut -f2 > "$WORK/collapse.want"
  tr -d '\r' < "$WORK/collapse.out" | cmp -s - "$WORK/collapse.want" && return 0
  paste "$WORK/collapse.want" "$WORK/collapse.out" | awk 'NR<=12 { print "    want/got: " $0 }'
  return 1
}
echo "  the loader collapses a required path's . and .. as hosted does:"
if collapse_check; then
  echo "    unmutated: pass"
  prove_mutation "a .. at a root climbs above it" "$LOADER_SRC" \
    '          parts << seg if root.empty?' \
    '          parts << seg' -- collapse_check || status=1
  if [ "$HOST_OS" = windows ]; then
    prove_mutation "a UNC share is not a root" "$LOADER_SRC" \
      '        root = path[0, k]' \
      '        root = "/"' -- collapse_check || status=1
  else
    host_limited "selfhost_pipeline: the UNC root mutation of Loader.collapse needs a Windows host"
  fi
else
  echo "    unmutated: FAIL (the collapse table cannot prove anything)"
  status=1
fi

# Loader.initialiser_order: an imported module's ordering edges are the imports of its own file and of the files it
# requires (hosted records an import on the module being imported). Hosted runs init_require_edge.iyi as NQMZ under
# every IYI_INIT_SEED from 0 to 7, and the loader must run its files in that order under each.
init_edge_hosted() {
  local seed out
  for seed in 0 1 2 3 4 5 6 7; do
    if ! IYI_INIT_SEED=$seed gate_run "$IYI" build -o "$WORK_NATIVE/init_edge_hosted$EXE" "$REPO_NATIVE/bench/fixtures/init_require_edge.iyi" > "$WORK/init_edge_hosted.log" 2>&1; then
      cat "$WORK/init_edge_hosted.log"
      return 1
    fi
    out="$("$WORK/init_edge_hosted$EXE" | tr -d '\r')"
    [ "$out" = NQMZ ] || { echo "    hosted, IYI_INIT_SEED=$seed: printed $out, not NQMZ"; return 1; }
  done
}
init_edge_check() {
  local seed rc got want='init_require_edge_n init_require_edge_q init_require_edge_m init_require_edge'
  build_tool "$REPO/bench/selfhost_loader_if_exercise.iyi" "$WORK/init_edge_drv" || return 2
  for seed in 0 1 2 3 4 5 6 7; do
    rc=0
    IYI_INIT_SEED=$seed "$WORK/init_edge_drv$EXE" --init-order "$REPO_NATIVE/bench/fixtures/init_require_edge.iyi" > "$WORK/init_edge.out" 2> "$WORK/init_edge.err" || rc=$?
    if [ "$rc" -ne 0 ]; then
      echo "  INVALID: the init-order driver exited $rc" >&2
      cat "$WORK/init_edge.err" >&2
      return 2
    fi
    got="$(tr -d '\r' < "$WORK/init_edge.out" | awk '{ sub(/.*[\/\\]/, ""); sub(/\.iyi$/, ""); printf "%s%s", (NR > 1 ? " " : ""), $0 }')"
    [ "$got" = "$want" ] || { echo "    IYI_INIT_SEED=$seed: the loader runs $got"; return 1; }
  done
}
echo "  an imported module runs after the modules the files it requires import, as hosted runs it:"
if init_edge_hosted && init_edge_check; then
  echo "    unmutated: pass"
  prove_mutation "a module's ordering edges leave out the imports of the files it requires" "$LOADER_SRC" \
    '        group.each { |member| deps.concat(member.edge_imports) }' \
    '        group.each { |member| deps.concat([] of String) }' -- init_edge_check || status=1
else
  echo "    unmutated: FAIL (the initialiser order cannot prove anything)"
  status=1
fi

# One file under two spellings is loaded once, named by the first (Loader#spellings; hosted keys a loaded file by its
# expanded path): loader_spellings.iyi imports preempt_imod through an IYI_PATH entry with lib/../mods, which an import
# keeps, and then requires it by a relative path, which collapses to the same file. Run from the checkout with a
# relative root, the require's name is relative and the import's absolute: hosted joins a relative name to the working
# directory, so that is still one file.
spellings_list() {
  local rc=0 sep=:
  [ "$HOST_OS" = windows ] && sep=';'
  (cd "$REPO" && IYI_PATH="$REPO_NATIVE/bench/fixtures/preempt_paths/lib/../mods$sep$REPO_NATIVE/src" "$WORK/spellings_drv$EXE" \
    "$1") > "$WORK/spellings.out" 2> "$WORK/spellings.err" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "  INVALID: the load-list driver exited $rc" >&2
    cat "$WORK/spellings.err" >&2
    return 2
  fi
  if [ "$(grep -c 'preempt_imod\.iyi' "$WORK/spellings.out")" = 1 ] && grep -q '/preempt_paths/lib/\.\./mods/preempt_imod\.iyi' "$WORK/spellings.out"; then
    return 0
  fi
  echo "    root $1:"
  awk '{ print "    loaded: " $0 }' "$WORK/spellings.out"
  return 1
}
spellings_check() {
  local rc=0
  build_tool "$REPO/bench/selfhost_loader_if_exercise.iyi" "$WORK/spellings_drv" || return 2
  spellings_list "$REPO_NATIVE/bench/fixtures/loader_spellings.iyi" || rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  spellings_list bench/fixtures/loader_spellings.iyi
}
echo "  a file loaded under two spellings is loaded once, under the first:"
if spellings_check; then
  echo "    unmutated: pass"
  prove_mutation "a loaded file is keyed by its spelling, not its collapsed name" "$LOADER_SRC" \
    '    key = Loader.collapse(Loader.absolute(fn, @working_dir))' \
    '    key = fn' -- spellings_check || status=1
  prove_mutation "a loaded file's relative name is not joined to the working directory" "$LOADER_SRC" \
    '    key = Loader.collapse(Loader.absolute(fn, @working_dir))' \
    '    key = Loader.collapse(fn)' -- spellings_check || status=1
else
  echo "    unmutated: FAIL (the load list cannot prove anything)"
  status=1
fi

# A relative name is joined to the working directory as hosted's Dir.current reads it (hosted_working_dir): PWD when
# it is absolute and is the same file as `.`, else getcwd. loader_cwd_link imports loader_cwd_mod through an IYI_PATH
# entry and requires it by a relative path; hosted and the tool build it in one directory with one PWD, and the tool's
# program must print what hosted's prints, M E (the module's code once). Through a link to bench/fixtures with PWD
# naming the link, the import's name and the require's are one file only when the require is joined to PWD; in the
# directory itself with PWD `/` (not the working directory) or `.` (not absolute), PWD is not read. Windows has no such
# rule (hosted reads GetCurrentDirectoryW).
# cwd_run TOOL DIR PWD ENTRY: 0 when TOOL's program, built in DIR with PWD and the IYI_PATH entry ENTRY, prints what
# hosted's prints; 1 when it prints something else; 2 when a build or a run fails, or hosted's does not print M E.
cwd_run() {
  local tool="$1" dir="$2" pwd="$3" entry="$4"
  rm -f "$WORK/cwd.hosted$EXE" "$WORK/cwd.native$EXE"
  if ! (cd "$dir" && PWD="$pwd" IYI_PATH="$entry:$REPO_NATIVE/src" gate_run "$IYI" build -o "$WORK_NATIVE/cwd.hosted$EXE" loader_cwd_link.iyi) \
    > "$WORK/cwd.hosted.log" 2>&1 || ! run_fixture "$WORK/cwd.hosted$EXE" cwd.hosted || [ "$RUN_KIND" != exit ]; then
    echo "  INVALID: hosted's loader_cwd_link in $dir (PWD $pwd) did not build and run" >&2
    cat "$WORK/cwd.hosted.log" >&2
    return 2
  fi
  if [ "$(tr '\n' ' ' < "$WORK/cwd.hosted.out")" != "M E " ]; then
    echo "  INVALID: hosted's loader_cwd_link in $dir (PWD $pwd) printed $(tr '\n' ' ' < "$WORK/cwd.hosted.out")" >&2
    return 2
  fi
  if ! (cd "$dir" && PWD="$pwd" IYI_PATH="$entry:$REPO_NATIVE/src" "$tool" loader_cwd_link.iyi -o "$WORK_NATIVE/cwd.native$EXE" \
    ${DECL_TARGET[@]+"${DECL_TARGET[@]}"} --pipeline typed --prelude) > "$WORK/cwd.native.log" 2>&1; then
    echo "decisive: loader_cwd_link in $dir (PWD $pwd) refused: $(grep -v '^BUILT' "$WORK/cwd.native.log" | head -1 | cut -c1-160)"
    return 1
  fi
  run_fixture "$WORK/cwd.native$EXE" cwd.native || return 2
  [ "$RUN_KIND" = exit ] || return 2
  cmp -s "$WORK/cwd.native.out" "$WORK/cwd.hosted.out" && return 0
  echo "decisive: loader_cwd_link in $dir (PWD $pwd) prints $(tr '\n' ' ' < "$WORK/cwd.native.out")where hosted's prints M E"
  return 1
}
cwd_check() {
  cwd_run "$1" "$WORK/fxlink" "$WORK/fxlink" "$WORK/fxlink/loader_cwd_link" || return $?
  cwd_run "$1" "$REPO/bench/fixtures" / "$REPO/bench/fixtures/loader_cwd_link" || return $?
  cwd_run "$1" "$REPO/bench/fixtures" . "$REPO/bench/fixtures/loader_cwd_link"
}
cwd_mutation() {
  build_tool "$TOOL_SRC" "$WORK/cwd_tool" || return 2
  cwd_check "$WORK/cwd_tool$EXE"
}
# R-3's sentence names files as hosted does from a linked working directory: pipeline_r3_method, its root relative,
# built from a link to the checkout. Hosted expands the root against Dir.current (PWD, the link's spelling) and names
# the file that wrote the method with Dir.current as written taken off its front (Iyi.relative_filename); the port's
# TopLevelVisitor expanded_source and relative_source read hosted_working_dir. With PWD written with a trailing `/`,
# Dir.current keeps the `/`, no separator follows it in the file's name, and hosted names the file by its full path.
# r3_link TOOL TAG PWD: 0 when TOOL, run in the link with PWD, refuses pipeline_r3_method with hosted's sentence
# ($WORK/r3_link.TAG.hosted); 1 when it says another; 2 otherwise.
r3_link() {
  local rc=0
  rm -f "$WORK/r3_link$EXE"
  (cd "$WORK/repolink" && PWD="$3" "$1" bench/fixtures/pipeline_r3_method.iyi -o "$WORK_NATIVE/r3_link$EXE" --pipeline typed --prelude --probe-phase) \
    > "$WORK/r3_link.log" 2>&1 || rc=$?
  [ "$rc" -eq 1 ] && [ ! -e "$WORK/r3_link$EXE" ] || return 2
  sed -n 's/^iyi-compile-native: declarations: /Error: /p' "$WORK/r3_link.log" > "$WORK/r3_link.native"
  [ -s "$WORK/r3_link.native" ] || return 2
  cmp -s "$WORK/r3_link.native" "$WORK/r3_link.$2.hosted" && return 0
  echo "decisive: pipeline_r3_method from the link (PWD $3) is refused with: $(cut -c1-200 "$WORK/r3_link.native")"
  return 1
}
r3_link_check() {
  r3_link "$1" link "$WORK/repolink" || return $?
  r3_link "$1" slash "$WORK/repolink/"
}
r3_link_mutation() {
  build_tool "$TOOL_SRC" "$WORK/r3_link_tool" || return 2
  r3_link_check "$WORK/r3_link_tool$EXE"
}
echo "  a relative name is joined to the working directory as hosted reads it (PWD through a link):"
if [ "$HOST_OS" = windows ]; then
  host_limited "selfhost_pipeline: the PWD rule of hosted's Dir.current is posix only"
elif [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  ln -s "$REPO/bench/fixtures" "$WORK/fxlink"
  ln -s "$REPO" "$WORK/repolink"
  hs=0; hs2=0
  (cd "$WORK/repolink" && gate_run "$IYI" build -o "$WORK_NATIVE/r3_link.hosted$EXE" bench/fixtures/pipeline_r3_method.iyi) > "$WORK/r3_link.hosted.log" 2>&1 || hs=$?
  grep '^Error: ' "$WORK/r3_link.hosted.log" | head -1 > "$WORK/r3_link.link.hosted"
  (cd "$WORK/repolink" && PWD="$WORK/repolink/" gate_run "$IYI" build -o "$WORK_NATIVE/r3_link.hosted$EXE" bench/fixtures/pipeline_r3_method.iyi) > "$WORK/r3_slash.hosted.log" 2>&1 || hs2=$?
  grep '^Error: ' "$WORK/r3_slash.hosted.log" | head -1 > "$WORK/r3_link.slash.hosted"
  rc=0; cwd_check "$WORK/tool$EXE" || rc=$?
  rc3=0; r3_link_check "$WORK/tool$EXE" || rc3=$?
  if [ "$hs" -ne 1 ] || ! grep -q "^Error: <Program>#answer is bench/fixtures/pipeline_r3_method.iyi's method, .*($WORK/repolink/bench/fixtures/pipeline_r3_method.iyi:" "$WORK/r3_link.link.hosted"; then
    echo "    FAIL: hosted's R-3 sentence from the link does not name the files by the link"
    head -4 "$WORK/r3_link.hosted.log"
    status=1
  elif [ "$hs2" -ne 1 ] || ! grep -q "^Error: <Program>#answer is $WORK/repolink/bench/fixtures/pipeline_r3_method.iyi's method, " "$WORK/r3_link.slash.hosted"; then
    echo "    FAIL: hosted's R-3 sentence with PWD ending in / does not name the file by its full path"
    head -4 "$WORK/r3_slash.hosted.log"
    status=1
  elif [ "$rc" -ne 0 ] || [ "$rc3" -ne 0 ]; then
    echo "    unmutated: FAIL (loader_cwd_link rc $rc, R-3 from the link rc $rc3)"
    cat "$WORK/cwd.native.log" "$WORK/r3_link.native" 2> /dev/null | head -6
    status=1
  else
    echo "    unmutated: pass (loader_cwd_link prints M E in all three; R-3 from the link, PWD with and without a trailing /, says hosted's sentence)"
    prove_mutation "the loader joins a relative name to getcwd" "$LOADER_SRC" \
      '    @working_dir = hosted_working_dir' \
      '    @working_dir = Program.cwd' -- cwd_mutation || status=1
    prove_mutation "PWD is read when it is not the working directory" "$WORKING_DIR_SRC" \
      $'      return pwd if pwd.starts_with?(\'/\') && File.same?(pwd, ".")' \
      $'      return pwd if pwd.starts_with?(\'/\')' -- cwd_mutation || status=1
    prove_mutation "PWD is read when it is not absolute" "$WORKING_DIR_SRC" \
      $'      return pwd if pwd.starts_with?(\'/\') && File.same?(pwd, ".")' \
      '      return pwd if File.same?(pwd, ".")' -- cwd_mutation || status=1
    prove_mutation "a source file's expanded name joins it to getcwd" "$REPO/src/compiler/semantic/top_level.iyi" \
      '    expanded = Loader.collapse(Loader.absolute(filename, hosted_working_dir))' \
      '    expanded = Loader.collapse(Loader.absolute(filename, Program.cwd))' -- r3_link_mutation || status=1
    prove_mutation "a file's relative name takes getcwd off its front" "$REPO/src/compiler/semantic/top_level.iyi" \
      $'    spelled = TopLevelVisitor.host_spelling(file)\n    return spelled unless cwd = hosted_working_dir' \
      $'    spelled = TopLevelVisitor.host_spelling(file)\n    return spelled unless cwd = Program.cwd' -- r3_link_mutation || status=1
    prove_mutation "a file's relative name takes the collapsed working directory off its front" "$REPO/src/compiler/semantic/top_level.iyi" \
      $'    spelled = TopLevelVisitor.host_spelling(file)\n    return spelled unless cwd = hosted_working_dir\n    relative_to(spelled, TopLevelVisitor.host_spelling(cwd), ' \
      $'    spelled = TopLevelVisitor.host_spelling(file)\n    return spelled unless cwd = hosted_working_dir\n    relative_to(spelled, TopLevelVisitor.host_spelling(Loader.collapse(cwd)), ' -- r3_link_mutation || status=1
  fi
else
  host_limited "selfhost_pipeline: the working-directory programs run on macOS arm64 and Linux x86_64 only"
fi

# A required file's code and the modules it imports (loader_late_import): hosted runs a, then l's module x after the
# header block, then 1, l and Z: A X 1 L Z. x is imported by l, in a subdirectory, and its path is read from the entry
# file's directory, as hosted reads every import's (Program#iyi_import_root); read from l's directory it names
# loader_late_import/loader_late_import/x.iyi, which prints Y.
# late_run TOOL: 0 when TOOL's program prints what hosted's prints; 1 when it prints something else or is refused;
# 2 when a build or a run fails another way, or hosted's does not print A X 1 L Z.
late_run() {
  rm -f "$WORK/late.native$EXE"
  if ! "$1" "$REPO_NATIVE/bench/fixtures/loader_late_import.iyi" -o "$WORK_NATIVE/late.native$EXE" \
    ${DECL_TARGET[@]+"${DECL_TARGET[@]}"} --pipeline typed --prelude > "$WORK/late.native.log" 2>&1; then
    echo "decisive: loader_late_import refused: $(grep -v '^BUILT' "$WORK/late.native.log" | head -1 | cut -c1-160)"
    return 1
  fi
  run_fixture "$WORK/late.native$EXE" late.native || return 2
  [ "$RUN_KIND" = exit ] || return 2
  cmp -s "$WORK/late.native.out" "$WORK/late.hosted.out" && return 0
  echo "decisive: loader_late_import prints $(tr '\n' ' ' < "$WORK/late.native.out")where hosted's prints A X 1 L Z"
  return 1
}
late_mutation() {
  build_tool "$TOOL_SRC" "$WORK/late_tool" || return 2
  late_run "$WORK/late_tool$EXE"
}
echo "  a file required below code, and the module it imports, run where hosted runs them:"
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if ! gate_run "$IYI" build -o "$WORK_NATIVE/late.hosted$EXE" "$REPO_NATIVE/bench/fixtures/loader_late_import.iyi" > "$WORK/late.hosted.log" 2>&1 ||
     ! run_fixture "$WORK/late.hosted$EXE" late.hosted || [ "$RUN_KIND" != exit ] ||
     [ "$(tr '\n' ' ' < "$WORK/late.hosted.out")" != "A X 1 L Z " ]; then
    echo "    FAIL: hosted's loader_late_import does not print A X 1 L Z"
    cat "$WORK/late.hosted.log" "$WORK/late.hosted.out" 2> /dev/null | head -6
    status=1
  elif late_run "$WORK/tool$EXE"; then
    echo "    unmutated: pass (A X 1 L Z, as hosted)"
    prove_mutation "an import's path is read from the directory of the file that writes it" "$LOADER_SRC" \
      '    relative = inside_package ? nil : @project_root' \
      '    relative = inside_package ? nil : Loader.dirname(@import_stack.last)' -- late_mutation || status=1
    prove_mutation "only the entry's imports run as initialisers" "$LOADER_SRC" \
      $'    modules.each do |info|\n      info.user_imports.each { |fn| imported[fn] = true }' \
      $'    modules[modules.size - 1, 1].each do |info|\n      info.user_imports.each { |fn| imported[fn] = true }' -- late_mutation || status=1
  else
    echo "    unmutated: FAIL"
    cat "$WORK/late.native.log" "$WORK/late.native.out" 2> /dev/null | head -6
    status=1
  fi
else
  host_limited "selfhost_pipeline: loader_late_import runs on macOS arm64 and Linux x86_64 only"
fi

# A single-file build names its root as resolve does: collapsed, as hosted expands the root.
single_check() {
  local rc=0 got
  build_tool "$REPO/bench/selfhost_loader_if_exercise.iyi" "$WORK/single_drv" || return 2
  "$WORK/single_drv$EXE" --single "$REPO_NATIVE/bench/fixtures/./preempt_paths/../loader_spellings.iyi" > "$WORK/single.out" 2> "$WORK/single.err" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "  INVALID: the single-file driver exited $rc" >&2
    cat "$WORK/single.err" >&2
    return 2
  fi
  got="$(tr -d '\r' < "$WORK/single.out" | tr '\\' '/')"
  [ "$got" = "$(printf '%s' "$REPO_NATIVE/bench/fixtures/loader_spellings.iyi" | tr '\\' '/')" ] && return 0
  echo "    the single-file root is named $got"
  return 1
}
echo "  a single-file build collapses its root's . and ..:"
if single_check; then
  echo "    unmutated: pass"
  prove_mutation "a single-file root keeps its . and .." "$LOADER_SRC" \
    '    cleaned_root = Loader.collapse(Loader.clean_path(root_file))
    BuildInputs.observe(cleaned_root)' \
    '    cleaned_root = Loader.clean_path(root_file)
    BuildInputs.observe(cleaned_root)' -- single_check || status=1
else
  echo "    unmutated: FAIL (the single-file root cannot prove anything)"
  status=1
fi

# The same entry must run the selected branch through declarations, lowering and the linker.
pipeline_loader_if_check() {
  local rc=0
  build_tool "$TOOL_SRC" "$WORK/loader_pipeline_tool" || return 2
  rm -f "$WORK/loader_entry$EXE"
  if ! gate_run "$WORK/loader_pipeline_tool$EXE" "$REPO_NATIVE/bench/fixtures/loader_if_entry.iyi" -o "$WORK_NATIVE/loader_entry$EXE" --pipeline typed > "$WORK/loader_entry.build" 2>&1; then
    echo "  INVALID: loader entry did not compile" >&2
    cat "$WORK/loader_entry.build" >&2
    return 2
  fi
  [ -f "$WORK/loader_entry$EXE" ] || { echo "  INVALID: loader entry was not written" >&2; return 2; }
  [ "$CAN_RUN_MACHO" -eq 1 ] || return 0
  codesign -v --strict "$WORK/loader_entry$EXE" > /dev/null 2>&1 || { echo "  INVALID: loader entry signature" >&2; return 2; }
  run_fixture "$WORK/loader_entry$EXE" loader_entry.run || return 2
  if [ "$RUN_KIND" != exit ] || grep -Eqi 'panic|segmentation fault|abort trap' "$WORK/loader_entry.run.out" "$WORK/loader_entry.run.err"; then
    echo "  INVALID: loader entry terminated by $RUN_KIND $RUN_STATUS or panicked" >&2
    cat "$WORK/loader_entry.run.out" "$WORK/loader_entry.run.err" >&2
    return 2
  fi
  rc="$RUN_STATUS"
  [ "$rc" -eq 2 ] && [ "$(awk '1' "$WORK/loader_entry.run.out")" = "b" ]
}
echo "  the selected loader branch compiles through the typed pipeline:"
if pipeline_loader_if_check; then
  echo "    unmutated: pass"
  if [ "$CAN_RUN_MACHO" -eq 1 ]; then
    prove_mutation "post-splice runtime code is dropped" "$COMPILER_SRC" \
      'Loader.run_order(resolved, runtime_by_unit, top_level, placed, release)' 'Loader.run_order(resolved, runtime_by_unit, [] of ASTNode, placed, release)' -- pipeline_loader_if_check || status=1
  else
    host_limited "selfhost_pipeline: post-splice runtime mutation requires macOS arm64"
  fi
else
  echo "    unmutated: FAIL"
  status=1
fi

# A macro site whose expansion fails is refused where it is typed, as hosted raises there (section 4i's broken
# copies: a statement-level `{{ foo }}` whose value nothing reads, a top-level `{% raise %}`).
# macro_statement_mutation_check STEM [SENTENCE]: 0 when the tool rebuilt from the patched source refuses
# bench/fixtures/STEM.iyi with hosted's sentence (default "undefined macro variable 'foo'") and writes nothing, 1 when
# it writes the executable or the lowering refuses the site it was handed unexpanded, 2 otherwise.
macro_statement_mutation_check() {
  local stem="$1" sentence="${2:-undefined macro variable 'foo'}" rc=0
  build_tool "$TOOL_SRC" "$WORK/macro_statement_tool" || return 2
  rm -f "$WORK/macro_statement_mut$EXE"
  gate_run "$WORK/macro_statement_tool$EXE" "$REPO_NATIVE/bench/fixtures/$stem.iyi" \
    -o "$WORK_NATIVE/macro_statement_mut$EXE" --pipeline typed --prelude --probe-phase > "$WORK/macro_statement_mut.log" 2>&1 || rc=$?
  if [ -e "$WORK/macro_statement_mut$EXE" ]; then
    echo "decisive: $stem is built"
    return 1
  fi
  if [ "$rc" -eq 1 ] && grep -Fq -- "$sentence" "$WORK/macro_statement_mut.log"; then
    return 0
  fi
  if [ "$rc" -eq 1 ] && grep -Fq "visit(an unexpanded MacroExpression after body typing)" "$WORK/macro_statement_mut.log"; then
    echo "decisive: $stem is refused by the lowering, not with hosted's sentence"
    return 1
  fi
  cat "$WORK/macro_statement_mut.log"
  return 2
}
# A def body's site is expanded again by the body typer, which refuses it there; left untyped instead, the lowering
# meets it unexpanded.
prove_mutation_all "a macro site whose expansion fails is left untyped" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    refuse(node, ErrorTelling.on? ? reason : "macro control expansion: #{reason}")' \
  '    untyped(node, "macro control expansion: #{reason}")' -- macro_statement_mutation_check pipeline_macro_def_statement_broken || status=1
# A top-level site the declarations pass refused is refused by name before the top-level code is extracted
# (compiler.iyi), with the pass's reason, hosted's sentence; let through, it is sorted as a declaration
# (Compiler.extract_declarations drops macro nodes), the body typer never sees it and the program builds.
prove_mutation "a top-level macro site the declarations pass refused is dropped" "$REPO/src/compiler/compiler.iyi" \
  '            if reason = site.reason' \
  '            if reason = nil' -- macro_statement_mutation_check pipeline_macro_statement_broken || status=1
# The same refusal holds a top-level `{% raise "boom" %}` (pipeline_macro_raise_broken): dropped, the program builds.
prove_mutation "a top-level macro raise the declarations pass refused is dropped" "$REPO/src/compiler/compiler.iyi" \
  '            if reason = site.reason' \
  '            if reason = nil' -- macro_statement_mutation_check pipeline_macro_raise_broken boom || status=1

# A macro reads a declared type's path as a TypeNode and a constant's as its value wherever it is expanded
# (pipeline_macro_type_path, which hosted runs). type_path_mutation_check: 0 when the tool rebuilt from the patched
# source builds the fixture, 1 when it refuses it (an "undefined constant" for a path the mutant no longer reads, or
# a site the mutant leaves unexpanded refused later), 2 when it fails otherwise.
type_path_mutation_check() {
  local rc=0
  build_tool "$TOOL_SRC" "$WORK/type_path_tool" || return 2
  rm -f "$WORK/type_path_mut$EXE"
  gate_run "$WORK/type_path_tool$EXE" "$REPO_NATIVE/bench/fixtures/pipeline_macro_type_path.iyi" \
    -o "$WORK_NATIVE/type_path_mut$EXE" --pipeline typed --prelude --probe-phase > "$WORK/type_path_mut.log" 2>&1 || rc=$?
  [ -e "$WORK/type_path_mut$EXE" ] && return 0
  if [ "$rc" -eq 1 ] && grep -Eq "panic: |^iyi-compile-native: " "$WORK/type_path_mut.log"; then
    echo "decisive: pipeline_macro_type_path is refused: $(grep -E "panic: |^iyi-compile-native: " "$WORK/type_path_mut.log" | head -1 | cut -c1-140)"
    return 1
  fi
  cat "$WORK/type_path_mut.log"
  return 2
}
prove_mutation "a macro path naming a type is not a TypeNode" "$REPO/src/compiler/semantic/top_level.iyi" \
  '      elsif found.is_a?(ModuleType)' \
  '      elsif false' -- type_path_mutation_check || status=1
prove_mutation "a top-level site reads no path" "$REPO/src/compiler/semantic/top_level.iyi" \
  '@current_type.macro_name_facts, false, lookup, self)' \
  '@current_type.macro_name_facts, false, nil, self)' -- type_path_mutation_check || status=1
prove_mutation "a macro expanded by the declarations pass reads no path" "$REPO/src/compiler/semantic/top_level.iyi" \
  'expanded_ast = engine.expand_or_failure(a_macro.as(Macro), node, @program.normalizer, lookup, ' \
  'expanded_ast = engine.expand_or_failure(a_macro.as(Macro), node, @program.normalizer, nil, ' -- type_path_mutation_check || status=1
prove_mutation "a macro expanded by the body typer reads no path" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'engine.expand_or_failure(a_macro.as(Macro), node, @program.normalizer, lookup, ' \
  'engine.expand_or_failure(a_macro.as(Macro), node, @program.normalizer, nil, ' -- type_path_mutation_check || status=1
# A def body's sites, its constants' value sites included, are spliced without a lookup: one that names a path fails
# there and stays, and the body typer's visit expands it with the lookup this mutation removes.
prove_mutation_all "a site the body typer expands reads no path" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'def_inline_bindings, def_inline_facts, def_inline_path_lookup, @current_def, macro_current_def)' \
  'def_inline_bindings, def_inline_facts, nil, @current_def, macro_current_def)' -- type_path_mutation_check || status=1

# A file that is one macro site (pipeline_macro_lone_if, pipeline_macro_lone_for) is wrapped so the declarations pass
# splices it in place. Unwrapped, the `if` branch's text is sorted as runtime code ("BUG: node has no type") and the
# `for` is dropped, so its broken copy builds. lone_site_mutation_check: 0 when the tool rebuilt from the patched
# source refuses both broken copies with hosted's sentence, 1 when it builds either or refuses either otherwise
# with the untyped text, 2 for anything else.
lone_site_mutation_check() {
  local stem rc caught=0
  build_tool "$TOOL_SRC" "$WORK/lone_site_tool" || return 2
  for stem in pipeline_macro_lone_if_broken pipeline_macro_lone_for_broken; do
    rc=0
    rm -f "$WORK/lone_site_mut$EXE"
    gate_run "$WORK/lone_site_tool$EXE" "$REPO_NATIVE/bench/fixtures/$stem.iyi" \
      -o "$WORK_NATIVE/lone_site_mut$EXE" --pipeline typed --prelude --probe-phase > "$WORK/lone_site_mut.log" 2>&1 || rc=$?
    if [ -e "$WORK/lone_site_mut$EXE" ]; then
      echo "decisive: $stem is built"
      caught=1
    elif [ "$rc" -eq 1 ] && grep -Fq "BUG: node has no type" "$WORK/lone_site_mut.log"; then
      echo "decisive: $stem is refused as an untyped node, not with hosted's sentence"
      caught=1
    elif [ "$rc" -ne 1 ] || ! grep -Fq "undefined method 'nope' for String" "$WORK/lone_site_mut.log"; then
      cat "$WORK/lone_site_mut.log"
      return 2
    fi
  done
  [ "$caught" -eq 1 ] && return 1
  return 0
}
prove_mutation "a file that is one macro site is not wrapped for the declarations pass" "$REPO/src/compiler/compiler.iyi" \
  '      if ast.is_a?(MacroIf) || ast.is_a?(MacroFor) || ast.is_a?(MacroExpression)' \
  '      if false' -- lone_site_mutation_check || status=1

# visit(Expressions) types the statements after a declaration a later write widens again, in passes. The normalizer
# drops an unrestricted `&` the body never names, so a yielding def has no block parameter and, as in hosted, no
# instance of it is cached: without the key def_instance_key gives such a call while a pass settles, every pass types
# every call again, and a chain of them doubles per level. pipeline_declared_chain has six chain shapes of 24 levels,
# sem_expr_declared_chain six of 20 (the semantic gate times them in its driver, which does not normalize); the tool
# types each for less than the work of 4,000 assignments, and over the bound when each level is typed twice per pass.
DECLARED_CHAIN_TIMES=10
# declared_chain_time_check TOOL: 1 when TOOL does not type a declared chain within the bound, 2 when it refuses one.
declared_chain_time_check() {
  local fixture rc
  for fixture in pipeline_declared_chain sem_expr_declared_chain; do
    rc=0
    work_as_lines "$1" "$DECLARED_CHAIN_TIMES" "$fixture" -O0 || rc=$?
    if [ "$rc" -eq 1 ]; then
      echo "decisive: $fixture.iyi did more than $DECLARED_CHAIN_TIMES times the work of 4,000 assignments"
      return 1
    fi
    if [ "$rc" -ne 0 ] || [ "$(cat "$WORK/as_lines.status")" != 0 ]; then
      echo "  $fixture.iyi: refused (exit $(cat "$WORK/as_lines.status"))"
      cat "$WORK/as_lines.out" "$WORK/as_lines.err"
      return 2
    fi
    echo "    $fixture: $WORK_TIMES times the work of 4,000 assignments"
  done
  return 0
}
declared_chain_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/declared_chain_tool" || return 2
  declared_chain_time_check "$WORK/declared_chain_tool$EXE"
}
echo "  the declared chains are typed for at most $DECLARED_CHAIN_TIMES times the work of 4,000 assignments:"
if declared_chain_time_check "$WORK/tool$EXE"; then
  echo "    unmutated: pass"
  prove_mutation "a yielding def's call is not keyed while a pass settles" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      return nil if @settle_depth == 0' '      return nil' -- declared_chain_mutation_check || status=1
else
  echo "    unmutated: FAIL"
  status=1
fi

# Typing stays linear in how deep calls nest, over more shapes than the two chains and by the bodies typed, not by a time.
typed_defs_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/typed_defs_tool" || return 2
  python3 "$REPO/bench/lib/typed_defs.py" "$WORK_NATIVE/typed_defs_tool$EXE" "$WORK_NATIVE"
}
echo "  the def bodies typed grow with the depth of the calls, not with its power:"
if python3 "$REPO/bench/lib/typed_defs.py" "$WORK_NATIVE/tool$EXE" "$WORK_NATIVE"; then
  echo "    unmutated: pass"
  prove_mutation "a pass that takes no other entry's typings types every call again" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        LateInstances.take_noted if latest.late_noted' '        return nil if @settle_depth > 0' -- typed_defs_mutation_check || status=1
  prove_mutation "a call keeps every write its typing made, not one of each place" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        if place = names[undo.name]?' '        if place = nil.as(Int32?)' -- typed_defs_mutation_check || status=1
else
  echo "    unmutated: FAIL"
  status=1
fi

echo "== 4i-d. A loop's refusal met before its variables widen"
# Hosted types a loop body once, at the types before the loop, and widens through bindings, raising the first
# error an intermediate type meets. The port types the body in passes until the types settle; a refusal from a
# pass it discards is kept and raised when the loop settles. Section 4i runs pipeline_loop_refusal (shapes the
# narrow types satisfy, which hosted builds) and refuses pipeline_loop_refusal_broken; the copies below move the
# return into an `until`, a `loop do`, an inner loop the outer one widens, and an inner loop that widens itself.
LOOP_REFUSAL="method ::f must return Array(Int32 | String) but it is returning Array(Int32)"
# loop_port_refuses TOOL STEM: 0 when TOOL refuses bench/fixtures/STEM.iyi with LOOP_REFUSAL and writes nothing, 1
# when it builds it or refuses it in other words, 2 when it could not be run.
loop_port_refuses() {
  local rc=0
  rm -f "$WORK/$2.loop$EXE"
  "$1" "$REPO_NATIVE/bench/fixtures/$2.iyi" -o "$WORK_NATIVE/$2.loop$EXE" --pipeline typed --prelude --probe-phase \
    > "$WORK/$2.loop.log" 2>&1 || rc=$?
  [ "$rc" -eq 1 ] && [ ! -e "$WORK/$2.loop$EXE" ] && grep -Fq -- "$LOOP_REFUSAL" "$WORK/$2.loop.log" && return 0
  if [ "$rc" -eq 0 ] || [ "$rc" -eq 1 ]; then
    echo "decisive: $2 is not refused with: $LOOP_REFUSAL"
    return 1
  fi
  cat "$WORK/$2.loop.log"
  return 2
}
for bad in pipeline_loop_refusal_until_broken pipeline_loop_refusal_block_broken \
           pipeline_loop_refusal_nested_broken pipeline_loop_refusal_inner_broken; do
  gate_run "$IYI" build -o "$WORK_NATIVE/$bad.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$bad.iyi" > "$WORK/$bad.hosted" 2>&1; hs=$?
  if [ "$hs" -eq 1 ] && grep -Fq -- "$LOOP_REFUSAL" "$WORK/$bad.hosted" &&
     loop_port_refuses "$WORK/tool$EXE" "$bad" > "$WORK/$bad.port" 2>&1; then
    echo "  $bad refused by hosted and native: $LOOP_REFUSAL"
  else
    echo "  FAIL: $bad was not refused by both compilers with '$LOOP_REFUSAL'"
    echo "  hosted (exit $hs):"; head -8 "$WORK/$bad.hosted"
    echo "  native:"; head -8 "$WORK/$bad.port" "$WORK/$bad.loop.log"
    status=1
  fi
done
# loop_refusal_mutation_check: 0 when the tool rebuilt from the patched source refuses each while-loop broken copy
# with hosted's sentence, 1 when it builds one of them, 2 otherwise.
loop_refusal_mutation_check() {
  local bad rc caught=0
  build_tool "$TOOL_SRC" "$WORK/loop_refusal_tool" || return 2
  for bad in pipeline_loop_refusal_broken pipeline_loop_refusal_nested_broken pipeline_loop_refusal_inner_broken; do
    rc=0
    loop_port_refuses "$WORK/loop_refusal_tool$EXE" "$bad" || rc=$?
    [ "$rc" -eq 2 ] && return 2
    [ "$rc" -eq 1 ] && caught=1
  done
  [ "$caught" -eq 1 ] && return 1
  return 0
}
prove_mutation "a while loop drops the refusals of the passes it discards" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        earlier_refusals << r unless earlier_refusals.any? { |e| e.node.node_id == r.node.node_id && e.reason == r.reason }' \
  '        nil' -- loop_refusal_mutation_check || status=1

# decl_path_crash_mutation_check FIXTURE TEXT: 1 when the tool rebuilt from the patched source stops on FIXTURE with a BUG
# that carries TEXT (a body left untyped, a pending include missing: the pipeline's own check of itself, which
# closure_run_refusal_check does not take for a refusal), 0 when it builds the fixture and runs it as hosted's, 2
# otherwise.
decl_path_crash_mutation_check() {
  build_tool "$TOOL_SRC" "$WORK/decl_path_tool" || return 2
  local rc=0
  closure_run_check "$WORK/decl_path_tool$EXE" "$1" 2> "$WORK/decl_path.mutant.err" || rc=$?
  if [ "$rc" -eq 2 ] && grep -q '^  INVALID: the typed pipeline did not build' "$WORK/decl_path.mutant.err" &&
     grep -Fq -- "$2" "$WORK/$1.runcheck.log"; then
    echo "  $1: the mutant stops on: $2"
    return 1
  fi
  cat "$WORK/decl_path.mutant.err" >&2
  return "$rc"
}
echo "== 4n. A declaration's path prefix"
# `class Inner::Extra` is declared in the type its prefix names, found as hosted's lookup_type_def_name_creating_modules
# finds it (top_level_visitor.cr 3284-3314, path_lookup.cr lookup_path_item without the namespaces): the current type's
# own types, its own name, its ancestors (the superclass chain, the included modules, a generic superclass through its
# generic), the file's imports; a later name in the type before it; a name no type holds is made a module. The port
# looked the prefix up in the current type's own types only, so `class Inner::Extra` under `class Derived < Base` made
# Derived::Inner and the declaration never reached Base::Inner (pipeline_decl_path_prefix, which hosted runs). Each
# mutation below puts one rule of the lookup back to the old reading, and the pipeline refuses the fixture.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for decl_path_fixture in pipeline_decl_path_prefix pipeline_decl_path_macro_site pipeline_decl_path_ancestors; do
    if closure_run_check "$WORK/tool$EXE" "$decl_path_fixture"; then
      echo "  $decl_path_fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$decl_path_fixture.runcheck.typed.out")"
    else
      echo "  FAIL: $decl_path_fixture does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "the ancestors of the current type are not searched for a prefix" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      if match = lookup_type_def_path_item(parent, name, false, include_private, false, memo)' \
    $'      next if true\n      if match = lookup_type_def_path_item(parent, name, false, include_private, false, memo)' -- \
    closure_run_refusal_check pipeline_decl_path_prefix || status=1
  prove_mutation "a prefix is searched one ancestor level only" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      if match = lookup_type_def_path_item(parent, name, false, include_private, false, memo)' \
    '      if match = (parent.is_a?(NamedType) ? parent.as(NamedType).lookup_type(name) : nil)' -- \
    closure_run_refusal_check pipeline_decl_path_prefix || status=1
  prove_mutation "a prefix does not find the current type's own name" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    if lookup_self && !scope.is_a?(SemanticProgram) && scope.name == name' \
    '    if false && lookup_self && !scope.is_a?(SemanticProgram) && scope.name == name' -- \
    closure_run_refusal_check pipeline_decl_path_prefix || status=1
  prove_mutation "a prefix is searched in the namespaces around the type" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'    imports ? imported_type?(name) : nil\n  end' \
    $'    if ns = scope.namespace\n      if match = lookup_type_def_path_item(ns, name, false, include_private, false)\n        return match\n      end\n    end\n    imports ? imported_type?(name) : nil\n  end' -- \
    closure_run_refusal_check pipeline_decl_path_prefix || status=1
  prove_mutation "a private type is not found as the first name of a prefix" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'      return nil if found.private? && !include_private\n      return imports' \
    $'      return nil if found.private?\n      return imports' -- \
    closure_run_refusal_check pipeline_decl_path_prefix || status=1
  prove_mutation "a private type is found as a later name of a prefix" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      item = lookup_type_def_path_item(curr, prefix.names[i], first, first, first && imports)' \
    '      item = lookup_type_def_path_item(curr, prefix.names[i], first, true, first && imports)' -- \
    closure_run_refusal_check pipeline_decl_path_prefix || status=1
  prove_mutation "the loop that makes the missing modules finds the first name's own name" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        found = @program.lookup_type_def_path_item(base_type, name, false, true, i == 0 && imports)' \
    '        found = @program.lookup_type_def_path_item(base_type, name, i == 0, true, i == 0 && imports)' -- \
    closure_run_refusal_check pipeline_decl_path_prefix || status=1
  prove_mutation "a type variable of a generic is a name a prefix finds" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'    if vars = scope.generic_type_vars\n      return nil if vars.includes?(name)\n    end\n    if found = scope.is_a?(SemanticProgram)' \
    '    if found = scope.is_a?(SemanticProgram)' -- \
    closure_run_refusal_check pipeline_decl_path_prefix || status=1
  prove_mutation "an alias in a prefix is not followed" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'    if owner.is_a?(AliasType)\n      aliased = remove_alias_if_simple(owner)' \
    $'    if false && owner.is_a?(AliasType)\n      aliased = remove_alias_if_simple(owner)' -- \
    closure_run_refusal_check pipeline_decl_path_prefix || status=1
  prove_mutation "an alias that is the whole prefix is not removed" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    target = @program.remove_alias_if_simple(target.as(Type)) if target' \
    '    target = target ? target.as(Type) : nil' -- \
    closure_run_refusal_check pipeline_decl_path_prefix || status=1
  prove_mutation "a class body is typed in the type its name looks up to from where it is written" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'    t = declared_scope(node.name, @current_type)\n    return refuse(node, "the class #{node.name} names no declared type where it is typed") if t.nil?\n    # Unit assembly uses' \
    $'    t = @program.lookup_type_path_any?(node.name, @current_type)\n    # Unit assembly uses' -- \
    decl_path_crash_mutation_check pipeline_decl_path_prefix 'BUG: the analysed program has no type for the call to puts' || status=1
  prove_mutation "a generic superclass's types are not found through a later name of a path" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'      holder = parent.generic_base || parent\n      if holder.is_a?(ModuleType)\n        scope = holder.as(ModuleType)' \
    $'      holder = parent\n      if holder.is_a?(ModuleType)\n        scope = holder.as(ModuleType)' -- \
    closure_run_refusal_check pipeline_decl_path_prefix || status=1
  prove_mutation "a first name is not looked up through the ancestors" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        found = lookup_path_item_in_parents(scope, first_name)' \
    '        found = own ? nil : lookup_path_item_in_parents(scope, first_name)' -- \
    closure_run_refusal_check pipeline_decl_path_prefix || status=1
  prove_mutation "a generic superclass's types are not found by a type restriction" "$REPO/src/compiler/types/lookup.iyi" \
    $'      holder = parent.generic_base || parent\n      if holder.is_a?(ModuleType)\n        vars = holder.as(ModuleType).generic_type_vars' \
    $'      holder = parent\n      if holder.is_a?(ModuleType)\n        vars = holder.as(ModuleType).generic_type_vars' -- \
    closure_run_refusal_check pipeline_decl_path_prefix || status=1
  # The declaration's own lookup, made again where no note was made (declared_scope): without it the definitions of the
  # imported files, a site's expansion among them, name no declared type and the typed pipeline refuses the program.
  prove_mutation "a definition the declarations pass noted no type of is not looked up where it is met" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    @program.declared_scopes[name]? || @program.declared_type_of?(name, owner)' \
    '    @program.declared_scopes[name]?' -- \
    closure_run_refusal_check pipeline_decl_path_macro_site || status=1
  prove_mutation "the prefix of an enum's wrapper is not looked up where the wrapper is met" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'      scope = lookup_type_def_path(prefix, base)\n      scope = remove_alias_if_simple(scope.as(Type)) if scope\n    end\n    return nil unless scope.is_a?(ModuleType)' \
    $'      scope = nil\n    end\n    return nil unless scope.is_a?(ModuleType)' -- \
    closure_run_refusal_check pipeline_decl_path_prefix || status=1
  prove_mutation "the wrapper the compiler makes of an enum under a prefix names a type where it is typed" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    if path.names.size == 1 && path.names[0].includes?("::")' \
    '    if false && path.names.size == 1 && path.names[0].includes?("::")' -- \
    closure_run_refusal_check pipeline_decl_path_prefix || status=1
  prove_mutation "a type variable of a generic parent is no name to a prefix" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'        if written && index\n          if solved = generic_parent_argument(scope, written, index)\n            return solved\n          end\n        end\n        next' \
    '        next' -- \
    closure_run_refusal_check pipeline_decl_path_ancestors || status=1
  prove_mutation "a type variable of a parent's generic parent is the parent's parameter, not the argument written for it" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        if held && written && match.is_a?(TypeParameterType)' \
    '        if false && held && written && match.is_a?(TypeParameterType)' -- \
    closure_run_refusal_check pipeline_decl_path_ancestors || status=1
  prove_mutation "a module an include repeats moves to the front of the ancestors" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    return nil if @parents.any? { |parent| parent.object_id == mod.object_id }' \
    '    return nil if false && @parents.any? { |parent| parent.object_id == mod.object_id }' -- \
    closure_run_refusal_check pipeline_decl_path_ancestors || status=1
  prove_mutation "a name is not looked up in the ancestors of the namespaces around the type" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        found = lookup_path_item_in_parents(scope, first_name)' \
    '        found = own ? lookup_path_item_in_parents(scope, first_name) : nil' -- \
    closure_run_mutation_check pipeline_decl_path_ancestors || status=1
  prove_mutation "a generic parent's answer in its own parameters is not the instance's argument (type position)" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'          if match.is_a?(TypeParameterType) && parent.generic_base\n            if solved = parent.type_var?(match.as(TypeParameterType).name)\n              return solved' \
    $'          if false && match.is_a?(TypeParameterType) && parent.generic_base\n            if solved = parent.type_var?(match.as(TypeParameterType).name)\n              return solved' -- \
    closure_run_refusal_check pipeline_decl_path_ancestors || status=1
  prove_mutation "a generic parent's answer in its own parameters is not the instance's argument (restriction)" "$REPO/src/compiler/types/lookup.iyi" \
    $'          if match.is_a?(TypeParameterType) && parent.generic_base\n            if solved = parent.type_var?(match.as(TypeParameterType).name)\n              return solved' \
    $'          if false && match.is_a?(TypeParameterType) && parent.generic_base\n            if solved = parent.type_var?(match.as(TypeParameterType).name)\n              return solved' -- \
    closure_run_refusal_check pipeline_decl_path_ancestors || status=1
  prove_mutation "a scope a superclass argument is looked up in is the subclass" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        return cls.superclass_scope || owner if node.object_id == written.object_id' \
    '        return owner if node.object_id == written.object_id' -- \
    closure_run_refusal_check pipeline_decl_path_ancestors || status=1
  prove_mutation "a scope the argument of an include that names no path is looked up in is the type" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'    owner.namespace || owner\n  end' \
    $'    owner\n  end' -- \
    after_typing_mutation_check pipeline_include_argument_later_broken "undefined constant Foo" || status=1
  prove_mutation "an instance of a generic is the generic a type already includes" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'    unless mod.is_a?(GenericModuleType) || mod.is_a?(GenericTraitType)\n      return nil if @parents.any? { |parent| parent.object_id == mod.object_id }\n    end' \
    '    return nil if @parents.any? { |parent| parent.object_id == mod.object_id }' -- \
    decl_path_crash_mutation_check pipeline_decl_path_ancestors 'BUG: pending generic include is missing from Twice' || status=1
  prove_mutation "an instance of a generic a type includes again moves to the front of the ancestors" "$REPO/src/compiler/semantic/top_level.iyi" \
    'if generic && (repeated = @program.repeated_generic_include?' 'if false && generic && (repeated = @program.repeated_generic_include?' -- \
    closure_run_refusal_check pipeline_decl_path_ancestors || status=1
  prove_mutation "a generic superclass's argument is looked up in the subclass when its instance is made" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        args = node.type_vars.map { |arg| remove_alias_if_simple(parent_argument_type?(arg, owner, node, entry) || lookup_type_node(arg, parent_argument_scope(arg, owner, node))) }' \
    '        args = node.type_vars.map { |arg| remove_alias_if_simple(lookup_type_node(arg, owner)) }' -- \
    closure_run_mutation_check pipeline_decl_path_ancestors || status=1
  prove_mutation "an include's argument is not looked up in the ancestors the type had at the include" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      entry.ancestors.each do |ancestor|' \
    '      ([] of Type).each do |ancestor|' -- \
    closure_run_refusal_check pipeline_decl_path_ancestors || status=1
  prove_mutation "an include's argument names a type the including type declares after the include" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    if (vars && vars.includes?(first)) || entry.own_names.includes?(first)' \
    '    if (vars && vars.includes?(first)) || owner.types.has_key?(first)' -- \
    after_typing_mutation_check pipeline_include_argument_plain_later_broken "undefined constant Foo" || status=1
  prove_mutation "the first of two instances of one generic answers for it" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'    @pending_generic_includes.reversed.each do |entry|\n      return entry.node if entry.owner.object_id == type.object_id' \
    $'    @pending_generic_includes.each do |entry|\n      return entry.node if entry.owner.object_id == type.object_id' -- \
    closure_run_refusal_check pipeline_decl_path_ancestors || status=1
  prove_mutation "an instance written the same twice is the same instance, whatever its names are" "$REPO/src/compiler/semantic/top_level.iyi" \
    '          same = false unless now && before && now.macro_same?(before)' \
    '          same = false unless argument.to_s == other.to_s' -- \
    closure_run_refusal_check pipeline_decl_path_ancestors || status=1
  prove_mutation "an include's argument is looked up in the namespace when its instance is made" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        args = node.type_vars.map { |arg| remove_alias_if_simple(parent_argument_type?(arg, owner, node, entry) || lookup_type_node(arg, parent_argument_scope(arg, owner, node))) }' \
    '        args = node.type_vars.map { |arg| remove_alias_if_simple(lookup_type_node(arg, parent_argument_scope(arg, owner, node))) }' -- \
    closure_run_mutation_check pipeline_decl_path_ancestors || status=1
  prove_mutation "a generic subclass's argument that names no parameter of it is looked up in the subclass" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      return owner unless argument.is_a?(Path) && !argument.as(Path).global && !vars.includes?(argument.as(Path).names[0])' \
    '      return owner' -- \
    closure_run_refusal_check pipeline_decl_path_ancestors || status=1
  prove_mutation "an alias of a generic instance is a namespace a prefix declares in" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    if target.is_a?(AliasType) && @program.alias_of_generic_instance?(target.as(AliasType))' \
    '    if false && target.is_a?(AliasType) && @program.alias_of_generic_instance?(target.as(AliasType))' -- \
    after_typing_mutation_check pipeline_decl_path_alias_instance_broken "Real(Int32) can't be used as a namespace" || status=1
  prove_mutation "a class variable without an initializer in a class an inline macro site declares is not read" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        if (cvar.initializer.nil? || @program.nested_only_class_vars.includes?("#{cls.full_name} #{cvar.name}"))' \
    '        if (@program.nested_only_class_vars.includes?("#{cls.full_name} #{cvar.name}"))' -- \
    after_typing_mutation_check pipeline_decl_path_site_cvar_broken "class variable '@@cv' of Sub::A is not nilable (it's Int32) so it must have an initializer" || status=1
else
  host_limited "selfhost_pipeline: pipeline_decl_path_prefix's run check needs a host that runs the programs it builds"
fi
echo "== 4o. A name in a body is looked up through the ancestors around it"
# Hosted looks a type name up in Type#lookup_path_item: the type's own types, its own name, its ancestors (each through its
# own), then the same at each namespace around it, outward (path_lookup.cr 118-176). The port took a namespace's own types
# only, so `Marker` in `class Base < Up; class Slot` bound the top-level Marker where hosted binds `Up::Marker` (and a
# parent's parent was not searched). A module a type includes again keeps its place among the ancestors (types.cr
# ModuleType#include). A generic instance among the ancestors answers with its generic's types, for a body and for a type
# restriction. pipeline_lookup_ancestors prints each lookup's answer, which hosted runs. The names a file imports are looked
# up where hosted keeps them, after the types and ancestors between the code and the program or the unit module
# (pipeline_lookup_imports): the port looked an import up before any namespace around the code. A generic class written as a
# superclass with no type arguments is refused (pipeline_bare_generic_superclass_broken). Each mutation puts one rule back.
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for lookup_fixture in pipeline_lookup_ancestors pipeline_lookup_imports; do
    if closure_run_check "$WORK/tool$EXE" "$lookup_fixture"; then
      echo "  $lookup_fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$lookup_fixture.runcheck.typed.out")"
    else
      echo "  FAIL: $lookup_fixture does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a file's imports are looked up before the namespaces around the code, for a body" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'      if found.nil? && hosts\n' \
    $'      if found.nil?\n' -- \
    closure_run_refusal_check pipeline_lookup_imports || status=1
  prove_mutation "a file's imports are looked up before the namespaces around the code, for a type restriction" "$REPO/src/compiler/types/lookup.iyi" \
    $'      elsif hosts\n' \
    $'      elsif true\n' -- \
    closure_run_refusal_check pipeline_lookup_imports || status=1
  prove_mutation "a unit module does not keep the imports of its file" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      hosts = scope.is_a?(SemanticProgram) || scope.iyi_unit' \
    '      hosts = scope.is_a?(SemanticProgram)' -- \
    closure_run_refusal_check pipeline_lookup_imports || status=1
  prove_mutation "the ancestors of the namespaces around a type are not searched" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        found = lookup_path_item_in_parents(scope, first_name)' \
    '        found = own ? lookup_path_item_in_parents(scope, first_name) : nil' -- \
    closure_run_refusal_check pipeline_lookup_ancestors || status=1
  prove_mutation "the ancestors of the type itself are not searched for a first name" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        found = lookup_path_item_in_parents(scope, first_name)' \
    '        found = own ? nil : lookup_path_item_in_parents(scope, first_name)' -- \
    closure_run_refusal_check pipeline_lookup_ancestors || status=1
  prove_mutation "an ancestor's own ancestors are not searched" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        if match = lookup_path_item_in_parents(scope, name, memo)' \
    '        if false && (match = lookup_path_item_in_parents(scope, name, memo))' -- \
    closure_run_refusal_check pipeline_lookup_ancestors || status=1
  prove_mutation "a module included again moves to the front of the ancestors" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      return nil if @parents.any? { |parent| parent.object_id == mod.object_id }' \
    '      nil' -- \
    closure_run_refusal_check pipeline_lookup_ancestors || status=1
  prove_mutation "a generic instance's types are not found among the ancestors of a body" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'      holder = parent.generic_base || parent\n      if holder.is_a?(ModuleType)\n        scope = holder.as(ModuleType)' \
    $'      holder = parent\n      if holder.is_a?(ModuleType)\n        scope = holder.as(ModuleType)' -- \
    closure_run_refusal_check pipeline_lookup_ancestors || status=1
  prove_mutation "a generic instance's types are not found among the ancestors of a type restriction" "$REPO/src/compiler/types/lookup.iyi" \
    $'      holder = parent.generic_base || parent\n      if holder.is_a?(ModuleType)\n        vars = holder.as(ModuleType).generic_type_vars' \
    $'      holder = parent\n      if holder.is_a?(ModuleType)\n        vars = holder.as(ModuleType).generic_type_vars' -- \
    closure_run_refusal_check pipeline_lookup_ancestors || status=1
fi
bare_generic="generic type arguments must be specified when inheriting Box(T)"
if gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_bare_generic_superclass_broken.hosted$EXE" \
     "$REPO_NATIVE/bench/fixtures/pipeline_bare_generic_superclass_broken.iyi" > "$WORK/pipeline_bare_generic_superclass_broken.hosted" 2>&1 ||
   ! grep -Fq -- "$bare_generic" "$WORK/pipeline_bare_generic_superclass_broken.hosted"; then
  echo "  FAIL: hosted did not refuse pipeline_bare_generic_superclass_broken with '$bare_generic'"
  status=1
elif port_refuses_fixture "$WORK/tool$EXE" pipeline_bare_generic_superclass_broken "$bare_generic"; then
  echo "  pipeline_bare_generic_superclass_broken refused by hosted and native: $bare_generic"
else
  echo "  FAIL: the port did not refuse pipeline_bare_generic_superclass_broken with '$bare_generic'"
  status=1
fi
prove_mutation "a generic class with no type arguments is a superclass" "$REPO/src/compiler/semantic/top_level.iyi" \
  '        if superclass.is_a?(GenericClassType)' \
  '        if false && superclass.is_a?(GenericClassType)' -- \
  after_typing_mutation_check pipeline_bare_generic_superclass_broken "$bare_generic" || status=1
bare_module="generic type arguments must be specified when including Tagged(T)"
for bare_fixture in pipeline_bare_generic_include_broken pipeline_bare_generic_extend_broken; do
  if gate_run "$IYI" build -o "$WORK_NATIVE/$bare_fixture.hosted$EXE" \
       "$REPO_NATIVE/bench/fixtures/$bare_fixture.iyi" > "$WORK/$bare_fixture.hosted" 2>&1 ||
     ! grep -Fq -- "$bare_module" "$WORK/$bare_fixture.hosted"; then
    echo "  FAIL: hosted did not refuse $bare_fixture with '$bare_module'"
    status=1
  elif port_refuses_fixture "$WORK/tool$EXE" "$bare_fixture" "$bare_module"; then
    echo "  $bare_fixture refused by hosted and native: $bare_module"
  else
    echo "  FAIL: the port did not refuse $bare_fixture with '$bare_module'"
    status=1
  fi
done
prove_mutation "a generic module with no type arguments is included" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return nil unless name.is_a?(Path) && type.is_a?(GenericModuleType)' \
  '    return nil' -- \
  after_typing_mutation_check pipeline_bare_generic_include_broken "$bare_module" || status=1
prove_mutation "a generic module with no type arguments is extended" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return nil unless name.is_a?(Path) && type.is_a?(GenericModuleType)' \
  '    return nil' -- \
  after_typing_mutation_check pipeline_bare_generic_extend_broken "$bare_module" || status=1

echo "== 4o. R-3: a declaration under a prefix naming a type declared elsewhere"
# Hosted iyi_check_not_reopening (top_level_visitor.cr 3190-3262): a `.iyi` file does not declare under a path whose
# prefix names a type none of whose locations is this file, found as a type position finds it (the current type's
# own types, its name, its ancestors, the file's imports, then each namespace around it; a generic's type variable ends
# the search; later names in the type before them, not through a private one), and then from the program. A `.cr` file,
# a declaration a macro wrote, a `module app/x` header, an alias this file declares, and a private type of another file
# are not reopening. The port made a module of its own beside the type (`Int32::Zed`) and went on. Each mutation puts one
# rule back to the old reading: the fixtures the rule refuses are built, or the ones it allows are refused.
mkdir -p "$WORK/pipeline_reopen_unit"
while IFS='|' read -r reopen_bad reopen_text; do
  [ -n "$reopen_bad" ] || continue
  if gate_run "$IYI" build -o "$WORK_NATIVE/$reopen_bad.hosted$EXE" "$REPO_NATIVE/bench/fixtures/$reopen_bad.iyi" > "$WORK/$reopen_bad.hosted" 2>&1 ||
     ! grep -Fq -- "$reopen_text" "$WORK/$reopen_bad.hosted"; then
    echo "  FAIL: hosted did not refuse $reopen_bad with '$reopen_text'"
    head -8 "$WORK/$reopen_bad.hosted"
    status=1
  elif port_refuses_fixture "$WORK/tool$EXE" "$reopen_bad" "$reopen_text"; then
    echo "  $reopen_bad refused by hosted and native: $reopen_text"
  else
    echo "  FAIL: the port did not refuse $reopen_bad with '$reopen_text'"
    status=1
  fi
done <<'REOPEN_CHECKS'
pipeline_reopen_std_broken|`Value::Zed` already exists, and this file cannot add to it
pipeline_reopen_nested_std_broken|`Array::Zed` already exists (declared in `
pipeline_reopen_type_var_broken|`Array::Deep` already exists (declared in `
pipeline_reopen_generic_arg_broken|`T::X` already exists, and this file cannot add to it
pipeline_reopen_unit/imported_broken|`Base::Extra` already exists (declared in `
pipeline_reopen_unit/ancestor_broken|`Slot::In` already exists (declared in `
pipeline_reopen_unit/namespace_broken|`Slot::In` already exists (declared in `
pipeline_reopen_unit/headerless_broken|`Base::Extra` already exists (declared in `
pipeline_reopen_unit/macro_nested_broken|`Kept::In::Baz` already exists, and this file cannot add to it
REOPEN_CHECKS
reopen_text_std='`Value::Zed` already exists, and this file cannot add to it'
reopen_text_array='`Array::Deep` already exists (declared in `'
reopen_text_slot='`Slot::In` already exists (declared in `'
reopen_text_base='`Base::Extra` already exists (declared in `'
reopen_text_nested='`Array::Zed` already exists (declared in `'
reopen_text_arg='`T::X` already exists, and this file cannot add to it'
# reopen_text_check FIXTURE TEXT: the mutant still refuses FIXTURE but not with TEXT (decisive, 1); with TEXT, 0.
reopen_text_check() {
  build_tool "$TOOL_SRC" "$WORK/after_typing_tool" || return 2
  local rc=0
  port_refuses_fixture "$WORK/after_typing_tool$EXE" "$1" "$2" || rc=$?
  [ "$rc" -eq 2 ] && [ ! -e "$WORK/$1.refused$EXE" ] && grep -Fq 'already exists' "$WORK/$1.refused.log" && return 1
  return "$rc"
}
# reopen_two_refusals_check FIXTURE TEXT FIXTURE TEXT: the mutant builds both fixtures (decisive, 1); otherwise what
# port_refuses_fixture answered of the worse one.
reopen_two_refusals_check() {
  build_tool "$TOOL_SRC" "$WORK/after_typing_tool" || return 2
  local first=0 second=0
  port_refuses_fixture "$WORK/after_typing_tool$EXE" "$1" "$2" || first=$?
  port_refuses_fixture "$WORK/after_typing_tool$EXE" "$3" "$4" || second=$?
  [ "$first" -eq 1 ] && [ "$second" -eq 1 ] && return 1
  [ "$first" -eq 2 ] || [ "$second" -eq 2 ] && return 2
  return 0
}
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  for reopen_fixture in pipeline_reopen_allowed pipeline_reopen_unit/allowed; do
    if closure_run_check "$WORK/tool$EXE" "$reopen_fixture"; then
      echo "  $reopen_fixture runs as hosted's: $(tr '\n' ' ' < "$WORK/$reopen_fixture.runcheck.typed.out")"
    else
      echo "  FAIL: $reopen_fixture does not run as hosted's"
      status=1
    fi
  done
  prove_mutation "a .cr file's qualified declaration is checked" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    return if !filename.ends_with?(".iyi") ||' '    return if' -- \
    closure_run_refusal_check pipeline_reopen_unit/allowed || status=1
  prove_mutation "a declaration a macro wrote is checked" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    return if location.nil? || path.iyi_synthetic || location.macro_expansion' \
    '    return if location.nil? || path.iyi_synthetic' -- \
    closure_run_refusal_check pipeline_reopen_allowed || status=1
  prove_mutation "a type this file declares is reopened by this file" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      return if @program.declared_in_file?(existing, written_in)' '      return if false' -- \
    closure_run_refusal_check pipeline_reopen_allowed || status=1
  prove_mutation "an alias this file declares is the type it names" "$REPO/src/compiler/semantic/top_level.iyi" \
    $'    return if existing.nil?\n' $'    return if existing.nil?\n    existing = @program.remove_alias_if_simple(existing.as(Type))\n' -- \
    closure_run_refusal_check pipeline_reopen_allowed || status=1
  prove_mutation "a module header's qualified name is checked" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    return if node.is_a?(ModuleDef) && node.as(ModuleDef).iyi_unit' '    return if false' -- \
    closure_run_refusal_check pipeline_reopen_unit/allowed || status=1
  prove_mutation "a private type of another file is a type here" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        return nil unless declared_in_file?(item, written_in)' \
    '        nil' -- \
    closure_run_refusal_check pipeline_reopen_unit/allowed || status=1
else
  host_limited "selfhost_pipeline: the run checks of R-3 need a host that runs the programs it builds"
fi
prove_mutation "a type without a location is not declared elsewhere" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return if existing.nil?' '    return if existing.nil? || existing.locations.nil?' -- \
  after_typing_mutation_check pipeline_reopen_std_broken "$reopen_text_std" || status=1
prove_mutation "the program is asked after the current type" "$REPO/src/compiler/semantic/top_level.iyi" \
  '      found = @program.lookup_reopen_path(candidate, @current_type, written_in) || @program.lookup_reopen_path(candidate, @program, written_in)' \
  '      found = @program.lookup_reopen_path(candidate, @current_type, written_in)' -- \
  after_typing_mutation_check pipeline_reopen_type_var_broken "$reopen_text_array" || status=1
prove_mutation "a generic's type variable ends the search" "$REPO/src/compiler/semantic/top_level.iyi" \
  '        return nil if vars && vars.includes?(name)' '        nil' -- \
  after_typing_mutation_check pipeline_reopen_type_var_broken "$reopen_text_array" || status=1
prove_mutation "the namespaces around the type are searched" "$REPO/src/compiler/semantic/top_level.iyi" \
  '      return nil if outer.nil?' '      return nil if outer.nil? || curr.is_a?(ModuleType)' -- \
  after_typing_mutation_check pipeline_reopen_unit/namespace_broken "$reopen_text_slot" || status=1
prove_mutation "the ancestors of a type are searched" "$REPO/src/compiler/semantic/top_level.iyi" \
  '      found = lookup_type_def_path_item(curr, name, own, true, holds_imports)' \
  '      found = ((curr.is_a?(NamedType) ? curr.as(NamedType).lookup_type(name) : nil) || (holds_imports ? imported_type?(name) : nil))' -- \
  reopen_two_refusals_check pipeline_reopen_unit/ancestor_broken "$reopen_text_slot" pipeline_reopen_generic_arg_broken "$reopen_text_arg" || status=1
prove_mutation "the imports of every file with no module header are the program's" "$REPO/src/compiler/semantic/top_level.iyi" \
  '      @reopen_imports = headerless_imports if curr.is_a?(SemanticProgram)' '      nil' -- \
  after_typing_mutation_check pipeline_reopen_unit/headerless_broken "$reopen_text_base" || status=1
prove_mutation "the names a file imports are searched" "$REPO/src/compiler/semantic/top_level.iyi" \
  '      holds_imports = curr.is_a?(SemanticProgram) || (curr.is_a?(ModuleType) && curr.as(ModuleType).iyi_unit)' \
  '      holds_imports = false' -- \
  after_typing_mutation_check pipeline_reopen_unit/imported_broken "$reopen_text_base" || status=1
prove_mutation "the refusal names the file that declares the type" "$REPO/src/compiler/semantic/top_level.iyi" \
  '}`)" unless first.macro_expansion' '}`)" unless true' -- \
  reopen_text_check pipeline_reopen_nested_std_broken "$reopen_text_nested" || status=1

# pipeline_unit_nest: a unit's path whose segment is also a type it imports. A header is looked up from the program, which
# reads the imports of the files with no `module` header alone: `module a/b` importing an `A` is the root `A::B` (the port
# declared it inside the imported `B::C::A`, and `A::B.go(1)` answered the wrong one). A later segment is read through
# the unit before it: `module inner/m/n` under an `inner` that imports `M` is inside that `M`. And a def of `Regex::X`, in
# a file importing `std/regex`'s `Regex`, is typed by its unit's name read from the program. Each mutation puts one back.
mkdir -p "$WORK/pipeline_unit_nest"
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_unit_nest/main; then
    echo "  pipeline_unit_nest/main runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_unit_nest/main.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_unit_nest/main does not run as hosted's"
    status=1
  fi
  prove_mutation "a unit header is looked up with its file's imports" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    @reopen_imports = headerless_imports if base.is_a?(SemanticProgram)' \
    '    @reopen_imports = headerless_imports if prefix.global' -- \
    closure_run_refusal_check pipeline_unit_nest/main || status=1
  prove_mutation "a unit header's namespace is found among its file's imports" "$REPO/src/compiler/semantic/top_level.iyi" \
    '        @program.reopen_imports = base_type.is_a?(SemanticProgram) ? @program.headerless_imports : nil' \
    '        @program.reopen_imports = prefix.global ? @program.headerless_imports : nil' -- \
    closure_run_refusal_check pipeline_unit_nest/main || status=1
  prove_mutation "a later segment is not read through the unit before it" "$REPO/src/compiler/semantic/top_level.iyi" \
    '    if found = body_imported_type?(scope, name) || unit_imported_type?(scope, name)' \
    '    if found = body_imported_type?(scope, name)' -- \
    closure_run_refusal_check pipeline_unit_nest/main || status=1
  prove_mutation "a unit's def is typed by its name read from the def's file" "$REPO/src/compiler/semantic/definition_typing.iyi" \
    '        receiver_node = Path.new(owner.to_s.split("::"), true)' \
    '        receiver_node = Path.new(owner.to_s.split("::"))' -- \
    closure_run_refusal_check pipeline_unit_nest/main || status=1
  prove_mutation "a unit's class def is typed by its name read from the def's file" "$REPO/src/compiler/semantic/definition_typing.iyi" \
    '        receiver_node = Path.new(scope.to_s.split("::"), true)' \
    '        receiver_node = Path.new(scope.to_s.split("::"))' -- \
    closure_run_refusal_check pipeline_unit_nest/main || status=1
else
  host_limited "selfhost_pipeline: the run check of pipeline_unit_nest needs a host that runs the programs it builds"
fi

# pipeline_macro_import: an `import` a macro writes in a module body. The loader expands the call, so the file reaches the
# module and its initialiser runs; the port read no macro and no call in a module body, and refused the `import` as naming
# a module the file does not reach. What the loader cannot know it leaves alone: an expansion that asks `@type`, and a
# call with a path. broken: another file's `private macro` is expanded for nobody. Each mutation puts one part back.
mkdir -p "$WORK/pipeline_macro_import"
macro_import_refusal="\`A\` is not imported here"
if [ "$CAN_RUN_MACHO" -eq 1 ] || [ "$CAN_RUN_ELF" -eq 1 ]; then
  if closure_run_check "$WORK/tool$EXE" pipeline_macro_import/main; then
    echo "  pipeline_macro_import/main runs as hosted's: $(tr '\n' ' ' < "$WORK/pipeline_macro_import/main.runcheck.typed.out")"
  else
    echo "  FAIL: pipeline_macro_import/main does not run as hosted's"
    status=1
  fi
  prove_mutation "a module body's calls are not read" "$REPO/src/compiler/loader.iyi" \
    '      elsif (!in_body || scope) && (call_node.obj.nil? || call_node.obj.is_a?(Path))' \
    '      elsif !in_body && (call_node.obj.nil? || call_node.obj.is_a?(Path))' -- \
    closure_run_refusal_check pipeline_macro_import/main || status=1
  prove_mutation "a module body's macros are not read" "$REPO/src/compiler/loader.iyi" \
    'into << ImportEntry.of_macro(node.as(Macro), scope: scope) unless in_body && scope.nil?' \
    'into << ImportEntry.of_macro(node.as(Macro), scope: scope) unless in_body' -- \
    closure_run_refusal_check pipeline_macro_import/main || status=1
  prove_mutation "a macro that writes its import through another is not expanded" "$REPO/src/compiler/loader.iyi" \
    '    named.any? { |inner| !seen.includes?(inner) && may_load?(inner, scope, own, imports, seen) }' \
    '    false' -- \
    closure_run_refusal_check pipeline_macro_import/main || status=1
  prove_mutation "an import brings the loader no macro" "$REPO/src/compiler/loader.iyi" \
    '            brought << {decl, clean_res}' '            brought.size' -- \
    closure_run_refusal_check pipeline_macro_import/main || status=1
  prove_mutation "an expansion that asked the program is kept" "$REPO/src/compiler/loader.iyi" \
    '    return written if report.failure || report.skipped || unaided && report.asked_program' \
    '    return written if report.failure || report.skipped' -- \
    closure_run_refusal_check pipeline_macro_import/main || status=1
  prove_mutation "a guessed site of a module body hands its calls on" "$REPO/src/compiler/loader.iyi" \
    'user_imports, locals, in_body, guess ? nil : scope, unaided, guessed || guess)' \
    'user_imports, locals, in_body, scope, unaided, guessed)' -- \
    closure_run_refusal_check pipeline_macro_import/main || status=1
  prove_mutation "a guessed site of an unaided expansion is read" "$REPO/src/compiler/loader.iyi" \
    '      return false if unaided && (guess || !report.failure.nil?)' '      return false if false' -- \
    closure_run_refusal_check pipeline_macro_import/main || status=1
  prove_mutation "a module named from the top is keyed as one written here" "$REPO/src/compiler/loader.iyi" \
    '      elsif (!in_body || scope) && !mod.name.global && mod.name.names.size == 1' \
    '      elsif !in_body || scope' -- \
    closure_run_refusal_check pipeline_macro_import/main || status=1
  prove_mutation "a call with a path expands an imported macro" "$REPO/src/compiler/loader.iyi" \
    '    return nil if call.obj' '    return nil if false' -- \
    closure_run_refusal_check pipeline_macro_import/main || status=1
else
  host_limited "selfhost_pipeline: the run check of pipeline_macro_import needs a host that runs the programs it builds"
fi
if port_refuses_fixture "$WORK/tool$EXE" pipeline_macro_import/broken "$macro_import_refusal"; then
  echo "  pipeline_macro_import/broken refused: $macro_import_refusal"
else
  echo "  FAIL: the port did not refuse pipeline_macro_import/broken with '$macro_import_refusal'"
  status=1
fi
prove_mutation "another file's private macro is expanded" "$REPO/src/compiler/loader.iyi" \
  '    return false unless a_macro.visibility == Visibility::Private' '    return false' -- \
  refuses_with_mutation_check pipeline_macro_import/broken "$macro_import_refusal" || status=1

echo "== 4p. A call's argument unions are covered by a search over sets of arms, and copies are merged by what names them"
# pipeline_cover_union_args: calls whose arguments are unions, in two and three positions, over a restricted and an
# unrestricted one and a module's includers, are covered (hosted Cover) and run as hosted's; pipeline_cover_union_args_broken
# has a combination of an Int32 and a String no overload takes, which hosted refuses.
cover_refusal="expected argument #1 to 'pick' to be Int32, not (Int32 | String)"
if gate_run "$IYI" build -o "$WORK_NATIVE/pipeline_cover_union_args_broken.hosted$EXE" "$REPO_NATIVE/bench/fixtures/pipeline_cover_union_args_broken.iyi" > "$WORK/pipeline_cover_union_args_broken.hosted" 2>&1 ||
   ! grep -Fq -- "$cover_refusal" "$WORK/pipeline_cover_union_args_broken.hosted"; then
  echo "  FAIL: hosted did not refuse pipeline_cover_union_args_broken with '$cover_refusal'"
  head -8 "$WORK/pipeline_cover_union_args_broken.hosted"
  status=1
elif port_refuses_fixture "$WORK/tool$EXE" pipeline_cover_union_args_broken "$cover_refusal"; then
  echo "  pipeline_cover_union_args_broken refused by hosted and native: $cover_refusal"
else
  echo "  FAIL: the port did not refuse pipeline_cover_union_args_broken with '$cover_refusal'"
  status=1
fi
prove_mutation "a combination no arm accepts is not found" "$REPO/src/compiler/semantic/cover.iyi" \
  '    return true if none' '    return false if none' -- \
  refuses_with_mutation_check pipeline_cover_union_args_broken "$cover_refusal" || status=1
prove_mutation "a search that ends on a combination some arm accepts ends uncovered" "$REPO/src/compiler/semantic/cover.iyi" \
  '    return false if depth == positions.size' '    return true if depth == positions.size' -- \
  prelude_mutation pipeline_cover_union_args || status=1
# pipeline_regalloc_copies runs as a program above (the numbers it prints change when two values share a register); the
# allocator rule for a destination redefined while its source lives has its proof in native_regalloc_exercise.sh
# (copy_redefined), which checks the merge itself for both instruction sets whatever the host.

echo
if [ "$status" -eq 0 ]; then
  echo "== ALL CHECKS PASSED"
else
  echo "== SOME CHECKS FAILED"
fi
exit "$status"
