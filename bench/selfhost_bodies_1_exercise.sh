#!/usr/bin/env bash
# Body-typing fixtures (bench/fixtures/sem_bodies_*.iyi), S1d, the first half of the
# gate: each fixture is analysed by the hosted compiler's oracle and by the
# port's typed dump (src/compiler/tools/typed_dump.iyi), both built by
# bench/lib/selfhost_bodies.sh. A fixture's matched count is the number of oracle
# lines the port prints identically. Its floor (bench/selfhost_bodies.floor) may only
# rise.
#
# This half checks every fixture against its floor, then makes the body checks and
# mutation proofs up to "a refused body with declared return is cached";
# bench/selfhost_bodies_2_exercise.sh makes the rest. The two are one gate cut in two
# for time (bench/lib/selfhost_bodies.sh says why and holds what they share).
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
# Six instances, as hosted types them: the default `new`'s `GC.add_finalizer _ if _.responds_to? :finalize` is
# narrowed out for a class without `finalize`, so add_finalizer is not typed.
proc_scope_count=$("$TYPED" --instances "$REPO_NATIVE/bench/fixtures/sem_bodies_proc_scope.iyi" "$REPO_NATIVE/src" 2>/dev/null | awk '/^typed instances:/ { print $3 }')
echo "  sem_bodies_proc_scope.iyi typed instances: ${proc_scope_count:-none} (expected 6)"
if [ "${proc_scope_count:-}" != 6 ]; then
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
# Check one fixture's typed records rather than letting an unrelated prelude
# body make a semantic mutation panic before the fixture is observed.
typed_fixture_at_floor() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return $?; }
  local fixture="$1" rel floor matched
  rel="bench/fixtures/$(basename "$fixture")"
  "$ORACLE" "$(native_path "$fixture")" >"$WORK/typed_fixture.hosted" 2>"$WORK/typed_fixture.hosted.err" || { cat "$WORK/typed_fixture.hosted.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" >"$WORK/typed_fixture.port" 2>"$WORK/typed_fixture.port.err" || { cat "$WORK/typed_fixture.port.err" >&9; return 2; }
  sort "$WORK/typed_fixture.hosted" >"$WORK/typed_fixture.hosted.sorted"
  sort "$WORK/typed_fixture.port" >"$WORK/typed_fixture.port.sorted"
  matched=$(comm -12 "$WORK/typed_fixture.hosted.sorted" "$WORK/typed_fixture.port.sorted" | wc -l | tr -d ' ')
  floor=$(awk -v r="$rel" '$1 == r { print $2 }' "$FLOOR_FILE")
  if [ -z "$floor" ]; then echo "INVALID PROOF: missing fixture floor for $rel" >&9; return 2; fi
  if [ "$matched" -lt "$floor" ]; then
    echo "decisive: $rel matched $matched records, below $floor"
    return 1
  fi
  return 0
}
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
# The functions a compiler emitted into the module *1* whose names match the extended regex *2*, sorted.
fixture_emitted_names() {
  grep '^define' "$1" | sed -E 's/^define [^@]*@("([^"]*)"|([^( ]*))\(.*/\2\3/' | grep -E "$2" | sort -u
}
# emitted_names_at_expected FIXTURE PATTERN NAME...: builds the (mutated) port compiler, and has hosted and the port
# emit bench/fixtures/FIXTURE.iyi. Each NAME must be among the port's functions whose names match PATTERN, and those
# must be hosted's. Used where a fixture's typing shows in the instances both compilers emit rather than in the
# typed dump (a block call the dump leaves untyped on both sides, an is_a? match function).
emitted_names_at_expected() {
  local base="$1" pattern="$2" name
  shift 2
  "$IYI" build -o "$WORK_NATIVE/emitted_compiler$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/emitted_build.log" 2>&1 || { body_build_failed "$WORK/emitted_build.log"; return $?; }
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/emitted_compiler$EXE"; then
    echo "  INVALID MUTANT: compiler signature failed" >&9
    return 2
  fi
  local fixture="$REPO/bench/fixtures/$base.iyi"
  rm -f "$WORK/${base}_hosted.ll" "$WORK/$base.port.ll"
  ( cd "$WORK" && "$IYI" build --no-debug --emit llvm-ir -o "$WORK_NATIVE/${base}_hosted$EXE" "$(native_path "$fixture")" ) > "$WORK/$base.err" 2>&1 || { cat "$WORK/$base.err" >&9; return 2; }
  # A mutant may leave a block untyped, and the port then refuses the fixture (the hosted compiler built it).
  if ! "$WORK/emitted_compiler$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/$base.port.ll" --pipeline typed --prelude --emit ir > "$WORK/$base.err" 2>&1; then
    echo "decisive: the port refused $base: $(grep -m1 -E 'Error|panic|refused' "$WORK/$base.err")"
    return 1
  fi
  fixture_emitted_names "$WORK/${base}_hosted.ll" "$pattern" > "$WORK/$base.hosted"
  fixture_emitted_names "$WORK/$base.port.ll" "$pattern" > "$WORK/$base.port"
  for name in "$@"; do
    if ! grep -Fxq "$name" "$WORK/$base.hosted"; then
      echo "INVALID PROOF: hosted emits no function '$name' for $base" >&9
      cat "$WORK/$base.hosted" >&9
      return 2
    fi
    if ! grep -Fxq "$name" "$WORK/$base.port"; then
      echo "decisive: the port no longer emits '$name' for $base"
      return 1
    fi
  done
  if ! diff -q "$WORK/$base.hosted" "$WORK/$base.port" >/dev/null; then
    echo "INVALID PROOF: $base's functions differ outside the checked names" >&9
    diff -u "$WORK/$base.hosted" "$WORK/$base.port" >&9
    return 2
  fi
}

# A callee first typed from a branch a type filter narrowed out is typed on its own, as hosted types it: its live
# return widens it, and its error is the program's even when only the narrowed-out branch reaches it.
dead_first_callee_at_expected() {
  "$IYI" build -o "$WORK_NATIVE/dead_first_compiler$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/dead_first_build.log" 2>&1 || { body_build_failed "$WORK/dead_first_build.log"; return $?; }
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/dead_first_compiler$EXE"; then
    echo "  INVALID MUTANT: compiler signature failed" >&9
    return 2
  fi
  local name fixture rc side
  for name in bodies_dead_first_widen bodies_dead_first_error bodies_dead_only_error; do
    fixture="$REPO/bench/fixtures/$name.iyi"
    rm -f "$WORK/${name}_hosted.ll" "$WORK/${name}_port.ll"
    # A program both compile is compared on the functions they emit for it (the port's default output is not this
    # host's executable); a program hosted rejects must be refused by the port with hosted's message. Hosted names
    # its IR after `-o` without the extension, so the outputs are `<name>_hosted.ll` and `<name>_port.ll`.
    if ( cd "$WORK" && "$IYI" build --no-debug --emit llvm-ir -o "$WORK_NATIVE/${name}_hosted$EXE" "$(native_path "$fixture")" ) > "$WORK/$name.hosted.err" 2>&1; then
      if ! "$WORK/dead_first_compiler$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/${name}_port.ll" --pipeline typed --prelude --emit ir > "$WORK/$name.port.err" 2>&1; then
        echo "decisive: the port refused $name: $(grep -m1 -E 'Error|panic|refused' "$WORK/$name.port.err")"
        return 1
      fi
      for side in hosted port; do
        grep '^define' "$WORK/${name}_$side.ll" | sed -E 's/^define [^@]*@("([^"]*)"|([^( ]*))\(.*/\2\3/' | grep '^\*first_' | sort -u > "$WORK/$name.$side.names"
      done
      if [ ! -s "$WORK/$name.hosted.names" ]; then
        echo "INVALID PROOF: hosted emits no first_ function for $name" >&9
        return 2
      fi
      if ! cmp -s "$WORK/$name.hosted.names" "$WORK/$name.port.names"; then
        echo "decisive: $name's functions differ from hosted's"
        return 1
      fi
    else
      grep -Fq "Error: undefined method 'nope' for Int32" "$WORK/$name.hosted.err" || { echo "INVALID PROOF: hosted $name failed otherwise" >&9; cat "$WORK/$name.hosted.err" >&9; return 2; }
      rc=0
      "$WORK/dead_first_compiler$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/$name.port$EXE" --pipeline typed --prelude > "$WORK/$name.port.out" 2> "$WORK/$name.port.err" || rc=$?
      if ! expected_refusal "$rc" "$WORK/$name.port.err" src/compiler/semantic/main_visitor.iyi "^undefined method 'nope' for Int32$"; then
        echo "decisive: the port did not refuse $name as hosted does (exit $rc)"
        return 1
      fi
    fi
  done
}

# Blocks a narrowed-out branch writes leave their bodies untyped; the live callees that yield or capture them
# type as hosted's do (the yield binds nothing; a captured block keeps its declared output). Checked on the
# `dblk_` functions both compilers emit for the fixture.
dead_block_at_expected() {
  "$IYI" build -o "$WORK_NATIVE/dead_block_compiler$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/dead_block_build.log" 2>&1 || { body_build_failed "$WORK/dead_block_build.log"; return $?; }
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/dead_block_compiler$EXE"; then
    echo "  INVALID MUTANT: compiler signature failed" >&9
    return 2
  fi
  local fixture="$REPO/bench/fixtures/bodies_dead_block.iyi" side
  rm -f "$WORK/dead_block_hosted.ll" "$WORK/dead_block_port.ll"
  ( cd "$WORK" && "$IYI" build --no-debug --emit llvm-ir -o "$WORK_NATIVE/dead_block_hosted$EXE" "$(native_path "$fixture")" ) > "$WORK/dead_block.hosted.err" 2>&1 || { echo "INVALID PROOF: hosted rejected the dead-block fixture" >&9; cat "$WORK/dead_block.hosted.err" >&9; return 2; }
  if ! "$WORK/dead_block_compiler$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/dead_block_port.ll" --pipeline typed --prelude --emit ir > "$WORK/dead_block.port.err" 2>&1; then
    echo "decisive: the port refused the dead-block fixture: $(grep -m1 -E 'Error|BUG|panic|refused|undefined' "$WORK/dead_block.port.err")"
    return 1
  fi
  for side in hosted port; do
    grep '^define' "$WORK/dead_block_$side.ll" | sed -E 's/^define [^@]*@("([^"]*)"|([^( ]*))\(.*/\2\3/' | grep '^\*dblk_' | sort -u > "$WORK/dead_block.$side.names"
  done
  if ! grep -Fxq '*dblk_captured<DblkMod+>:(Float64 | Int32 | String)' "$WORK/dead_block.hosted.names"; then
    echo "INVALID PROOF: hosted's dblk_captured is not (Float64 | Int32 | String)" >&9
    return 2
  fi
  if ! cmp -s "$WORK/dead_block.hosted.names" "$WORK/dead_block.port.names"; then
    echo "decisive: the dead-block fixture's functions differ from hosted's"
    return 1
  fi
}

# What a narrowed-out branch's block, or the callee flow after a yield or call it leaves unbound, refuses is still
# the program's: hosted types that code and rejects each fixture; the port must refuse it with hosted's message.
dead_refusal_at_expected() {
  "$IYI" build -o "$WORK_NATIVE/dead_refusal_compiler$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/dead_refusal_build.log" 2>&1 || { body_build_failed "$WORK/dead_refusal_build.log"; return $?; }
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/dead_refusal_compiler$EXE"; then
    echo "  INVALID MUTANT: compiler signature failed" >&9
    return 2
  fi
  local name message fixture rc
  for name in after_yield after_call block captured output; do
    message="undefined method 'nope' for Int32"
    [ "$name" = output ] && message="expected block to return Int32, not String"
    fixture="$REPO/bench/fixtures/bodies_dead_refuse_$name.iyi"
    if "$IYI" build --no-codegen "$(native_path "$fixture")" > "$WORK/dead_refuse_$name.hosted.err" 2>&1 ||
       ! grep -Fq "Error: $message" "$WORK/dead_refuse_$name.hosted.err"; then
      echo "INVALID PROOF: hosted did not refuse bodies_dead_refuse_$name with \"$message\"" >&9
      cat "$WORK/dead_refuse_$name.hosted.err" >&9
      return 2
    fi
    rc=0
    "$WORK/dead_refusal_compiler$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/dead_refuse_$name.port$EXE" --pipeline typed --prelude > "$WORK/dead_refuse_$name.port.out" 2> "$WORK/dead_refuse_$name.port.err" || rc=$?
    if ! expected_refusal "$rc" "$WORK/dead_refuse_$name.port.err" src/compiler/semantic/main_visitor.iyi "^$message$"; then
      echo "decisive: the port did not refuse bodies_dead_refuse_$name as hosted does (exit $rc)"
      return 1
    fi
  done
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
  "    if false" -- strict_typing_at_expected "^undefined method 'new' for VirtualCopy\+\.class$" \
  '^bodies: refused at .*sem_bodies_virtual_metaclass\.iyi:3:5 in VirtualCopy\+#dup$' || status=1
body_prove prove_mutation "an untyped unreachable tail does not erase returns" "$MAIN_VISITOR" \
  "      last_type = @program.no_return_type if dead_here && last_type.nil?" \
  "      nil" -- dead_return_tail_at_expected || status=1
# A `return`/`next`/`break` in an `is_a?` branch that the argument's type rules out carries an untyped value.
# Hosted binds nothing from it, so the def, the block and the call keep the types of the other exits
# (`dead_isa_return<DeadMod+>:DeadMod+`, not the declared DeadTy+). The typed dump leaves the fixture's block calls
# untyped either way, so the emitted functions are compared.
body_prove prove_mutation "a narrowed-out branch's untyped return does not widen the def" "$MAIN_VISITOR" \
  "        if (rts = @return_types) && @dead_depth == 0" \
  "        if rts = @return_types" -- emitted_names_at_expected bodies_dead_isa_jump '^\*dead_' '*dead_isa_return<DeadMod+>:DeadMod+' || status=1
body_prove prove_mutation "a narrowed-out branch's untyped next does not widen the block" "$MAIN_VISITOR" \
  "      nts << value_t if value_t || @dead_depth == 0" \
  "      nts << value_t" -- emitted_names_at_expected bodies_dead_isa_jump '^\*dead_' '*dead_isa_next<DeadMod+>:Array(DeadMod+)' || status=1
body_prove prove_mutation "a narrowed-out branch's untyped break does not widen the call" "$MAIN_VISITOR" \
  "      bts << value_t if value_t || @dead_depth == 0" \
  "      bts << value_t" -- emitted_names_at_expected bodies_dead_isa_jump '^\*dead_' '*dead_isa_break<DeadMod+>:Nil' || status=1
# Hosted merge_if_var: an `if` whose branches only narrowed a variable gives it back its type from before the
# condition. Merging the narrowed types again collapses (RestoreGMeta | RestoreMod+ | Nil) to (RestoreMod+ | Nil).
body_prove prove_mutation "an if that only narrowed a variable restores its type" "$MAIN_VISITOR" \
  "              if tf.unchanged?(name, then_var, prior) && ef.unchanged?(name, else_var, prior)" \
  "              if false" -- emitted_names_at_expected bodies_if_restore '^\*restore_' \
  '*restore_take_a<(RestoreGMeta | RestoreMod+ | Nil)>:Int32' '*restore_take_d<(RestoreGMeta | RestoreMod+ | Nil)>:Int32' || status=1
# Hosted visit(Call): a call with a block rebinds every variable, so an enclosing `if` merges them again.
body_prove prove_mutation "a call with a block rebinds every variable" "$MAIN_VISITOR" \
  "    note_rebind_all if node.block || node.block_arg" \
  "    nil" -- emitted_names_at_expected bodies_block_call_rebind '^\*blockcall_' \
  '*blockcall_subs_a<BlockCallTy+>:Array(BlockCallTy+)' || status=1
# Hosted codegen_type_filter: an is_a? test matches the object's type filtered by the tested type.
body_prove prove_mutation "an is_a? test matches the object's filtered type" "$REPO/src/compiler/lower/lower.iyi" \
  "  low.last = match_type_id(low, ot, filtered || ct, tid)" \
  "  low.last = match_type_id(low, ot, ct, tid)" -- emitted_names_at_expected bodies_isa_filter_match '^(\*isa_filter_|~match<)' \
  '~match<(IsaFilterGMeta | IsaFilterMeta+)>' || status=1
body_prove prove_mutation "a callee first typed from a narrowed-out branch is typed on its own" "$MAIN_VISITOR" \
  "    @dead_depth = 0" \
  "    @dead_depth = old_dead_depth" -- dead_first_callee_at_expected || status=1
body_prove prove_mutation "a block a narrowed-out branch writes may leave its yield untyped" "$MAIN_VISITOR" \
  "      body_type = child_type(blk.body) unless body_type || blk_dead_extra > 0" \
  "      body_type = child_type(blk.body) unless body_type" -- dead_block_at_expected || status=1
body_prove prove_mutation "a captured block a narrowed-out branch writes keeps its declared output" "$MAIN_VISITOR" \
  "                if block_type.nil? && @dead_depth > 0" \
  "                if false" -- dead_block_at_expected || status=1
body_prove prove_mutation "what a narrowed-out block or the flow after it refuses is still refused" "$MAIN_VISITOR" \
  "    nodes.each_with_index { |refused, index| refuse_live(refused, messages[index]) }" \
  "    nil" -- dead_refusal_at_expected || status=1
body_prove prove_mutation "a captured block's body must fit its declared output" "$MAIN_VISITOR" \
  "                    unless expected.is_a?(VoidType) || return_fits?(bt, expected)" \
  "                    unless true" -- dead_refusal_at_expected || status=1
# The block a narrowed-out branch passes stays narrowed out while its live callee yields it.
strict_fixture="$REPO/bench/fixtures/sem_bodies_narrowed_block_capture.iyi"
body_prove prove_mutation "a yielded block keeps its writer's narrowed-out branch" "$MAIN_VISITOR" \
  "        @dead_depth = @dead_depth + owner.dead_depth" \
  "        @dead_depth = old_yield_dead_depth" -- strict_typing_at_expected "^undefined local variable or method 'other' for main$" \
  '^bodies: refused at .*sem_bodies_narrowed_block_capture\.iyi:27:20 in check_shape$' || status=1
strict_fixture="$REPO/bench/fixtures/sem_bodies_digest_reach.iyi"
body_prove prove_mutation "an unnameable virtual Self probe stays caller-typed" "$REPO/src/compiler/semantic/definition_typing.iyi" \
  "    written.is_a?(Self) && TypeQueries.virtual_type(scope).is_a?(VirtualType)" \
  "    false" -- strict_typing_at_expected "^undefined method 'new' for BodiesDigestReachHelper::DigestBase\+\.class$" \
  '^bodies: refused at .*bodies_digest_reach_helper\.iyi:8:12 in BodiesDigestReachHelper::DigestBase\+#dup$' || status=1
# A union restriction of one hierarchy's classes resolves to a virtual type, whose name (with its +) the hosted
# definition probe cannot parse: hosted leaves the def to its callers. Probed with the virtual value, which the union
# restricts per alternative to less than itself, the def's own parameter is an argument-type mismatch.
strict_fixture="$REPO/bench/fixtures/bodies_union_restriction_probe.iyi"
body_prove prove_mutation "a restriction that resolves to a virtual type is not probed" "$REPO/src/compiler/semantic/definition_typing.iyi" \
  "    type.is_a?(VirtualType)" \
  "    false" -- strict_typing_at_expected "^expected argument #1 to 'probe_union_ret' to be ProbeUnionCtl, not ProbeUnionCtl$" \
  '^bodies: refused at .*bodies_union_restriction_probe\.iyi:16:1$' || status=1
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
body_prove prove_mutation "a super target in a generic parent reads its declared type in the child" "$MAIN_VISITOR" \
  '      contract_owner = @return_owner.as(Type) if @return_owner.is_a?(GenericClassInstanceType)' \
  '      nil' -- return_mismatch_mutant_at_expected \
  bodies_return_super_generic 'method BodiesSuperGenericBase(Int32)#label must return Int32 but it is returning String' 'String is not in the declared type' || status=1
body_prove prove_mutation "a return in a super target in a generic parent reads its declared type in the child" "$MAIN_VISITOR" \
  '        contract_owner = @return_owner.is_a?(GenericClassInstanceType) ? @return_owner : @scope' \
  '        contract_owner = @scope' -- return_mismatch_mutant_at_expected \
  bodies_return_super_generic_return 'method BodiesSuperReturnBase(Int32)#label must return Int32 but it is returning String' 'String is not in the declared type' || status=1
# Through a non-generic class into a generic grandparent the receiver's own scope does not see `T`: the
# provisional type registered before the body is read in the ancestor's instance too (hosted: `method
# BodiesSuperGrandBase(Int32)#label must return Int32`; read in the child the port stops on `undefined constant T`).
body_prove prove_mutation "a super target's provisional type is read in the child" "$MAIN_VISITOR" \
  '        provisional = return_contract(declared, contract_owner, target_def)' \
  '        provisional = return_contract(declared, rec_type, target_def)' -- return_mismatch_mutant_at_expected \
  bodies_return_super_grandparent 'method BodiesSuperGrandBase(Int32)#label must return Int32 but it is returning String' 'String is not in the declared type' || status=1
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
# A call refused for an argument's type, as hosted words it. Hosted prints a type with `to_s`, which drops the `+`
# of a union's virtual members (types.cr UnionType#to_s_with_options), and names the expected and actual types of an
# argument-type mismatch devirtualized, the expected ones sorted (call_error.cr:647, 718, 971). A `Ty+` argument a
# union restriction takes only in part is such a mismatch (check_argument_type_mismatch: `A | B` restricts it per
# alternative to `(A+ | B+)`), and an alias of a hierarchy union is the parent's virtual type, as strict as a
# sibling both ways, so of a def restricted by it and one by the sibling the later replaces the earlier
# (bodies_call_alias_redefine.iyi: hosted keeps only `redef_take(t : RedefC)`).
call_refusal_at_expected() {
  if "$1" "$(native_path "$REPO/bench/fixtures/$2.iyi")" -o "$WORK_NATIVE/$2.native" --pipeline typed --prelude --probe-phase > "$WORK/$2.port.log" 2>&1; then
    echo "decisive: the port built $2, which hosted refuses"
    return 1
  fi
  grep -Fxq "iyi: panic: $3" "$WORK/$2.port.log" && return 0
  echo "decisive: the port refused $2 otherwise: $(awk 'NR == 1' "$WORK/$2.port.log")"
  return 1
}
CALL_ALIAS_LINE="expected argument #1 to 'redef_take' to be RedefC, not RedefTy"
CALL_PARTIAL_LINE="expected argument #1 to 'partial_only' to be PartialTy, not PartialTy"
for call_case in \
  "bodies_call_partial_union;$CALL_PARTIAL_LINE" \
  "bodies_call_partial_nilable;expected argument #1 to 'nilable_take' to be (NilableTy | Nil) or NilableC, not (NilableTy | Nil)" \
  "bodies_call_union_receiver;undefined method 'only_ty' for Int32 (compile-time type is (Int32 | ReceiverTy))" \
  "bodies_call_alias_redefine;$CALL_ALIAS_LINE"; do
  IFS=';' read -r call_fixture call_line <<< "$call_case"
  if "$IYI" build --no-codegen "$REPO_NATIVE/bench/fixtures/$call_fixture.iyi" > "$WORK/$call_fixture.hosted.log" 2>&1 ||
     ! grep -Fxq "Error: $call_line" "$WORK/$call_fixture.hosted.log"; then
    echo "  FAIL: hosted did not refuse $call_fixture with its message"
    cat "$WORK/$call_fixture.hosted.log"
    status=1
  fi
  if ! call_refusal_at_expected "$WORK/leaf_bad.compiler$EXE" "$call_fixture" "$call_line" > "$WORK/$call_fixture.check.log"; then
    echo "  FAIL: port did not refuse $call_fixture with hosted's message"
    cat "$WORK/$call_fixture.check.log" "$WORK/$call_fixture.port.log"
    status=1
  fi
done
call_refusal_mutant_at_expected() {
  "$IYI" build -o "$WORK_NATIVE/call_mut$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/call_mut.build.log" 2>&1 || { body_build_failed "$WORK/call_mut.build.log"; return $?; }
  call_refusal_at_expected "$WORK/call_mut$EXE" "$@"
}
prove_mutation "a Ty+ argument a union restriction takes in part is no argument-type mismatch" "$MAIN_VISITOR" \
  '          unless arg_t.subtype_of?(exp_t) && (!r.is_a?(Union) || union_takes_whole?(r.as(Union), arg_t, rec_type, d))' \
  '          unless arg_t.subtype_of?(exp_t)' -- call_refusal_mutant_at_expected \
  bodies_call_partial_union "$CALL_PARTIAL_LINE" || status=1
prove_mutation "an argument-type mismatch names the argument's virtual type" "$MAIN_VISITOR" \
  '      actual_type_str = type_of(args[mismatch_idx]).devirtualize.to_s' \
  '      actual_type_str = type_of(args[mismatch_idx]).full_name' -- call_refusal_mutant_at_expected \
  bodies_call_partial_union "$CALL_PARTIAL_LINE" || status=1
prove_mutation "an alias of a hierarchy union is compared as its members' union" "$REPO/src/compiler/semantic/top_level.iyi" \
  '        if first_found.virtual?' \
  '        if false' -- call_refusal_mutant_at_expected \
  bodies_call_alias_redefine "$CALL_ALIAS_LINE" || status=1
prove_mutation "a def restricted by an alias of a union keeps its declaration-pass place" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    @alias_placed_owners.each_with_index { |owner, i| owner.place_again(@alias_placed_names[i]) }' \
  '    nil' -- call_refusal_mutant_at_expected \
  bodies_call_alias_redefine "$CALL_ALIAS_LINE" || status=1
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
echo
echo "== 2e. A recursive call targets the instance still being typed"
recursion_probe="$WORK/recursion_target_probe$EXE"
"$IYI" build -o "$(native_path "$recursion_probe")" "$REPO_NATIVE/bench/selfhost_recursion_target_probe.iyi" > "$WORK/recursion_probe_build.log" 2>&1 || {
  cat "$WORK/recursion_probe_build.log"
  echo "  RECURSION: failed to build the target probe"
  exit 1
}
recursion_targets_ok() {
  "$recursion_probe" "$REPO_NATIVE/bench/fixtures/lowcall_recursion_top.iyi" "$REPO_NATIVE/src" > "$WORK/recursion_top.txt" 2>"$WORK/recursion_top.err" || return 1
  grep -q '^cycle_a target=.* typed-params Bool$' "$WORK/recursion_top.txt" || return 1
  "$recursion_probe" "$REPO_NATIVE/bench/fixtures/sem_bodies_recursion_state.iyi" "$REPO_NATIVE/src" > "$WORK/recursion_state.txt" 2>"$WORK/recursion_state.err" || return 1
  awk '/^lock target=/ { id = $2; sub("target=", "", id); if (!(id in seen)) { seen[id] = 1; kinds++ } n++ } END { exit !(n == 2 && kinds == 1) }' "$WORK/recursion_state.txt" || return 1
  "$recursion_probe" "$REPO_NATIVE/bench/fixtures/lowcall_recursive_named_mixed.iyi" "$REPO_NATIVE/src" > "$WORK/recursion_mixed.txt" 2>"$WORK/recursion_mixed.err" || return 1
  awk '/^recursive_named_mixed target=.* typed-params Bool,Bool$/ { id = $2; if (!(id in seen)) { seen[id] = 1; kinds++ } n++ } END { exit !(n == 1 && kinds == 1) }' "$WORK/recursion_mixed.txt"
}
forward_recursion_targets_ok() {
  "$recursion_probe" "$REPO_NATIVE/bench/fixtures/sem_bodies_forward_recursion.iyi" "$REPO_NATIVE/src" > "$WORK/forward_recursion_targets.txt" 2>"$WORK/forward_recursion_targets.err" || return 1
  awk '/^forward_walk target=.* typed-params (Int32|String),Bool$/ { id = $2; if (!(id in seen)) { seen[id] = 1; kinds++ } n++ } END { exit !(n == 4 && kinds == 2) }' "$WORK/forward_recursion_targets.txt" || return 1
  awk '/^forward_depth target=.* typed-params Bool$/ { id = $2; if (!(id in seen)) { seen[id] = 1; kinds++ } n++ } END { exit !(n == 2 && kinds == 1) }' "$WORK/forward_recursion_targets.txt" || return 1
  "$recursion_probe" "$REPO_NATIVE/bench/fixtures/sem_bodies_forward_controls.iyi" "$REPO_NATIVE/src" > "$WORK/forward_control_targets.txt" 2>"$WORK/forward_control_targets.err" || return 1
  awk '/^control_mixed target=.* typed-params Bool,Bool$/ { id = $2; if (!(id in seen)) { seen[id] = 1; kinds++ } n++ } END { exit !(n == 2 && kinds == 1) }' "$WORK/forward_control_targets.txt"
}
if forward_recursion_targets_ok; then
  echo "  forwarded recursive calls share the matching in-progress instance"
else
  echo "  RECURSION: forwarded calls have incorrect target identity"
  cat "$WORK/forward_recursion_targets.txt" "$WORK/forward_control_targets.txt" 2>/dev/null
  status=1
fi
if recursion_targets_ok; then
  echo "  recursive calls share the in-progress typed instance"
else
  echo "  RECURSION: a cycle call does not target the in-progress instance"
  status=1
fi
recursion_fresh_clone() {
  if ! "$IYI" build -o "$WORK_NATIVE/recursion_mutant$EXE" "$REPO_NATIVE/bench/selfhost_recursion_target_probe.iyi" > "$WORK/recursion_mutant_build.log" 2>&1; then
    body_build_failed "$WORK/recursion_mutant_build.log"
    return $?
  fi
  if ! "$WORK/recursion_mutant$EXE" "$REPO_NATIVE/bench/fixtures/lowcall_recursive_named_mixed.iyi" "$REPO_NATIVE/src" > "$WORK/recursion_mutant.txt" 2>"$WORK/recursion_mutant.err"; then
    echo "INVALID MUTANT: recursion probe failed to run" >&2
    cat "$WORK/recursion_mutant.err" >&2
    return 2
  fi
  awk '/^recursive_named_mixed target=.* typed-params Bool,Bool$/ { id = $2; if (!(id in seen)) { seen[id] = 1; kinds++ } n++ } END { exit !(n == 1 && kinds == 1) }' "$WORK/recursion_mutant.txt"
}
unit_cycle_targets_ok() {
  if ! "$IYI" build -o "$WORK_NATIVE/unit_cycle_probe$EXE" "$REPO_NATIVE/bench/selfhost_recursion_target_probe.iyi" > "$WORK/unit_cycle_build.log" 2>&1; then
    echo "INVALID MUTANT: unit cycle probe failed to build" >&2
    cat "$WORK/unit_cycle_build.log" >&9
    return 2
  fi
  "$WORK/unit_cycle_probe$EXE" "$REPO_NATIVE/bench/fixtures/lowcall_cycle_untyped_clone.iyi" "$REPO_NATIVE/src" unit-keys "$REPO_NATIVE/bench/fixtures" > "$WORK/unit_cycle.log" 2>&1 || { cat "$WORK/unit_cycle.log" >&9; return 2; }
  grep -Fxq 'unit-key-equal=true' "$WORK/unit_cycle.log"
}
unit_cycle_targets_ok || status=1
body_prove prove_mutation "unit helper cycle uses its defining owner" "$MAIN_VISITOR" \
  "      key_owner = owner if owner.iyi_unit" \
  "      key_owner = rec_type if owner.iyi_unit" -- unit_cycle_targets_ok || status=1
body_prove prove_mutation "a recursive call targets a fresh clone" "$MAIN_VISITOR" \
  "@call_target_defs[call] = frame.definition" \
  "@call_target_defs.delete(call)" -- recursion_fresh_clone || status=1
named_keys_at_expected() {
  if ! "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/named_keys_build.log" 2>&1; then
    body_build_failed "$WORK/named_keys_build.log"
    return $?
  fi
  count=$("$MUT_TD" --instances "$REPO_NATIVE/bench/fixtures/sem_bodies_named_instance_cache.iyi" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | awk '/^typed instances:/ { print $3 }') || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  [ "${count:-}" = 8 ] || return 1
  count=$("$MUT_TD" --instances "$REPO_NATIVE/bench/fixtures/sem_bodies_named_recursion_fanout.iyi" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | awk '/^typed instances:/ { print $3 }') || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  [ "${count:-}" = 5 ]
}
forward_keys_at_expected() {
  if ! "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/forward_keys_build.log" 2>&1; then
    body_build_failed "$WORK/forward_keys_build.log"
    return $?
  fi
  for name in sem_bodies_forward_recursion sem_bodies_forward_controls; do
    fixture="$REPO/bench/fixtures/$name.iyi"
    case "$name" in
      sem_bodies_forward_recursion) expected=4 ;;
      sem_bodies_forward_controls) expected=7 ;;
    esac
    if ! "$MUT_TD" --instances "$(native_path "$fixture")" "$REPO_NATIVE/src" > "$WORK/forward_instances.txt" 2>"$WORK/forward_instances.err"; then
      echo "INVALID MUTANT: typed dump failed to run for $name" >&2
      cat "$WORK/forward_instances.err" >&2
      return 2
    fi
    count=$(awk '/^typed instances:/ { print $3 }' "$WORK/forward_instances.txt")
    [ "${count:-}" = "$expected" ] || return 1
    "$ORACLE" "$(native_path "$fixture")" > "$WORK/forward_hosted.txt" 2>"$WORK/forward_hosted.err" || { cat "$WORK/forward_hosted.err" >&9; return 2; }
    if ! "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" > "$WORK/forward_port.txt" 2>"$WORK/forward_port.err"; then
      echo "INVALID MUTANT: typed dump failed to run for $name" >&2
      cat "$WORK/forward_port.err" >&2
      return 2
    fi
    sort "$WORK/forward_hosted.txt" > "$WORK/forward_hosted.sorted"
    sort "$WORK/forward_port.txt" > "$WORK/forward_port.sorted"
    diff -u "$WORK/forward_hosted.sorted" "$WORK/forward_port.sorted" || return 1
  done
}
forward_keys_at_expected || status=1
body_prove prove_mutation "forwarded block uses fresh node identity" "$MAIN_VISITOR" \
  '    if callee.uses_block_arg?' '    if false && callee.uses_block_arg?' -- forward_keys_at_expected || status=1
body_prove prove_mutation "forwarded stack key uses node identity" "$MAIN_VISITOR" \
  '      key = key + block_key(target_def, blk, call_node)' '      key = key + "&#{blk.node_id}"' -- forward_keys_at_expected || status=1
body_prove prove_mutation "forwarded cache key uses node identity" "$MAIN_VISITOR" \
  '      key = key + block_key(origin, blk, call_node)' '      key = key + "&#{blk.node_id}"' -- forward_keys_at_expected || status=1
body_prove prove_mutation "yielding callees share forwarded block identity" "$MAIN_VISITOR" \
  '    if callee.uses_block_arg?' '    if true' -- forward_keys_at_expected || status=1
body_prove prove_mutation "written captured blocks share identity" "$MAIN_VISITOR" \
  '    "&#{block.node_id}"' '    callee.uses_block_arg? ? "&written" : "&#{block.node_id}"' -- forward_keys_at_expected || status=1
forward_components_at_expected() {
  if ! "$IYI" build -o "$WORK_NATIVE/forward_components$EXE" "$REPO_NATIVE/bench/fixtures/bodies_forward_block_key_probe.iyi" > "$WORK/forward_components_build.log" 2>&1; then
    body_build_failed "$WORK/forward_components_build.log"
    return $?
  fi
  local rc=0
  body_assertion_probe 'bodies_forward_block_key_probe\.iyi:(45|46|47|48|49|53|55|68|70)' \
    'argument type was omitted from a key|return type was omitted from a key|virtual argument type was erased|virtual return type was erased|same forwarded proc type did not share both keys|written blocks were merged|yielding blocks were merged|same-entry proc-only cache missed|proc-only cache accepted changed entry flow' \
    "$WORK/forward_components$EXE" || rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  grep -Fxq 'forwarded block key components and identity controls: passed' "$WORK/body_assertion.log" || return 2
}
forward_components_at_expected || status=1
body_prove prove_mutation "a cached block omits its proc-only captures" "$MAIN_VISITOR" \
  '      node.as(ProcLiteral).def.body.accept(self)' '      nil' -- forward_components_at_expected || status=1
body_prove prove_mutation "forwarded proc argument type is omitted" "$MAIN_VISITOR" \
  '                    parts << "#{text.bytesize}:#{text}"' '                    nil' -- forward_components_at_expected || status=1
body_prove prove_mutation "forwarded proc return type is omitted" "$MAIN_VISITOR" \
  '                  text = proc_type.as(ProcInstanceType).return_type.full_name
                  parts << "#{text.bytesize}:#{text}"' \
  '                  text = proc_type.as(ProcInstanceType).return_type.full_name
                  nil' -- forward_components_at_expected || status=1
body_prove prove_mutation "forwarded proc argument type is devirtualized" "$MAIN_VISITOR" \
  '                    text = arg_type.full_name' '                    text = arg_type.devirtualize.full_name' -- forward_components_at_expected || status=1
body_prove prove_mutation "forwarded proc return type is devirtualized" "$MAIN_VISITOR" \
  '                  text = proc_type.as(ProcInstanceType).return_type.full_name' '                  text = proc_type.as(ProcInstanceType).return_type.devirtualize.full_name' -- forward_components_at_expected || status=1
body_prove prove_mutation "a call with named arguments is not cached" "$MAIN_VISITOR" \
  '      key = key + "|named(" + entries.join(",") + ")"' \
  '      return nil' -- named_keys_at_expected || status=1
body_prove prove_mutation "a named argument key drops its name" "$MAIN_VISITOR" \
  '        entries << "#{arg_name.bytesize}:#{arg_name}=#{text.bytesize}:#{text}"' \
  '        entries << "#{text.bytesize}:#{text}"' -- named_keys_at_expected || status=1
body_prove prove_mutation "program defs use their declared owner" "$MAIN_VISITOR" \
  "        instance_owner = declared_owner if declared_owner.is_a?(SemanticProgram)" \
  "        instance_owner = rec_type if declared_owner.is_a?(SemanticProgram)" -- owner_mutant_at_expected || status=1
# A class-variable initializer is typed in number_initializer_symbols' pre-pass (pretype_initializer, hosted
# visit_class_vars_initializers), so type_class_var_initializer's own metaclass scope only meets values that pass
# untyped (nil) or are already typed. The pre-pass sets the scope for instance-variable initializers too; the class
# variable fixture is what falls below its floor (`@@value : Int32 = make` finds no instance method make).
body_prove prove_mutation "class variable initializer uses its owner's metaclass" "$MAIN_VISITOR" \
  "    inner.scope = owner.metaclass" \
  "    inner.scope = owner" -- bodies_at_floor || status=1
body_prove prove_mutation "class variable literal is guessed before body typing" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "      assign_class_var(target.as(ClassVar), node.value)" \
  "      nil" -- bodies_at_floor || status=1
body_prove prove_mutation "lib call result type" "$MAIN_VISITOR" \
  "set_type(node, target.result_type.as(Type))" \
  "set_type(node, @program.nil_type)" -- bodies_at_floor || status=1
body_prove prove_mutation "next value joins the block type" "$MAIN_VISITOR" \
  "blk_type = merge_jump_values(body_type, @next_types)" \
  "blk_type = body_type" -- bodies_at_floor || status=1
body_prove prove_mutation "return value joins the def type" "$MAIN_VISITOR" \
  "body_type = merge_jump_values(child_type(body.as(ASTNode)), @return_types)" \
  "body_type = child_type(body.as(ASTNode))" -- bodies_at_floor || status=1
body_prove prove_mutation "self in a declared type names the receiver" "$MAIN_VISITOR" \
  "return o.as(Type) unless o.is_a?(SemanticProgram)" \
  "return @program unless o.is_a?(SemanticProgram)" -- bodies_at_floor || status=1
body_prove prove_mutation "a call hits the def-instance cache" "$MAIN_VISITOR" \
  "        return instance" \
  "        return nil" -- bodies_at_floor || status=1
body_prove prove_mutation "a generic instance copies its declared instance variable with the argument" "$REPO/src/compiler/types/types.iyi" \
  "TypeQueries.replace_type_parameters(source_type, @type_vars)" \
  "source_type" -- bodies_at_floor || status=1
body_prove prove_mutation "an imported name is not in scope in its def's body" "$MAIN_VISITOR" \
  "enter_file_scope(target_def)" \
  "nil" -- bodies_at_floor || status=1
body_prove prove_mutation "a block body is typed in the scope of the call that owns it" "$MAIN_VISITOR" \
  "@scope = owner.scope" \
  "@scope = @program" -- bodies_at_floor || status=1
body_prove prove_mutation "a call to a top-level fun with a body is refused" "$MAIN_VISITOR" \
  "return visit_global_fun_call(node, global_fun) if own.empty?" \
  "return false if own.empty?" -- bodies_at_floor || status=1
body_prove prove_mutation "a trait definition is typed in its own type" "$MAIN_VISITOR" \
  "def visit(node : TraitDef) : Bool" \
  "def visit_trait_def_off(node : TraitDef) : Bool" -- bodies_at_floor || status=1
trait_dispatch_at_expected() {
  if ! "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1; then
    body_build_failed "$WORK/mut_build.log"
    return $?
  fi
  "$ORACLE" "$REPO_NATIVE/bench/fixtures/sem_bodies_trait_dispatch.iyi" 2>"$WORK/body_mut_run.err" | sort > "$WORK/trait.oracle" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$REPO_NATIVE/bench/fixtures/sem_bodies_trait_dispatch.iyi" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/trait.port" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  grep -Fxq '32:10 Call String' "$WORK/trait.oracle" &&
    grep -Fxq '32:10 Call String' "$WORK/trait.port"
}
trait_dispatch_at_expected || status=1
body_prove prove_mutation "trait implementers dispatch without argument dispatch" "$MAIN_VISITOR" \
  "          if seen_owners.includes?(owner_name)" \
  "          if true" -- trait_dispatch_at_expected || status=1
body_prove prove_mutation "a proc literal is typed as a Proc" "$MAIN_VISITOR" \
  "def visit(node : ProcLiteral) : Bool" \
  "def visit_proc_literal_off(node : ProcLiteral) : Bool" -- bodies_at_floor || status=1
body_prove prove_mutation "a call body is not typed in the scope of its owner" "$MAIN_VISITOR" \
  "    enter_owner_scope(lookup_owner)" \
  "    nil" -- bodies_at_floor || status=1
body_prove prove_mutation "a block whose declared output is _ is checked against a type" "$MAIN_VISITOR" \
  "unless out_node.is_a?(Underscore)" \
  $'if out_node.is_a?(Underscore)\n                    set_type(node, @program.nil_type)\n                  else' -- typed_fixture_at_floor \
  "$REPO/bench/fixtures/sem_bodies_block_output.iyi" || status=1
body_prove prove_mutation "a call-site __LINE__ expands as a string" "$MAIN_VISITOR" \
  'literal = magic.expand_node(node.location, node.end_location).at(node)' \
  'literal = StringLiteral.new("?").at(node)' -- bodies_at_floor || status=1
body_prove prove_mutation "if x narrows a truthy variable in its then branch" "$MAIN_VISITOR" \
  "    filter_vars(cond_type_filters, then_flow)
    then_dead = @narrowed_out" \
  "    nil
    then_dead = @narrowed_out" -- bodies_at_floor || status=1
body_prove prove_mutation "if x.nil?, unless x and !x narrow the else branch" "$MAIN_VISITOR" \
  "    filter_vars(TypeFilters.invert(cond_type_filters), else_flow)
    else_dead = @narrowed_out" \
  "    nil
    else_dead = @narrowed_out" -- bodies_at_floor || status=1
body_prove prove_mutation "while cond narrows its variable in the loop body" "$MAIN_VISITOR" \
  "      filter_vars(cond_type_filters)" \
  "      nil" -- bodies_at_floor || status=1
body_prove prove_mutation "early exit in then branch narrows the rest of the body" "$MAIN_VISITOR" \
  "        elsif then_unreachable
          merged_vars[name] = else_var" \
  "        elsif false
          merged_vars[name] = else_var" -- bodies_at_floor || status=1
bodies_verdict
