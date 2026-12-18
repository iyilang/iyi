#!/usr/bin/env bash
# Fails when the typed lowering of calls and functions (src/compiler/lower/{fun,call}.iyi)
# stops agreeing with the hosted code generator's module for the same fixture.
#
# For each fixture (bench/fixtures/lowcall_*.iyi) the hosted compiler builds the program
# against --prelude empty, with --emit llvm-ir and --no-debug. Its module is read through
# the port's IR text parser and printed by the port's printer. The port analyses the
# fixture, lowers it, and prints the module. The two normalised texts are compared
# function by function (bench/lib/lower_gate.iyi, shared with the lowering-core gate).
#
# The oracle's direct calls get their function type and lose their call-site attribute
# group from bench/lib/lower_oracle.sh (CALL_TYPES), the same as the core gate.
#
# Each fixture the port lowers identically is then built to a native executable by the
# native tool and run: its exit status and stdout must equal the hosted executable's. The
# fixtures return computed values through `LibC.exit`, so the status is observable.
#
# The analysis types each lib and the calls on it (the semantic pass, semantic/lib_call.iyi).
#
# Mutation proofs patch the ported code, rebuild the driver, and require the check to
# fail. A patch that changes nothing is refused by prove_mutation.
#
# This is the first part of the gate. bench/selfhost_lower_calls_2_exercise.sh makes the mutation proofs from "a
# class method through the bare generic name names its scope without type variables" on. The two share the setup,
# the fixture comparison and the mutation check in bench/lib/selfhost_lower_calls.sh.
#
#   bash bench/selfhost_lower_calls_1_exercise.sh
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/selfhost_lower_calls.sh" || exit 1

echo "== 1. Building the port driver"
calls_build_port
if ! "$WORK/port$EXE" triple; then
  echo "  FAIL: target triple frame-pointer classification"
  status=1
fi
if ! "$WORK/port$EXE" spelling; then
  echo "  FAIL: a name's spelling for its target, or a file's for its host"
  status=1
fi

echo
echo "== 2. Each fixture: the hosted module against the port's lowering"
calls_fixture_comparison

echo
echo "== 2w. The fixtures that passed, lowered for $CROSS_TARGET (held on every host)"
# The hosted module the calls comparison reads, from the module the hosted compiler wrote at $1.
cross_calls_text() {
  awk "$CALL_TYPES" "$1" | normalize_switches > "$1.pre" && normalize_splat_formals < "$1.pre"
}
cross_names="$e2e"
# The mutation proofs of section 4 rebuild the driver and compare these few.
cross_few="$(printf '%s\n' $cross_names | awk 'NR <= 12' | tr '\n' ' ')"
# shellcheck disable=SC2086
cross_target_fixtures "$WORK/port$EXE" cross_calls_text 1 $cross_names || status=1

printf '%s\n' 'import no_such_cycle_unit::{Missing}' > "$WORK/missing_import.iyi"
if "$WORK/port$EXE" lower "$WORK_NATIVE/missing_import.iyi" "$WORK_NATIVE/lowcall_empty_body.oracle.ll" > "$WORK/missing_import.out" 2> "$WORK/missing_import.err" ||
   ! grep -Fq "can't find module 'no_such_cycle_unit'" "$WORK/missing_import.err"; then
  echo "  FAIL: missing fixture import was not rejected by name"
  status=1
fi

super_refusal_checks() {
  local driver="$1" fixture line rc
  fixture="$REPO/bench/fixtures/lowcallwait_super_missing.iyi"
  if "$IYI" build --prelude empty --emit llvm-ir --no-debug -o "$WORK_NATIVE/super_missing$EXE" "$(native_path "$fixture")" > "$WORK/super_missing.log" 2>&1; then
    echo "  super missing: hosted unexpectedly accepted"
    return 1
  fi
  line="$(awk '/Error: / { sub(/^.*Error: /, ""); print; exit }' "$WORK/super_missing.log")"
  case "$line" in
    *"undefined method 'greet'"*) ;;
    *) echo "  super missing: unexpected hosted error: $line"; return 1 ;;
  esac
  if "$driver" emit "$(native_path "$fixture")" "$WORK_NATIVE/lowcall_super.oracle.ll" > "$WORK/super_missing.out" 2> "$WORK/super_missing.err"; then
    echo "  super missing: port unexpectedly accepted"
    return 1
  fi
  grep -Fq -- "$line" "$WORK/super_missing.err" || return 1

  fixture="$REPO/bench/fixtures/lowcallwait_super_forwarded_default.iyi"
  "$IYI" build --prelude empty --emit llvm-ir --no-debug -o "$WORK_NATIVE/super_default$EXE" "$(native_path "$fixture")" > "$WORK/super_default.log" 2>&1 || return 1
  "$WORK/super_default$EXE" > "$WORK/super_default.run" 2>&1
  rc=$?
  [ "$rc" -eq 3 ] || return 1
  if [ "$HOST_ID" != darwin-arm64 ]; then
    "$IYI" build --cross-compile --target aarch64-apple-darwin --prelude empty --emit llvm-ir --no-debug \
      -o "$WORK_NATIVE/super_default.o" "$(native_path "$fixture")" > "$WORK/super_default.cross.log" 2>&1 || { cat "$WORK/super_default.cross.log"; return 2; }
  fi
  awk "$CALL_TYPES" "$WORK/super_default.ll" | normalize_switches > "$WORK/super_default.oracle.ll" || return 1
  "$driver" lower "$(native_path "$fixture")" "$WORK_NATIVE/super_default.oracle.ll" > "$WORK/super_default.out" 2> "$WORK/super_default.err" || return 1
  summary_check "$WORK/super_default.out" || return $?

  # previous_def is typed (main_visitor visit_previous_def) and lowered as a call; one in a def that redefined
  # nothing is refused at typing with hosted's text (call.cr:1117-1119).
  fixture="$REPO/bench/fixtures/lowcallwait_previous_def_refused.iyi"
  if "$driver" emit "$(native_path "$fixture")" "$WORK_NATIVE/lowcall_super.oracle.ll" > "$WORK/previous_def.out" 2> "$WORK/previous_def.err"; then
    echo "  previous_def: port unexpectedly accepted"
    return 1
  fi
  grep -Fq "there is no previous definition of 'size'" "$WORK/previous_def.err" || return 1
}
if ! super_refusal_checks "$WORK/port$EXE"; then
  echo "  super refusal checks failed"
  status=1
fi

if intrinsic_refusal_checks "$WORK/port$EXE"; then
  echo "  LLVM intrinsic bindings: five malformed or unsupported bindings refused by name"
else
  echo "  FAIL: LLVM intrinsic binding refusals"
  status=1
fi


# A class method called through an uninstantiated generic's bare name (`Range.probe` with no type arguments) is a
# call on the generic class's plain metaclass, which hosted passes no self (codegen/types.cr passed_as_self?): the
# port lowers it to the hosted module. (A constructor through the bare name is the typing gap proved below.)
generic_fixture="$REPO/bench/fixtures/lowcallwait_uninstantiated_generic.iyi"
if "$IYI" build --prelude empty --emit llvm-ir --no-debug -o "$WORK_NATIVE/uninstantiated$EXE" "$(native_path "$generic_fixture")" > "$WORK/uninstantiated.oracle.log" 2>&1; then
  awk "$CALL_TYPES" "$WORK/uninstantiated.ll" > "$WORK/uninstantiated.oracle.ll"
  if ! "$WORK/port$EXE" lower "$(native_path "$generic_fixture")" "$WORK_NATIVE/uninstantiated.oracle.ll" > "$WORK/uninstantiated.out" 2> "$WORK/uninstantiated.err"; then
    echo "  uninstantiated generic: class method refused: $(awk 'NR==1' "$WORK/uninstantiated.err")"
    status=1
  elif summary_check "$WORK/uninstantiated.out" > /dev/null; then
    echo "  uninstantiated generic: class method through the bare name lowers to the hosted module"
  else
    echo "  uninstantiated generic: class method differs from the hosted module"
    awk 'NR<=12' "$WORK/uninstantiated.out"
    status=1
  fi
else
  echo "  uninstantiated generic: hosted compiler refused the fixture"
  status=1
fi

uncovered_check() {
  local driver="$1" fixture="$REPO/bench/fixtures/lowcallwait_dispatch_uncovered.iyi"
  "$driver" emit "$(native_path "$fixture")" "$WORK_NATIVE/lowcall_super.oracle.ll" > "$WORK/uncovered.out" 2> "$WORK/uncovered.err"
  local result=$?
  if [ "$result" -eq 0 ]; then
    echo "  uncovered union: port unexpectedly accepted"
    return 1
  fi
  if port_refusal "$result" "$WORK/uncovered.err" && grep -Fq "expected argument #1 to 'consume'" "$WORK/uncovered.err"; then return 0; fi
  echo 'INVALID: uncovered union did not reach its named semantic refusal'
  cat "$WORK/uncovered.err"
  return 2
}
if "$IYI" build --prelude empty -o "$WORK_NATIVE/uncovered.hosted$EXE" "$REPO_NATIVE/bench/fixtures/lowcallwait_dispatch_uncovered.iyi" > "$WORK/uncovered.hosted.log" 2>&1; then
  echo "  uncovered union: hosted compiler unexpectedly accepted"
  status=1
elif ! grep -Fq "expected argument #1 to 'consume'" "$WORK/uncovered.hosted.log" || ! uncovered_check "$WORK/port$EXE"; then
  echo "  uncovered union: expected argument diagnostic missing"
  status=1
fi
free_dispatch="$REPO/bench/fixtures/lowcallwait_dispatch_free_vars_block.iyi"
if ! "$IYI" build --prelude empty -o "$WORK_NATIVE/free_dispatch.hosted$EXE" "$(native_path "$free_dispatch")" > "$WORK/free_dispatch.hosted.log" 2>&1; then
  echo "  block-bound free-variable dispatch: hosted compiler unexpectedly refused"
  status=1
elif "$WORK/port$EXE" emit "$(native_path "$free_dispatch")" "$WORK_NATIVE/lowcall_super.oracle.ll" > "$WORK/free_dispatch.out" 2> "$WORK/free_dispatch.err"; then
  echo "  block-bound free-variable dispatch: port unexpectedly accepted"
  status=1
elif ! grep -Fq 'not ported: a dispatch whose arms bind free variables from the block they share (hosted semantic/call.cr match_block_arg binds them per match from the merged block)' "$WORK/free_dispatch.err"; then
  echo "  block-bound free-variable dispatch: expected port limitation missing"
  status=1
else
  echo "  block-bound free-variable dispatch: hosted accepted; port explicitly refused"
fi
# `@type` in an `inherited` and an `included` hook run for a generic class names it `Box(T)` in hosted (exit 255).
# The port does not run either hook yet; it refuses the program by the hook's name, never expanding it wrongly.
hooks_fixture="$REPO/bench/fixtures/lowcallwait_macro_type_hooks.iyi"
hooks_message="the 'inherited' hook of Base (hosted top_level_visitor.cr run_hooks) is not ported yet"
if ! "$IYI" build --prelude empty -o "$WORK_NATIVE/macro_type_hooks.hosted$EXE" "$(native_path "$hooks_fixture")" > "$WORK/macro_type_hooks.hosted.log" 2>&1; then
  echo "  generic type name in hooks: hosted compiler unexpectedly refused"
  status=1
elif "$WORK/macro_type_hooks.hosted$EXE"; [ "$?" -ne 255 ]; then
  echo "  generic type name in hooks: the hosted program does not exit 255"
  status=1
elif "$WORK/port$EXE" emit "$(native_path "$hooks_fixture")" "$WORK_NATIVE/lowcall_super.oracle.ll" > "$WORK/macro_type_hooks.out" 2> "$WORK/macro_type_hooks.err"; then
  echo "  generic type name in hooks: port unexpectedly accepted"
  status=1
elif ! grep -Fq "$hooks_message" "$WORK/macro_type_hooks.err"; then
  echo "  generic type name in hooks: the refusal does not name the hook"
  cat "$WORK/macro_type_hooks.err"
  status=1
else
  echo "  generic type name in hooks: hosted accepted; port refused by the hook's name"
fi

# `T` read in a class method called through the bare generic name: both compilers refuse it by hosted's name.
bare_type_param_message="can't infer the type parameter T for the generic class Cell(T). Please provide it explicitly"
bare_type_param_check() {
  local driver="$1" fixture="$REPO/bench/fixtures/lowcallwait_generic_bare_type_param.iyi"
  "$driver" emit "$(native_path "$fixture")" "$WORK_NATIVE/lowcall_super.oracle.ll" > "$WORK/bare_type_param.out" 2> "$WORK/bare_type_param.err"
  local result=$?
  if port_refusal "$result" "$WORK/bare_type_param.err" && grep -Fq "$bare_type_param_message" "$WORK/bare_type_param.err"; then return 0; fi
  echo "decisive: a type parameter read through the bare generic name is not refused by name (exit $result: $(awk 'NR == 1' "$WORK/bare_type_param.err"))"
  return 1
}
bare_type_param_mutant() {
  if ! "$IYI" build -o "$WORK_NATIVE/bare_type_param_mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/bare_type_param_mut.build.log" 2>&1; then
    invalid_mutation "$WORK/bare_type_param_mut.build.log"
    return $?
  fi
  bare_type_param_check "$WORK/bare_type_param_mut$EXE"
}
if "$IYI" build --prelude empty -o "$WORK_NATIVE/bare_type_param.hosted$EXE" "$REPO_NATIVE/bench/fixtures/lowcallwait_generic_bare_type_param.iyi" > "$WORK/bare_type_param.hosted.log" 2>&1; then
  echo "  bare generic type parameter: hosted compiler unexpectedly accepted"
  status=1
elif ! grep -Fq "$bare_type_param_message" "$WORK/bare_type_param.hosted.log" || ! bare_type_param_check "$WORK/port$EXE"; then
  echo "  bare generic type parameter: the refusal is not named as hosted names it"
  cat "$WORK/bare_type_param.err" "$WORK/bare_type_param.hosted.log" 2>/dev/null | head -20
  status=1
else
  echo "  bare generic type parameter: hosted and port refuse it by the same name"
fi
prove_mutation "a type parameter read through the bare generic name is not refused" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        if vars.includes?(first) && @program.lookup_type_path?(node, @current_type).is_a?(TypeParameterType)' '        if false' -- bare_type_param_mutant || status=1

echo
echo "== 3. End to end: each fixture the port lowers identically, built natively and run"
e2e_pass=0
e2e_fail=0
if [ "$HOST_ID" != darwin-arm64 ]; then
  host_limited "lower calls: AArch64 Mach-O signature and execution require macOS arm64; $HOST_ID compares and emits Darwin-target IR"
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
      echo "  $name: the native tool refuses the port's module: $(awk 'NR==1' "$WORK/$name.native.log")"
      e2e_fail=$((e2e_fail + 1))
      continue
    fi
    if [ "$HOST_ID" != darwin-arm64 ]; then
      echo "  $name: AArch64 Mach-O emitted; native execution is host-limited"
      continue
    fi
    if [ "$(uname -s)" = Darwin ] && ! codesign -v --strict "$WORK/$name.native"; then
      echo "  $name: native signature verification failed"
      e2e_fail=$((e2e_fail + 1))
      continue
    fi
    timeout 30 "$WORK/$name.native" > "$WORK/$name.native.out" 2>&1; ns=$?
    timeout 30 "$WORK/$name$EXE" > "$WORK/$name.hosted.out" 2>&1; hs=$?
    if [ "$name" = lowcall_super ] && [ "$hs" -ne 42 ]; then
      echo "  $name: hosted status $hs, expected 42"
      e2e_fail=$((e2e_fail + 1))
      continue
    fi
    if [ "$ns" = "$hs" ] && cmp -s "$WORK/$name.native.out" "$WORK/$name.hosted.out"; then
      echo "  $name: native executable runs to the hosted result (status $hs, stdout identical)"
      e2e_pass=$((e2e_pass + 1))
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
# Array#map and its block-output type variable require the real prelude. This
# fixture must not run through the empty-prelude IR comparison above.
real_fixture_check() {
  local name="$1" fixture="$2" expected="$3" hs ns
  if ! "$IYI" build --no-debug -o "$WORK_NATIVE/$name.hosted$EXE" "$fixture" > "$WORK/$name.hosted.log" 2>&1; then
    echo "  $name: hosted build failed"
    cat "$WORK/$name.hosted.log"
    return 1
  fi
  if ! "$WORK/compile_native$EXE" "$fixture" -o "$WORK_NATIVE/$name.ir" --pipeline typed --prelude --emit ir > "$WORK/$name.native.log" 2>&1; then
    echo "  $name: typed IR emission failed"
    cat "$WORK/$name.native.log"
    return 1
  fi
  timeout 30 "$WORK/$name.hosted$EXE" > "$WORK/$name.hosted.out" 2>&1; hs=$?
  if [ "$hs" -ne 0 ] || { [ -n "$expected" ] && [ "$(< "$WORK/$name.hosted.out")" != "$expected" ]; }; then
    echo "  $name: hosted status or output differs"
    cat "$WORK/$name.hosted.out"
    return 1
  fi
  if ! "$WORK/compile_native$EXE" "$fixture" -o "$WORK_NATIVE/$name.native" --pipeline typed --prelude >> "$WORK/$name.native.log" 2>&1; then
    echo "  $name: Mach-O emission failed"
    cat "$WORK/$name.native.log"
    return 1
  fi
  if [ "$HOST_ID" != darwin-arm64 ]; then
    host_limited "$name: AArch64 Mach-O signature and execution require macOS arm64; hosted output, typed IR and Mach-O emission checked"
    return 0
  fi
  if ! codesign -v --strict "$WORK/$name.hosted$EXE" ||
     ! codesign -v --strict "$WORK/$name.native"; then
    echo "  $name: native build or signature verification failed"
    cat "$WORK/$name.native.log"
    return 1
  fi
  timeout 30 "$WORK/$name.native" > "$WORK/$name.native.out" 2>&1; ns=$?
  if [ "$ns" -ne "$hs" ] || ! cmp -s "$WORK/$name.hosted.out" "$WORK/$name.native.out"; then
    echo "  $name: hosted status $hs, native status $ns, or output differs"
    return 1
  fi
  echo "  $name: hosted and signed native output agree"
}
map_fixture="$REPO_NATIVE/bench/fixtures/lowcallrun_block_map_u.iyi"
cached_flow_fixture="$REPO_NATIVE/bench/fixtures/lowcallrun_block_cached_flow.iyi"
meta_name_fixture="$REPO_NATIVE/bench/fixtures/runtime_metaclass_name.iyi"
real_fixture_check block_map "$map_fixture" 'a-b' || status=1
real_fixture_check cached_flow "$cached_flow_fixture" "$(printf '7\n4')" || status=1
real_fixture_check meta_name "$meta_name_fixture" '' || status=1
# Compare the named macro-bearing method. The two IR printers differ only in
# signature attributes, label comments, and phi label spelling here.
meta_name_body() {
  awk '
    /^define .*IRLabel::name_text<Bool>:String/ { active=1; found=1; next }
    active && /^}/ { exit }
    active { sub(/[[:space:]]*;.*/, ""); gsub(/, label %/, ", %"); if ($0 != "") print }
    END { if (!found) exit 1 }
  ' "$1"
}
meta_target=()
meta_output="$WORK_NATIVE/meta_name_ir$EXE"
if [ "$HOST_ID" != darwin-arm64 ]; then
  meta_target=(--cross-compile --target aarch64-apple-darwin)
  meta_output="$WORK_NATIVE/meta_name_ir.o"
fi
if ! "$IYI" build ${meta_target[@]+"${meta_target[@]}"} --single-module --emit llvm-ir --no-debug -o "$meta_output" "$meta_name_fixture" > "$WORK/meta_name.ir-hosted.log" 2>&1 ||
   ! "$WORK/compile_native$EXE" "$meta_name_fixture" -o "$WORK_NATIVE/meta_name.ir-port" --pipeline typed --prelude --emit ir > "$WORK/meta_name.ir-port.log" 2>&1 ||
   ! meta_name_body "$WORK/meta_name_ir.ll" > "$WORK/meta_name.hosted.body" ||
   ! meta_name_body "$WORK/meta_name.ir-port" > "$WORK/meta_name.port.body" ||
   ! diff -u "$WORK/meta_name.hosted.body" "$WORK/meta_name.port.body"; then
  echo "  metaclass name: method IR differs from hosted"
  status=1
else
  echo "  metaclass name: macro-bearing method IR matches hosted"
fi
meta_name_mutation_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/meta_name.mutant$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/meta_name.mutant.build.log" 2>&1; then
    echo "  INVALID MUTANT: compiler did not build" >&2
    cat "$WORK/meta_name.mutant.build.log" >&2
    return 2
  fi
  if ! "$WORK/meta_name.mutant$EXE" "$meta_name_fixture" -o "$WORK_NATIVE/meta_name.mutant.ir" --pipeline typed --prelude --emit ir > "$WORK/meta_name.mutant.log" 2>&1; then
    echo '  INVALID MUTANT: typed IR emission failed'
    cat "$WORK/meta_name.mutant.log"
    return 2
  fi
  if [ "$HOST_ID" != darwin-arm64 ]; then
    meta_name_body "$WORK/meta_name.mutant.ir" > "$WORK/meta_name.mutant.body" || return 2
    cmp -s "$WORK/meta_name.port.body" "$WORK/meta_name.mutant.body"
    return $?
  fi
  if ! codesign -v --strict "$WORK/meta_name.mutant$EXE" ||
     ! "$WORK/meta_name.mutant$EXE" "$meta_name_fixture" -o "$WORK_NATIVE/meta_name.mutant.native" --pipeline typed --prelude > "$WORK/meta_name.mutant.log" 2>&1 ||
     ! codesign -v --strict "$WORK/meta_name.mutant.native"; then
    echo '  INVALID MUTANT: native build or signature failed'
    cat "$WORK/meta_name.mutant.log"
    return 2
  fi
  "$WORK/meta_name.mutant.native" > "$WORK/meta_name.mutant.out" 2>&1
  local result=$?
  if [ "$result" -eq 0 ]; then return 0; fi
  if [ "$result" -eq 1 ] && [ ! -s "$WORK/meta_name.mutant.out" ]; then return 1; fi
  echo 'INVALID: metaclass mutant did not reach the fixture assertion'
  cat "$WORK/meta_name.mutant.out"
  return 2
}
prove_mutation "metaclass macro scope uses its instance type" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  "      inst = TypeQueries.instance_type(scope).devirtualize" \
  "      inst = scope" -- meta_name_mutation_check || status=1

echo
echo "== 3a. Generic constructor inference and refusal boundaries"
for name in lowcallinfer_generic_new lowcallinfer_explicit_struct lowcallwait_generic_handwritten_new; do
  fixture="$REPO_NATIVE/bench/fixtures/$name.iyi"
  if ! "$IYI" build --prelude empty --no-debug -o "$WORK_NATIVE/$name.hosted$EXE" "$fixture" > "$WORK/$name.hosted.log" 2>&1 ||
     ! "$WORK/compile_native$EXE" "$fixture" -o "$WORK_NATIVE/$name.baseline.ir" --pipeline typed --emit ir > "$WORK/$name.native.log" 2>&1; then
    echo "  $name: hosted build or typed IR emission failed"
    cat "$WORK/$name.hosted.log" "$WORK/$name.native.log"
    status=1
    continue
  fi
  timeout 30 "$WORK/$name.hosted$EXE" > "$WORK/$name.hosted.out" 2>&1; hs=$?
  if [ "$hs" -ne 7 ]; then echo "  $name: hosted status $hs, expected 7"; status=1; continue; fi
  if ! "$WORK/compile_native$EXE" "$fixture" -o "$WORK_NATIVE/$name.native" --pipeline typed > "$WORK/$name.native.log" 2>&1; then
    echo "  $name: Mach-O emission failed"
    cat "$WORK/$name.native.log"
    status=1
    continue
  fi
  if [ "$HOST_ID" != darwin-arm64 ]; then
    host_limited "$name: AArch64 Mach-O signature and execution require macOS arm64"
    continue
  fi
  if ! codesign -v --strict "$WORK/$name.native"; then
    echo "  $name: native compilation or signature verification failed"
    cat "$WORK/$name.native.log"
    status=1
    continue
  fi
  timeout 30 "$WORK/$name.native" > "$WORK/$name.native.out" 2>&1; ns=$?
  if [ "$ns" -ne "$hs" ] || ! cmp -s "$WORK/$name.hosted.out" "$WORK/$name.native.out"; then
    echo "  $name: hosted status $hs, native status $ns, or output differs"
    status=1
  else
    echo "  $name: native and hosted status 7, stdout identical"
  fi
done
generic_wait_reason() {
  case "$1" in
    lowcallwait_generic_handwritten_make) printf "%s" "expected argument #1 to 'Maker.make' to be T, not Int32" ;;
  esac
}
for name in lowcallwait_uninferred_generic_new lowcallwait_generic_handwritten_make; do
  fixture="$REPO_NATIVE/bench/fixtures/$name.iyi"
  rm -f "$WORK/$name.native"
  if "$WORK/compile_native$EXE" "$fixture" -o "$WORK_NATIVE/$name.native" --pipeline typed --emit ir > "$WORK/$name.native.log" 2>&1 || [ -e "$WORK/$name.native" ]; then
    echo "  $name: expected refusal without an executable"
    status=1
  elif [ "$name" = lowcallwait_uninferred_generic_new ]; then
    if grep -Fq 'the receiver of new is the uninstantiated generic Hold(T).class: typing has not instantiated the owner' "$WORK/$name.native.log"; then
      echo "  $name: uninstantiated generic refused without an executable"
    else
      echo "  $name: unexpected refusal"
      status=1
    fi
  elif ! "$IYI" build --prelude empty --no-codegen "$fixture" > "$WORK/$name.hosted.log" 2>&1; then
    echo "  $name: hosted compiler unexpectedly refused"
    status=1
  elif ! grep -Fq "$(generic_wait_reason "$name")" "$WORK/$name.native.log"; then
    echo "  $name: unexpected port refusal"
    status=1
  else
    echo "  $name: hosted accepted; port refuses unbound generic T"
  fi
done
if "$IYI" build --prelude empty -o "$WORK_NATIVE/uninferred.hosted$EXE" "$REPO_NATIVE/bench/fixtures/lowcallwait_uninferred_generic_new.iyi" > "$WORK/uninferred.hosted.log" 2>&1; then
  echo "  uninferred generic: hosted compiler unexpectedly accepted"
  status=1
elif ! grep -Fq 'can'"'"'t infer `T`' "$WORK/uninferred.hosted.log" && ! grep -Fq "can't infer the type parameter T" "$WORK/uninferred.hosted.log"; then
  echo "  uninferred generic: hosted compiler refused for another reason"
  status=1
else
  echo "  uninferred generic: hosted compiler could not infer T"
fi

# Named constructor parameters use different temporary names; compare their runs.
for name in lowcallrun_named_new lowcallrun_new_default_shapes lowcallrun_new_overload_dispatch; do
  case "$name" in
    lowcallrun_named_new) want_status=35; want_output=213 ;;
    lowcallrun_new_default_shapes) want_status=63; want_output=21A3AB4CD567EF ;;
    lowcallrun_new_overload_dispatch) want_status=3; want_output="" ;;
  esac
  fixture="$REPO_NATIVE/bench/fixtures/$name.iyi"
  if ! "$IYI" build --prelude empty --no-debug -o "$WORK_NATIVE/$name.hosted$EXE" "$fixture" > "$WORK/$name.hosted.log" 2>&1 ||
     ! "$WORK/compile_native$EXE" "$fixture" -o "$WORK_NATIVE/$name.ir" --pipeline typed --emit ir > "$WORK/$name.native.log" 2>&1; then
    echo "  $name: hosted build or typed IR emission failed"
    cat "$WORK/$name.hosted.log" "$WORK/$name.native.log"
    status=1
    continue
  fi
  timeout 30 "$WORK/$name.hosted$EXE" > "$WORK/$name.hosted.out" 2>&1; hs=$?
  if [ $((hs & 255)) -ne "$want_status" ] || [ "$(< "$WORK/$name.hosted.out")" != "$want_output" ]; then
    echo "  $name: hosted status or output differs"
    status=1
    continue
  fi
  if ! "$WORK/compile_native$EXE" "$fixture" -o "$WORK_NATIVE/$name.native" --pipeline typed > "$WORK/$name.native.log" 2>&1; then
    echo "  $name: Mach-O emission failed"
    cat "$WORK/$name.native.log"
    status=1
    continue
  fi
  if [ "$HOST_ID" != darwin-arm64 ]; then
    : > "$WORK/$name.validated"
    host_limited "$name: AArch64 Mach-O signature and execution require macOS arm64"
    continue
  fi
  if ! codesign -v --strict "$WORK/$name.native"; then
    echo "  $name: native compilation or signature verification failed"
    cat "$WORK/$name.native.log"
    status=1
    continue
  fi
  timeout 30 "$WORK/$name.native" > "$WORK/$name.native.out" 2>&1; ns=$?
  if [ "$ns" -ne "$hs" ] || ! cmp -s "$WORK/$name.hosted.out" "$WORK/$name.native.out"; then
    echo "  $name: hosted/native status or output differs"
    status=1
  else
    echo "  $name: hosted and native output '$want_output', status $want_status"
    : > "$WORK/$name.validated"
  fi
done

fixture="$REPO_NATIVE/bench/fixtures/lowcallwait_super_forwarded_default.iyi"
if ! "$WORK/compile_native$EXE" "$fixture" -o "$WORK_NATIVE/super_default.ir" --pipeline typed --emit ir > "$WORK/super_default.native.log" 2>&1; then
  echo "  super forwarded default: typed IR emission failed"
  cat "$WORK/super_default.native.log"
  status=1
elif ! "$WORK/compile_native$EXE" "$fixture" -o "$WORK_NATIVE/super_default.native" --pipeline typed > "$WORK/super_default.native.log" 2>&1; then
  echo "  super forwarded default: native compilation failed"
  status=1
elif [ "$HOST_ID" != darwin-arm64 ]; then
  host_limited 'super forwarded default: AArch64 Mach-O signature and execution require macOS arm64'
elif ! codesign -v --strict "$WORK/super_default.native"; then
  echo "  super forwarded default: native signature verification failed"
  status=1
else
  timeout 30 "$WORK/super_default.native" > "$WORK/super_default.native.out" 2>&1; ns=$?
  if [ "$ns" -ne 3 ] || ! cmp -s "$WORK/super_default.run" "$WORK/super_default.native.out"; then
    echo "  super forwarded default: native status $ns or output differs"
    status=1
  else
    echo "  super forwarded default: native matches hosted status 3"
  fi
fi

constructor_allocation_ir_check() {
  [ -n "$PY" ] || { echo 'INVALID: Python is required for the allocation IR check'; return 2; }
  "$PY" - "$(native_path "$1")" "$(native_path "$2")" <<'PY'
import re
import sys

ssa = r'%[-A-Za-z0-9$._]+'
alloc_re = re.compile(r'^\s*(' + ssa + r')\s*=\s*call\b.*\bptr\b.*@malloc\(')
load_re = re.compile(r'^\s*(' + ssa + r')\s*=\s*load\s+ptr\s*,\s*ptr\s+(' + ssa + r')(?:,|\s*$)')
store_re = re.compile(r'^\s*store\s+ptr\s+(' + ssa + r')\s*,\s*ptr\s+' + ssa + r'(?:,|\s*$)')

def allocation_flow(path):
    with open(path, encoding="utf-8") as source:
        lines = source.read().splitlines()
    flows = []
    active = False
    allocations = set()
    loads = {}
    stores = set()
    for line in lines:
        if line.startswith("define "):
            active = "Box(" in line and "::new" in line
            allocations, loads, stores = set(), {}, set()
        elif active and line == "}":
            for allocated in allocations:
                indirect = any(origin == allocated and loaded in stores for loaded, origin in loads.items())
                flows.append((allocated in stores, indirect))
            active = False
        elif active:
            alloc = alloc_re.match(line)
            if alloc and "Box(" in line:
                allocations.add(alloc.group(1))
            load = load_re.match(line)
            if load:
                loads[load.group(1)] = load.group(2)
            store = store_re.match(line)
            if store:
                stores.add(store.group(1))
    return flows

try:
    baseline = allocation_flow(sys.argv[1])
    mutant = allocation_flow(sys.argv[2])
except (OSError, UnicodeError) as error:
    print("INVALID: cannot inspect allocation IR:", error)
    sys.exit(2)
if not baseline or not all(direct and not indirect for direct, indirect in baseline):
    print("INVALID: baseline Box constructor does not store its allocated pointer directly")
    sys.exit(2)
if any(indirect and not direct for direct, indirect in mutant):
    print("decisive: Box constructor loads from its allocation before storing the result")
    sys.exit(1)
if mutant and all(direct and not indirect for direct, indirect in mutant):
    sys.exit(0)
print("INVALID: mutant Box constructor has no expected allocation flow")
sys.exit(2)
PY
}

# A mutant that cannot build is invalid, not a caught regression. The marker
# crosses the mutation helper's subprocess boundary and makes that case red.
generic_constructor_check() {
  local name fixture result
  if ! "$IYI" build -o "$WORK_NATIVE/constructor.check.tool$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/constructor.check.build.log" 2>&1; then
    echo "INVALID MUTANT: constructor compiler did not build"
    cat "$WORK/constructor.check.build.log"
    return 2
  fi
  for name in lowcallinfer_generic_new lowcallinfer_explicit_struct lowcallwait_generic_handwritten_new; do
    fixture="$REPO_NATIVE/bench/fixtures/$name.iyi"
    result=0
    "$WORK/constructor.check.tool$EXE" "$fixture" -o "$WORK_NATIVE/constructor.check.ir" --pipeline typed --emit ir > "$WORK/constructor.check.log" 2>"$WORK/constructor.check.err" || result=$?
    if [ "$result" -ne 0 ]; then
      if [ "${CONSTRUCTOR_REFUSAL:-}" = inferred ] && [ "$name" = lowcallinfer_generic_new ] &&
         [ -f "$WORK/constructor.baseline" ] &&
         expected_refusal "$result" "$WORK/constructor.check.err" src/compiler/lower/pending.iyi '^lower: visit\(the receiver of new is the uninstantiated generic Cell\(T\)\.class: typing has not instantiated the owner\) \(hosted codegen\.cr\) is not ported yet$'; then
        echo "decisive: $name: $(refusal_note "$result" "$WORK/constructor.check.err")"
        return 1
      fi
      echo "INVALID MUTANT: constructor $name did not emit IR"
      cat "$WORK/constructor.check.log" "$WORK/constructor.check.err"
      return 2
    fi
    if [ "${CONSTRUCTOR_REFUSAL:-}" = class-load ] && [ "$name" = lowcallinfer_generic_new ]; then
      if [ ! -f "$WORK/constructor.baseline" ]; then
        echo 'INVALID: class-allocation mutation has no passing baseline'
        return 2
      fi
      constructor_allocation_ir_check "$WORK/$name.baseline.ir" "$WORK/constructor.check.ir"
      result=$?
      if [ "$result" -ne 0 ]; then return "$result"; fi
    fi
    if ! "$WORK/constructor.check.tool$EXE" "$fixture" -o "$WORK_NATIVE/constructor.check.exe" --pipeline typed > "$WORK/constructor.check.log" 2>&1; then
      echo "INVALID MUTANT: constructor $name did not emit Mach-O"
      cat "$WORK/constructor.check.log"
      return 2
    fi
    if [ "$HOST_ID" != darwin-arm64 ]; then
      cmp -s "$WORK/$name.baseline.ir" "$WORK/constructor.check.ir" || return 1
      continue
    fi
    if ! codesign -v --strict "$WORK/constructor.check.exe"; then
      echo "INVALID MUTANT: constructor $name did not link or sign"
      cat "$WORK/constructor.check.log"
      return 2
    fi
    run_fixture_status "$WORK/constructor.check.exe" "$WORK/constructor.check.out" "$WORK/constructor.check.status" || return 2
    result="$(< "$WORK/constructor.check.status")"
    [ "$result" -eq 7 ] && cmp -s "$WORK/constructor.check.out" "$WORK/$name.hosted.out" || return 1
  done
  for name in lowcallwait_generic_handwritten_make; do
    fixture="$REPO_NATIVE/bench/fixtures/$name.iyi"
    rm -f "$WORK/constructor.check.ir"
    "$WORK/constructor.check.tool$EXE" "$fixture" -o "$WORK_NATIVE/constructor.check.ir" --pipeline typed --emit ir > "$WORK/constructor.check.log" 2>&1
    result=$?
    if [ "$result" -eq 0 ] && [ -s "$WORK/constructor.check.ir" ]; then return 1; fi
    if [ "$result" -ne 1 ] || [ -e "$WORK/constructor.check.ir" ] || ! grep -Fq "$(generic_wait_reason "$name")" "$WORK/constructor.check.log"; then
      echo "INVALID MUTANT: $name did not reach its named refusal"
      cat "$WORK/constructor.check.log"
      return 2
    fi
  done
}

constructor_prove() {
  rm -f "$WORK/constructor.invalid"
  prove_mutation "$@" -- generic_constructor_check
  local result=$?
  if [ -e "$WORK/constructor.invalid" ]; then
    echo "  INVALID MUTANT: compiler did not build (see $WORK/constructor.check.build.log)"
    return 1
  fi
  return "$result"
}

rm -f "$WORK/constructor.invalid"
if generic_constructor_check && [ ! -e "$WORK/constructor.invalid" ]; then
  echo "  constructor mutation baseline passed"
  : > "$WORK/constructor.baseline"
  constructor_prove "non-constructor methods infer class variables" "$REPO/src/compiler/semantic/match.iyi" \
    '    return nil unless definition.name == "new"' '    nil' || status=1
  CONSTRUCTOR_REFUSAL=inferred constructor_prove "lowering ignores the inferred receiver" "$REPO/src/compiler/lower/call.iyi" \
    '  if recorded = low.analysed.call_receiver?(node)' \
    '  if recorded = (node.obj.nil? ? low.analysed.call_receiver?(node) : nil)' || status=1
  # Leaving a struct address is indistinguishable in the exercised callers:
  # their stores and returns load it. Force the opposite classification instead.
  CONSTRUCTOR_REFUSAL=class-load constructor_prove "class allocation is loaded as a struct" "$REPO/src/compiler/lower/primitives.iyi" \
    '  if passed_by_value?(allocated_type)' '  if true' || status=1
else
  echo "  constructor mutation baseline failed or did not build"
  status=1
fi

echo
echo "== 3b. A recursive call targets the instance still being typed"
if [ -x "$WORK/compile_native$EXE" ]; then
  for fixture in "$REPO"/bench/fixtures/sem_bodies_recursion_mutual.iyi "$REPO"/bench/fixtures/sem_bodies_recursion_state.iyi "$REPO"/bench/fixtures/sem_bodies_recursive_helper.iyi; do
    name="$(basename "$fixture" .iyi)"
    "$WORK/compile_native$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/$name.probe.exe$EXE" --pipeline typed --probe-phase --keep-going > "$WORK/$name.probe" 2>&1
    probe_status=$?
    if [ "$probe_status" -gt 1 ]; then
      echo "  $name: invalid probe exit $probe_status"
      cat "$WORK/$name.probe"
      status=1
      continue
    fi
    if grep -E 'untyped instantiated parameter|no type for the call' "$WORK/$name.probe"; then
      echo "  $name: a cycle call targets an untyped clone"
      status=1
    elif ! awk '/^table: .* defs-lowered-clean=/ { found = 1 } END { exit !found }' "$WORK/$name.probe"; then
      echo "  $name: probe produced no lowering table"
      status=1
    else
      echo "  $name: every probe root lowered without a missing call target"
    fi
  done
else
  echo "  recursion probe skipped: the native tool did not build"
  status=1
fi

echo
echo "== 3c. Top-level imports and inherited names across units"
unit_fixture="$REPO_NATIVE/bench/fixtures/inherited_unit_name/main.iyi"
if [ -x "$WORK/compile_native$EXE" ] &&
   "$IYI" build --prelude empty --no-debug -o "$WORK_NATIVE/unit_name.hosted$EXE" "$unit_fixture" > "$WORK/unit_name.hosted.log" 2>&1 &&
   "$WORK/compile_native$EXE" "$unit_fixture" -o "$WORK_NATIVE/unit_name.ir" --pipeline typed --emit ir > "$WORK/unit_name.native.log" 2>&1 &&
   "$WORK/compile_native$EXE" "$unit_fixture" -o "$WORK_NATIVE/unit_name.native" --pipeline typed >> "$WORK/unit_name.native.log" 2>&1; then
  timeout 30 "$WORK/unit_name.hosted$EXE" > "$WORK/unit_name.hosted.out" 2>&1; hs=$?
  if [ "$hs" -ne 7 ]; then
    echo "  FAIL: inherited unit name hosted status $hs, expected 7"
    status=1
  elif [ "$HOST_ID" != darwin-arm64 ]; then
    host_limited 'inherited unit name: AArch64 Mach-O signature and execution require macOS arm64'
  elif ! codesign -v --strict "$WORK/unit_name.native"; then
    echo "  FAIL: inherited unit name native build or signature verification failed"
    cat "$WORK/unit_name.native.log"
    status=1
  else
    timeout 30 "$WORK/unit_name.native" > "$WORK/unit_name.native.out" 2>&1; ns=$?
    if [ "$ns" -eq "$hs" ] && cmp -s "$WORK/unit_name.hosted.out" "$WORK/unit_name.native.out"; then
      echo "  inherited unit name: native executable runs to the hosted result (status 7, stdout identical)"
    else
      echo "  FAIL: inherited unit name: native status $ns, hosted $hs"
      status=1
    fi
  fi
else
  echo "  FAIL: inherited unit name: hosted build or typed IR emission failed"
  for log in "$WORK/unit_name.hosted.log" "$WORK/unit_name.native.log"; do
    if [ -f "$log" ]; then cat "$log"; fi
  done
  status=1
fi

echo
echo "== 4. Mutation proofs: the gate must catch each patch to the ported code"

prove_mutation "a generated new evaluates defaults before allocating" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if new_expansion?(node, definition)' \
  '    if false' -- lower_calls_check || status=1
prove_mutation "a forwarded initialize loses its definition location" "$REPO/src/compiler/semantic/new.iyi" \
  '    init.at(anchor)' '    anchor' -- lower_calls_check || status=1
# Hosted Type#restrict(Union): each alternative of a union restriction restricts the argument by itself. Looked up
# as one type, `UnionSelMod | UnionSelUnres` is UnionSelTy+ again and takes UnionSelOther away from its own overload
# (lowcall_union_restriction_overload exits 111 where hosted exits 112).
prove_mutation "a union restriction restricts the argument per alternative" "$REPO/src/compiler/semantic/match.iyi" \
  '        if written.is_a?(Union)' \
  '        if false' -- lower_calls_check || status=1
# Hosted resolves an alias of a union merged: `AliasRedefAB` is AliasRedefTy+, as strict as AliasRedefC both ways
# (VirtualType#restriction_of?), so the later def replaces the earlier. Placed only by the declaration pass, before
# the alias resolves merged, both stay and AliasRedefC keeps its own overload (lowcall_alias_union_redefine exits
# 112 where hosted exits 111). The calls driver lowers this fixture to hosted's module either way, so the proof reads
# the typed pipeline of compile_native: each call site of each function in its IR (callee and arguments) must be
# hosted's. Hosted folds the three calls to `exit(i32 111)`; the mutant calls a `~match` and exits with a value.
# Both IRs are for the Darwin target on every host, so the proof holds on Linux too. The two order their functions
# differently (the port writes `main` last), so the sites are compared sorted.
call_sites() {
  awk '
    /^define / {
      fn = substr($0, index($0, "@"))
      if (substr(fn, 2, 1) == "\"") fn = substr(fn, 1, index(substr(fn, 3), "\"") + 2)
      else sub(/\(.*$/, "", fn)
      next
    }
    /^}/ { fn = ""; next }
    fn != "" && (/ call / || / invoke /) { site = substr($0, index($0, " @") + 1); sub(/ #[0-9]+$/, "", site); print fn " " site }
  ' "$1" | LC_ALL=C sort
}
alias_union_sites() {
  "$1" "$REPO_NATIVE/bench/fixtures/lowcall_alias_union_redefine.iyi" -o "$WORK_NATIVE/alias_union.ir" --pipeline typed --emit ir > "$WORK/alias_union.log" 2>&1 &&
    call_sites "$WORK/alias_union.ir" > "$WORK/alias_union.sites"
}
alias_union_differs() {
  if cmp -s "$WORK/lowcall_alias_union_redefine.hosted.sites" "$WORK/alias_union.sites"; then return 1; fi
  echo "decisive: lowcall_alias_union_redefine: a call site differs from hosted's: $(diff "$WORK/lowcall_alias_union_redefine.hosted.sites" "$WORK/alias_union.sites" | awk '/^[<>]/ { print; exit }')"
}
alias_union_check() {
  [ -f "$WORK/alias_union.validated" ] || { echo 'INVALID: the alias-union fixture has no passing baseline'; return 2; }
  if ! "$IYI" build -o "$WORK_NATIVE/alias_union.tool$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/alias_union.build.log" 2>&1; then
    invalid_mutation "$WORK/alias_union.build.log"
    return $?
  fi
  if ! alias_union_sites "$WORK/alias_union.tool$EXE"; then
    echo 'INVALID MUTANT: the alias-union fixture emitted no typed IR'
    cat "$WORK/alias_union.log"
    return 2
  fi
  alias_union_differs && return 1
  return 0
}
call_sites "$WORK/lowcall_alias_union_redefine.oracle.ll" > "$WORK/lowcall_alias_union_redefine.hosted.sites"
if ! grep -Fq '@exit(i32 111)' "$WORK/lowcall_alias_union_redefine.hosted.sites"; then
  echo "  FAIL: alias of a union: hosted's module does not exit 111 from its call sites"
  status=1
elif ! alias_union_sites "$WORK/compile_native$EXE"; then
  echo "  FAIL: alias of a union: typed IR emission failed"
  cat "$WORK/alias_union.log"
  status=1
elif alias_union_differs; then
  echo "  FAIL: alias of a union: the port's typed IR differs from hosted's call sites"
  status=1
else
  echo "  alias of a union: each call site in the port's typed IR is hosted's ($(wc -l < "$WORK/alias_union.sites" | tr -d ' ') sites)"
  : > "$WORK/alias_union.validated"
fi
prove_mutation "a def restricted by an alias of a union keeps its declaration-pass place" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    @alias_placed_owners.each_with_index { |owner, i| owner.place_again(@alias_placed_names[i]) }' \
  '    nil' -- alias_union_check || status=1
# The old naming in the bodies pass: a constant's macro value in a generic body named its type without the type
# variables (lowcall_macro_type_class_body, _module_body, _splat_body), and a site among the top level's code named
# no type at all where hosted names `<Program>` (lowcall_macro_type_top_level).
prove_mutation_all "a generic body's constant names its type without type variables" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    "#{full_name}(#{printed.join(", ")})"' \
  "    full_name" -- lower_calls_check || status=1
prove_mutation "a site among the top level's code names no type" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  "    @current_type.macro_scope_name" \
  '    ""' -- lower_calls_check || status=1
# A def's body is inlined at its call as hosted when cleanup turns it into a literal or nothing (it replaces a
# macro site or macro call by its expansion and a lone expression by itself before try_inline_call). In
# lowcall_macro_type_top_level each rule leaves a def with a function hosted does not make: a macro call's expansion is
# read by the same rules (`thirty_two` expands to a parenthesized literal, a lone expression in a sequence).
prove_mutation "a def whose body is one literal in a sequence is called, not inlined" "$REPO/src/compiler/lower/call.iyi" \
  "    elsif body.is_a?(Expressions) && body.as(Expressions).expressions.size == 1" \
  "    elsif false" -- lower_calls_check || status=1
prove_mutation "a def whose macro site expands to nothing or a verbatim literal is called, not inlined" "$REPO/src/compiler/lower/call.iyi" \
  "      return body if expanded.nil?" \
  "      return body" -- lower_calls_check || status=1
prove_mutation "a def whose body is a macro call expanding to a literal is called, not inlined" "$REPO/src/compiler/lower/call.iyi" \
  "      body = expanded_call.as(ASTNode)" \
  "      return body" -- lower_calls_check || status=1

# The spelling rules. A target's rule is proved through the cross-target comparison of section 2w, which a Linux or
# macOS run makes too; a host's through the driver's `spelling` mode, which gives the host as an argument.
cross_calls_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/cross_mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/cross_mut.build.log" 2>&1; then
    invalid_mutation "$WORK/cross_mut.build.log"
    return $?
  fi
  # shellcheck disable=SC2086
  cross_target_fixtures "$WORK/cross_mut$EXE" cross_calls_text 1 $cross_few
}
spelling_check() {
  local message="$1" result=0
  if ! "$IYI" build -o "$WORK_NATIVE/cross_mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/cross_mut.build.log" 2>&1; then
    invalid_mutation "$WORK/cross_mut.build.log"
    return $?
  fi
  "$WORK/cross_mut$EXE" spelling > "$WORK/spelling.mut.out" 2>&1 || result=$?
  if [ "$result" -eq 0 ]; then return 0; fi
  if [ "$result" -eq 1 ] && grep -Fq "iyi: panic: $message" "$WORK/spelling.mut.out"; then return 1; fi
  echo "INVALID: the spelling check did not reach its expected assertion"
  cat "$WORK/spelling.mut.out"
  return 2
}
prove_mutation "an MSVC target's symbols are not escaped" "$REPO/src/compiler/lower/fun.iyi" \
  '  return name unless target.msvc?' '  return name if target.msvc? || true' -- cross_calls_check || status=1
prove_mutation "an MSVC target's program entry carries no personality" "$REPO/src/compiler/lower/lower.iyi" \
  'fn.personality = windows_personality_fun(low) if m.target.msvc?' 'fn.personality = windows_personality_fun(low) if m.target.darwin?' -- cross_calls_check || status=1
prove_mutation "a Windows target's functions carry probe-stack" "$REPO/src/compiler/lower/fun.iyi" \
  '!(triple.includes?("windows") || triple.includes?("win32") || triple.starts_with?("wasm32"))' '!triple.starts_with?("wasm32")' -- cross_calls_check || status=1
prove_mutation "a Windows host keeps / in a file's name" "$REPO/src/compiler/lower/helpers.iyi" \
  '  return filename unless windows && filename.includes?("/")' '  return filename if windows || true' -- spelling_check "Windows host spells a file C:/w/iyi/bench/fixtures/a.iyi" || status=1
prove_mutation "a Windows host does not take \\ as a separator" "$REPO/src/compiler/foundation/working_dir.iyi" \
  ' || (windows && rest.starts_with?("\\"))' '' -- spelling_check "Windows host's relative file is C:\\w\\iyi\\bench\\fixtures\\a.iyi" || status=1

overload_dispatch_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/overload.check.tool$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/overload.check.build.log" 2>&1; then
    invalid_mutation "$WORK/overload.check.build.log"
    return 2
  fi
  local result=0
  [ -f "$WORK/lowcallrun_new_overload_dispatch.validated" ] || { echo 'INVALID: overload fixture has no passing baseline'; return 2; }
  "$WORK/overload.check.tool$EXE" "$REPO_NATIVE/bench/fixtures/lowcallrun_new_overload_dispatch.iyi" -o "$WORK_NATIVE/overload.check.ir" --pipeline typed --emit ir > "$WORK/overload.check.log" 2>"$WORK/overload.check.err" || result=$?
  if [ "$result" -ne 0 ]; then
    if expected_refusal "$result" "$WORK/overload.check.err" src/compiler/lower/pending.iyi '^lower: visit\(downcast String to Int32 \(hosted cast\.cr downcast_distinct, not ported\)\) \(hosted codegen\.cr\) is not ported yet$'; then
      echo "decisive: overload dispatch: $(refusal_note "$result" "$WORK/overload.check.err")"
      return 1
    fi
    echo 'INVALID MUTANT: overload fixture did not emit IR'
    cat "$WORK/overload.check.log" "$WORK/overload.check.err"
    return 2
  fi
  if [ "$HOST_ID" != darwin-arm64 ]; then
    cmp -s "$WORK/lowcallrun_new_overload_dispatch.ir" "$WORK/overload.check.ir"
    return $?
  fi
  if ! "$WORK/overload.check.tool$EXE" "$REPO_NATIVE/bench/fixtures/lowcallrun_new_overload_dispatch.iyi" -o "$WORK_NATIVE/overload.check.exe" --pipeline typed > "$WORK/overload.check.log" 2>&1 ||
     ! codesign -v --strict "$WORK/overload.check.exe" > "$WORK/overload.signature.log" 2>&1; then
    echo 'INVALID MUTANT: overload fixture did not link or sign'
    cat "$WORK/overload.check.log" "$WORK/overload.signature.log"
    return 2
  fi
  local result
  run_fixture_status "$WORK/overload.check.exe" "$WORK/overload.check.out" "$WORK/overload.check.status" || return 2
  result="$(< "$WORK/overload.check.status")"
  [ "$result" -eq 3 ] && [ ! -s "$WORK/overload.check.out" ]
}
prove_mutation "constructor overload wrappers share a typing frame" "$REPO/src/compiler/semantic/new.iyi" \
  '    return restriction.clone' '    return nil' -- overload_dispatch_check || status=1
cleanup_probe_ok() {
  if ! "$IYI" build -o "$WORK_NATIVE/cleanup_probe$EXE" "$REPO_NATIVE/bench/selfhost_probe_cleanup.iyi" > "$WORK/cleanup_probe.build.log" 2>&1; then
    echo "INVALID MUTANT: cleanup probe failed to build" >&2
    cat "$WORK/cleanup_probe.build.log" >&2
    return 2
  fi
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/cleanup_probe$EXE"; then return 2; fi
  "$WORK/cleanup_probe$EXE" > "$WORK/cleanup_probe.out" 2>&1
  local result=$?
  if [ "$result" -eq 0 ]; then return 0; fi
  if [ "$result" -eq 1 ] &&
     grep -Fxq 'iyi: panic: wrong survivors' "$WORK/cleanup_probe.out" &&
     tr '\\' '/' < "$WORK/cleanup_probe.out" | grep -Fq 'bench/selfhost_probe_cleanup.iyi:17'; then return 1; fi
  echo 'INVALID: cleanup probe failed outside its expected assertion'
  cat "$WORK/cleanup_probe.out"
  return 2
}
if cleanup_probe_ok; then
  prove_mutation "failed probe cleanup removes prior functions" "$REPO/src/compiler/lower/fun.iyi" \
    '    added << fn unless prior.includes?(fn.name)' '    added << fn' -- cleanup_probe_ok || status=1
else
  echo "  FAIL: cleanup probe baseline failed"
  status=1
fi

cat > "$WORK/recursive-inferred-probe.iyi" <<'IYI'
import bench/lib/lower_gate::{analyse}
import compiler/syntax/ast::{Call}
import compiler/syntax/visitor::{Visitor}

class InferredCallWalk < Visitor
  getter calls : Array(Call)
  def initialize
    @calls = [] of Call
  end
  def visit(node : Call) : Bool
    @calls << node
    true
  end
end

fixture = Program.args[0]
analysis = analyse(File.read(fixture), fixture, true)
walk = InferredCallWalk.new
analysis.visitor.typed_instances.each do |instance|
  instance.definition.accept(walk) if instance.definition.name == "recursive_inferred_count"
end
walk.calls.each do |call|
  next unless call.name == "&+"
  if loc = call.location
    next unless loc.line_number == 10
    if type = analysis.visitor.type_of?(call)
      puts "INFERRED-ADD type=#{type.full_name}"
    else
      puts "INFERRED-ADD type=missing"
    end
  end
end
IYI
recursive_inferred_check() {
  if ! IYI_PATH="$PROBE_IYI_PATH" "$IYI" build -o "$WORK_NATIVE/recursive-mut$EXE" "$WORK_NATIVE/recursive-inferred-probe.iyi" > "$WORK/recursive-mut.build.log" 2>&1; then
    invalid_mutation "$WORK/recursive-mut.build.log"
    return 2
  fi
  if ! "$WORK/recursive-mut$EXE" "$REPO_NATIVE/bench/fixtures/lowcall_recursive_inferred.iyi" > "$WORK/recursive-mut.out" 2>"$WORK/recursive-mut.err"; then
    echo 'INVALID: recursive-inference semantic probe failed'
    cat "$WORK/recursive-mut.out" "$WORK/recursive-mut.err"
    return 2
  fi
  if grep -Fxq 'INFERRED-ADD type=Int32' "$WORK/recursive-mut.out" &&
     ! grep -Fxq 'INFERRED-ADD type=missing' "$WORK/recursive-mut.out"; then return 0; fi
  if [ -f "$WORK/recursive-inferred.baseline" ] && grep -Fxq 'INFERRED-ADD type=missing' "$WORK/recursive-mut.out"; then
    echo 'decisive: recursive_inferred_count line 10 has no inferred addition type'
    return 1
  fi
  echo 'INVALID: recursive-inference probe did not identify the expected addition'
  cat "$WORK/recursive-mut.out"
  return 2
}
if recursive_inferred_check; then
  : > "$WORK/recursive-inferred.baseline"
  prove_mutation "an inferred recursive body is not retyped" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    if recursive_frame.cyclic' '    if false && recursive_frame.cyclic' -- recursive_inferred_check || status=1
else
  echo 'FAIL: recursive-inference semantic baseline did not type the addition'
  status=1
fi

underscore_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/underscore-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/underscore-mut.build.log" 2>&1; then
    invalid_mutation "$WORK/underscore-mut.build.log"
    return $?
  fi
  local result=0
  "$WORK/underscore-mut$EXE" lower "$REPO_NATIVE/bench/fixtures/lowdecl_multi_assign_underscore.iyi" "$WORK_NATIVE/lowdecl_multi_assign_underscore.oracle.ll" > "$WORK/underscore-mut.out" 2>"$WORK/underscore-mut.err" || result=$?
  if [ "$result" -ne 0 ]; then
    if [ -f "$WORK/underscore.baseline" ] && expected_refusal "$result" "$WORK/underscore-mut.err" src/compiler/lower/pending.iyi '^lower: visit\(Assign to a target that is not a variable\) \(hosted codegen\.cr\) is not ported yet$'; then
      echo "decisive: $(refusal_note "$result" "$WORK/underscore-mut.err")"
      return 1
    fi
    echo 'INVALID: underscore fixture failed outside the expected refusal'
    cat "$WORK/underscore-mut.out" "$WORK/underscore-mut.err"
    return 2
  fi
  summary_check "$WORK/underscore-mut.out"
}
if underscore_check; then
  : > "$WORK/underscore.baseline"
  prove_mutation "underscore assignment is refused" "$REPO/src/compiler/lower/lower.iyi" \
    '  if node.target.is_a?(Underscore)' '  if false && node.target.is_a?(Underscore)' -- underscore_check || status=1
else
  echo 'FAIL: underscore assignment baseline differs'
  status=1
fi

block_decl_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/block-decl-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/block-decl-mut.build.log" 2>&1; then
    invalid_mutation "$WORK/block-decl-mut.build.log"
    return $?
  fi
  for name in lowdecl_typedecl_block lowdecl_typedecl_block_widen lowdecl_typedecl_block_nested lowdecl_typedecl_block_later_nil lowdecl_typedecl_reference; do
    calls_run_lower "$WORK/block-decl-mut$EXE" "$name" "$WORK/block-decl-mut.out" "$WORK/block-decl-mut.err" src/compiler/semantic/main_visitor.iyi "^argument 'status' of 'LibC#exit' must be Int32, not \\(Int32 \\| Nil\\)$" || return $?
    summary_check "$WORK/block-decl-mut.out" || return $?
  done
}
prove_mutation "a typed local keeps its initializer's storage type" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        stored = proc_compatible ? decl_type : val_type' \
  '        stored = decl_type' -- block_decl_check || status=1

block_storage_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/block-storage-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/block-storage-mut.build.log" 2>&1; then
    invalid_mutation "$WORK/block-storage-mut.build.log"
    return $?
  fi
  calls_run_lower "$WORK/block-storage-mut$EXE" lowdecl_block_branch_storage "$WORK/block-storage-mut.out" "$WORK/block-storage-mut.err" src/compiler/lower/pending.iyi '^lower: visit\(assign First to Int32 \(hosted assign_distinct, not ported\)\) \(hosted codegen\.cr\) is not ported yet$' || return $?
  summary_check "$WORK/block-storage-mut.out"
}
prove_mutation "block locals retain only the first assignment type" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      unions[name] = @program.type_merge(previous, type)' \
  '      unions[name] = previous' -- block_storage_check || status=1

block_loop_rw_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/block-loop-rw-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/block-loop-rw-mut.build.log" 2>&1; then
    invalid_mutation "$WORK/block-loop-rw-mut.build.log"
    return $?
  fi
  "$WORK/block-loop-rw-mut$EXE" lower "$REPO_NATIVE/bench/fixtures/lowcall_block_nilable_rw.iyi" "$WORK_NATIVE/lowcall_block_nilable_rw.oracle.ll" > "$WORK/block-loop-rw-mut.out" 2>"$WORK/block-loop-rw-mut.err" || { cat "$WORK/block-loop-rw-mut.err"; return 2; }
  summary_check "$WORK/block-loop-rw-mut.out"
}
prove_mutation "a loop yield sees only the first block invocation" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    while revisit && (ctx = callee_context_vars)' '    while false && revisit && (ctx = callee_context_vars)' -- block_loop_rw_check || status=1

block_branch_rw_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/block-branch-rw-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/block-branch-rw-mut.build.log" 2>&1; then
    invalid_mutation "$WORK/block-branch-rw-mut.build.log"
    return $?
  fi
  "$WORK/block-branch-rw-mut$EXE" lower "$REPO_NATIVE/bench/fixtures/lowcall_block_branch_nilable_rw.iyi" "$WORK_NATIVE/lowcall_block_branch_nilable_rw.oracle.ll" > "$WORK/block-branch-rw-mut.out" 2>"$WORK/block-branch-rw-mut.err" || { cat "$WORK/block-branch-rw-mut.err"; return 2; }
  summary_check "$WORK/block-branch-rw-mut.out"
}
prove_mutation "one yield overwrites another yield's entry flow" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          ctx[k] = @program.type_merge(ctx[k], new_v)' '          ctx[k] = new_v' -- block_branch_rw_check || status=1

block_lexical_locals_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/block-lexical-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/block-lexical-mut.build.log" 2>&1; then
    invalid_mutation "$WORK/block-lexical-mut.build.log"
    return $?
  fi
  calls_run_lower "$WORK/block-lexical-mut$EXE" lowcall_block_lexical_locals "$WORK/block-lexical-mut.out" "$WORK/block-lexical-mut.err" src/compiler/lower/pending.iyi "${1:-}" || return $?
  summary_check "$WORK/block-lexical-mut.out"
}
prove_mutation "a block inherits later caller locals" "$REPO/src/compiler/lower/call.iyi" \
  '      block_vars[name] = var if name == "self" || name == "%scope" || writer_vars.has_key?(name)' \
  '      block_vars[name] = var' -- block_lexical_locals_check '^lower: visit\(assign Int32 to Bool \(hosted assign_distinct, not ported\)\) \(hosted codegen\.cr\) is not ported yet$' || status=1
cat > "$WORK/writer-owner-probe.iyi" <<'IYI'
import bench/lib/lower_gate::{analyse}
import compiler/syntax/ast::{Block}
import compiler/syntax/visitor::{Visitor}

class WriterBlockWalk < Visitor
  getter blocks : Array(Block)
  def initialize
    @blocks = [] of Block
  end
  def visit(node : Block) : Bool
    @blocks << node
    true
  end
end

fixture = Program.args[0]
analysis = analyse(File.read(fixture), fixture, true)
walk = WriterBlockWalk.new
analysis.root.accept(walk)
walk.blocks.each do |block|
  if loc = block.location
    if loc.line_number == 86
      puts "WRITER-OWNER=#{analysis.visitor.block_owners[block]?.nil? ? "missing" : "present"}"
    end
  end
end
IYI
writer_owner_check() {
  if ! IYI_PATH="$PROBE_IYI_PATH" "$IYI" build -o "$WORK_NATIVE/writer-owner$EXE" "$WORK_NATIVE/writer-owner-probe.iyi" > "$WORK/writer-owner.build.log" 2>&1; then
    echo 'INVALID: writer-owner semantic probe did not build'
    cat "$WORK/writer-owner.build.log"
    return 2
  fi
  if ! "$WORK/writer-owner$EXE" "$REPO_NATIVE/bench/fixtures/lowcall_block_lexical_locals.iyi" > "$WORK/writer-owner.out" 2>"$WORK/writer-owner.err"; then
    echo 'INVALID: writer-owner semantic probe failed'
    cat "$WORK/writer-owner.out" "$WORK/writer-owner.err"
    return 2
  fi
  if grep -Fxq 'WRITER-OWNER=present' "$WORK/writer-owner.out" &&
     ! grep -Fxq 'WRITER-OWNER=missing' "$WORK/writer-owner.out"; then return 0; fi
  if [ -f "$WORK/writer-owner.baseline" ] && grep -Fxq 'WRITER-OWNER=missing' "$WORK/writer-owner.out"; then
    echo 'decisive: via_fun block at line 86 lost its writer ownership'
    return 1
  fi
  echo 'INVALID: writer-owner probe did not find the expected block'
  cat "$WORK/writer-owner.out"
  return 2
}
if writer_owner_check; then
  : > "$WORK/writer-owner.baseline"
  prove_mutation "a fun visitor loses block writer ownership" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    inner.block_owners = @block_owners' \
    '    inner.block_owners = NodeMap(BlockOwner).new' -- writer_owner_check || status=1
else
  echo 'FAIL: via_fun block writer ownership baseline was not recorded'
  status=1
fi

block_nested_storage_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/block-nested-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/block-nested-mut.build.log" 2>&1; then
    invalid_mutation "$WORK/block-nested-mut.build.log"
    return $?
  fi
  calls_run_lower "$WORK/block-nested-mut$EXE" lowcall_block_nested_local_writes "$WORK/block-nested-mut.out" "$WORK/block-nested-mut.err" src/compiler/lower/pending.iyi '^lower: visit\(assign \(Answer\+ \| Nil\) to Nil \(union into a non-mixed target, hosted assign_distinct\)\) \(hosted codegen\.cr\) is not ported yet$' || return $?
  summary_check "$WORK/block-nested-mut.out"
}
prove_mutation "a block local misses its nested blocks' writes" "$REPO/src/compiler/lower/call.iyi" \
  '        storage = low.analysed.program.type_merge(storage, written)' \
  '        storage = t.nil? ? low.analysed.program.nil_type : t.as(Type)' -- block_nested_storage_check || status=1
prove_mutation "a nested block writes into its yielding def's storage" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      @var_unions = owner.local_storage.unions' \
  '      @var_unions = callee_var_unions' -- block_nested_storage_check || status=1

block_cache_check() {
  local name="$1"
  if ! "$IYI" build -o "$WORK_NATIVE/block-cache-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/block-cache-mut.build.log" 2>&1; then
    invalid_mutation "$WORK/block-cache-mut.build.log"
    return $?
  fi
  calls_run_lower "$WORK/block-cache-mut$EXE" "$name" "$WORK/block-cache-mut.out" "$WORK/block-cache-mut.err" src/compiler/lower/pending.iyi "${2:-}" || return $?
  summary_check "$WORK/block-cache-mut.out"
}
prove_mutation "a reused block instance drops its writes" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          replay_block_flow(flow)' '          flow' -- block_cache_check lowcall_block_cached_writes || status=1
prove_mutation "a reused block instance ignores its entry flow" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return false unless block_entry_holds?(flow)' '    return false unless true' -- block_cache_check lowcall_block_cached_entry || status=1
prove_mutation "a reused block instance ignores its writer storage" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return false unless flow.storage.object_id == @var_unions.object_id' \
  '    return false unless true' -- block_cache_check lowcall_block_cached_entry '^lower: visit\(assign Int32 to Nil \(hosted assign_distinct, not ported\)\) \(hosted codegen\.cr\) is not ported yet$' || status=1
prove_mutation "a while next carries no flow to its loop head" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        @while_next_vars.last << @vars.dup' '        nil' -- block_cache_check lowcall_while_next_flow || status=1
prove_mutation "a revisited literal is expanded again" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    tree = @expansions[node]?' '    tree = nil' -- block_cache_check lowcall_while_next_flow || status=1
prove_mutation "a block next carries no flow" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        merge_block_exit(ctx, @vars, block)' '        ctx' -- block_cache_check lowcall_block_exit_flow || status=1
prove_mutation "a block break carries no flow" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          exit_owner.exits.each { |state| merge_block_exit(ctx_vars, state, blk) }' '          exit_owner.exits' -- block_cache_check lowcall_block_exit_flow || status=1

uncovered_mutation_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/uncovered-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/uncovered-mut.build.log" 2>&1; then
    cat "$WORK/uncovered-mut.build.log"
    touch "$WORK/uncovered.invalid"
    return 2
  fi
  uncovered_check "$WORK/uncovered-mut$EXE"
}
if uncovered_check "$WORK/port$EXE"; then
  prove_mutation "uncovered argument combinations are accepted" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    found = lookup_call_arms(receiver, receiver, node.name, node.args, node, ArmWalk::Parents, infer_class_vars)
    trace_arg_dispatch(receiver, node.name, node.args, node, found, nil)
    unless found.cover_all?' \
    '    found = lookup_call_arms(receiver, receiver, node.name, node.args, node, ArmWalk::Parents, infer_class_vars)
    trace_arg_dispatch(receiver, node.name, node.args, node, found, nil)
    unless true' -- uncovered_mutation_check || status=1
else
  echo "  FAIL: uncovered union baseline did not refuse"
  status=1
fi
if [ -e "$WORK/uncovered.invalid" ]; then
  echo "  FAIL: uncovered union mutation failed to compile"
  status=1
fi

free_dispatch_check() {
  local label="${1:-baseline}"
  if ! "$IYI" build -o "$WORK_NATIVE/free-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/free-mut-$label.build.log" 2>&1; then
    cat "$WORK/free-mut-$label.build.log" | tee "$WORK/free-dispatch.invalid"
    return 2
  fi
  if [ "$label" = binding ]; then
    calls_run_lower "$WORK/free-mut$EXE" lowcall_dispatch_free_vars "$WORK/free-mut-$label.out" "$WORK/free-mut-$label.err" src/compiler/semantic/main_visitor.iyi "^undefined method 'value' for Int32$" || return $?
  else
    calls_run_lower "$WORK/free-mut$EXE" lowcall_dispatch_free_vars "$WORK/free-mut-$label.out" "$WORK/free-mut-$label.err" || return $?
  fi
  summary_check "$WORK/free-mut-$label.out"
}
if free_dispatch_check; then
  prove_mutation "dispatch arms share a cached definition" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    dkey = def_instance_key(target_def, union_instance_owner, node)' \
    '    dkey = def_instance_key(target_def, union_instance_owner, node)
    dkey = "#{node.node_id}|dispatch(#{node.args.map { |arg| child_type(arg).as(Type).full_name }.join(",")})" if dkey' -- free_dispatch_check identity || status=1
  prove_mutation "dispatch arms share the first arm's argument bindings" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    bound_types = match_bound_types(arm)' \
    '    bound_types = @matched_call_args[node]? || match_bound_types(arm)' -- free_dispatch_check binding || status=1
else
  echo "  FAIL: free-variable dispatch baseline differs from the hosted module"
  status=1
fi
if [ -e "$WORK/free-dispatch.invalid" ]; then
  echo "  FAIL: a free-variable dispatch mutation did not compile; behavioral detection is unproven"
  cat "$WORK/free-dispatch.invalid"
  status=1
fi

super_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/super_mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/super_mut.build.log" 2>&1; then
    cat "$WORK/super_mut.build.log" | tee "$WORK/super.invalid"
    return 2
  fi
  calls_run_lower "$WORK/super_mut$EXE" lowcall_super "$WORK/super_mut.out" "$WORK/super_mut.err" "${1:-}" "${2:-}" || return $?
  summary_check "$WORK/super_mut.out" || return $?
  super_refusal_checks "$WORK/super_mut$EXE"
}
if ! super_check; then
  echo "  super baseline failed; mutations cannot prove coverage"
  status=1
else
  prove_mutation "virtual receivers skip subtype groups" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    if receiver.is_a?(VirtualType)' '    if false' -- lower_calls_check "^no overload matches 'Answer\\+#code'$" lowcall_block_cached_writes src/compiler/semantic/main_visitor.iyi || status=1
  prove_mutation "super uses dynamic scope instead of lexical owner" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      super_ancestors(owner, parents)' '      super_ancestors(self_base, parents)' -- super_check || status=1
  prove_mutation "super recursion key loses defining owner" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      key = key + "^#{owner.full_name}"' '      key = "#{rec_type.full_name}##{target_def.name}(#{parts.join(",")})"' -- super_check || status=1
  prove_mutation "super symbol loses recorded owner" "$REPO/src/compiler/lower/fun.iyi" \
    '    found = recorded if start.as(Type).object_id == recorded.object_id || walk_reaches?(start.as(Type), recorded, [] of UInt64)' '    found = start if start.as(Type).object_id == recorded.object_id || walk_reaches?(start.as(Type), recorded, [] of UInt64)' -- super_check || status=1
  prove_mutation "bare super stops forwarding arguments" "$REPO/src/compiler/semantic/normalizer.iyi" \
    '                node.args << Var.new(arg.name)' '                node.args.size' -- super_check src/compiler/semantic/main_visitor.iyi "^wrong number of arguments for 'Child#pick' \\(given 0, expected 1\\)$" || status=1
  # A super that names no method is refused by the receiverless sentence, which is hosted's "undefined method" because
  # the normalizer writes a bare super's forwarded call with parentheses (a super is never a bare call).
  prove_mutation "missing super loses its method diagnostic" "$REPO/src/compiler/semantic/normalizer.iyi" \
    '          node.has_parentheses = true' '          nil' -- super_check || status=1
  prove_mutation "super types its body with static self" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    instantiate_call_target(node, scope, scope, target_def, false)' '    instantiate_call_target(node, @program.def_owner(target_def).as(Type), @program.def_owner(target_def).as(Type), target_def, false)' -- super_check || status=1
  # A super whose argument several of the parent's overloads answer dispatches over them (hosted codegen/call.cr:473-475):
  # without the dispatch the one overload lookup_method_matching picks is refused for the union, as a plain call's would be.
  prove_mutation "super with an argument dispatch is not a dispatch" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      if arms.matches.size > 1' '      if false' -- lower_calls_check "^expected argument #1 to 'Base#m' to be Int32, not \\(Int32 \\| String\\)\$" lowcall_super_argument_dispatch src/compiler/semantic/main_visitor.iyi || status=1
  # The dispatch arm is typed with the call's own self, whose def is the parent's: without it the def is typed for the
  # ancestor it was found in. The mutant sets that ancestor in the branch. Switching the branch off proves nothing:
  # the arms are looked up with the call's self as their owner already (lookup_call_arms in the super lookup).
  prove_mutation "a super dispatch arm is typed with the ancestor, not the call's self" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    if node.super?
      ut = @scope.as(Type)' '    if node.super?
      ut = @super_lookups[node]' -- lower_calls_check || status=1
  # A super arm needs no comparison of the receiver's type id with the arm's owner (hosted codegen_dispatch, call.cr:473-475).
  prove_mutation "a super dispatch arm compares the receiver's type id" "$REPO/src/compiler/lower/call.iyi" \
    ' || node.super?
      matches = match_type_id' '
      matches = match_type_id' -- lower_calls_check || status=1
  # A def written in a generic class is walked from the scope's ancestors after the instance of that class
  # (hosted call.cr:1095-1103), a module's after the module (1085-1094).
  prove_mutation "a generic class's super is refused" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    'owner.is_a?(GenericClassType) || owner.is_a?(GenericModuleType) ||' 'owner.is_a?(GenericModuleType) ||' -- lower_calls_check "^not ported: super in a method of (Leaf|Child) \\(hosted call\\.cr lookup_super_matches: only a class or module owner is ported\\)\$" "" src/compiler/semantic/main_visitor.iyi || status=1
  prove_mutation "super in a generic class or module walks every ancestor of the scope" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        ancestors.each_with_index { |ancestor, i| parents << ancestor if i > at }' '        parents = ancestors' -- lower_calls_check || status=1
  prove_mutation "super in a module walks from the module itself" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    'parents << ancestor if i > at' 'parents << ancestor if i >= at' -- lower_calls_check || status=1
  prove_mutation "a generic module instance among the ancestors has no parents" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    parents = if owner.is_a?(GenericInstanceType)
                owner.as(GenericInstanceType).parents' '    parents = if owner.is_a?(GenericClassInstanceType)
                owner.as(GenericClassInstanceType).parents' -- lower_calls_check || status=1
  prove_mutation "a generic module instance among the ancestors declares no defs" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    if ancestor.is_a?(GenericInstanceType)
      generic = ancestor.as(GenericInstanceType).generic_type' '    if ancestor.is_a?(GenericClassInstanceType)
      generic = ancestor.as(GenericClassInstanceType).generic_type' -- lower_calls_check "^not ported: super through the generic ancestor Inner\\(Int32\\) \\(hosted call\\.cr lookup_super_matches, lookup_first_def\\)\$" lowcall_super_module_owner src/compiler/semantic/main_visitor.iyi || status=1
  prove_mutation "an expansion call dispatches on self" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    if node.expansion && node.obj.nil?' '    if false' -- super_check || status=1
  # The lowering no longer refuses previous_def (it is typed and lowered as a call); a super refused at lowering is
  # proved through the refusal that remains for super there.
  prove_mutation "lowering refuses super with no instance self" "$REPO/src/compiler/lower/call.iyi" \
    '  if node.obj.nil? && node.super? && low.current_context.vars["self"]?.nil?' '  if node.obj.nil? && node.super?' -- super_check src/compiler/lower/pending.iyi "^lower: visit\\(super with no instance self \\(hosted call\\.cr:30: a super call's owner is the scope\\)\\) \\(hosted codegen\\.cr\\) is not ported yet\$" || status=1
fi
if [ -e "$WORK/super.invalid" ]; then
  echo "  FAIL: a super mutation did not compile; no behavioral detection was proved"
  cat "$WORK/super.invalid"
  status=1
fi

block_nil_if_read_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/block-nil$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/block-nil.build.log" 2>&1; then
    cat "$WORK/block-nil.build.log" | tee "$WORK/block-nil.invalid"
    return 2
  fi
  calls_run_lower "$WORK/block-nil$EXE" lowcall_block_nil_if_read "$WORK/block-nil.out" "$WORK/block-nil.err" src/compiler/lower/pending.iyi '^lower: visit\(downcast Int32 to \(Int32 \| Nil\) \(hosted cast\.cr downcast_distinct, not ported\)\) \(hosted codegen\.cr\) is not ported yet$' || return $?
  summary_check "$WORK/block-nil.out"
}
if block_nil_if_read_check; then
  prove_mutation "a block read loses its writer's nil storage" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    @var_owners[name]?' '    nil' -- block_nil_if_read_check || status=1
else
  echo "  FAIL: a block's read-observed nil storage differs from the hosted module"
  status=1
fi
if [ -e "$WORK/block-nil.invalid" ]; then
  echo "  FAIL: the block nil-storage mutation did not compile"
  cat "$WORK/block-nil.invalid"
  status=1
fi


lexical_owner_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/lexical-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/lexical-mut.build.log" 2>&1; then
    cat "$WORK/lexical-mut.build.log" | tee "$WORK/lexical.invalid"
    return 2
  fi
  calls_run_lower "$WORK/lexical-mut$EXE" lowcall_inherited_lexical_owner "$WORK/lexical-mut.out" "$WORK/lexical-mut.err" src/compiler/semantic/main_visitor.iyi "^undefined method 'code' for Scanner:Module$" || return $?
  summary_check "$WORK/lexical-mut.out"
}
if lexical_owner_check; then
  prove_mutation "an inherited body resolves names from its receiver instead of its owner" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        lookup_owner = body_lookup_owner(owner, rec_type)' \
    '        lookup_owner = rec_type' -- lexical_owner_check || status=1
else
  echo "  FAIL: inherited lexical lookup differs from the hosted module"
  status=1
fi

shadowed_const_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/shadow-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/shadow-mut.build.log" 2>&1; then
    cat "$WORK/shadow-mut.build.log" | tee "$WORK/shadow.invalid"
    return 2
  fi
  "$WORK/shadow-mut$EXE" lower "$REPO_NATIVE/bench/fixtures/lowcall_inherited_shadowed_const.iyi" "$WORK_NATIVE/lowcall_inherited_shadowed_const.oracle.ll" > "$WORK/shadow-mut.out" 2> "$WORK/shadow-mut.err" || { cat "$WORK/shadow-mut.err"; return 2; }
  summary_check "$WORK/shadow-mut.out"
}
if shadowed_const_check; then
  prove_mutation "a constant read ignores the constant the analysis resolved" "$REPO/src/compiler/lower/const.iyi" \
    '  low.analysed.target_const?(node)' '  nil' -- shadowed_const_check || status=1
else
  echo "  FAIL: inherited constant binding differs from the hosted module"
  status=1
fi
for invalid in "$WORK/lexical.invalid" "$WORK/shadow.invalid"; do
  if [ -e "$invalid" ]; then
    echo "  FAIL: a block-jump or lexical-binding mutation did not compile"
    cat "$invalid"
    status=1
  fi
done
# A mutation is caught only when the unmutated port matches the hosted module: a check that fails on the
# unmutated tree would "catch" every patch, so the baseline must pass first.
if ! lower_calls_check; then
  echo "  baseline: the unmutated port does not match the hosted module, so no mutation below is counted"
  exit 1
fi
# A constructor through the bare generic name (`Hold.new(7)`, where nothing binds `T`) is a typing gap: hosted refuses
# it ("can't infer the type parameter"), and the port must name the gap rather than guess the owner. A mutant that
# loses the diagnostic is caught when the fixture then lowers, or fails on the bare owner it took
# (`llvm_struct_type of Hold`); any other outcome is an invalid mutant.
generic_gap_check() {
  "$IYI" build -o "$WORK_NATIVE/generic-gap.tool$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/generic-gap.build.log" 2>&1 || { invalid_mutation "$WORK/generic-gap.build.log"; return 2; }
  local spec name owner result
  for spec in lowcallwait_uninferred_generic_new:Hold; do
    name="${spec%%:*}" owner="${spec#*:}"
    rm -f "$WORK/generic-gap.ir"
    "$WORK/generic-gap.tool$EXE" "$REPO_NATIVE/bench/fixtures/$name.iyi" -o "$WORK_NATIVE/generic-gap.ir" --pipeline typed --emit ir > "$WORK/generic-gap.log" 2> "$WORK/generic-gap.err"
    result=$?
    if expected_refusal "$result" "$WORK/generic-gap.err" src/compiler/lower/pending.iyi "^lower: visit\\(the receiver of new is the uninstantiated generic $owner\\(T\\)\\.class: typing has not instantiated the owner\\) \\(hosted codegen\\.cr\\) is not ported yet\$"; then continue; fi
    if [ ! -f "$WORK/generic.baseline" ]; then
      echo "INVALID: $name: uninstantiated generic constructor did not reach its named refusal"
      cat "$WORK/generic-gap.log" "$WORK/generic-gap.err"
      return 2
    fi
    if [ "$result" -eq 0 ]; then
      echo "decisive: $name: an uninstantiated generic constructor was lowered"
      return 1
    fi
    if ! grep -Fq 'typing has not instantiated the owner' "$WORK/generic-gap.err" &&
       OWNER="$owner" awk 'NR == 1 { exit !($0 ~ ("^iyi: panic: .*[^A-Za-z_(]" ENVIRON["OWNER"] "([^A-Za-z_(]|$)")) }' "$WORK/generic-gap.err"; then
      echo "decisive: $name: the typing-gap diagnostic was replaced by a failure on the guessed owner: $(refusal_note "$result" "$WORK/generic-gap.err")"
      return 1
    fi
    echo "INVALID: $name: the typing-gap diagnostic changed its text"
    cat "$WORK/generic-gap.err"
    return 2
  done
  return 0
}
if ! generic_gap_check; then
  echo "  baseline: uninstantiated generic diagnostic did not match"
  exit 1
fi
: > "$WORK/generic.baseline"
prove_mutation "an uninstantiated generic constructor loses its typing-gap diagnostic" "$REPO/src/compiler/lower/call.iyi" \
  '  if inst.is_a?(GenericClassType) && node.name == "new" && !written_generic_new?(low, owner, node)' '  if false' -- generic_gap_check || status=1
prove_mutation "a constructor through the bare generic name is taken for one the class writes" "$REPO/src/compiler/lower/call.iyi" \
  '  own = meta.defs["new"]?' '  return true
  own = meta.defs["new"]?' -- generic_gap_check || status=1
prove_mutation "the generated new a generic class copies from its superclass is taken for one it writes" "$REPO/src/compiler/lower/call.iyi" \
  '      return !low.analysed.program.generated_new?(d) if dl' '      return true if dl' -- generic_gap_check || status=1
# A receiverless generated `new` in a class method of the bare generic class (lowcall_generic_bare_implicit_new, and
# lowcall_generic_bare_default_new, the first fixture a mutant of it stops at): typing infers `Cell(Int32)` and the
# call passes that metaclass as self, as hosted does.
prove_mutation "a receiverless generated new in a bare generic class method ignores the instance typing inferred" "$REPO/src/compiler/lower/call.iyi" \
  '          if recorded.is_a?(GenericClassInstanceMetaclassType)' '          if false' -- lower_calls_check \
  '^lower: visit\(the receiver of new is the uninstantiated generic Cell\(T\)\.class: typing has not instantiated the owner\) \(hosted codegen\.cr\) is not ported yet$' lowcall_generic_bare_default_new || status=1
prove_mutation "a receiverless generated new in a bare generic class method takes the uninstantiated owner" "$REPO/src/compiler/lower/call.iyi" \
  '        if ct.is_a?(GenericClassType) && node.name == "new" && !written_generic_new?(low, ct.as(ModuleType).metaclass.as(MetaclassType), node)' '        if false' -- lower_calls_check \
  '^BUG: llvm_struct_type of Cell is not ported yet' lowcall_generic_bare_default_new src/compiler/lower/typer.iyi || status=1
prove_mutation "a receiverless generated new in a bare generic class method is named after the inferred instance" "$REPO/src/compiler/lower/call.iyi" \
  '            name_owner = ct' '            name_owner = nil' -- lower_calls_check || status=1
# A `new` written on the bare generic name as its receiver (`Cell.new(6)` in lowcall_generic_bare_path_new, a written
# `self.new` in lowcall_generic_bare_written_new, `Opt.new(7)` at the top level in lowcall_generic_default_new): the
# path is the plain metaclass, so hosted passes no self and names the def after the bare class. A written `self.new`
# is typed on the bare class, so the receiverless `pick(v)` in its body passes no self either.
prove_mutation "a new on the bare generic path passes the inferred instance's metaclass as self" "$REPO/src/compiler/lower/call.iyi" \
  '  return nil unless node.name == "new" && obj.is_a?(Path)' '  return nil' -- lower_calls_check || status=1
prove_mutation "a new on the bare generic path is named after the inferred instance" "$REPO/src/compiler/lower/call.iyi" \
  '        name_owner = bare' '        name_owner = nil' -- lower_calls_check || status=1
prove_mutation "a written self.new on the bare generic path is lowered in the inferred instance" "$REPO/src/compiler/lower/call.iyi" \
  '        class_owner = bare' '        class_owner = recv_type.as(MetaclassType).instance_type' -- lower_calls_check || status=1
# A generated `new` whose defaulted parameters are left out binds the type variables from the arguments given
# (lowcall_generic_bare_default_new, lowcall_generic_default_new). Inferring only when every argument is given leaves
# `T` unbound, the typing failure hosted does not have.
prove_mutation "a new infers its class's type variables only when every argument is given" "$REPO/src/compiler/semantic/match.iyi" \
  '        class_vars = generic.type_vars' '        class_vars = generic.type_vars if given == definition.args.size' -- lower_calls_check \
  "^expected argument #1 to 'Cell\\.new' to be T, not Int32" lowcall_generic_bare_default_new src/compiler/semantic/main_visitor.iyi || status=1
# The symbol table: lower_gate.iyi drops every line that names a string constant (`@"'`), the table's initialiser
# included, so the comparison of section 2 sees only the indexes. symbol_check lowers each fixture (every function
# identical) and compares the names the `:symbol_table` initialiser lists, in order, with the hosted module. The
# fixtures: initializers typed in full before the definition probes (instance variables, then class variables, the
# simple literals of every owner first; a def an initializer calls is typed then; a replaced class-variable value never),
# a constant's symbol numbered at its first read and never when unread, a def a macro writes left unprobed, and a def
# in the block a macro yields or in the argument a macro pastes probed.
SYMBOL_FIXTURES="lowcall_symbol_ivar_init lowcall_symbol_ivar_call lowcall_symbol_cvar_init lowcall_symbol_const_used lowcall_symbol_const_unused lowcall_symbol_macro_def"
SYMBOL_FIXTURES="$SYMBOL_FIXTURES lowcall_symbol_cvar_owners lowcall_symbol_cvar_twice lowcall_symbol_macro_yield lowcall_symbol_cvar_declared"
symbol_table_names() {
  awk '/^@":symbol_table" = / { s = $0; while (match(s, /@"\x27[^"]*\x27"/)) { print substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH) } }' "$1"
}
symbol_check() {
  "$IYI" build -o "$WORK_NATIVE/port-sym$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/sym.build.log" 2>&1 || { invalid_mutation "$WORK/sym.build.log"; return 2; }
  local n result
  for n in $SYMBOL_FIXTURES; do
    [ -s "$WORK/$n.oracle.ll" ] && [ -s "$WORK/$n.ll" ] || { echo "INVALID: $n has no hosted module"; return 2; }
    result=0
    "$WORK/port-sym$EXE" lower "$REPO_NATIVE/bench/fixtures/$n.iyi" "$WORK_NATIVE/$n.oracle.ll" > "$WORK/sym.out" 2> "$WORK/sym.err" || result=$?
    if [ "$result" -ne 0 ]; then
      echo "decisive: $n did not lower: $(awk 'NR==1' "$WORK/sym.err")"
      return 1
    fi
    awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); exit !(a[2] == b[2] && b[2] > 0) }' "$WORK/sym.out" || { echo "decisive: $n: a function differs"; return 1; }
    "$WORK/port-sym$EXE" emit "$REPO_NATIVE/bench/fixtures/$n.iyi" "$WORK_NATIVE/$n.oracle.ll" > "$WORK/sym.ll" 2> "$WORK/sym.emit.err" || { echo "decisive: $n did not emit: $(awk 'NR==1' "$WORK/sym.emit.err")"; return 1; }
    symbol_table_names "$WORK/$n.ll" > "$WORK/sym.hosted.names"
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
  prove_mutation "initializers are typed by the main pass, after the definition probes" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      number_initializer_symbols(node)' '      nil' -- symbol_check || status=1
  prove_mutation "class-variable initializers are typed before instance-variable ones" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'    ivars.each { |entry| pretype_initializer(entry[0], entry[1]) }\n    # Hosted gathers every owner' $'    # Hosted gathers every owner' -- symbol_check || status=1
  prove_mutation "class-variable initializers are typed in written order, not simple literals first" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      cvars[owner.object_id].each { |entry| pretype_initializer(entry[1], owner) if simple_literal?(entry[1]) && !entry[1].is_a?(NilLiteral) }' '      nil' -- symbol_check || status=1
  prove_mutation "class-variable simple literals are put first per owner, not across all owners" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'    end\n    owners.each do |owner|\n      cvars[owner.object_id].each { |entry| pretype_initializer(entry[1], owner) unless simple_literal?(entry[1]) }' \
    $'      cvars[owner.object_id].each { |entry| pretype_initializer(entry[1], owner) unless simple_literal?(entry[1]) }' -- symbol_check || status=1
  prove_mutation "a class-variable value a later one replaced is typed" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      if @program.replaced_initializers.has_key?(node.value.object_id)' '      if false' -- symbol_check || status=1
  prove_mutation "a declared class variable whose value a later one replaced is left with no initializer" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '          replace_class_var(mod_type, cvar_node.name, MetaTypeVar.new(cvar_node.name, decl_type, kept))' \
    '          replace_class_var(mod_type, cvar_node.name, MetaTypeVar.new(cvar_node.name, decl_type, nil))' -- symbol_check || status=1
  prove_mutation "a def in the block a macro yields is read as the expansion's, not probed" "$REPO/src/compiler/macros/interpreter.iyi" \
    ' || (me.exp.is_a?(Yield) && !val.is_a?(Nop))' ' || false' -- symbol_check || status=1
  prove_mutation "a def a macro pastes from its argument (\`{{ definition }}\`) is read as the expansion's, not probed" "$REPO/src/compiler/macros/interpreter.iyi" \
    '        pragmas = (!place.nil? && !place.as(Location).macro_expansion) || (me.exp.is_a?(Yield) && !val.is_a?(Nop))' '        pragmas = (me.exp.is_a?(Yield) && !val.is_a?(Nop))' -- symbol_check || status=1
  prove_mutation "an initializer that calls a def is left to the main pass" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    return if @program.pretyped_initializers.has_key?(value.object_id)' '    return if @program.pretyped_initializers.has_key?(value.object_id) || value.is_a?(Call)' -- symbol_check || status=1
  prove_mutation "a constant's value is typed where it is written" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    $'    if node.target.is_a?(Path)\n      target = node.target.as(Path)' $'    if false\n      target = node.target.as(Path)' -- symbol_check || status=1
  prove_mutation "a def a macro writes is probed" "$REPO/src/compiler/semantic/definition_typing.iyi" \
    'if !location.macro_expansion && filename' 'if filename' -- symbol_check || status=1
  prove_mutation "a parenthesised literal class-variable initialiser keeps its function" "$REPO/src/compiler/lower/class_var.iyi" \
    $'  end\n  node = cleaned_literal(node)\n  if node.is_a?(BoolLiteral)' $'  end\n  if node.is_a?(BoolLiteral)' -- symbol_check || status=1
else
  echo "    FAIL: a symbol table differs from hosted (see above)"
  status=1
fi
# The import of a lib fun (contract 6b): the port's own text declares SecRandomCopyBytes with its framework. The
# comparison above drops the `import` text on both sides (lower_gate.iyi strip_import), so this check is the one
# that proves it. It rebuilds the driver from the current source, so a mutation of the import is what it tests.
link_import_check() {
  "$IYI" build -o "$WORK_NATIVE/mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/mut.build.log" 2>&1 || { invalid_mutation "$WORK/mut.build.log"; return 2; }
  "$WORK/mut$EXE" emit "$REPO_NATIVE/bench/fixtures/lowcall_link_framework.iyi" "$WORK_NATIVE/lowcall_link_framework.oracle.ll" > "$WORK/mut.import.ir" 2>"$WORK/mut.import.err" || { cat "$WORK/mut.import.err"; return 2; }
  awk '/^declare / && /@SecRandomCopyBytes\(/ && / import "Security"/ { ok = 1 } END { exit !ok }' "$WORK/mut.import.ir"
}
echo "  the lib fun is imported from its framework (contract 6b):"
if link_import_check; then
  echo "    yes: SecRandomCopyBytes is declared import \"Security\""
else
  echo "    no: the port's module does not declare SecRandomCopyBytes import \"Security\""
  status=1
fi
prove_mutation "a lib fun is imported from no library" "$REPO/src/compiler/lower/call.iyi" \
  "    made.import_library = import_from" "    made.import_library = nil" -- link_import_check || status=1
prove_mutation "a function's linkage is external" "$REPO/src/compiler/lower/fun.iyi" \
  "fn.linkage = Linkage::Internal" "fn.linkage = Linkage::External" -- lower_calls_check || status=1
prove_mutation "a mangled argument list has no separator" "$REPO/src/compiler/lower/fun.iyi" \
  '        text << ", " if i > 0' '        text << "," if i > 0' -- lower_calls_check || status=1
prove_mutation "a call's result is discarded for nil" "$REPO/src/compiler/lower/call.iyi" \
  "    low.last = inst" "    low.last = llvm_nil(low)" -- lower_calls_check '^lower: visit\(binary &\+ with operand IR types %Nil and %Nil inconsistent with Int32 and Int32 \(hosted codegen_binary_op\)\) \(hosted codegen\.cr\) is not ported yet$' lowcall_bare_splat_new || status=1
prove_mutation "a class method through the bare generic name is refused" "$REPO/src/compiler/lower/call.iyi" \
  "inst.is_a?(TraitType) || inst.is_a?(GenericClassType)" "inst.is_a?(TraitType)" -- lower_calls_check '^lower: visit\(a class method call on Cell\(T\)\.class \(hosted call\.cr: prepare_call_args, a generic or builtin metaclass\)\) \(hosted codegen\.cr\) is not ported yet$' lowcall_generic_bare_class_method || status=1
prove_mutation "a receiverless call inside a class method of the bare generic name is refused" "$REPO/src/compiler/lower/call.iyi" \
  " || ct.is_a?(EnumType) || ct.is_a?(GenericClassType)) && !ct.is_a?(NilType)" " || ct.is_a?(EnumType)) && !ct.is_a?(NilType)" -- lower_calls_check '^lower: visit\(a call to new with no receiver inside a generic or builtin class method \(hosted call\.cr: prepare_call_args, the metaclass owner\)\) \(hosted codegen\.cr\) is not ported yet$' lowcall_generic_bare_default_new || status=1
prove_mutation "a self.new the generic class writes is refused through the bare name" "$REPO/src/compiler/lower/call.iyi" \
  '      return !low.analysed.program.generated_new?(d) if dl == at.as(Location)' '      return false if dl == at.as(Location)' -- lower_calls_check '^lower: visit\(the receiver of new is the uninstantiated generic Cell\(T\)\.class: typing has not instantiated the owner\) \(hosted codegen\.cr\) is not ported yet$' lowcall_generic_bare_new || status=1
# A yield in a def whose block is captured is `block.call` (lowcall_captured_yield, as Std::Dir.glob_single yields
# inside `expanded.each do`); a `&block` forwarded to a yielding def still yields there.
prove_mutation "a yield to a captured block is typed as a yielded block" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return nil if blk.nil? || blk.fun_literal.nil?' '    return nil' -- lower_calls_check '^lower: visit\(yield with no block in scope \(hosted codegen\.cr: visit\(Yield\), a block of an enclosing block body\)\) \(hosted codegen\.cr\) is not ported yet$' lowcall_captured_yield || status=1
prove_mutation "a yield in a def a &block is forwarded to calls the block" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return nil unless owner.uses_block_arg?' '    nil' -- lower_calls_check "^read before assignment to local variable 'block'$" lowcall_captured_yield src/compiler/semantic/main_visitor.iyi || status=1
prove_mutation "the lowering of a yield to a captured block ignores its block.call" "$REPO/src/compiler/lower/lower.iyi" \
  '      codegen_node(low, block_call)' '      lower_yield(low, node.as(Yield))' -- lower_calls_check '^lower: visit\(yield with no block in scope \(hosted codegen\.cr: visit\(Yield\), a block of an enclosing block body\)\) \(hosted codegen\.cr\) is not ported yet$' lowcall_captured_yield || status=1
# Each yield makes the block's closure anew, its parent the call's context (lowcall_yield_closure).
prove_mutation "only the first yield makes the block's closure" "$REPO/src/compiler/lower/block.iyi" \
  '    allocate_closure(low, own, caller.closure_parent_context)' '    allocate_closure(low, own, caller.closure_parent_context)
    caller.block_closure = nil' -- lower_calls_check || status=1
prove_mutation "the block's closure has no parent pointer" "$REPO/src/compiler/lower/block.iyi" \
  '    allocate_closure(low, own, caller.closure_parent_context)' '    allocate_closure(low, own)' -- lower_calls_check '^BUG: variable base is read before it is assigned \(hosted codegen\.cr: visit\(Var\)\)$' lowcall_yield_closure src/compiler/lower/lower.iyi || status=1

calls_verdict 1
