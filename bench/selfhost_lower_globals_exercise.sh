#!/usr/bin/env bash
# Fails when the typed lowering of constants and class variables (src/compiler/lower/{const,
# class_var,once}.iyi) stops agreeing with the hosted code generator's module for the same
# fixture. Written in the pattern of bench/selfhost_lower_core_1_exercise.sh and the calls gate;
# CI runs every bench/selfhost_*_exercise.sh, so this gate is one of them.
# every mutation is caught, and a fixture that refuses is named below.
#
# For each fixture (bench/fixtures/lowglob_*.iyi) the hosted compiler builds the program against
# --prelude empty, with --emit llvm-ir and --no-debug. Its module is read through the port's IR
# text parser; the port analyses the fixture, lowers it, and prints the module. The two normalised
# texts are compared function by function (bench/lib/lower_gate.iyi, shared with the other lowering
# gates). The oracle's direct calls get their function type from bench/lib/lower_oracle.sh.
#
# A fixture the port refuses by name is WAITING only when it is named in WAITING_FIXTURES below;
# an unnamed refusal fails the gate, and a named one that starts to match fails it too.
#
# Each fixture the port lowers identically is built to a native executable and run: the exit status
# and stdout must equal the hosted executable's. The fixtures return the constant through LibC.exit,
# so a wrong constant changes the status.
#
# Mutation proofs patch the ported code, rebuild the driver, and require the check to fail. A patch
# that changes nothing is refused by prove_mutation.
#
#   bash bench/selfhost_lower_globals_exercise.sh
set -u
status=0
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
REPO_NATIVE="$(native_path "$REPO")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
IYI="$REPO/bin/iyi"
. "$REPO/bench/lib/mutation.sh"
. "$REPO/bench/lib/lower_oracle.sh"
WORK="$(mktemp -d)"
WORK_NATIVE="$(native_path "$WORK")" || exit 1

# The shared comparator (bench/lib/lower_gate.iyi) counts only the functions it reproduces: a module-level item (a global,
# a declaration) that differs is reported but not counted. This gate also requires the module-level items to match.
module_same() { awk '/module-level: identical/ { found = 1 } END { exit !found }' "$1"; }

trap 'rm -rf "$WORK"' EXIT

# The class-variable reads on a class receiver (K.v) pass now that the calls lane lowers class-receiver calls (S2c8Calls),
# and an `@[ThreadLocal]` class variable assigned without a declared type is flagged thread-local (lowglob_cvar_tls).
WAITING_FIXTURES=""
#
# The hosted lazy fixture is also run on its own below, and its flag-check mutation is tested.

echo "== 1. Building the port driver"
if ! "$IYI" build -o "$WORK_NATIVE/port$EXE" "$REPO_NATIVE/bench/selfhost_lower_globals_exercise.iyi" > "$WORK/port.build.log" 2>&1; then
  echo "  the driver does not build"
  awk 'NR<=5' "$WORK/port.build.log"
  exit 1
fi
if "$WORK/port$EXE" > "$WORK/usage.out" 2>&1; then
  echo "  driver built, bare run exits 0"
else
  echo "  the driver's bare run fails (see $WORK/usage.out)"
  exit 1
fi

# The shared oracle normalizer must add the function type for an indirect call,
# but must not guess the type of an aggregate argument.
oracle_call_checks() {
  awk "$CALL_TYPES" "$REPO/bench/fixtures/lowglob_indirect.ll" > "$WORK/indirect.ir"
  "$1" oracle "$WORK_NATIVE/indirect.ir" > "$WORK/indirect.out" 2>&1 || return 1
  awk "$CALL_TYPES" "$REPO/bench/fixtures/lowglob_indirect_aggregate.ll" > "$WORK/aggregate.ir"
  cmp -s "$REPO/bench/fixtures/lowglob_indirect_aggregate.ll" "$WORK/aggregate.ir" || return 1
  "$1" oracle "$WORK_NATIVE/aggregate.ir" > "$WORK/aggregate.out" 2>&1 && return 1
  awk '/expected `\(` but found/ { found = 1 } END { exit !found }' "$WORK/aggregate.out"
}
if oracle_call_checks "$WORK/port$EXE"; then
  echo "  indirect oracle call parses; multiword argument is unchanged and refused"
else
  echo "  FAIL: indirect oracle normalization"
  status=1
fi


# A lazily initialised class variable needs the hosted compiler to look up __iyi_once. A prelude
# named empty leaves iyi_prelude? false, so that fixture is built against a prelude whose require
# name ends in iyi/prelude (bench/fixtures/lowglob_abi). The fixture declares IyiRuntimeLock.
hosted_module() {
  local name="$1" fixture="$2" out="$3" log="$4" built_in path_sep
  local target=() output="$out$EXE"
  if [ "$HOST_ID" != darwin-arm64 ] && [ "${5:-oracle}" != native ]; then
    target=(--cross-compile --target aarch64-apple-darwin)
    output="$out.o"
  fi
  case "$name" in
    lowglob_cvar_lazy* | cvar_tls_start)
      built_in=$("$IYI" env | awk -F= '/^IYI_PATH=/ { print substr($0, index($0, "=") + 1); exit }')
      if [ "$HOST_OS" = windows ]; then path_sep=';'; else path_sep=':'; fi
      IYI_PATH="$REPO_NATIVE/bench/fixtures/lowglob_abi${path_sep}${built_in}" "$IYI" build ${target[@]+"${target[@]}"} --prelude iyi/prelude --emit llvm-ir --no-debug -o "$(native_path "$output")" "$(native_path "$fixture")" > "$log" 2>&1
      ;;
    *) "$IYI" build ${target[@]+"${target[@]}"} --prelude empty --emit llvm-ir --no-debug -o "$(native_path "$output")" "$(native_path "$fixture")" > "$log" 2>&1 ;;
  esac
}

# Exit 1 means the initializer's side effect happened exactly once. A dropped flag
# check makes the counter 2, even if the value global itself happens to look right.
hosted_once_check() {
  if ! hosted_module lowglob_cvar_lazy "$REPO/bench/fixtures/lowglob_cvar_lazy.iyi" "$WORK/once_check" "$WORK/once_check.log" native; then
    echo 'INVALID: hosted once fixture failed to build'
    cat "$WORK/once_check.log"
    return 2
  fi
  timeout 30 "$WORK/once_check$EXE" > "$WORK/once_check.out" 2>&1
  local result=$?
  if [ "$result" -eq 124 ] || [ "$result" -ge 128 ]; then
    echo 'INVALID: hosted once fixture timed out or terminated by signal'
    cat "$WORK/once_check.out"
    return 2
  fi
  [ "$result" -eq 1 ]
}

# A thread-local class variable's first value, where the port parts from hosted on purpose: the comparison of the two
# modules, function by function, is the one bench/fixtures/lowglob_own/cvar_tls_start.txt holds. Its module-level lines
# hold whole modules and are left out: the flag they differ by stands in the differing call of @__iyi_main.
tls_start_check() {
  "$1" lower "$REPO_NATIVE/bench/fixtures/lowglob_own/cvar_tls_start.iyi" "$WORK_NATIVE/cvar_tls_start.oracle.ll" > "$WORK/tls_start.out" 2> "$WORK/tls_start.err" || {
    echo 'INVALID: cvar_tls_start did not lower'
    cat "$WORK/tls_start.err"
    return 2
  }
  tr -d '\r' < "$WORK/tls_start.out" | awk '/^  module-level/ { skip = 1; next } /^  @/ { skip = 0 } !skip && !/^SUMMARY/' > "$WORK/tls_start.txt"
  tr -d '\r' < "$REPO/bench/fixtures/lowglob_own/cvar_tls_start.txt" | diff - "$WORK/tls_start.txt"
}

echo
echo "== 2. Each fixture: the hosted module against the port's lowering"
passed=0
waiting=0
diverged=0
e2e=""
for fixture in "$REPO"/bench/fixtures/lowglob_*.iyi; do
  name="$(basename "$fixture" .iyi)"
  if ! hosted_module "$name" "$fixture" "$WORK/$name" "$WORK/$name.oracle.log" || [ ! -s "$WORK/$name.ll" ]; then
    echo "  $name: the hosted compiler did not emit its module (see $WORK/$name.oracle.log)"
    awk 'NR<=15' "$WORK/$name.oracle.log"
    diverged=$((diverged + 1))
    continue
  fi
  awk "$CALL_TYPES" "$WORK/$name.ll" > "$WORK/$name.oracle.ll"
  if ! "$WORK/port$EXE" oracle "$WORK_NATIVE/$name.oracle.ll" > "$WORK/$name.oracle.txt" 2> "$WORK/$name.oracle.err"; then
    echo "  $name: the port's IR parser refuses the hosted module: $(awk 'NR==1' "$WORK/$name.oracle.err")"
    diverged=$((diverged + 1))
    continue
  fi
  named=0
  case " $WAITING_FIXTURES " in
    *" $name "*) named=1 ;;
  esac
  if ! "$WORK/port$EXE" lower "$(native_path "$fixture")" "$WORK_NATIVE/$name.oracle.ll" > "$WORK/$name.port.out" 2> "$WORK/$name.port.err"; then
    reason="$(awk 'NR==1' "$WORK/$name.port.err")"
    if [ "$named" = 1 ]; then
      echo "  $name: WAITING, named: $reason"
      waiting=$((waiting + 1))
    else
      echo "  $name: REFUSED, not named as waiting: $reason"
      diverged=$((diverged + 1))
    fi
    continue
  fi
  echo "  $name:"
  awk '!/^SUMMARY/' "$WORK/$name.port.out" | awk '{ print "    " $0 }'
  summary="$(awk '/^SUMMARY/ { print }' "$WORK/$name.port.out")"
  identical="$(echo "$summary" | awk '{ split($2, a, "="); print a[2] }')"
  total="$(echo "$summary" | awk '{ split($3, a, "="); print a[2] }')"
  if [ -n "$total" ] && [ "$total" -gt 0 ] && [ "$identical" = "$total" ] && module_same "$WORK/$name.port.out"; then
    if [ "$named" = 1 ]; then
      echo "    $name: now identical to the hosted module: remove it from WAITING_FIXTURES"
      diverged=$((diverged + 1))
    fi
    echo "    $name: PASSED, $identical of $total identical (module-level and functions)"
    passed=$((passed + 1))
    e2e="$e2e $name"
  else
    echo "    $name: DIVERGED, $identical of $total identical"
    diverged=$((diverged + 1))
  fi
done
if hosted_module cvar_tls_start "$REPO/bench/fixtures/lowglob_own/cvar_tls_start.iyi" "$WORK/cvar_tls_start" "$WORK/cvar_tls_start.log" &&
   awk "$CALL_TYPES" "$WORK/cvar_tls_start.ll" > "$WORK/cvar_tls_start.oracle.ll" && tls_start_check "$WORK/port$EXE"; then
  echo "  cvar_tls_start: the port parts from the hosted module where it is meant to, and nowhere else"
else
  echo "  FAIL: cvar_tls_start: not the difference bench/fixtures/lowglob_own/cvar_tls_start.txt holds"
  cat "$WORK/cvar_tls_start.log"
  diverged=$((diverged + 1))
fi
lazy_host="$WORK/lowglob_cvar_lazy$EXE"
if [ "$HOST_ID" != darwin-arm64 ]; then
  if ! hosted_module lowglob_cvar_lazy "$REPO/bench/fixtures/lowglob_cvar_lazy.iyi" "$WORK/lazy-runtime" "$WORK/lazy-runtime.log" native; then
    echo 'FAIL: hosted lazy fixture did not build for this host'
    cat "$WORK/lazy-runtime.log"
    exit 1
  fi
  lazy_host="$WORK/lazy-runtime$EXE"
fi
timeout 30 "$lazy_host" > "$WORK/lazy-hosted.out" 2>&1
lazy_status=$?
if [ "$lazy_status" -eq 1 ]; then
  echo "  hosted lazy initialization: side effect occurred exactly once (status 1)"
else
  echo "  hosted lazy initialization: expected status 1, got $lazy_status"
  diverged=$((diverged + 1))
fi
echo "  fixtures: $passed passed, $waiting waiting (named), $diverged failed"
if [ "$diverged" -gt 0 ] || [ "$passed" -eq 0 ]; then
  status=1
fi

echo
echo "== 3. End to end: each fixture the port lowers identically, built to a native executable and run"
e2e_pass=0
e2e_fail=0
if [ "$HOST_ID" != darwin-arm64 ]; then
  host_limited "globals: AArch64 Mach-O execution and codesign require macOS arm64 ($HOST_ID checks and emits IR)"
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
    if ! codesign -v --strict "$WORK/$name.native" > "$WORK/$name.signature.log" 2>&1; then
      echo "  $name: native signature invalid"
      e2e_fail=$((e2e_fail + 1))
      continue
    fi
    timeout 30 "$WORK/$name.native" > "$WORK/$name.native.out" 2>&1; ns=$?
    timeout 30 "$WORK/$name$EXE" > "$WORK/$name.hosted.out" 2>&1; hs=$?
    expected="$hs"
    case "$name" in
      lowglob_cvar_generic_struct) expected=37 ;;
      lowglob_cvar_lazy_aggregate) expected=1 ;;
      lowglob_cvar_tuple) expected=28 ;;
    esac
    if [ "$ns" = "$hs" ] && [ "$hs" = "$expected" ] && cmp -s "$WORK/$name.native.out" "$WORK/$name.hosted.out"; then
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

# This uses the real prelude's Atomic rather than the empty-prelude stand-in.
# Compile from source through the typed native pipeline, then run both binaries.
echo "== 3b. Real prelude Atomic class variable"
atomic_fixture="$REPO_NATIVE/bench/fixtures/aggregate_cvar_atomic.iyi"
if "$IYI" build -o "$WORK_NATIVE/atomic-hosted$EXE" "$atomic_fixture" > "$WORK/atomic-hosted.log" 2>&1 &&
   "$WORK/compile_native$EXE" "$atomic_fixture" -o "$WORK_NATIVE/atomic.ir" --pipeline typed --prelude --emit ir -O0 > "$WORK/atomic-native.log" 2>&1 &&
   { [ "$HOST_ID" != darwin-arm64 ] ||
     { codesign -v --strict "$WORK/compile_native$EXE" > "$WORK/atomic-signature.log" 2>&1 &&
       "$WORK/compile_native$EXE" "$atomic_fixture" -o "$WORK_NATIVE/atomic-native" --pipeline typed --prelude >> "$WORK/atomic-native.log" 2>&1 &&
       codesign -v --strict "$WORK/atomic-native" >> "$WORK/atomic-signature.log" 2>&1; }; }; then
  timeout 30 "$WORK/atomic-hosted$EXE" > "$WORK/atomic-hosted.out" 2>&1; hs=$?
  if [ "$hs" -ne 0 ] || ! grep -Fxq "atomic class variable: zero then nine" "$WORK/atomic-hosted.out"; then
    echo "  FAIL: hosted atomic class variable returned $hs or unexpected output"
    cat "$WORK/atomic-hosted.out"
    status=1
  elif [ "$HOST_ID" = darwin-arm64 ]; then
    timeout 30 "$WORK/atomic-native" > "$WORK/atomic-native.out" 2>&1; ns=$?
    if [ "$ns" -eq 0 ] && cmp -s "$WORK/atomic-hosted.out" "$WORK/atomic-native.out"; then
      echo "  hosted and signed native: $(cat "$WORK/atomic-native.out") (status 0)"
    else
      echo "  FAIL: atomic class variable native status $ns or output differs"
      cat "$WORK/atomic-native.out"
      status=1
    fi
  else
    echo "  hosted atomic class variable passed; typed AArch64 IR emitted"
  fi
else
  echo "  FAIL: real prelude Atomic source proof did not build or sign"
  for log in "$WORK/atomic-signature.log" "$WORK/atomic-hosted.log" "$WORK/atomic-native.log"; do
    [ ! -f "$log" ] || awk 'NR<=15' "$log"
  done
  status=1
fi

echo
echo "== 4. Mutation proofs: the gate must catch each patch to the ported code"
# The check rebuilds the driver from the patched source and requires every fixture to match the
# hosted module exactly. A build failure marks the gate invalid and cannot count as a caught mutation.
# A mutation proved by a refusal names the fixture, the message and, when it is not refuse_port's, the site.
lowglob_check() {
  local refused_fixture="${1:-}" refused_message="${2:-}" refused_site="${3:-src/compiler/lower/pending.iyi}" rc
  if ! "$IYI" build -o "$WORK_NATIVE/port_m$EXE" "$REPO_NATIVE/bench/selfhost_lower_globals_exercise.iyi" > "$WORK/port_m.build.log" 2>&1; then
    echo "INVALID PROOF: global-lowering driver did not compile"
    cat "$WORK/port_m.build.log"
    return 2
  fi
  "$WORK/port_m$EXE" normalizer-check > "$WORK/normalizer-mut.out" 2>&1
  rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ "$rc" -eq 1 ] &&
       grep -Fxq 'iyi: panic: program global stripped from comparison' "$WORK/normalizer-mut.out" &&
       tr '\\' '/' < "$WORK/normalizer-mut.out" | grep -Fq 'bench/selfhost_lower_globals_exercise.iyi:19'; then
      return 1
    fi
    echo 'INVALID: normalizer check failed outside its expected assertion'
    cat "$WORK/normalizer-mut.out"
    return 2
  fi
  ( . "$REPO/bench/lib/lower_oracle.sh"; oracle_call_checks "$WORK/port_m$EXE" ) || return 1
  for fixture in "$REPO"/bench/fixtures/lowglob_*.iyi; do
    name="$(basename "$fixture" .iyi)"
    rc=0
    "$WORK/port_m$EXE" lower "$(native_path "$fixture")" "$WORK_NATIVE/$name.oracle.ll" > "$WORK/m.out" 2>"$WORK/m.err" || rc=$?
    if [ "$rc" -ne 0 ]; then
      if [ "$name" = "$refused_fixture" ] &&
         expected_refusal "$rc" "$WORK/m.err" "$refused_site" "$refused_message"; then
        echo "decisive: $name: $(refusal_note "$rc" "$WORK/m.err")"
        return 1
      fi
      echo "INVALID: $name mutant did not produce a comparison"
      cat "$WORK/m.out" "$WORK/m.err"
      return 2
    fi
    summary="$(awk '/^SUMMARY/ { print }' "$WORK/m.out")"
    identical="$(echo "$summary" | awk '{ split($2, a, "="); print a[2] }')"
    total="$(echo "$summary" | awk '{ split($3, a, "="); print a[2] }')"
    [ -n "$total" ] && [ "$total" -gt 0 ] && [ "$identical" = "$total" ] && module_same "$WORK/m.out" || return 1
  done
  return 0
}
echo "  the mutation check passes on the unmutated code:"
if lowglob_check && [ ! -e "$WORK/invalid-build" ]; then
  echo "    unmutated: every fixture identical"
prove_mutation "a program global is incorrectly stripped as a build constant" "$REPO/bench/lib/lower_gate.iyi" \
  "        if destination.starts_with?(prefix) && identity_names.includes?(destination[prefix.size..-1])" "        if destination.includes?(marker)" -- lowglob_check || status=1
prove_mutation "indirect calls are left without a function type" "$REPO/bench/lib/lower_oracle.sh" \
  "  if (at == 0) return line" "  if (indirect || at == 0) return line" -- lowglob_check || status=1
prove_mutation "lazy initializer ignores the once flag" "$REPO/bench/fixtures/lowglob_cvar_lazy.iyi" \
  "  if !flag.value" "  if true" -- hosted_once_check || status=1
prove_mutation "a class variable without an initialiser gets an internal global, not hosted's external one" "$REPO/src/compiler/lower/class_var.iyi" \
  $'  global.linkage = Linkage::External\n  global.initializer = low.builder.const_zero(ir)' \
  $'  global.linkage = Linkage::Internal\n  global.initializer = low.builder.const_zero(ir)' -- lowglob_check || status=1
# An `@[ThreadLocal]` class variable assigned without a declared type (lowglob_cvar_tls) is flagged where the declarations
# pass sees the assignment, and the flag is applied where the guess makes the variable. Without either the lowering
# refuses the annotation by name.
prove_mutation "an annotation before a class variable's assignment is not remembered" "$REPO/src/compiler/semantic/top_level.iyi" \
  '      if @pending_annotations.any? { |ann| ann.path.names.last == "ThreadLocal" }' \
  '      if false && @pending_annotations.any? { |ann| ann.path.names.last == "ThreadLocal" }' \
  -- lowglob_check lowglob_cvar_tls '^lower: @\[ThreadLocal\] on class variable @@count: the analysis did not flag it thread-local' || status=1
prove_mutation "a guessed class variable is not flagged thread-local" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '      var.thread_local = true if program.thread_local_class_var?(og.owner, name)' \
  '      var.thread_local = false if program.thread_local_class_var?(og.owner, name)' \
  -- lowglob_check lowglob_cvar_tls '^lower: @\[ThreadLocal\] on class variable @@count: the analysis did not flag it thread-local' || status=1
# A nil value is no initializer (lowglob_cvar_nilable_order, _nilable_tls_nil): the global is declared at the first read.
prove_mutation "a nil-valued class variable's global is declared at its declaration, not at its first read" "$REPO/src/compiler/lower/class_var.iyi" \
  $'  if init.nil? || init.is_a?(NilLiteral)\n    return\n  end\n  node = init.as(ASTNode)' \
  $'  if init.nil? || init.is_a?(NilLiteral)\n    class_var_global(low, cvar) unless init.nil?\n    return\n  end\n  node = init.as(ASTNode)' -- lowglob_check || status=1
# Hosted's get_global_var gives a class variable declared with no value the zero of its type, whatever it is (t18-prv); a
# mutant that refuses the ones that are not a nilable reference as the port once did is caught on D's @@w, the zero union.
prove_mutation "a class variable declared with no value is the zero of its type, not refused" "$REPO/src/compiler/lower/class_var.iyi" \
  $'  if !nilable_reference_type?(cvar.type)\n    return nilable_proc_global(low, cvar, name, cvar_ir_type(low, cvar), st)' \
  $'  if !nilable_reference_type?(cvar.type)\n    refuse_port("lower: class variable #{cvar.name} is declared without an initialiser and is not a nilable reference, proc or union: its zero value is not ported yet (hosted class_var.cr: declare_class_var)")' \
  -- lowglob_check lowglob_cvar_nilable_order '^lower: class variable @@w is declared without an initialiser and is not a nilable reference, proc or union: its zero value is not ported yet \(hosted class_var\.cr: declare_class_var\)$' || status=1
prove_mutation "a pointer class variable is refused" "$REPO/src/compiler/lower/class_var.iyi" \
  "  if !(ir.int? || ir.float? || ir.pointer?)" "  if !(ir.int? || ir.float?)" -- lowglob_check lowglob_cvar_pointer '^lower: class variable @@ptr has an unsupported non-scalar type \(hosted class_var\.cr: initialize_class_var\)$' || status=1
# A generic class's variable is its generic type's (lowglob_cvar_generic_instance): named G(T)::g, and found from an instance.
prove_mutation "a generic class's variable is named by its bare name, not its llvm_name G(T)" "$REPO/src/compiler/lower/globals.iyi" \
  "  spelled = TypeRenderer.render(owner, codegen: true)" \
  "  spelled = owner.full_name" -- lowglob_check || status=1
prove_mutation "a class variable read through a generic instance is looked up on the instance" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    home = home.as(GenericInstanceType).generic_type if home.is_a?(GenericInstanceType)' \
  '    nil' \
  -- lowglob_check lowglob_cvar_generic_instance "^can't infer the type of class variable '@@g' of G\(Int32\)$" src/compiler/semantic/main_visitor.iyi || status=1
prove_mutation "a generic instance's class method looks its class variable up on the instance's metaclass" "$REPO/src/compiler/lower/class_var.iyi" \
  $'    if it.is_a?(GenericInstanceType)\n      it = it.as(GenericInstanceType).generic_type' \
  $'    if false && it.is_a?(GenericInstanceType)\n      it = it.as(GenericInstanceType).generic_type' \
  -- lowglob_check lowglob_cvar_generic_instance '^BUG: no class declares class variable @@g from this scope' src/compiler/lower/class_var.iyi || status=1
prove_mutation "a generic instance's method looks its class variable up outside the generic type" "$REPO/src/compiler/lower/class_var.iyi" \
  "  if ct.is_a?(GenericInstanceType) && ct.as(GenericInstanceType).generic_type.is_a?(ModuleType)" \
  "  if false && ct.is_a?(GenericInstanceType) && ct.as(GenericInstanceType).generic_type.is_a?(ModuleType)" \
  -- lowglob_check lowglob_cvar_generic_instance '^BUG: .*@@h' src/compiler/lower/class_var.iyi || status=1
# An unsigned constant above its signed range prints as LLVM prints it, signed (lowglob_cvar_unsigned).
prove_mutation "a narrow integer constant prints unsigned, not as LLVM's signed reading" "$REPO/src/compiler/ir/printer.iyi" \
  "      return signed_at_width(i.aux_int, i.type.bits).to_s unless i.type.bits == 1" \
  "      return i.aux_int.to_s unless i.type.bits == 1" -- lowglob_check || status=1
# An untyped class variable whose value calls a class method takes the method's declared return type
# (lowglob_cvar_guess_class_method); without that guess a def with a declared return type cannot read it.
prove_mutation "a class-method call's declared return type is not a guess" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '      guessed = guess_from_class_method(obj_type.as(Type), node)' \
  '      guessed = nil.as(Type?)' -- lowglob_check lowglob_cvar_guess_class_method "^can't infer the type of class variable '@@(x|y)' of (A|B)$" src/compiler/semantic/main_visitor.iyi || status=1
# A mixed-signedness comparison with a literal tests the literal against zero; the hosted builder folds that to an i1
# constant (lowglob_cvar_unsigned_compare).
prove_mutation "a comparison of two integer constants is an instruction, not hosted's folded constant" "$REPO/src/compiler/ir/builder.iyi" \
  $'    b = right.aux_int\n    if bits < 64\n      padding = 64 - bits' \
  $'    b = right.aux_int\n    return nil if bits > 0\n    if bits < 64\n      padding = 64 - bits' -- lowglob_check || status=1
# A number literal without a suffix takes the declared type it fits (`@@b : UInt8 = 200`, hosted check_automatic_cast).
prove_mutation "a declared class variable's unsuffixed literal keeps Int32" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'        if cast = autocast_number_literal(val, decl_type)\n          val_type = set_type(val, cast)' \
  $'        if false && (cast = autocast_number_literal(val, decl_type))\n          val_type = set_type(val, cast)' \
  -- lowglob_check lowglob_cvar_unsigned_compare "^class variable '@@b' of [A-Za-z]+ must be UInt8, not Int32$" src/compiler/semantic/main_visitor.iyi || status=1
# A class method with no declared return type is guessed from its body in hosted (C's `@@z = Cnt.five`): the class
# variable is declared, not refused as one no guess reads.
prove_mutation "a class variable whose value hosted guesses from a method body is refused" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '    type = guess_method_body(defs[0].body)' \
  '    type = nil.as(Type?)' -- lowglob_check lowglob_cvar_unsigned_compare "^can't infer the type of class variable '@@z' of C$" src/compiler/semantic/main_visitor.iyi || status=1
# A class-body value that is a macro call is guessed from its expansion in hosted (lowglob_cvar_macro_value): the
# declaration pass reads an assignment's value as hosted's top-level pass does (the pipeline gate proves that read for
# a top-level call), so the variable is declared from its expansion before any typed reader (T.t) is typed.
prove_mutation "a class variable's macro-call value is not expanded before the type guess" "$REPO/src/compiler/semantic/top_level.iyi" \
  "    accept_nested(node.value) unless node.target.is_a?(Path)" "    nil" \
  -- lowglob_check lowglob_cvar_macro_value "^can't infer the type of class variable '@@(x|y|w|t|m)' of (T|M)$" src/compiler/semantic/main_visitor.iyi || status=1
# Inside the value, a call's receiver is read too: `@@y = (lit &+ 1)`.
prove_mutation "a macro call that is a call's receiver in a class variable's value is not expanded before the guess" "$REPO/src/compiler/semantic/top_level.iyi" \
  "      accept_nested(obj)" "      nil" \
  -- lowglob_check lowglob_cvar_macro_value "^can't infer the type of class variable '@@y' of T$" src/compiler/semantic/main_visitor.iyi || status=1
# A macro written in a class body is found from its class methods and class-variable values (hosted keeps it on the
# metaclass): M's `@@m = inner` and `def self.y; inner; end`. A class method's lookup goes through the instance type
# (lookup_call_macro?, proved by lower_core's lowconst_scope_macro); MetaclassType#lookup_call_macro_in_scope? is not
# called for a metaclass scope, so no mutant of it can be caught.
# Cleanup puts a macro call's expansion in its place: a literal expansion is a class variable's simple literal (T's
# `@@x = lit` has no initialiser function) and a def body that expands to a literal is inlined (M.y). Both inline_body
# and literal_body? read the call's expansion, so the mutant turns off both readings: either alone answers for the other.
prove_mutation "a class variable whose macro call expands to a literal gets an initialiser function" "$REPO/src/compiler/lower/class_var.iyi" \
  "    elsif node.is_a?(Call) && (expanded = node.as(Call).expanded)" \
  "    elsif false && node.is_a?(Call) && (expanded = node.as(Call).expanded)" -- lowglob_check || status=1
prove_mutation_all "a def whose body is a macro call expanding to a literal is called, not inlined" "$REPO/src/compiler/lower/call.iyi" \
  "body.is_a?(Compiler::Syntax::Ast::Call) && (expanded" \
  "false && body.is_a?(Compiler::Syntax::Ast::Call) && (expanded" -- lowglob_check || status=1
# An integer literal a float type takes is a float constant (lowglob_cvar_widened_literal): in a class variable's
# global initializer, and where codegen visits it (a nilable class variable's initialiser, an instance variable, a local).
prove_mutation "an integer literal retyped to Float64 is a class variable's integer constant" "$REPO/src/compiler/lower/const.iyi" \
  '    if ir.float? || text.includes?(".")' '    if text.includes?(".")' \
  -- lowglob_check lowglob_cvar_widened_literal '^a ConstInt needs an integer type, not double$' src/compiler/ir/builder.iyi || status=1
prove_mutation "an integer literal retyped to Float64 lowers as an integer constant" "$REPO/src/compiler/lower/lower.iyi" \
  '  if ir.float? || node.value.includes?(".")' '  if node.value.includes?(".")' \
  -- lowglob_check lowglob_cvar_widened_literal '^a ConstInt needs an integer type, not double$' src/compiler/ir/builder.iyi || status=1
# An assignment after the declaration casts a literal too (hosted type_assign): `@@u = 201` to UInt8, `@kv = 3` to Float64.
prove_mutation "an assignment's literal keeps Int32 against a declared variable" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  "    if cast = autocast_number_literal(value, declared)" \
  "    if false && (cast = autocast_number_literal(value, declared))" \
  -- lowglob_check lowglob_cvar_widened_literal "^(class variable '@@u' of [A-Za-z]+ must be UInt8, not Int32|instance variable '@kv' of K must be Float64, not Int32)$" src/compiler/semantic/main_visitor.iyi || status=1
# A subclass reads and writes its own copy of an inherited class variable (lowglob_cvar_subclass_copy, and the lazy copy
# in lowglob_cvar_lazy_inherited).
prove_mutation "a superclass's method typed for a subclass uses the superclass's global" "$REPO/src/compiler/lower/class_var.iyi" \
  "  o = class_var_start(scope)" "  o = class_var_start(scope).class_var_holder(name).as(ModuleType)" -- lowglob_check || status=1
# A subclass's copy of a @[ThreadLocal] class variable is thread-local as its origin is, though a fully typed def made
# the copy before the typer reached the annotation (lowglob_cvar_tls_inherited).
prove_mutation "a subclass's copy of a thread-local class variable is a plain global" "$REPO/src/compiler/lower/class_var.iyi" \
  "  if cvar.thread_local
    # Hosted declare_thread_local" \
  "  if cvar.thread_local && name == cvar_global_name(class_var_start(class_var_scope(low)).class_var_holder(cvar.name).as(ModuleType), cvar.name)
    # Hosted declare_thread_local" -- lowglob_check || status=1
# A lazily initialised @[ThreadLocal] class variable's initialised flag is thread-local too: Base's own (read before its
# declaration) and Sub's copy (lowglob_cvar_lazy_tls). A plain flag tells a second thread its slot is initialised.
prove_mutation "a thread-local class variable's initialised flag is a plain global" "$REPO/src/compiler/lower/class_var.iyi" \
  "  f.tls = cvar_tls_model(low) if cvar.thread_local" "  f.tls = TlsModel::None" -- lowglob_check || status=1
# Declared before every read, each thread still computes it: hosted's one call at the declaration runs on one thread.
tls_start_mutant() {
  if ! "$IYI" build -o "$WORK_NATIVE/port_m$EXE" "$REPO_NATIVE/bench/selfhost_lower_globals_exercise.iyi" > "$WORK/port_m.build.log" 2>&1; then
    echo "INVALID PROOF: global-lowering driver did not compile"
    cat "$WORK/port_m.build.log"
    return 2
  fi
  tls_start_check "$WORK/port_m$EXE"
}
prove_mutation "a thread-local class variable declared before its reads starts on the program's first thread alone" "$REPO/src/compiler/lower/class_var.iyi" \
  "  if st.read || each_thread_initializes?(low, cvar)" "  if st.read" -- tls_start_mutant || status=1
# A guessed class variable assigned only in a def is nilable (Late's `@@x`), so it needs no initializer.
prove_mutation "a class variable guessed only in a def is not nilable" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "      var.var_type = program.type_merge(var.type, program.nil_type) unless og.class_outside.includes?(name)" \
  "      var.var_type = program.type_merge(var.type, program.nil_type) if false" \
  -- lowglob_check lowglob_cvar_subclass_copy "^class variable '@@x' of Late is not nilable \(it's Int32\) so it must have an initializer$" src/compiler/semantic/main_visitor.iyi || status=1
prove_mutation "a generic aggregate class variable is refused" "$REPO/src/compiler/lower/class_var.iyi" \
  '  return low.typer.llvm_type(cvar.type) if passed_by_value?(cvar.type)' \
  '  return low.typer.llvm_type(cvar.type) if cvar.type.is_a?(ClassType) && cvar.type.struct?' -- lowglob_check lowglob_cvar_generic_struct '^lower: class variable @@zero has an unsupported non-scalar type \(hosted class_var\.cr: initialize_class_var\)$' || status=1
prove_mutation "an aggregate class variable starts undefined instead of zero" "$REPO/src/compiler/lower/class_var.iyi" \
  '      global.initializer = low.builder.const_zero(ir)'$'\n''      value_type = low.analysed.type_of?(node).as(Type)' \
  '      global.initializer = low.builder.const_undef(ir)'$'\n''      value_type = low.analysed.type_of?(node).as(Type)' -- lowglob_check || status=1
prove_mutation "an aggregate initializer stores the old global instead of its result" "$REPO/src/compiler/lower/class_var.iyi" \
  '      global.initializer = low.builder.const_zero(ir)'$'\n''      value_type = low.analysed.type_of?(node).as(Type)'$'\n''      assign(low, global, cvar.type, value_type, val)' \
  '      global.initializer = low.builder.const_zero(ir)'$'\n''      value_type = low.analysed.type_of?(node).as(Type)'$'\n''      assign(low, global, cvar.type, value_type, global)' -- lowglob_check || status=1
prove_mutation "a class variable initializer loses its declaring scope" "$REPO/src/compiler/lower/class_var.iyi" \
  '  context = LowerContext.new(fn, fun_type, declaring, LowerVars.new)' \
  '  context = LowerContext.new(fn, fun_type, nil, LowerVars.new)' -- lowglob_check \
  lowglob_cvar_lazy_aggregate '^BUG: the analysed program has no class variable @@ran in main ' src/compiler/lower/class_var.iyi || status=1
prove_mutation "an aggregate class variable is loaded instead of read by address" "$REPO/src/compiler/lower/class_var.iyi" \
  "  low.last = to_lhs(low, class_var_pointer(low, cvar), cvar.type)" \
  "  low.last = load_aligned(low, cvar_ir_type(low, cvar), class_var_pointer(low, cvar))" -- lowglob_check || status=1
prove_mutation "a by-value constant is loaded instead of read by address" "$REPO/src/compiler/lower/const.iyi" \
  "    low.last = to_lhs(low, address, low.analysed.type_of?(c.value).as(Type))" \
  "    low.last = load_aligned(low, ir, address)" -- lowglob_check \
  lowglob_const_large_struct '^lower: visit\(an indirectly passed Large argument held as a value' || status=1
prove_mutation "a constant passed indirectly is refused" "$REPO/src/compiler/lower/const.iyi" \
  "  if !passed_by_value?(t)
    refuse_port(\"lower: constant #{const.full_name} requires an unsupported aggregate initializer" \
  "  if !passed_by_value?(t) || low.typer.passed_indirectly?(t)
    refuse_port(\"lower: constant #{const.full_name} requires an unsupported aggregate initializer" -- lowglob_check lowglob_const_large_struct '^lower: constant VALUE requires an unsupported aggregate initializer' || status=1
prove_mutation "a constant passed indirectly is stored as a variable is, its holes cleared" "$REPO/src/compiler/lower/const.iyi" \
  "    if low.typer.passed_indirectly?(t)
      # Hosted create_initialize_const_function" "    if false
      # Hosted create_initialize_const_function" -- lowglob_check || status=1
prove_mutation "the copy into a constant passed indirectly assumes no overlap" "$REPO/src/compiler/lower/const.iyi" \
  "      copy_value(low, global, val, t, false)" "      copy_value(low, global, val, t, true)" -- lowglob_check || status=1
prove_mutation "a module class variable is refused as non-class" "$REPO/src/compiler/lower/class_var.iyi" \
  "  if !o.is_a?(ClassType) && !own_module_read && " \
  "  if !o.is_a?(ClassType) || " -- lowglob_check lowglob_cvar_module '^lower: class variable @@value is read from M, which is not a class: its owner is not ported yet \(hosted class_var\.cr: class_var_global_name\)$' || status=1
prove_mutation "a type path returns zero instead of its type id" "$REPO/src/compiler/lower/const.iyi" \
  "    low.last = type_id_value(low, typ.as(Type))" \
  "    low.last = low.builder.const_int(low.module.types.int32, 0_i64)" -- lowglob_check || status=1
prove_mutation "a floating constant global is initialized to zero" "$REPO/src/compiler/lower/const.iyi" \
  "    global.initializer = float_constant(low, ir, const.value.as(NumberLiteral).value)" \
  "    global.initializer = low.builder.const_float(ir, 0.0)" -- lowglob_check || status=1
prove_mutation "a symbol constant global has the wrong index" "$REPO/src/compiler/lower/const.iyi" \
  "    global.initializer = low.builder.const_int(ir, symbol_index(low, const.value.as(SymbolLiteral).value).to_i64)" \
  "    global.initializer = low.builder.const_int(ir, 1_i64)" -- lowglob_check || status=1
prove_mutation "a symbol class variable does not retain its literal index" "$REPO/src/compiler/lower/class_var.iyi" \
  "    value = low.builder.const_int(ir, symbol_index(low, node.as(SymbolLiteral).value).to_i64)" \
  "    value = low.builder.const_int(ir, symbol_index(low, node.as(SymbolLiteral).value).to_i64 + 1_i64)" -- lowglob_check || status=1
prove_mutation "a namespaced class variable loses its qualified owner" "$REPO/src/compiler/lower/globals.iyi" \
  "  spelled = TypeRenderer.render(owner, codegen: true)" \
  "  spelled = owner.name" -- lowglob_check || status=1
prove_mutation "a literal integer constant is one more than its value" "$REPO/src/compiler/lower/const.iyi" \
  "    return low.builder.const_int(ir, text.to_i64)" \
  "    return low.builder.const_int(ir, text.to_i64 + 1_i64)" -- lowglob_check || status=1
prove_mutation "a true Bool constant is false" "$REPO/src/compiler/lower/const.iyi" \
  "      return int1(low, 1_i64)" "      return int1(low, 0_i64)" -- lowglob_check || status=1
prove_mutation "a literal constant is initialized at runtime rather than inlined" "$REPO/src/compiler/lower/const.iyi" \
  "  return value unless value.nil?" \
  "  return nil unless value.nil?" -- lowglob_check || status=1
prove_mutation "the initialiser is not called at the assignment" "$REPO/src/compiler/lower/const.iyi" \
  '  low.builder.call(ft, fn.as(Function), [] of Value, "")' \
  '  low.builder.const_int(low.module.types.int(1), 0_i64)' -- lowglob_check || status=1
prove_mutation "a constant with a constant value is stored at run time, not folded" "$REPO/src/compiler/lower/const.iyi" \
  "  if val.is_a?(Inst) && (val.as(Inst).op == Op::ConstInt || val.as(Inst).op == Op::ConstFloat)" "  if false" -- lowglob_check || status=1
prove_mutation "a read of an initialised constant is not a load" "$REPO/src/compiler/lower/const.iyi" \
  "    low.last = load_aligned(low, ir, address)" "    low.last = llvm_nil(low)" -- lowglob_check || status=1
prove_mutation "the constant initialiser has the C convention, not iyi" "$REPO/src/compiler/lower/const.iyi" \
  "  fn.call_convention = CallConv::Iyi" "  fn.call_convention = CallConv::C" -- lowglob_check || status=1
prove_mutation "a class variable read is not a load of its global" "$REPO/src/compiler/lower/class_var.iyi" \
  "  low.last = to_lhs(low, class_var_pointer(low, cvar), cvar.type)" "  low.last = llvm_nil(low)" -- lowglob_check || status=1
prove_mutation "a literal class variable is initialised by a function, not stored at its declaration" "$REPO/src/compiler/lower/class_var.iyi" \
  "  if simple_literal?(cvar, node)" "  if false" -- lowglob_check || status=1
# A class variable written twice in a class body (lowglob_cvar_replaced_*): hosted discards the replaced declaration
# or assignment, so the kept value is initialised once, at its own site, and its global declared there.
prove_mutation "a replaced class-variable assignment initialises the variable too" "$REPO/src/compiler/lower/class_var.iyi" \
  "  if !replaced_cvar_initializer?(low, node.value)" "  if true" -- lowglob_check || status=1
prove_mutation "a replaced class-variable declaration initialises the variable too" "$REPO/src/compiler/lower/class_var.iyi" \
  "  if value.nil? || !replaced_cvar_initializer?(low, value.as(ASTNode))" "  if true" -- lowglob_check || status=1
prove_mutation "a class-body value the type guess cannot read does not replace the guessed one's initializer" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "      unguessed.initializer = value" "      nil" -- lowglob_check || status=1
# A literal of a union-typed class variable (lowglob_cvar_nilable_bool, _literal) is stored by its function.
prove_mutation "a literal of a nilable class variable becomes the global's constant" "$REPO/src/compiler/lower/class_var.iyi" \
  '  if !declared.nil? && primitive_kind(declared.as(Type)) == ""' "  if false" -- lowglob_check || status=1
prove_mutation "a union global's type id is reached by a GEP instruction, not the global" "$REPO/src/compiler/lower/cast.iyi" \
  "  return union_pointer if union_pointer.is_a?(Global)" "  return union_pointer if false" -- lowglob_check || status=1
prove_mutation "a union global's value area is a GEP instruction, not a constant expression" "$REPO/src/compiler/lower/cast.iyi" \
  $'  if union_pointer.is_a?(Global)\n    return low.builder.const_gep' $'  if false\n    return low.builder.const_gep' -- lowglob_check || status=1
# A constant only a def nothing calls reads is used, since the definition probes type that def, but no code that runs
# reads it: hosted writes no initialiser for it (codegen_assign(Path), Program#iyi_mark_reached_constants).
# lowglob_const_unreached prints "RF" and exits 152, lowglob_const_unreached_proc prints "L" and exits 76. Each mutant
# initialises a constant that no code that runs reads.
prove_mutation "a used constant nothing that runs reads is initialised at its declaration" "$REPO/src/compiler/lower/const.iyi" \
  "  if !nil_const?(c) && c.used? && low.analysed.program.const_reached?(c)" "  if !nil_const?(c) && c.used?" -- lowglob_check || status=1
prove_mutation "a definition probe's call counts as code that runs" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  "    return if @reach_probing && @reach_owner == 0_u64
    @program.note_reach_call(@reach_owner, call)" "    @program.note_reach_call(@reach_owner, call)" -- lowglob_check || status=1
prove_mutation "a proc literal's body counts as code that runs" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    inner.reach_owner = @reach_owner\n    # Unlike a fun body' $'    inner.reach_owner = 0_u64\n    # Unlike a fun body' -- lowglob_check || status=1
# A string constant a read typed gets its global at the program's start (hosted initialize_simple_constants walks
# const_initializers); one nothing reads is never typed and gets none (hosted type_assign(Path) only binds it).
cat > "$WORK/startup-only.iyi" <<'IYI'
STARTUP_ONLY = "boot"
STARTUP_UNREAD = "idle"
lib LibC
  fun exit(status : Int32) : NoReturn
end
x = STARTUP_ONLY
LibC.exit(0)
IYI
startup_target=()
startup_output="$WORK_NATIVE/startup-host$EXE"
if [ "$HOST_ID" != darwin-arm64 ]; then
  startup_target=(--cross-compile --target aarch64-apple-darwin)
  startup_output="$WORK_NATIVE/startup-host.o"
fi
startup_string_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/startup-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_globals_exercise.iyi" > "$WORK/startup-mut.build.log" 2>&1; then
    echo 'INVALID: startup-string driver did not build'
    cat "$WORK/startup-mut.build.log"
    return 2
  fi
  if ! "$WORK/startup-mut$EXE" emit "$WORK_NATIVE/startup-only.iyi" "$WORK_NATIVE/startup.oracle.ll" > "$WORK/startup-mut.ir" 2>"$WORK/startup-mut.err"; then
    # A string constant left out of the program's start is initialised at its read, which needs the program's once
    # entry: the empty prelude's (`__crystal_once`, lower/const.iyi run_once) named refusal of it is the difference.
    if [ -f "$WORK/startup.baseline" ] && grep -q '__crystal_once is not declared in the module' "$WORK/startup-mut.err"; then
      echo 'decisive: STARTUP_ONLY is initialised at its read (__crystal_once refused)'
      return 1
    fi
    echo 'INVALID: startup-string fixture did not lower'
    cat "$WORK/startup-mut.err"
    return 2
  fi
  [ -s "$WORK/startup-mut.ir" ] || { echo 'INVALID: startup-string IR is empty'; return 2; }
  if grep -Eq '^@("?STARTUP_UNREAD"?) =' "$WORK/startup-mut.ir"; then
    echo 'decisive: a string constant nothing reads has a global'
    return 1
  fi
  if grep -Eq '^@("?STARTUP_ONLY"?) =' "$WORK/startup-mut.ir"; then return 0; fi
  if [ -f "$WORK/startup.baseline" ]; then
    echo 'decisive: STARTUP_ONLY global is absent from startup IR'
    return 1
  fi
  echo 'INVALID: the clean startup-string global is absent'
  return 2
}
if "$IYI" build ${startup_target[@]+"${startup_target[@]}"} --prelude empty --emit llvm-ir --no-debug -o "$startup_output" "$WORK_NATIVE/startup-only.iyi" > "$WORK/startup-host.log" 2>&1 &&
   [ -s "$WORK/startup-host.ll" ] &&
   awk "$CALL_TYPES" "$WORK/startup-host.ll" > "$WORK/startup.oracle.ll" &&
   "$WORK/port$EXE" lower "$WORK_NATIVE/startup-only.iyi" "$WORK_NATIVE/startup.oracle.ll" > "$WORK/startup-baseline.out" 2>"$WORK/startup-baseline.err" &&
   awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); if (a[2] == b[2] && b[2] > 0 && c[2] == 1) ok=1 } END { exit !ok }' "$WORK/startup-baseline.out" &&
   startup_string_check; then
  : > "$WORK/startup.baseline"
  prove_mutation "a string constant's global is not emitted at the program's start" "$REPO/src/compiler/lower/const.iyi" \
    '        initialize_simple_const(low, const)' \
    '        initialize_simple_const(low, const) unless string_const?(const)' -- startup_string_check || status=1
else
  echo 'FAIL: startup-string baseline does not match the hosted module'
  cat "$WORK/startup-host.log" "$WORK/startup-baseline.err" 2>/dev/null
  status=1
fi
prove_mutation "a string constant's global is initialised with null, not its address" "$REPO/src/compiler/lower/const.iyi" \
  "global.initializer = str.as(Value)" \
  "global.initializer = low.builder.const_null(ir)" -- lowglob_check || status=1
prove_mutation "a string constant's assignment initialises it a second time" "$REPO/src/compiler/lower/const.iyi" \
  "if string_const?(c)" \
  "if false" -- lowglob_check || status=1
prove_mutation "a class variable assignment in a method stores the global's address, not the value" "$REPO/src/compiler/lower/class_var.iyi" \
  "  assign(low, ptr, cvar.type, value_type, value)" \
  "  assign(low, ptr, cvar.type, value_type, ptr)" -- lowglob_check || status=1
prove_mutation "a nilable reference class variable's global has no null initialiser" "$REPO/src/compiler/lower/class_var.iyi" \
  "    g.initializer = low.builder.const_null(ir)" "    g.initializer = nil" -- lowglob_check || status=1
prove_mutation "a typed @[ThreadLocal] class variable is lowered as a plain global (its flag is ignored)" "$REPO/src/compiler/lower/class_var.iyi" \
  "  if cvar.thread_local" "  if false" -- lowglob_check || status=1
prove_mutation "a thread-local class variable is read through its global, not its accessor" "$REPO/src/compiler/lower/class_var.iyi" \
  "  thread_local_address(low, cvar, name, g)" "  g" -- lowglob_check || status=1
prove_mutation "a UInt64 literal above Int64 max loses its sign bit" "$REPO/src/compiler/lower/const.iyi" \
  ".to_i64 &- 9223372036854775807_i64 &- 1_i64" ".to_i64" -- lowglob_check || status=1
prove_mutation "a namespaced constant is named by its bare name, not its full name" "$REPO/src/compiler/lower/const.iyi" \
  "  return const.full_name" "  return const.name" -- lowglob_check || status=1
cvar_literal_type_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/cvar-type$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/cvar-type.build.log" 2>&1; then
    echo 'INVALID: class-variable type probe did not build'
    cat "$WORK/cvar-type.build.log"
    return 2
  fi
  if ! "$WORK/cvar-type$EXE" cvar-initializer-types "$REPO_NATIVE/bench/fixtures/lowglob_const_uint64.iyi" "$WORK_NATIVE/lowglob_const_uint64.oracle.ll" > "$WORK/cvar-type.out" 2>"$WORK/cvar-type.err"; then
    echo 'INVALID: class-variable type probe failed'
    cat "$WORK/cvar-type.out" "$WORK/cvar-type.err"
    return 2
  fi
  if grep -Fxq 'CVAR-TYPES global=i64 initializer=i64' "$WORK/cvar-type.out"; then return 0; fi
  if [ -f "$WORK/cvar-type.baseline" ] && grep -Fxq 'CVAR-TYPES global=i64 initializer=i128' "$WORK/cvar-type.out"; then
    echo 'decisive: UInt64 class variable was initialized with an i128 literal'
    return 1
  fi
  echo 'INVALID: class-variable type probe did not produce an expected type pair'
  cat "$WORK/cvar-type.out"
  return 2
}
if cvar_literal_type_check; then
  : > "$WORK/cvar-type.baseline"
  prove_mutation "a typed class variable's literal ignores its declared type" "$REPO/src/compiler/lower/class_var.iyi" \
    '    value = literal_of_type(low, node, declared)' \
    '    value = literal_of_type(low, node, cvar.name == "@@big" ? low.analysed.program.lookup_type("Int128").as(Type) : declared)' -- cvar_literal_type_check || status=1
else
  echo 'FAIL: class-variable initializer type baseline differs'
  status=1
fi
prove_mutation "pointerof of a class variable is refused" "$REPO/src/compiler/lower/lower.iyi" \
  "    if exp.is_a?(ClassVar)" \
  "    if false" -- lowglob_check lowglob_cvar_pointer '^lower: visit\(pointerof of a ClassVar \(hosted codegen\.cr: visit\(PointerOf\)\)\) \(hosted codegen\.cr\) is not ported yet$' || status=1
prove_mutation "a float class-variable literal is not stored" "$REPO/src/compiler/lower/const.iyi" \
  "    return float_constant(low, low.typer.llvm_type(typ), text)" \
  "    return nil" -- lowglob_check lowglob_cvar_float '^lower: class variable @@f has a literal initialiser that is not an integer, Bool or Char \(hosted class_var\.cr: initialize_class_var\)$' || status=1
prove_mutation "a class variable initializer stores null instead of its value" "$REPO/src/compiler/lower/class_var.iyi" \
  $'      global.initializer = low.builder.const_null(ir)\n      value_type = low.analysed.type_of?(node).as(Type)\n      assign(low, global, cvar.type, value_type, val)' \
  $'      global.initializer = low.builder.const_null(ir)\n      value_type = low.analysed.type_of?(node).as(Type)\n      assign(low, global, cvar.type, value_type, low.builder.const_null(ir))' -- lowglob_check || status=1
prove_mutation "the initialiser function is not passed to once" "$REPO/src/compiler/lower/const.iyi" \
  '  given = [flag.as(Value), fn.as(Value)] of Value' \
  '  given = [flag.as(Value), flag.as(Value)] of Value' -- lowglob_check || status=1
else
  echo "    FAIL: the unmutated code does not pass the check; mutations were not run"
  status=1
fi
[ ! -e "$WORK/invalid-build" ] || status=1


echo
if [ "$status" -eq 0 ]; then
  echo "lower globals gate: OK"
else
  echo "lower globals gate: FAILED"
fi
exit "$status"
