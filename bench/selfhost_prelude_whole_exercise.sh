#!/usr/bin/env bash
# Proves that the self-host compiler (iyi-compile-native, the typed pipeline) compiles the prelude as a whole unit,
# following all require and import directives, measures the compilation phase reached (parse, declarations, bodies,
# lower, verify, native, link), enforces a committed floor against regression, and proves the gate can fail under
# guarded mutation.
#
# The unit is src/iyi/prelude.iyi as the root, with no prelude: `iyi-compile-native prelude.iyi --probe-phase --target
# <host's own target>`, which resolves every require. selfhost_prelude_exercise.sh probes prelude.iyi with the same
# invocation as its own prelude.iyi row, and the two share the floor below.
#
# The Oracle line is the shipped compiler's verdict on the same root (--prelude=empty): link, semantic, or refused.
#
#   bash bench/selfhost_prelude_whole_exercise.sh
#
set -u
status=0
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
REPO_NATIVE="$(native_path "$REPO")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
IYI="$REPO/bench/lib/hosted"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
WORK_NATIVE="$(native_path "$WORK")" || exit 1
TOOL="$WORK/compile_native$EXE"

. "$REPO/bench/lib/mutation.sh"

# The native back end links for the host's own target, so the probe reaches link on every host.
case "$HOST_ID" in
  darwin-arm64) PORT_TARGET=aarch64-apple-darwin ;;
  linux-x86_64) PORT_TARGET=x86_64-unknown-linux-gnu ;;
  windows-x86_64) PORT_TARGET=x86_64-pc-windows-msvc ;;
  *) echo "FAIL: the native back end has no target for $HOST_ID"; exit 1 ;;
esac

echo "== 1. Building the self-host compiler"
cd "$REPO" || exit 1
if ! "$IYI" build -o "$WORK_NATIVE/compile_native$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/tool.build.log" 2>&1 || [ ! -x "$TOOL" ]; then
  cat "$WORK/tool.build.log"
  echo "  ERROR: iyi-compile-native was not built" >&2
  exit 1
fi
echo "  built iyi-compile-native, probing for $PORT_TARGET"

echo
echo "== 2. Measuring whole-prelude compilation phase against committed floor"

# Committed floor for compiling the prelude as a single integrated unit: parse -> declarations -> bodies -> lower ->
# verify -> native -> link. The same value as the prelude.iyi row of selfhost_prelude_exercise.sh.
WHOLE_FLOOR="link"

phase_rank() {
  case "$1" in
    none)         echo 0 ;;
    parse)        echo 1 ;;
    declarations) echo 2 ;;
    bodies)       echo 3 ;;
    lower)        echo 4 ;;
    verify)       echo 5 ;;
    native)       echo 6 ;;
    link)         echo 7 ;;
    *)            echo -1 ;;
  esac
}

# The message of the port's refusal in a probe's stderr: the tool's last line names the phase; a refusal made outside
# a phase task (an undefined constant in a declaration) is an Error line.
port_message() {
  local line
  line=$(grep '^iyi-compile-native: ' "$1" | tail -n 1)
  if [ -n "$line" ]; then
    line="${line#iyi-compile-native: }"
    printf '%s\n' "${line#*: }"
    return
  fi
  line=$(grep -m1 '^Error: ' "$1" || true)
  printf '%s\n' "${line#Error: }"
}

probe_whole_prelude() {
  local rc=0
  local log="$WORK/probe_whole_prelude.log"
  (cd "$WORK" && "$TOOL" "$REPO_NATIVE/src/iyi/prelude.iyi" -o "$WORK_NATIVE/whole_prelude$EXE" --probe-phase --target "$PORT_TARGET" > "$log" 2> "$log.err") || rc=$?
  printf '%s\n' "$rc" > "$log.status"
  if [ "$rc" -ne 0 ] && { [ "$rc" -ne 1 ] || [ -z "$(port_message "$log.err")" ]; }; then
    echo "  INVALID: whole-prelude probe failed with no refusal by name (exit $rc)" >&2
    cat "$log" "$log.err" >&2
    return 2
  fi
  awk '/^\[phase\] [a-z]+: pass/ { r = $2; sub(":", "", r) } END { print (r == "" ? "none" : r) }' "$log"
}

oracle_whole_prelude() {
  local target="$REPO_NATIVE/src/iyi/prelude.iyi" no_codegen=0 full=0
  "$IYI" build --prelude=empty --no-codegen -o "$WORK_NATIVE/oracle_whole_ns$EXE" "$target" > "$WORK/oracle_whole_ns.log" 2>&1 || no_codegen=$?
  "$IYI" build --prelude=empty -o "$WORK_NATIVE/oracle_whole_full$EXE" "$target" > "$WORK/oracle_whole_full.log" 2>&1 || full=$?
  if [ "$no_codegen" -ge 126 ] || [ "$full" -ge 126 ]; then
    echo "  INVALID: hosted compiler crashed or could not be started for the whole prelude" >&2
    cat "$WORK/oracle_whole_ns.log" "$WORK/oracle_whole_full.log" >&2
    return 2
  fi
  if [ "$full" -eq 0 ]; then
    echo "link"
  elif [ "$no_codegen" -eq 0 ]; then
    echo "semantic"
  else
    echo "refused"
  fi
}

printf "  %-22s %-12s %-12s %-9s %s\n" "Unit" "Floor" "Measured" "Oracle" "Status"
printf "  %-22s %-12s %-12s %-9s %s\n" "----------------------" "------------" "------------" "---------" "------"

measured_phase="$(probe_whole_prelude)" || { measured_phase=none; status=1; }
oracle_phase="$(oracle_whole_prelude)" || { oracle_phase=invalid; status=1; }
measured_rank="$(phase_rank "$measured_phase")"
floor_rank="$(phase_rank "$WHOLE_FLOOR")"
matched=0
total=1
regressions=0

if [ "$measured_rank" -ge "$floor_rank" ]; then
  printf "  %-22s %-12s %-12s %-9s %s\n" "prelude (whole)" "$WHOLE_FLOOR" "$measured_phase" "$oracle_phase" "matched"
  matched=$((matched + 1))
else
  printf "  %-22s %-12s %-12s %-9s %s\n" "prelude (whole)" "$WHOLE_FLOOR" "$measured_phase" "$oracle_phase" "REGRESSION"
  regressions=$((regressions + 1))
  status=1
  fail_line="$(grep -m1 -E '^[a-z]+: fail:' "$WORK/probe_whole_prelude.log" || true)"
  [ -n "$fail_line" ] || fail_line="$(grep -m1 -E '^(Error|iyi-compile-native):' "$WORK/probe_whole_prelude.log.err" || true)"
  echo "  Cause, first failure in the probe's log: ${fail_line:-none printed}"
  case "$fail_line" in
    parse:*)          echo "  Owner: lexer or parser (smallest input needed)" ;;
    declarations:*)   echo "  Owner: the declarations pass, compiler.iyi typed_declare and semantic/top_level" ;;
    bodies:*)         echo "  Owner: the body typer, semantic/main_visitor" ;;
    lower:*|verify:*) echo "  Owner: the typed lowering, compiler/lower" ;;
    native:*|link:*)  echo "  Owner: the native back end and linker, compiler/native" ;;
    *)                echo "  Owner: see the probe log" ;;
  esac
fi
echo "  Phase summary: $matched/$total whole-prelude compilation targets match or exceed committed floor ($regressions regressions)"

echo
echo "== 3. Guarded mutation proofs: verifying the gate goes red when whole prelude regresses"

mutations_caught=0
mutations_run=0

# A lower phase counts only for the exact injected error, never a crash.
check_whole_at_or_above_floor() {
  local floor="$1" target="$2" replacement="$3" measured rc expected
  local log="$WORK/probe_whole_prelude.log"
  measured="$(probe_whole_prelude)" || return 2
  [ "$(phase_rank "$measured")" -lt "$(phase_rank "$floor")" ] || return 0
  rc="$(cat "$log.status")"
  case "$replacement" in
    *UndefinedType9876*)
      if [ "$rc" -ne 1 ] || [ "$(port_message "$log.err")" != 'undefined constant UndefinedType9876' ]; then
        echo "  INVALID: expected injected type refusal in $target" >&2
        cat "$log" "$log.err" >&2
        return 2
      fi
      ;;
    *)
      if [ "$replacement" = 'require %%%' ]; then
        expected="expected string literal for require, not %"
      else
        expected="expecting token 'CONST', not '%'"
      fi
      # The probe names a syntax error as a parse failure: require the exact parser error at the mutated source.
      if [ "$rc" -ne 1 ] ||
         ! sed 's#/\./#/#g' "$log" | grep -F "parse: fail: Syntax error in $(native_path "$target"):" | grep -Fq "$expected"; then
        echo "  INVALID: expected injected syntax refusal in $target" >&2
        cat "$log" "$log.err" >&2
        return 2
      fi
      ;;
  esac
  echo "decisive: whole prelude reached $measured, below $floor, at the injected error"
  return 1
}

# $1 label, $2 prelude file, $3 literal text to patch, $4 its replacement, $5 committed floor.
run_proof() {
  local target="$REPO/src/iyi/$2" baseline
  mutations_run=$((mutations_run + 1))
  baseline="$(probe_whole_prelude)" || { status=1; return; }
  if [ "$(phase_rank "$baseline")" -lt "$(phase_rank "$5")" ]; then
    echo "  INVALID: whole-prelude baseline reached $baseline, below $5" >&2
    status=1
    return
  fi
  if prove_mutation "$1" "$target" "$3" "$4" -- check_whole_at_or_above_floor "$5" "$target" "$4"; then
    mutations_caught=$((mutations_caught + 1))
  else
    status=1
  fi
}

run_proof "syntax corruption in prelude regresses below link floor" "prelude.iyi" 'require "./primitives"' 'require %%%' "link"

run_proof "declaration corruption in prelude regresses below link floor" "prelude.iyi" '@proc : Proc(Nil)' '@proc : UndefinedType9876' "link"

run_proof "syntax corruption in concurrency regresses whole prelude below link floor" "concurrency.iyi" 'class IyiFiber' 'class %%%' "link"

run_proof "syntax corruption in primitives regresses whole prelude below link floor" "primitives.iyi" 'struct Symbol' 'struct %%%' "link"

echo "  Mutation summary: $mutations_caught/$mutations_run regressions caught"
if [ "$mutations_caught" -ne "$mutations_run" ]; then status=1; fi

echo
if [ "$status" -eq 0 ]; then
  echo "ALL SELFHOST PRELUDE WHOLE CHECKS PASSED!"
else
  echo "SOME SELFHOST PRELUDE WHOLE CHECKS FAILED"
  exit 1
fi
