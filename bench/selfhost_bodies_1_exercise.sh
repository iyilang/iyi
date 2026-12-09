#!/usr/bin/env bash
# Body-typing fixtures (bench/fixtures/sem_bodies_*.iyi), S1d, the first half of the
# gate: each fixture is analysed by the hosted compiler's oracle and by the
# port's typed dump (src/compiler/tools/typed_dump.iyi), both built by
# bench/lib/selfhost_bodies.sh. A fixture's matched count is the number of oracle
# lines the port prints identically. Its floor (bench/selfhost_bodies.floor) may only
# rise.
#
# This part checks every fixture against its floor, then makes the body checks
# and mutation proofs up to "a refused body with declared return is cached",
# but for those from "a recursive call targets the instance still being typed"
# on, which part 4 makes. Parts 2, 3 and 4 make the rest;
# bench/lib/selfhost_bodies.sh holds their setup.
#
#   bash bench/selfhost_bodies_1_exercise.sh
#
# Environment:
#   BODIES_RAISE=1   write each floor up to the measured count (never lower)
#
# Exit status 0 when every fixture reaches its floor and every check and proof
# holds, 1 otherwise.
set -u
set -o pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/selfhost_bodies.sh" || exit 1


echo
echo "== 2. Each body fixture: the port's typed nodes against the oracle's"
for fixture in "$REPO"/bench/fixtures/sem_bodies_*.iyi; do
  rel="bench/fixtures/$(basename "$fixture")"
  # pointer_set defines Pointer#value= in the file. The prelude already has that
  # method, so this fixture is analysed alone.
  if [ "$(basename "$fixture")" = "sem_bodies_ensure.iyi" ]; then
    cp "$fixture" "$WORK/ensure.cr"
    "$ORACLE" --bare "$WORK_NATIVE/ensure.cr" > "$WORK/o.txt" 2> "$WORK/o.err"
  elif [ "$(basename "$fixture")" = "sem_bodies_pointer_set.iyi" ]; then
    "$ORACLE" --bare "$(native_path "$fixture")" > "$WORK/o.txt" 2> "$WORK/o.err"
  else
    "$ORACLE" "$(native_path "$fixture")" > "$WORK/o.txt" 2> "$WORK/o.err"
  fi
  if [ $? -ne 0 ]; then
    printf '%s\t%s\t%s\n' "$rel" 0 "ORACLE: $(head -n 1 "$WORK/o.err")" >> "$RESULTS"
    continue
  fi
  sort "$WORK/o.txt" > "$WORK/o.sorted"
  nodes=$(wc -l < "$WORK/o.sorted" | tr -d ' ')
  port_args=()
  if [ "$(basename "$fixture")" = "sem_bodies_defer.iyi" ]; then
    port_args=(--iyi-defer)
  fi
  if "$TYPED" "${port_args[@]}" "$(native_path "$fixture")" "$REPO_NATIVE/src" > "$WORK/p.txt" 2> "$WORK/p.err"; then
    sort "$WORK/p.txt" > "$WORK/p.sorted"
    matched=$(comm -12 "$WORK/o.sorted" "$WORK/p.sorted" | wc -l | tr -d ' ')
  else
    matched=0
  fi
  printf '%s\t%s\t%s\n' "$rel" "$matched" "of $nodes oracle nodes" >> "$RESULTS"
done
awk -F'\t' '{ printf "  %-42s matched %4s  %s\n", $1, $2, $3 }' "$RESULTS"

echo
echo "== 3. Checking each fixture against its floor"
: > "$WORK/floor.new"
while IFS=$'\t' read -r rel matched note; do
  floor=$(awk -v r="$rel" '$1 == r { print $2 }' "$FLOOR_FILE" 2>/dev/null)
  floor=${floor:-0}
  if [ "$matched" -lt "$floor" ]; then
    echo "  BELOW FLOOR: $rel matched $matched, floor $floor. A regression: restore the typing or lower nothing."
    status=1
    keep=$floor
  elif [ "$matched" -gt "$floor" ]; then
    if [ "$RAISE" = 1 ]; then
      echo "  raised: $rel $floor to $matched"
      keep=$matched
    else
      echo "  RAISE THE FLOOR: $rel matched $matched, floor $floor (BODIES_RAISE=1)."
      status=1
      keep=$floor
    fi
  else
    keep=$floor
  fi
  case "$note" in ORACLE*)
    echo "  ORACLE: $rel: $note"
    status=1
    ;;
  esac
  printf '%s %s\n' "$rel" "$keep" >> "$WORK/floor.new"
done < "$RESULTS"

if [ "$RAISE" = 1 ]; then
  {
    echo "# body-typing fixture floors: <repo-relative fixture> <matched oracle nodes>."
    echo "# A count may only rise. Raise with: BODIES_RAISE=1 bash bench/selfhost_bodies_1_exercise.sh"
    sort "$WORK/floor.new"
  } > "$FLOOR_FILE"
fi

echo
echo "== 2b. The def-instance cache: one def at five call sites is three typed instances"
cache_fx="$REPO/bench/fixtures/sem_bodies_instance_cache.iyi"
cache_count=$("$TYPED" --instances "$(native_path "$cache_fx")" "$REPO_NATIVE/src" 2>/dev/null | awk '/^typed instances:/ { print $3 }')
echo "  sem_bodies_instance_cache.iyi typed instances: ${cache_count:-none} (expected 3)"
if [ "${cache_count:-}" != 3 ]; then
  echo "  CACHE: expected 3 typed instances, got ${cache_count:-none}"
  status=1
fi
refused_cache_count=$("$TYPED" --instances "$REPO_NATIVE/bench/fixtures/bodies_refused_cache.iyi" "$REPO_NATIVE/src" 2>/dev/null | awk '/^typed instances:/ { print $3 }')
echo "  bodies_refused_cache.iyi typed instances: ${refused_cache_count:-none} (expected 1)"
if [ "${refused_cache_count:-}" != 1 ]; then
  echo "  CACHE: refused declared-return body was instantiated more than once"
  status=1
fi
named_cache_count=$("$TYPED" --instances "$REPO_NATIVE/bench/fixtures/sem_bodies_named_instance_cache.iyi" "$REPO_NATIVE/src" 2>/dev/null | awk '/^typed instances:/ { print $3 }')
echo "  named instance cache: ${named_cache_count:-none} (expected 8)"
if [ "${named_cache_count:-}" != 8 ]; then status=1; fi
fanout_count=$("$TYPED" --instances "$REPO_NATIVE/bench/fixtures/sem_bodies_named_recursion_fanout.iyi" "$REPO_NATIVE/src" 2>/dev/null | awk '/^typed instances:/ { print $3 }')
echo "  named recursion fanout: ${fanout_count:-none} (expected 5)"
if [ "${fanout_count:-}" != 5 ]; then status=1; fi
forward_recursion_count=$("$TYPED" --instances "$REPO_NATIVE/bench/fixtures/sem_bodies_forward_recursion.iyi" "$REPO_NATIVE/src" 2>/dev/null | awk '/^typed instances:/ { print $3 }')
echo "  forwarded recursion: ${forward_recursion_count:-none} (expected 4)"
if [ "${forward_recursion_count:-}" != 4 ]; then status=1; fi
forward_controls_count=$("$TYPED" --instances "$REPO_NATIVE/bench/fixtures/sem_bodies_forward_controls.iyi" "$REPO_NATIVE/src" 2>/dev/null | awk '/^typed instances:/ { print $3 }')
echo "  forwarded block controls: ${forward_controls_count:-none} (expected 7)"
if [ "${forward_controls_count:-}" != 7 ]; then status=1; fi

echo
echo "== 2d. Program defs share instances across callers without shadowing methods"
owner_fixture="$REPO/bench/fixtures/bodies_program_owner.iyi"
owner_probe="$WORK/program_owner_probe$EXE"
owner_expected="$WORK/program_owner.expected"
printf '%s\n' '*owner_probe<Int32>:Int32' '*owner_probe<String>:String' '*OwnerShadow#owner_probe<Int32>:Bool' | sort > "$owner_expected"
"$IYI" build -o "$(native_path "$owner_probe")" "$REPO_NATIVE/bench/selfhost_program_owner_probe.iyi" > "$WORK/owner_build.log" 2>&1 || {
  cat "$WORK/owner_build.log"
  echo "  OWNER: failed to build probe"
  exit 1
}
if ! "$owner_probe" "$(native_path "$owner_fixture")" "$REPO_NATIVE/src" > "$WORK/owner.unsorted" ||
   ! sort "$WORK/owner.unsorted" > "$WORK/owner.actual" ||
   ! diff -u "$owner_expected" "$WORK/owner.actual"; then
  echo "  OWNER: incorrect instance names or cache sharing"
  status=1
fi
if ! "$ORACLE" "$(native_path "$owner_fixture")" > "$WORK/owner.oracle" 2> "$WORK/owner.oracle.err" ||
   ! "$TYPED" "$(native_path "$owner_fixture")" "$REPO_NATIVE/src" > "$WORK/owner.typed" 2> "$WORK/owner.typed.err"; then
  echo "  OWNER: typing comparison could not run"
  status=1
else
  for line in 28 29 30; do
    grep "^${line}:.* Call " "$WORK/owner.oracle" | sort > "$WORK/owner.oracle.calls"
    grep "^${line}:.* Call " "$WORK/owner.typed" | sort > "$WORK/owner.typed.calls"
    if [ ! -s "$WORK/owner.oracle.calls" ] || ! diff -u "$WORK/owner.oracle.calls" "$WORK/owner.typed.calls"; then
      echo "  OWNER: call typing differs at line $line"
      status=1
    fi
  done
fi

echo
echo "== 2d. Abstract requirements supply a return type without a typed body"
abstract_fixture="$REPO/bench/fixtures/bodies_abstract_requirement.iyi"
abstract_probe="$WORK/abstract_requirement_probe$EXE"
abstract_expected="$WORK/abstract_requirement.expected"
printf '%s\n' 'refusals: 0' 'item.greet: String' 'abstract instances: 0' > "$abstract_expected"
"$IYI" build -o "$(native_path "$abstract_probe")" "$REPO_NATIVE/bench/selfhost_abstract_requirement_probe.iyi" > "$WORK/abstract_build.log" 2>&1 || {
  cat "$WORK/abstract_build.log"
  echo "  ABSTRACT: failed to build probe"
  exit 1
}
if ! "$abstract_probe" "$(native_path "$abstract_fixture")" "$REPO_NATIVE/src" > "$WORK/abstract.actual" 2> "$WORK/abstract_run.log" ||
   ! diff -u "$abstract_expected" "$WORK/abstract.actual"; then
  cat "$WORK/abstract_run.log"
  echo "  ABSTRACT: incorrect requirement typing"
  status=1
fi

echo
echo "== 2c. A call in a fun body's macro branch is typed after expansion"
splice_count=$("$TYPED" --instances "$REPO_NATIVE/bench/fixtures/sem_bodies_fun_splice.iyi" "$REPO_NATIVE/src" 2>/dev/null | awk '/^typed instances:/ { print $3 }')
echo "  sem_bodies_fun_splice.iyi typed instances: ${splice_count:-none} (expected 1)"
if [ "${splice_count:-}" != 1 ]; then
  echo "  FUN SPLICE: expected 1 typed instance, got ${splice_count:-none}"
  status=1
fi
proc_scope_count=$("$TYPED" --instances "$REPO_NATIVE/bench/fixtures/sem_bodies_proc_scope.iyi" "$REPO_NATIVE/src" 2>/dev/null | awk '/^typed instances:/ { print $3 }')
echo "  sem_bodies_proc_scope.iyi typed instances: ${proc_scope_count:-none} (expected 7)"
if [ "${proc_scope_count:-}" != 7 ]; then
  echo "  PROC SCOPE: expected both helper calls to be typed"
  status=1
fi
if ! "$IYI" build -o "$WORK_NATIVE/proc_scope_probe$EXE" "$REPO_NATIVE/bench/selfhost_proc_scope_probe.iyi" > "$WORK/proc_scope_probe.build.log" 2>&1 ||
   ! "$WORK/proc_scope_probe$EXE" "$REPO_NATIVE/bench/fixtures/sem_bodies_proc_scope.iyi" "$REPO_NATIVE/src"; then
  echo "  PROC SCOPE: the class and instance helper definitions must both be instantiated"
  status=1
fi

echo
echo "== 2d. A nilable property setter is the type of the value it is given"
setter_fx="$REPO/bench/fixtures/sem_bodies_setter_value.iyi"
"$ORACLE" "$(native_path "$setter_fx")" > "$WORK/setter.hosted" 2> "$WORK/setter.hosted.err" || {
  echo "  ORACLE setter: $(head -n 1 "$WORK/setter.hosted.err")"
  status=1
}
if ! "$TYPED" "$(native_path "$setter_fx")" "$REPO_NATIVE/src" > "$WORK/setter.port" 2> "$WORK/setter.port.err"; then
  echo "  PORT setter failed"
  status=1
elif ! diff -q "$WORK/setter.hosted" "$WORK/setter.port" >/dev/null; then
  echo "  setter value dump differs from hosted"
  diff -u "$WORK/setter.hosted" "$WORK/setter.port" | head -n 40
  status=1
else
  echo "  sem_bodies_setter_value.iyi matches hosted node by node"
fi
 
 echo
 echo "== 2e. A one-arg new with a block is the yielding overload, not initialize"
 array_fx="$REPO/bench/fixtures/sem_bodies_array_new.iyi"
 "$ORACLE" "$(native_path "$array_fx")" > "$WORK/array.hosted" 2> "$WORK/array.hosted.err" || {
   echo "  ORACLE array new: $(head -n 1 "$WORK/array.hosted.err")"
   status=1
 }
 if ! "$TYPED" "$(native_path "$array_fx")" "$REPO_NATIVE/src" > "$WORK/array.port" 2> "$WORK/array.port.err"; then
   echo "  PORT array new failed"
   status=1
 elif ! diff -q "$WORK/array.hosted" "$WORK/array.port" >/dev/null; then
   echo "  array new dump differs from hosted"
   diff -u "$WORK/array.hosted" "$WORK/array.port" | head -n 40
   status=1
 else
   echo "  sem_bodies_array_new.iyi matches hosted node by node"
 fi

echo
echo "== 4. Mutation proofs: a patch to the port's body typing must drop a fixture below its floor"
abstract_probe_at_expected() {
  if ! "$IYI" build -o "$WORK_NATIVE/abstract_mutant$EXE" "$REPO_NATIVE/bench/selfhost_abstract_requirement_probe.iyi" > "$WORK/abstract_mutant_build.log" 2>&1; then
    body_build_failed "$WORK/abstract_mutant_build.log"
    return $?
  fi
  if ! "$WORK/abstract_mutant$EXE" "$(native_path "$abstract_fixture")" "$REPO_NATIVE/src" > "$WORK/abstract_mutant.actual" 2> "$WORK/abstract_mutant_run.log"; then
    echo "INVALID MUTANT: abstract requirement probe failed to run" >&2
    cat "$WORK/abstract_mutant_run.log" >&2
    return 2
  fi
  diff -u "$abstract_expected" "$WORK/abstract_mutant.actual"
}
block_parameter_shadow_at_expected() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/shadow.build.log" 2>&1 || {
    body_build_failed "$WORK/shadow.build.log"
    return $?
  }
  local fixture="$REPO/bench/fixtures/sem_bodies_block_parameter_shadow.iyi"
  "$ORACLE" "$(native_path "$fixture")" > "$WORK/shadow.oracle" 2>"$WORK/body_mut_run.err" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" > "$WORK/shadow.port" 2>"$WORK/body_mut_run.err" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  grep -qx '10:1 Var Bool' "$WORK/shadow.port" || return 1
  diff -q "$WORK/shadow.oracle" "$WORK/shadow.port" >/dev/null
}
block_parameter_shadow_at_expected || status=1
body_prove prove_mutation "block parameter overwrites the caller's flow type" "$MAIN_VISITOR" \
  '          next if shadowed' '          nil' -- block_parameter_shadow_at_expected || status=1
block_generic_inference_matches() {
  if ! "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/block_generic_mut_build.log" 2>&1; then
    body_build_failed "$WORK/block_generic_mut_build.log"
    return $?
  fi
  local fx="$REPO/bench/fixtures/sem_bodies_block_generic_inference.iyi"
  "$ORACLE" "$(native_path "$fx")" > "$WORK/block_generic.hosted" 2>"$WORK/body_mut_run.err" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fx")" "$REPO_NATIVE/src" > "$WORK/block_generic.port" 2>"$WORK/body_mut_run.err" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  diff -q "$WORK/block_generic.hosted" "$WORK/block_generic.port" >/dev/null
}
body_prove prove_mutation "generic constructor inference uses the block result" "$MAIN_VISITOR" \
  'if FreeBindings.unbound?(output, names, bound.as(Hash(String, Type)))' \
  'if false && FreeBindings.unbound?(output, names, bound.as(Hash(String, Type)))' -- block_generic_inference_matches || status=1
alias_members_at_expected() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/alias_mut_build.log" 2>&1 || {
    body_build_failed "$WORK/alias_mut_build.log"
    return $?
  }
  local fixture="$REPO/bench/fixtures/sem_bodies_alias_members.iyi"
  "$ORACLE" "$(native_path "$fixture")" > "$WORK/alias.oracle" 2>"$WORK/body_mut_run.err" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" > "$WORK/alias.port" 2>"$WORK/body_mut_run.err" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  diff -q "$WORK/alias.oracle" "$WORK/alias.port" >/dev/null
}
alias_members_at_expected || status=1
# The mutant keeps the remove_alias call and drops only its result. Replacing the call with `nil` (or `c = c`)
# changes the order in which the hosted compiler types lookup_path_names' callees (remove_alias? is then
# instantiated first), and that order refuses AliasType#process_value's proc-alias block: "type must be Bool, not
# (Array(String) | Bool)" at `inputs.each do |input|` (job 143750182906). The proof is about the walk using the
# alias's target, which the mutant still loses.
body_prove prove_mutation "qualified alias members resolve through their target" "$REPO/src/compiler/semantic/top_level.iyi" \
  "          c = remove_alias(c)" "          remove_alias(c)" -- alias_members_at_expected || status=1
body_prove prove_mutation "an alias expression has its target's metaclass" "$MAIN_VISITOR" \
  "    t = @program.remove_alias(t) if t.is_a?(AliasType)" \
  "    nil" -- alias_members_at_expected || status=1
const_owner_at_expected() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/const_owner_mut_build.log" 2>&1 || {
    body_build_failed "$WORK/const_owner_mut_build.log"
    return $?
  }
  local fixture="$REPO/bench/fixtures/sem_bodies_const_owner.iyi"
  "$ORACLE" "$(native_path "$fixture")" > "$WORK/const_owner.oracle" 2>"$WORK/body_mut_run.err" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" > "$WORK/const_owner.port" 2>"$WORK/body_mut_run.err" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  diff -q "$WORK/const_owner.oracle" "$WORK/const_owner.port" >/dev/null
}
const_owner_at_expected || status=1
body_prove prove_mutation "a constant initializer uses its declaring scope" "$MAIN_VISITOR" \
  "        inner.current_type = c.namespace || @program" \
  "        inner.current_type = @current_type" -- const_owner_at_expected || status=1
# visit(Assign) answers a constant's assignment before the value is typed (the value is typed where a read of the
# constant first types it), so the later Path branch, which once typed it, is never reached. The mutant types the
# assignment as its value instead of Nil; the value is not typed yet there, so the assignment loses its type.
body_prove prove_mutation "a constant assignment has type Nil" "$MAIN_VISITOR" \
  "        set_type(target, bound)
      end
      set_type(node, @program.nil_type)" \
  "        set_type(target, bound)
      end
      set_type(node, bound) if bound" -- const_owner_at_expected || status=1
# This fixture is separate from the floored corpus so the existing floor file
# stays unchanged. Its impossible else branch leaves the final read untyped.
dead_return_tail_at_expected() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return $?; }
  local fixture="$REPO/bench/fixtures/bodies_dead_return_tail.iyi"
  "$ORACLE" "$(native_path "$fixture")" > "$WORK/dead_tail.hosted" 2>"$WORK/dead_tail.err" || { cat "$WORK/dead_tail.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" > "$WORK/dead_tail.port" 2>"$WORK/dead_tail.err" || { cat "$WORK/dead_tail.err" >&9; return 2; }
  if ! grep -Fxq '8:10 Call Int32' "$WORK/dead_tail.hosted"; then
    echo "INVALID PROOF: hosted dead-tail call is not Int32" >&9
    return 2
  fi
  if ! grep -Fxq '8:10 Call Int32' "$WORK/dead_tail.port"; then
    echo "decisive: the untyped unreachable tail erased dead_tail's Int32 return"
    return 1
  fi
  if ! diff -q "$WORK/dead_tail.hosted" "$WORK/dead_tail.port" >/dev/null; then
    echo "INVALID PROOF: dead-tail records differ outside the return call" >&9
    diff -u "$WORK/dead_tail.hosted" "$WORK/dead_tail.port" >&9
    return 2
  fi
}


strict_typing_at_expected() {
  "$IYI" build -o "$WORK_NATIVE/strict_mutant$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/strict_mut_build.log" 2>&1 || {
    body_build_failed "$WORK/strict_mut_build.log"
    return $?
  }
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/strict_mutant$EXE"; then
    echo "  INVALID MUTANT: compiler signature failed" >&9
    return 2
  fi
  local rc=0 expected_message="${1:-}" expected_site="${2:-}"
  rm -f "$WORK/strict_native.ll"
  "$WORK/strict_mutant$EXE" "$(native_path "$strict_fixture")" -o "$WORK_NATIVE/strict_native.ll" --pipeline typed --prelude --probe-phase --emit ir > "$WORK/strict_mut.log" 2>"$WORK/strict_mut.err" || rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ "${_PM_ARMED:-0}" = 1 ] && [ ! -e "$WORK/strict_native.ll" ] &&
       grep -Eq "$expected_site" "$WORK/strict_mut.log" &&
       expected_refusal "$rc" "$WORK/strict_mut.err" src/compiler/semantic/main_visitor.iyi "$expected_message"; then
      echo "decisive: strict typing refused the expected fixture call"
      return 1
    fi
    echo "INVALID MUTANT: strict typing did not complete" >&9
    cat "$WORK/strict_mut.log" "$WORK/strict_mut.err" >&9
    return 2
  fi
  grep -Fq '[phase] bodies: pass' "$WORK/strict_mut.log"
}
strict_fixture="$REPO/bench/fixtures/sem_bodies_virtual_metaclass.iyi"
body_prove prove_mutation "virtual metaclass calls dispatch to concrete metaclasses" "$MAIN_VISITOR" \
  "    if receiver.is_a?(VirtualMetaclassType)" \
  "    if false" -- strict_typing_at_expected "^undefined method 'new' for VirtualCopy\.class \(compile-time type is VirtualCopy\+\.class\)$" \
  '^bodies: refused at .*sem_bodies_virtual_metaclass\.iyi:3:5 in VirtualCopy\+#dup$' || status=1
body_prove prove_mutation "an untyped unreachable tail does not erase returns" "$MAIN_VISITOR" \
  "      last_type = @program.no_return_type if dead_here && last_type.nil?" \
  "      nil" -- dead_return_tail_at_expected || status=1
strict_fixture="$REPO/bench/fixtures/sem_bodies_digest_reach.iyi"
body_prove prove_mutation "an unnameable virtual Self probe stays caller-typed" "$REPO/src/compiler/semantic/definition_typing.iyi" \
  "    written.is_a?(Self) && TypeQueries.virtual_type(scope).is_a?(VirtualType)" \
  "    false" -- strict_typing_at_expected "^undefined method 'new' for BodiesDigestReachHelper::DigestBase\.class \(compile-time type is BodiesDigestReachHelper::DigestBase\+\.class\)$" \
  '^bodies: refused at .*bodies_digest_reach_helper\.iyi:8:12 in BodiesDigestReachHelper::DigestBase\+#dup$' || status=1
# A leaf Self remains nameable, so its incorrect return must still be checked.
leaf_bad="$REPO/bench/fixtures/bodies_digest_leaf_bad.iyi"
if "$IYI" build --no-codegen "$(native_path "$leaf_bad")" > "$WORK/leaf_bad.hosted.log" 2>&1 ||
   ! grep -Fq 'must return LeafItem' "$WORK/leaf_bad.hosted.log"; then
  echo "  FAIL: hosted leaf Self control did not reject"
  status=1
fi
if ! "$IYI" build -o "$WORK_NATIVE/leaf_bad.compiler$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/leaf_bad.build.log" 2>&1 ||
   { [ "$(uname -s)" = Darwin ] && ! codesign -v --strict "$WORK/leaf_bad.compiler$EXE"; }; then
  echo "  FAIL: leaf Self control compiler did not build"
  status=1
elif "$WORK/leaf_bad.compiler$EXE" "$(native_path "$leaf_bad")" -o "$WORK_NATIVE/leaf_bad.native" --pipeline typed --prelude --probe-phase > "$WORK/leaf_bad.port.log" 2>&1 ||
     ! grep -Fq 'iyi: panic: method LeafItem#bad must return LeafItem but it is returning String' "$WORK/leaf_bad.port.log"; then
  echo "  FAIL: port leaf Self control did not reject"
  status=1
fi
# A def that leaves `Panicked` out of its return type and returns a group task's value: hosted and the port
# refuse it with hosted's frozen-type text and its note on `Panicked` (bindings.cr:162-177).
panicked_return="$REPO/bench/fixtures/bodies_panicked_return.iyi"
panicked_line='method ::bodies_panicked_value must return Int32 but it is returning (Int32 | Panicked)'
panicked_note='Panicked is not in the declared type. `Panicked` is what a task answers when it panics (SPEC.md III.1.4): a def that returns a typed group lists it'
if "$IYI" build --no-codegen "$(native_path "$panicked_return")" > "$WORK/panicked.hosted.log" 2>&1 ||
   ! grep -Fq "Error: $panicked_line" "$WORK/panicked.hosted.log" ||
   ! grep -Fxq "$panicked_note" "$WORK/panicked.hosted.log"; then
  echo "  FAIL: hosted did not refuse the Panicked return with its message"
  status=1
fi
panicked_return_at_expected() {
  if "$1" "$(native_path "$panicked_return")" -o "$WORK_NATIVE/panicked.native" --pipeline typed --prelude --probe-phase > "$WORK/panicked.port.log" 2>&1; then
    return 1
  fi
  grep -Fq "iyi: panic: $panicked_line" "$WORK/panicked.port.log" && grep -Fxq "$panicked_note" "$WORK/panicked.port.log"
}
if ! panicked_return_at_expected "$WORK/leaf_bad.compiler$EXE"; then
  echo "  FAIL: port did not refuse the Panicked return with hosted's message"
  cat "$WORK/panicked.port.log"
  status=1
fi
panicked_mutant_at_expected() {
  "$IYI" build -o "$WORK_NATIVE/panicked_mut$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/panicked_mut.build.log" 2>&1 || { body_build_failed "$WORK/panicked_mut.build.log"; return $?; }
  panicked_return_at_expected "$WORK/panicked_mut$EXE"
}
body_prove prove_mutation "a union body's refusal does not say where Panicked comes from" "$MAIN_VISITOR" \
  '      if extra.any? { |member| member.full_name == "Panicked" }' \
  '      if false' -- panicked_mutant_at_expected || status=1
# A body that is not a union (bodies_return_mismatch.iyi), a `return` value (bodies_return_value_mismatch.iyi) and a
# union body against a declared class with a subclass (bodies_return_virtual.iyi) outside the declared return type:
# hosted and the port refuse each with hosted's frozen-type text, the method named by its owner, the declared type
# as written (not its virtual form) and the types outside it on a line of their own (bindings.cr:162-177).
# A later `return` names the values returned so far (bodies_return_so_far.iyi), a bare one Nil
# (bodies_return_bare.iyi); a declared union keeps its classes virtual and prints its members sorted, Nil last,
# without `+` (bodies_return_union_virtual.iyi, bodies_return_metaclass_union.iyi); a `super` target is named by
# its def's owner (bodies_return_super.iyi), a private top-level def by its file (bodies_return_private.iyi), a
# `return` in a block by the def the block is written in, not the yielding method's receiver (bodies_return_block.iyi).
return_mismatch_at_expected() {
  if "$1" "$(native_path "$REPO/bench/fixtures/$2.iyi")" -o "$WORK_NATIVE/$2.native" --pipeline typed --prelude --probe-phase > "$WORK/$2.port.log" 2>&1; then
    return 1
  fi
  grep -Fxq "iyi: panic: $3" "$WORK/$2.port.log" && grep -Fxq "$4" "$WORK/$2.port.log"
}
RETURN_UNION_LINE='method ::bodies_union_pick must return (BodiesUnionBase | Int32 | Symbol | Nil) but it is returning (BodiesUnionBase | String)'
# A private top-level def is named by File.expand_path of its file, which Windows writes with backslashes.
RETURN_PRIVATE_FILE="$REPO_NATIVE/bench/fixtures/bodies_return_private.iyi"
[ "$HOST_OS" = windows ] && RETURN_PRIVATE_FILE="${RETURN_PRIVATE_FILE//\//\\}"
for return_case in \
  'bodies_return_mismatch;method BodiesReturnOwner#label must return Int32 but it is returning String;String is not in the declared type' \
  'bodies_return_value_mismatch;method BodiesReturnValue.pick must return Int32 but it is returning String;String is not in the declared type' \
  'bodies_return_virtual;method ::bodies_virtual_pick must return BodiesVirtualBase but it is returning (BodiesVirtualChild | String);BodiesVirtualChild and String are not in the declared type' \
  'bodies_return_so_far;method ::bodies_so_far_pick must return Int32 but it is returning (Int32 | String);String is not in the declared type' \
  'bodies_return_bare;method ::bodies_bare_pick must return Int32 but it is returning Nil;Nil is not in the declared type' \
  "bodies_return_union_virtual;$RETURN_UNION_LINE;String is not in the declared type" \
  'bodies_return_metaclass_union;method ::bodies_meta_pick must return (BodiesMetaBase.class | Int32) but it is returning String;String is not in the declared type' \
  'bodies_return_super;method BodiesSuperBase#label must return Int32 but it is returning String;String is not in the declared type' \
  'bodies_return_block;method BodiesBlockOwner#label must return Int32 but it is returning String;String is not in the declared type' \
  'bodies_return_super_generic;method BodiesSuperGenericBase(Int32)#label must return Int32 but it is returning String;String is not in the declared type' \
  'bodies_return_super_generic_return;method BodiesSuperReturnBase(Int32)#label must return Int32 but it is returning String;String is not in the declared type' \
  'bodies_return_super_grandparent;method BodiesSuperGrandBase(Int32)#label must return Int32 but it is returning String;String is not in the declared type' \
  'bodies_return_unit;method BodiesReturnUnit.pick must return Int32 but it is returning String;String is not in the declared type' \
  "bodies_return_private;method $RETURN_PRIVATE_FILE.bodies_private_pick must return Int32 but it is returning String;String is not in the declared type"; do
  IFS=';' read -r return_fixture return_line return_note <<< "$return_case"
  if "$IYI" build --no-codegen "$REPO_NATIVE/bench/fixtures/$return_fixture.iyi" > "$WORK/$return_fixture.hosted.log" 2>&1 ||
     ! grep -Fxq "Error: $return_line" "$WORK/$return_fixture.hosted.log" ||
     ! grep -Fxq "$return_note" "$WORK/$return_fixture.hosted.log"; then
    echo "  FAIL: hosted did not refuse $return_fixture with its message"
    status=1
  fi
  if ! return_mismatch_at_expected "$WORK/leaf_bad.compiler$EXE" "$return_fixture" "$return_line" "$return_note"; then
    echo "  FAIL: port did not refuse $return_fixture with hosted's message"
    cat "$WORK/$return_fixture.port.log"
    status=1
  fi
done
# The integer operand rule (SPEC.md, "0.1.0", item 3) in both compilers (#320): a tree of unsuffixed literals takes the
# other operand's type, a value past Int64 fits a UInt128, and a literal left of a union takes its one integer type
# (bodies_int_operands.iyi, typed by declared locals); a tree's value past the type, a literal as written, a literal
# left of two integer types, a unary minus and a suffixed literal's hint are refused in one text.
int_operands="$REPO_NATIVE/bench/fixtures/bodies_int_operands.iyi"
if ! "$IYI" build --no-codegen "$int_operands" > "$WORK/int_operands.hosted.log" 2>&1; then
  echo "  FAIL: hosted refused bodies_int_operands"
  cat "$WORK/int_operands.hosted.log"
  status=1
fi
if ! "$WORK/leaf_bad.compiler$EXE" "$int_operands" -o "$WORK_NATIVE/int_operands.native" --pipeline typed --prelude --probe-phase > "$WORK/int_operands.port.log" 2>&1; then
  echo "  FAIL: port refused bodies_int_operands"
  cat "$WORK/int_operands.port.log"
  status=1
fi
for int_case in \
  'bodies_int_tree_fit;`200 * 2` is 400, which doesn'"'"'t fit in an UInt8, the type of the other operand of `+`' \
  'bodies_int_written;0x1ff doesn'"'"'t fit in an UInt8, the type of the other operand of `+`' \
  'bodies_int_unary;`-(1)` is -1, which doesn'"'"'t fit in an UInt32, the type of the other operand of `+`' \
  'bodies_int_union_left;`2 * (Int32 | Int64)`: an integer literal left of a union takes one type, and the union has 2 integer types (Int32, Int64); whichever it takes, another member meets it as integer operands of different types. Narrow the union to one integer type first' \
  'bodies_int_suffix_hint;`Int64 * Int32`: integer operands of different types; convert one: `9_i64 * rounds.to_i64`, or `9_i32 * rounds`, or drop the suffix: `9 * rounds`'; do
  IFS=';' read -r int_fixture int_line <<< "$int_case"
  if "$IYI" build --no-codegen "$REPO_NATIVE/bench/fixtures/$int_fixture.iyi" > "$WORK/$int_fixture.hosted.log" 2>&1 ||
     ! grep -Fxq "Error: $int_line" "$WORK/$int_fixture.hosted.log"; then
    echo "  FAIL: hosted did not refuse $int_fixture with its message"
    cat "$WORK/$int_fixture.hosted.log"
    status=1
  fi
  if "$WORK/leaf_bad.compiler$EXE" "$REPO_NATIVE/bench/fixtures/$int_fixture.iyi" -o "$WORK_NATIVE/$int_fixture.native" --pipeline typed --prelude --probe-phase > "$WORK/$int_fixture.port.log" 2>&1 ||
     ! grep -Fxq "iyi: panic: $int_line" "$WORK/$int_fixture.port.log"; then
    echo "  FAIL: port did not refuse $int_fixture with hosted's message"
    cat "$WORK/$int_fixture.port.log"
    status=1
  fi
done
return_mismatch_mutant_at_expected() {
  "$IYI" build -o "$WORK_NATIVE/return_mut$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/return_mut.build.log" 2>&1 || { body_build_failed "$WORK/return_mut.build.log"; return $?; }
  return_mismatch_at_expected "$WORK/return_mut$EXE" "$@"
}
body_prove prove_mutation "a body that is not a union is refused without the type outside the declared one" "$MAIN_VISITOR" \
  '    members = body.is_a?(UnionType) ? body.as(UnionType).union_types : [body]' \
  '    members = body.is_a?(UnionType) ? body.as(UnionType).union_types : [] of Type' -- return_mismatch_mutant_at_expected \
  bodies_return_mismatch 'method BodiesReturnOwner#label must return Int32 but it is returning String' 'String is not in the declared type' || status=1
body_prove prove_mutation "a returned value's refusal names its class method as a top-level def" "$MAIN_VISITOR" \
  'return_mismatch(cd, @return_owner || @scope, expected_ret, so_far)' \
  'return_mismatch(cd, nil, expected_ret, so_far)' -- return_mismatch_mutant_at_expected \
  bodies_return_value_mismatch 'method BodiesReturnValue.pick must return Int32 but it is returning String' 'String is not in the declared type' || status=1
body_prove prove_mutation "a declared class is named and held in its virtual form" "$MAIN_VISITOR" \
  '      held = [declared.as(VirtualType).base_type] of Type' \
  '      held = [declared] of Type' -- return_mismatch_mutant_at_expected \
  bodies_return_virtual 'method ::bodies_virtual_pick must return BodiesVirtualBase but it is returning (BodiesVirtualChild | String)' 'BodiesVirtualChild and String are not in the declared type' || status=1
body_prove prove_mutation "a later return names only its own value" "$MAIN_VISITOR" \
  '            rts.each { |earlier| so_far = @program.type_merge(earlier, so_far) if earlier }' \
  '            nil' -- return_mismatch_mutant_at_expected \
  bodies_return_so_far 'method ::bodies_so_far_pick must return Int32 but it is returning (Int32 | String)' 'String is not in the declared type' || status=1
body_prove prove_mutation "a bare return is not checked" "$MAIN_VISITOR" \
  '        unless return_fits?(value_t.as(Type), expected_ret)' \
  '        unless node.exp.nil? || return_fits?(value_t.as(Type), expected_ret)' -- return_mismatch_mutant_at_expected \
  bodies_return_bare 'method ::bodies_bare_pick must return Int32 but it is returning Nil' 'Nil is not in the declared type' || status=1
body_prove prove_mutation "a declared union's classes are held devirtualized" "$MAIN_VISITOR" \
  '      held = declared.as(UnionType).union_types' \
  '      held = declared.as(UnionType).union_types.map(&.devirtualize)' -- return_mismatch_mutant_at_expected \
  bodies_return_union_virtual "$RETURN_UNION_LINE" 'String is not in the declared type' || status=1
body_prove prove_mutation "a union's members are printed in their virtual form" "$MAIN_VISITOR" \
  '    names = members.map(&.member_name)' \
  '    names = members.map(&.full_name)' -- return_mismatch_mutant_at_expected \
  bodies_return_union_virtual "$RETURN_UNION_LINE" 'String is not in the declared type' || status=1
body_prove prove_mutation "a union's metaclass member is printed in its virtual form" "$MAIN_VISITOR" \
  '    names = members.map(&.member_name)' \
  '    names = members.map(&.full_name)' -- return_mismatch_mutant_at_expected \
  bodies_return_metaclass_union 'method ::bodies_meta_pick must return (BodiesMetaBase.class | Int32) but it is returning String' 'String is not in the declared type' || status=1
# The sort in mismatch_type_name has no mutation proof: the port builds every union with its members sorted by
# full name (types/unification.iyi sort_types_by_name, semantic/top_level.iyi type_merge), and a member's name
# without `+` sorts where its full name does ('+' sorts below every character that can follow a type's name), so
# dropping the sort prints the same text. The fixture writes its declared members out of order all the same.
body_prove prove_mutation "a union's Nil is sorted with the other members" "$MAIN_VISITOR" \
  '    names = members.map(&.member_name).reject { |name| name == "Nil" }.sorted' \
  '    names = members.map(&.member_name).sorted' -- return_mismatch_mutant_at_expected \
  bodies_return_union_virtual "$RETURN_UNION_LINE" 'String is not in the declared type' || status=1
body_prove prove_mutation "a super target is named by the class that called super" "$MAIN_VISITOR" \
  '      @return_owner = super_owner(rec_type, @program.def_owner(target_def)) || rec_type' \
  '      @return_owner = rec_type' -- return_mismatch_mutant_at_expected \
  bodies_return_super 'method BodiesSuperBase#label must return Int32 but it is returning String' 'String is not in the declared type' || status=1
body_prove prove_mutation "a super target in a generic parent is named by the uninstantiated parent" "$MAIN_VISITOR" \
  '      @return_owner = super_owner(rec_type, @program.def_owner(target_def)) || rec_type' \
  '      @return_owner = @program.def_owner(target_def) || rec_type' -- return_mismatch_mutant_at_expected \
  bodies_return_super_generic 'method BodiesSuperGenericBase(Int32)#label must return Int32 but it is returning String' 'String is not in the declared type' || status=1
# A super target in a generic parent reads its declared type, at the body and at a `return`, in the parent's instance
# as any inherited def does: the instance is among the class's parents (BodiesSuperGenericKid <
# BodiesSuperGenericBase(Int32)), and the def's generic is found there (inherited_body_instance, proven in
# selfhost_pipeline section 4l). The mutant leaves the bare generic as the superclass, through which `T` is not
# bound: `must return T`.
body_prove prove_mutation "a non-generic class under a generic instance keeps the bare generic as its superclass" "$REPO/src/compiler/semantic/top_level.iyi" \
  '      if node.superclass.is_a?(Generic) && @program.merge_hook.nil?' \
  '      if type.is_a?(GenericClassType) && node.superclass.is_a?(Generic) && @program.merge_hook.nil?' -- return_mismatch_mutant_at_expected \
  bodies_return_super_generic 'method BodiesSuperGenericBase(Int32)#label must return Int32 but it is returning String' 'String is not in the declared type' || status=1
body_prove prove_mutation "a def in a module file is named as an instance method" "$MAIN_VISITOR" \
  '                  "#{owner.full_name}.#{definition.name}"' \
  '                  "#{owner.full_name}##{definition.name}"' -- return_mismatch_mutant_at_expected \
  bodies_return_unit 'method BodiesReturnUnit.pick must return Int32 but it is returning String' 'String is not in the declared type' || status=1
body_prove prove_mutation "a return in a block names the yielding method's receiver" "$MAIN_VISITOR" \
  '        @return_owner = owner.return_owner' \
  '        nil' -- return_mismatch_mutant_at_expected \
  bodies_return_block 'method BodiesBlockOwner#label must return Int32 but it is returning String' 'String is not in the declared type' || status=1
body_prove prove_mutation "a private top-level def is named as a public one" "$MAIN_VISITOR" \
  '                  "#{File.expand_path(loc.filename)}.#{definition.name}"' \
  '                  "::#{definition.name}"' -- return_mismatch_mutant_at_expected \
  bodies_return_private "method $RETURN_PRIVATE_FILE.bodies_private_pick must return Int32 but it is returning String" 'String is not in the declared type' || status=1
body_prove prove_mutation "an instance method's refusal names it with a dot" "$MAIN_VISITOR" \
  '                  "#{owner.full_name}##{definition.name}"' \
  '                  "#{owner.full_name}.#{definition.name}"' -- return_mismatch_mutant_at_expected \
  bodies_return_mismatch 'method BodiesReturnOwner#label must return Int32 but it is returning String' 'String is not in the declared type' || status=1
body_prove prove_mutation "a class method's refusal names it with a hash" "$MAIN_VISITOR" \
  '                  "#{owner.as(MetaclassType).instance_type.full_name}.#{definition.name}"' \
  '                  "#{owner.as(MetaclassType).instance_type.full_name}##{definition.name}"' -- return_mismatch_mutant_at_expected \
  bodies_return_value_mismatch 'method BodiesReturnValue.pick must return Int32 but it is returning String' 'String is not in the declared type' || status=1
body_prove prove_mutation "two types outside the declared one are named as one" "$MAIN_VISITOR" \
  '#{extra.size == 1 ? "is" : "are"} not in the declared type' \
  '#{"is"} not in the declared type' -- return_mismatch_mutant_at_expected \
  bodies_return_virtual 'method ::bodies_virtual_pick must return BodiesVirtualBase but it is returning (BodiesVirtualChild | String)' 'BodiesVirtualChild and String are not in the declared type' || status=1
body_prove prove_mutation "the types outside the declared one are listed with commas" "$MAIN_VISITOR" \
  'extra.map(&.full_name).join(" and ")' \
  'extra.map(&.full_name).join(", ")' -- return_mismatch_mutant_at_expected \
  bodies_return_virtual 'method ::bodies_virtual_pick must return BodiesVirtualBase but it is returning (BodiesVirtualChild | String)' 'BodiesVirtualChild and String are not in the declared type' || status=1
class_self_return_at_expected() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return $?; }
  fixture="$REPO/bench/fixtures/sem_bodies_class_self_return.iyi"
  "$ORACLE" "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mp.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  diff -q "$WORK/mo.txt" "$WORK/mp.txt" >/dev/null
}
class_self_return_at_expected || status=1
body_prove prove_mutation "class method Self resolves to its instance type" "$MAIN_VISITOR" \
  "return o.as(MetaclassType).instance_type if o.is_a?(MetaclassType)" \
  "return o.as(Type) if o.is_a?(MetaclassType)" -- class_self_return_at_expected || status=1
forward_block_at_expected() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return $?; }
  fixture="$REPO/bench/fixtures/sem_bodies_forward_block.iyi"
  "$ORACLE" "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mp.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  diff -q "$WORK/mo.txt" "$WORK/mp.txt" >/dev/null
}
forward_block_at_expected || status=1
body_prove prove_mutation "forwarded proc is presented as a call block" "$MAIN_VISITOR" \
  "      node.block = forwarded" \
  "      nil" -- forward_block_at_expected || status=1
array_restriction_matches() {
  if ! "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/array_restriction_mut_build.log" 2>&1; then
    body_build_failed "$WORK/array_restriction_mut_build.log"
    return $?
  fi
  local fx="$REPO/bench/fixtures/sem_bodies_array_literal_restriction.iyi"
  "$ORACLE" "$(native_path "$fx")" > "$WORK/array_restriction.hosted" 2>"$WORK/body_mut_run.err" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fx")" "$REPO_NATIVE/src" > "$WORK/array_restriction.port" 2>"$WORK/body_mut_run.err" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  diff -q "$WORK/array_restriction.hosted" "$WORK/array_restriction.port" >/dev/null
}
body_prove prove_mutation "generic argument restrictions accept covariant element types" "$REPO/src/compiler/semantic/match.iyi" \
  'if restricted.nil? && written.is_a?(Generic) && arg_type.is_a?(GenericInstanceType)' \
  'if false && restricted.nil? && written.is_a?(Generic) && arg_type.is_a?(GenericInstanceType)' -- array_restriction_matches || status=1
body_prove prove_mutation "an abstract requirement is typed as an empty implementation" "$MAIN_VISITOR" \
  '    if target_def.abstract' '    if false && target_def.abstract' -- abstract_probe_at_expected || status=1
owner_mutant_at_expected() {
  if ! "$IYI" build -o "$WORK_NATIVE/owner_mutant$EXE" "$REPO_NATIVE/bench/selfhost_program_owner_probe.iyi" > "$WORK/owner_mutant_build.log" 2>&1; then
    body_build_failed "$WORK/owner_mutant_build.log"
    return $?
  fi
  if ! "$WORK/owner_mutant$EXE" "$(native_path "$owner_fixture")" "$REPO_NATIVE/src" > "$WORK/owner_mutant.unsorted" 2> "$WORK/owner_mutant_run.log"; then
    echo "INVALID MUTANT: owner probe failed to run" >&2
    cat "$WORK/owner_mutant_run.log" >&2
    return 2
  fi
  sort "$WORK/owner_mutant.unsorted" > "$WORK/owner_mutant.actual" || return 2
  diff -u "$owner_expected" "$WORK/owner_mutant.actual"
}
body_prove prove_mutation "program defs use their declared owner" "$MAIN_VISITOR" \
  "        instance_owner = declared_owner if declared_owner.is_a?(SemanticProgram)" \
  "        instance_owner = rec_type if declared_owner.is_a?(SemanticProgram)" -- owner_mutant_at_expected || status=1
bodies_verdict
