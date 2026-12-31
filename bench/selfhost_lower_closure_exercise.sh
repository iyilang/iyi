#!/usr/bin/env bash
# Compare closure behavior through hosted and typed native compilation.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
REPO_NATIVE="$(native_path "$REPO")" || exit 1
cd "$REPO" || exit 1
IYI="${IYI:-$REPO/bin/iyi}"
WORK="$(mktemp -d)"
WORK_NATIVE="$(native_path "$WORK")" || exit 1
trap 'rm -rf "$WORK"' EXIT INT TERM
. "$REPO/bench/lib/mutation.sh"
. "$REPO/bench/lib/lower_oracle.sh"
export IYI_PATH="$REPO_NATIVE/src"
if [ "$HOST_OS" = windows ]; then PROBE_IYI_PATH="$REPO_NATIVE;$REPO_NATIVE/src"; else PROBE_IYI_PATH="$REPO_NATIVE:$REPO_NATIVE/src"; fi

run_fixture() {
  [ -n "$PY" ] || { echo 'INVALID: Python is required to distinguish exits from signals'; return 2; }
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

build_compiler() {
  "$IYI" build -o "$WORK_NATIVE/stage1$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/build.log" 2>&1
}
emit_fixture_ir() {
  local fixture="$1" output="$2"
  if ! "$WORK/stage1$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$(native_path "$output")" --pipeline typed --prelude --emit ir -O0 > "$WORK/emit.log" 2>&1; then
    echo "INVALID: $fixture did not emit typed IR"
    cat "$WORK/emit.log"
    return 2
  fi
  [ -s "$output" ] || { echo "INVALID: $fixture emitted empty IR"; return 2; }
}
check_fixture() {
  local fixture="$1"
  emit_fixture_ir "$fixture" "$WORK/$fixture.port.ir" || return 2
  if ! "$WORK/stage1$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/native" --pipeline typed --prelude > "$WORK/native.log" 2>&1; then
    echo "INVALID: $fixture did not link"
    cat "$WORK/native.log"
    return 2
  fi
  if [ "$HOST_ID" != darwin-arm64 ]; then return 0; fi
  codesign -v --strict "$WORK/native" || return 2
  run_fixture "$WORK/native" "$WORK/native.out" "$WORK/native.status" || return 2
  local result
  result="$(< "$WORK/native.status")"
  [ "$result" -eq 0 ] && cmp -s "$WORK/host-$fixture.out" "$WORK/native.out"
}
check_mutant() {
  local fixture="$1"
  if ! build_compiler; then
    echo 'INVALID: mutated compiler failed to build'
    cat "$WORK/build.log"
    return 2
  fi
  if [ "$HOST_ID" != darwin-arm64 ]; then
    emit_fixture_ir "$fixture" "$WORK/$fixture.mutant.ir" || return 2
    if ! "$WORK/stage1$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/native-mutant" --pipeline typed --prelude > "$WORK/native-mutant.log" 2>&1; then
      echo "INVALID: $fixture mutant did not emit Mach-O"
      cat "$WORK/native-mutant.log"
      return 2
    fi
    cmp -s "$WORK/$fixture.port.ir" "$WORK/$fixture.mutant.ir"
  else
    check_fixture "$fixture"
  fi
}

check_pointerof_mutant() {
  local result=0
  check_mutant lower_pointerof_arg || result=$?
  if [ "$result" -eq 0 ]; then return 0; fi
  if [ "$result" -eq 1 ] && [ "$HOST_ID" != darwin-arm64 ]; then return 1; fi
  if [ "$result" -eq 1 ] && [ -f "$WORK/native.status" ] && [ "$(< "$WORK/native.status")" = 221 ]; then
    echo 'decisive: pointerof wrote a copy; fixture exited 221 instead of 0'
    return 1
  fi
  echo 'INVALID: pointerof mutant did not produce the expected normal exit'
  return 2
}

check_specific_refusal() {
  local fixture="$1" site="$2" message="$3" result=0
  if [ ! -s "$WORK/$fixture.port.ir" ]; then
    echo "INVALID: $fixture has no passing baseline IR"
    return 2
  fi
  if ! build_compiler; then
    echo 'INVALID: mutated compiler failed to build'
    cat "$WORK/build.log"
    return 2
  fi
  "$WORK/stage1$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/$fixture.refusal.ir" --pipeline typed --prelude --emit ir -O0 > "$WORK/$fixture.refusal.out" 2>"$WORK/$fixture.refusal.err" || result=$?
  if [ "$result" -eq 0 ]; then return 0; fi
  if expected_refusal "$result" "$WORK/$fixture.refusal.err" "$site" "$message"; then
    echo "decisive: $fixture: $(refusal_note "$result" "$WORK/$fixture.refusal.err")"
    return 1
  fi
  echo "INVALID: $fixture failed outside its expected refusal"
  cat "$WORK/$fixture.refusal.out" "$WORK/$fixture.refusal.err"
  return 2
}
# A broken copy that a later phase refuses by name writes no program: it is caught.
check_later_refusal() {
  local fixture="$1" message="$2" result=0
  if ! build_compiler; then
    echo 'INVALID: mutated compiler failed to build'
    cat "$WORK/build.log"
    return 2
  fi
  "$WORK/stage1$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/$fixture.later.ir" --pipeline typed --prelude --emit ir -O0 > "$WORK/$fixture.later.out" 2>"$WORK/$fixture.later.err" || result=$?
  if [ "$result" -eq 0 ]; then return 0; fi
  if expected_refusal "$result" "$WORK/$fixture.later.err" src/compiler/lower/pending.iyi "$message"; then
    echo "decisive: $fixture: $(refusal_note "$result" "$WORK/$fixture.later.err")"
    return 1
  fi
  echo "INVALID: $fixture failed outside its expected refusal"
  cat "$WORK/$fixture.later.out" "$WORK/$fixture.later.err"
  return 2
}

# Self mutants must build both the compiler and a runnable native fixture.
check_self_behavior_mutant() {
  local fixture="$1" result
  if ! build_compiler; then
    echo 'INVALID: self mutant compiler failed to build'
    cat "$WORK/build.log"
    return 2
  fi
  if ! "$WORK/stage1$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/native-mutant" --pipeline typed --prelude > "$WORK/native-mutant.log" 2>&1; then
    echo 'INVALID: self mutant did not emit Mach-O'
    cat "$WORK/native-mutant.log"
    return 2
  fi
  if [ "$HOST_ID" != darwin-arm64 ]; then
    emit_fixture_ir "$fixture" "$WORK/$fixture.mutant.ir" || return 2
    cmp -s "$WORK/$fixture.port.ir" "$WORK/$fixture.mutant.ir"
    return $?
  fi
  if ! codesign -v --strict "$WORK/native-mutant"; then
    echo 'INVALID: self mutant fixture failed to build and sign'
    cat "$WORK/native-mutant.log"
    return 2
  fi
  "$WORK/native-mutant" > "$WORK/native-mutant.out" 2>&1
  result=$?
  [ "$result" -eq 0 ] && cmp -s "$WORK/host-$fixture.out" "$WORK/native-mutant.out"
}

check_refusal() {
  local fixture="$1" message="$2" result phase=lower
  case "$fixture" in noreturn_dead_instance_refuse|union_dispatch_invalid_refuse|closure_yield_in_proc_refuse|closure_yield_in_defer_refuse|closure_break_captured_refuse) phase=bodies ;; esac
  rm -f "$WORK/refused"
  "$WORK/stage1$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/refused" --pipeline typed --prelude --probe-phase --emit ir -O0 > "$WORK/refused.log" 2>&1
  result=$?
  if [ "$result" -eq 1 ] && [ ! -e "$WORK/refused" ] && grep -Fxq "$phase: fail: $message" "$WORK/refused.log"; then
    if [ "$fixture" = noreturn_dead_instance_refuse ] && ! tr '\\' '/' < "$WORK/refused.log" | grep -Eq 'bodies: refused at .*noreturn_dead_instance_refuse\.iyi:3:[0-9]+'; then
      echo 'INVALID: semantic refusal did not name the expected source site'
      cat "$WORK/refused.log"
      return 2
    fi
    return 0
  fi
  if [ "$result" -eq 0 ] && [ -s "$WORK/refused" ]; then return 1; fi
  echo "INVALID: $fixture did not reach the expected refusal"
  cat "$WORK/refused.log"
  return 2
}
check_refusal_mutant() {
  if ! build_compiler; then
    echo 'INVALID: refusal mutant compiler failed to build'
    cat "$WORK/build.log"
    return 2
  fi
  check_refusal "$1" "$2"
}

# Check the whole IR module as well as runtime values: allocation kind and the
# null-context ABI are observable even when the immediate result is unchanged.
check_self_ir() {
  local fixture="$1" expected="$2"
  "$IYI" build --prelude empty --emit llvm-ir --no-debug -o "$WORK_NATIVE/$fixture$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$fixture.ir.log" 2>&1 || return 1
  awk "$CALL_TYPES" "$WORK/$fixture.ll" > "$WORK/$fixture.normalized.ll"
  "$WORK/core$EXE" lower "$REPO_NATIVE/bench/fixtures/$fixture.iyi" "$WORK_NATIVE/$fixture.normalized.ll" > "$WORK/$fixture.ir.out" 2>&1 || return 1
  ir_agrees "$WORK/$fixture.ir.out" "$fixture" "$expected" || return 1
  echo "$fixture: SUMMARY total=$expected module=1, every unlisted function identical"
}

check_self_ir_mutant() {
  local fixture="$1" expected="$2"
  if ! build_compiler; then
    echo 'INVALID: IR mutant compiler failed to build'
    cat "$WORK/build.log"
    return 2
  fi
  emit_fixture_ir "$fixture" "$WORK/ir-native-mutant.ir" || return 2
  if ! "$WORK/stage1$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/ir-native-mutant" --pipeline typed --prelude > "$WORK/ir-native-mutant.log" 2>&1; then
    echo 'INVALID: IR mutant fixture did not emit Mach-O'
    cat "$WORK/ir-native-mutant.log"
    return 2
  fi
  if [ "$HOST_ID" = darwin-arm64 ] && ! codesign -v --strict "$WORK/ir-native-mutant"; then
    echo 'INVALID: IR mutant fixture failed signature verification'
    return 2
  fi
  if ! "$IYI" build -o "$WORK_NATIVE/core-mutant$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/core-mutant.log" 2>&1; then
    echo 'INVALID: IR mutant driver failed to build'
    cat "$WORK/core-mutant.log"
    return 2
  fi
  if ! "$WORK/core-mutant$EXE" lower "$REPO_NATIVE/bench/fixtures/$fixture.iyi" "$WORK_NATIVE/$fixture.normalized.ll" > "$WORK/$fixture.mutant.out" 2>&1; then
    echo 'INVALID: IR mutant did not lower the fixture'
    cat "$WORK/$fixture.mutant.out"
    return 2
  fi
  if ! grep -q '^SUMMARY identical=[0-9][0-9]* total=[0-9][0-9]* module=[01]$' "$WORK/$fixture.mutant.out"; then
    echo 'INVALID: IR mutant did not report a comparison'
    return 2
  fi
  ir_agrees "$WORK/$fixture.mutant.out" "$fixture" "$expected" 1
}

# The functions of a fixture known to differ from the hosted module on a host, with the gap that makes them differ:
# an exact list. ir_agrees <summary> <fixture> <functions> [quiet] passes when the module agrees, all the fixture's
# functions compare, each unlisted one is identical and each one listed for $HOST_ID and the fixture still differs (a
# fixed row fails until it is removed).
IR_KNOWN="$REPO/bench/selfhost_lower_closure_ir.known"
ir_agrees() {
  awk -v host="$HOST_ID" -v fixture="$2" -v total="$3" -v quiet="${4:-0}" '
    function say(text) { if (quiet != 1) print "  " text }
    FNR == NR { if ($0 !~ /^#/ && NF >= 4 && $1 == host && $2 == fixture) known[$3] = 1; next }
    /^  @/ && match($0, /: differs at line [0-9]+$/) { differs[substr($0, 3, RSTART - 3)] = 1; ndiff++ }
    /^SUMMARY / { summary = $0 }
    END {
      ok = 1
      if (summary == "") { say("no SUMMARY line"); exit 1 }
      split(summary, field, /[ =]/)
      if (field[3] + ndiff != total || field[5] != total || field[7] != 1) { say("expected " total " functions and the module to compare: " summary); ok = 0 }
      for (name in differs) if (!(name in known)) { say("NOT KNOWN: " fixture " " name " differs and is not listed for " host " in bench/selfhost_lower_closure_ir.known"); ok = 0 }
      for (name in known) if (!(name in differs)) { say("REMOVE THE ROW: " fixture " " name " is listed for " host " in bench/selfhost_lower_closure_ir.known and is now identical"); ok = 0 }
      exit ok ? 0 : 1
    }' "$IR_KNOWN" "$1"
}

# The proc literals a macro writes, and those in a block it yields or a value it pastes, are named after the lines
# hosted names them by: the site's line for the expansion's own text, the line written for pasted source (hosted
# location pragmas). Each fixture's hosted module is built once; the mutants compare against it.
check_macro_ir() {
  local fixture="$1" total="$2"
  "$IYI" build -o "$WORK_NATIVE/core$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/core.log" 2>&1 || return 1
  "$IYI" build --prelude empty --emit llvm-ir --no-debug -o "$WORK_NATIVE/$fixture$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/$fixture.macro.log" 2>&1 || return 1
  awk "$CALL_TYPES" "$WORK/$fixture.ll" > "$WORK/$fixture.normalized.ll"
  "$WORK/core$EXE" lower "$REPO_NATIVE/bench/fixtures/$fixture.iyi" "$WORK_NATIVE/$fixture.normalized.ll" > "$WORK/$fixture.macro.out" 2>&1 || return 1
  ir_agrees "$WORK/$fixture.macro.out" "$fixture" "$total"
}

check_macro_mutant() {
  local fixture="$1" total="$2"
  if ! "$IYI" build -o "$WORK_NATIVE/core-mutant$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/core-mutant.log" 2>&1; then
    echo 'INVALID: macro mutant driver failed to build'
    cat "$WORK/core-mutant.log"
    return 2
  fi
  if ! "$WORK/core-mutant$EXE" lower "$REPO_NATIVE/bench/fixtures/$fixture.iyi" "$WORK_NATIVE/$fixture.normalized.ll" > "$WORK/macro-mutant.out" 2>&1; then
    echo 'INVALID: macro mutant could not lower fixture'
    cat "$WORK/macro-mutant.out"
    return 2
  fi
  grep -Eq '^SUMMARY identical=[0-9]+ total=[0-9]+ module=[01]$' "$WORK/macro-mutant.out" || { echo 'INVALID: macro mutant produced no summary'; return 2; }
  ir_agrees "$WORK/macro-mutant.out" "$fixture" "$total" 1
}

check_defer_mutant() {
  if ! "$IYI" build -o "$WORK_NATIVE/core-mutant$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/core-mutant.log" 2>&1; then
    echo 'INVALID: defer mutant driver failed to build'
    cat "$WORK/core-mutant.log"
    return 2
  fi
  if ! "$WORK/core-mutant$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_defer_closure.iyi" "$WORK_NATIVE/defer.normalized.ll" > "$WORK/defer-mutant.out" 2>&1; then
    echo 'INVALID: defer mutant could not lower fixture'
    cat "$WORK/defer-mutant.out"
    return 2
  fi
  grep -Eq '^SUMMARY identical=[0-9]+ total=[0-9]+ module=[01]$' "$WORK/defer-mutant.out" || { echo 'INVALID: defer mutant produced no summary'; return 2; }
  grep -qx 'SUMMARY identical=7 total=7 module=1' "$WORK/defer-mutant.out"
}


check_mark() {
  local fixture="$1"
  emit_fixture_ir "$fixture" "$WORK/$fixture.port.ir" || return 2
  "$WORK/stage1$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/mark" --pipeline typed --prelude > "$WORK/mark.build.log" 2>&1 || { cat "$WORK/mark.build.log"; return 2; }
  if [ "$HOST_ID" != darwin-arm64 ]; then return 0; fi
  codesign -v --strict "$WORK/mark" || return 1
  "$WORK/mark" > "$WORK/mark.out" 2>&1 || return 1
  grep -qx 'MARKING WHITE SHADED 42' "$WORK/mark.out"
}

# A missing or expired mark is invalid, not proof that a barrier mutation
# was caught. Only the explicitly observed white-but-unshaded state counts.
check_barrier_mutant() {
  local fixture result baseline_count mutant_count
  if ! build_compiler; then
    echo 'INVALID: barrier mutant compiler failed to build'
    cat "$WORK/build.log"
    return 2
  fi
  for fixture in closure_gc_marking closure_gc_marking_self; do
    if [ "$HOST_ID" != darwin-arm64 ]; then
      emit_fixture_ir "$fixture" "$WORK/$fixture.mutant.ir" || return 2
      if ! "$WORK/stage1$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/mark" --pipeline typed --prelude > "$WORK/mark.build.log" 2>&1; then
        echo "INVALID: barrier mutant $fixture did not emit Mach-O"
        cat "$WORK/mark.build.log"
        return 2
      fi
      baseline_count="$(awk '/call .*@__iyi_write_barrier\(/ { n++ } END { print n+0 }' "$WORK/$fixture.port.ir")"
      mutant_count="$(awk '/call .*@__iyi_write_barrier\(/ { n++ } END { print n+0 }' "$WORK/$fixture.mutant.ir")"
      if [ "$baseline_count" -eq 0 ]; then
        echo "INVALID: $fixture baseline has no write-barrier call"
        return 2
      fi
      if [ "$mutant_count" -ge "$baseline_count" ]; then return 0; fi
      echo "  $fixture: mutant removed write-barrier calls ($baseline_count to $mutant_count)"
      continue
    fi
    if ! "$WORK/stage1$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" -o "$WORK_NATIVE/mark" --pipeline typed --prelude > "$WORK/mark.build.log" 2>&1 ||
       ! codesign -v --strict "$WORK/mark"; then
      echo "INVALID: barrier mutant $fixture did not build and sign"
      cat "$WORK/mark.build.log"
      return 2
    fi
    "$WORK/mark" > "$WORK/mark.out" 2>&1
    result=$?
    if [ "$result" -ne 1 ] || ! grep -qx 'MARKING WHITE UNSHADED' "$WORK/mark.out"; then
      echo "INVALID: barrier mutant $fixture was not observed white and unshaded"
      cat "$WORK/mark.out"
      return 2
    fi
    echo "  $fixture: mutant left the active-mark target white"
  done
  return 1
}


build_compiler || { cat "$WORK/build.log"; exit 1; }
status=0
if [ "$HOST_ID" != darwin-arm64 ]; then
  host_limited "closure: AArch64 Mach-O codesign, runtime output, GC marking and panic cleanup execution require macOS arm64; typed IR and Mach-O emission run on $HOST_ID"
fi
for fixture in lower_closure_top_level lower_closure_nested_block lower_proc_yielded_blocks lower_union_block_dispatch lower_union_block_join lowcall_recursive_named_mixed_inferred lowcall_noreturn_operand lower_pointerof_arg lower_pointerof_proc_arg lower_macro_closure lower_macro_proc_locations lower_closure_self_class lower_closure_self_struct lower_closure_self_nested lower_closure_self_unit_call closure_forward_recursion lower_dispatch_captured_block closure_local_unions; do
  host_flags=(--prelude empty)
  "$IYI" build "${host_flags[@]}" -o "$WORK_NATIVE/host$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/host.build.log" 2>&1 || { cat "$WORK/host.build.log"; exit 1; }
  host_rc=0
  "$WORK/host$EXE" > "$WORK/host.out" 2>&1 || host_rc=$?
  if [ "$host_rc" -ne 0 ]; then
    echo "$fixture: the hosted executable exited $host_rc, not 0"
    cat "$WORK/host.out"
    exit 1
  fi
  cp "$WORK/host.out" "$WORK/host-$fixture.out"
  if check_fixture "$fixture"; then
    if [ "$HOST_ID" = darwin-arm64 ]; then
      echo "$fixture: hosted and signed native exit 0 with identical output"
    else
      echo "$fixture: hosted exit 0 and typed AArch64 IR emitted"
    fi
  else
    [ ! -f "$WORK/native.log" ] || cat "$WORK/native.log"
    exit 1
  fi
done
check_macro_ir lower_macro_proc_locations 19 || { cat "$WORK/lower_macro_proc_locations.macro.out"; exit 1; }
check_macro_ir lower_macro_proc_pasted 6 || { cat "$WORK/lower_macro_proc_pasted.macro.out"; exit 1; }
check_self_ir closure_self_class_ir 10 || { cat "$WORK/closure_self_class_ir.ir.out" "$WORK/closure_self_class_ir.ir.log"; exit 1; }
check_self_ir closure_self_unit_ir 10 || { cat "$WORK/closure_self_unit_ir.ir.out" "$WORK/closure_self_unit_ir.ir.log"; exit 1; }
check_self_ir closure_self_nil_ir 7 || { cat "$WORK/closure_self_nil_ir.ir.out" "$WORK/closure_self_nil_ir.ir.log"; exit 1; }
# A dispatched call whose arms name their block parameter makes the literal again for each arm and passes it last; a proc
# literal's and a captured block's own locals are stored as the union of what is written to them, and a closure's slot
# for a local a read found unassigned on a path is nilable. Each module is the hosted one, function by function.
check_self_ir lower_dispatch_captured_block 30 || { cat "$WORK/lower_dispatch_captured_block.ir.out" "$WORK/lower_dispatch_captured_block.ir.log"; exit 1; }
check_self_ir closure_local_unions 33 || { cat "$WORK/closure_local_unions.ir.out" "$WORK/closure_local_unions.ir.log"; exit 1; }
"$IYI" build --prelude empty --emit llvm-ir --no-debug -o "$WORK_NATIVE/defer$EXE" "$REPO_NATIVE/bench/fixtures/lower_defer_closure.iyi" > "$WORK/defer.log" 2>&1 || { cat "$WORK/defer.log"; exit 1; }
awk "$CALL_TYPES" "$WORK/defer.ll" > "$WORK/defer.normalized.ll"
"$WORK/core$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_defer_closure.iyi" "$WORK_NATIVE/defer.normalized.ll" > "$WORK/defer.out" 2>&1 || { cat "$WORK/defer.out"; exit 1; }
grep -qx 'SUMMARY identical=7 total=7 module=1' "$WORK/defer.out" || { cat "$WORK/defer.out"; exit 1; }
for fixture in closure_gc_marking closure_gc_marking_self; do
  "$IYI" build -o "$WORK_NATIVE/mark-host$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" > "$WORK/mark.host.log" 2>&1 || { cat "$WORK/mark.host.log"; exit 1; }
  "$WORK/mark-host$EXE" > "$WORK/mark.host.out" 2>&1 || { cat "$WORK/mark.host.out"; exit 1; }
  grep -qx 'MARKING WHITE SHADED 42' "$WORK/mark.host.out" || exit 1
  check_mark "$fixture" || { [ ! -f "$WORK/mark.build.log" ] || cat "$WORK/mark.build.log"; exit 1; }
  if [ "$HOST_ID" = darwin-arm64 ]; then
    echo "$fixture: hosted and native MARKING WHITE SHADED 42"
  else
    echo "$fixture: hosted MARKING WHITE SHADED 42 and typed AArch64 IR emitted"
  fi
done
"$IYI" build -o "$WORK_NATIVE/panic-host$EXE" "$REPO_NATIVE/bench/fixtures/proc_defer_panic.iyi" > "$WORK/panic.host.log" 2>&1 || { cat "$WORK/panic.host.log"; exit 1; }
"$WORK/panic-host$EXE" > "$WORK/panic.host.out" 2>/dev/null || exit 1
emit_fixture_ir proc_defer_panic "$WORK/panic.ir" || exit 1
"$WORK/stage1$EXE" "$REPO_NATIVE/bench/fixtures/proc_defer_panic.iyi" -o "$WORK_NATIVE/panic-native" --pipeline typed --prelude > "$WORK/panic.native.log" 2>&1 || { cat "$WORK/panic.native.log"; exit 1; }
if [ "$HOST_ID" = darwin-arm64 ]; then
  codesign -v --strict "$WORK/panic-native" || exit 1
  "$WORK/panic-native" > "$WORK/panic.native.out" 2>/dev/null || exit 1
  cmp -s "$WORK/panic.host.out" "$WORK/panic.native.out" || exit 1
  echo 'proc_defer_panic: registered cleanup exits 0 with identical output'
else
  echo 'proc_defer_panic: hosted cleanup exits 0 and typed AArch64 IR emitted'
fi
if "$IYI" build --prelude empty -o "$WORK_NATIVE/invalid-dispatch$EXE" "$REPO_NATIVE/bench/fixtures/union_dispatch_invalid_refuse.iyi" > "$WORK/invalid-dispatch.log" 2>&1 ||
   ! grep -Fq "undefined method '&+' for Bool" "$WORK/invalid-dispatch.log"; then
  echo 'INVALID: hosted compiler did not reject the widened block result'
  cat "$WORK/invalid-dispatch.log"
  exit 1
fi
check_refusal union_dispatch_invalid_refuse "undefined method '&+' for Bool (compile-time type is (Bool | Int32))" || { cat "$WORK/refused.log"; exit 1; }
check_refusal noreturn_dead_instance_refuse "undefined method 'missing_method' for Int32" || { cat "$WORK/refused.log"; exit 1; }
# A yield inside a proc literal or a defer's cleanup, and a break in a block the def also calls as a
# proc, are hosted compile errors (main_visitor.cr visit(Yield) and visit(Break)); the port refuses
# each by name. The defer needs the full prelude in the hosted compiler.
for hosted_error in "closure_yield_in_proc_refuse:can't use \`yield\` inside a proc literal or captured block" \
                    "closure_yield_in_defer_refuse:\`yield\` can't run in a \`defer\`" \
                    "closure_break_captured_refuse:can't break from captured block, try using \`next\`."; do
  if "$IYI" build -o "$WORK_NATIVE/invalid-closure$EXE" "$REPO_NATIVE/bench/fixtures/${hosted_error%%:*}.iyi" > "$WORK/invalid-closure.log" 2>&1 ||
     ! grep -Fq "Error: ${hosted_error#*:}" "$WORK/invalid-closure.log"; then
    echo "INVALID: hosted compiler did not reject ${hosted_error%%:*}"
    cat "$WORK/invalid-closure.log"
    exit 1
  fi
  check_refusal "${hosted_error%%:*}" "${hosted_error#*:}" || { cat "$WORK/refused.log"; exit 1; }
done
# Both broken copies are refused by lowering rather than miscompiled; the proofs pin that refusal.
prove_mutation 'break in a captured block is accepted' "$REPO/src/compiler/semantic/main_visitor.iyi" \
  "      return refuse(node, \"can't break from captured block, try using \`next\`.\")" '      node.target = nil' -- check_later_refusal closure_break_captured_refuse '^lower: visit\(break outside a while or a block ' || status=1
prove_mutation 'dispatched block call joins the first target result' "$REPO/src/compiler/lower/call.iyi" \
  '    arm_type = low.analysed.call_result(node, arm.return_type)' \
  '    arm_type = low.analysed.call_result(node, targets[0].return_type)' -- check_later_refusal lower_union_block_join '^lower: visit\(assign Int32 to \(Bool \| UInt8\): not a member ' || status=1
prove_mutation 'a dispatched arm that names its block parameter takes the inlined path' "$REPO/src/compiler/lower/call.iyi" \
  '      if (literal = block.fun_literal) && arm.definition.uses_block_arg?' \
  '      if false && (literal = block.fun_literal) && arm.definition.uses_block_arg?' -- check_later_refusal lower_dispatch_captured_block '^lower: visit\(a call to a def with a &block parameter ' || status=1
prove_mutation "a proc literal's locals are not stored as their union" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @def_var_unions[def_node] = inner.var_unions
    @def_nil_resets[def_node] = inner.nil_resets' \
  '    nil' -- check_later_refusal closure_local_unions '^lower: visit\(assign Bool to Int32 ' || status=1
prove_mutation "a captured block's locals are not stored as their union" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                @def_var_unions[literal_def] = @var_unions
                @def_nil_resets[literal_def] = @nil_resets' \
  '                nil' -- check_later_refusal closure_local_unions '^lower: visit\(assign Bool to Int32 ' || status=1
prove_mutation "a closure's slot for a local a read found unassigned keeps the assigned type" "$REPO/src/compiler/semantic/closures.iyi" \
  '          if held.size > binding.assigned_types.size' '          if false' \
  -- mutation_with_line "$REPO/src/compiler/semantic/closures.iyi" \
  '        if !binding.variable.type.nilable? && binding.read_nil' '        if false' \
  check_later_refusal closure_local_unions '^lower: visit\(downcast Int32 to \(Int32 \| Nil\) ' || status=1
prove_mutation "a proc literal's nilable locals are not reset" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @def_nil_resets[def_node] = inner.nil_resets
' '' -- check_self_ir_mutant closure_local_unions 33 || status=1
prove_mutation "a captured block's nilable locals are not reset" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                @def_nil_resets[literal_def] = @nil_resets
' '' -- check_self_ir_mutant closure_local_unions 33 || status=1
echo 'refused closure forms: refused without an output binary (nested literals and a primitive self run in selfhost_pipeline)'
prove_mutation 'program closure facts omitted' "$REPO/src/compiler/lower/lower.iyi" \
  'low.current_context.closure_facts = facts' 'low.current_context.closure_facts = nil' -- check_specific_refusal lower_closure_top_level src/compiler/lower/lower.iyi "^BUG: a file's code has no closure frame" || status=1
prove_mutation 'yielded block loses closure context' "$REPO/src/compiler/lower/block.iyi" \
  'body.copy_closure_from(caller)' 'nil' -- check_specific_refusal lower_closure_nested_block src/compiler/lower/pending.iyi '^proc literal reads outer, a local of the enclosing code without closure facts$' || status=1
# The prelude's runtime funs assign `result`; walked as the program's code, that local is the one the proc literal in
# lower_proc_yielded_blocks assigns, captured and widened, and the program is refused (closures.iyi visit(FunDef)):
# by that name, or where the widened variable is added to, whichever the bodies meet first.
prove_mutation "a fun body's locals are the program's" "$REPO/src/compiler/semantic/closures.iyi" \
  '  def visit(node : FunDef) : Bool
    false' \
  '  def visit(node : FunDef) : Bool
    true' -- check_specific_refusal lower_proc_yielded_blocks src/compiler/lower/pending.iyi "^(not ported: variable 'result' is captured by a proc literal or captured block and assigned again|undefined method '&[+]' for Pointer[(]Void[)])" || status=1
prove_mutation 'forwarded closure loses its captured environment' "$REPO/src/compiler/lower/proc.iyi" \
  '  ctx = closure ? source.closure_ptr.as(Value) : low.builder.const_null(low.module.types.ptr(0)).as(Value)' \
  '  ctx = low.builder.const_null(low.module.types.ptr(0)).as(Value)' -- check_self_behavior_mutant closure_forward_recursion || status=1
prove_mutation 'macro proc loses call-site location' "$REPO/src/compiler/macros/engine.iyi" \
  '    parser.macro_site_line = site_line' '    parser.macro_site_line = 0' -- check_macro_mutant lower_macro_proc_locations 19 || status=1
prove_mutation 'a nested macro call names its literal after its line in the outer expansion' "$REPO/src/compiler/macros/engine.iyi" \
  '      site_line = loc.expanded_line' '      site_line = loc.line_number' -- check_macro_mutant lower_macro_proc_locations 19 || status=1
prove_mutation 'a literal passed into a macro takes the macro call line' "$REPO/src/compiler/macros/interpreter.iyi" \
  '        pragmas = (!place.nil? && !place.as(Location).macro_expansion) || (me.exp.is_a?(Yield) && !val.is_a?(Nop))' \
  '        pragmas = false' -- check_macro_mutant lower_macro_proc_locations 19 || status=1
prove_mutation 'a block a macro wrote is yielded with no pragmas' "$REPO/src/compiler/macros/interpreter.iyi" \
  ' || (me.exp.is_a?(Yield) && !val.is_a?(Nop))' ' || false' -- check_macro_mutant lower_macro_proc_locations 19 || status=1
prove_mutation 'the place stays a source file'"'"'s after a {{ }}' "$REPO/src/compiler/syntax/lexer.iyi" \
  '      elsif @stacked
        @stacked = false' \
  '      elsif false
        @stacked = false' -- check_macro_mutant lower_macro_proc_locations 19 || status=1
prove_mutation 'a look for a . past the line end keeps the place it read' "$REPO/src/compiler/syntax/parser.iyi" \
  $'    self.location_place = old_place\n    @token.copy_from(old_token)\n    is_period' \
  $'    self.location_place = nil\n    @token.copy_from(old_token)\n    is_period' -- check_macro_mutant lower_macro_proc_locations 19 || status=1
prove_mutation 'an inline site a macro wrote names its literal after its line in the expansion' "$REPO/src/compiler/semantic/inline_macros.iyi" \
  '    site_line = written.expanded_line' '    site_line = written.line_number' -- check_macro_mutant lower_macro_proc_locations 19 || status=1
prove_mutation 'a proc in a yielded block or a pasted value is named after the expansion line' "$REPO/src/compiler/syntax/lexer.iyi" \
  '        @line_number = loc.line_number' '        @line_number = loc.line_number &+ 1' -- check_macro_mutant lower_macro_proc_pasted 6 || status=1
prove_mutation 'a proc in a value a macro pastes is named after the site line' "$REPO/src/compiler/macros/interpreter.iyi" \
  '        pragmas = (!place.nil? && !place.as(Location).macro_expansion) || (me.exp.is_a?(Yield) && !val.is_a?(Nop))' \
  '        pragmas = (me.exp.is_a?(Yield) && !val.is_a?(Nop))' -- check_macro_mutant lower_macro_proc_pasted 6 || status=1
prove_mutation 'address-taken parameter points to a temporary copy' "$REPO/src/compiler/lower/lower.iyi" \
  '      low.last = var.as(LowerVar).pointer' \
  '      low.last = var.as(LowerVar).pointer
      if low.current_context.fun.name == "*mutate<Int32>:Int32" && exp.as(Var).name == "value"
        copy_type = low.typer.llvm_type(var.as(LowerVar).type)
        copy = low.alloca(copy_type, "")
        store_aligned(low, load_aligned(low, copy_type, var.as(LowerVar).pointer), copy)
        low.last = copy
      end' -- check_pointerof_mutant || status=1
# The defer oracle is built for this host: a Windows host's is an MSVC module, whose personality is
# `__CxxFrameHandler3` (ensure.iyi's msvc branch); every other host's is the program's own.
if [ "$HOST_ID" = windows-x86_64 ]; then
  prove_mutation 'defer drops its personality' "$REPO/src/compiler/lower/ensure.iyi" \
    'low.current_context.fun.personality = windows_personality_fun(low)' 'nil' -- check_defer_mutant || status=1
else
  prove_mutation 'defer drops its personality' "$REPO/src/compiler/lower/ensure.iyi" \
    'low.current_context.fun.personality = personality' 'nil' -- check_defer_mutant || status=1
fi
# The external personality is the darwin rule (hosted fun.cr:781): the defer oracle is built for this host,
# so only a darwin host's module can show it.
if [ "$HOST_ID" = darwin-arm64 ]; then
  prove_mutation 'Darwin personality is internal' "$REPO/src/compiler/lower/lower.iyi" \
    '(low.module.target.darwin? && name == abi_name(low, "personality"))' 'false' -- check_defer_mutant || status=1
else
  host_limited "Darwin personality is internal: the defer oracle is built for $HOST_ID, where the personality is internal"
fi
# An MSVC handler's exceptional exit (lower/ensure.iyi, lower_msvc_catch: the catch slot, the throw info, the type
# descriptor's name) is proved by mutation in the lower_core gate, which reads an MSVC module on every host.
prove_mutation 'captured reference store lacks marking barrier' "$REPO/src/compiler/lower/cast.iyi" \
  'if low.analysed.program.types["IyiHeap"]?.nil? || !has_inner_pointers?(target) || stack_pointer?(pointer) || begin_fn.nil? || shade_fn.nil?' \
  'if true || low.analysed.program.types["IyiHeap"]?.nil? || !has_inner_pointers?(target) || stack_pointer?(pointer) || begin_fn.nil? || shade_fn.nil?' -- check_barrier_mutant || status=1
prove_mutation 'captured self is not stored' "$REPO/src/compiler/lower/closure.iyi" \
  'assign(low, slot, st, self_var.type, self_var.pointer)' 'nil' -- check_self_behavior_mutant lower_closure_self_class || status=1
prove_mutation 'captured struct self is not copied' "$REPO/src/compiler/lower/closure.iyi" \
  'assign(low, slot, st, self_var.type, self_var.pointer)' \
  'assign(low, slot, st, self_var.type, self_by_pointer?(st) ? low.builder.const_zero(low.typer.llvm_type(st)) : self_var.pointer)' -- check_self_behavior_mutant lower_closure_self_struct || status=1
prove_mutation 'captured self is recovered from the wrong field' "$REPO/src/compiler/lower/closure.iyi" \
  'self_index = source.closure_names.size' 'self_index = 0' -- check_self_behavior_mutant lower_closure_self_class || status=1
prove_mutation 'pointerful self uses atomic allocation' "$REPO/src/compiler/lower/closure.iyi" \
  'pointerful = true if has_inner_pointers?(st)' 'nil' -- check_self_ir_mutant closure_self_class_ir 10 || status=1
prove_mutation 'capture-free proc receives a context' "$REPO/src/compiler/lower/proc.iyi" \
  'closure = !frame.nil? && frame.closure' 'closure = !frame.nil? && (frame.closure || (node.def.args.empty? && !source.closure_ptr.nil? && !closure_self_type(source).nil?))' -- check_self_ir_mutant closure_self_class_ir 10 || status=1
prove_mutation 'a closure over Nil self omits the store of self' "$REPO/src/compiler/lower/closure.iyi" \
  '    if st.nil_type?' '    if false' -- check_self_ir_mutant closure_self_nil_ir 7 || status=1
prove_mutation 'unit call incorrectly captures self' "$REPO/src/compiler/semantic/closures.iyi" \
  'return false if owner.is_a?(ModuleType) && owner.as(ModuleType).iyi_unit' 'nil' -- check_self_ir_mutant closure_self_unit_ir 10 || status=1
cat > "$WORK/recursive-estimate-probe.iyi" <<'IYI'
import bench/lib/lower_gate::{analyse}
import compiler/syntax/ast::{Call}
import compiler/syntax/visitor::{Visitor}

class RecursiveCallWalk < Visitor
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
walk = RecursiveCallWalk.new
analysis.visitor.typed_instances.each do |instance|
  instance.definition.accept(walk) if instance.definition.name == "mixed_receiver"
end
walk.calls.each do |call|
  next unless call.name == "mixed_receiver"
  if type = analysis.visitor.type_of?(call)
    puts "RECURSIVE-CALL type=#{type.full_name}"
  else
    puts "RECURSIVE-CALL type=missing"
  end
end
IYI
recursive_estimate_check() {
  if ! IYI_PATH="$PROBE_IYI_PATH" "$IYI" build -o "$WORK_NATIVE/recursive-estimate$EXE" "$WORK_NATIVE/recursive-estimate-probe.iyi" > "$WORK/recursive-estimate.build.log" 2>&1; then
    echo 'INVALID: recursion-estimate semantic probe did not build'
    cat "$WORK/recursive-estimate.build.log"
    return 2
  fi
  if ! "$WORK/recursive-estimate$EXE" "$REPO_NATIVE/bench/fixtures/lowcall_recursive_named_mixed_inferred.iyi" > "$WORK/recursive-estimate.out" 2>"$WORK/recursive-estimate.err"; then
    echo 'INVALID: recursion-estimate semantic probe failed'
    cat "$WORK/recursive-estimate.out" "$WORK/recursive-estimate.err"
    return 2
  fi
  if grep -Fxq 'RECURSIVE-CALL type=Int32' "$WORK/recursive-estimate.out" &&
     ! grep -Eq '^RECURSIVE-CALL type=(NoReturn|missing)$' "$WORK/recursive-estimate.out"; then return 0; fi
  if [ -f "$WORK/recursive-estimate.baseline" ] && grep -Fxq 'RECURSIVE-CALL type=NoReturn' "$WORK/recursive-estimate.out"; then
    echo 'decisive: mixed_receiver recursive call was typed NoReturn instead of Int32'
    return 1
  fi
  echo 'INVALID: recursion-estimate probe has no expected recursive call type'
  cat "$WORK/recursive-estimate.out"
  return 2
}
if recursive_estimate_check; then
  : > "$WORK/recursive-estimate.baseline"
  prove_mutation 'typing-stack recursion answers NoReturn' "$REPO/src/compiler/semantic/main_visitor.iyi" \
    'return frame.estimate if frame.estimating' 'return @program.no_return_type' -- recursive_estimate_check || status=1
else
  echo 'FAIL: recursive-call semantic baseline was not Int32'
  status=1
fi
# A callee whose body is refused leaves that it failed: a later call with the same argument types has no type either, and
# neither types it again nor tells what it refused. Strict mode stops at the first refusal, and a callee first reached from
# a narrowed-out branch is typed live since gap-e (hosted parity), so only total mode, which goes on past a refusal, shows
# the second call: with the provisional instance left in the cache it is a NoReturn.
cat > "$WORK/abandoned.iyi" <<'IYI'
def broken(n : Int32)
  n.missing_method
end

broken(1)
broken(2)
IYI
cat > "$WORK/abandoned-probe.iyi" <<'IYI'
import bench/lib/lower_gate::{analyse}
import compiler/syntax/ast::{Call, Expressions}
fixture = Program.args[0]
analysis = analyse(File.read(fixture), fixture, true, nil, true)
analysis.visitor.refusals.each { |refusal| puts "REFUSED #{refusal.line}:#{refusal.column} #{refusal.reason}" }
analysis.root.as(Expressions).expressions.each do |node|
  puts "CALL #{node.to_s} #{analysis.visitor.type_of?(node).to_s}" if node.is_a?(Call) && node.name == "broken"
end
IYI
abandoned_semantic_check() {
  if ! IYI_PATH="$PROBE_IYI_PATH" "$IYI" build -o "$WORK_NATIVE/abandoned-probe$EXE" "$WORK_NATIVE/abandoned-probe.iyi" > "$WORK/abandoned.build.log" 2>&1; then
    echo 'INVALID: abandoned-cache semantic probe did not build'
    cat "$WORK/abandoned.build.log"
    return 2
  fi
  local result=0 refused
  "$WORK/abandoned-probe$EXE" "$WORK_NATIVE/abandoned.iyi" > "$WORK/abandoned.out" 2>"$WORK/abandoned.err" || result=$?
  if [ "$result" -ne 0 ] || [ -s "$WORK/abandoned.err" ] || [ "$(grep -c '^CALL broken' "$WORK/abandoned.out")" -ne 2 ] ||
     grep -v "^REFUSED 2:3 undefined method 'missing_method' for Int32$" "$WORK/abandoned.out" | grep -v '^CALL ' | grep -q .; then
    echo 'INVALID: abandoned-cache probe did not reach the expected semantic result'
    cat "$WORK/abandoned.out" "$WORK/abandoned.err"
    return 2
  fi
  refused=$(grep -c '^REFUSED ' "$WORK/abandoned.out")
  if [ "$refused" -eq 1 ] && [ "$(grep -c '^CALL broken([12]) $' "$WORK/abandoned.out")" -eq 2 ]; then
    return 0
  fi
  if [ -f "$WORK/abandoned.baseline" ]; then
    echo "decisive: broken(2) is $(sed -n 's/^CALL broken(2) //p' "$WORK/abandoned.out"), and missing_method was refused $refused times"
    return 1
  fi
  echo "INVALID: abandoned-cache probe refused missing_method $refused times"
  cat "$WORK/abandoned.out"
  return 2
}
if abandoned_semantic_check; then
  : > "$WORK/abandoned.baseline"
  prove_mutation 'abandoned instance keeps its provisional NoReturn' "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      if result.nil? && target_def.return_type.nil?
        @def_instances.delete(made_key)' '      if false
        @def_instances.delete(made_key)' -- abandoned_semantic_check || status=1
  prove_mutation 'a callee that failed is typed again by the next call of it' "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        @def_instances[made_key] = DefInstance.new(target_def, nil) if met && block.nil? && own_typed' '        nil' -- abandoned_semantic_check || status=1
else
  echo 'FAIL: abandoned-cache semantic baseline did not refuse missing_method once and leave both calls without a type'
  status=1
fi
prove_mutation 'call on a NoReturn receiver is looked up' "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'return true if !node.obj.nil? && rec_type.is_a?(NoReturnType)' 'nil' -- check_specific_refusal lowcall_noreturn_operand src/compiler/semantic/main_visitor.iyi "^undefined method '&\\+' for NoReturn$" || status=1
cat > "$WORK/never-operand.iyi" <<'IYI'
@[Unsafe("uses C putchar and exit to observe evaluated operand order")]
lib LibC
  fun putchar(c : Int32) : Int32
  fun exit(status : Int32) : NoReturn
end

def mark : Int32
  LibC.putchar(65)
  3
end

def stop : NoReturn
  LibC.exit(0)
end

def consume(left : Int32, right : Int32) : Int32
  left &+ right
end

consume(mark, stop)
IYI
printf A > "$WORK/never-expected.out"
check_never_operand() {
  if ! build_compiler; then
    echo 'INVALID: never-made-call compiler did not build'
    cat "$WORK/build.log"
    return 2
  fi
  if ! "$WORK/stage1$EXE" "$WORK_NATIVE/never-operand.iyi" -o "$WORK_NATIVE/never-operand.ir" --pipeline typed --prelude --emit ir -O0 > "$WORK/never-emit.out" 2>"$WORK/never-emit.err"; then
    echo 'INVALID: never-made-call fixture did not emit IR'
    cat "$WORK/never-emit.out" "$WORK/never-emit.err"
    return 2
  fi
  [ -s "$WORK/never-operand.ir" ] || { echo 'INVALID: never-made-call IR is empty'; return 2; }
  if [ "$HOST_ID" != darwin-arm64 ]; then
    if [ ! -f "$WORK/never-baseline.ir" ]; then
      cp "$WORK/never-operand.ir" "$WORK/never-baseline.ir"
      return 0
    fi
    cmp -s "$WORK/never-baseline.ir" "$WORK/never-operand.ir"
    return $?
  fi
  if ! "$WORK/stage1$EXE" "$WORK_NATIVE/never-operand.iyi" -o "$WORK_NATIVE/never-operand.native" --pipeline typed --prelude > "$WORK/never-native.out" 2>"$WORK/never-native.err" ||
     ! codesign -v --strict "$WORK/never-operand.native"; then
    echo 'INVALID: never-made-call fixture did not link and sign'
    cat "$WORK/never-native.out" "$WORK/never-native.err"
    return 2
  fi
  run_fixture "$WORK/never-operand.native" "$WORK/never-run.out" "$WORK/never-run.status" || return 2
  if [ "$(< "$WORK/never-run.status")" != 0 ]; then
    echo 'INVALID: never-made-call fixture did not exit normally with status 0'
    return 2
  fi
  if cmp -s "$WORK/never-expected.out" "$WORK/never-run.out"; then return 0; fi
  if [ -f "$WORK/never.baseline" ] && [ ! -s "$WORK/never-run.out" ]; then
    echo 'decisive: never-made call skipped the prior mark operand'
    return 1
  fi
  echo 'INVALID: never-made-call output was neither the baseline nor the expected mutation'
  cat "$WORK/never-run.out"
  return 2
}
if "$IYI" build -o "$WORK_NATIVE/never-host$EXE" "$WORK_NATIVE/never-operand.iyi" > "$WORK/never-host.build.log" 2>&1 &&
   run_fixture "$WORK/never-host$EXE" "$WORK/never-host.out" "$WORK/never-host.status" &&
   [ "$(< "$WORK/never-host.status")" = 0 ] && cmp -s "$WORK/never-expected.out" "$WORK/never-host.out" &&
   check_never_operand; then
  : > "$WORK/never.baseline"
  prove_mutation 'a never-made call skips preceding operand side effects' "$REPO/src/compiler/lower/call.iyi" \
    '  node.args.each do |arg|
    return if lower_never_made_operand(low, arg)' \
    '  node.args.each do |arg|
    next if node.name == "consume" && !low.analysed.type_of?(arg).is_a?(NoReturnType)
    return if lower_never_made_operand(low, arg)' -- check_never_operand || status=1
else
  echo 'FAIL: never-made-call operand baseline did not match hosted output A'
  [ ! -f "$WORK/never-host.build.log" ] || cat "$WORK/never-host.build.log"
  status=1
fi
exit "$status"
