#!/usr/bin/env bash
# Fails when the typed lowering of the core (src/compiler/lower/{lower,context}.iyi)
# stops agreeing with the hosted code generator's module for the same fixture.
#
# For each fixture (bench/fixtures/lower_*.iyi) the hosted compiler builds the program
# against --prelude empty, with --emit llvm-ir and --no-debug. Its module is read
# through the port's IR text parser (src/compiler/ir/parser.iyi) and printed by the
# port's printer, the same as the port's own lowering. The port analyses the fixture
# with its semantic passes, lowers it with lower/lower.iyi, and prints the module. The
# two normalised texts are compared function by function, and each function is
# reported identical, or differing at which line, or missing.
#
# Normalisation, the same on both sides (the driver's header lists it):
#   - the compiler's build constants: every global named ::BUILD_*, the private
#     constants that hold their text, and the stores into them. The program stores
#     them on entry; they are the compiler's identity, not the program's.
#   - the printf declaration the hosted constant printing emits, the attribute groups,
#     comments and the source header.
#   - the function type of a direct call. LLVM 22 writes `call void @f(i32 %a)` and
#     leaves the type out; the port's text form writes `call void (i32) @f(i32 %a)`,
#     which the port's parser reads. This script writes the type into the oracle's
#     calls from the argument types before the port reads it (see CALL_TYPES below).
#
# A fixture the port cannot analyse, or one that reaches a construct lower/pending.iyi
# refuses by name, is WAITING: the gate names the reason and counts it as neither passed
# nor failed. A fixture the port lowers to a different module is a failure.
#
# Mutation proofs patch the ported code, rebuild the driver, and require the gate to
# fail. A patch that changes nothing is refused by prove_mutation.
#
#   bash bench/selfhost_lower_core_exercise.sh
set -u
status=0
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then echo 'FAIL: a functional Python interpreter is required' >&2; exit 1; fi
REPO_NATIVE="$(native_path "$REPO")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
if [ "$HOST_OS" = windows ]; then PROBE_IYI_PATH="$REPO_NATIVE;$REPO_NATIVE/src"; else PROBE_IYI_PATH="$REPO_NATIVE:$REPO_NATIVE/src"; fi
IYI="${IYI_COMPILER:-$REPO/bin/iyi}"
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
echo "== 0. The oracle rewriter reads a quoted callee name whole"
if quoted_callee_check; then
  echo "  $quoted_callee_expected"
else
  echo "  FAIL: the oracle rewriter does not write the quoted callee's type (lower_oracle.sh CALL_TYPES)"
  status=1
fi
echo

# A prose line for each fixture verdict, so the summary can be read without the logs.
verdict_lines=""

echo "== 1. Building the port driver and the context checks"
if ! "$IYI" build -o "$WORK_NATIVE/port$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/port.build.log" 2>&1; then
  echo "the port driver failed to build:"
  awk 'NR<=20' "$WORK/port.build.log"
  exit 1
fi
if "$WORK/port$EXE" context > "$WORK/context.out" 2>&1 && awk '/^CONTEXT OK$/ { ok = 1 } END { exit !ok }' "$WORK/context.out"; then
  echo "  lower/context.iyi: the state and the alloca rule hold"
else
  echo "  lower/context.iyi: CONTEXT CHECKS FAILED:"
  awk 'NR<=6' "$WORK/context.out"
  status=1
fi
if "$WORK/port$EXE" jump-mismatch > "$WORK/jump-mismatch.out" 2>&1; then
  echo "  FAIL: mismatched typed jump target was accepted"
  status=1
elif ! awk '/typed jump target disagrees with lexical target/ { found = 1 } END { exit !found }' "$WORK/jump-mismatch.out"; then
  echo "  FAIL: mismatched target did not produce its named refusal"
  status=1
else
  echo "  mismatched typed jump target refused"
fi

echo
echo "== 2. Each fixture: the hosted module against the port's lowering"
passed=0
# Fixtures whose modules differ from the hosted one for reasons named in NEEDS.md
# wait by name; the gate fails if one starts to match.
# The pointer-union fixture's allocator also differs in its metaclass type-id load;
# its hosted symbol and the naming mutation are checked independently below.
# lower_abstract_def_implemented differs in two symbol names only (NEEDS.md, lowering
# core: the default new of a subclass of a generic instance, and splat parameter names).
# lower_string_nonascii left the list when the IR parser read a quoted name's `\HH` as one byte.
# lower_macro_type_generic: the port types a class's family with a generic instance below it as a union, not as the
# hosted virtual type (NEEDS.md, lowering core).
# lower_name_splat_owner differs in one metaclass type id only: hosted binds a splat type parameter
# to a Tuple instance (`T` of `Pack(Int32, Bool)` is `Tuple(Int32, Bool)`), which takes ids the port's
# instance does not have. Its functions are checked in section 2c5.
KNOWN_DIVERGED="lower_name_pointer_union lower_abstract_def_implemented lower_macro_type_generic lower_name_splat_owner"

# A failed compiler or missing oracle module must count as a divergence. Keep
# the same counter path in this direct negative control and the fixture loop.
record_bare_oracle_failure() {
  local result="$1" module="$2"
  if [ "$result" -eq 0 ] && [ -s "$module" ]; then return 0; fi
  diverged=$((diverged + 1))
  return 1
}
printf '%s\n' 'oracle control' > "$WORK/oracle-control.ll"
if ! ( diverged=0; record_bare_oracle_failure 0 "$WORK/oracle-control.ll"; [ "$diverged" -eq 0 ] ) ||
   ( diverged=0; record_bare_oracle_failure 1 "$WORK/oracle-control.ll"; [ "$diverged" -eq 0 ] ) ||
   ( diverged=0; record_bare_oracle_failure 0 "$WORK/missing-oracle.ll"; [ "$diverged" -eq 0 ] ); then
  echo 'FAIL: bare-oracle failure control did not reject a failed or missing module'
  status=1
else
  echo '  negative control: failed or missing bare-prelude oracle makes the gate fail'
fi
e2e=""
required_wide="lowconst_wide_unsigned lowconst_wide_fold lowconst_wide_signed lower_wide_literal"
required_proc_self="lower_closure_self_class lower_closure_self_struct lower_closure_self_nested lower_closure_self_unit_call lower_closure_counter lower_proc_yielded_blocks lowprim_proc_call"
proc_executed=""
wide_lowered=""
wide_executed=""
module_same=0
module_differ=0
diverged=0
waiting=0
for fixture in "$REPO"/bench/fixtures/lower_*.iyi "$REPO"/bench/fixtures/lowdecl_nested_case_block.iyi "$REPO"/bench/fixtures/lowconst_*.iyi "$REPO"/bench/fixtures/lowprim_proc_call.iyi; do
  name="$(basename "$fixture" .iyi)"
  # lower_headed_late is proved in section 2c against the arena prelude. The empty-prelude
  # loop names its proc Proc(Base, Base); the port, having made the virtual type, names Base+.
  if [ "$name" = "lower_headed_late" ] || [ "$name" = "lower_probe_reuse" ]; then
    continue
  fi
  oracle_target=()
  oracle_output="$WORK_NATIVE/$name$EXE"
  if [ "$HOST_ID" != darwin-arm64 ]; then
    oracle_target=(--cross-compile --target aarch64-apple-darwin)
    oracle_output="$WORK_NATIVE/$name.o"
  fi
  oracle_status=0
  "$IYI" build ${oracle_target[@]+"${oracle_target[@]}"} --prelude empty --emit llvm-ir --no-debug -o "$oracle_output" "$(native_path "$fixture")" > "$WORK/$name.oracle.log" 2>&1 || oracle_status=$?
  if ! record_bare_oracle_failure "$oracle_status" "$WORK/$name.ll"; then
    echo "  $name: the hosted compiler did not emit its module (see $WORK/$name.oracle.log)"
    awk 'NR<=3' "$WORK/$name.oracle.log"
    continue
  fi
  awk "$CALL_TYPES" "$WORK/$name.ll" > "$WORK/$name.oracle.ll"

  if ! "$WORK/port$EXE" oracle "$WORK_NATIVE/$name.oracle.ll" > "$WORK/$name.oracle.txt" 2> "$WORK/$name.oracle.err"; then
    echo "  $name: the port's IR parser refuses the hosted module: $(awk 'NR==1' "$WORK/$name.oracle.err")"
    diverged=$((diverged + 1))
    continue
  fi

  if ! "$WORK/port$EXE" lower "$(native_path "$fixture")" "$WORK_NATIVE/$name.oracle.ll" > "$WORK/$name.port.out" 2> "$WORK/$name.port.err"; then
    reason="$(awk 'NR==1' "$WORK/$name.port.err")"
    echo "  $name: WAITING: $reason"
    waiting=$((waiting + 1))
    continue
  fi
  echo "  $name:"
  awk 'NR>0' "$WORK/$name.port.out" | awk '!/^SUMMARY/' | awk '{ print "    " $0 }'
  summary="$(awk '/^SUMMARY/ { print }' "$WORK/$name.port.out")"
  identical="$(echo "$summary" | awk '{ split($2, a, "="); print a[2] }')"
  total="$(echo "$summary" | awk '{ split($3, a, "="); print a[2] }')"
  module_ok="$(echo "$summary" | awk '{ split($4, a, "="); print a[2] }')"
  if [ "$module_ok" = 1 ]; then
    module_same=$((module_same + 1))
  else
    module_differ=$((module_differ + 1))
  fi
  if [ "$name" = lower_proc_yielded_blocks ] && [ "$module_ok" != 1 ]; then
    echo "  $name: FAIL, required full module does not match"
    status=1
  fi
  if [ -n "$total" ] && [ "$total" -gt 0 ] && [ "$identical" = "$total" ]; then
    case " $KNOWN_DIVERGED " in
      *" $name "*) echo "    $name: now identical to the hosted module: remove it from KNOWN_DIVERGED"; diverged=$((diverged + 1)) ;;
    esac
    echo "    $name: PASSED, $identical of $total functions identical (module-level counted below)"
    passed=$((passed + 1))
    e2e="$e2e $name"
    if [ "$module_ok" = 1 ]; then
      case " $required_wide " in
        *" $name "*) wide_lowered="$wide_lowered $name" ;;
      esac
    fi
  else
    case " $KNOWN_DIVERGED " in
      *" $name "*) echo "    $name: WAITING, known divergence: $identical of $total identical (see NEEDS.md)"; waiting=$((waiting + 1)) ;;
      *) echo "    $name: DIVERGED, $identical of $total identical"; diverged=$((diverged + 1)) ;;
    esac
  fi
done
for name in $required_wide; do
  case " $wide_lowered " in
    *" $name "*) echo "  $name: required full module matches" ;;
    *) echo "  $name: FAIL, required full module did not match"; status=1 ;;
  esac
done
for name in $required_proc_self; do
  case " $e2e " in
    *" $name "*) echo "  $name: required proc module matches" ;;
    *) echo "  $name: FAIL, required proc module did not match"; status=1 ;;
  esac
done
echo "  fixtures: $passed passed, $diverged diverged, $waiting waiting (named above)"
if [ "$diverged" -gt 0 ]; then
  status=1
fi
if [ "$passed" -eq 0 ]; then
  echo "  no fixture passed: the gate proves nothing yet"
  status=1
fi

echo
echo "== 2w. The fixtures that passed, lowered for $CROSS_TARGET (held on every host)"
# The hosted module the core comparison reads, from the module the hosted compiler wrote at $1.
cross_core_text() {
  awk "$CALL_TYPES" "$1"
}
# The fixtures with an exception handler (lower_defer_closure, lower_proc_yielded_blocks, lower_indirect_defer,
# lowcross_defer_overflow, lowcross_defer_nested) are compared like the rest: an MSVC target's handler is funclets
# under `__CxxFrameHandler3`, with the `_CxxThrowException` type-info globals, and lower/ensure.iyi writes them as the
# hosted compiler does (NEEDS.md, "MSVC exception handlers"). A nested handler's catchswitch unwinds to the enclosing
# `rescue:` block, and a raise or rethrow inside a handler's body is an `invoke` there (CALL_TYPES joins LLVM's
# two-line invoke), as is a call whose target raises (lowcross_defer_invoke, lowens_invoke).
msvc_handlers="lower_defer_closure lower_proc_yielded_blocks lower_indirect_defer lowcross_defer_overflow lowcross_defer_nested"
for name in lower_defer_closure lower_proc_yielded_blocks lower_indirect_defer; do
  case " $e2e " in
    *" $name "*) ;;
    *) echo "  $name: FAIL, the MSVC handler fixture did not pass the native comparison"; status=1 ;;
  esac
done
# shellcheck disable=SC2086
cross_target_fixtures "$WORK/port$EXE" cross_core_text 0 $e2e || status=1
# The lowcross_* fixtures are compared here only, module and all, for the targets each names; they are not lower_*
# fixtures, so the darwin loop above and the pipeline gate do not read them. lowcross_defer_nested,
# lowcross_defer_invoke, lowcross_defer_marks, lowcross_defer_rethrow_end and lowens_invoke are MSVC's only: their
# darwin and Linux modules number blocks past the landing pads the port does not write.
# lowcross_utf8_name has a non-ASCII def name, whose UTF-8 bytes LLVM writes as `\C3\A9`, each one byte.
# lowprim_float_to_int_checked and _sat convert to 128 bits, which for an MSVC target calls the module's own copy of
# compiler-rt's conversion (lower/primitives.iyi msvc_fixint_fun, msvc_fixint_sat).
cross_target_fixtures "$WORK/port$EXE" cross_core_text 1 lowcross_defer_overflow lowcross_defer_nested lowcross_defer_invoke lowcross_defer_marks lowcross_defer_rethrow_end lowens_invoke lowcross_utf8_name lowprim_float_to_int_checked lowprim_float_to_int_sat || status=1
CROSS_TARGET=x86_64-unknown-linux-gnu cross_target_fixtures "$WORK/port$EXE" cross_core_text 1 lowcross_defer_overflow lowcross_utf8_name || status=1
CROSS_TARGET=aarch64-apple-darwin cross_target_fixtures "$WORK/port$EXE" cross_core_text 1 lowcross_defer_overflow lowcross_utf8_name || status=1
# A def or fun whose raise mark the lowering cannot settle has a call to it inside an MSVC handler's body refused by
# name (lower/helpers.iyi invoke_target?): the hosted answer depends on the order its cleanup ran. A def that calls
# itself (recursive); a def that reads a constant a fun body written before reads where the hosted cleanup may not
# clean it: in a branch it drops (constdead), after a call that never returns (constexit), in a def the fun calls
# (consthelper); every reader of a constant a fun body reaches through a def (constfunreach, also after the
# constant's assignment: constfunassign) or a fun written after (constfunafter) or before (constfunfun); a fun whose
# body the hosted cleanup cleans at a call met before the fun is written, lowered where it is written
# (constfunearly) or not lowered yet at a call inside the handler (constfunlater, and through a second fun:
# constfunnested); a well-known fun lowered on entry (constwellknown). *what* is `def NAME` or `fun NAME`.
# Returns 0 refused by name, 1 lowered (the mark guessed), 2 anything else.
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
  if expected_refusal "$result" "$WORK/$stem.err" src/compiler/lower/pending.iyi "^lower: a call to the $what inside an MSVC handler's body, whose @\[Raises\] mark"; then return 0; fi
  echo "  INVALID: $name failed outside its named refusal"
  awk 'NR <= 8' "$WORK/$stem.err"
  return 2
}
recursive_raises_check() {
  unsettled_raises_check "$1" wait_lowcross_defer_recursive "def count"
}
for unsettled in wait_lowcross_defer_recursive:def:count wait_lowcross_defer_constdead:def:reads_dead wait_lowcross_defer_constexit:def:reads_dead wait_lowcross_defer_consthelper:def:reads_dead wait_lowcross_defer_constfunreach:def:helper wait_lowcross_defer_constfunassign:def:helper wait_lowcross_defer_constfunafter:def:reads_dead wait_lowcross_defer_constfunfun:fun:late_reader wait_lowcross_defer_constfunearly:fun:early wait_lowcross_defer_constfunlater:fun:late wait_lowcross_defer_constfunnested:fun:late wait_lowcross_defer_constwellknown:def:reads_dead wait_lowcross_defer_constfunfolded:fun:late; do
  what="${unsettled#*:}"
  what="${what/:/ }"
  if unsettled_raises_check "$WORK/port$EXE" "${unsettled%%:*}" "$what"; then
    echo "  ${unsettled%%:*}: refused by name"
  else
    echo "  FAIL: ${unsettled%%:*}: the call to the $what inside an MSVC handler's body did not reach its named refusal"
    status=1
  fi
done

echo
echo "== 2b. End to end: each fixture the port lowers identically, built to a native executable and run"
e2e_pass=0
e2e_fail=0
if [ "$HOST_ID" != darwin-arm64 ]; then
  host_limited "lower core: AArch64 Mach-O signature and runtime checks require macOS arm64; $HOST_ID compares IR and emits Mach-O"
fi
if "$IYI" build -o "$WORK_NATIVE/compile_native$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/tool.build.log" 2>&1; then
  for name in $e2e; do
    fixture="$REPO_NATIVE/bench/fixtures/$name.iyi"
    if ! "$WORK/port$EXE" emit "$fixture" "$WORK_NATIVE/$name.oracle.ll" > "$WORK/$name.port.ir" 2> "$WORK/$name.emit.err"; then
      echo "  $name: the port writes no module: $(awk 'NR==1' "$WORK/$name.emit.err")"
      e2e_fail=$((e2e_fail + 1))
      continue
    fi
    if ! "$WORK/compile_native$EXE" "$WORK_NATIVE/$name.port.ir" -o "$WORK_NATIVE/$name.native" > "$WORK/$name.native.log" 2>&1; then
      if grep -q "cannot be rebased" "$WORK/$name.native.log"; then
        echo "  $name: WAITING, the native tool cannot rebase an absolute pointer in a constant: $(awk 'NR==1' "$WORK/$name.native.log")"
        waiting=$((waiting + 1))
        continue
      fi
      echo "  $name: the native tool refuses the port's module: $(awk 'NR==1' "$WORK/$name.native.log")"
      e2e_fail=$((e2e_fail + 1))
      continue
    fi
    if [ "$HOST_ID" != darwin-arm64 ]; then
      echo "  $name: AArch64 Mach-O emitted; native execution is host-limited"
      continue
    fi
    if ! codesign -v --strict "$WORK/$name.native" > /dev/null 2>&1; then
      echo "  $name: FAIL, native signature invalid"
      e2e_fail=$((e2e_fail + 1))
      continue
    fi
    timeout 30 "$WORK/$name.native" > "$WORK/$name.native.out" 2>&1; ns=$?
    timeout 30 "$WORK/$name$EXE" > "$WORK/$name.hosted.out" 2>&1; hs=$?
    if [ "$ns" = "$hs" ] && cmp -s "$WORK/$name.native.out" "$WORK/$name.hosted.out"; then
      echo "  $name: native executable runs to the hosted result (status $hs, stdout identical)"
      e2e_pass=$((e2e_pass + 1))
      case " $required_proc_self " in
        *" $name "*)
          expected=0
          [ "$name" = lowprim_proc_call ] && expected=7
          if [ "$hs" -eq "$expected" ]; then
            proc_executed="$proc_executed $name"
          else
            echo "  $name: FAIL, expected status $expected"
            status=1
          fi
          ;;
      esac
      if [ "$hs" = 7 ]; then
        case " $required_wide " in
          *" $name "*) wide_executed="$wide_executed $name" ;;
        esac
      fi
    else
      echo "  $name: native status $ns, hosted $hs; stdout differs or status differs"
      e2e_fail=$((e2e_fail + 1))
    fi
  done
else
  echo "  the native tool does not build"
  cat "$WORK/tool.build.log"
  e2e_fail=1
fi
echo "  end to end: $e2e_pass fixture(s) run to the hosted result, $e2e_fail failed"
if [ "$e2e_fail" -gt 0 ] || { [ "$HOST_ID" = darwin-arm64 ] && [ "$e2e_pass" -eq 0 ]; }; then
  status=1
fi
if [ "$HOST_ID" = darwin-arm64 ]; then
for name in $required_wide; do
  case " $wide_executed " in
    *" $name "*) echo "  $name: required native and hosted status 7 matched" ;;
    *) echo "  $name: FAIL, required native execution did not match status 7"; status=1 ;;
  esac
done
for name in $required_proc_self; do
  case " $proc_executed " in
    *" $name "*) echo "  $name: required proc executable matched" ;;
    *) echo "  $name: FAIL, required proc executable was not proved"; status=1 ;;
  esac
done
fi

# An external variable's address is a global pointer, not a getter call. Keep
# an ordinary lib function call as a negative case.
echo "== 2b. External library variable address"
pointer_fixture="$REPO_NATIVE/bench/fixtures/wait_lower_pointerof_lib_var.iyi"
pointer_target=()
pointer_output="$WORK_NATIVE/pointer-lib-host$EXE"
if [ "$HOST_ID" != darwin-arm64 ]; then
  pointer_target=(--cross-compile --target aarch64-apple-darwin)
  pointer_output="$WORK_NATIVE/pointer-lib-host.o"
fi
if "$IYI" build ${pointer_target[@]+"${pointer_target[@]}"} --prelude empty --emit llvm-ir --no-debug -o "$pointer_output" "$pointer_fixture" > "$WORK/pointer-lib-host.log" 2>&1 &&
   awk "$CALL_TYPES" "$WORK/pointer-lib-host.ll" > "$WORK/pointer-lib-oracle.ll" &&
   "$WORK/port$EXE" lower "$pointer_fixture" "$WORK_NATIVE/pointer-lib-oracle.ll" > "$WORK/pointer-lib.compare" 2> "$WORK/pointer-lib.err" &&
   awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/pointer-lib.compare" &&
   "$WORK/port$EXE" emit "$pointer_fixture" "$WORK_NATIVE/pointer-lib-oracle.ll" > "$WORK/pointer-lib.ir" 2> "$WORK/pointer-lib-emit.err"; then
  if [ "$HOST_ID" = darwin-arm64 ]; then
    if "$WORK/compile_native$EXE" "$WORK_NATIVE/pointer-lib.ir" -o "$WORK_NATIVE/pointer-lib-native" > "$WORK/pointer-lib-native.log" 2>&1 &&
       codesign -v --strict "$WORK/pointer-lib-native" > /dev/null 2>&1; then
      timeout 30 "$WORK/pointer-lib-host$EXE" > "$WORK/pointer-lib-host.out" 2>&1; hs=$?
      timeout 30 "$WORK/pointer-lib-native" > "$WORK/pointer-lib-native.out" 2>&1; ns=$?
      if [ "$hs" -eq 7 ] && [ "$ns" -eq 7 ] && cmp -s "$WORK/pointer-lib-host.out" "$WORK/pointer-lib-native.out"; then
        echo "  external variable address: IR identical, native and hosted status 7"
      else
        echo "  FAIL: external variable address native status $ns, hosted status $hs"
        status=1
      fi
    else
      echo "  FAIL: external variable address did not link or sign"
      cat "$WORK/pointer-lib-native.log"
      status=1
    fi
  else
    host_limited "external variable address: AArch64 Mach-O execution and signing require macOS arm64; IR comparison passed"
  fi
else
  echo "  FAIL: external variable address did not match hosted IR"
  status=1
fi
if "$WORK/port$EXE" emit "$REPO_NATIVE/bench/fixtures/wait_lower_pointerof_lib_fun.iyi" "$WORK_NATIVE/pointer-lib-oracle.ll" > "$WORK/pointer-lib-fun.out" 2> "$WORK/pointer-lib-fun.err"; then
  echo "  FAIL: pointerof ordinary library function call was accepted"
  status=1
elif grep -Fq 'pointerof of LibC.getpid is not ported yet' "$WORK/pointer-lib-fun.err"; then
  echo "  ordinary library function call: refused by name"
else
  echo "  FAIL: ordinary library function call did not reach its named refusal"
  status=1
fi

if "$IYI" build --prelude empty --no-debug -o "$WORK_NATIVE/float-fraction-host$EXE" "$REPO_NATIVE/bench/fixtures/wait_lowconst_float_fraction.iyi" > "$WORK/float-fraction-host.log" 2>&1 &&
   ! "$WORK/port$EXE" emit "$REPO_NATIVE/bench/fixtures/wait_lowconst_float_fraction.iyi" "$WORK_NATIVE/lowconst_float_nan.oracle.ll" > "$WORK/float-fraction.out" 2> "$WORK/float-fraction.err" &&
   grep -Fq 'constant FRACTION is an operator call' "$WORK/float-fraction.err"; then
  echo "  nonzero float division: hosted accepts, port refuses by name"
else
  echo "  FAIL: nonzero float division did not reach its named refusal"
  status=1
fi

if "$IYI" build --prelude empty --no-debug -o "$WORK_NATIVE/path-float-host$EXE" "$REPO_NATIVE/bench/fixtures/wait_lowconst_path_float.iyi" > "$WORK/path-float-host.log" 2>&1 &&
   ! "$WORK/port$EXE" emit "$REPO_NATIVE/bench/fixtures/wait_lowconst_path_float.iyi" "$WORK_NATIVE/lowconst_path.oracle.ll" > "$WORK/path-float.out" 2> "$WORK/path-float.err" &&
   grep -Fq 'constant ALIAS is a path to another constant' "$WORK/path-float.err"; then
  echo "  float constant alias: hosted accepts, port refuses by name"
else
  echo "  FAIL: float constant alias did not reach its named refusal"
  status=1
fi

class_self_check() {
  "$IYI" build -o "$WORK_NATIVE/port-class-self$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/class-self.build.log" 2>&1 || { cat "$WORK/class-self.build.log"; return 2; }
  "$WORK/port-class-self$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_class_self.iyi" "$WORK_NATIVE/lower_class_self.oracle.ll" > "$WORK/class-self.out" 2> "$WORK/class-self.err" || { cat "$WORK/class-self.err"; return 2; }
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/class-self.out"
}
echo "== 2c. Class self is the metaclass type id, identical to hosted"
if class_self_check; then
  echo "  lower_class_self: IR identical to hosted"
  prove_mutation "class self uses its metaclass id" "$REPO/src/compiler/lower/call.iyi" \
    '        low.last = type_id_value(low, meta)' \
    '        low.last = low.builder.const_int(low.module.types.int32, 0_i64)' -- class_self_check || status=1
else
  echo "FAIL: class self fixture differs from hosted"
  awk 'NR<=12' "$WORK/class-self.err" "$WORK/class-self.out" "$WORK/class-self.build.log"
  status=1
fi

# Hosted match.cr create_match_fun_body over VirtualMetaclassType#each_concrete_type: `~match<Base+.class>` compares
# the runtime id with the metaclass id of Base, then of each subclass depth first. The dispatch on `pick(i).klass` calls
# it for its last (Base's) arm, so the program's status cannot tell; the module can. lower_virtual_metaclass_generic puts
# a generic family below Base (`Mid(T) < Base`, `Leaf(T) < Mid(T)`): the match takes the generic instances' metaclasses
# and leaves out the generic types and the unbound Mid(T) (types.cr collect_subtypes).
# virtual_metaclass_match_check FIXTURE: 0 when the port's module for FIXTURE is the hosted one, 1 when it differs.
virtual_metaclass_match_check() {
  local fixture="${1:-lower_virtual_metaclass_macro}"
  "$IYI" build -o "$WORK_NATIVE/port-vmeta$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/vmeta.build.log" 2>&1 || { cat "$WORK/vmeta.build.log"; return 2; }
  "$WORK/port-vmeta$EXE" lower "$REPO_NATIVE/bench/fixtures/$fixture.iyi" "$WORK_NATIVE/$fixture.oracle.ll" > "$WORK/vmeta.out" 2> "$WORK/vmeta.err" || { cat "$WORK/vmeta.err"; return 2; }
  grep -Eq '^define .*@"~match<Base\+\.class>"' "$WORK/$fixture.oracle.ll" || { echo "INVALID: the hosted module of $fixture has no ~match<Base+.class>"; return 2; }
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/vmeta.out"
}
echo "== 2c1. A virtual metaclass match is each subtype's metaclass id, identical to hosted"
if virtual_metaclass_match_check lower_virtual_metaclass_macro; then
  echo "  lower_virtual_metaclass_macro: IR identical to hosted"
  prove_mutation "a virtual metaclass match compares the metaclass ids for inequality" "$REPO/src/compiler/lower/cast.iyi" \
    '        is_meta = low.builder.icmp(IntPredicate::EQ, type_id_value(low, meta.as(Type)), param_tid)' \
    '        is_meta = low.builder.icmp(IntPredicate::NE, type_id_value(low, meta.as(Type)), param_tid)' -- virtual_metaclass_match_check lower_virtual_metaclass_macro || status=1
  prove_mutation "a virtual metaclass match combines the metaclass ids with AND" "$REPO/src/compiler/lower/cast.iyi" \
    '          acc = low.builder.bitwise_or(prior, is_meta)' \
    '          acc = low.builder.bitwise_and(prior, is_meta)' -- virtual_metaclass_match_check lower_virtual_metaclass_macro || status=1
else
  echo "FAIL: the virtual metaclass fixture differs from hosted"
  awk 'NR<=12' "$WORK/vmeta.err" "$WORK/vmeta.out" "$WORK/vmeta.build.log"
  status=1
fi
if virtual_metaclass_match_check lower_virtual_metaclass_generic; then
  echo "  lower_virtual_metaclass_generic: IR identical to hosted"
  prove_mutation "a virtual metaclass match leaves out the generic instances" "$REPO/src/compiler/lower/cast.iyi" \
    '        next if sub.is_a?(GenericClassType) || TypeQueries.unbound?(sub)' \
    '        next if sub.is_a?(GenericClassType) || TypeQueries.unbound?(sub) || sub.is_a?(GenericClassInstanceType)' \
    -- virtual_metaclass_match_check lower_virtual_metaclass_generic || status=1
  prove_mutation "a virtual metaclass match keeps the unbound instances" "$REPO/src/compiler/lower/cast.iyi" \
    '        next if sub.is_a?(GenericClassType) || TypeQueries.unbound?(sub)' \
    '        next if sub.is_a?(GenericClassType)' -- virtual_metaclass_match_check lower_virtual_metaclass_generic || status=1
  prove_mutation "a virtual metaclass match keeps the generic types" "$REPO/src/compiler/lower/cast.iyi" \
    '        next if sub.is_a?(GenericClassType) || TypeQueries.unbound?(sub)' \
    '        next if TypeQueries.unbound?(sub)' -- virtual_metaclass_match_check lower_virtual_metaclass_generic || status=1
else
  echo "FAIL: the generic virtual metaclass fixture differs from hosted"
  awk 'NR<=12' "$WORK/vmeta.err" "$WORK/vmeta.out" "$WORK/vmeta.build.log"
  status=1
fi

and_effect_check() {
  "$IYI" build -o "$WORK_NATIVE/port-and-effect$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/and-effect.build.log" 2>&1 || { cat "$WORK/and-effect.build.log"; return 2; }
  local result=0
  "$WORK/port-and-effect$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_and_effect.iyi" "$WORK_NATIVE/lower_and_effect.oracle.ll" > "$WORK/and-effect.out" 2> "$WORK/and-effect.err" || result=$?
  if [ "$result" -ne 0 ]; then
    if core_expected_refusal "$result" "$WORK/and-effect.err" lower_and_effect src/compiler/lower/pending.iyi '^lower: a typed && or \|\| has no recorded expansion \(hosted cleanup_transformer\.cr: transform\(ExpandableNode\)\)$'; then return 1; fi
    echo 'INVALID: and-effect failed outside the expected refusal'
    cat "$WORK/and-effect.out" "$WORK/and-effect.err"
    return 2
  fi
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/and-effect.out"
}
echo "== 2c2. Nested && and || lower the typed expansion"
if and_effect_check; then
  echo "  lower_and_effect: IR identical to hosted"
  prove_mutation "an and ignores its typed expansion" "$REPO/src/compiler/lower/lower.iyi" \
    '  recorded = low.analysed.expansions[node]?' \
    '  recorded = nil' -- and_effect_check || status=1
else
  echo "FAIL: and effect fixture differs from hosted"
  awk 'NR<=12' "$WORK/and-effect.err" "$WORK/and-effect.out" "$WORK/and-effect.build.log"
  status=1
fi

echo "== 2c3. A pool started outside the iyi prelude checks nothing"
# Hosted iyi_preempt_on? (codegen.cr:3071-3081) needs the iyi prelude: under --prelude empty a kept
# IyiWorkers.start turns nothing on, and visit(FunDef) drops __iyi_preempt (codegen.cr:858-861). The fixture has
# the rest of what turns checks on (the started pool, the thread-local word, a def with a loop), so only the
# missing iyi prelude keeps them off. The port's module must be the hosted one, function by function, with no
# __iyi_preempt in either.
pool_oracle() {
  local target=() output="$WORK_NATIVE/preempt_pool$EXE"
  if [ "$HOST_ID" != darwin-arm64 ]; then target=(--cross-compile --target aarch64-apple-darwin); output="$WORK_NATIVE/preempt_pool.o"; fi
  "$IYI" build ${target[@]+"${target[@]}"} --prelude empty --emit llvm-ir --no-debug -o "$output" "$REPO_NATIVE/bench/fixtures/preempt_pool.iyi" > "$WORK/pool.oracle.log" 2>&1 &&
    [ -s "$WORK/preempt_pool.ll" ] && awk "$CALL_TYPES" "$WORK/preempt_pool.ll" > "$WORK/preempt_pool.oracle.ll"
}
pool_check() {
  "$IYI" build -o "$WORK_NATIVE/port-pool$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/pool.build.log" 2>&1 || { cat "$WORK/pool.build.log"; return 2; }
  if ! "$WORK/port-pool$EXE" lower "$REPO_NATIVE/bench/fixtures/preempt_pool.iyi" "$WORK_NATIVE/preempt_pool.oracle.ll" > "$WORK/pool.out" 2> "$WORK/pool.err"; then
    echo "decisive: preempt_pool: $(refusal_note 1 "$WORK/pool.err")"
    return 1
  fi
  if ! awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); if (a[2] == b[2] && b[2] > 0) ok=1 } END { exit !ok }' "$WORK/pool.out"; then
    echo "decisive: preempt_pool: $(awk '/^SUMMARY/' "$WORK/pool.out")"
    return 1
  fi
  if grep -q '__iyi_preempt' "$WORK/pool.out"; then echo 'decisive: preempt_pool: the port carries __iyi_preempt'; return 1; fi
  return 0
}
if ! pool_oracle || grep -q '__iyi_preempt' "$WORK/preempt_pool.oracle.ll"; then
  echo "FAIL: the hosted preempt_pool module is missing or carries __iyi_preempt"
  awk 'NR<=12' "$WORK/pool.oracle.log"
  status=1
elif pool_check; then
  echo "  preempt_pool: identical to hosted, no __iyi_preempt"
  prove_mutation "a pool outside the iyi prelude keeps __iyi_preempt" "$REPO/src/compiler/lower/lower.iyi" \
    '  if node.name == "__iyi_preempt" && !preempt_on?(low)' \
    '  if false' -- pool_check || status=1
  prove_mutation "a pool outside the iyi prelude turns the checks on" "$REPO/src/compiler/lower/preempt.iyi" \
    '  return false unless prog.iyi_prelude?' \
    '  return false unless true' -- pool_check || status=1
else
  echo "FAIL: preempt_pool differs from hosted"
  awk 'NR<=12' "$WORK/pool.out" "$WORK/pool.err" "$WORK/pool.build.log"
  status=1
fi

echo "== 2c3b. Loop back-edge preemption checks, under the iyi prelude"
# Each bench/fixtures/lowpre_*.iyi is built against the minimal pool prelude
# (bench/fixtures/lower_preempt_prelude) by hosted (--single-module --emit llvm-ir) and by the port
# (compile_native --pipeline typed --prelude --emit ir), for aarch64-apple-darwin and
# x86_64-unknown-linux-gnu. The hosted module is written in the port's text form (bench/lib/preempt_norm.sh)
# and both are printed through the port's oracle; bench/lib/preempt_compare.py judges them. Every function
# must be identical, and the loop-ID metadata and the preemption globals too, except what is known to differ
# outside preemption: `main` (the prelude's __iyi_main declaration), and on x86_64 Linux the thread-local word,
# which the port reads through the accessor `*IyiWorkers::preempt` where hosted reads the thread pointer
# inline (lower/NEEDS.md, globals row 7): the accessor is the port's alone, and `*IyiWorkers::start:Nil`, which
# writes the word. An exempt function must still have hosted's checks, loop IDs and callees. The fixtures'
# intent is checked in hosted's module: which functions check (a `preempt_resume` block) and which do not.
# x86_64-pc-windows-msvc is not compared: compile_native emits darwin, Linux and wasm only, and no other
# port driver reads a prelude. Neither are aarch64 Linux (`mrs tpidr_el0`) and x86_64 darwin (the accessor at
# each back-edge): compile_native has no program target for them. Not covered: a class variable's initialiser
# made from inside a checking def (make_cvar_init_function keeps that def's answer); the fixtures' initialisers
# run from main, whose answer is off either way.
. "$REPO/bench/lib/preempt_norm.sh"
PREEMPT_TARGETS="aarch64-apple-darwin x86_64-unknown-linux-gnu"
PREEMPT_FIXTURES="lowpre_while lowpre_nopreempt lowpre_fib lowpre_cover"
# `checked=` and `plain=`: `;`-separated fnmatch patterns of function names (bench/lib/preempt_compare.py).
preempt_expect() {
  case "$1" in
    lowpre_while) echo 'checked="*count<Int32>:Int32" plain="*Library::sum_to<Int32>:Int32$runtime";__iyi_main ids=yes' ;;
    lowpre_nopreempt) echo 'checked="*total<Int32>:Int32" plain="*quiet<Int32>:Int32" ids=yes' ;;
    lowpre_fib) echo 'checked="*fib<Int32>:Int32";"*even?<Int32>:Bool";"*odd?<Int32>:Bool" plain=__iyi_main ids=no' ;;
    lowpre_cover) echo 'checked="~procProc(Int32,*lowpre_cover.iyi:15";"~procProc(Int32,*lowpre_cover.iyi:22";"*Box^Reference::new:Box" plain=spin;"~Holder::total:init";"*QuietBox::new:QuietBox" ids=yes' ;;
  esac
}
preempt_oracles() {
  local f t
  "$IYI" build -o "$WORK_NATIVE/preempt-drv$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/preempt.drv.log" 2>&1 || { cat "$WORK/preempt.drv.log"; return 2; }
  for t in $PREEMPT_TARGETS; do
    mkdir -p "$WORK/pre-$t"
    for f in $PREEMPT_FIXTURES; do
      IYI_PATH="$(native_path "$REPO/bench/fixtures/lower_preempt_prelude")" "$IYI" build --cross-compile --target "$t" --single-module --emit llvm-ir --no-debug \
        -o "$WORK_NATIVE/pre-$t/$f.o" "$REPO_NATIVE/bench/fixtures/$f.iyi" > "$WORK/pre-$t/$f.hosted.log" 2>&1 || { cat "$WORK/pre-$t/$f.hosted.log"; return 2; }
      preempt_norm "$WORK/pre-$t/$f.ll" "$WORK/pre-$t/$f.rw.ll" || return 2
      "$WORK/preempt-drv$EXE" oracle "$WORK_NATIVE/pre-$t/$f.rw.ll" > "$WORK/pre-$t/$f.hostnorm" 2> "$WORK/pre-$t/$f.oracle.err" || { cat "$WORK/pre-$t/$f.oracle.err"; return 2; }
    done
  done
}
preempt_check() {
  local f t verdict=0
  "$IYI" build -o "$WORK_NATIVE/preempt-cn$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/preempt.cn.log" 2>&1 || { cat "$WORK/preempt.cn.log"; return 2; }
  for t in $PREEMPT_TARGETS; do
    for f in $PREEMPT_FIXTURES; do
      if ! IYI_PATH="$(native_path "$REPO/bench/fixtures/lower_preempt_prelude")" "$WORK/preempt-cn$EXE" "$REPO_NATIVE/bench/fixtures/$f.iyi" -o "$WORK_NATIVE/pre-$t/$f.ir" \
          --pipeline typed --prelude --emit ir --target "$t" > "$WORK/pre-$t/$f.port.log" 2>&1; then
        echo "decisive: $f $t: the port did not lower: $(awk 'NR==1' "$WORK/pre-$t/$f.port.log")"
        return 1
      fi
      "$WORK/preempt-drv$EXE" oracle "$WORK_NATIVE/pre-$t/$f.ir" > "$WORK/pre-$t/$f.portnorm" 2> "$WORK/pre-$t/$f.portnorm.err" || { echo "decisive: $f $t: the port's module does not parse: $(awk 'NR==1' "$WORK/pre-$t/$f.portnorm.err")"; return 1; }
      local judged=0
      PREEMPT_EXPECT="$(preempt_expect "$f")" "$PY" "$(native_path "$REPO/bench/lib/preempt_compare.py")" \
        "$(native_path "$WORK/pre-$t/$f.hostnorm")" "$(native_path "$WORK/pre-$t/$f.portnorm")" \
        "$(native_path "$WORK/pre-$t/$f.rw.ll")" "$(native_path "$WORK/pre-$t/$f.ir")" "$t" "$f" || judged=$?
      # 1 is a difference; anything else (a crash of the script) is no verdict, never a caught mutation.
      case "$judged" in
        0) ;;
        1) verdict=1 ;;
        *) echo "  $f $t: the comparison could not judge (exit $judged)"; return 2 ;;
      esac
    done
  done
  return "$verdict"
}
if ! preempt_oracles; then
  echo "FAIL: the hosted preemption modules could not be made"
  status=1
elif preempt_check; then
  prove_mutation "a back-edge loses its mark" "$REPO/src/compiler/lower/preempt.iyi" \
    '  branch.loop_mark = loop_id(low, header) if marked' \
    '  branch.loop_mark = loop_id(low, header) if false' -- preempt_check || status=1
  prove_mutation "a loop's second back-edge takes a new loop ID" "$REPO/src/compiler/lower/preempt.iyi" \
    '  return header.loop_id if header.loop_id > 0' \
    '  return header.loop_id if false' -- preempt_check || status=1
  prove_mutation "a next in a while is not a back-edge" "$REPO/src/compiler/lower/lower.iyi" \
    '  back_edge(low, target.as(Block))' \
    '  low.builder.br(target.as(Block))' -- preempt_check || status=1
  prove_mutation "the checks name the slot instead of the word" "$REPO/src/compiler/lower/preempt.iyi" \
    '    name = cvar_global_name(owner, w.name)' \
    '    name = cvar_global_name(owner, "@@preempt_slot")' -- preempt_check || status=1
  prove_mutation "the Linux anchor reads a GOT offset, not the TP offset" "$REPO/src/compiler/lower/preempt.iyi" \
    '"movq $$${1:P}@TPOFF, $0"' \
    '"movq $$${1:P}@GOTTPOFF, $0"' -- preempt_check || status=1
  prove_mutation "darwin anchors every check at the entry, not outside its loop" "$REPO/src/compiler/lower/preempt.iyi" \
    '    return nil if header < 0' \
    '    return nil' -- preempt_check || status=1
  prove_mutation "a @[NoPreempt] def checks" "$REPO/src/compiler/lower/preempt.iyi" \
    '  return false if d.no_preempt' \
    '  return false if false' -- preempt_check || status=1
  prove_mutation "an inlined @[NoPreempt] def keeps the caller's checks" "$REPO/src/compiler/lower/call.iyi" \
    '  frame.iyi_preempt = false if def_node.no_preempt' \
    '  frame.iyi_preempt = false if false' -- preempt_check || status=1
  prove_mutation "a splat call's expansion drops @[NoPreempt]" "$REPO/src/compiler/semantic/default_arguments.iyi" \
    '    wrapper.no_preempt = rec_def.no_preempt' \
    '    wrapper.no_preempt = false' -- preempt_check || status=1
  prove_mutation "an omitted default's expansion drops @[NoPreempt]" "$REPO/src/compiler/semantic/default_arguments.iyi" \
    "$(printf '    wrapper.share_annotated = rec_def.share_annotated\n    wrapper.no_preempt = rec_def.no_preempt')" \
    "$(printf '    wrapper.share_annotated = rec_def.share_annotated\n    wrapper.no_preempt = false')" -- preempt_check || status=1
  prove_mutation "a program file's fun checks" "$REPO/src/compiler/lower/preempt.iyi" \
    '  return false if external' \
    '  return false if false' -- preempt_check || status=1
  prove_mutation "the prelude is not a runtime file" "$REPO/src/compiler/lower/preempt.iyi" \
    '  name == "prelude.iyi" ||' \
    '  name == "no-prelude.iyi" ||' -- preempt_check || status=1
  prove_mutation "a runtime copy keeps the library def's name" "$REPO/src/compiler/lower/fun.iyi" \
    '  name = name + "$runtime" if runtime_copy' \
    '  name = name + "" if runtime_copy' -- preempt_check || status=1
  prove_mutation "a recursive def's entry is not marked" "$REPO/src/compiler/lower/preempt.iyi" \
    '    next unless cyclic[pair[1]]' \
    '    next' -- preempt_check || status=1
  prove_mutation "an instance variable initialiser drops the answer of the def it runs in" "$REPO/src/compiler/lower/primitives.iyi" \
    '      low.current_context.inherit_preempt(cur)' \
    '      low.current_context.inherit_preempt(nil)' -- preempt_check || status=1
  prove_mutation "the new an @[NoPreempt] initialize makes checks" "$REPO/src/compiler/semantic/top_level.iyi" \
    '      new_def.no_preempt = node.no_preempt' \
    '      new_def.no_preempt = false' -- preempt_check || status=1
else
  echo "FAIL: a preemption fixture differs from hosted"
  awk 'NR<=12' "$WORK/preempt.cn.log"
  status=1
fi

echo "== 2c3c. Preemption against the real prelude: which functions check, the runtime copies, the proc literals"
# The 2c3b fixtures use a minimal pool prelude. Here two programs that run a pooled spawn whose loop checks are built
# against the real one, src/iyi, by hosted (--single-module --emit llvm-ir) and by the port (compile_native
# --pipeline typed --prelude --emit ir), both with IYI_PATH=$REPO/src, for the 2c3b targets. The oracle parser cannot
# read hosted's real-prelude module, so bench/lib/preempt_sets.py reads both modules' raw text and requires three
# sets of function names to be hosted's: the functions holding a `preempt_resume` block, the `$runtime` copies, and
# the proc literals. The runtime's files (lower/preempt.iyi `runtime_def?`) are known by their names, which come from
# the prelude's `require "./concurrency"`: hosted expands each required path (iyi_path.cr
# find_in_path_relative_to_dir), so the name has no `./` and the scheduler's own loops do not check
# (preempt_group). preempt_paths requires its worker through `lib/../`, and the worker's checking def and proc
# literal spell the collapsed name. preempt_imports imports its module through the IYI_PATH entry
# bench/fixtures/preempt_paths/lib/../mods: hosted expands only a require's path, so that name keeps `lib/../mods`.
# preempt_paths_root builds preempt_paths again with its root spelled bench/fixtures/./preempt_paths/lib/../../:
# hosted expands the root as well, so the root's proc literals are named after bench/fixtures/preempt_paths.iyi.
# Each fixture's intent is checked in hosted's module: `group_expect` gives the
# start of a checking function's name and a file name a proc literal's name must hold. The prelude's proc literals
# written inside a `{% if %}` are named after the site's line (hosted `expanded_location`), not the expansion's.
GROUP_FIXTURES="preempt_group preempt_paths preempt_imports preempt_paths_root"
group_expect() {
  case "$1" in
    preempt_group) echo '*work<Int32>:Int32' '/iyi/concurrency.iyi:' ;;
    preempt_paths) echo '*paths_work<Int32>:Int32' '/preempt_paths/worker.iyi:' ;;
    preempt_imports) echo '*PreemptImod^PreemptImod::imod_work<Int32>:Int32' '/preempt_paths/lib/../mods/preempt_imod.iyi:' ;;
    preempt_paths_root) echo '*paths_work<Int32>:Int32' 'fixtures/preempt_paths.iyi:' ;;
  esac
}
group_file() {
  case "$1" in
    preempt_paths_root) echo "$REPO_NATIVE/bench/fixtures/./preempt_paths/lib/../../preempt_paths.iyi" ;;
    *) echo "$REPO_NATIVE/bench/fixtures/$1.iyi" ;;
  esac
}
group_path() {
  local sep=:
  [ "$HOST_OS" = windows ] && sep=';'
  case "$1" in
    preempt_imports) echo "$REPO_NATIVE/bench/fixtures/preempt_paths/lib/../mods$sep$REPO_NATIVE/src" ;;
    *) native_path "$REPO/src" ;;
  esac
}
group_oracles() {
  local f t
  for t in $PREEMPT_TARGETS; do
    mkdir -p "$WORK/grp-$t"
    for f in $GROUP_FIXTURES; do
      IYI_PATH="$(group_path "$f")" "$IYI" build --cross-compile --target "$t" --single-module --emit llvm-ir --no-debug \
        -o "$WORK_NATIVE/grp-$t/$f.o" "$(group_file "$f")" > "$WORK/grp-$t/$f.hosted.log" 2>&1 &&
        [ -s "$WORK/grp-$t/$f.ll" ] || { cat "$WORK/grp-$t/$f.hosted.log"; return 2; }
    done
  done
}
group_check() {
  local f t verdict=0 judged expect
  "$IYI" build -o "$WORK_NATIVE/group-cn$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/group.cn.log" 2>&1 || { cat "$WORK/group.cn.log"; return 2; }
  for t in $PREEMPT_TARGETS; do
    for f in $GROUP_FIXTURES; do
      if ! IYI_PATH="$(group_path "$f")" "$WORK/group-cn$EXE" "$(group_file "$f")" -o "$WORK_NATIVE/grp-$t/$f.ir" \
          --pipeline typed --prelude --emit ir --target "$t" > "$WORK/grp-$t/$f.port.log" 2>&1; then
        echo "decisive: $f $t: the port did not lower: $(awk 'NR==1' "$WORK/grp-$t/$f.port.log")"
        return 1
      fi
      read -r -a expect <<< "$(group_expect "$f")"
      judged=0
      "$PY" "$(native_path "$REPO/bench/lib/preempt_sets.py")" "$(native_path "$WORK/grp-$t/$f.ll")" \
        "$(native_path "$WORK/grp-$t/$f.ir")" "$f $t" "${expect[0]}" "${expect[1]}" || judged=$?
      # 1 is a difference; anything else (a crash of the script, a hosted module without the fixture's intent) is no
      # verdict, never a caught mutation.
      case "$judged" in
        0) ;;
        1) verdict=1 ;;
        *) echo "  $f $t: the comparison could not judge (exit $judged)"; return 2 ;;
      esac
    done
  done
  return "$verdict"
}
if ! group_oracles; then
  echo "FAIL: the hosted real-prelude preemption modules could not be made"
  status=1
elif group_check; then
  prove_mutation "a relative require keeps its ./ in the file's name" "$REPO/src/compiler/loader.iyi" \
    '      cleaned = Loader.collapse(cleaned) if expand' \
    '      cleaned = Loader.collapse(cleaned) if false' -- group_check || status=1
  prove_mutation "an import's candidate is collapsed" "$REPO/src/compiler/loader.iyi" \
    '      cleaned = Loader.collapse(cleaned) if expand' \
    '      cleaned = Loader.collapse(cleaned) if true' -- group_check || status=1
  prove_mutation "a .. in a required path takes nothing off" "$REPO/src/compiler/loader.iyi" \
    '          parts.pop' \
    '          parts << seg' -- group_check || status=1
  prove_mutation "the root file keeps its . and .. in its name" "$REPO/src/compiler/loader.iyi" \
    '    cleaned_root = Loader.collapse(Loader.clean_path(root_file))' \
    '    cleaned_root = Loader.clean_path(root_file)' -- group_check || status=1
  prove_mutation "a proc literal a macro wrote is named after its line in the expansion" "$REPO/src/compiler/lower/proc.iyi" \
    '":" + loc.expanded_line.to_s' \
    '":" + loc.line_number.to_s' -- group_check || status=1
  prove_mutation "an inline macro's expansion forgets its site" "$REPO/src/compiler/semantic/inline_macros.iyi" \
    '  parser.macro_site_line = site_line' \
    '  parser.macro_site_line = 0' -- group_check || status=1
else
  echo "FAIL: the real-prelude preemption sets differ from hosted"
  awk 'NR<=12' "$WORK/group.cn.log"
  status=1
fi

echo "== 2c4. Captured generic output inside a group"
bash "$REPO/bench/selfhost_lower_group_output_exercise.sh" || status=1

module_floor_file="$REPO/bench/selfhost_lower_core_module.floor"
module_floor="$(awk 'NR==1 { print $1 }' "$module_floor_file" 2>/dev/null)"
module_floor="${module_floor:-0}"
echo "  module-level: $module_same identical to the hosted module, $module_differ differ (type-id constants, NEEDS.md row 16)"
if [ -n "${LOWER_MODULE_RAISE:-}" ] && [ "$module_same" -gt "$module_floor" ]; then
  echo "$module_same" > "$module_floor_file"
  module_floor="$module_same"
  echo "  wrote the module-level floor: $module_same"
fi
if [ "$module_same" -lt "$module_floor" ]; then
  echo "  FAIL: module-level identity fell below its floor ($module_same < $module_floor)"
  status=1
fi
echo
echo "== 3. Mutation proofs: the gate must catch each patch to the ported code"
# The check rebuilds the driver from the patched source and requires the nil fixture
# to match the hosted module exactly, and the context checks to hold. It returns 0 only
# on the unmutated behaviour.
CORE_CHECK_FIXTURES="lower_nil lower_int lower_bool lower_assign lower_if lower_char lower_while lower_while_true lower_break lower_unless lower_fold lower_cond_int lower_return lower_return_bare lower_return_last lower_typedecl lower_typedecl_nil lower_fun_nil lower_fun_unused lower_implicit_self lower_fun_iyi lower_uint64_big lower_proc_literal lower_uninitialized lower_uninitialized_value lower_class_new lower_cast lower_assign_param lower_isa_union lower_trait lower_nilable_reference_union_assign lower_union_consumers lower_union_block_jumps"
CORE_CHECK_FIXTURES="$CORE_CHECK_FIXTURES lower_trait_assoc lower_negated_is_a lower_folded_nil_branch lower_proc_return_upcast lower_dispatch_block lower_yield_captured_block lower_sizeof_generic lower_symbol_order lowconst_path_scope lowconst_path_scope_fold lowconst_runtime_init"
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

# A failed mutant build or unrelated refusal is not a caught parity change.
proc_ir_mutant_check() {
  local name="$1"
  if ! "$IYI" build -o "$WORK_NATIVE/proc-ir-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/proc-ir-mut.build.log" 2>&1; then
    echo "INVALID: proc IR mutant driver did not build"
    cat "$WORK/proc-ir-mut.build.log"
    return 2
  fi
  if ! "$WORK/proc-ir-mut$EXE" lower "$REPO_NATIVE/bench/fixtures/$name.iyi" "$WORK_NATIVE/$name.oracle.ll" > "$WORK/proc-ir-mut.out" 2>&1; then
    echo "INVALID: proc IR mutant could not lower $name"
    cat "$WORK/proc-ir-mut.out"
    return 2
  fi
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); if (a[2] == b[2] && b[2] > 0 && c[2] == 1) ok=1 } END { exit !ok }' "$WORK/proc-ir-mut.out"
}

proc_result_standin_mutant_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/proc-st-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/proc-st-mut.build.log" 2>&1; then
    echo "INVALID: proc return stand-in mutant driver did not build"
    cat "$WORK/proc-st-mut.build.log"
    return 2
  fi
  "$WORK/proc-st-mut$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_closure_self_class.iyi" "$WORK_NATIVE/lower_closure_self_class.oracle.ll" > "$WORK/proc-st-mut.out" 2>&1
  local result=$?
  if [ "$result" -eq 0 ]; then return 0; fi
  if port_refusal "$result" "$WORK/proc-st-mut.out" && grep -Eq "undefined method .count. for Int32" "$WORK/proc-st-mut.out"; then return 1; fi
  echo "INVALID: proc return stand-in mutant failed for another reason"
  cat "$WORK/proc-st-mut.out"
  return 2
}

prove_mutation "captured parameter names lose priority to closure fields" "$REPO/src/compiler/lower/fun.iyi" \
  'fn.name_param(fn.param(first + i), target.args[i].name)' 'nil' -- proc_ir_mutant_check lower_closure_self_nested || status=1
prove_mutation "aggregate proc call joins values instead of branch-local addresses" "$REPO/src/compiler/lower/primitives.iyi" \
  'aggregate = passed_by_value?(result_type)' 'aggregate = false' -- proc_ir_mutant_check lower_closure_self_struct || status=1
prove_mutation "proc call stand-in always returns Int32" "$REPO/bench/lib/primitive_stand_in.iyi" \
  'proc_call = primitive_def("call", [Arg.new("args", nil, Splat.new(Path.new("T")))] of Arg, Path.new("R"), "proc_call")' \
  'proc_call = primitive_def("call", [Arg.new("args", nil, Splat.new(Path.new("T")))] of Arg, Path.new("Int32"), "proc_call")' -- proc_result_standin_mutant_check || status=1

folded_const_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/const-fold-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/const-fold-mut.log" 2>&1; then
    cat "$WORK/const-fold-mut.log" | tee "$WORK/m.invalid"
    return 2
  fi
  # An unfolded constant is initialised at run time, which needs the prelude's once entry: the empty prelude's
  # named refusal of it is the difference.
  if ! "$WORK/const-fold-mut$EXE" lower "$REPO_NATIVE/bench/fixtures/lowconst_fold_int.iyi" "$WORK_NATIVE/lowconst_fold_int.oracle.ll" > "$WORK/const-fold-mut.out" 2>&1; then
    if grep -q '__iyi_once is not declared in the module' "$WORK/const-fold-mut.out"; then
      echo "decisive: the constant is initialised at run time (__iyi_once refused)"
      return 1
    fi
    cat "$WORK/const-fold-mut.out"
    return 2
  fi
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); if (a[2] != b[2] || b[2] == 0 || c[2] != 1) bad=1; n++ } END { exit (bad || n == 0) }' "$WORK/const-fold-mut.out"
}
prove_mutation "integer constant expressions are not folded" "$REPO/src/compiler/lower/const.iyi" \
  '  return nil unless result.is_a?(MathValue)' '  return nil unless false && result.is_a?(MathValue)' -- folded_const_check || status=1

# An integer constant whose expression reads another module's constant folds through that path, as the hosted
# MathInterpreter's lookup does. A fold that cannot read paths leaves the operator call to its named refusal.
path_fold_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/const-pathfold-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/const-pathfold-mut.log" 2>&1; then
    cat "$WORK/const-pathfold-mut.log" | tee "$WORK/m.invalid"
    return 2
  fi
  local result=0
  "$WORK/const-pathfold-mut$EXE" lower "$REPO_NATIVE/bench/fixtures/lowconst_path_fold.iyi" "$WORK_NATIVE/lowconst_path_fold.oracle.ll" > "$WORK/const-pathfold-mut.out" 2>"$WORK/const-pathfold-mut.err" || result=$?
  if [ "$result" -ne 0 ]; then
    core_expected_refusal "$result" "$WORK/const-pathfold-mut.err" lowconst_path_fold src/compiler/lower/pending.iyi '^lower: constant Connection::SIZE is an operator call: ' && return 1
    echo 'INVALID: path-fold probe failed outside its expected refusal'
    cat "$WORK/const-pathfold-mut.out" "$WORK/const-pathfold-mut.err"
    return 2
  fi
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); if (a[2] != b[2] || b[2] == 0 || c[2] != 1) bad=1; n++ } END { exit (bad || n == 0) }' "$WORK/const-pathfold-mut.out"
}
prove_mutation "an integer constant's fold does not read constant paths" "$REPO/src/compiler/lower/const.iyi" \
  '  MathInterpreter.new(nil, ConstPaths.new(low, namespace.as(ModuleType))).interpret(const.value)' \
  '  MathInterpreter.new.interpret(const.value)' -- path_fold_check || status=1
# Every path a fold reads is looked up from the namespace of the constant being folded (hosted math_interpreter.cr:171),
# also inside another constant's value: lowconst_path_scope (`Y` is not visible from B, so B::Z is initialised at run
# time by `~B::Z:const_init`) and lowconst_path_scope_fold (`Y` is B::Y, so B::Z folds to 22) are in
# CORE_CHECK_FIXTURES. An integer operator constant whose fold fails is initialised at run time, not refused.
prove_mutation "a fold resolves a path where it is written, not from the folded constant's namespace" "$REPO/src/compiler/lower/const.iyi" \
  '    target = low.analysed.program.lookup_type_path?(path, namespace)' '    target = low.analysed.target_const?(path)' -- lower_core_check || status=1
prove_mutation "an integer operator constant whose fold fails is refused as foldable" "$REPO/src/compiler/lower/const.iyi" \
  '          return unless folded.is_a?(MathError) && folded.as(MathError).refused' '          return unless folded.is_a?(MathError)' -- lower_core_check lowconst_path_scope '^lower: constant B::Z is an operator call: ' || status=1

# A primitive operator on constants is folded by LLVM's builder in the hosted initialiser, which the port's builder
# does not do for a float: the float division stays refused by name even though `/` has a def. An integer operator
# constant whose fold the port refused (wait_lowconst_call_operand: hosted may expand the call `two` as a macro) is
# refused by name too.
operator_refusal_check() {
  local fixture="${1:-wait_lowconst_float_fraction}" name="${2:-FRACTION}"
  if ! "$IYI" build -o "$WORK_NATIVE/const-primop-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/const-primop-mut.log" 2>&1; then
    cat "$WORK/const-primop-mut.log" | tee "$WORK/m.invalid"
    return 2
  fi
  local result=0
  "$WORK/const-primop-mut$EXE" emit "$REPO_NATIVE/bench/fixtures/$fixture.iyi" "$WORK_NATIVE/lowconst_float_nan.oracle.ll" > "$WORK/const-primop-mut.out" 2>"$WORK/const-primop-mut.err" || result=$?
  [ "$result" -eq 0 ] && return 1
  if expected_refusal "$result" "$WORK/const-primop-mut.err" src/compiler/lower/pending.iyi "^lower: constant $name is an operator call: "; then
    return 0
  fi
  echo "INVALID: $fixture: operator probe failed outside its expected refusal"
  cat "$WORK/const-primop-mut.err"
  return 2
}
prove_mutation "a primitive operator constant is initialised at run time instead of refused" "$REPO/src/compiler/lower/const.iyi" \
  '          return unless target.as(Def).body.is_a?(Primitive)' '          return' -- operator_refusal_check || status=1
prove_mutation "an integer operator constant the port's fold refused is initialised at run time" "$REPO/src/compiler/lower/const.iyi" \
  '          return unless folded.is_a?(MathError) && folded.as(MathError).refused' '          return' -- operator_refusal_check wait_lowconst_call_operand X || status=1

float_zero_division_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/const-float-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/const-float-mut.log" 2>&1; then
    cat "$WORK/const-float-mut.log" | tee "$WORK/m.invalid"
    return 2
  fi
  "$WORK/const-float-mut$EXE" lower "$REPO_NATIVE/bench/fixtures/lowconst_float_nan.iyi" "$WORK_NATIVE/lowconst_float_nan.oracle.ll" > "$WORK/const-float-mut.out" 2>&1 || { cat "$WORK/const-float-mut.out"; return 2; }
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); if (a[2] != b[2] || b[2] == 0 || c[2] != 1) bad=1; n++ } END { exit (bad || n == 0) }' "$WORK/const-float-mut.out"
}
prove_mutation "float zero division is not folded in its initializer" "$REPO/src/compiler/lower/const.iyi" \
  '  v = float_zero_division(low, const)' '  v = nil' -- float_zero_division_check || status=1

constant_path_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/const-path-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/const-path-mut.log" 2>&1; then
    cat "$WORK/const-path-mut.log" | tee "$WORK/m.invalid"
    return 2
  fi
  local result=0
  "$WORK/const-path-mut$EXE" lower "$REPO_NATIVE/bench/fixtures/lowconst_path.iyi" "$WORK_NATIVE/lowconst_path.oracle.ll" > "$WORK/const-path-mut.out" 2>"$WORK/const-path-mut.err" || result=$?
  if [ "$result" -ne 0 ]; then
    if [ -f "$WORK/const-path.baseline" ] && expected_refusal "$result" "$WORK/const-path-mut.err" src/compiler/lower/pending.iyi '^lower: constant Second::ALIAS is a path to another constant: the hosted MathInterpreter may inline it \(hosted const\.cr: compile_time_value\)$'; then
      echo "decisive: $(refusal_note "$result" "$WORK/const-path-mut.err")"
      return 1
    fi
    echo 'INVALID: constant-path probe failed outside its expected refusal'
    cat "$WORK/const-path-mut.out" "$WORK/const-path-mut.err"
    return 2
  fi
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); if (a[2] != b[2] || b[2] == 0 || c[2] != 1) bad=1; n++ } END { exit (bad || n == 0) }' "$WORK/const-path-mut.out"
}
if constant_path_check; then
  : > "$WORK/const-path.baseline"
  prove_mutation "a constant alias is not folded" "$REPO/src/compiler/lower/const.iyi" \
    '    return literal_path_value(low, const)' '    return nil' -- constant_path_check || status=1
else
  echo "FAIL: constant alias baseline does not match"
  status=1
fi

wide_constant_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/const-wide-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/const-wide-mut.log" 2>&1; then
    cat "$WORK/const-wide-mut.log" | tee -a "$WORK/m.invalid"
    return 2
  fi
  local n different=0
  : > "$WORK/wide-mut-diffs.log"
  for n in lowconst_wide $required_wide; do
    if ! "$WORK/const-wide-mut$EXE" lower "$REPO_NATIVE/bench/fixtures/$n.iyi" "$WORK_NATIVE/$n.oracle.ll" > "$WORK/const-wide-$n.out" 2>&1; then
      echo "$n: mutant did not execute" | tee -a "$WORK/m.invalid"
      cat "$WORK/const-wide-$n.out" | tee -a "$WORK/m.invalid"
      return 2
    fi
    if ! grep -q '^SUMMARY ' "$WORK/const-wide-$n.out"; then
      echo "$n: mutant produced no summary" >> "$WORK/m.invalid"
      return 2
    fi
    if ! awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && b[2] > 0 && c[2] == 1) }' "$WORK/const-wide-$n.out"; then
      echo "  $n: high-word mutant differs" >> "$WORK/wide-mut-diffs.log"
      cat "$WORK/const-wide-$n.out" >> "$WORK/wide-mut-diffs.log"
      different=1
    else
      echo "$n: high-word mutant was not detected" >> "$WORK/m.invalid"
    fi
  done
  [ "$different" -eq 0 ]
}
prove_mutation "a wide constant loses its high word" "$REPO/src/compiler/lower/const.iyi" \
  '    hi = u64_as_i64((bits >> 64).to_u64)' '    hi = 0_i64' -- wide_constant_check || status=1
cat "$WORK/wide-mut-diffs.log"

shift_constant_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/const-shift-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/const-shift-mut.log" 2>&1; then
    cat "$WORK/const-shift-mut.log" | tee -a "$WORK/m.invalid"
    return 2
  fi
  if ! "$WORK/const-shift-mut$EXE" lower "$REPO_NATIVE/bench/fixtures/lowconst_shift.iyi" "$WORK_NATIVE/lowconst_shift.oracle.ll" > "$WORK/const-shift-mut.out" 2>&1; then
    cat "$WORK/const-shift-mut.out" | tee -a "$WORK/m.invalid"
    return 2
  fi
  if ! grep -q '^SUMMARY ' "$WORK/const-shift-mut.out"; then
    echo "shift mutant produced no summary" >> "$WORK/m.invalid"
    return 2
  fi
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && b[2] > 0 && c[2] == 1) }' "$WORK/const-shift-mut.out"
}
prove_mutation "constant shifts leave the left operand unchanged" "$REPO/src/compiler/semantic/math_interpreter.iyi" \
  '      shift_left(left, right)' '      left' -- shift_constant_check || status=1
cat "$WORK/const-shift-mut.out"

# A mutant of one fixture that matched the hosted module (every function identical in section 2): caught when the
# comparison differs, or when the port stops where the mutation sends it (the panic or named refusal at `site` whose
# message matches `message`); a failed build, a fixture that did not match, or any other stop is invalid.
fixture_mutant_check() {
  local name="$1" site="${2:-}" message="${3:-}" result=0
  if ! awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); if (a[2] == b[2] && b[2] > 0) ok=1 } END { exit !ok }' "$WORK/$name.port.out" 2>/dev/null; then
    echo "INVALID: $name did not match the hosted module in section 2"
    return 2
  fi
  if ! "$IYI" build -o "$WORK_NATIVE/fixture-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/fixture-mut.log" 2>&1; then
    cat "$WORK/fixture-mut.log" | tee "$WORK/m.invalid"
    return 2
  fi
  "$WORK/fixture-mut$EXE" lower "$REPO_NATIVE/bench/fixtures/$name.iyi" "$WORK_NATIVE/$name.oracle.ll" > "$WORK/fixture-mut.out" 2>"$WORK/fixture-mut.err" || result=$?
  if [ "$result" -ne 0 ]; then
    if [ -n "$message" ] && core_expected_refusal "$result" "$WORK/fixture-mut.err" "$name" "$site" "$message"; then return 1; fi
    echo "INVALID: $name: the mutant stopped outside its expected refusal"
    cat "$WORK/fixture-mut.out" "$WORK/fixture-mut.err"
    return 2
  fi
  if awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); if (a[2] == b[2] && b[2] > 0) ok=1 } END { exit !ok }' "$WORK/fixture-mut.out"; then
    return 0
  fi
  echo "decisive: $name differs from the hosted module"
  return 1
}

# An enum member's written value is folded as hosted interpret_enum_value folds it (lowconst_enum_sibling): in the
# enum's base type, its paths read from the enum. The port's old rule, a literal or else the next implicit value, gives
# Mix 6 instead of 5: the mutant reads a literal and gives any other value the one after the member before it.
prove_mutation "an enum member's written value is read only when it is a literal" "$REPO/src/compiler/semantic/top_level.iyi" \
  '          value = enum_member_value(enum_type, def_val)' \
  '          value = enum_member_value(enum_type, def_val.is_a?(NumberLiteral) ? def_val : NumberLiteral.new(previous.nil? ? "0" : (previous.as(MathValue).decimal.to_i64 + 1).to_s))' -- fixture_mutant_check lowconst_enum_sibling || status=1
prove_mutation "an enum member's paths are read from the program, not the enum" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    target = program.lookup_type_path?(path, scope)' '    target = program.lookup_type_path?(path, program)' -- fixture_mutant_check lowconst_enum_sibling \
  src/compiler/semantic/top_level.iyi '^undefined constant Green$' || status=1
prove_mutation "an enum member's value is folded as Int32 whatever the enum's base type" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    when "Int8"    then NumberKind::I8' '    when "Int8"    then NumberKind::I32' -- fixture_mutant_check lowconst_enum_sibling || status=1

# A macro called on a type's path (lowconst_path_macro): looked up in the type's macros and its ancestors' unless the
# type's metaclass defines a method of that name, and a constant's call folds as its expansion.
prove_mutation "a macro called on a type's path is not expanded" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    elsif obj.is_a?(Path)' '    elsif false' -- fixture_mutant_check lowconst_path_macro \
  src/compiler/semantic/main_visitor.iyi "^undefined method '(mac|inc)' for (Foo|Sub)\\.class\$" || status=1
prove_mutation "a macro called on a type's path is not looked up in its ancestors" "$REPO/src/compiler/semantic/top_level.iyi" \
  '        found = parent.as(ModuleType).lookup_path_macro_in_scope?(call)' '        found = nil' -- fixture_mutant_check lowconst_path_macro \
  src/compiler/semantic/main_visitor.iyi "^undefined method 'inc' for Sub\\.class\$" || status=1
# The mutant expands Other.inc as Base's macro, which the probe of `def self.inc(n : Int32) : Int32` meets in the main
# pass: hosted's "must be defined before this point" (semantic_visitor.cr:2117-2122).
prove_mutation "a class method does not hide an ancestor's macro of its name" "$REPO/src/compiler/semantic/top_level.iyi" \
  '      return true if meta.defs.has_key?(call.name)' '      nil' -- fixture_mutant_check lowconst_path_macro \
  src/compiler/semantic/main_visitor.iyi "^macro 'inc' must be defined before this point but is defined later$" || status=1
prove_mutation "a constant's macro call does not fold as its expansion" "$REPO/src/compiler/semantic/math_interpreter.iyi" \
  '        return interpret(expanded)' '        return MathInterpreter.macro_refusal(node.name)' -- fixture_mutant_check lowconst_path_macro \
  src/compiler/lower/pending.iyi '^lower: (constant X is an operator call: |__iyi_once is not declared in the module)' || status=1

# A constant a macro reads (lower_macro_const_read): its value, looked up from the expansion scope, for a statement the
# top-level pass expands, a macro on a type's path and a receiverless macro alike. The top-level pass expands the calls
# in `finish`'s expansion (it reads a call's arguments, as hosted); the typing expands those in `typed`'s body.
prove_mutation "a macro the typing expands reads no constant" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    expanded_ast = engine.expand_or_failure(a_macro.as(Macro), node, @program.normalizer, lookup, scope_name, facts)' \
  '    expanded_ast = engine.expand_or_failure(a_macro.as(Macro), node, @program.normalizer, nil, scope_name, facts)' -- fixture_mutant_check lower_macro_const_read \
  src/compiler/semantic/main_visitor.iyi '^undefined constant (LIMIT|CONST)$' || status=1
prove_mutation "a macro on a type's path reads constants from the calling scope" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        expansion_scope = macro_scope.as(ModuleType)' '        nil' -- fixture_mutant_check lower_macro_const_read \
  src/compiler/semantic/main_visitor.iyi '^undefined constant LIMIT$' || status=1
prove_mutation "a statement macro the top-level pass expands reads no constant" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    expanded_ast = engine.expand(a_macro.as(Macro), node, @program.normalizer, lookup, scope.macro_scope_name, scope.macro_name_facts)' \
  '    expanded_ast = engine.expand(a_macro.as(Macro), node, @program.normalizer, nil, scope.macro_scope_name, scope.macro_name_facts)' -- fixture_mutant_check lower_macro_const_read \
  src/compiler/macros/engine.iyi '^undefined constant CONST$' || status=1
prove_mutation "a macro on a type's path the top-level pass expands reads constants from the calling scope" "$REPO/src/compiler/semantic/top_level.iyi" \
  '          scope = macro_scope.as(ModuleType)' '          nil' -- fixture_mutant_check lower_macro_const_read \
  src/compiler/macros/engine.iyi '^undefined constant LIMIT$' || status=1

# A macro an enum member's written value calls (lowconst_enum_path_macro), expanded in the top-level pass before the fold
# reads it, as hosted interpret_call_macro? expands it while folding: on a type's path (`Foo.mac`) or on no receiver,
# found from the enum (`twice`, the enum's own macro). A `Foo.declare` statement is expanded by the top-level pass too.
prove_mutation "an enum member's value is folded without expanding the macros it calls" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    expand_value_macros(value, not_macros)' '    nil' -- fixture_mutant_check lowconst_enum_path_macro \
  src/compiler/semantic/top_level.iyi '^invalid constant value$' || status=1
prove_mutation "the top-level pass finds no macro on a type's path" "$REPO/src/compiler/semantic/top_level.iyi" \
  '      macro_scope = @program.lookup_type_path?(obj.as(Path), @current_type)' '      macro_scope = nil' -- fixture_mutant_check lowconst_enum_path_macro \
  src/compiler/semantic/top_level.iyi '^invalid constant value$' || status=1
prove_mutation "an enum member's receiverless macro is looked up outside the enum" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    @current_type = enum_type # a receiverless macro the value calls is found from the enum' '    nil' -- fixture_mutant_check lowconst_enum_path_macro \
  src/compiler/semantic/top_level.iyi '^invalid constant value$' || status=1
# The main pass meets a `Foo.declare` the top-level pass did not expand as hosted does (semantic_visitor.cr:2117-2122).
prove_mutation "the top-level pass expands only a receiverless macro statement" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return false if expand_top_level_macro?(node)' '    return false if node.obj.nil? && expand_top_level_macro?(node)' -- fixture_mutant_check lowconst_enum_path_macro \
  src/compiler/semantic/main_visitor.iyi "^macro 'declare' must be defined before this point but is defined later\$" || status=1
prove_mutation "an enum body does not declare a macro" "$REPO/src/compiler/syntax/parser.iyi" \
  '        elsif @token.keyword == Keyword::MACRO' '        elsif false' -- fixture_mutant_check lowconst_enum_path_macro \
  src/compiler/syntax/parser.iyi '^Syntax error in .*lowconst_enum_path_macro\.iyi:[0-9]+:[0-9]+: unexpected token: "macro"$' || status=1

# A generated `new` with a default omitted (lowconst_new_instance_default) is expanded as hosted
# expand_new_default_arguments expands it: on an explicit instance (`Cell(Int32).new(1)`) its `allocate` is bare and
# reads no type id; on the bare generic (`Cell.new(2)`) it is `Cell(T).allocate`, whose path loads the class's type id.
prove_mutation "a generated new's bare allocate reads the generic metaclass's type id" "$REPO/src/compiler/lower/call.iyi" \
  '      type_id_value(low, inst) if inst.is_a?(GenericClassInstanceMetaclassType) && node.generic_receiver' \
  '      type_id_value(low, inst) if inst.is_a?(GenericClassInstanceMetaclassType)' -- fixture_mutant_check lowconst_new_instance_default || status=1
prove_mutation "a generated new's allocate never names the generic class" "$REPO/src/compiler/semantic/new.iyi" \
  '  call.generic_receiver = generic_receiver' '  call.generic_receiver = false' -- fixture_mutant_check lowconst_new_instance_default || status=1
prove_mutation "a new expanded on the bare generic shares the instance's expansion" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    key = key + "|generic" if new_expansion?(call_node, origin) && @call_receivers.has_key?(call_node)' '    nil' -- fixture_mutant_check lowconst_new_instance_default || status=1
prove_mutation "a cloned call forgets that its allocate names the generic class" "$REPO/src/compiler/syntax/ast.iyi" \
  '    copy.generic_receiver = @generic_receiver' '    nil' -- fixture_mutant_check lowconst_new_instance_default || status=1

# A receiverless macro in a class method and in a virtual scope (lowconst_scope_macro): from a metaclass the macros
# looked up are the instance type's and its ancestors' (Admin.more reaches User's `mine` and Tagged's `tag`, a module
# User includes, which the metaclass's own ancestors do not hold), and a virtual scope (User+, where `inst` is typed for
# the subclasses too) is looked up as its base type.
prove_mutation "a class method's receiverless macro is looked up in the metaclass's own macros" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    found = instance.is_a?(ModuleType) ? instance.as(ModuleType).lookup_path_macro_in_scope?(call) : lookup_call_macro_in_scope?(call)' \
  '    found = lookup_call_macro_in_scope?(call)' -- fixture_mutant_check lowconst_scope_macro \
  src/compiler/semantic/main_visitor.iyi "^undefined local variable or method 'tag' for Admin\\.class\$" || status=1
prove_mutation "a virtual scope's receiverless macro is not looked up in its base type" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      lookup_type = lookup_type.as(VirtualType).base_type if lookup_type.is_a?(VirtualType)' '      nil' -- fixture_mutant_check lowconst_scope_macro \
  src/compiler/semantic/main_visitor.iyi "^undefined local variable or method 'mine' for User\\+\$" || status=1

# A UInt64 enum's members past Int64::MAX (lower_enum_u64, also in the pipeline's run-equal set): the member literal has
# the enum's type and the base type's kind, and the constant is read by that kind. Either mutant reads the literal as
# an Int64, which stops at the text `to_i64` cannot hold: a library panic, so the check names it exactly instead of by
# a refusal site.
u64_member_check() {
  local result=0
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); if (a[2] == b[2] && b[2] > 0) ok=1 } END { exit !ok }' "$WORK/lower_enum_u64.port.out" 2>/dev/null ||
    { echo "INVALID: lower_enum_u64 did not match the hosted module in section 2"; return 2; }
  "$IYI" build -o "$WORK_NATIVE/u64-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/u64-mut.log" 2>&1 || { cat "$WORK/u64-mut.log"; return 2; }
  "$WORK/u64-mut$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_enum_u64.iyi" "$WORK_NATIVE/lower_enum_u64.oracle.ll" > "$WORK/u64-mut.out" 2> "$WORK/u64-mut.err" || result=$?
  if [ "$result" -ne 0 ]; then
    if [ "$(awk 'NR == 1 { print; exit }' "$WORK/u64-mut.err")" = 'iyi: panic: not a number: "18446744073709551615"' ]; then
      echo "decisive: lower_enum_u64: the mutant reads Top's literal as an Int64"
      return 1
    fi
    echo "INVALID: lower_enum_u64: the mutant stopped otherwise"; cat "$WORK/u64-mut.err"
    return 2
  fi
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); if (a[2] == b[2] && b[2] > 0) ok=1 } END { exit !ok }' "$WORK/u64-mut.out" && return 0
  echo "decisive: lower_enum_u64 differs from the hosted module"
  return 1
}
prove_mutation "an enum member's UInt64 literal is lowered by its type only" "$REPO/src/compiler/lower/const.iyi" \
  '    if typ.full_name == "UInt64" || value.as(NumberLiteral).kind == NumberKind::U64' \
  '    if typ.full_name == "UInt64"' -- u64_member_check || status=1
prove_mutation "an enum member's literal is made without the base type's kind" "$REPO/src/compiler/semantic/top_level.iyi" \
  '        enum_type.add_member(mname, NumberLiteral.new(value.decimal, kind))' \
  '        enum_type.add_member(mname, NumberLiteral.new(value.decimal))' -- u64_member_check || status=1

# A generic subclass with no initialize (lower_new_inherited_generic) takes its `new` from the superclass written as an
# instance (proved by the pipeline gate, where compile_native gives hosted's overload words), and the inherited
# initialize is named after the generic type that declares it. The mutant leaves a superclass instance as it is on both
# walks (the recorded owner's and the name's), as the port did before it stepped to the generic type.
prove_mutation "a def inherited through a generic superclass is named without its declaring type" "$REPO/src/compiler/lower/fun.iyi" \
  '  return parent.as(GenericInstanceType).generic_type if parent.is_a?(GenericInstanceType)' \
  '  return parent.as(GenericInstanceType).generic_type if parent.is_a?(GenericInstanceType) && !parent.is_a?(GenericClassInstanceType)' -- fixture_mutant_check lower_new_inherited_generic || status=1
# A written yielding `new` beside the one an initialize made (lower_new_block_overload): neither replaces the other.
# Under the mutant the made `new(x)` is gone, so the written one's `new(x)` finds only itself (the lookup stops at the
# class whose initialize made a `new`) and the call without a block is refused.
prove_mutation "a yielding def replaces a non-yielding one of the same parameters" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return false unless DeclarationOrder.yields?(a) == DeclarationOrder.yields?(b)' '    nil' -- fixture_mutant_check lower_new_block_overload \
  src/compiler/semantic/main_visitor.iyi "^no overload matches '(Blk\\(Int32\\)|Box)\\.new' with type Int32\$" || status=1
# Base and Box(Int32) (`Box(T) < Base`, lower_generic_merge_box) merge into Base+ because a generic class instance is as
# deep as its generic class (hosted delegates depth to it); at depth 0 they stay a union and the call on them is
# lowered as a union dispatch.
prove_mutation "a generic class instance is at depth 0 in the merge" "$REPO/src/compiler/types/merge.iyi" \
  '      return class_depth(t.as(GenericClassInstanceType).generic_type)' '      return 0' \
  -- fixture_mutant_check lower_generic_merge_box || status=1

nested_case_block_check() {
  "$IYI" build -o "$WORK_NATIVE/nested-case-port$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/nested-case.build.log" 2>&1 || { cat "$WORK/nested-case.build.log"; return 2; }
  local result=0
  "$WORK/nested-case-port$EXE" lower "$REPO_NATIVE/bench/fixtures/lowdecl_nested_case_block.iyi" "$WORK_NATIVE/lowdecl_nested_case_block.oracle.ll" > "$WORK/nested-case.out" 2> "$WORK/nested-case.err" || result=$?
  if [ "$result" -ne 0 ]; then
    if [ "${1:-}" = yielded ] && core_expected_refusal "$result" "$WORK/nested-case.err" lowdecl_nested_case_block src/compiler/lower/pending.iyi '^lower: visit\(assign Int32 to Bool \(hosted assign_distinct, not ported\)\) \(hosted codegen\.cr\) is not ported yet$'; then return 1; fi
    echo 'INVALID: nested-case fixture failed outside the expected refusal'
    cat "$WORK/nested-case.out" "$WORK/nested-case.err"
    return 2
  fi
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/nested-case.out"
}
nested_case_block_check || { echo "  baseline: nested case block differs"; status=1; }
prove_mutation "yielded writes do not widen the caller's local" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      unions = owner.unions' '      unions = @var_unions' -- nested_case_block_check yielded || status=1
prove_mutation "untyped branch locals do not receive Nil storage" "$REPO/src/compiler/lower/locals.iyi" \
  '    type = t.nil? ? low.analysed.program.nil_type : t.as(Type)' '    next if t.nil?; type = t.as(Type)' -- nested_case_block_check || status=1
prove_mutation "Bool union storage drops the widened value" "$REPO/src/compiler/lower/cast.iyi" \
  '    widened = bool_widened(low, value, low.module.types.int(bits.to_i32))' '    widened = low.builder.const_int(low.module.types.int(bits.to_i32), 0_i64)' -- nested_case_block_check || status=1

# These fixtures must lower, rather than entering the general loop's named waiting set.
nil_flow_check() {
  local expected_assertion="" expected_refusal_message="" result=0
  if [ "${1:-}" = "--assert" ]; then expected_assertion="$2"; shift 2; fi
  if [ "${1:-}" = "--refusal" ]; then expected_refusal_message="$2"; shift 2; fi
  if ! "$IYI" build -o "$WORK_NATIVE/nil-flow$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/nil-flow.build.log" 2>&1; then
    cat "$WORK/nil-flow.build.log" | tee "$WORK/nil-flow.invalid"
    return 2
  fi
  "$WORK/nil-flow$EXE" context > "$WORK/nil-flow.context" 2>"$WORK/nil-flow.context.err" || result=$?
  if [ "$result" -ne 0 ]; then
    if [ "$result" -eq 1 ] && [ -n "$expected_assertion" ] &&
       [ ! -s "$WORK/nil-flow.context.err" ] && grep -Fxq "$expected_assertion" "$WORK/nil-flow.context"; then
      echo "decisive: $expected_assertion"
      return 1
    fi
    echo "INVALID: nil-flow context probe failed outside the expected assertion"
    cat "$WORK/nil-flow.context" "$WORK/nil-flow.context.err"
    return 2
  fi
  grep -qx 'CONTEXT OK' "$WORK/nil-flow.context" || { echo 'INVALID: nil-flow context marker missing'; return 2; }
  local name
  for name in "$@"; do
    result=0
    "$WORK/nil-flow$EXE" lower "$REPO_NATIVE/bench/fixtures/$name.iyi" "$WORK_NATIVE/$name.oracle.ll" > "$WORK/nil-flow.out" 2> "$WORK/nil-flow.err" || result=$?
    if [ "$result" -ne 0 ]; then
      if [ -n "$expected_refusal_message" ] && core_expected_refusal "$result" "$WORK/nil-flow.err" "$name" src/compiler/lower/pending.iyi "$expected_refusal_message"; then return 1; fi
      echo "INVALID: nil-flow fixture $name failed outside its expected refusal"
      cat "$WORK/nil-flow.out" "$WORK/nil-flow.err"
      return 2
    fi
    awk '/^SUMMARY identical=[0-9]+ total=[0-9]+ module=[01]$/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); if (a[2] != b[2] || b[2] == 0 || c[2] != 1) bad=1; n++ } END { exit (bad || n == 0) }' "$WORK/nil-flow.out" || return 1
  done
}
cat > "$WORK/nil-left-probe.iyi" <<'IYI'
import compiler/syntax/parser::{Parser}
import compiler/syntax/ast::{Or}
import compiler/syntax/visitor::{Visitor}
import compiler/semantic/normalizer::{Normalizer, NormalizerProgram}
import compiler/semantic/top_level::{SemanticProgram, TopLevelVisitor}
import compiler/semantic/main_visitor::{MainVisitor}
import compiler/semantic/instance_vars::{declare_guessed_instance_vars}
import compiler/types/type_system::{TypeSystem}
import bench/lib/primitive_stand_in::{stand_in_primitive_types}

class NilLeftWalk < Visitor
  getter nodes : Array(Or)
  def initialize
    @nodes = [] of Or
  end
  def visit(node : Or) : Bool
    @nodes << node
    true
  end
end

path = Program.args[0]
root = Normalizer.new(NormalizerProgram.new(false)).normalize(Parser.new(File.read(path), path).parse)
program = SemanticProgram.new
program.total_mode = true
TypeSystem.new(program)
top = TopLevelVisitor.new(program, path)
root.accept(top)
top.finish
program.resolve_declared_types
declare_guessed_instance_vars(program)
visitor = MainVisitor.new(program)
visitor.total = true
stand_in_primitive_types(root, program)
root.accept(visitor)
walk = NilLeftWalk.new
visitor.typed_instances.each do |instance|
  instance.definition.accept(walk) if instance.definition.name == "pick"
end
walk.nodes.each do |node|
  if loc = node.location
    next unless loc.line_number == 8
    if type = visitor.type_of?(node)
      puts "NIL-LEFT type=#{type.full_name}"
    else
      puts "NIL-LEFT type=missing"
    end
  end
end
IYI
nil_left_type_check() {
  if ! IYI_PATH="$PROBE_IYI_PATH" "$IYI" build -o "$WORK_NATIVE/nil-left-probe$EXE" "$WORK_NATIVE/nil-left-probe.iyi" > "$WORK/nil-left-probe.build.log" 2>&1; then
    echo 'INVALID: nil-left semantic probe did not build'
    cat "$WORK/nil-left-probe.build.log"
    return 2
  fi
  if ! "$WORK/nil-left-probe$EXE" "$REPO_NATIVE/bench/fixtures/lower_or_nil_left.iyi" > "$WORK/nil-left-probe.out" 2>"$WORK/nil-left-probe.err"; then
    echo 'INVALID: nil-left semantic probe failed'
    cat "$WORK/nil-left-probe.out" "$WORK/nil-left-probe.err"
    return 2
  fi
  if grep -Fxq 'NIL-LEFT type=Int32' "$WORK/nil-left-probe.out" &&
     ! grep -Fxq 'NIL-LEFT type=missing' "$WORK/nil-left-probe.out"; then return 0; fi
  if [ -f "$WORK/nil-left.baseline" ] && grep -Fxq 'NIL-LEFT type=missing' "$WORK/nil-left-probe.out"; then
    echo 'decisive: pick line 8 lost the live Int32 branch type'
    return 1
  fi
  echo 'INVALID: nil-left probe did not identify the expected expression type'
  cat "$WORK/nil-left-probe.out"
  return 2
}
if nil_flow_check lower_or_nil_left; then
  if nil_left_type_check; then
    : > "$WORK/nil-left.baseline"
    prove_mutation "a nil-left alternative loses its live branch type" "$REPO/src/compiler/semantic/main_visitor.iyi" \
      '    elsif else_type && (then_unreachable || then_dead || speculative)' \
      '    elsif else_type && (then_unreachable || speculative)' -- nil_left_type_check || status=1
  else
    echo 'FAIL: nil-left semantic baseline did not retain Int32'
    status=1
  fi
  prove_mutation "a narrowed-out read records a loop refusal" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      if reason == narrowed_out_reason(node.name)' '      if false' -- nil_flow_check --assert 'CONTEXT FAILED: narrowed variable recorded a refusal' lower_or_nil_left || status=1
  prove_mutation "hidden build-name collision shifts later string globals" "$REPO/bench/selfhost_lower_core_exercise.iyi" \
    '  return lines if offset == 0' '  return lines' -- nil_flow_check --assert 'CONTEXT FAILED: hidden global suffix offset' lower_or_nil_left || status=1
else
  echo "FAIL: nil-left alternatives do not match the hosted module"
  status=1
fi
nil_storage_fixtures="lower_expansion_temps lower_named_tuple lower_tuple_literal lower_nil_if_read"
if nil_flow_check $nil_storage_fixtures; then
  prove_mutation "an unread local gains nil storage at a merge" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    @nil_candidates.add(name)' \
    '    merge_var_union(name, @program.nil_type) if @var_unions.has_key?(name)' -- nil_flow_check $nil_storage_fixtures || status=1
  prove_mutation "a nilable read leaves its slot nonnilable" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        unions[name] = @program.type_merge(stored, @program.nil_type)' \
    '        nil' -- nil_flow_check --refusal '^lower: visit\(downcast Int32 to \(Int32 \| Nil\) \(hosted cast\.cr downcast_distinct, not ported\)\) \(hosted codegen\.cr\) is not ported yet$' $nil_storage_fixtures || status=1
  prove_mutation "an unassigned local has no entry nil value" "$REPO/src/compiler/lower/locals.iyi" \
    '      reset_nil_slot(low, pointer, type) if r.includes?(name) && type.nilable?' \
    '      nil' -- nil_flow_check $nil_storage_fixtures || status=1
else
  echo "FAIL: read-observed nil storage does not match the hosted modules"
  status=1
fi
if [ -e "$WORK/nil-flow.invalid" ]; then
  echo "FAIL: a nil-flow mutant did not compile"
  status=1
fi
if "$WORK/port$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_trait.iyi" "$WORK_NATIVE/lower_trait.oracle.ll" > "$WORK/trait.out" 2>&1 &&
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); exit !(a[2] == b[2] && a[2] > 0) }' "$WORK/trait.out"; then
  prove_mutation "trait declaration is not visited" "$REPO/src/compiler/lower/lower.iyi" \
    'if node.is_a?(TraitDef)' 'if false && node.is_a?(TraitDef)' -- lower_core_check lower_trait '^lower: visit\(TraitDef\) \(hosted codegen\.cr\) is not ported yet$' || status=1
  prove_mutation "impl declaration is not visited" "$REPO/src/compiler/lower/lower.iyi" \
    'if node.is_a?(ImplDef)' 'if false && node.is_a?(ImplDef)' -- lower_core_check lower_trait '^lower: visit\(ImplDef\) \(hosted codegen\.cr\) is not ported yet$' || status=1
  prove_mutation "associated type declaration is not visited" "$REPO/src/compiler/lower/lower.iyi" \
    'if node.is_a?(AssocTypeDecl)' 'if false && node.is_a?(AssocTypeDecl)' -- lower_core_check lower_trait_assoc '^lower: visit\(AssocTypeDecl\) \(hosted codegen\.cr\) is not ported yet$' || status=1
  prove_mutation "logical temporary loses static truthiness" "$REPO/src/compiler/lower/lower.iyi" \
    '    return static_condition(low, node.as(Assign).value)' '    return nil' -- lower_core_check context-assert 'CONTEXT FAILED: assignment lost static truthiness' || status=1
  prove_mutation "a parenthesized literal condition loses static truthiness" "$REPO/src/compiler/lower/lower.iyi" \
    '  return inner.as(BoolLiteral).value if inner.is_a?(BoolLiteral)' '  return nil if inner.is_a?(BoolLiteral)' -- lower_core_check context-assert 'CONTEXT FAILED: a parenthesized literal lost static truthiness' || status=1
  prove_mutation "a parenthesized expression carries its child's truthiness" "$REPO/src/compiler/lower/lower.iyi" \
    $'    return false if paren_t && paren_t.nil_type?\n    return nil' '    return static_condition(low, node.as(Expressions).expressions.first)' -- lower_core_check context-assert "CONTEXT FAILED: a parenthesized expression carried its child's truthiness" || status=1
else
  echo "FAIL: trait fixture does not match the hosted module"
  status=1
fi
# Owner names (hosted Def#mangled_name, GenericClassType and GenericTraitType#to_s_with_options): a splat type
# parameter is `*T` (`^Pack(*T)#count`), a trait an impl stands for is named without its associated type
# (`^Measured#measure`), and a generic module or trait instance a class includes declares its defs on its
# generic type. Every function of each fixture must be the hosted one; the function names decide (the
# module-level type ids of lower_name_splat_owner wait in KNOWN_DIVERGED).
name_owner_check() {
  local n
  "$IYI" build -o "$WORK_NATIVE/port-owner$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/owner.build.log" 2>&1 || { cat "$WORK/owner.build.log"; return 2; }
  for n in "$@"; do
    "$WORK/port-owner$EXE" lower "$REPO_NATIVE/bench/fixtures/$n.iyi" "$WORK_NATIVE/$n.oracle.ll" > "$WORK/owner-$n.out" 2> "$WORK/owner-$n.err" || { cat "$WORK/owner-$n.err"; return 2; }
    awk '/^  @/ { n++; if ($0 !~ /: identical \(/) bad = 1 } END { exit !(n > 0 && !bad) }' "$WORK/owner-$n.out" || return 1
  done
}
echo "== 2c5. Owner names and splat restrictions: a splat parameter, a trait's associated type, a generic parent, Tuple(*U)"
if name_owner_check lower_name_splat_owner lower_name_impl_trait lower_tuple_splat_restriction; then
  echo "  lower_name_splat_owner, lower_name_impl_trait, lower_tuple_splat_restriction: every function identical to hosted"
  prove_mutation "a splat type parameter is spelled without its star" "$REPO/src/compiler/types/rendering.iyi" \
    "        io << '*' if i == splat_index" "        io << '*' if false" -- name_owner_check lower_name_splat_owner || status=1
  prove_mutation "a trait is named with its associated type" "$REPO/src/compiler/types/rendering.iyi" \
    '      params = gt.trait_params' '      params = gt.type_vars' -- name_owner_check lower_name_impl_trait || status=1
  prove_mutation "a generic trait instance parent stops the owner walk" "$REPO/src/compiler/lower/fun.iyi" \
    '  return parent.as(GenericInstanceType).generic_type if parent.is_a?(GenericInstanceType)' \
    '  return parent.as(GenericInstanceType).generic_type if parent.is_a?(GenericClassInstanceType)' -- name_owner_check lower_name_impl_trait || status=1
  prove_mutation "a splatted restriction argument matches nothing" "$REPO/src/compiler/semantic/restrictions.iyi" \
    '    if node.type_vars.any?(&.is_a?(Splat))' '    if false && node.type_vars.any?(&.is_a?(Splat))' -- name_owner_check lower_tuple_splat_restriction || status=1
  prove_mutation "a splatted free name binds one argument, not the ones it takes" "$REPO/src/compiler/semantic/restrictions.iyi" \
    'ts.tuple_of(types[i, count]), free, bound, ts)' 'ts.tuple_of(types[i, 1]), free, bound, ts)' -- name_owner_check lower_tuple_splat_restriction || status=1
  prove_mutation "a tuple member type implements every other" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
    '{ member.implements?(keyed[other.to_i32 - 1]) }' '{ true }' -- name_owner_check lower_tuple_splat_restriction || status=1
else
  echo "FAIL: an owner-name fixture does not match the hosted module"
  status=1
fi
# Values above 128 bytes travel through memory (hosted LLVMTyper#passed_indirectly?, the same rule on every target):
# the callee takes a pointer and copies the bytes on entry, a result is written into a `return` slot (noalias)
# passed last, a call snapshots an argument a later argument could change, a dispatch arm passes the argument's
# storage, and a store writes the value's holes as zero (over a zeroed slot past IYI_HOLES_MAX holes). Each fixture
# must lower to the hosted module, every function and the module, for darwin arm64, x86_64 SysV and Win64 (the
# handler of lower_indirect_defer as MSVC funclets there); a broken copy of any of those steps makes a function
# differ, and its first differing line decides.
INDIRECT_FIXTURES="lower_indirect_calls lower_indirect_argument lower_indirect_result lower_indirect_block lower_indirect_widen lower_indirect_defer lower_indirect_holes64 lower_indirect_extern lower_extern_field_set"
INDIRECT_TARGETS="darwin:aarch64-apple-darwin sysv:x86_64-unknown-linux-gnu win64:x86_64-pc-windows-msvc"
indirect_oracles() {
  local name spec tag
  for name in $INDIRECT_FIXTURES; do
    for spec in $INDIRECT_TARGETS; do
      tag="${spec%%:*}"
      if ! "$IYI" build --cross-compile --target "${spec#*:}" --prelude empty --emit llvm-ir --no-debug -o "$WORK_NATIVE/${name}_$tag.o" "$REPO_NATIVE/bench/fixtures/$name.iyi" > "$WORK/${name}_$tag.log" 2>&1 || [ ! -s "$WORK/${name}_$tag.ll" ]; then
        echo "  INVALID: $name: the hosted compiler did not emit its ${spec#*:} module"
        cat "$WORK/${name}_$tag.log"
        return 2
      fi
      awk "$CALL_TYPES" "$WORK/${name}_$tag.ll" > "$WORK/${name}_$tag.oracle.ll"
    done
  done
}
# indirect_lower <driver> [refusal]: 0 when every fixture matches for every target, 1 at the first difference (or at
# the named lowering refusal *refusal*, a pattern, when one is given), 2 otherwise.
indirect_lower() {
  local driver="$1" refusal="${2:-}" name spec tag result
  for name in $INDIRECT_FIXTURES; do
    for spec in $INDIRECT_TARGETS; do
      tag="${spec%%:*}"
      result=0
      "$driver" lower "$REPO_NATIVE/bench/fixtures/$name.iyi" "$WORK_NATIVE/${name}_$tag.oracle.ll" > "$WORK/indirect.out" 2> "$WORK/indirect.err" || result=$?
      if [ "$result" -ne 0 ]; then
        if [ -n "$refusal" ] && expected_refusal "$result" "$WORK/indirect.err" src/compiler/lower/pending.iyi "$refusal"; then
          echo "decisive: $name ($tag): $(refusal_note "$result" "$WORK/indirect.err")"
          return 1
        fi
        echo "INVALID: $name did not lower for ${spec#*:}: $(awk 'NR==1' "$WORK/indirect.err")"
        return 2
      fi
      awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/indirect.out" && continue
      awk -v n="$name ($tag)" '/: differs at line [0-9]+$|: (MISSING from|EXTRA in) the port$/ { sub(/^ +/, ""); at = $0; getline o; getline p; sub(/^ +/, "", o); sub(/^ +/, "", p)
           print "decisive: " n " " at "; " substr(o, 1, 200) "; " substr(p, 1, 200); found = 1; exit } END { exit !found }' "$WORK/indirect.out" && return 1
      # Only module-level text differs (a C union's layout, say): decisive when an item other than a type-id
      # constant differs; name the oracle's first item the port lacks.
      awk -v n="$name ($tag)" '/^ *module-level: differs \([0-9]+ type-id constant\(s\), [1-9][0-9]* other item\(s\) differ\)$/ {
           getline o; getline p; sub(/^ +oracle: /, "", o); sub(/^ +port: +/, "", p)
           np = split(p, pi, / \| /); for (i = 1; i <= np; i++) have[pi[i]] = 1
           no = split(o, oi, / \| /); for (i = 1; i <= no; i++) if (!(oi[i] in have) && oi[i] !~ /:type_id/) {
             print "decisive: " n " module-level: the port lacks " substr(oi[i], 1, 200); found = 1; exit } }
           END { exit !found }' "$WORK/indirect.out" && return 1
      echo "INVALID: $name ($tag) differs at no named function and in no module-level item"
      cat "$WORK/indirect.out"
      return 2
    done
  done
  return 0
}
indirect_mutant_check() {
  "$IYI" build -o "$WORK_NATIVE/port-indirect$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/indirect.build.log" 2>&1 || { cat "$WORK/indirect.build.log"; return 2; }
  indirect_lower "$WORK/port-indirect$EXE" "${1:-}"
}
echo "  values above 128 bytes passed and returned through memory, for darwin arm64, x86_64 SysV and Win64:"
if indirect_oracles && indirect_lower "$WORK/port$EXE"; then
  echo "    every function and module of $INDIRECT_FIXTURES identical"
  prove_mutation "an indirect parameter is taken by value" "$REPO/src/compiler/lower/fun.iyi" \
    '  low.typer.passed_indirectly?(t) ? low.module.types.ptr(0) : low.typer.llvm_type(t)' '  low.typer.llvm_type(t)' -- indirect_mutant_check || status=1
  prove_mutation "a function with a return slot returns the value instead of void" "$REPO/src/compiler/lower/fun.iyi" \
    '    return low.module.types.func(with_slot, low.module.types.void)' '    return low.module.types.func(with_slot, low.typer.llvm_return_type(ret))' -- indirect_mutant_check || status=1
  prove_mutation "the return slot is not noalias" "$REPO/src/compiler/lower/fun.iyi" \
    '    fn.param_attrs[last] << Attribute.new("noalias", 0_u64, nil, nil)' '    nil' -- indirect_mutant_check || status=1
  prove_mutation "an indirect argument is stored as a value on entry" "$REPO/src/compiler/lower/fun.iyi" \
    '  in_memory = passed_by_value?(arg_type) && param.type.pointer?' '  in_memory = false' -- indirect_mutant_check || status=1
  prove_mutation "the entry copy of an indirect argument is a memmove" "$REPO/src/compiler/lower/fun.iyi" \
    '      copy_value(low, pointer, param, arg_type, true)' '      copy_value(low, pointer, param, arg_type, false)' -- indirect_mutant_check || status=1
  prove_mutation "the copy into the return slot is a memmove" "$REPO/src/compiler/lower/fun.iyi" \
    '  store_indirect_value(low, value, return_type, slot, true)' '  store_indirect_value(low, value, return_type, slot, false)' -- indirect_mutant_check || status=1
  prove_mutation "a call passes no return slot" "$REPO/src/compiler/lower/call.iyi" \
    '    args << slot' '    nil' -- indirect_mutant_check || status=1
  prove_mutation "an argument a later call can change is not snapshotted" "$REPO/src/compiler/lower/call.iyi" \
    '      unless later_arguments_inert?(arguments, i)' '      unless true' -- indirect_mutant_check || status=1
  prove_mutation "an argument followed by variables is snapshotted" "$REPO/src/compiler/lower/call.iyi" \
    $'def later_arguments_inert?(arguments : Array(ASTNode), index : Int32) : Bool\n  j = index + 1' $'def later_arguments_inert?(arguments : Array(ASTNode), index : Int32) : Bool\n  return false\n  j = index + 1' -- indirect_mutant_check || status=1
  prove_mutation "a dispatch arm loads an indirect argument" "$REPO/src/compiler/lower/call.iyi" \
    '      if low.typer.passed_indirectly?(params[i]) && primitive_name(arm.definition.body).nil?' '      if false' -- indirect_mutant_check || status=1
  prove_mutation "a same-type assign of an indirect value loads it" "$REPO/src/compiler/lower/cast.iyi" \
    $'    if low.typer.passed_indirectly?(target)\n      store_indirect_value(low, value, target, pointer, false)' $'    if false\n      store_indirect_value(low, value, target, pointer, false)' -- indirect_mutant_check || status=1
  prove_mutation "a local assign of an indirect value loads it" "$REPO/src/compiler/lower/lower.iyi" \
    ' || low.typer.passed_indirectly?(vt)' '' -- indirect_mutant_check || status=1
  prove_mutation "the instance a generated new allocates is loaded when it is passed indirectly" "$REPO/src/compiler/lower/call.iyi" \
    '      if passed_by_value?(allocated_type) && !low.typer.passed_indirectly?(allocated_type)' '      if passed_by_value?(allocated_type)' -- indirect_mutant_check '^lower: visit\(an indirectly passed Large held as a value, not in memory ' || status=1
  prove_mutation "an indirect store leaves its holes" "$REPO/src/compiler/lower/cast.iyi" \
    $'  copy_value(low, pointer, value, type, fresh)\n  clear_holes(low, pointer, type, holes)' '  copy_value(low, pointer, value, type, fresh)' -- indirect_mutant_check || status=1
  prove_mutation "a value with more holes than IYI_HOLES_MAX is not copied over a zeroed slot" "$REPO/src/compiler/lower/cast.iyi" \
    '  if holes.size // 2 > IYI_HOLES_MAX' '  if false' -- indirect_mutant_check || status=1
  prove_mutation "a store over a zeroed slot that may overlap skips its temporary" "$REPO/src/compiler/lower/cast.iyi" \
    $'    unless fresh\n      temporary' $'    if false\n      temporary' -- indirect_mutant_check || status=1
  prove_mutation "an upcast into a union passed indirectly loads the union" "$REPO/src/compiler/lower/cast.iyi" \
    $'    return temp if low.typer.passed_indirectly?(t)\n' '' -- indirect_mutant_check '^lower: visit\(an indirectly passed \((Int32 \| Large|Large \| Int32)\) held as a value, not in memory ' || status=1
  prove_mutation "a member passed indirectly is stored into a fresh union with a memmove" "$REPO/src/compiler/lower/cast.iyi" \
    $'  if target.is_a?(MixedUnionType) && low.typer.passed_indirectly?(value_type) && value.type.pointer?' $'  if false' -- indirect_mutant_check || status=1
  prove_mutation "a member passed indirectly is stored into a union without its fresh flag" "$REPO/src/compiler/lower/cast.iyi" \
    '      store_indirect_value(low, value, value_type, field, fresh)' '      store_indirect_value(low, value, value_type, field, false)' -- indirect_mutant_check || status=1
  prove_mutation "a join of values passed indirectly is refused" "$REPO/src/compiler/lower/lower.iyi" \
    $'    union_join = joins_by_pointer?(merged_t.as(Type))\n' $'    union_join = joins_by_pointer?(merged_t.as(Type))\n    pending_visit_node("a join of an indirectly passed value") if union_join && low.typer.passed_indirectly?(merged_t.as(Type))\n' -- indirect_mutant_check '^lower: visit\(a join of an indirectly passed value\)' || status=1
  prove_mutation "a field passed indirectly is read as a loaded value" "$REPO/src/compiler/lower/instance_var.iyi" \
    '  return ptr if low.typer.passed_indirectly?(ivar_t) && ivar_t.full_name == node_type.full_name' '' -- indirect_mutant_check '^lower: visit\(an indirectly passed Large argument held as a value, not in memory ' || status=1
  # lower_indirect_block: a block's body returns from its function through the function's return slot, also inside
  # an inlined yielding def, and a yielding def's argument passed indirectly is the caller's bytes, copied.
  prove_mutation "a block's body loses the function's return slot" "$REPO/src/compiler/lower/block.iyi" \
    '  body.indirect_return = caller.indirect_return' '  body.indirect_return = nil' -- indirect_mutant_check || status=1
  prove_mutation "an inlined yielding def loses the function's return slot" "$REPO/src/compiler/lower/call.iyi" \
    '  block_ctx.indirect_return = caller.indirect_return' '  block_ctx.indirect_return = nil' -- indirect_mutant_check || status=1
  prove_mutation "an inlined def's argument passed indirectly is loaded into its copy" "$REPO/src/compiler/lower/call.iyi" \
    '    if low.typer.passed_indirectly?(t) && values[i].type.pointer?' '    if false' -- indirect_mutant_check || status=1
  # lower_indirect_widen: a union passed indirectly is copied into a wider union through memory, an inlined `self`
  # body keeps the receiver's address, and a member stored into a union slot that is not fresh is a memmove.
  prove_mutation "a union passed indirectly is loaded into a wider union" "$REPO/src/compiler/lower/cast.iyi" \
    $'  if low.typer.passed_indirectly?(value_type)\n    store_indirect_value(low, value, value_type, pointer, false)' $'  if false\n    store_indirect_value(low, value, value_type, pointer, false)' -- indirect_mutant_check || status=1
  prove_mutation "an inlined self body loads a receiver passed indirectly" "$REPO/src/compiler/lower/call.iyi" \
    '          keep = self_by_pointer?(st) && (address || low.typer.passed_indirectly?(st))' '          keep = self_by_pointer?(st) && address' -- indirect_mutant_check '^lower: visit\(an indirectly passed .* held as a value, not in memory ' || status=1
  prove_mutation "a member stored into a union slot that is not fresh is a memcpy" "$REPO/src/compiler/lower/cast.iyi" \
    '      store_indirect_value(low, value, value_type, field, fresh)' '      store_indirect_value(low, value, value_type, field, true)' -- indirect_mutant_check || status=1
  # lower_indirect_defer: a value held across a `defer` is copied into its fresh slot through memory.
  prove_mutation "a value passed indirectly is loaded across an ensure" "$REPO/src/compiler/lower/ensure.iyi" \
    $'  if low.typer.passed_indirectly?(t)\n    store_indirect_value(low, v, t, copy, true)' $'  if false\n    store_indirect_value(low, v, t, copy, true)' -- indirect_mutant_check || status=1
  # lower_indirect_holes64: exactly IYI_HOLES_MAX holes are written one by one, not over a zeroed slot.
  prove_mutation "a value with IYI_HOLES_MAX holes is copied over a zeroed slot" "$REPO/src/compiler/lower/cast.iyi" \
    '  if holes.size // 2 > IYI_HOLES_MAX' '  if holes.size // 2 >= IYI_HOLES_MAX' -- indirect_mutant_check || status=1
  # lower_indirect_extern: a C struct is passed and returned by value whatever its size.
  prove_mutation "a C struct above 128 bytes is passed indirectly" "$REPO/src/compiler/lower/typer.iyi" \
    '    return false if TypeQueries.extern?(type)' '    nil' -- indirect_mutant_check || status=1
  prove_mutation "a C struct is named without its struct. prefix" "$REPO/src/compiler/lower/typer.iyi" \
    $'    name = "#{TypeQueries.extern_union?(type) ? "union" : "struct"}.#{name}" if TypeQueries.extern?(type)\n' '' -- indirect_mutant_check || status=1
  prove_mutation "a def's symbol names a C struct without its struct. prefix" "$REPO/src/compiler/lower/fun.iyi" \
    $'  return "#{TypeQueries.extern_union?(t) ? "union" : "struct"}.#{name}" if TypeQueries.extern?(t)\n' '' -- indirect_mutant_check || status=1
  # lower_extern_field_set: a C struct or union field setter stores into the field (hosted struct_or_union_set).
  prove_mutation "a C struct field setter has an empty body" "$REPO/src/compiler/semantic/top_level.iyi" \
    '[Arg.new("value")], Primitive.new("struct_or_union_set"))' '[Arg.new("value")], Nop.new)' -- indirect_mutant_check || status=1
  prove_mutation "nil stored into a C pointer field is not a null pointer" "$REPO/src/compiler/lower/primitives.iyi" \
    '    if arg_types[0].is_a?(NilType)' '    if false' -- indirect_mutant_check || status=1
  prove_mutation "a C union field is addressed at its declaration index" "$REPO/src/compiler/lower/instance_var.iyi" \
    '  index = TypeQueries.extern_union?(owner) ? 0 : instance_var_index_in(owner, name, vars)' '  index = instance_var_index_in(owner, name, vars)' -- indirect_mutant_check || status=1
  prove_mutation "a C union is laid out as a struct of its fields" "$REPO/src/compiler/lower/typer.iyi" \
    '    if type.is_a?(NonGenericClassType) && TypeQueries.extern_union?(type)' '    if type.is_a?(NonGenericClassType) && false' -- indirect_mutant_check || status=1
else
  echo "    FAIL: values passed through memory do not lower to the hosted module (see above)"
  status=1
fi
# A proc that takes or returns a value above 128 bytes: hosted passes it through memory in the literal's function and
# at its call, which the port does not build. Each of the two refusals must be reached by name (a proc literal;
# a proc_call with no literal in the program); without it the function is by value while the call passes a pointer.
# A proc stored into a C struct's proc field: hosted stores its function pointer after ~check_proc_is_not_closure,
# which the port does not build; without the refusal the {fun, ctx} pair is stored over the 8-byte field. The same
# holds for a proc assigned to an instance variable of an @[Extern] struct (hosted codegen_assign), and a proc read
# from a C field loads the pair from the 8-byte field (hosted read_instance_var, check_c_fun builds {fun, null}).
PROC_WAIT_FIXTURES="lowwait_proc_indirect_literal lowwait_proc_indirect_call lowwait_proc_c_field lowwait_proc_c_ivar lowwait_proc_c_read"
proc_indirect_check() {
  "$IYI" build -o "$WORK_NATIVE/port-pi$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/pi.build.log" 2>&1 || { cat "$WORK/pi.build.log"; return 2; }
  local name want result
  for name in $PROC_WAIT_FIXTURES; do
    case "$name" in
      lowwait_proc_indirect_literal) want='a proc literal Proc(Large, Int64) that passes a value above 128 bytes through memory' ;;
      lowwait_proc_indirect_call) want='proc_call on Proc(Large, Int64), which passes a value above 128 bytes through memory' ;;
      lowwait_proc_c_field) want='a proc stored to the C field @cb of ' ;;
      lowwait_proc_c_ivar) want='a proc stored to the C field @cb of Cb (hosted codegen_assign, check_proc_is_not_closure)' ;;
      lowwait_proc_c_read) want='a proc read from the C field @cb of LibX::S (hosted read_instance_var, check_c_fun)' ;;
    esac
    result=0
    "$WORK/port-pi$EXE" lower "$REPO_NATIVE/bench/fixtures/$name.iyi" "$WORK_NATIVE/$name.oracle.ll" > "$WORK/pi.out" 2> "$WORK/pi.err" || result=$?
    if [ "$result" -ne 0 ] && grep -Fq "$want" "$WORK/pi.err"; then continue; fi
    if [ ! -f "$WORK/pi.baseline" ]; then
      echo "INVALID: $name did not reach its named refusal: $(awk 'NR==1' "$WORK/pi.err")"
      return 2
    fi
    echo "decisive: $name: the refusal is gone (status $result: $(awk 'NR==1' "$WORK/pi.err"))"
    return 1
  done
  return 0
}
echo "  a proc passing a value above 128 bytes is refused by name, at its literal and at its call; a proc stored into a C field too:"
pi_oracles=0
for name in $PROC_WAIT_FIXTURES; do
  target=() output="$WORK_NATIVE/$name$EXE"
  if [ "$HOST_ID" != darwin-arm64 ]; then target=(--cross-compile --target aarch64-apple-darwin); output="$WORK_NATIVE/$name.o"; fi
  if "$IYI" build ${target[@]+"${target[@]}"} --prelude empty --emit llvm-ir --no-debug -o "$output" "$REPO_NATIVE/bench/fixtures/$name.iyi" > "$WORK/$name.oracle.log" 2>&1 && [ -s "$WORK/$name.ll" ]; then
    awk "$CALL_TYPES" "$WORK/$name.ll" > "$WORK/$name.oracle.ll"
  else
    echo "    FAIL: the hosted compiler did not emit $name's module"
    pi_oracles=1
  fi
done
if [ "$pi_oracles" -eq 0 ] && proc_indirect_check; then
  : > "$WORK/pi.baseline"
  echo "    every refusal reached"
  prove_mutation "a proc literal passing a value above 128 bytes is not refused" "$REPO/src/compiler/lower/proc.iyi" \
    '  if proc.arg_types.any? { |at| low.typer.passed_indirectly?(at) } || low.typer.passed_indirectly?(proc.return_type)' '  if false' -- proc_indirect_check || status=1
  prove_mutation "a proc_call passing a value above 128 bytes is not refused" "$REPO/src/compiler/lower/primitives.iyi" \
    '  if proc_type.arg_types.any? { |at| low.typer.passed_indirectly?(at) } || low.typer.passed_indirectly?(proc_type.return_type)' '  if false' -- proc_indirect_check || status=1
  prove_mutation "a proc stored into a C field is stored as its {fun, ctx} pair" "$REPO/src/compiler/lower/primitives.iyi" \
    $'    if field_type.is_a?(ProcInstanceType)\n      pending_visit_node' $'    if false\n      pending_visit_node' -- proc_indirect_check || status=1
  prove_mutation "a proc assigned to an @[Extern] instance variable is stored as its {fun, ctx} pair" "$REPO/src/compiler/lower/instance_var.iyi" \
    '  if TypeQueries.extern?(owner.as(Type)) && ivar_t.is_a?(ProcInstanceType)' '  if false' -- proc_indirect_check || status=1
  prove_mutation "a proc read from a C field is loaded as its {fun, ctx} pair" "$REPO/src/compiler/lower/instance_var.iyi" \
    '  if TypeQueries.extern?(owner) && ivar_t.is_a?(ProcInstanceType)' '  if false' -- proc_indirect_check || status=1
else
  echo "    FAIL: a proc passing a value above 128 bytes or stored into a C field was not refused by name"
  status=1
fi
# The long-string name: a string constant longer than 18 bytes is named by its first 19 bytes and `...` (hosted
# codegen.cr:3463). The fixture's module differs only in the String type id (NEEDS.md row 16), so the gate
# compares the name in the port's own module text rather than the whole module.
long_name_check() {
  "$IYI" build -o "$WORK_NATIVE/port-n$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/n.build.log" 2>&1 || { cat "$WORK/n.build.log"; return 2; }
  "$WORK/port-n$EXE" emit "$REPO_NATIVE/bench/fixtures/lower_string_long.iyi" "$WORK_NATIVE/lower_string_long.oracle.ll" > "$WORK/n.ll" 2>&1 || { cat "$WORK/n.ll"; return 2; }
  needle="a string constant l...'"
  awk -v n="$needle" 'index($0, n) > 0 { ok = 1 } END { exit !ok }' "$WORK/n.ll"
}
echo "  the long string constant is named by its hosted truncated name:"
if long_name_check; then
  echo "    yes"
else
  echo "    NO: the long-string name differs from the hosted truncated name"
  status=1
fi
string_name_check() {
  "$IYI" build -o "$WORK_NATIVE/port-n$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/n.build.log" 2>&1 || { cat "$WORK/n.build.log"; return 2; }
  "$WORK/port-n$EXE" emit "$REPO_NATIVE/bench/fixtures/$1.iyi" "$WORK_NATIVE/$1.oracle.ll" > "$WORK/n.ll" 2>&1 || { cat "$WORK/n.ll"; return 2; }
  NEEDLE="$2" awk 'index($0, ENVIRON["NEEDLE"]) > 0 { ok = 1 } END { exit !ok }' "$WORK/n.ll"
}
# A non-ASCII long text is cut by character (codegen.cr:3463), and its bytes are written in the port's text form.
nonascii_name_check() {
  string_name_check lower_string_nonascii "'h\\xc3\\xa9llo w\\xc3\\xb6rld \\xc3\\xbcn\\xc3\\xafcode...'"
}
# Two texts with one 19-character cut: the second global takes the module's next number (LLVM's makeUniqueName).
collide_name_check() {
  string_name_check lower_string_collide "'a string constant l...'.1"
}
echo "  the non-ASCII long string constant is cut by character, and the second of two colliding names is renamed:"
if nonascii_name_check && collide_name_check; then
  echo "    yes"
else
  echo "    NO: a string constant name differs from the hosted name"
  status=1
fi

pointer_malloc_check() {
  "$IYI" build -o "$WORK_NATIVE/port-n$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/n.build.log" 2>&1 || { cat "$WORK/n.build.log"; return 2; }
  local result=0
  "$WORK/port-n$EXE" emit "$REPO_NATIVE/bench/fixtures/lower_pointer_malloc.iyi" "$WORK_NATIVE/lower_pointer_malloc.oracle.ll" > "$WORK/ptr_malloc.ir" 2>"$WORK/ptr_malloc.err" || result=$?
  if [ "$result" -ne 0 ]; then
    if [ -f "$WORK/ptr-malloc.baseline" ] &&
       expected_refusal "$result" "$WORK/ptr_malloc.err" src/compiler/lower/pending.iyi '^lower: visit\(Pointer#malloc with a count that is not the size type \(hosted generic_array_malloc: builder\.mul of the size and the count\)\) \(hosted codegen\.cr\) is not ported yet$'; then
      echo "decisive: $(refusal_note "$result" "$WORK/ptr_malloc.err")"
      return 1
    fi
    echo 'INVALID: Pointer#malloc probe failed outside its expected refusal'
    cat "$WORK/ptr_malloc.ir" "$WORK/ptr_malloc.err"
    return 2
  fi
  awk '/call ptr.*@malloc\(i64/ { m = 1 } /intrinsic llvm\.memset\.p0\.i64/ { s = 1 } END { exit !(m && s) }' "$WORK/ptr_malloc.ir"
}
echo "  Pointer(UInt8).malloc emits C malloc and memset:"
if pointer_malloc_check; then
  echo "    yes"
  : > "$WORK/ptr-malloc.baseline"
else
  echo "    no"
  status=1
fi
echo "  the mutation check passes on the unmutated code:"
if lower_core_check; then
  echo "    yes"
else
  echo "    NO: the mutation proofs below would prove nothing"
  status=1
fi
prove_mutation "a by-value block call joins by value, not by address" "$REPO/src/compiler/lower/call.iyi" \
  "    merge = passed_by_value?(ret) ? low.module.types.ptr(0) : low.typer.llvm_type(ret)" \
  "    merge = low.typer.llvm_type(ret)" -- lower_core_check || status=1
prove_mutation "a by-value yield tail joins without its address" "$REPO/src/compiler/lower/block.iyi" \
  "      low.last = join_pointer(low, value.as(Value), body_type.as(Type), bt.as(Type))" \
  "      low.last = low.last" -- lower_core_check || status=1
# A call on a struct receiver is handed the receiver's own address in every form hosted hands it one
# (bench/fixtures/lower_struct_receiver.iyi: section 2 finds each function identical to the hosted module, and on
# darwin-arm64 section 2b runs it to the hosted exit). A broken copy that copies one form makes the function holding
# that call differ; its first differing line decides.
struct_receiver_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/port-struct-recv$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/struct-recv.build.log" 2>&1; then
    cat "$WORK/struct-recv.build.log"
    return 2
  fi
  "$WORK/port-struct-recv$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_struct_receiver.iyi" "$WORK_NATIVE/lower_struct_receiver.oracle.ll" > "$WORK/struct-recv.out" 2> "$WORK/struct-recv.err" || { cat "$WORK/struct-recv.out" "$WORK/struct-recv.err"; return 2; }
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/struct-recv.out" && return 0
  awk '/: differs at line [0-9]+$/ { sub(/^ +/, ""); at = $0; getline o; getline p; sub(/^ +/, "", o); sub(/^ +/, "", p)
       print "decisive: lower_struct_receiver " at "; " o "; " p; found = 1; exit } END { exit !found }' "$WORK/struct-recv.out" || return 2
  return 1
}
if struct_receiver_check; then
  prove_mutation "a struct instance variable receiver is passed as a copy" "$REPO/src/compiler/lower/call.iyi" \
    "  if o.is_a?(InstanceVar)" "  if false && o.is_a?(InstanceVar)" -- struct_receiver_check || status=1
  prove_mutation "an obj.@x struct receiver is passed as a copy" "$REPO/src/compiler/lower/call.iyi" \
    "  if o.is_a?(ReadInstanceVar)" "  if false && o.is_a?(ReadInstanceVar)" -- struct_receiver_check || status=1
  prove_mutation "an inlined @x getter receiver is passed as a copy" "$REPO/src/compiler/lower/call.iyi" \
    "      field = address && self_by_pointer?(node_t) ?" "      field = false && self_by_pointer?(node_t) ?" -- struct_receiver_check || status=1
  prove_mutation "an inlined self body receiver is passed as a copy" "$REPO/src/compiler/lower/call.iyi" \
    "          keep = self_by_pointer?(st) && (address || low.typer.passed_indirectly?(st))" "          keep = false" -- struct_receiver_check || status=1
  prove_mutation "the struct owner of an obj.@x receiver is read as a copy" "$REPO/src/compiler/lower/call.iyi" \
    "  pointer = struct_address(low, read.obj, owner)" "  wants = low.needs_value
  low.needs_value = true
  visit_node(low, read.obj)
  low.needs_value = wants
  pointer = self_argument(low, read.obj, low.last.as(Value), owner)" -- struct_receiver_check || status=1
  prove_mutation "a struct receiver of a call dispatched on its argument is passed as a copy" "$REPO/src/compiler/lower/call.iyi" \
    "      receiver = struct_address(low, receiver_node, runtime_type)" \
    "      receiver = self_argument(low, receiver_node, lower_receiver(low, node), runtime_type)" -- struct_receiver_check || status=1
else
  echo "FAIL: lower_struct_receiver does not match the hosted module"
  awk 'NR<=8' "$WORK/struct-recv.build.log" "$WORK/struct-recv.out" "$WORK/struct-recv.err"
  status=1
fi
prove_mutation "a long string constant is truncated after twenty characters" "$REPO/src/compiler/lower/helpers.iyi" \
  'name_text = first_chars(name_text, 19) + "..."' 'name_text = first_chars(name_text, 20) + "..."' -- long_name_check || status=1
prove_mutation "a non-ASCII long string constant is cut in bytes, not characters" "$REPO/src/compiler/lower/helpers.iyi" \
  'name_text = first_chars(name_text, 19) + "..."' 'name_text = name_text[0, 19] + "..."' -- nonascii_name_check || status=1
# lower_sizeof_generic (in CORE_CHECK_FIXTURES) hands each inlined size to a call, so a wrong size or a sizeof body
# called instead of inlined differs from the hosted module in __crystal_main.
prove_mutation "a sizeof measures the alignment" "$REPO/src/compiler/lower/lower.iyi" \
  '  size = subject.is_a?(VoidType) ? 1_i64 : low.typer.size_of(low.typer.llvm_type(subject))' \
  '  size = subject.is_a?(VoidType) ? 1_i64 : low.typer.align_of(low.typer.llvm_type(subject)).to_i64' -- lower_core_check || status=1
prove_mutation "a def whose body is a folded sizeof is called, not inlined" "$REPO/src/compiler/lower/call.iyi" \
  ' || (body.is_a?(SizeOf) && folded_size_of?(low, body.as(SizeOf)))' '' -- lower_core_check || status=1
prove_mutation "a renamed global takes the number after the next" "$REPO/src/compiler/lower/helpers.iyi" \
  'candidate = name + "." + low.last_unique.to_s' 'candidate = name + "." + (low.last_unique + 1_i64).to_s' -- collide_name_check || status=1
prove_mutation "a taken global name receives a nonstandard suffix" "$REPO/src/compiler/lower/helpers.iyi" \
  'candidate = name + "." + low.last_unique.to_s' 'candidate = name + ".collision" + low.last_unique.to_s' -- collide_name_check || status=1
prove_mutation "a runtime fun's name is external, not internal" "$REPO/src/compiler/lower/lower.iyi" \
  'if name.starts_with?("__crystal_")' 'if name.starts_with?("__crystal_no_such_")' -- lower_core_check || status=1
prove_mutation "marking one fun emitted suppresses a different fun" "$REPO/src/compiler/lower/lower.iyi" \
  'low.fun_defs_done[name] = true' 'low.fun_defs_done[name] = true
  low.fun_defs_done["__iyi_probe"] = true if name == "__crystal_raise_overflow"' -- lower_core_check || status=1
prove_mutation "argv is stored from the argc parameter" "$REPO/src/compiler/lower/lower.iyi" \
  "store_aligned(low, fn.param(1), argv_global)" "store_aligned(low, fn.param(0), argv_global)" -- lower_core_check || status=1
prove_mutation "main returns 1" "$REPO/src/compiler/lower/lower.iyi" \
  "low.builder.ret(low.builder.const_int(i32, 0))" "low.builder.ret(low.builder.const_int(i32, 1))" -- lower_core_check || status=1
prove_mutation "a declared variable's value is not stored" "$REPO/src/compiler/lower/lower.iyi" \
  "assign(low, slot.pointer, slot.type, vt.as(Type), v.as(Value))" "low.last = v" -- lower_core_check || status=1
prove_mutation "a return of a constant zero" "$REPO/src/compiler/lower/lower.iyi" \
  "low.builder.ret(returned)" "low.builder.ret(low.builder.const_zero(ret_ir))" -- lower_core_check || status=1
prove_mutation "a declared variable is read without a load" "$REPO/src/compiler/lower/lower.iyi" \
  "low.last = downcast(low, v.pointer, read_type.as(Type), v.type, v.already_loaded)" "low.last = downcast(low, v.pointer, read_type.as(Type), v.type, true)" -- lower_core_check || status=1
prove_mutation "the alloca block is named after the entry block" "$REPO/src/compiler/lower/context.iyi" \
  '    alloca = new_block("alloca")
    entry = new_block("entry")' '    entry = new_block("entry")
    alloca = new_block("alloca")' -- lower_core_check context-assert 'CONTEXT FAILED: a function starts with blocks entry,alloca, not alloca,entry' || status=1
prove_mutation "a bool literal is false" "$REPO/src/compiler/lower/lower.iyi" \
  "return 1_i64" "return 0_i64" -- lower_core_check || status=1
prove_mutation "a store is aligned to one byte" "$REPO/src/compiler/lower/helpers.iyi" \
  "set_align(st, low.typer.access_align(value.type))" "set_align(st, 1)" -- lower_core_check || status=1
prove_mutation "the then and else branches are swapped" "$REPO/src/compiler/lower/lower.iyi" \
  "low.builder.cond_br(cond_value, then_block, else_block)" "low.builder.cond_br(cond_value, else_block, then_block)" -- lower_core_check || status=1
prove_mutation "the while body is the condition" "$REPO/src/compiler/lower/lower.iyi" \
  "codegen_node(low, node.body)" "codegen_node(low, node.cond)" -- lower_core_check || status=1
prove_mutation "a typed break target is ignored" "$REPO/src/compiler/lower/lower.iyi" \
  "when Break  then node.target" "when Break  then node" -- lower_core_check context '^lower: typed jump target disagrees with lexical target \(hosted execute_ensures_until\)$' || status=1
prove_mutation "mismatched jump targets are accepted" "$REPO/src/compiler/lower/lower.iyi" \
  'typed.object_id != lexical.object_id' 'typed.object_id == lexical.object_id' -- lower_core_check || status=1
prove_mutation "a char is its code point plus one" "$REPO/src/compiler/lower/lower.iyi" \
  "node.value.ord.to_i64)" "node.value.ord.to_i64 + 1_i64)" -- lower_core_check || status=1
prove_mutation "an empty alloca block is kept" "$REPO/src/compiler/lower/context.iyi" \
  "current_fun.blocks.delete(alloca)" "alloca.name" -- lower_core_check context-assert 'CONTEXT FAILED: an empty alloca block was kept (2 blocks)' || status=1
prove_mutation "an unused fun is not recorded for the deferred body pass" "$REPO/src/compiler/lower/lower.iyi" \
  "low.unused_fun_defs << node" "low.unused_fun_defs.size" -- lower_core_check || status=1
prove_mutation "the deferred pass that defines unused funs is not run" "$REPO/src/compiler/lower/lower.iyi" \
  "  emit_unused_fun_defs(low)" "  low.unused_fun_defs.size" -- lower_core_check || status=1
prove_mutation "a fun definition is internal, not external" "$REPO/src/compiler/lower/lower.iyi" \
  "fn.linkage = Linkage::External" "fn.linkage = Linkage::Internal" -- lower_core_check || status=1
prove_mutation "an implicit self call passes no self" "$REPO/src/compiler/lower/call.iyi" \
  "self_value = implicit_self_value(low)" "self_value = nil" -- lower_core_check || status=1
prove_mutation "the oracle rewriter reads a quoted callee name to its first parenthesis" "$REPO/bench/lib/lower_oracle.sh" \
  'if (substr(s, i, 1) == "\"") return i' 'if (substr(s, i, 1) == "\"") return index(s, "(") - 1' -- quoted_callee_check || status=1
prove_mutation "an asm-referenced runtime fun is internal, not external" "$REPO/src/compiler/lower/lower.iyi" \
  'if asm_referenced_fun?(name) || name == "__iyi_new"' 'if name == "__iyi_new"' -- lower_core_check || status=1
prove_mutation "a UInt64 literal past Int64 max loses its high bit" "$REPO/src/compiler/lower/lower.iyi" \
  "const_int(ir, uint64_bits(node.value.to_u64))" "const_int(ir, uint64_bits(node.value.to_u64 & 9223372036854775807_u64))" -- lower_core_check || status=1
prove_mutation "a proc literal's name uses the file as given, not relative to the working directory" "$REPO/src/compiler/lower/proc.iyi" \
  'symbol_text(relative_filename(loc.filename))' 'symbol_text(loc.filename)' -- lower_core_check || status=1
cross_core_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/cross-m$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/cross-m.build.log" 2>&1; then
    cat "$WORK/cross-m.build.log" | tee "$WORK/m.invalid"
    return 2
  fi
  cross_target_fixtures "$WORK/cross-m$EXE" cross_core_text "${CROSS_MODULE:-0}" "$@"
}
# The same, with the module compared whole: a global's initializer is outside every function.
cross_module_check() {
  CROSS_MODULE=1 cross_core_check "$@"
}
prove_mutation "an MSVC target's second proc of a name is counted before the escaping" "$REPO/src/compiler/lower/proc.iyi" \
  '    return name[0, 5] + count.to_s + name[5, name.size - 5]' '    return safe_mangling(low.module.target, "~proc" + count.to_s + rest)' -- cross_core_check lower_proc_same_line || status=1
prove_mutation "an MSVC target's exception handler leaves its function without the personality" "$REPO/src/compiler/lower/ensure.iyi" \
  '    low.current_context.fun.personality = windows_personality_fun(low)' '    windows_personality_fun(low)' -- cross_core_check $msvc_handlers || status=1
prove_mutation "an MSVC target's exception handler writes only its normal exits" "$REPO/src/compiler/lower/ensure.iyi" \
  '  rescue_at = msvc ? low.new_block("rescue") : nil' '  rescue_at = msvc && false ? low.new_block("rescue") : nil' -- cross_core_check $msvc_handlers || status=1
prove_mutation "an MSVC target's nested rethrow is a call, not an invoke into the enclosing handler" "$REPO/src/compiler/lower/ensure.iyi" \
  '    low.builder.invoke(throw.fn_type, throw, args, out_block, outer)' '    low.builder.call(throw.fn_type, throw, args)' -- cross_core_check lowcross_defer_nested || status=1
prove_mutation "an MSVC target's nested catchswitch unwinds to the caller" "$REPO/src/compiler/lower/ensure.iyi" \
  '[catch_body] of Block, low.rescue_block)' '[catch_body] of Block, nil)' -- cross_core_check lowcross_defer_nested || status=1
prove_mutation "an MSVC target's overflow raise in a handler body is a call, not an invoke" "$REPO/src/compiler/lower/primitives.iyi" \
  'call_or_invoke(low, function_aux(raise_fn), raise_fn, args, true)' 'call_or_invoke(low, function_aux(raise_fn), raise_fn, args, false)' -- cross_core_check lowcross_defer_overflow || status=1
prove_mutation "an MSVC target's 128-bit conversion takes an exponent of 127 past the range" "$REPO/src/compiler/lower/primitives.iyi" \
  'past = b.icmp(IntPredicate::SGE, exponent, b.const_int(rep, 128_i64))' 'past = b.icmp(IntPredicate::SGE, exponent, b.const_int(rep, 127_i64))' -- cross_core_check lowprim_float_to_int_checked || status=1
prove_mutation "an MSVC target's saturating 128-bit conversion does not clamp below the range" "$REPO/src/compiler/lower/primitives.iyi" \
  '    converted = low.builder.select(below, min, converted)' '    nil' -- cross_core_check lowprim_float_to_int_sat || status=1
# The exceptional exit's pieces, read from an MSVC module on every host.
prove_mutation 'an MSVC handler catches into no slot' "$REPO/src/compiler/lower/ensure.iyi" \
  '  slot = low.alloca(exception_ir, "")' '  slot = low.builder.const_null_pointer' -- cross_core_check lowcross_defer_overflow || status=1
prove_mutation 'an MSVC handler rethrows with no throw info' "$REPO/src/compiler/lower/ensure.iyi" \
  '  args = [slot, info] of Value' '  args = [slot, low.builder.const_null_pointer] of Value' -- cross_core_check lowcross_defer_overflow || status=1
prove_mutation 'the void* type descriptor is named for another type' "$REPO/src/compiler/lower/ensure.iyi" \
  'low.builder.const_string(".PEAX")' 'low.builder.const_string(".PEAH")' -- cross_module_check lowcross_defer_overflow || status=1
# A rethrow after a cleanup that never returns, with an outer handler open: the `invoke_out` block hosted still writes,
# in a def the ensure makes NoReturn.
prove_mutation "an MSVC target's rethrow after a cleanup that ended writes no invoke_out block" "$REPO/src/compiler/lower/ensure.iyi" \
  '  ended = at_terminator?(low)' '  return if at_terminator?(low)
  ended = false' -- cross_core_check lowcross_defer_rethrow_end || status=1
prove_mutation "a handler whose ensure never returns keeps its body's type" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'type = cleanup_type if cleanup_type.is_a?(NoReturnType)' 'nil' -- cross_core_check lowcross_defer_rethrow_end || status=1
# A call whose target raises, inside an MSVC handler's body (hosted codegen_call_or_invoke, `target_def.raises?`).
prove_mutation "an MSVC target's call to a def that raises is a call, not an invoke" "$REPO/src/compiler/lower/call.iyi" \
  'invoke_target?(low, mark, "the def #{target.name}")' 'false' -- cross_core_check lowcross_defer_invoke || status=1
prove_mutation "an MSVC target's call to a fun that raises is a call, not an invoke" "$REPO/src/compiler/lower/call.iyi" \
  'invoke_target?(low, mark, "the fun #{lib_fun.name}")' 'false' -- cross_core_check lowens_invoke || status=1
prove_mutation "a call to a target that raises does not mark its caller" "$REPO/src/compiler/lower/helpers.iyi" \
  '  return if mark == 0' '  return' -- cross_core_check lowcross_defer_invoke || status=1
prove_mutation "a cast does not mark its def" "$REPO/src/compiler/lower/helpers.iyi" \
  '  target.raises || body_casts?(low, target.body)' '  target.raises' -- cross_core_check lowcross_defer_invoke || status=1
prove_mutation "a call in a proc literal does not mark the def it is written in" "$REPO/src/compiler/lower/proc.iyi" \
  '  note_raises(low, low.raise_calls[name]? || 2)' '  nil' -- cross_core_check lowcross_defer_invoke || status=1
prove_mutation "an MSVC target's proc call in a handler body is a call, not an invoke" "$REPO/src/compiler/lower/primitives.iyi" \
  'fun_ptr, args, true)' 'fun_ptr, args, false)' -- cross_core_check lowcross_defer_invoke || status=1
prove_mutation "a def's @[Raises] is dropped" "$REPO/src/compiler/semantic/top_level.iyi" \
  '        node.raises = true if annotation_type.object_id == @program.types["Raises"].object_id' '        nil' -- cross_core_check lowcross_defer_invoke || status=1
prove_mutation "a fun's @[Raises] is dropped" "$REPO/src/compiler/semantic/top_level.iyi" \
  'record.raises = true if annotation_type == @program.types["Raises"]' 'nil' -- cross_core_check lowens_invoke || status=1
# Each mark site of the hosted cleanup a call in a handler's body reads (lowcross_defer_marks).
prove_mutation "a raising primitive does not mark its caller" "$REPO/src/compiler/lower/call.iyi" \
  'note_raises(low, 1) if def_raises?(low, def_node) && call_kept?(low, node)' 'nil' -- cross_core_check lowcross_defer_marks || status=1
prove_mutation "an inlined target that raises does not mark its caller" "$REPO/src/compiler/lower/call.iyi" \
  '  note_raises(low, 1) if def_raises?(low, def_node)
  body = inline_body(low, def_node)' '  body = inline_body(low, def_node)' -- cross_core_check lowcross_defer_marks || status=1
prove_mutation "a yielding def's own mark does not reach its caller" "$REPO/src/compiler/lower/call.iyi" \
  '  note_raises(low, 1) if def_raises?(low, def_node)
  if def_node.uses_block_arg?' '  if def_node.uses_block_arg?' -- cross_core_check lowcross_defer_marks || status=1
prove_mutation "a default-argument wrapper drops its def's @[Raises]" "$REPO/src/compiler/semantic/default_arguments.iyi" \
  '    wrapper.free_vars = DefaultArguments.copy_free_vars(rec_def.free_vars)
    wrapper.calls_super = rec_def.calls_super
    wrapper.calls_initialize = rec_def.calls_initialize
    wrapper.calls_previous_def = rec_def.calls_previous_def
    wrapper.share_annotated = rec_def.share_annotated
    wrapper.no_preempt = rec_def.no_preempt
    wrapper.raises = rec_def.raises' '    wrapper.free_vars = DefaultArguments.copy_free_vars(rec_def.free_vars)
    wrapper.calls_super = rec_def.calls_super
    wrapper.calls_initialize = rec_def.calls_initialize
    wrapper.calls_previous_def = rec_def.calls_previous_def
    wrapper.share_annotated = rec_def.share_annotated
    wrapper.no_preempt = rec_def.no_preempt' -- cross_core_check lowcross_defer_marks || status=1
prove_mutation "a constant's initialiser lowered at its first read does not mark the reading def" "$REPO/src/compiler/lower/const.iyi" \
  '  note_raises(low, st.unsettled && mark != 0 ? 2 : mark)' '  nil' -- cross_core_check lowcross_defer_marks || status=1
prove_mutation "a constant first read in a fun body written before still marks the def that reads it next" "$REPO/src/compiler/lower/const.iyi" \
  '  first = st.init_fn.nil? && !st.cleaned' '  first = st.init_fn.nil?' -- cross_core_check lowcross_defer_marks || status=1
prove_mutation "a folded constant's raising value does not mark the def that first reads it" "$REPO/src/compiler/lower/const.iyi" \
  '    note_folded_read(low, c, true)' '    nil' -- cross_core_check lowcross_defer_marks || status=1
prove_mutation "a folded constant's path value does not clean the constant it names" "$REPO/src/compiler/lower/const.iyi" \
  '      return if target.nil?' '      return' -- cross_core_check lowcross_defer_marks || status=1
prove_mutation "a folded constant's call that does not raise marks its reader" "$REPO/src/compiler/lower/helpers.iyi" \
  'call_target_raises(low, call, [] of String)' '1' -- cross_core_check lowcross_defer_marks || status=1
prove_mutation "an integer constant's value global starts as null, not zero" "$REPO/src/compiler/lower/const.iyi" \
  'ir.int? ? low.builder.const_int(ir, 0_i64) :' 'false ? low.builder.const_int(ir, 0_i64) :' -- cross_module_check lowcross_defer_marks || status=1
# A literal constant a fun body not lowered yet reads marks nothing: the call to later_lit is a call, not refused.
literal_read_check() {
  local rc=0
  cross_core_check lowcross_defer_marks || rc=$?
  if [ "$rc" -eq 2 ] && grep -Fq "a call to the fun later_lit inside an MSVC handler's body" "$WORK/lowcross_defer_marks.cross.$CROSS_TARGET.err"; then
    return 1
  fi
  return "$rc"
}
prove_mutation "a literal constant a fun body not lowered yet reads leaves the fun's mark unsettled" "$REPO/src/compiler/lower/const.iyi" \
  '    return folded_value_raises?(low, c) ? 2 : 0' '    return 2' -- literal_read_check || status=1
# A fun the main code calls before its definition is lowered (later_lit) was declared at that call: the deferred-fun path
# reuses the declaration as hosted codegen_fun does (fun.cr:717-725), so defining it afresh panics by its name.
redeclared_fun_check() {
  local rc=0
  cross_core_check lowcross_defer_marks || rc=$?
  if [ "$rc" -eq 2 ] && grep -Fq "a function or global named later_lit already exists" "$WORK/lowcross_defer_marks.cross.$CROSS_TARGET.err"; then
    echo "decisive: the port panicked: a function or global named later_lit already exists"
    return 1
  fi
  return "$rc"
}
prove_mutation "a deferred fun's body does not reuse the declaration an earlier call made" "$REPO/src/compiler/lower/lower.iyi" \
  '    fn = declared_or_defined_fun(low, name, fun_def_type(low, rec, ret))' '    fn = low.module.define_function(name, fun_def_type(low, rec, ret))' -- redeclared_fun_check || status=1
# The once entry is `__crystal_once` without the iyi prelude: one named otherwise is not in the module, and the port
# refuses the read by that name.
once_name_check() {
  local rc=0
  cross_core_check lowcross_defer_marks || rc=$?
  if [ "$rc" -eq 2 ] && grep -Fq "__iyi_once is not declared in the module" "$WORK/lowcross_defer_marks.cross.$CROSS_TARGET.err"; then
    return 1
  fi
  return "$rc"
}
prove_mutation "a program without the iyi prelude is initialised through __iyi_once" "$REPO/src/compiler/lower/const.iyi" \
  '? "__crystal_once" : "__iyi_once"' '? "__iyi_once" : "__iyi_once"' -- once_name_check || status=1
recursive_raises_mutant() {
  if ! "$IYI" build -o "$WORK_NATIVE/cross-m$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/cross-m.build.log" 2>&1; then
    cat "$WORK/cross-m.build.log" | tee "$WORK/m.invalid"
    return 2
  fi
  recursive_raises_check "$WORK/cross-m$EXE"
}
prove_mutation "a call to a recursive def inside an MSVC handler's body is guessed, not refused" "$REPO/src/compiler/lower/helpers.iyi" \
  '  if mark == 2' '  if false' -- recursive_raises_mutant || status=1
const_order_mutant() {
  if ! "$IYI" build -o "$WORK_NATIVE/cross-m$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/cross-m.build.log" 2>&1; then
    cat "$WORK/cross-m.build.log" | tee "$WORK/m.invalid"
    return 2
  fi
  unsettled_raises_check "$WORK/cross-m$EXE" "$1" "${2:-def reads_dead}"
}
prove_mutation "a constant read in a branch of a fun body is cleaned there, as if the branch were kept" "$REPO/src/compiler/lower/const.iyi" \
  '      @now = false
      node.as(If).then.accept(self)' '      node.as(If).then.accept(self)' -- const_order_mutant wait_lowcross_defer_constdead || status=1
prove_mutation "a constant read after a call that never returns in a fun body is cleaned there" "$REPO/src/compiler/lower/const.iyi" \
  '    @now = false if node.is_a?(Return)' '    nil if node.is_a?(Return)' -- const_order_mutant wait_lowcross_defer_constexit || status=1
prove_mutation "a constant a fun body reaches through a def call is not recorded" "$REPO/src/compiler/lower/const.iyi" \
  '    record_targets(node.as(Call)) if node.is_a?(Call)' '    nil' -- const_order_mutant wait_lowcross_defer_consthelper || status=1
prove_mutation "an unsettled constant's raising initialiser marks its later reader as raising" "$REPO/src/compiler/lower/const.iyi" \
  'st.unsettled && mark != 0 ? 2 : mark' 'mark' -- const_order_mutant wait_lowcross_defer_consthelper || status=1
prove_mutation "a fun a fun body calls is not followed" "$REPO/src/compiler/lower/const.iyi" \
  '            @items << node.as(FunDef)
            @live << false' '            nil' -- const_order_mutant wait_lowcross_defer_constfunafter || status=1
prove_mutation "only the first reader of an unsettled constant is marked" "$REPO/src/compiler/lower/const.iyi" \
  '  return if init.nil? || !(first || st.unsettled)' '  return if init.nil? || !first' -- const_order_mutant wait_lowcross_defer_constfunreach "def helper" || status=1
prove_mutation "a read of an unsettled constant after its assignment marks nothing" "$REPO/src/compiler/lower/const.iyi" \
  '    note_const_read(low, st, false)' '    nil' -- const_order_mutant wait_lowcross_defer_constfunassign "def helper" || status=1
prove_mutation "a fun called before it is written is cleaned where it is written" "$REPO/src/compiler/lower/call.iyi" \
  '    unsettle_fun_consts(low, fun_node.as(FunDef)) unless low.fun_defs_done[real]?' '    nil' -- const_order_mutant wait_lowcross_defer_constfunearly "fun early" || status=1
prove_mutation "a fun body not lowered yet takes no mark from its constant reads" "$REPO/src/compiler/lower/call.iyi" \
  'fun_const_mark(low, lib_fun, [] of String))' '0)' -- const_order_mutant wait_lowcross_defer_constfunlater "fun late" || status=1
prove_mutation "a fun body not lowered yet takes no mark from the funs it calls" "$REPO/src/compiler/lower/const.iyi" \
  '        mark = raise_union(mark, fun_const_mark(low, callee.as(LibFun), seen))' '        nil' -- const_order_mutant wait_lowcross_defer_constfunnested "fun late" || status=1
prove_mutation "a well-known fun lowered on entry settles the reads it reaches" "$REPO/src/compiler/lower/lower.iyi" \
  '      unsettle_fun_consts(low, node)
      codegen_fun_def(low, node, false)' '      codegen_fun_def(low, node, false)' -- const_order_mutant wait_lowcross_defer_constwellknown || status=1
# A folded constant whose value raises, read in a fun body not lowered yet, leaves the fun's mark unsettled.
prove_mutation "a folded constant a fun body not lowered yet reads marks nothing, as a bare literal does" "$REPO/src/compiler/lower/const.iyi" \
  '    return folded_value_raises?(low, c) ? 2 : 0' '    return 0' -- const_order_mutant wait_lowcross_defer_constfunfolded "fun late" || status=1
linux_core_check() {
  CROSS_TARGET=x86_64-unknown-linux-gnu cross_core_check "$@"
}
prove_mutation_all "a quoted name's \\HH byte is read as the code point U+00HH" "$REPO/src/compiler/ir/parser.iyi" \
  'io.write_byte(code.to_u8)' 'io << code.to_i32.unsafe_chr' -- linux_core_check lowcross_utf8_name || status=1
prove_mutation "an uninitialized variable's value is the slot itself, not a load of it" "$REPO/src/compiler/lower/lower.iyi" \
  "low.last = to_lhs(low, slot.pointer, nt)" "low.last = slot.pointer" -- lower_core_check || status=1
prove_mutation "Pointer#malloc refuses a UInt64 count by inverting the size_t check" "$REPO/src/compiler/lower/primitives.iyi" \
  "  if count.type != low.typer.size_t" "  if count.type == low.typer.size_t" -- pointer_malloc_check || status=1
prove_mutation "Cast nil to Pointer emits llvm_nil instead of null pointer" "$REPO/src/compiler/lower/lower.iyi" \
  "      low.last = low.builder.const_null(low.typer.llvm_type(to_type))" "      low.last = llvm_nil(low)" -- lower_core_check || status=1
prove_mutation "a decided condition's branch keeps its own type, not the if's" "$REPO/src/compiler/lower/lower.iyi" \
  "    low.last = upcast(low, value, b, m)" "    low.last = value" -- lower_core_check || status=1
prove_mutation "a proc literal returns its body's type, not its declared wider return type" "$REPO/src/compiler/lower/proc.iyi" \
  "ret_ir, proc.return_type, class_owner" "ret_ir, low.analysed.type_of?(node.def.body).as(Type), class_owner" -- lower_core_check || status=1
prove_mutation "a dispatched arm with a block inlines at the call's type, not the arm's" "$REPO/src/compiler/lower/call.iyi" \
  "codegen_call_with_block(low, node, block.as(Block), arm.definition, arm_ret," "codegen_call_with_block(low, node, block.as(Block), arm.definition, ret," -- lower_core_check || status=1
prove_mutation "a yield through a captured block is not expanded to block.call" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  "    if ba = captured_block_param" "    if ba = (false ? captured_block_param : nil)" -- lower_core_check lower_yield_captured_block \
  '^lower: visit\(yield with no block in scope \(hosted codegen\.cr: visit\(Yield\), a block of an enclosing block body\)\) \(hosted codegen\.cr\) is not ported yet$' || status=1
prove_mutation "NilableCast branches swap matches and doesnt_match" "$REPO/src/compiler/lower/lower.iyi" \
  '    doesnt_match_block = low.new_block("doesnt_match")
    low.builder.cond_br(cmp, matches_block, doesnt_match_block)

    low.builder.position_at_end(doesnt_match_block)
    nil_val = llvm_nil(low)' \
  '    doesnt_match_block = low.new_block("doesnt_match")
    low.builder.cond_br(cmp, doesnt_match_block, matches_block)

    low.builder.position_at_end(doesnt_match_block)
    nil_val = llvm_nil(low)' -- lower_core_check || status=1
prove_mutation "an assigned parameter's local copy starts at zero" "$REPO/src/compiler/lower/fun.iyi" \
  "          store_aligned(low, val, pointer)" "          store_aligned(low, low.builder.const_zero(val.type), pointer)" -- lower_core_check || status=1
prove_mutation "is_a? on NilableType tests non-null instead of null" "$REPO/src/compiler/lower/cast.iyi" \
  "    is_null = low.builder.icmp(IntPredicate::EQ, value, low.builder.const_null_pointer)" "    is_null = low.builder.icmp(IntPredicate::NE, value, low.builder.const_null_pointer)" -- lower_core_check || status=1
prove_mutation "union match function combines members with AND instead of OR" "$REPO/src/compiler/lower/cast.iyi" \
  "        acc = low.builder.bitwise_or(cur, cond)" "        acc = low.builder.bitwise_and(cur, cond)" -- lower_core_check || status=1
# A symbol is its index in the order typing first numbers it (lower_symbol_order: the definition-site probes number
# `:picked` and `:early` before the program's own code reads `:early` again).
prove_mutation "every symbol is numbered 0" "$REPO/src/compiler/semantic/top_level.iyi" \
  "    @symbol_indexes[name] = @symbols.size" "    @symbol_indexes[name] = 0" -- lower_core_check || status=1
prove_mutation "a symbol typed again is numbered again" "$REPO/src/compiler/semantic/top_level.iyi" \
  "    return if @symbol_indexes.has_key?(name)" "    return if false" -- lower_core_check || status=1
# The symbol table itself: lower_gate.iyi drops every line that names a string constant (`@"'`), the table's
# initialiser included, so the function comparison sees only the indexes. symbol_check compares, for each fixture,
# every function (lower) and the names the `:symbol_table` initialiser lists, in order, against the hosted module.
# The initializer, constant and macro orders are checked by the calls gate (lowcall_symbol_*: its driver keeps the
# instance-variable initializers `new` runs).
SYMBOL_FIXTURES="lower_symbol_order lower_symbol"
symbol_table_names() {
  awk '/^@":symbol_table" = / { s = $0; while (match(s, /@"\x27[^"]*\x27"/)) { print substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH) } }' "$1"
}
symbol_check() {
  "$IYI" build -o "$WORK_NATIVE/port-sym$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/sym.build.log" 2>&1 || { cat "$WORK/sym.build.log"; return 2; }
  local n result
  for n in $SYMBOL_FIXTURES; do
    [ -s "$WORK/$n.oracle.ll" ] || { echo "INVALID: $n has no hosted module"; return 2; }
    result=0
    "$WORK/port-sym$EXE" lower "$REPO_NATIVE/bench/fixtures/$n.iyi" "$WORK_NATIVE/$n.oracle.ll" > "$WORK/sym.out" 2> "$WORK/sym.err" || result=$?
    if [ "$result" -ne 0 ]; then
      echo "decisive: $n did not lower: $(awk 'NR==1' "$WORK/sym.err")"
      return 1
    fi
    awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); exit !(a[2] == b[2] && b[2] > 0) }' "$WORK/sym.out" || { echo "decisive: $n: a function differs"; return 1; }
    "$WORK/port-sym$EXE" emit "$REPO_NATIVE/bench/fixtures/$n.iyi" "$WORK_NATIVE/$n.oracle.ll" > "$WORK/sym.ll" 2> "$WORK/sym.emit.err" || { echo "decisive: $n did not emit: $(awk 'NR==1' "$WORK/sym.emit.err")"; return 1; }
    symbol_table_names "$WORK/$n.oracle.ll" > "$WORK/sym.hosted.names"
    symbol_table_names "$WORK/sym.ll" > "$WORK/sym.port.names"
    [ -s "$WORK/sym.hosted.names" ] || { echo "INVALID: $n: the hosted module has no symbol table"; return 2; }
    cmp -s "$WORK/sym.hosted.names" "$WORK/sym.port.names" || { echo "decisive: $n: symbol table $(tr '\n' ' ' < "$WORK/sym.port.names")differs from hosted $(tr '\n' ' ' < "$WORK/sym.hosted.names")"; return 1; }
  done
  return 0
}
echo "  symbol tables of $SYMBOL_FIXTURES:"
if symbol_check; then
  echo "    every function and the table's names identical to hosted"
  prove_mutation "every slot of the symbol table is the first symbol" "$REPO/src/compiler/lower/symbols.iyi" \
    '    pointers << build_string_constant(low, name)' '    pointers << build_string_constant(low, names[0])' -- symbol_check || status=1
else
  echo "    FAIL: a symbol table differs from hosted (see above)"
  status=1
fi

# The module-level count: how many CORE_CHECK_FIXTURES match the hosted module in every item, module-level included.
# A patch that changes only module-level text lowers the count, and this check catches it.
core_module_count() {
  same=0
  for n in $CORE_CHECK_FIXTURES; do
    if ! "$1" lower "$REPO_NATIVE/bench/fixtures/$n.iyi" "$WORK_NATIVE/$n.oracle.ll" > "$WORK/cmc.out" 2> "$WORK/cmc.err"; then
      echo "INVALID: core module count failed to lower $n" >&2
      cat "$WORK/cmc.err" >&2
      return 2
    fi
    if awk '/^SUMMARY/ { split($4, a, "="); exit !(a[2] == 1) }' "$WORK/cmc.out"; then
      same=$((same + 1))
    fi
  done
  echo "$same"
}
module_count_check() {
  "$IYI" build -o "$WORK_NATIVE/port-mm$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/mm.build.log" 2>&1 || { cat "$WORK/mm.build.log"; return 2; }
  local count
  count="$(core_module_count "$WORK/port-mm$EXE")" || return 2
  [ "$count" -ge "$module_baseline" ]
}
module_baseline="$(core_module_count "$WORK/port$EXE")" || { echo 'FAIL: core module baseline could not be measured'; exit 1; }
echo "  module-level baseline over the checked fixtures: $module_baseline"
prove_mutation "the argc global is external, not internal (module-level text only)" "$REPO/src/compiler/lower/lower.iyi" \
  "argc_global.linkage = Linkage::Internal" "argc_global.linkage = Linkage::External" -- module_count_check || status=1
# lowconst_runtime_init: a string's address is the initialiser of a constant global, and an Int32 constant's global
# starts at `i32 0` (hosted create_initialize_const_function); each differs only at module level.
prove_mutation "a constant initialised with a string's address is stored at run time" "$REPO/src/compiler/lower/const.iyi" \
  '    elsif constant_value?(val)' '    elsif false' -- module_count_check || status=1
prove_mutation "a run-time-initialised Int constant's global starts as null, not 0" "$REPO/src/compiler/lower/const.iyi" \
  '      global.initializer = ir.int? ? low.builder.const_int(ir, 0_i64) : (ir.float? ? low.builder.const_float(ir, 0.0) : low.builder.const_null(ir))' \
  '      global.initializer = low.builder.const_null(ir)' -- module_count_check || status=1

# A class allocated before the use that makes its virtual type. The oracle is built against the
# minimal arena prelude (IYI_PATH ends so the hosted compiler's iyi_prelude? is true and the
# allocation loads @"Base:headed"). The port analyses the prelude and the fixture as one source.
# Compared: the new function's body and the headed globals. The rest of the module is the
# compiler's own identity and the injected builtins, which this check does not claim.
headed_late_ir() {
  local portbin="$1"
  local pre="$REPO/bench/fixtures/lower_headed_prelude"
  local fix="$REPO/bench/fixtures/lower_headed_late.iyi"
  local target=() output="$WORK_NATIVE/headed$EXE"
  if [ "$HOST_ID" != darwin-arm64 ]; then target=(--cross-compile --target aarch64-apple-darwin); output="$WORK_NATIVE/headed.o"; fi
  IYI_PATH="$(native_path "$pre")" "$IYI" build ${target[@]+"${target[@]}"} --emit llvm-ir --no-debug -o "$output" "$(native_path "$fix")" > "$WORK/headed.hosted.log" 2>&1 || { cat "$WORK/headed.hosted.log"; return 2; }
  [ -s "$WORK/headed.ll" ] || return 1
  awk "$CALL_TYPES" "$WORK/headed.ll" > "$WORK/headed.rewritten.ll" || return 1
  "$portbin" oracle "$WORK_NATIVE/headed.rewritten.ll" > "$WORK/headed.hostnorm" 2> "$WORK/headed.oracle.err" || { cat "$WORK/headed.oracle.err"; return 2; }
  "$portbin" emit "$(native_path "$fix")" "$WORK_NATIVE/headed.ll" "$(native_path "$pre")/iyi/prelude.iyi" > "$WORK/headed.port.ll" 2> "$WORK/headed.port.err" || { cat "$WORK/headed.port.err"; return 2; }
  "$PY" - "$WORK_NATIVE/headed.hostnorm" "$WORK_NATIVE/headed.port.ll" << 'PY' || return 1
import sys
def grab(text):
    out = []
    on = False
    for line in text.splitlines():
        if not on and "Base::new:Base" in line and line.startswith("define"):
            on = True
            continue
        if on:
            out.append(line)
            if line == "}":
                break
    return out
def headed(text):
    return [line for line in text.splitlines() if line.startswith('@"Base:headed"') or line.startswith('@"Child:headed"')]
host = open(sys.argv[1]).read()
port = open(sys.argv[2]).read()
hb, pb = grab(host), grab(port)
hh, ph = headed(host), headed(port)
if hb != pb or hh != ph or not hb or not hh:
    sys.stderr.write("headed body or global differs\n")
    sys.exit(1)
PY
}
headed_late_check() {
  "$IYI" build -o "$WORK_NATIVE/port-h$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/headed.build.log" 2>&1 || { cat "$WORK/headed.build.log"; return 2; }
  headed_late_ir "$WORK/port-h$EXE"
}
echo
echo "== 2c. Headed byte is a global filled after every def"
if headed_late_check; then
  echo "  lower_headed_late: *Base::new:Base body and headed globals identical to the hosted module"
  if ! "$IYI" build -o "$WORK_NATIVE/compile_native$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/headed.tool.log" 2>&1 ||
     ! "$WORK/compile_native$EXE" "$WORK_NATIVE/headed.port.ll" -o "$WORK_NATIVE/headed.native" > "$WORK/headed.native.log" 2>&1; then
    echo "  lower_headed_late: the native tool could not emit Mach-O"
    cat "$WORK/headed.tool.log" "$WORK/headed.native.log" 2>/dev/null
    status=1
  elif [ "$HOST_ID" != darwin-arm64 ]; then
    host_limited 'headed byte: AArch64 Mach-O signature and execution require macOS arm64'
  elif codesign -v --strict "$WORK/headed.native" > /dev/null 2>&1; then
    timeout 30 "$WORK/headed.native" > "$WORK/headed.native.out" 2>&1; ns=$?
    timeout 30 "$WORK/headed$EXE" > "$WORK/headed.hosted.out" 2>&1; hs=$?
    if [ "$ns" = "$hs" ] && cmp -s "$WORK/headed.native.out" "$WORK/headed.hosted.out"; then
      echo "  lower_headed_late: native executable runs to the hosted result (status $hs)"
    else
      echo "  lower_headed_late: native status $ns, hosted $hs"
      status=1
    fi
  else
    echo "  lower_headed_late: native signature verification failed"
    status=1
  fi
else
  echo "  lower_headed_late: DIVERGED"
  awk 'NR<=8' "$WORK/headed.port.err" "$WORK/headed.hosted.log" "$WORK/headed.oracle.err"
  status=1
fi
prove_mutation "the headed byte is a constant chosen at the allocation" "$REPO/src/compiler/lower/primitives.iyi" \
  'load_aligned(low, low.module.types.int8, headed_global(low, t))' \
  'low.builder.const_int(low.module.types.int8, 0_i64)' -- headed_late_check || status=1

string_fields_ir() {
  local portbin="$1"
  local pre="$REPO/bench/fixtures/lower_headed_prelude"
  local fix="$REPO/bench/fixtures/lower_string_fields.iyi"
  local target=() output="$WORK_NATIVE/sfields$EXE"
  if [ "$HOST_ID" != darwin-arm64 ]; then target=(--cross-compile --target aarch64-apple-darwin); output="$WORK_NATIVE/sfields.o"; fi
  IYI_PATH="$(native_path "$pre")" "$IYI" build ${target[@]+"${target[@]}"} --emit llvm-ir --no-debug -o "$output" "$(native_path "$fix")" > "$WORK/sfields.hosted.log" 2>&1 || { cat "$WORK/sfields.hosted.log"; return 2; }
  [ -s "$WORK/sfields.ll" ] || return 1
  "$portbin" emit "$(native_path "$fix")" "$WORK_NATIVE/sfields.ll" "$(native_path "$pre")/iyi/prelude.iyi" > "$WORK/sfields.port.ll" 2> "$WORK/sfields.port.err" || { cat "$WORK/sfields.port.err"; return 2; }
  "$PY" - "$WORK_NATIVE/sfields.ll" "$WORK_NATIVE/sfields.port.ll" << 'PY' || return 1
import sys
def lines(text):
    globals = []
    pointers = []
    contexts = set()
    for line in text.splitlines():
        stripped = line.strip()
        if stripped.startswith("@\"'hi'\" ="):
            globals.append(stripped.split("=", 1)[1].strip())
        start = 0
        needle = "getelementptr inbounds ({ i64,"
        while True:
            at = stripped.find(needle, start)
            if at < 0:
                break
            end = stripped.find(")", at)
            piece = stripped[at:end + 1] if end >= 0 else stripped[at:]
            if "\"'hi'\"" in piece and "i32 0, i32 1" in piece:
                pointers.append(piece)
                if stripped.startswith('@GREETING ='):
                    contexts.add("constant")
                elif stripped.startswith('@":symbol_table" ='):
                    contexts.add("symbol")
                elif ' call ' in stripped:
                    contexts.add("call")
            start = at + len(needle)
    return globals, pointers, contexts
host_g, host_p, host_c = lines(open(sys.argv[1]).read())
port_g, port_p, port_c = lines(open(sys.argv[2]).read())
if host_g != port_g or host_p != port_p or len(host_g) != 1 or len(host_p) < 4 or host_c != {"constant", "symbol", "call"} or port_c != host_c:
    sys.stderr.write("string literal lines differ\n")
    sys.exit(1)
PY
}
string_fields_check() {
  "$IYI" build -o "$WORK_NATIVE/port-sf$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/sfields.build.log" 2>&1 || { cat "$WORK/sfields.build.log"; return 2; }
  string_fields_ir "$WORK/port-sf$EXE" || return $?
  "$IYI" build -o "$WORK_NATIVE/sfields.tool$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/sfields.tool.log" 2>&1 || { cat "$WORK/sfields.tool.log"; return 2; }
  "$WORK/sfields.tool$EXE" "$WORK_NATIVE/sfields.port.ll" -o "$WORK_NATIVE/sfields.native" > "$WORK/sfields.native.log" 2>&1 || { cat "$WORK/sfields.native.log"; return 2; }
  if [ "$HOST_ID" != darwin-arm64 ]; then
    host_limited 'string fields: AArch64 Mach-O signature and execution require macOS arm64'
    return 0
  fi
  codesign -v --strict "$WORK/sfields.native" > /dev/null 2>&1 || { echo "  lower_string_fields: FAIL, native signature invalid"; return 2; }
  timeout 30 "$WORK/sfields.native" > "$WORK/sfields.native.out" 2>&1; ns=$?
  timeout 30 "$WORK/sfields$EXE" > "$WORK/sfields.hosted.out" 2>&1; hs=$?
  [ "$ns" = "$hs" ] && cmp -s "$WORK/sfields.native.out" "$WORK/sfields.hosted.out"
}
echo
echo "== 2c4. An iyi string literal is the object past the header word"
if string_fields_check; then
  if [ "$HOST_ID" = darwin-arm64 ]; then
    echo "  lower_string_fields: literal lines identical to hosted, native status matches"
  else
    echo "  lower_string_fields: literal lines identical to hosted, AArch64 Mach-O emitted"
  fi
  prove_mutation "an iyi string literal is the global, not the object" "$REPO/src/compiler/lower/helpers.iyi" \
    '  if low.typer.iyi_layout' \
    '  if false' -- string_fields_check || status=1
else
  echo "  lower_string_fields: DIVERGED"
  awk 'NR<=12' "$WORK/sfields.port.err" "$WORK/sfields.hosted.log" "$WORK/sfields.native.log"
  status=1
fi

probe_reuse_check() {
  "$IYI" build -o "$WORK_NATIVE/port-p$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/probe.build.log" 2>&1 || { cat "$WORK/probe.build.log"; return 2; }
  local result=0
  "$WORK/port-p$EXE" probe-reuse "$REPO_NATIVE/bench/fixtures/lower_probe_reuse.iyi" > "$WORK/probe.out" 2>"$WORK/probe.err" || result=$?
  if [ "$result" -eq 0 ] && grep -Fxq 'callee-clean=0' "$WORK/probe.out"; then
    : > "$WORK/probe.baseline"
    return 0
  fi
  if [ "$result" -eq 1 ] && [ -f "$WORK/probe.baseline" ] &&
     grep -Fxq 'callee-clean=1' "$WORK/probe.out" &&
     expected_refusal 1 "$WORK/probe.err" src/compiler/lower/pending.iyi '^lower: visit\(next outside a while or a block \(hosted codegen\.cr: visit\(Next\)\)\) \(hosted codegen\.cr\) is not ported yet$'; then
    echo 'decisive: callee-clean=1'
    return 1
  fi
  echo 'INVALID: probe-reuse did not complete or report its expected marker'
  cat "$WORK/probe.out" "$WORK/probe.err"
  return 2
}
echo
echo "== 2d. A failed probe does not leave a callee a later call records clean"
if probe_reuse_check; then
  echo "  lower_probe_reuse: the callee is not clean"
else
  echo "  lower_probe_reuse: the callee was recorded clean"
  awk 'NR<=8' "$WORK/probe.err" "$WORK/probe.out" "$WORK/probe.build.log"
  status=1
fi
prove_mutation "the completed-emission check dropped" "$REPO/src/compiler/lower/fun.iyi" \
  'return existing.as(Function) if fun_emission_done?(low.module, name) || low.emitting[name]?' \
  'return existing.as(Function)' -- probe_reuse_check || status=1
struct_join_check() {
  "$IYI" build -o "$WORK_NATIVE/port-join$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/join.build.log" 2>&1 || { cat "$WORK/join.build.log"; return 2; }
  "$WORK/port-join$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_struct_if_join.iyi" "$WORK_NATIVE/lower_struct_if_join.oracle.ll" > "$WORK/join.out" 2> "$WORK/join.err" || { cat "$WORK/join.err"; return 2; }
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/join.out"
}
if struct_join_check; then
  prove_mutation "a struct does not join by pointer" "$REPO/src/compiler/lower/lower.iyi" \
    '  passed_by_value?(t)' '  false' -- struct_join_check || status=1
else
  echo "FAIL: struct join does not match the hosted module"
  status=1
fi
struct_cast_check() {
  "$IYI" build -o "$WORK_NATIVE/port-struct-cast$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/struct-cast.build.log" 2>&1 || { cat "$WORK/struct-cast.build.log"; return 2; }
  for name in lower_case_nilable_struct lower_same_struct_cast; do
    "$WORK/port-struct-cast$EXE" lower "$REPO_NATIVE/bench/fixtures/$name.iyi" "$WORK_NATIVE/$name.oracle.ll" > "$WORK/struct-cast.out" 2> "$WORK/struct-cast.err" || { cat "$WORK/struct-cast.err"; return 2; }
    awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/struct-cast.out" || return 1
  done
}
if struct_cast_check; then
  prove_mutation "a narrowed struct cast reads the union tag as the struct" "$REPO/src/compiler/lower/lower.iyi" \
    '      if !lv.already_loaded && TypeIndirection.remove_indirection(lv.type).full_name == obj_type.full_name' \
    '      if !lv.already_loaded' -- struct_cast_check || status=1
else
  echo "FAIL: struct casts do not match hosted modules"
  status=1
fi
# A folded branch (hosted codegen.cr: visit(If), truthy? and falsey?) lowers its condition for its effects and the
# kept arm only, and converts the arm's value to the type of the whole expression. The fixtures hold each way a
# condition folds and each type the arm is converted to; their modules are the hosted ones, function for function.
folded_branch_check() {
  "$IYI" build -o "$WORK_NATIVE/port-folded$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/folded.build.log" 2>&1 || { cat "$WORK/folded.build.log"; return 2; }
  local name
  for name in "$@"; do
    "$WORK/port-folded$EXE" lower "$REPO_NATIVE/bench/fixtures/$name.iyi" "$WORK_NATIVE/$name.oracle.ll" > "$WORK/folded.out" 2> "$WORK/folded.err" || { cat "$WORK/folded.err"; return 2; }
    awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/folded.out" || return 1
  done
}
echo
echo "== 2e. A folded branch gives its kept arm the type of the whole expression"
if folded_branch_check lower_folded_paths lower_folded_shapes lower_folded_effects lower_folded_logic; then
  echo "  lower_folded_paths, lower_folded_shapes, lower_folded_effects, lower_folded_logic: IR identical to hosted"
  prove_mutation "a branch folded by a literal keeps its arm's type" "$REPO/src/compiler/lower/lower.iyi" \
    $'    taken = cond_node.is_a?(BoolLiteral) && cond_node.as(BoolLiteral).value\n    codegen_folded_branch(low, node, taken ? then_node : else_node)' \
    $'    taken = cond_node.is_a?(BoolLiteral) && cond_node.as(BoolLiteral).value\n    codegen_node(low, taken ? then_node : else_node)' -- folded_branch_check lower_folded_paths lower_folded_shapes || status=1
  prove_mutation "a branch folded by a type test keeps its arm's type" "$REPO/src/compiler/lower/lower.iyi" \
    $'      taken = negated ? !decided.as(Bool) : decided.as(Bool)\n      codegen_folded_branch(low, node, taken ? then_node : else_node)' \
    $'      taken = negated ? !decided.as(Bool) : decided.as(Bool)\n      codegen_node(low, taken ? then_node : else_node)' -- folded_branch_check lower_folded_paths lower_folded_effects || status=1
  prove_mutation "a branch folded by a settled condition keeps its arm's type" "$REPO/src/compiler/lower/lower.iyi" \
    '    codegen_folded_branch(low, node, settled.as(Bool) ? then_node : else_node)' \
    '    codegen_node(low, settled.as(Bool) ? then_node : else_node)' -- folded_branch_check lower_folded_paths lower_folded_logic || status=1
  prove_mutation "the dropped arm of a settled condition is lowered ahead of the kept one" "$REPO/src/compiler/lower/lower.iyi" \
    '    codegen_folded_branch(low, node, settled.as(Bool) ? then_node : else_node)' \
    $'    codegen_node(low, settled.as(Bool) ? else_node : then_node)\n    codegen_folded_branch(low, node, settled.as(Bool) ? then_node : else_node)' -- folded_branch_check lower_folded_effects lower_folded_logic || status=1
  prove_mutation "a folded type test runs its receiver twice" "$REPO/src/compiler/lower/lower.iyi" \
    $'        codegen_node(low, folded_obj)\n' \
    $'        codegen_node(low, folded_obj)\n        codegen_node(low, folded_obj)\n' -- folded_branch_check lower_folded_effects || status=1
else
  echo "FAIL: folded branches do not match the hosted modules"
  awk 'NR<=12' "$WORK/folded.err" "$WORK/folded.out" "$WORK/folded.build.log"
  status=1
fi
if folded_branch_check lower_responds_receiver; then
  echo "  lower_responds_receiver: IR identical to hosted"
  prove_mutation "responds_to? does not run a receiver that is not a variable" "$REPO/src/compiler/lower/lower.iyi" \
    '  return if obj.is_a?(Var) || obj.is_a?(InstanceVar) || obj.is_a?(ClassVar)' \
    '  return' -- folded_branch_check lower_responds_receiver || status=1
  prove_mutation "a branch folded by responds_to? keeps its arm's type" "$REPO/src/compiler/lower/lower.iyi" \
    $'    taken = responds_to_value(low, cond_node.as(RespondsTo))\n    codegen_folded_branch(low, node, taken ? then_node : else_node)' \
    $'    taken = responds_to_value(low, cond_node.as(RespondsTo))\n    codegen_node(low, taken ? then_node : else_node)' -- folded_branch_check lower_folded_paths lower_responds_receiver || status=1
else
  echo "FAIL: responds_to? of a receiver that is not a variable does not match the hosted module"
  awk 'NR<=12' "$WORK/folded.err" "$WORK/folded.out" "$WORK/folded.build.log"
  status=1
fi
# A union or virtual receiver whose types all answer alike folds as the hosted cleanup folds it; one whose
# types answer differently is matched by type id at run time in the hosted codegen, which the port refuses
# by name instead of folding to one answer (src/compiler/lower/NEEDS.md, folded branches).
responds_refusal_check() {
  "$IYI" build -o "$WORK_NATIVE/port-responds$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/responds.build.log" 2>&1 || { cat "$WORK/responds.build.log"; return 2; }
  local name result
  for name in responds_union_refuse responds_virtual_refuse; do
    "$WORK/port-responds$EXE" lower "$REPO_NATIVE/bench/fixtures/$name.iyi" "$WORK_NATIVE/lower_exit.oracle.ll" > "$WORK/responds.out" 2> "$WORK/responds.err"
    result=$?
    [ "$result" -ne 0 ] || return 1
    if ! expected_refusal "$result" "$WORK/responds.err" src/compiler/lower/pending.iyi '^lower: visit\(responds_to\?\(:available\) on .*, whose types answer differently \(hosted codegen\.cr: codegen_type_filter matches the type id at run time\)\)'; then
      echo "INVALID: $name failed outside its named refusal"
      cat "$WORK/responds.err"
      return 2
    fi
  done
}
if folded_branch_check lower_responds_union && responds_refusal_check; then
  echo "  lower_responds_union: IR identical to hosted; a union and a virtual receiver whose types answer differently: refused by name"
  prove_mutation "responds_to? of a union or virtual receiver is answered from the static type alone" "$REPO/src/compiler/lower/call.iyi" \
    '  answer = static_responds_to(TypeIndirection.remove_indirection(t.as(Type)), node.name)' \
    '  answer = responds_to_name?(t.as(Type), node.name).as(Bool?)' -- folded_branch_check lower_responds_union || status=1
  prove_mutation "responds_to? of a receiver whose types answer differently is folded to false" "$REPO/src/compiler/lower/call.iyi" \
    $'    return false if answering == 0\n    return nil' \
    $'    return false if answering == 0\n    return false' -- responds_refusal_check || status=1
  prove_mutation "responds_to? of a virtual receiver ignores its subclasses" "$REPO/src/compiler/lower/call.iyi" \
    '    return subclass_responds_to?(base, name) ? nil : false' \
    '    return false' -- responds_refusal_check || status=1
else
  echo "FAIL: responds_to? of a union or virtual receiver does not match the hosted module or its named refusal"
  awk 'NR<=12' "$WORK/folded.err" "$WORK/folded.out" "$WORK/responds.err" "$WORK/folded.build.log"
  status=1
fi
virtual_ivar_check() {
  local expected_mutant_refusal="${1:-}" expected_site="${2:-src/compiler/lower/pending.iyi}"
  "$IYI" build -o "$WORK_NATIVE/port-virtual-ivar$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/virtual-ivar.build.log" 2>&1 || { cat "$WORK/virtual-ivar.build.log"; return 2; }
  "$WORK/port-virtual-ivar$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_virtual_ivar_read.iyi" "$WORK_NATIVE/lower_virtual_ivar_read.oracle.ll" > "$WORK/virtual-ivar.out" 2> "$WORK/virtual-ivar.err"
  local result=$?
  if [ "$result" -ne 0 ]; then
    if [ -n "$expected_mutant_refusal" ] && core_expected_refusal "$result" "$WORK/virtual-ivar.err" lower_virtual_ivar_read "$expected_site" "$expected_mutant_refusal"; then return 1; fi
    cat "$WORK/virtual-ivar.err"
    return 2
  fi
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/virtual-ivar.out"
}
if virtual_ivar_check; then
  prove_mutation "virtual receiver fields have no base type" "$REPO/src/compiler/lower/lower.iyi" \
    '    if owner.is_a?(VirtualType)
      owner = owner.as(VirtualType).base_type
    end
    if owner.is_a?(UnionType)' \
    '    if owner.is_a?(VirtualType)
      pending_visit_node("virtual receiver fields require a base type")
    end
    if owner.is_a?(UnionType)' -- virtual_ivar_check '^lower: visit\(virtual receiver fields require a base type\) \(hosted codegen\.cr\) is not ported yet$' || status=1
  prove_mutation "explicit instance-variable reads are not lowered" "$REPO/src/compiler/lower/lower.iyi" \
    '  if node.is_a?(ReadInstanceVar)' '  if false' -- virtual_ivar_check '^lower: visit\(ReadInstanceVar\) \(hosted codegen\.cr\) is not ported yet$' || status=1
  prove_mutation "virtual receiver fields cannot be typed" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    owner = owner.as(VirtualType).base_type if owner.is_a?(VirtualType)' \
    '    owner = TypeIndirection.remove_indirection(owner)' -- virtual_ivar_check "^undefined instance variable '@value' for Holder\\+$" src/compiler/semantic/main_visitor.iyi || status=1
else
  echo "FAIL: virtual receiver field does not match the hosted module"
  status=1
fi
case_paths_check() {
  "$IYI" build -o "$WORK_NATIVE/port-case-paths$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/case-paths.build.log" 2>&1 || { cat "$WORK/case-paths.build.log"; return 2; }
  for name in lower_case_enum_value lower_case_actual_types; do
    "$WORK/port-case-paths$EXE" lower "$REPO_NATIVE/bench/fixtures/$name.iyi" "$WORK_NATIVE/$name.oracle.ll" > "$WORK/case-paths.out" 2> "$WORK/case-paths.err" || { cat "$WORK/case-paths.err"; return 2; }
    awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/case-paths.out" || return 1
  done
}
if case_paths_check; then
  prove_mutation "a constant case condition is not rewritten to equality" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '          @expansions[node] = comparison' '          @expansions[node] = node.const' -- case_paths_check || status=1
  prove_mutation "a rewritten case condition is folded as a type test" "$REPO/src/compiler/lower/lower.iyi" \
    '  if test_node.is_a?(IsA) && low.analysed.expansions[test_node]?.nil?' \
    '  if test_node.is_a?(IsA)' -- case_paths_check || status=1
  prove_mutation "a rewritten case condition is not emitted" "$REPO/src/compiler/lower/lower.iyi" \
    '  if isa_expanded = low.analysed.expansions[node]?' '  if isa_expanded = (false ? low.analysed.expansions[node]? : nil)' -- case_paths_check || status=1
else
  echo "FAIL: constant and type case paths do not match hosted modules"
  status=1
fi
generic_ivar_check() {
  "$IYI" build -o "$WORK_NATIVE/port-g$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/g.build.log" 2>&1 || { cat "$WORK/g.build.log"; return 2; }
  local result=0
  "$WORK/port-g$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_generic_ivar.iyi" "$WORK_NATIVE/lower_generic_ivar.oracle.ll" > "$WORK/g.out" 2> "$WORK/g.err" || result=$?
  if [ "$result" -ne 0 ]; then
    if [ -f "$WORK/generic-ivar.baseline" ] && expected_refusal "$result" "$WORK/g.err" src/compiler/lower/pending.iyi '^lower: instance variable @value of Box\(Int32\): not a class or struct \(hosted instance_var_ptr, union or virtual owner\) \(slice S2a\)$'; then
      echo "decisive: $(refusal_note "$result" "$WORK/g.err")"
      return 1
    fi
    echo 'INVALID: generic ivar failed outside its expected refusal'
    cat "$WORK/g.out" "$WORK/g.err"
    return 2
  fi
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); exit !(a[2] == b[2] && a[2] > 0) }' "$WORK/g.out"
}
if generic_ivar_check; then
  : > "$WORK/generic-ivar.baseline"
  prove_mutation "a generic class instance has no instance variables" "$REPO/src/compiler/lower/instance_var.iyi" \
    "  if owner.is_a?(GenericClassInstanceType)" \
    "  if false" -- generic_ivar_check || status=1
else
  echo 'FAIL: generic instance-variable baseline differs'
  status=1
fi
pointerof_ivar_check() {
  "$IYI" build -o "$WORK_NATIVE/port-pivar$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/pivar.build.log" 2>&1 || { cat "$WORK/pivar.build.log"; return 2; }
  "$WORK/port-pivar$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_pointerof_ivar.iyi" "$WORK_NATIVE/lower_pointerof_ivar.oracle.ll" > "$WORK/pivar.out" 2> "$WORK/pivar.err" || { cat "$WORK/pivar.err"; return 2; }
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); exit !(a[2] == b[2] && a[2] > 0) }' "$WORK/pivar.out"
}
prove_mutation "pointerof of an instance variable returns self" "$REPO/src/compiler/lower/instance_var.iyi" \
  "  low.last = instance_var_pointer(low, owner.as(Type), node.name, self_var.as(LowerVar).pointer)" \
  "  low.last = self_var.as(LowerVar).pointer" -- pointerof_ivar_check || status=1
struct_class_var_check() {
  "$IYI" build -o "$WORK_NATIVE/port-struct-cvar$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/struct-cvar.build.log" 2>&1 || { cat "$WORK/struct-cvar.build.log"; return 2; }
  "$WORK/port-struct-cvar$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_struct_class_var.iyi" "$WORK_NATIVE/lower_struct_class_var.oracle.ll" > "$WORK/struct-cvar.out" 2> "$WORK/struct-cvar.err" || { cat "$WORK/struct-cvar.err"; return 2; }
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/struct-cvar.out"
}
if struct_class_var_check; then
  prove_mutation "an address-valued struct receiver is spilled again" "$REPO/src/compiler/lower/instance_var.iyi" \
    '  return value if passed_by_value?(st) && value.type.pointer?' \
    '  return value if false' -- struct_class_var_check || status=1
  prove_mutation "a global first-field address is not folded" "$REPO/src/compiler/lower/instance_var.iyi" \
    '  return pointer if index == 0 && pointer.is_a?(Global)' \
    '  return pointer if false' -- struct_class_var_check || status=1
else
  echo "FAIL: struct class-variable receiver does not match the hosted module"
  awk 'NR<=8' "$WORK/struct-cvar.err" "$WORK/struct-cvar.out" "$WORK/struct-cvar.build.log"
  status=1
fi
bare_return_check() {
  "$IYI" build -o "$WORK_NATIVE/port-return$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/return.build.log" 2>&1 || { cat "$WORK/return.build.log"; return 2; }
  "$WORK/port-return$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_return_bare.iyi" "$WORK_NATIVE/lower_return_bare.oracle.ll" > "$WORK/return.out" 2> "$WORK/return.err" || { cat "$WORK/return.err"; return 2; }
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); exit !(a[2] == b[2] && a[2] > 0) }' "$WORK/return.out"
}
if bare_return_check; then
  prove_mutation "a bare return skips the Nil upcast" "$REPO/src/compiler/lower/lower.iyi" \
    "    returned = upcast(low, llvm_nil(low), nil_type, ret_type.as(Type))" \
    "    returned = llvm_nil(low)" -- bare_return_check || status=1
else
  echo "FAIL: unmutated bare return does not match the hosted module"
  status=1
fi
visibility_check() {
  "$IYI" build -o "$WORK_NATIVE/port-vis$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/vis.build.log" 2>&1 || { cat "$WORK/vis.build.log"; return 2; }
  "$WORK/port-vis$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_visibility.iyi" "$WORK_NATIVE/lower_visibility.oracle.ll" > "$WORK/vis.out" 2> "$WORK/vis.err"
  local result=$?
  if [ "$result" -ne 0 ]; then
    if expected_refusal "$result" "$WORK/vis.err" src/compiler/lower/pending.iyi 'visibility wrapper'; then return 1; fi
    cat "$WORK/vis.err"
    return 2
  fi
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/vis.out"
}
if visibility_check; then
  prove_mutation "visibility wrappers do not visit their expression" "$REPO/src/compiler/lower/lower.iyi" \
    '    codegen_node(low, node.as(VisibilityModifier).exp)' \
    '    pending_visit_node("visibility wrapper")' -- visibility_check || status=1
else
  echo "FAIL: visibility wrapper fixture does not match the hosted module"
  awk 'NR<=8' "$WORK/vis.err" "$WORK/vis.out" "$WORK/vis.build.log"
  status=1
fi
visibility_macro_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/port-vis-macro$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/vis-macro.build.log" 2>&1; then
    cat "$WORK/vis-macro.build.log" | tee "$WORK/vis-macro.invalid"
    return 2
  fi
  local fixture
  for fixture in lower_visibility_macro lower_macro_expansions; do
    "$WORK/port-vis-macro$EXE" lower "$REPO_NATIVE/bench/fixtures/$fixture.iyi" "$WORK_NATIVE/$fixture.oracle.ll" > "$WORK/vis-macro.out" 2> "$WORK/vis-macro.err" || { cat "$WORK/vis-macro.err"; return 2; }
    awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/vis-macro.out" || return 1
  done
}
if visibility_macro_check; then
  prove_mutation "an expanded macro is not lowered" "$REPO/src/compiler/lower/lower.iyi" \
    '  if node.is_a?(MacroIf) || node.is_a?(MacroFor) || node.is_a?(MacroExpression) || node.is_a?(MacroVerbatim)
    if expanded = low.analysed.expansions[node]?
      codegen_node(low, expanded)' \
    '  if node.is_a?(MacroIf) || node.is_a?(MacroFor) || node.is_a?(MacroExpression) || node.is_a?(MacroVerbatim)
    if expanded = low.analysed.expansions[node]?
      nil' -- visibility_macro_check || status=1
else
  echo "FAIL: wrapped macro fixture does not match the hosted module"
  awk 'NR<=8' "$WORK/vis-macro.err" "$WORK/vis-macro.out" "$WORK/vis-macro.build.log"
  status=1
fi
if [ -e "$WORK/vis-macro.invalid" ]; then
  echo "FAIL: the expanded-macro mutant did not compile"
  status=1
fi
atomic_return_check() {
  "$IYI" build -o "$WORK_NATIVE/port-atomic-return$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/atomic-return.build.log" 2>&1 || { cat "$WORK/atomic-return.build.log"; return 2; }
  "$WORK/port-atomic-return$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_atomic_return.iyi" "$WORK_NATIVE/lower_atomic_return.oracle.ll" > "$WORK/atomic-return.out" 2> "$WORK/atomic-return.err" || { cat "$WORK/atomic-return.err"; return 2; }
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/atomic-return.out"
}
if atomic_return_check; then
  prove_mutation "a by-value return skips loading the aggregate" "$REPO/src/compiler/lower/fun.iyi" \
    '  converted = to_rhs(low, converted, return_type.as(Type)) if converted.type.pointer?' \
    '  converted = to_rhs(low, converted, return_type.as(Type)) if false' -- atomic_return_check || status=1
else
  echo "FAIL: atomic aggregate return does not match the hosted module"
  awk 'NR<=8' "$WORK/atomic-return.err" "$WORK/atomic-return.out" "$WORK/atomic-return.build.log"
  status=1
fi
array_expansion_check() {
  "$IYI" build -o "$WORK_NATIVE/port-array$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/array.build.log" 2>&1 || { cat "$WORK/array.build.log"; return 2; }
  "$WORK/port-array$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_expanded_array.iyi" "$WORK_NATIVE/lower_expanded_array.oracle.ll" > "$WORK/array.out" 2> "$WORK/array.err"
  local result=$?
  if [ "$result" -ne 0 ]; then
    if expected_refusal "$result" "$WORK/array.err" src/compiler/lower/pending.iyi 'lower: visit\(ArrayLiteral\)'; then return 1; fi
    cat "$WORK/array.err"
    return 2
  fi
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/array.out"
}
if array_expansion_check; then
  prove_mutation "an array literal ignores its typed expansion" "$REPO/src/compiler/lower/lower.iyi" \
    '  if node.is_a?(ArrayLiteral)' \
    '  if false' -- array_expansion_check || status=1
else
  echo "FAIL: array expansion fixture does not match the hosted module"
  awk 'NR<=8' "$WORK/array.err" "$WORK/array.out" "$WORK/array.build.log"
  status=1
fi
interpolation_check() {
  "$IYI" build -o "$WORK_NATIVE/port-interpolation$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/interpolation.build.log" 2>&1 || { cat "$WORK/interpolation.build.log"; return 2; }
  "$WORK/port-interpolation$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_interpolation.iyi" "$WORK_NATIVE/lower_interpolation.oracle.ll" > "$WORK/interpolation.out" 2> "$WORK/interpolation.err"
  local result=$?
  if [ "$result" -ne 0 ]; then
    if expected_refusal "$result" "$WORK/interpolation.err" src/compiler/lower/pending.iyi 'lower: visit\(StringInterpolation\)'; then return 1; fi
    cat "$WORK/interpolation.err"
    return 2
  fi
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/interpolation.out"
}
if interpolation_check; then
  prove_mutation "an interpolation ignores its typed expansion" "$REPO/src/compiler/lower/lower.iyi" \
    '  if node.is_a?(StringInterpolation)' \
    '  if false' -- interpolation_check || status=1
else
  echo "FAIL: interpolation fixture does not match the hosted module"
  awk 'NR<=8' "$WORK/interpolation.err" "$WORK/interpolation.out" "$WORK/interpolation.build.log"
  status=1
fi
interpolation_constant_check() {
  "$IYI" build -o "$WORK_NATIVE/port-interpolation-constant$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/interpolation-constant.build.log" 2>&1 || { cat "$WORK/interpolation-constant.build.log"; return 2; }
  "$WORK/port-interpolation-constant$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_interpolation_constant.iyi" "$WORK_NATIVE/lower_interpolation_constant.oracle.ll" > "$WORK/interpolation-constant.out" 2> "$WORK/interpolation-constant.err" || { cat "$WORK/interpolation-constant.err"; return 2; }
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/interpolation-constant.out"
}
if interpolation_constant_check; then
  prove_mutation "a constant interpolation is not folded" "$REPO/src/compiler/lower/lower.iyi" \
    '    if constant = interpolation_constant(low, node.as(StringInterpolation))' \
    '    if constant = (false ? interpolation_constant(low, node.as(StringInterpolation)) : nil)' -- interpolation_constant_check || status=1
else
  echo "FAIL: constant interpolation fixture does not match the hosted module"
  awk 'NR<=8' "$WORK/interpolation-constant.err" "$WORK/interpolation-constant.out" "$WORK/interpolation-constant.build.log"
  status=1
fi
named_tuple_check() {
  "$IYI" build -o "$WORK_NATIVE/port-named-tuple$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/named-tuple.build.log" 2>&1 || { cat "$WORK/named-tuple.build.log"; return 2; }
  "$WORK/port-named-tuple$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_named_tuple.iyi" "$WORK_NATIVE/lower_named_tuple.oracle.ll" > "$WORK/named-tuple.out" 2> "$WORK/named-tuple.err" || { cat "$WORK/named-tuple.err"; return 2; }
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/named-tuple.out"
}
if named_tuple_check; then
  prove_mutation "named tuple literal reverses entry evaluation" "$REPO/src/compiler/lower/lower.iyi" \
    '  node.entries.each do |entry|' \
    '  node.entries.reverse_each do |entry|' -- named_tuple_check || status=1
else
  echo "FAIL: named tuple fixture does not match the hosted module"
  awk 'NR<=8' "$WORK/named-tuple.err" "$WORK/named-tuple.out" "$WORK/named-tuple.build.log"
  status=1
fi
while_true_check() {
  "$IYI" build -o "$WORK_NATIVE/port-while-true$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/while-true.build.log" 2>&1 || { cat "$WORK/while-true.build.log"; return 2; }
  "$WORK/port-while-true$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_while_true.iyi" "$WORK_NATIVE/lower_while_true.oracle.ll" > "$WORK/while-true.out" 2> "$WORK/while-true.err" || { cat "$WORK/while-true.err"; return 2; }
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/while-true.out"
}
if while_true_check; then
  prove_mutation "an endless loop emits a conditional" "$REPO/src/compiler/lower/lower.iyi" \
    '  if cond.is_a?(BoolLiteral) && cond.as(BoolLiteral).value' \
    '  if false && cond.is_a?(BoolLiteral) && cond.as(BoolLiteral).value' -- while_true_check || status=1
else
  echo "FAIL: endless loop fixture differs from hosted"
  awk 'NR<=8' "$WORK/while-true.err" "$WORK/while-true.out" "$WORK/while-true.build.log"
  status=1
fi
case_expansion_check() {
  "$IYI" build -o "$WORK_NATIVE/port-case$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/case.build.log" 2>&1 || { cat "$WORK/case.build.log"; return 2; }
  local result=0
  "$WORK/port-case$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_case.iyi" "$WORK_NATIVE/lower_case.oracle.ll" > "$WORK/case.out" 2> "$WORK/case.err" || result=$?
  if [ "$result" -ne 0 ]; then
    if [ -f "$WORK/case.baseline" ] && expected_refusal "$result" "$WORK/case.err" src/compiler/lower/pending.iyi '^lower: visit\(Case\) \(hosted codegen\.cr\) is not ported yet$'; then
      echo "decisive: $(refusal_note "$result" "$WORK/case.err")"
      return 1
    fi
    echo 'INVALID: case fixture failed outside its expected refusal'
    cat "$WORK/case.out" "$WORK/case.err"
    return 2
  fi
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/case.out"
}
if case_expansion_check; then
  : > "$WORK/case.baseline"
  prove_mutation "case expansion is not visited" "$REPO/src/compiler/lower/lower.iyi" \
    '  if node.is_a?(Case)' '  if false && node.is_a?(Case)' -- case_expansion_check || status=1
else
  echo "FAIL: case fixture does not match the hosted module"
  awk 'NR<=8' "$WORK/case.err" "$WORK/case.out" "$WORK/case.build.log"
  status=1
fi
union_read_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/port-union-read$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/union-read.build.log" 2>&1; then
    cat "$WORK/union-read.build.log" | tee "$WORK/union-read.invalid"
    return 2
  fi
  "$WORK/port-union-read$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_union_read.iyi" "$WORK_NATIVE/lower_union_read.oracle.ll" > "$WORK/union-read.out" 2> "$WORK/union-read.err" || { cat "$WORK/union-read.err"; return 2; }
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/union-read.out"
}
if union_read_check; then
  prove_mutation "a narrowed union read keeps its storage type" "$REPO/src/compiler/lower/lower.iyi" \
    '  low.last = downcast(low, v.pointer, read_type.as(Type), v.type, v.already_loaded)' \
    '  low.last = downcast(low, v.pointer, v.type, v.type, v.already_loaded)' -- union_read_check || status=1
else
  echo "FAIL: union read fixture does not match the hosted module"
  awk 'NR<=8' "$WORK/union-read.err" "$WORK/union-read.out" "$WORK/union-read.build.log"
  status=1
fi
# This is a native behavioral check: a broken driver or invalid mutant must not
# be counted as a caught mutation.
aggregate_store_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/port-aggregate-store$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/aggregate-store.build.log" 2>&1; then
    cat "$WORK/aggregate-store.build.log"
    touch "$WORK/aggregate-store.invalid"
    return 2
  fi
  "$WORK/port-aggregate-store$EXE" emit "$REPO_NATIVE/bench/fixtures/lowcast_struct_union.iyi" "$WORK_NATIVE/aggregate-store.ll" > "$WORK/aggregate-store.ir" 2> "$WORK/aggregate-store.err" || { cat "$WORK/aggregate-store.err"; touch "$WORK/aggregate-store.invalid"; return 2; }
  "$WORK/compile_native$EXE" "$WORK_NATIVE/aggregate-store.ir" -o "$WORK_NATIVE/aggregate-store.native" > "$WORK/aggregate-store.native.log" 2>&1 || { cat "$WORK/aggregate-store.native.log"; touch "$WORK/aggregate-store.invalid"; return 2; }
  if [ "$HOST_ID" != darwin-arm64 ]; then
    if [ ! -f "$WORK/aggregate-store.baseline.ir" ]; then cp "$WORK/aggregate-store.ir" "$WORK/aggregate-store.baseline.ir"; return 0; fi
    cmp -s "$WORK/aggregate-store.baseline.ir" "$WORK/aggregate-store.ir"
    return $?
  fi
  codesign -v --strict "$WORK/aggregate-store.native" > /dev/null 2>&1 || { echo "  lowcast_struct_union: FAIL, native signature invalid"; touch "$WORK/aggregate-store.invalid"; return 2; }
  timeout 30 "$WORK/aggregate-store.native" > "$WORK/aggregate-store.native.out" 2>&1; local ns=$?
  timeout 30 "$WORK/aggregate-store.hosted$EXE" > "$WORK/aggregate-store.hosted.out" 2>&1; local hs=$?
  if [ "$hs" -ne 7 ] || { [ "$ns" -ne 7 ] && [ "$ns" -ne 200 ]; }; then
    touch "$WORK/aggregate-store.invalid"
    return 2
  fi
  [ "$ns" = "$hs" ] && cmp -s "$WORK/aggregate-store.native.out" "$WORK/aggregate-store.hosted.out"
}
aggregate_target=()
aggregate_output="$WORK_NATIVE/aggregate-store.hosted$EXE"
if [ "$HOST_ID" != darwin-arm64 ]; then
  aggregate_target=(--cross-compile --target aarch64-apple-darwin)
  aggregate_output="$WORK_NATIVE/aggregate-store.o"
  host_limited 'aggregate store: AArch64 Mach-O signature and runtime result require macOS arm64'
fi
if "$IYI" build ${aggregate_target[@]+"${aggregate_target[@]}"} --prelude empty --emit llvm-ir --no-debug -o "$aggregate_output" "$REPO_NATIVE/bench/fixtures/lowcast_struct_union.iyi" > "$WORK/aggregate-store.hosted.log" 2>&1 &&
   [ -s "$WORK/aggregate-store.ll" ] && aggregate_store_check; then
  prove_mutation "aggregate store preserves the loaded value" "$REPO/src/compiler/lower/lower.iyi" \
    '      stored = load_aligned(low, low.typer.llvm_type(vt), v)' \
    '      stored = low.builder.const_zero(low.typer.llvm_type(vt))' -- aggregate_store_check || status=1
  if [ -e "$WORK/aggregate-store.invalid" ]; then
    echo "FAIL: aggregate store mutant did not compile or exit meaningfully"
    status=1
  fi
else
  echo "FAIL: aggregate store baseline differs from hosted"
  awk 'NR<=12' "$WORK/aggregate-store.hosted.log" "$WORK/aggregate-store.err"
  status=1
fi
tuple_literal_check() {
  "$IYI" build -o "$WORK_NATIVE/port-tuple$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/tuple.build.log" 2>&1 || { cat "$WORK/tuple.build.log"; return 2; }
  local result=0
  "$WORK/port-tuple$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_tuple_literal.iyi" "$WORK_NATIVE/lower_tuple_literal.oracle.ll" > "$WORK/tuple.out" 2> "$WORK/tuple.err" || result=$?
  if [ "$result" -ne 0 ]; then
    if core_expected_refusal "$result" "$WORK/tuple.err" lower_tuple_literal src/compiler/lower/pending.iyi '^lower: visit\(assign Int32 to Int64 \(hosted assign_distinct, not ported\)\) \(hosted codegen\.cr\) is not ported yet$'; then return 1; fi
    echo 'INVALID: tuple fixture failed outside the expected refusal'
    cat "$WORK/tuple.out" "$WORK/tuple.err"
    return 2
  fi
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/tuple.out"
}
if tuple_literal_check; then
  prove_mutation "tuple literal reverses entry evaluation" "$REPO/src/compiler/lower/lower.iyi" \
    '  node.elements.each_with_index do |element, index|' \
    '  node.elements.reversed.each_with_index do |element, index|' -- tuple_literal_check || status=1
else
  echo "FAIL: tuple literal fixture does not match the hosted module"
  awk 'NR<=8' "$WORK/tuple.err" "$WORK/tuple.out" "$WORK/tuple.build.log"
  status=1
fi
tuple_storage_check() {
  "$IYI" build -o "$WORK_NATIVE/port-tuple-storage$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/tuple-storage.build.log" 2>&1 || { cat "$WORK/tuple-storage.build.log"; return 2; }
  "$WORK/port-tuple-storage$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_tuple_storage.iyi" "$WORK_NATIVE/lower_tuple_storage.oracle.ll" > "$WORK/tuple-storage.out" 2> "$WORK/tuple-storage.err" || { cat "$WORK/tuple-storage.err"; return 2; }
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/tuple-storage.out"
}
prove_mutation "a tuple literal loses its storage pointer" "$REPO/src/compiler/lower/lower.iyi" \
  '  low.needs_value = wants
  low.last = tuple
end

pub def codegen_node' '  low.needs_value = wants
  low.last = load_aligned(low, ir_type, tuple)
end

pub def codegen_node' -- tuple_storage_check || status=1
tuple_entry_check() {
  "$IYI" build -o "$WORK_NATIVE/port-tuple-entry$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/tuple-entry.build.log" 2>&1 || { cat "$WORK/tuple-entry.build.log"; return 2; }
  "$WORK/port-tuple-entry$EXE" emit "$REPO_NATIVE/bench/fixtures/lower_tuple.iyi" "$WORK_NATIVE/lower_tuple.oracle.ll" > "$WORK/tuple-entry.ir" 2> "$WORK/tuple-entry.err" || { cat "$WORK/tuple-entry.err"; return 2; }
  local verify_status=0
  "$WORK/compile_native$EXE" "$WORK_NATIVE/tuple-entry.ir" -o "$WORK_NATIVE/tuple-entry.native" > "$WORK/tuple-entry.native.out.log" 2>"$WORK/tuple-entry.native.log" || verify_status=$?
  if [ "$verify_status" -ne 0 ]; then
    if [ "$verify_status" -eq 1 ] && [ -f "$WORK/tuple-entry.baseline" ] &&
       grep -Fq '@__crystal_main' "$WORK/tuple-entry.ir" &&
       grep -Fxq "iyi-compile-native: $WORK_NATIVE/tuple-entry.ir: in function __crystal_main: @__crystal_main uses the C convention but returns %\"Tuple(Int32, Int32)\"" "$WORK/tuple-entry.native.log" &&
       grep -Fxq "iyi-compile-native: $WORK_NATIVE/tuple-entry.ir: in function main: a C-convention call returns %\"Tuple(Int32, Int32)\"" "$WORK/tuple-entry.native.log" &&
       grep -Fxq "iyi-compile-native: $WORK_NATIVE/tuple-entry.ir: the IR is not well formed" "$WORK/tuple-entry.native.log" &&
       ! grep -Eiq 'panic|BUG:' "$WORK/tuple-entry.native.out.log" "$WORK/tuple-entry.native.log"; then
      echo 'decisive: lower_tuple __crystal_main aggregate return rejected under C convention'
      return 1
    fi
    echo 'INVALID: tuple entry did not reach the expected native-IR verifier rejection'
    cat "$WORK/tuple-entry.native.out.log" "$WORK/tuple-entry.native.log"
    return 2
  fi
  if [ "$HOST_ID" != darwin-arm64 ]; then
    host_limited 'tuple entry: AArch64 Mach-O runtime calling convention requires macOS arm64; inspecting IR convention'
    # The fixture is built against --prelude empty, whose program entry is __crystal_main.
    grep -Eq '^define .*@__crystal_main\(' "$WORK/tuple-entry.ir" || { echo 'INVALID: no program entry in tuple IR'; return 2; }
    grep -Eq '^define .*iyicc .*@__crystal_main\(' "$WORK/tuple-entry.ir"
    return $?
  fi
  codesign -v --strict "$WORK/tuple-entry.native" > /dev/null 2>&1 || { echo "  lower_tuple: FAIL, native signature invalid"; return 2; }
  run_fixture_status "$WORK/tuple-entry.native" "$WORK/tuple-entry.native.out" "$WORK/tuple-entry.native.status" || return 2
  run_fixture_status "$WORK/lower_tuple$EXE" "$WORK/tuple-entry.hosted.out" "$WORK/tuple-entry.hosted.status" || return 2
  local ns hs
  ns="$(< "$WORK/tuple-entry.native.status")"
  hs="$(< "$WORK/tuple-entry.hosted.status")"
  [ "$ns" = "$hs" ] && cmp -s "$WORK/tuple-entry.native.out" "$WORK/tuple-entry.hosted.out"
}
if tuple_entry_check; then
  : > "$WORK/tuple-entry.baseline"
  prove_mutation "a bare aggregate entry uses the C convention" "$REPO/src/compiler/lower/lower.iyi" \
    '  fn.call_convention = CallConv::Iyi' \
    '  fn.call_convention = CallConv::C' -- tuple_entry_check || status=1
else
  echo "FAIL: tuple entry does not run to the hosted result"
  awk 'NR<=8' "$WORK/tuple-entry.err" "$WORK/tuple-entry.build.log" "$WORK/tuple-entry.native.log"
  status=1
fi
entry_oracle_check() {
  local lib="$REPO/bench/lib/lower_oracle.sh"
  local text rewritten
  text="$(bash -c '. "$1"; awk "$CALL_TYPES" "$2"' _ "$lib" "$WORK/lower_tuple.ll")" || return 1
  printf '%s\n' "$text" > "$WORK/entry-rewritten.ll"
  "$WORK/port$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_tuple.iyi" "$WORK_NATIVE/entry-rewritten.ll" > "$WORK/entry-rewritten.out" 2>&1 || { cat "$WORK/entry-rewritten.out"; return 2; }
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/entry-rewritten.out" || return 1
  rewritten="$(bash -c '. "$1"; awk "$CALL_TYPES" <<'"'"'EOF'"'"'
define internal void @__iyi_main(i32 %argc, ptr %argv) {
  call void @__iyi_main(i32 %argc, ptr %argv)
  invoke void @__crystal_main(i32 %argc, ptr %argv) #1 to label %ok unwind label %rescue
EOF' _ "$lib")" || return 1
  [[ "$rewritten" == *'define internal iyicc void @__iyi_main('* ]] &&
    [[ "$rewritten" == *'call iyicc void (i32, ptr) @__iyi_main('* ]] &&
    [[ "$rewritten" == *'invoke iyicc void (i32, ptr) @__crystal_main(i32 %argc, ptr %argv) to label %ok unwind label %rescue'* ]]
}
if entry_oracle_check; then
  prove_mutation "the oracle leaves the entry definition in the C convention" "$REPO/bench/lib/lower_oracle.sh" \
    ' || line ~ /^define .* @(__crystal_main|__iyi_main)\(/' '' -- entry_oracle_check || status=1
else
  echo "FAIL: entry oracle normalization differs on lower_tuple or its call forms"
  status=1
fi




# naming lane (mangled_name)
# The program-level lower of lower_name_owner waits: call.iyi refuses a call inherited
# from a superclass. The name itself is the hosted symbol, probed on the def alone.
name_owner_result() {
  local out="$1" err="$2" result="$3"
  if [ "$result" -eq 0 ] && grep -Fxq 'NAME-OWNER MATCH' "$out"; then
    : > "$out.baseline"
    return 0
  fi
  if [ "$result" -eq 1 ] && [ -f "$out.baseline" ] && [ ! -s "$err" ] &&
     grep -Eq '^NAME-OWNER MISMATCH port=.+ hosted=.+$' "$out"; then
    grep '^NAME-OWNER MISMATCH ' "$out" | while IFS= read -r line; do echo "decisive: $line"; done
    return 1
  fi
  echo 'INVALID: name-owner probe did not report its expected comparison'
  cat "$out" "$err"
  return 2
}
name_owner_check() {
  "$IYI" build -o "$WORK_NATIVE/name-port$EXE" "$REPO_NATIVE/bench/selfhost_lower_name_owner.iyi" > "$WORK/name.build.log" 2>&1 || { cat "$WORK/name.build.log"; return 2; }
  local result=0
  "$WORK/name-port$EXE" "$REPO_NATIVE/bench/fixtures/lower_name_owner.iyi" "$WORK_NATIVE/lower_name_owner.oracle.ll" > "$WORK/name.out" 2> "$WORK/name.err" || result=$?
  name_owner_result "$WORK/name.out" "$WORK/name.err" "$result"
}
echo
echo "== naming lane (mangled_name)"
if name_owner_check; then
  echo "  lower_name_owner: *Child^Base#flag<Int32>:Int32"
else
  echo "  lower_name_owner: the defining-owner segment differs from the hosted symbol"
  awk 'NR<=8' "$WORK/name.err" "$WORK/name.out" "$WORK/name.build.log"
  status=1
fi
prove_mutation "an inherited method drops its defining owner" "$REPO/src/compiler/lower/fun.iyi" \
  'shown + "^" + defined_spell' \
  'shown' -- name_owner_check || status=1

name_metaclass_check() {
  "$IYI" build -o "$WORK_NATIVE/name-meta-port$EXE" "$REPO_NATIVE/bench/selfhost_lower_name_owner.iyi" > "$WORK/name-meta.build.log" 2>&1 || { cat "$WORK/name-meta.build.log"; return 2; }
  local result=0
  "$WORK/name-meta-port$EXE" "$REPO_NATIVE/bench/fixtures/lower_name_metaclass.iyi" "$WORK_NATIVE/lower_name_metaclass.oracle.ll" metaclass > "$WORK/name-meta.out" 2> "$WORK/name-meta.err" || result=$?
  name_owner_result "$WORK/name-meta.out" "$WORK/name-meta.err" "$result"
}
if name_metaclass_check; then
  echo "  lower_name_metaclass: *NameOwner::class_flag<Int32>:Int32"
else
  echo "  lower_name_metaclass: metaclass name differs from the hosted symbol"
  awk 'NR<=8' "$WORK/name-meta.err" "$WORK/name-meta.out" "$WORK/name-meta.build.log"
  status=1
fi
prove_mutation "a metaclass is named as an instance" "$REPO/src/compiler/lower/fun.iyi" \
  '      if st.is_a?(MetaclassType)' \
  '      if false' -- name_metaclass_check || status=1

name_return_check() {
  "$IYI" build -o "$WORK_NATIVE/name-return-port$EXE" "$REPO_NATIVE/bench/selfhost_lower_name_owner.iyi" > "$WORK/name-return.build.log" 2>&1 || { cat "$WORK/name-return.build.log"; return 2; }
  local result=0
  "$WORK/name-return-port$EXE" "$REPO_NATIVE/bench/fixtures/lower_name_return.iyi" "$WORK_NATIVE/lower_name_return.oracle.ll" return > "$WORK/name-return.out" 2> "$WORK/name-return.err" || result=$?
  name_owner_result "$WORK/name-return.out" "$WORK/name-return.err" "$result"
}
if name_return_check; then
  echo "  lower_name_return: *NameReturn::write<UInt64>:Nil"
else
  echo "  lower_name_return: declared return differs from the hosted symbol"
  awk 'NR<=8' "$WORK/name-return.err" "$WORK/name-return.out" "$WORK/name-return.build.log"
  status=1
fi
prove_mutation "the probe names the body type instead of the def type" "$REPO/src/compiler/lower/lower.iyi" \
  '  result_t = analysed.type_of?(target) || body_t' \
  '  result_t = body_t' -- name_return_check || status=1

name_generic_check() {
  "$IYI" build -o "$WORK_NATIVE/name-generic-port$EXE" "$REPO_NATIVE/bench/selfhost_lower_name_owner.iyi" > "$WORK/name-generic.build.log" 2>&1 || { cat "$WORK/name-generic.build.log"; return 2; }
  local result=0
  "$WORK/name-generic-port$EXE" "$REPO_NATIVE/bench/fixtures/lower_name_generic.iyi" "$WORK_NATIVE/lower_name_generic.oracle.ll" generic > "$WORK/name-generic.out" 2> "$WORK/name-generic.err" || result=$?
  name_owner_result "$WORK/name-generic.out" "$WORK/name-generic.err" "$result"
}
if name_generic_check; then
  echo "  lower_name_generic: *Box(Int32)^Box(T)#get<Int32>:Int32"
else
  echo "  lower_name_generic: generic defining owner differs from the hosted symbol"
  awk 'NR<=8' "$WORK/name-generic.err" "$WORK/name-generic.out" "$WORK/name-generic.build.log"
  status=1
fi
prove_mutation "a generic instance drops its defining generic owner" "$REPO/src/compiler/lower/fun.iyi" \
  '  if receiver.is_a?(GenericInstanceType)' \
  '  if false' -- name_generic_check || status=1

name_pointer_check() {
  "$IYI" build -o "$WORK_NATIVE/name-pointer-port$EXE" "$REPO_NATIVE/bench/selfhost_lower_name_owner.iyi" > "$WORK/name-pointer.build.log" 2>&1 || { cat "$WORK/name-pointer.build.log"; return 2; }
  local result=0
  "$WORK/name-pointer-port$EXE" "$REPO_NATIVE/bench/fixtures/lower_name_pointer_union.iyi" "$WORK_NATIVE/lower_name_pointer_union.oracle.ll" pointer > "$WORK/name-pointer.out" 2> "$WORK/name-pointer.err" || result=$?
  name_owner_result "$WORK/name-pointer.out" "$WORK/name-pointer.err" "$result"
}
if name_pointer_check; then
  echo "  lower_name_pointer_union: *pass_pointer<Pointer(Int32 | Nil)>:Pointer(Int32 | Nil)"
else
  echo "  lower_name_pointer_union: pointer union name differs from the hosted symbol"
  awk 'NR<=8' "$WORK/name-pointer.err" "$WORK/name-pointer.out" "$WORK/name-pointer.build.log"
  status=1
fi
prove_mutation "a pointer union gains extra parentheses" "$REPO/src/compiler/lower/fun.iyi" \
  'skip_union_parens: true, codegen: true' \
  'skip_union_parens: false, codegen: true' -- name_pointer_check || status=1

name_block_check() {
  local target=() output="$WORK_NATIVE/name-block-oracle$EXE"
  if [ "$HOST_ID" != darwin-arm64 ]; then target=(--cross-compile --target aarch64-apple-darwin); output="$WORK_NATIVE/name-block-oracle.o"; fi
  "$IYI" build ${target[@]+"${target[@]}"} --prelude empty --emit llvm-ir --no-debug -o "$output" "$REPO_NATIVE/bench/fixtures/nameblock_capture.iyi" > "$WORK/name-block.oracle.log" 2>&1 || { cat "$WORK/name-block.oracle.log"; return 2; }
  "$IYI" build -o "$WORK_NATIVE/name-block-port$EXE" "$REPO_NATIVE/bench/selfhost_lower_name_owner.iyi" > "$WORK/name-block.build.log" 2>&1 || { cat "$WORK/name-block.build.log"; return 2; }
  local result=0
  "$WORK/name-block-port$EXE" "$REPO_NATIVE/bench/fixtures/nameblock_capture.iyi" "$WORK_NATIVE/name-block-oracle.ll" block > "$WORK/name-block.out" 2> "$WORK/name-block.err" || result=$?
  name_owner_result "$WORK/name-block.out" "$WORK/name-block.err" "$result"
}
if name_block_check; then
  echo "  nameblock_capture: captured block names match the hosted symbols"
else
  echo "  nameblock_capture: captured block names differ from the hosted symbols"
  for log in "$WORK/name-block.err" "$WORK/name-block.out" "$WORK/name-block.build.log" "$WORK/name-block.oracle.log"; do
    [ ! -f "$log" ] || awk 'NR<=8' "$log"
  done
  status=1
fi
prove_mutation "a captured block loses its ampersand" "$REPO/src/compiler/lower/fun.iyi" \
  '        text << "&" << symbol_type(bt)' \
  '        text << symbol_type(bt)' -- name_block_check || status=1
prove_mutation "a pointer union value stores into a nilable reference union" "$REPO/src/compiler/lower/cast.iyi" \
  '    if TypeQueries.reference_like?(value_type)' \
  '    if !value_type.is_a?(UnionType) && TypeQueries.reference_like?(value_type)' -- lower_core_check lower_nilable_reference_union_assign '^lower: visit\(assign \(Waiter \| Nil\) to \(Fiber \| Waiter \| Nil\) \(union into a non-mixed target, hosted assign_distinct\)\) \(hosted codegen\.cr\) is not ported yet$' || status=1

# A fully annotated definition is checked even when user code never calls it.
# A trait argument is checked against exactly its requirements, via the witness.
# A probe's call that names a macro is hosted's "must be defined before this point" (refuse_definition_macro_later).
definition_probe_refusals() {
  local tool="$1" kind expected result refused=0
  for kind in return trait virtual_union macro_later; do
    case "$kind" in
      return) expected="method ::bad must return String but it is returning Int32" ;;
      trait) expected="undefined method 'length' for IyiDefTypeWitness_Sized" ;;
      virtual_union) expected="method ::bad must return Int32 but it is returning String" ;;
      macro_later) expected="macro 'mac' must be defined before this point but is defined later" ;;
    esac
    rm -f "$WORK/definition-$kind.native"
    timeout 120 "$tool" "$REPO_NATIVE/bench/fixtures/refuse_definition_$kind.iyi" \
      -o "$WORK_NATIVE/definition-$kind.native" --pipeline typed --probe-phase \
      > "$WORK/definition-$kind.log" 2>&1
    result=$?
    if [ "$result" -eq 0 ]; then
      echo "  uncalled $kind definition was accepted"
    elif [ "$result" -eq 1 ] &&
         grep -Fxq "bodies: fail: $expected" "$WORK/definition-$kind.log" &&
         [ ! -e "$WORK/definition-$kind.native" ]; then
      echo "  uncalled $kind definition refused: $expected"
      refused=$((refused + 1))
    else
      echo "  invalid definition-probe result ($kind, exit $result)"
      cat "$WORK/definition-$kind.log"
      return 2
    fi
  done
  [ "$refused" -eq 4 ]
}
definition_probe_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/definition-probes$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" \
    > "$WORK/definition-probes.build.log" 2>&1; then
    cat "$WORK/definition-probes.build.log"
    touch "$WORK/definition-probes.invalid"
    return 2
  fi
  definition_probe_refusals "$WORK/definition-probes$EXE"
}
echo "== Definition-site typing rejects uncalled invalid definitions"
if definition_probe_refusals "$WORK/compile_native$EXE"; then
  prove_mutation "definition-site probes are not prepended" "$REPO/src/compiler/semantic/definition_typing.iyi" \
    '    root.expressions = @probes + root.expressions' \
    '    root.expressions = root.expressions' -- definition_probe_check || status=1
  prove_mutation "a probe's call expands the macro it names" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    if @in_definition_probe && @current_def.nil?' \
    '    if false && @in_definition_probe' -- definition_probe_check || status=1
  if [ -e "$WORK/definition-probes.invalid" ]; then
    echo "FAIL: definition-site typing mutation did not produce a valid compiler result"
    status=1
  fi
else
  echo "FAIL: uncalled invalid definitions did not reach their named refusals"
  status=1
fi

for invalid in "$WORK/m.invalid" "$WORK/nil-flow.invalid" "$WORK/union-read.invalid"; do
  if [ -e "$invalid" ]; then
    echo "FAIL: a core mutation did not compile; no behavioral detection was proved"
    cat "$invalid"
    status=1
  fi
done

echo "== Concurrent GC write barriers"
bash "$REPO/bench/selfhost_lower_gc_barrier_exercise.sh" || status=1

echo
echo
if [ "$status" -eq 0 ]; then
  echo "== ALL LOWER CORE CHECKS PASSED ($passed fixture(s) identical to the hosted module, $waiting waiting)"
else
  echo "== SOME LOWER CORE CHECKS FAILED"
fi
exit "$status"
