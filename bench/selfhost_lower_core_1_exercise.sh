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
# The gate runs in two parts, for time. This part holds the fixture comparison (sections 0 to 2c4) and the
# mutation proofs up to "The long string name", and it alone writes the module floor.
# bench/selfhost_lower_core_2_exercise.sh holds the rest. Shared helpers are in bench/lib/selfhost_lower_core.sh.
#
#   bash bench/selfhost_lower_core_1_exercise.sh
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/selfhost_lower_core.sh" || exit 1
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
# lower_abstract_def_implemented differs in two symbol names only (NEEDS.md, lowering
# core: the default new of a subclass of a generic instance, and splat parameter names).
# lower_string_nonascii left the list when the IR parser read a quoted name's `\HH` as one byte.
# lower_name_splat_owner differs in one metaclass type id only: hosted binds a splat type parameter
# to a Tuple instance (`T` of `Pack(Int32, Bool)` is `Tuple(Int32, Bool)`), which takes ids the port's
# instance does not have. Its functions are checked in section 2c5.
# lower_macro_type_generic: the port types a class's family with a generic instance below it as a union, not as the
# hosted virtual type (NEEDS.md, lowering core).
# lower_generic_merge_struct_pair runs equal (pipeline exit 149) but its __crystal_main tests the `PS+` members in
# another order and declares two type-id constants in another order (NEEDS.md, lowering core).
# lower_instance_sizeof: hosted emits `ptrtoint (ptr getelementptr (%Box, ptr null, i32 1) to i32)` for the unfolded `typeof`
# operand and the port the folded number, the same value with another IR text; the value is held below by running both
# (instance_sizeof_typeof_run).
KNOWN_DIVERGED="lower_abstract_def_implemented lower_name_splat_owner lower_macro_type_generic lower_generic_merge_struct_pair lower_alias_resolved_overload lower_instance_sizeof"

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
cross_target_fixtures "$WORK/port$EXE" cross_core_text 1 lowcross_defer_overflow lowcross_defer_nested lowcross_defer_invoke lowcross_defer_marks lowcross_defer_cycle lowcross_defer_cycleorder lowcross_defer_yieldorder lowcross_defer_recursive lowcross_defer_rethrow_end lowens_invoke lowcross_utf8_name lowprim_float_to_int_checked lowprim_float_to_int_sat || status=1
CROSS_TARGET=x86_64-unknown-linux-gnu cross_target_fixtures "$WORK/port$EXE" cross_core_text 1 lowcross_defer_overflow lowcross_utf8_name || status=1
CROSS_TARGET=aarch64-apple-darwin cross_target_fixtures "$WORK/port$EXE" cross_core_text 1 lowcross_defer_overflow lowcross_utf8_name || status=1
for unsettled in wait_lowcross_defer_cycleplain:def:plain_of wait_lowcross_defer_constdead:def:reads_dead wait_lowcross_defer_constexit:def:reads_dead wait_lowcross_defer_consthelper:def:reads_dead wait_lowcross_defer_constfunreach:def:helper wait_lowcross_defer_constfunassign:def:helper wait_lowcross_defer_constfunafter:def:reads_dead wait_lowcross_defer_constfunfun:fun:late_reader wait_lowcross_defer_constfunearly:fun:early wait_lowcross_defer_constfunlater:fun:late wait_lowcross_defer_constfunnested:fun:late wait_lowcross_defer_constwellknown:def:reads_dead wait_lowcross_defer_constfunfolded:fun:late wait_lowcross_defer_yieldheld:def:go wait_lowcross_defer_yieldnever:block; do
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
# instance_sizeof and instance_alignof of a class only a `typeof` keeps from folding (lower_instance_sizeof waits in
# KNOWN_DIVERGED for its IR text): hosted's constant expression and the port's number are the same value, so both programs
# print the same sizes and alignments for eight shapes (an empty class, an Int8, an Int8 and an Int64, inherited
# ivars, Box(Int32) and Box(Int64), a struct ivar, a union ivar).
case "$HOST_ID" in
  darwin-arm64) sizeof_target=aarch64-apple-darwin ;;
  linux-x86_64) sizeof_target=x86_64-unknown-linux-gnu ;;
  windows-x86_64) sizeof_target=x86_64-pc-windows-msvc ;;
esac
sizeof_fixture="$REPO_NATIVE/bench/fixtures/instance_sizeof_typeof_run.iyi"
rm -f "$WORK/sizeof-host$EXE" "$WORK/sizeof-port$EXE"
if "$IYI" build --prelude empty --no-debug -o "$WORK_NATIVE/sizeof-host$EXE" "$sizeof_fixture" > "$WORK/sizeof-host.build.log" 2>&1 &&
   "$WORK/compile_native$EXE" "$sizeof_fixture" -o "$WORK_NATIVE/sizeof-port$EXE" --target "$sizeof_target" > "$WORK/sizeof-port.build.log" 2>&1 &&
   timeout 30 "$WORK/sizeof-host$EXE" > "$WORK/sizeof-host.out" 2>&1 &&
   timeout 30 "$WORK/sizeof-port$EXE" > "$WORK/sizeof-port.out" 2>&1 &&
   [ "$(wc -w < "$WORK/sizeof-host.out")" -eq 16 ] && cmp -s "$WORK/sizeof-host.out" "$WORK/sizeof-port.out"; then
  echo "  instance_sizeof and instance_alignof of typeof operands: eight shapes, hosted and the port print the same ($(tr -d '\r\n' < "$WORK/sizeof-port.out"))"
else
  echo "  FAIL: instance_sizeof and instance_alignof of typeof operands differ between hosted and the port"
  cat "$WORK/sizeof-host.out" "$WORK/sizeof-port.out" 2> /dev/null
  status=1
fi
instance_sizeof_run_check() {
  "$IYI" build -o "$WORK_NATIVE/sizeof-mut-cn$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/sizeof-mut.build.log" 2>&1 || { cat "$WORK/sizeof-mut.build.log"; return 2; }
  rm -f "$WORK/sizeof-mut$EXE"
  "$WORK/sizeof-mut-cn$EXE" "$sizeof_fixture" -o "$WORK_NATIVE/sizeof-mut$EXE" --target "$sizeof_target" > "$WORK/sizeof-mut.log" 2>&1 || { echo "INVALID: the mutated compiler did not build the fixture"; cat "$WORK/sizeof-mut.log"; return 2; }
  timeout 30 "$WORK/sizeof-mut$EXE" > "$WORK/sizeof-mut.out" 2>&1 || true
  if cmp -s "$WORK/sizeof-host.out" "$WORK/sizeof-mut.out"; then return 0; fi
  echo "decisive: the mutated program prints $(tr -d '\r\n' < "$WORK/sizeof-mut.out"), hosted $(tr -d '\r\n' < "$WORK/sizeof-host.out")"
  return 1
}
prove_mutation "an instance_sizeof of a typeof operand is measured without the header word" "$REPO/src/compiler/lower/lower.iyi" \
  '  value = align ? low.typer.align_of(struct_type).to_i64 : low.typer.size_of(struct_type)' \
  '  value = align ? low.typer.align_of(struct_type).to_i64 : low.typer.size_of(struct_type) + 1_i64' -- instance_sizeof_run_check || status=1

# pointerof of a call is hosted's error, and the port's typing says the same sentence (a lowering driver does not read it,
# so the compile tool is the one asked): hosted refuses pointerof_call_refused, and so does compile_native.
pointer_call_want="can't take address of LibC.getpid because it's a Call. \`pointerof\` expects a variable or constant."
pointer_call_hs=0
"$IYI" build --prelude empty --no-debug -o "$WORK_NATIVE/pointer-call-host$EXE" "$REPO_NATIVE/bench/fixtures/pointerof_call_refused.iyi" > "$WORK/pointer-call-host.log" 2>&1 || pointer_call_hs=$?
if [ "$pointer_call_hs" -eq 1 ] && grep -qxF "Error: $pointer_call_want" "$WORK/pointer-call-host.log" &&
   ! "$WORK/compile_native$EXE" "$REPO_NATIVE/bench/fixtures/pointerof_call_refused.iyi" -o "$WORK_NATIVE/pointer-call.ir" --emit ir > "$WORK/pointer-call.out" 2>&1 &&
   grep -qxF "iyi-compile-native: bodies: $pointer_call_want" "$WORK/pointer-call.out"; then
  echo "  pointerof of a library function call: refused by hosted and by the port with the same sentence"
else
  echo "  FAIL: pointerof of a library function call is not refused as hosted refuses it"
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

# Hosted codegen.cr:315-316 gives `__iyi_main` the root expression's type, and the prelude's main calls it through
# codegen_call_or_invoke with that function's own type (`call func`), not the void LibIyiMain declares. Under the iyi
# prelude the port called it as void, so a wide root crashed at exit (--prelude empty takes another path, already
# right; those builds run in the pipeline gate). The check builds compile_native once and, for each fixture under the
# iyi prelude, requires the result types of __iyi_main's define and of its call in `main` to be hosted's; on a host
# that runs its own target, each program must also run to hosted's status and output. MAIN_RET_WIDE roots have an
# aggregate result (a seven- and a twenty-Int64 tuple, a struct, a union): the mutation must be caught on each of them.
# MAIN_RET_VOID roots (Nil, NoReturn) have the void result the lib declares, so no mutation of the call type can show
# there; they are held equal to hosted only.
MAIN_RET_WIDE="lower_main_ret_tuple lower_main_ret_tuple20 lower_main_ret_struct lower_main_ret_union"
MAIN_RET_VOID="lower_main_ret_nil lower_main_ret_noreturn"
main_ret_type() { # main_ret_type FILE: the result type of __iyi_main's define and of its call, one per line
  awk '/^define .*@__iyi_main\(/ { s = $0; sub(/ @__iyi_main\(.*/, "", s); sub(/^define (internal )?(iyicc )?/, "", s); print "define " s }
       / call .*@__iyi_main\(/ { s = $0; sub(/.* call (iyicc )?/, "", s); sub(/ (\(i32, ptr\) )?@__iyi_main\(.*/, "", s); print "call " s }' "$1"
}
# main_ret_one NAME KIND (wide|void): 0 equal to hosted, 1 differs (NAME is added to $WORK/main-ret.caught), 2 no verdict.
main_ret_one() {
  local n="$1" kind="$2" fixture="$REPO_NATIVE/bench/fixtures/$1.iyi" w="$WORK/main-ret.$1"
  if [ ! -s "$w.hosted.ll" ]; then
    IYI_PATH="$REPO_NATIVE/src" "$IYI" build --cross-compile --target "$MAIN_RET_TARGET" --single-module --emit llvm-ir --no-debug -o "$WORK_NATIVE/main-ret.$n.hosted.o" "$fixture" > "$w.hosted.log" 2>&1 || { cat "$w.hosted.log"; return 2; }
  fi
  IYI_PATH="$REPO_NATIVE/src" "$WORK/main-ret-cn$EXE" "$fixture" -o "$WORK_NATIVE/main-ret.$n.port.ir" --pipeline typed --prelude --emit ir --target "$MAIN_RET_TARGET" > "$w.port.log" 2>&1 || { cat "$w.port.log"; return 2; }
  main_ret_type "$w.hosted.ll" > "$w.hosted.types"
  main_ret_type "$w.port.ir" > "$w.port.types"
  # Hosted: one define and one call of the same type, an aggregate for a wide root and void otherwise; a hosted module
  # of another shape is no verdict.
  awk -v kind="$kind" 'NR == 1 { d = $0; sub(/^define /, "", d) } NR == 2 { c = $0; sub(/^call /, "", c) }
    END { exit !(NR == 2 && c == d && ((kind == "wide" && d ~ /^%/) || (kind == "void" && d == "void"))) }' "$w.hosted.types" ||
    { echo "  $n: hosted __iyi_main shape: $(tr '\n' ';' < "$w.hosted.types")"; return 2; }
  if ! cmp -s "$w.hosted.types" "$w.port.types"; then
    echo "decisive: $n: the port's __iyi_main define/call types: $(tr '\n' ';' < "$w.port.types")"
    echo "$n" >> "$WORK/main-ret.caught"; return 1
  fi
  case "$HOST_ID" in linux-x86_64|darwin-arm64) ;; *) return 0 ;; esac
  if [ ! -f "$w.hosted.status" ]; then
    IYI_PATH="$REPO_NATIVE/src" "$IYI" build -o "$WORK_NATIVE/main-ret.$n.hosted$EXE" "$fixture" > "$w.hosted-exe.log" 2>&1 || { cat "$w.hosted-exe.log"; return 2; }
    local hs=0
    "$WORK/main-ret.$n.hosted$EXE" > "$w.hosted.out" 2>&1 || hs=$?
    echo "$hs" > "$w.hosted.status"
  fi
  IYI_PATH="$REPO_NATIVE/src" "$WORK/main-ret-cn$EXE" "$fixture" -o "$WORK_NATIVE/main-ret.$n.port$EXE" --pipeline typed --prelude --target "$MAIN_RET_TARGET" > "$w.port-exe.log" 2>&1 || { cat "$w.port-exe.log"; return 2; }
  local ps=0
  "$WORK/main-ret.$n.port$EXE" > "$w.port.out" 2>&1 || ps=$?
  if [ "$(cat "$w.hosted.status")" != "$ps" ] || ! cmp -s "$w.hosted.out" "$w.port.out"; then
    echo "decisive: $n: hosted status $(cat "$w.hosted.status"), port status $ps"
    echo "$n" >> "$WORK/main-ret.caught"; return 1
  fi
}
main_ret_check() {
  local n rc verdict=0
  : > "$WORK/main-ret.caught"
  "$IYI" build -o "$WORK_NATIVE/main-ret-cn$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/main-ret.build.log" 2>&1 || { cat "$WORK/main-ret.build.log"; return 2; }
  for n in $MAIN_RET_WIDE $MAIN_RET_VOID; do
    rc=0
    case " $MAIN_RET_WIDE " in *" $n "*) main_ret_one "$n" wide || rc=$? ;; *) main_ret_one "$n" void || rc=$? ;; esac
    case "$rc" in 0) ;; 1) verdict=1 ;; *) return 2 ;; esac
  done
  return "$verdict"
}
MAIN_RET_TARGET=aarch64-apple-darwin
[ "$HOST_ID" = linux-x86_64 ] && MAIN_RET_TARGET=x86_64-unknown-linux-gnu
echo "== 2c0. Under the iyi prelude, __iyi_main is called with its own result type, as hosted"
if main_ret_check; then
  echo "  $MAIN_RET_WIDE $MAIN_RET_VOID: the call in main has hosted's result type; each runs to hosted's result where the host runs it"
  if prove_mutation "a lib call to a fun the module defines takes the lib's declared type" "$REPO/src/compiler/lower/call.iyi" \
    '      fn_type = func.as(Function).fn_type' \
    '      fn_type = low.module.types.func(params, low.typer.llvm_return_type(ret), lib_fun.varargs?)' -- main_ret_check; then
    for n in $MAIN_RET_WIDE; do
      grep -qx "$n" "$WORK/main-ret.caught" || { echo "  FAIL: the declared-type mutation was not caught on $n"; status=1; }
    done
  else
    status=1
  fi
else
  echo "FAIL: a lower_main_ret_* __iyi_main call differs from hosted, or its program does not run to hosted's result"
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
    '        cond = low.builder.icmp(IntPredicate::EQ, type_id_value(low, meta.as(Type)), param_tid)' \
    '        cond = low.builder.icmp(IntPredicate::NE, type_id_value(low, meta.as(Type)), param_tid)' -- virtual_metaclass_match_check lower_virtual_metaclass_macro || status=1
else
  echo "FAIL: the virtual metaclass fixture differs from hosted"
  awk 'NR<=12' "$WORK/vmeta.err" "$WORK/vmeta.out" "$WORK/vmeta.build.log"
  status=1
fi
if virtual_metaclass_match_check lower_virtual_metaclass_generic; then
  echo "  lower_virtual_metaclass_generic: IR identical to hosted"
  prove_mutation "a virtual metaclass match keeps the unbound instances" "$REPO/src/compiler/types/indirection.iyi" \
    '    unless type.is_a?(GenericClassType) || type.is_a?(GenericModuleType) || TypeQueries.unbound?(type) || (type.abstract? && !with_abstract)' \
    '    unless type.is_a?(GenericClassType) || type.is_a?(GenericModuleType) || (type.abstract? && !with_abstract)' \
    -- virtual_metaclass_match_check lower_virtual_metaclass_generic || status=1
  prove_mutation "a virtual metaclass match keeps the generic types" "$REPO/src/compiler/types/indirection.iyi" \
    '    unless type.is_a?(GenericClassType) || type.is_a?(GenericModuleType) || TypeQueries.unbound?(type) || (type.abstract? && !with_abstract)' \
    '    unless type.is_a?(GenericModuleType) || TypeQueries.unbound?(type) || (type.abstract? && !with_abstract)' \
    -- virtual_metaclass_match_check lower_virtual_metaclass_generic || status=1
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

# The shapes below came from comparing the compile_native module with hosted's, function name by function name.
# Each fixture's module must be hosted's, function by function: a wrong return type or spelling is a missing function.
# With a third word `functions`, only the functions are held: section 2 holds that fixture's module by KNOWN_DIVERGED.
hosted_names_check() { # hosted_names_check TAG FIXTURE [functions]
  "$IYI" build -o "$WORK_NATIVE/port-$1$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/$1.build.log" 2>&1 || { cat "$WORK/$1.build.log"; return 2; }
  "$WORK/port-$1$EXE" lower "$REPO_NATIVE/bench/fixtures/$2.iyi" "$WORK_NATIVE/$2.oracle.ll" > "$WORK/$1.out" 2> "$WORK/$1.err" || { cat "$WORK/$1.err"; return 2; }
  awk -v only="${3:-}" '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] - c[2] == b[2] - 1 && a[2] - c[2] > 0 && (only == "functions" || c[2] == 1)) }' "$WORK/$1.out"
}
recursive_declared_check() { hosted_names_check recursive-declared lower_recursive_declared_return; }
recursive_flow_check() { hosted_names_check recursive-flow lower_recursive_declared_flow functions; }
recursive_untyped_check() { hosted_names_check recursive-untyped lower_recursive_untyped_return; }
proc_union_name_check() { hosted_names_check proc-union-name lower_proc_union_name; }
match_generic_arg_check() { hosted_names_check match-generic-arg lower_match_generic_virtual_arg; }
inline_decided_check() { hosted_names_check inline-decided lower_inline_decided_is_a; }
genmod_virtual_check() { hosted_names_check genmod-virtual lower_generic_module_virtual_call functions; }
echo "== 2c2b. Hosted's return types and names: recursive declared defs, a proc literal, a ~match, a decided type test"
if recursive_declared_check; then
  echo "  lower_recursive_declared_return: parse_if and parse_after are :If, depth stays at the declared Node+"
  prove_mutation "a recursive call keeps the declared type after the body is typed" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '            if recursive_frame.answers.any? { |read| read.full_name != answered.full_name }' \
    '            if false' -- recursive_declared_check || status=1
  prove_mutation "a declared def reached again reads its cached declared type and is not retyped" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '              answer = recursive_answer(frame, k, instance)' \
    '              answer = nil' -- recursive_declared_check || status=1
else
  echo "FAIL: recursive declared return fixture differs from hosted"
  awk 'NR<=12' "$WORK/recursive-declared.err" "$WORK/recursive-declared.out" "$WORK/recursive-declared.build.log"
  status=1
fi
if recursive_flow_check; then
  echo "  lower_recursive_declared_flow: every function as hosted (first:Mod, maybe:(Mod | Nil), ping/pong/via_proc:Mod+, late:Mod, pass and walk per instance, Leaf#depth:Mod2, Node+#depth:Mod+)"
  prove_mutation "a recursive call reads the declared type although the body has returned" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      if rts = frame.returns' \
    '      if (rts = frame.returns) && false' -- recursive_flow_check || status=1
else
  echo "FAIL: recursive declared flow fixture's functions differ from hosted"
  awk 'NR<=12' "$WORK/recursive-flow.err" "$WORK/recursive-flow.out" "$WORK/recursive-flow.build.log"
  status=1
fi
if recursive_untyped_check; then
  echo "  lower_recursive_untyped_return: bound:(Err | Ty+), union:(A | Err), from the declared type of an untypeable body"
  # No mutation proves main_visitor's `elsif recursive_frame.answers.any? { |read| read.full_name != contract.full_name }`
  # (a declared recursive def whose body is untyped settles at its declared type): gap-e-isa-filter made this
  # fixture's only reaching shape, `return inner if inner.is_a?(Err)` after a recursive call that read the values
  # returned so far, flow-dead (a narrowed-out branch binds nothing), so `elsif false` leaves every function as
  # hosted. Probes that kept the fixture identical to hosted and did not reach it either (base == `elsif false`):
  # `while inner.is_a?(Err); return inner; end`, `return inner if self_type.nil?` (a live runtime flag),
  # `case inner when Err then return inner end`, `return inner if self_type.nil? && inner.is_a?(Err)`, and the
  # recursive call made before any return. `unless inner.is_a?(Err); return SplatT.new; end; return inner` reaches
  # it but differs from hosted with or without it (NEEDS.md). The fixture stays as a hosted-identical check.
else
  echo "FAIL: recursive untyped return fixture differs from hosted"
  awk 'NR<=12' "$WORK/recursive-untyped.err" "$WORK/recursive-untyped.out" "$WORK/recursive-untyped.build.log"
  status=1
fi
if proc_union_name_check; then
  echo "  lower_proc_union_name: ~procProc(Path, (Node | Nil)), as hosted Type#to_s spells it"
  prove_mutation "a proc literal is named by its IR spelling" "$REPO/src/compiler/lower/proc.iyi" \
    '  rest = symbol_text(TypeRenderer.render(proc_type)) + "^" + symbol_text(relative_filename(loc.filename)) + ":" + loc.expanded_line.to_s' \
    '  rest = symbol_text(proc_type.full_name) + "^" + symbol_text(relative_filename(loc.filename)) + ":" + loc.expanded_line.to_s' -- proc_union_name_check || status=1
else
  echo "FAIL: proc union name fixture differs from hosted"
  awk 'NR<=12' "$WORK/proc-union-name.err" "$WORK/proc-union-name.out" "$WORK/proc-union-name.build.log"
  status=1
fi
if match_generic_arg_check; then
  echo "  lower_match_generic_virtual_arg: ~match<(Box(Node+) | Nil)>, as hosted llvm_name spells it"
  prove_mutation "a ~match name drops a generic argument's +" "$REPO/src/compiler/lower/cast.iyi" \
    '  name = "~match<#{TypeRenderer.render(type, codegen: true)}>"' \
    '  name = "~match<#{type.full_name}>"' -- match_generic_arg_check || status=1
else
  echo "FAIL: ~match generic argument fixture differs from hosted"
  awk 'NR<=12' "$WORK/match-generic-arg.err" "$WORK/match-generic-arg.out" "$WORK/match-generic-arg.build.log"
  status=1
fi
if inline_decided_check; then
  echo "  lower_inline_decided_is_a: same?<Path> and same?<Nop> are inlined, same?<Node+> is a function"
  prove_mutation "a decided type test body is not inlined" "$REPO/src/compiler/lower/call.iyi" \
    '    elsif body.is_a?(IsA) && low.analysed.expansions[body]?.nil? && cleanup_var?(body.as(IsA).obj)' \
    '    elsif false' -- inline_decided_check || status=1
else
  echo "FAIL: decided type test fixture differs from hosted"
  awk 'NR<=12' "$WORK/inline-decided.err" "$WORK/inline-decided.out" "$WORK/inline-decided.build.log"
  status=1
fi
# A union holding the unbound generic class sorts it by its `to_s`, `Gb(T)` (hosted union_of), so its ~match tests the
# members in hosted's order; a generic instance's virtual metaclass devirtualizes to its own metaclass, so the classes
# of the narrowed Base+ merge into Base+.class (an i32 local), not a union of metaclasses.
if genmod_virtual_check; then
  echo "  lower_generic_module_virtual_call: every function as hosted (~match member order, c:Base+.class)"
  prove_mutation "a union sorts an unbound generic class by its bare name" "$REPO/src/compiler/types/unification.iyi" \
    '    type.is_a?(GenericClassType) ? type.to_s : type.full_name' \
    '    type.full_name' -- genmod_virtual_check || status=1
  prove_mutation "a generic instance's virtual metaclass does not devirtualize to its metaclass" "$REPO/src/compiler/types/merge.iyi" \
    '      return base.as(GenericClassInstanceType).metaclass if base.is_a?(GenericClassInstanceType)' \
    '      nil' -- genmod_virtual_check || status=1
else
  echo "FAIL: generic module virtual call fixture's functions differ from hosted"
  awk 'NR<=12' "$WORK/genmod-virtual.err" "$WORK/genmod-virtual.out" "$WORK/genmod-virtual.build.log"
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
# outside preemption: `main` (the prelude's __iyi_main declaration), which must still have hosted's checks, loop
# IDs and callees. On x86_64 Linux both read the thread-local word through the thread pointer plus its @TPOFF
# offset (lower/class_var.iyi `thread_pointer_address`, hosted `iyi_thread_local_address`), so
# `*IyiWorkers::start:Nil`, which writes the word, is compared whole. The fixtures'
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
  prove_mutation "an x86_64 Linux thread-local under the iyi prelude is read through the accessor" "$REPO/src/compiler/lower/class_var.iyi" \
    '  return thread_pointer_address(low, global) if low.module.target.linux? && low.analysed.program.iyi_prelude?' \
    '  return thread_pointer_address(low, global) if false' -- preempt_check || status=1
  prove_mutation "a thread-local's thread pointer is a plain load, which may be kept across a call" "$REPO/src/compiler/lower/class_var.iyi" \
    '  pointer = b.atomic_load(i64, b.const_null(low.module.types.ptr(257)), Ordering::NotAtomic, true)' \
    '  pointer = b.atomic_load(i64, b.const_null(low.module.types.ptr(257)), Ordering::NotAtomic, false)' -- preempt_check || status=1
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

echo "== 2c3b2. A thread-local outside the iyi prelude on x86_64 Linux: the accessor, as hosted"
# Hosted reads a thread-local through the thread pointer only under the iyi prelude (codegen.cr get_global:
# `iyi_prelude? && has_flag?("linux")`); under any other prelude it calls the accessor `*Owner::name` on Linux as on
# darwin. bench/fixtures/lowglob_cvar_tls_typed.iyi is built with the empty prelude for x86_64-unknown-linux-gnu by
# hosted (--prelude empty --emit llvm-ir) and by the port (compile_native --pipeline typed --emit ir, no --prelude):
# both modules must define the accessor `*Tls::count`, and neither may read a `@TPOFF` offset.
tls_prelude_check() {
  local t=x86_64-unknown-linux-gnu f="$REPO_NATIVE/bench/fixtures/lowglob_cvar_tls_typed.iyi" side
  mkdir -p "$WORK/tlsp"
  "$IYI" build --cross-compile --target "$t" --prelude empty --single-module --emit llvm-ir --no-debug \
    -o "$WORK_NATIVE/tlsp/hosted.o" "$f" > "$WORK/tlsp/hosted.log" 2>&1 || { cat "$WORK/tlsp/hosted.log"; return 2; }
  "$IYI" build -o "$WORK_NATIVE/tlsp-cn$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/tlsp/cn.log" 2>&1 || { cat "$WORK/tlsp/cn.log"; return 2; }
  if ! "$WORK/tlsp-cn$EXE" "$f" -o "$WORK_NATIVE/tlsp/port.ll" --pipeline typed --emit ir --target "$t" > "$WORK/tlsp/port.log" 2>&1; then
    echo "decisive: the port did not lower: $(awk 'NR==1' "$WORK/tlsp/port.log")"
    return 1
  fi
  for side in hosted port; do
    if grep -q '^define [^@]*@"\*Tls::count"(' "$WORK/tlsp/$side.ll" && ! grep -q '@TPOFF' "$WORK/tlsp/$side.ll"; then
      continue
    fi
    [ "$side" = port ] || { echo "hosted's module does not read @@count through the accessor *Tls::count"; return 2; }
    echo "decisive: the port's module does not read @@count through the accessor *Tls::count, as hosted's does"
    return 1
  done
  echo "  lowglob_cvar_tls_typed $t: hosted and the port read @@count through the accessor *Tls::count"
}
if tls_prelude_check; then
  prove_mutation "an x86_64 Linux thread-local outside the iyi prelude is read through the thread pointer" "$REPO/src/compiler/lower/class_var.iyi" \
    '  return thread_pointer_address(low, global) if low.module.target.linux? && low.analysed.program.iyi_prelude?' \
    '  return thread_pointer_address(low, global) if low.module.target.linux?' -- tls_prelude_check || status=1
else
  echo "FAIL: a thread-local outside the iyi prelude on x86_64 Linux"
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
  # An import's file is named by the root it is found through, as written: import_roots gives each root's name
  # (host_import_name, import_raw), which the loader records (HostNames) whatever spelling its own search answers. The
  # candidate `find` collapses for an import only feeds the loader's own name, so the proof takes away both.
  import_name_collapsed() {
    mutation_with_line "$REPO/src/compiler/loader.iyi" \
      '    @entries.each_with_index { |entry, index| roots << {entry, @written_entries[index]} }' \
      '    @entries.each_with_index { |entry, index| roots << {entry, Loader.collapse(@written_entries[index])} }' \
      group_check
  }
  prove_mutation "an import's candidate is collapsed" "$REPO/src/compiler/loader.iyi" \
    '      cleaned = Loader.collapse(cleaned) if expand' \
    '      cleaned = Loader.collapse(cleaned) if true' -- import_name_collapsed || status=1
  prove_mutation "a .. in a required path takes nothing off" "$REPO/src/compiler/loader.iyi" \
    '          parts.pop' \
    '          parts << seg' -- group_check || status=1
  # The root is named twice over: by the loader's own name (cleaned_root) and by the name HostNames records for it
  # (File.expand_path of that name, which collapses whatever the first leaves), so the proof takes away both.
  root_name_uncollapsed() {
    mutation_with_line "$REPO/src/compiler/loader.iyi" \
      '      named = File.expand_path(clean_fn, @working_dir || hosted_current_dir)' \
      '      named = clean_fn' \
      group_check
  }
  prove_mutation "the root file keeps its . and .. in its name" "$REPO/src/compiler/loader.iyi" \
    '    cleaned_root = Loader.collapse(Loader.clean_path(root_file))' \
    '    cleaned_root = Loader.clean_path(root_file)' -- root_name_uncollapsed || status=1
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
  '        found = walked.lookup_path_macro_in_scope?(call, seen)' '        found = nil' -- fixture_mutant_check lowconst_path_macro \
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
# in `finish`'s expansion (it reads a call's arguments, as hosted); the typing expands those in `typed`'s body. The
# top-level pass raises a failed expansion itself (a skipped one it drops), so its refusal comes from top_level.iyi.
prove_mutation "a macro the typing expands reads no constant" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    expanded_ast = engine.expand_or_failure(a_macro.as(Macro), node, @program.normalizer, lookup, scope_name, facts, @vars.keys, @current_def, written_current_def, in_derive: in_derive_def, inside_type: call_in_type)' \
  '    expanded_ast = engine.expand_or_failure(a_macro.as(Macro), node, @program.normalizer, nil, scope_name, facts, @vars.keys, @current_def, written_current_def, in_derive: in_derive_def, inside_type: call_in_type)' -- fixture_mutant_check lower_macro_const_read \
  src/compiler/semantic/main_visitor.iyi '^undefined constant (LIMIT|CONST)$' || status=1
prove_mutation "a macro on a type's path reads constants from the calling scope" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        expansion_scope = macro_scope.as(ModuleType)' '        nil' -- fixture_mutant_check lower_macro_const_read \
  src/compiler/semantic/main_visitor.iyi '^undefined constant LIMIT$' || status=1
prove_mutation "a statement macro the top-level pass expands reads no constant" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    expanded_ast = engine.expand_or_failure(a_macro.as(Macro), node, @program.normalizer, lookup, scope.macro_scope_name, scope.macro_name_facts, @program.top_level_locals, in_derive: InlineMacroLedger.expanding_derive?, inside_type: @current_type.macro_scope_name != "<Program>")' \
  '    expanded_ast = engine.expand_or_failure(a_macro.as(Macro), node, @program.normalizer, nil, scope.macro_scope_name, scope.macro_name_facts, @program.top_level_locals, in_derive: InlineMacroLedger.expanding_derive?, inside_type: @current_type.macro_scope_name != "<Program>")' -- fixture_mutant_check lower_macro_const_read \
  src/compiler/semantic/top_level.iyi '^undefined constant CONST$' || status=1
prove_mutation "a macro on a type's path the top-level pass expands reads constants from the calling scope" "$REPO/src/compiler/semantic/top_level.iyi" \
  '          scope = macro_scope.as(ModuleType)' '          nil' -- fixture_mutant_check lower_macro_const_read \
  src/compiler/semantic/top_level.iyi '^undefined constant LIMIT$' || status=1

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
# the subclasses too) is looked up as its base type. The metaclass's own macros hold neither `mine` (User's macro, on
# User's metaclass) nor `tag`, so the first mutant stops at `mine`, the call Admin.more makes first.
prove_mutation "a class method's receiverless macro is looked up in the metaclass's own macros" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    instance.is_a?(ModuleType) ? instance.as(ModuleType).lookup_path_macro_in_scope?(call) : lookup_call_macro_in_scope?(call)' \
  '    lookup_call_macro_in_scope?(call)' -- fixture_mutant_check lowconst_scope_macro \
  src/compiler/semantic/main_visitor.iyi "^undefined local variable or method 'mine' for Admin\\.class\$" || status=1
prove_mutation "a virtual scope's receiverless macro is not looked up in its base type" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      lookup_type = lookup_type.as(VirtualType).base_type if lookup_type.is_a?(VirtualType)' '      nil' -- fixture_mutant_check lowconst_scope_macro \
  src/compiler/semantic/main_visitor.iyi "^undefined local variable or method 'mine' for User\$" || status=1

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
  '        member = enum_type.add_member(mname, NumberLiteral.new(value.decimal, kind))' \
  '        member = enum_type.add_member(mname, NumberLiteral.new(value.decimal))' -- u64_member_check || status=1

# A generic subclass with no initialize (lower_new_inherited_generic) takes its `new` from the superclass written as an
# instance (proved by the pipeline gate, where compile_native gives hosted's overload words), and the inherited
# initialize is named after the generic type that declares it. The mutant leaves a superclass instance as it is on both
# walks (the recorded owner's and the name's), as the port did before it stepped to the generic type.
prove_mutation "a def inherited through a generic superclass is named without its declaring type" "$REPO/src/compiler/lower/fun.iyi" \
  '  return parent.as(GenericInstanceType).generic_type if parent.is_a?(GenericInstanceType)' \
  '  return parent.as(GenericInstanceType).generic_type if parent.is_a?(GenericInstanceType) && !parent.is_a?(GenericClassInstanceType)' -- fixture_mutant_check lower_new_inherited_generic || status=1
# A written yielding `new` beside the one an initialize made (lower_new_block_overload): neither replaces the other.
# Under the mutant the made `new(x)` is gone, so the written one's `new(x)` finds only itself (the lookup stops at the
# class whose initialize made a `new`) and the call without a block is refused: as no overload, or, where every `new`
# left yields, as hosted's block mismatch (call_error.cr check_block_mismatch).
prove_mutation "a yielding def replaces a non-yielding one of the same parameters" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return false unless DeclarationOrder.yields?(a) == DeclarationOrder.yields?(b)' '    nil' -- fixture_mutant_check lower_new_block_overload \
  src/compiler/semantic/main_visitor.iyi "^(no overload matches '(Blk\\(Int32\\)|Box)\\.new' with type Int32|'Blk\\(Int32\\)\\.new' is expected to be invoked with a block, but no block was given)\$" || status=1
# Base and Box(Int32) (`Box(T) < Base`, lower_generic_merge_box) merge into Base+ because a generic class instance is as
# deep as its generic class (hosted delegates depth to it); at depth 0 they stay a union and the call on them is
# lowered as a union dispatch.
prove_mutation "a generic class instance is at depth 0 in the merge" "$REPO/src/compiler/types/merge.iyi" \
  '      return class_depth(t.as(GenericClassInstanceType).generic_type)' '      return 0' \
  -- fixture_mutant_check lower_generic_merge_box || status=1
# A virtual struct (`PS+` of `abstract struct PS`, lower_generic_merge_struct) is laid out as the union of its
# concrete types, as hosted VirtualType#remove_indirection gives it; held as a virtual reference, a struct value has
# no assign into it.
prove_mutation "a virtual struct is not the union of its concrete types" "$REPO/src/compiler/types/indirection.iyi" \
  '    if type.is_a?(VirtualType) && type.struct?' '    if false && type.is_a?(VirtualType)' \
  -- fixture_mutant_check lower_generic_merge_struct src/compiler/lower/pending.iyi \
  '^lower: visit\(assign PG\(Int32\) to PS\+ \(virtual target, hosted assign_distinct\)\) \(hosted codegen\.cr\) is not ported yet$' || status=1
# Gen(Int32).class and GKid(Int32).class (lower_generic_merge_metaclass) merge into Gen(Int32)+.class: the merge takes
# the instance's own metaclass. Without it they stay a union, whose dispatch on a metaclass member is not ported.
prove_mutation "two generic instance metaclasses stay a union" "$REPO/src/compiler/types/merge.iyi" \
  '      return common.as(GenericClassInstanceType).metaclass if common.is_a?(GenericClassInstanceType)' '      nil' \
  -- fixture_mutant_check lower_generic_merge_metaclass src/compiler/lower/pending.iyi \
  '^lower: visit\(a dispatched call on unsupported receiver GKid\(Int32\)\.class\) \(hosted codegen\.cr\) is not ported yet$' || status=1
# Base.class and Box(Int32).class (lower_generic_merge_metaclass_base) merge into Base+.class; Box(Int32)'s arm is
# matched against the virtual metaclass Box(Int32)+.class, each member compared by its metaclass id, as hosted.
prove_mutation "a virtual metaclass's member is matched by its instance's type id" "$REPO/src/compiler/lower/cast.iyi" \
  '        cond = low.builder.icmp(IntPredicate::EQ, type_id_value(low, meta.as(Type)), param_tid)' \
  '        cond = low.builder.icmp(IntPredicate::EQ, type_id_value(low, sub_type), param_tid)' \
  -- fixture_mutant_check lower_generic_merge_metaclass_base || status=1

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
      '    elsif else_type && (then_unreachable || then_dead || speculative || @dead_depth > 0)' \
      '    elsif else_type && (then_unreachable || speculative || @dead_depth > 0)' -- nil_left_type_check || status=1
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
    '    if node.type_vars.any? { |tv| tv.is_a?(Splat) }' '    if false && node.type_vars.any? { |tv| tv.is_a?(Splat) }' -- name_owner_check lower_tuple_splat_restriction || status=1
  prove_mutation "a splatted free name binds one argument, not the ones it takes" "$REPO/src/compiler/semantic/restrictions.iyi" \
    'ts.tuple_of(types[i, count]), free, bound, ts)' 'ts.tuple_of(types[i, 1]), free, bound, ts)' -- name_owner_check lower_tuple_splat_restriction || status=1
  prove_mutation "a tuple member type implements every other" "$REPO/src/compiler/semantic/top_level.iyi" \
    '{ mine.macro_implements?(@@described[other.to_i32 - 1]) }' '{ true }' -- name_owner_check lower_tuple_splat_restriction || status=1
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
INDIRECT_FIXTURES="lower_indirect_calls lower_indirect_argument lower_indirect_result lower_indirect_block lower_indirect_widen lower_indirect_defer lower_indirect_holes64 lower_indirect_extern lower_extern_field_set lowcross_extern_named_new"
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
  prove_mutation "the instance a generated new allocates is loaded when it is passed indirectly" "$REPO/src/compiler/lower/primitives.iyi" \
    '  if passed_by_value?(allocated_type) && !low.typer.passed_indirectly?(allocated_type)' '  if passed_by_value?(allocated_type)' -- indirect_mutant_check '^lower: visit\(an indirectly passed Large held as a value, not in memory ' || status=1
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
  # lowcross_extern_named_new: `new` with named arguments on a lib's struct or union is a new and one field setter
  # per argument (hosted check_special_new_call). Without the rule the call looks for a `new` taking those
  # arguments, and the port refuses it as std/socket's Windows code was refused; without the setters every field
  # is left as the bare `new` made it.
  named_new_refusal_check() {
    local result=0
    "$IYI" build -o "$WORK_NATIVE/port-named-new$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/named-new.build.log" 2>&1 || { cat "$WORK/named-new.build.log"; return 2; }
    "$WORK/port-named-new$EXE" lower "$REPO_NATIVE/bench/fixtures/lowcross_extern_named_new.iyi" "$WORK_NATIVE/lowcross_extern_named_new_win64.oracle.ll" > "$WORK/named-new.out" 2> "$WORK/named-new.err" || result=$?
    [ "$result" -eq 0 ] && return 0
    if expected_refusal "$result" "$WORK/named-new.err" src/compiler/semantic/main_visitor.iyi "^no parameters named 'len', 'buf'"; then
      echo "decisive: lowcross_extern_named_new: $(refusal_note "$result" "$WORK/named-new.err")"
      return 1
    fi
    echo "INVALID: lowcross_extern_named_new stopped outside its expected refusal"
    cat "$WORK/named-new.out" "$WORK/named-new.err"
    return 2
  }
  prove_mutation "a lib struct's new with named arguments is looked up as a method" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    if !node.obj.nil? && lib_struct_named_new?(node, rec_type)' '    if false' -- named_new_refusal_check || status=1
  prove_mutation "a lib struct's new with named arguments sets no field" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        exps << assign_call' '        nil' -- indirect_mutant_check || status=1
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

for invalid in "$WORK/m.invalid" "$WORK/nil-flow.invalid"; do
  if [ -e "$invalid" ]; then
    echo "FAIL: a core mutation did not compile; no behavioral detection was proved"
    cat "$invalid"
    status=1
  fi
done

if [ "$status" -eq 0 ]; then
  echo "== ALL LOWER CORE PART 1 CHECKS PASSED ($passed fixture(s) identical to the hosted module, $waiting waiting)"
else
  echo "== SOME LOWER CORE PART 1 CHECKS FAILED"
fi
exit "$status"
