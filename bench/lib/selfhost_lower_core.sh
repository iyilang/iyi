# Shared by the two lower-core gate halves (bench/selfhost_lower_core_{1,2}_exercise.sh). Sourced, not run: each half
# sources it in its own process and workspace. It holds the setup (host, paths, mutation helpers, the workspace and
# the oracle rewriter), the quoted-callee check, the expected-refusal helper, and the checks and callbacks that more
# than one half calls. The unmutated baselines of each half are built by that half, not shared through files.
status=0
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then echo 'FAIL: a functional Python interpreter is required' >&2; exit 1; fi
REPO_NATIVE="$(native_path "$REPO")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
if [ "$HOST_OS" = windows ]; then PROBE_IYI_PATH="$REPO_NATIVE;$REPO_NATIVE/src"; else PROBE_IYI_PATH="$REPO_NATIVE:$REPO_NATIVE/src"; fi
IYI="${IYI_COMPILER:-$REPO/bench/lib/hosted}"
. "$REPO/bench/lib/mutation.sh"
WORK="$(mktemp -d)"
WORK_NATIVE="$(native_path "$WORK")" || exit 1
# The fixtures are read in glob order, and a glob sorts by the caller's collation. A mutation
# check stops at the first fixture its mutant cannot lower, so the order decides its verdict.
LC_ALL=C
export LC_ALL

trap 'rm -rf "$WORK"' EXIT

# CALL_TYPES, the awk that writes the call types and the phi labels into the oracle, is
# shared with the calls gate (bench/lib/lower_oracle.sh).
. "$REPO/bench/lib/lower_oracle.sh"

run_fixture_status() {
  "$PY" - "$(native_path "$1")" "$(native_path "$2")" "$(native_path "$3")" <<'PY'
import subprocess
import sys
try:
    with open(sys.argv[2], "wb") as output:
        result = subprocess.run([sys.argv[1]], stdout=output, stderr=subprocess.STDOUT, timeout=30)
except (OSError, subprocess.TimeoutExpired) as error:
    print("INVALID: fixture did not complete:", error)
    sys.exit(2)
if result.returncode < 0 or result.returncode > 255:
    print("INVALID: fixture terminated abnormally:", result.returncode)
    sys.exit(2)
with open(sys.argv[3], "w") as status:
    status.write(str(result.returncode))
PY
}

core_expected_refusal() {
  local result="$1" err="$2" fixture="$3" site="$4" message="$5"
  [ -f "$WORK/$fixture.port.out" ] || return 1
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); if (a[2] == b[2] && b[2] > 0) ok=1 } END { exit !ok }' "$WORK/$fixture.port.out" || return 1
  expected_refusal "$result" "$err" "$site" "$message" || return 1
  echo "decisive: $fixture: $(refusal_note "$result" "$err")"
}

# The oracle rewriter reads a callee up to its own closing parenthesis: a quoted generic name holds
# parentheses of its own (`@"*Box(Int32)^Box(T)::new<Int32>:Box(Int32)"`). The check re-sources the library
# in a subshell, so a mutation of bench/lib/lower_oracle.sh is what it tests.
quoted_callee_line='  %2 = call %"Box(Int32)" @"*Box(Int32)^Box(T)::new<Int32>:Box(Int32)"(i32 %1, i32 7) #3'
quoted_callee_expected='  %2 = call iyicc %"Box(Int32)" (i32, i32) @"*Box(Int32)^Box(T)::new<Int32>:Box(Int32)"(i32 %1, i32 7)'
quoted_callee_check() {
  local got
  got="$(bash -c '. "$1"; awk "$CALL_TYPES" <<< "$2"' _ "$REPO/bench/lib/lower_oracle.sh" "$quoted_callee_line")" || return 1
  [ "$got" = "$quoted_callee_expected" ]
}
# The check rebuilds the driver from the patched source and requires the nil fixture
# to match the hosted module exactly, and the context checks to hold. It returns 0 only
# on the unmutated behaviour.
CORE_CHECK_FIXTURES="lower_nil lower_int lower_bool lower_assign lower_if lower_char lower_while lower_while_true lower_break lower_unless lower_fold lower_cond_int lower_return lower_return_bare lower_return_last lower_typedecl lower_typedecl_nil lower_fun_nil lower_fun_unused lower_implicit_self lower_fun_iyi lower_uint64_big lower_proc_literal lower_uninitialized lower_uninitialized_value lower_class_new lower_cast lower_assign_param lower_isa_union lower_trait lower_nilable_reference_union_assign lower_union_consumers lower_union_block_jumps"
CORE_CHECK_FIXTURES="$CORE_CHECK_FIXTURES lower_trait_assoc lower_negated_is_a lower_folded_nil_branch lower_proc_return_upcast lower_dispatch_block lower_yield_captured_block lower_sizeof_generic lower_symbol_order lowconst_path_scope lowconst_path_scope_fold lowconst_runtime_init lower_declared_local_autocast"
# The mutation check: the driver rebuilt from the patched source must still lower each identical fixture to the hosted
# module (known divergences are left out, so the unmutated check passes and a mutation is caught by a real difference).
lower_core_check() {
  local refused_fixture="${1:-}" refused_message="${2:-}" result
  if ! "$IYI" build -o "$WORK_NATIVE/port-m$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/m.build.log" 2>&1; then
    cat "$WORK/m.build.log" | tee "$WORK/m.invalid"
    return 2
  fi
  result=0
  "$WORK/port-m$EXE" context > "$WORK/m.ctx" 2>"$WORK/m.ctx.err" || result=$?
  if [ "$result" -ne 0 ]; then
    if [ "$refused_fixture" = context-assert ] && [ "$result" -eq 1 ] &&
       grep -Fxq 'CONTEXT OK' "$WORK/context.out" && [ ! -s "$WORK/m.ctx.err" ] &&
       grep -Fxq "$refused_message" "$WORK/m.ctx"; then
      echo "decisive: $refused_message"
      return 1
    fi
    if [ "$refused_fixture" = context ] && grep -Fxq 'CONTEXT OK' "$WORK/context.out" &&
       expected_refusal "$result" "$WORK/m.ctx.err" src/compiler/lower/lower.iyi "$refused_message"; then
      echo "decisive: $(refusal_note "$result" "$WORK/m.ctx.err")"
      return 1
    fi
    echo 'INVALID: context probe failed outside its expected refusal'
    cat "$WORK/m.ctx" "$WORK/m.ctx.err"
    return 2
  fi
  awk '/^CONTEXT OK$/ { ok = 1 } END { exit !ok }' "$WORK/m.ctx" || return 2
  "$WORK/port-m$EXE" jump-mismatch > "$WORK/m.jump" 2>&1
  result=$?
  if [ "$result" -eq 0 ]; then return 1; fi
  if [ "$result" -ne 1 ] || ! awk '/typed jump target disagrees with lexical target/ { found = 1 } END { exit !found }' "$WORK/m.jump"; then
    echo 'INVALID: jump probe did not reach its named refusal'
    cat "$WORK/m.jump"
    return 2
  fi
  for n in $CORE_CHECK_FIXTURES; do
    result=0
    "$WORK/port-m$EXE" lower "$REPO_NATIVE/bench/fixtures/$n.iyi" "$WORK_NATIVE/$n.oracle.ll" > "$WORK/m.out" 2> "$WORK/m.err" || result=$?
    if [ "$result" -ne 0 ]; then
      if [ "$n" = "$refused_fixture" ] &&
         awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); if (a[2] == b[2] && b[2] > 0) ok=1 } END { exit !ok }' "$WORK/$n.port.out" &&
         expected_refusal "$result" "$WORK/m.err" src/compiler/lower/pending.iyi "$refused_message"; then
        echo "decisive: $n: $(refusal_note "$result" "$WORK/m.err")"
        return 1
      fi
      echo "INVALID: core mutant could not compare $n"
      cat "$WORK/m.out" "$WORK/m.err"
      return 2
    fi
    awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); exit !(a[2] == b[2] && a[2] > 0) }' "$WORK/m.out" || return 1
  done
  return 0
}
# A def or fun whose raise mark the lowering cannot settle has a call to it inside an MSVC handler's body refused by
# name (lower/helpers.iyi invoke_target?): the hosted answer depends on the order its cleanup ran. A call into a def
# still being emitted whose body then meets nothing that raises (cycleplain); a def that reads a constant a fun body
# written before reads where the hosted cleanup may not clean it: in a branch it drops (constdead), after a call that
# never returns (constexit), in a def the fun calls
# (consthelper); every reader of a constant a fun body reaches through a def (constfunreach, also after the
# constant's assignment: constfunassign) or a fun written after (constfunafter) or before (constfunfun); a fun whose
# body the hosted cleanup cleans at a call met before the fun is written, lowered where it is written
# (constfunearly) or not lowered yet at a call inside the handler (constfunlater, and through a second fun:
# constfunnested); a well-known fun lowered on entry (constwellknown); a call in a handler lowered inside a call with
# a block to a def first lowered there, whose mark the replay of the cleanup's order settles after (yieldheld).
# *what* is `def NAME` or `fun NAME`, or `block`: a block its def never yields to (yieldnever), whose steps the
# lowering never meets. Returns 0 refused by name, 1 lowered (the mark guessed), 2 anything else.
unsettled_raises_check() {
  local driver="$1" name="$2" what="$3" fixture stem result=0
  fixture="$(native_path "$REPO/bench/fixtures/$name.iyi")"
  stem="$name.cross.x86_64-pc-windows-msvc"
  if [ ! -s "$WORK/$stem.oracle.ll" ]; then
    if ! "$IYI" build --cross-compile --target x86_64-pc-windows-msvc --prelude empty --emit llvm-ir --no-debug -o "$WORK_NATIVE/$stem.o" "$fixture" > "$WORK/$stem.log" 2>&1 || [ ! -s "$WORK/$stem.ll" ]; then
      echo "  INVALID: the hosted compiler did not emit $name's MSVC module"
      cat "$WORK/$stem.log"
      return 2
    fi
    cross_core_text "$WORK/$stem.ll" > "$WORK/$stem.oracle.ll" || return 2
  fi
  "$driver" lower "$fixture" "$WORK_NATIVE/$stem.oracle.ll" > "$WORK/$stem.out" 2> "$WORK/$stem.err" || result=$?
  [ "$result" -ne 0 ] || return 1
  local pattern="^lower: a call to the $what inside an MSVC handler's body, whose @\[Raises\] mark"
  [ "$what" != block ] || pattern="^lower: a block its def never yields to, on an MSVC target"
  if expected_refusal "$result" "$WORK/$stem.err" src/compiler/lower/pending.iyi "$pattern"; then return 0; fi
  echo "  INVALID: $name failed outside its named refusal"
  awk 'NR <= 8' "$WORK/$stem.err"
  return 2
}
# The hosted module the core comparison reads, from the module the hosted compiler wrote at $1.
cross_core_text() {
  awk "$CALL_TYPES" "$1"
}
