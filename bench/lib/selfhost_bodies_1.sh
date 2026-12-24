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
# CI runs this part as two gates, bench/selfhost_bodies_1a_exercise.sh and bench/selfhost_bodies_1b_exercise.sh, with
# MUTATION_PART=1/2 and 2/2 (bench/lib/mutation.sh): each checks every fixture and makes half of the proofs. Alone it
# makes every proof, and is the one that raises the floor. It took 6,275 s on a Linux runner and 8,176 s on a Windows
# one, of 10,800 and 9,000 (run 49988495785).
#
#   bash bench/lib/selfhost_bodies_1.sh
#
# Environment:
#   BODIES_RAISE=1   write each floor up to the measured count (never lower)
#
# Exit status 0 when every fixture reaches its floor and every check and proof
# holds, 1 otherwise.
set -u
set -o pipefail

REPO="$(cd "$(dirname "$0")/../.." && pwd)"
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
    echo "# A count may only rise. Raise with: BODIES_RAISE=1 bash bench/lib/selfhost_bodies_1.sh"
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
  '        next if blk.declares?(k)' '        nil' -- block_parameter_shadow_at_expected || status=1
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
  "    t = @program.remove_alias_if_simple(t) if t.is_a?(AliasType)" \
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
# ir_defined_names IR: the names of the functions an IR file defines, one per line. An MSVC target escapes a symbol's
# punctuation as `.XX.` (`*` is `.2A.`, `<` is `.3C.`, `+` is `.2B.`, a space is `.20.`) and leaves it unquoted, so
# names are read back unescaped before any matching.
ir_defined_names() {
  perl -ne 'next unless /^define [^@]*@(?:"([^"]*)"|([^\s(]+))\(/; my $n = defined $1 ? $1 : $2;
    $n =~ s/\.([0-9A-F]{2})\./chr hex $1/ge; print "$n\n"' "$1"
}
# defined_names IR PREFIX: the functions an IR file defines whose names start with PREFIX, one per line, sorted.
defined_names() {
  ir_defined_names "$1" | PREFIX="$2" perl -ne 'print if index($_, $ENV{PREFIX}) == 0' | LC_ALL=C sort -u
}
# A `return`/`next`/`break` in an `is_a?` branch that the argument's type rules out carries an untyped value.
# Hosted binds nothing from it, so the def, the block and the call keep the types of the other exits
# (`dead_isa_return<DeadMod+>:DeadMod+`, not the declared DeadTy+). Checked on the functions both compilers emit
# for the fixture: the typed dump leaves the block calls of lines 42-43 untyped either way.
dead_isa_names() {
  defined_names "$1" '*dead_'
}
# The functions a compiler emitted into the module *1* whose names match the extended regex *2*, sorted.
fixture_emitted_names() {
  ir_defined_names "$1" | grep -E "$2" | sort -u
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

# A variable first assigned in a block a loop yields to is not a variable of the def's entry: hosted stores no nil into it
# before its first assignment, and the block is typed once more only when a captured name grew. Typed again whatever it
# left, the port started such a variable from the first typing's type and stored a nil into it at the def's entry (and at
# the block's start), where hosted stores none. The nil tags each side loads in the one function
# bench/fixtures/bodies_block_local_init.iyi runs through (`S#run`) must be as many.
block_local_init_at_expected() {
  local base=bodies_block_local_init name='*S#run<Bool>:Int32' symbol target=() hosted_n port_n
  symbol="@\"$name\""
  case "$HOST_ID" in # both sides write the host's IR: the port's own default target is not the host's on every runner
    linux-x86_64) target=(--target x86_64-unknown-linux-gnu) ;;
    windows-x86_64) target=(--target x86_64-pc-windows-msvc) ;;
  esac
  if [ "$HOST_OS" = windows ]; then # an MSVC target's function names are escaped (Iyi.safe_mangling), so LLVM writes them unquoted
    symbol='@.2A.S.23.run.3C.Bool.3E..3A.Int32('
  fi
  "$IYI" build -o "$WORK_NATIVE/local_init_compiler$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/local_init_build.log" 2>&1 || { body_build_failed "$WORK/local_init_build.log"; return $?; }
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/local_init_compiler$EXE"; then
    echo "  INVALID MUTANT: compiler signature failed" >&9
    return 2
  fi
  local fixture="$REPO/bench/fixtures/$base.iyi"
  rm -f "$WORK/${base}_hosted.ll" "$WORK/$base.port.ll"
  ( cd "$WORK" && "$IYI" build --no-debug --emit llvm-ir -o "$WORK_NATIVE/${base}_hosted$EXE" "$(native_path "$fixture")" ) > "$WORK/$base.err" 2>&1 || { cat "$WORK/$base.err" >&9; return 2; }
  if ! "$WORK/local_init_compiler$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/$base.port.ll" --pipeline typed "${target[@]}" --prelude --emit ir > "$WORK/$base.err" 2>&1; then
    echo "decisive: the port refused $base: $(grep -m1 -E 'Error|panic|refused' "$WORK/$base.err")"
    return 1
  fi
  hosted_n="$(awk -v n="$symbol" 'index($0, "define") == 1 && index($0, n) { p = 1 } p { print } p && /^}/ { exit }' "$WORK/${base}_hosted.ll" | grep -c 'Nil:type_id')"
  port_n="$(awk -v n="$symbol" 'index($0, "define") == 1 && index($0, n) { p = 1 } p { print } p && /^}/ { exit }' "$WORK/$base.port.ll" | grep -c 'Nil:type_id')"
  if [ "$hosted_n" = 0 ]; then
    echo "INVALID PROOF: hosted's $name has no nil tag at all in $base" >&9
    return 2
  fi
  if [ "$hosted_n" != "$port_n" ]; then
    echo "decisive: $name loads $port_n nil tags in the port and $hosted_n in hosted"
    return 1
  fi
}

# A callee first typed from a branch a type filter narrowed out is typed on its own, as hosted types it: its live
# return widens it, its error is the program's even when only the narrowed-out branch reaches it, and its exhaustive
# case gets the `raise "Unhandled case: ..."` arm hosted's cleanup adds (an unreachable branch's own case gets none).
dead_first_callee_at_expected() {
  "$IYI" build -o "$WORK_NATIVE/dead_first_compiler$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/dead_first_build.log" 2>&1 || { body_build_failed "$WORK/dead_first_build.log"; return $?; }
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/dead_first_compiler$EXE"; then
    echo "  INVALID MUTANT: compiler signature failed" >&9
    return 2
  fi
  local name fixture rc side
  for name in bodies_dead_first_widen bodies_dead_first_case bodies_dead_first_error bodies_dead_only_error; do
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
        defined_names "$WORK/${name}_$side.ll" '*first_' > "$WORK/$name.$side.names"
      done
      if [ ! -s "$WORK/$name.hosted.names" ]; then
        echo "INVALID PROOF: hosted emits no first_ function for $name" >&9
        return 2
      fi
      if ! cmp -s "$WORK/$name.hosted.names" "$WORK/$name.port.names"; then
        echo "decisive: $name's functions differ from hosted's"
        return 1
      fi
      # The live call reuses the instance the narrowed-out branch typed; its arm for a value outside the members
      # must call the raise, not end in the bare `unreachable` a dead case keeps.
      if [ "$name" = bodies_dead_first_case ]; then
        for side in hosted port; do
          awk '/^define .*first_number/ { f = 1 } f && /Unhandled case/ { found = 1 } f && /^}/ { f = 0 } END { exit !found }' "$WORK/${name}_$side.ll" && continue
          [ "$side" = hosted ] && { echo "INVALID PROOF: hosted's first_number does not raise the unhandled case" >&9; return 2; }
          echo "decisive: the port's first_number has no unhandled-case raise"
          return 1
        done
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
    defined_names "$WORK/dead_block_$side.ll" '*dblk_' > "$WORK/dead_block.$side.names"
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

# What a narrowed-out branch (an `if` branch, the tail after it, a block, the callee flow after a yield or call it
# leaves unbound) refuses on typed values is still the program's: hosted types that code and rejects each fixture;
# the port must refuse it with hosted's message.
dead_refusal_at_expected() {
  "$IYI" build -o "$WORK_NATIVE/dead_refusal_compiler$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/dead_refusal_build.log" 2>&1 || { body_build_failed "$WORK/dead_refusal_build.log"; return $?; }
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/dead_refusal_compiler$EXE"; then
    echo "  INVALID MUTANT: compiler signature failed" >&9
    return 2
  fi
  local name message fixture rc
  for name in after_yield after_call block captured output proc if else tail literal infer while while_cond recv_arg \
    recv_call_arg generic_callee or or_right while_widen narrow_while narrow_while_widen cast_unread cast_yield cast_object \
    yield_top ivar_top cvar_top; do
    case "$name" in
      generic_callee) message="undefined method 'nope2' for Int32" ;;
      cast_unread | cast_yield) message="can't cast Int32 to String" ;;
      cast_object) message="can't cast to Object yet" ;;
      yield_top) message="can't use \`yield\` outside a method" ;;
      ivar_top) message="can't use instance variables at the top level" ;;
      cvar_top) message="can't use class variables at the top level" ;;
      output) message="expected block to return Int32, not String" ;;
      literal) message="undefined method 'nope' for Array(Int32)" ;;
      infer) message="can't infer block return type, try to cast the block body with \`as\`: \`{ value.as(Int32) }\` writes down the type the block returns, which nothing else here says" ;;
      *) message="undefined method 'nope' for Int32" ;;
    esac
    fixture="$REPO/bench/fixtures/bodies_dead_refuse_$name.iyi"
    if "$IYI" build --no-codegen "$(native_path "$fixture")" > "$WORK/dead_refuse_$name.hosted.err" 2>&1 ||
       ! grep -Fq "Error: $message" "$WORK/dead_refuse_$name.hosted.err"; then
      echo "INVALID PROOF: hosted did not refuse bodies_dead_refuse_$name with \"$message\"" >&9
      cat "$WORK/dead_refuse_$name.hosted.err" >&9
      return 2
    fi
    rc=0
    "$WORK/dead_refusal_compiler$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/dead_refuse_$name.port$EXE" --pipeline typed --prelude > "$WORK/dead_refuse_$name.port.out" 2> "$WORK/dead_refuse_$name.port.err" || rc=$?
    # A class variable assigned in a def at the top level is refused by the declarations' scan of every such def (hosted's guess
    # pass refuses it, called or not), before any typing reaches the dead block that holds it: the refusal is the declarations'.
    if [ "$name" = cvar_top ]; then
      refused_as_expected=1
      [ "$rc" -eq 1 ] && grep -Fxq "iyi-compile-native: declarations: $message" "$WORK/dead_refuse_$name.port.err" && refused_as_expected=0
    else
      refused_as_expected=1
      expected_refusal "$rc" "$WORK/dead_refuse_$name.port.err" src/compiler/semantic/main_visitor.iyi "^$(printf '%s' "$message" | sed 's/[][\\.*^$()+?{}|]/\\&/g')$" && refused_as_expected=0
    fi
    if [ "$refused_as_expected" -ne 0 ]; then
      echo "decisive: the port did not refuse bodies_dead_refuse_$name as hosted does (exit $rc)"
      return 1
    fi
  done
}

# Literals and proc literals holding a value with no type, in a narrowed-out branch's block and the callee flow after
# the yield it leaves unbound: hosted builds the fixture, and the port's build for the host's own target must run as
# hosted's does (where the port has no target the host runs, the port must build it).
dead_untyped_literals_at_expected() {
  local target=() runs=1
  case "$HOST_ID" in
    darwin-arm64) ;;
    linux-x86_64) target=(--target x86_64-unknown-linux-gnu) ;;
    windows-x86_64) target=(--target x86_64-pc-windows-msvc) ;;
    *) runs=0 ;;
  esac
  "$IYI" build -o "$WORK_NATIVE/dead_literals_compiler$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/dead_literals_build.log" 2>&1 || { body_build_failed "$WORK/dead_literals_build.log"; return $?; }
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/dead_literals_compiler$EXE"; then
    echo "  INVALID MUTANT: compiler signature failed" >&9
    return 2
  fi
  local fixture="$REPO/bench/fixtures/${1:-bodies_dead_untyped_literals}.iyi"
  if ! ( cd "$WORK" && "$IYI" build --no-debug -o "$WORK_NATIVE/dead_literals_hosted$EXE" "$(native_path "$fixture")" ) > "$WORK/dead_literals.hosted.err" 2>&1 ||
     ! "$WORK/dead_literals_hosted$EXE" > "$WORK/dead_literals.hosted.out" 2>&1 || [ ! -s "$WORK/dead_literals.hosted.out" ]; then
    echo "INVALID PROOF: hosted did not build and run the dead-literals fixture" >&9
    cat "$WORK/dead_literals.hosted.err" "$WORK/dead_literals.hosted.out" >&9
    return 2
  fi
  rm -f "$WORK/dead_literals_port$EXE"
  if ! "$WORK/dead_literals_compiler$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/dead_literals_port$EXE" --pipeline typed --prelude ${target[@]+"${target[@]}"} > "$WORK/dead_literals.port.err" 2>&1; then
    echo "decisive: the port refused the dead-literals fixture: $(grep -m1 -E 'Error|BUG|panic|refused|undefined' "$WORK/dead_literals.port.err")"
    return 1
  fi
  [ "$runs" = 1 ] || return 0
  "$WORK/dead_literals_port$EXE" > "$WORK/dead_literals.port.out" 2>&1 || { echo "decisive: the port's dead-literals build failed to run"; return 1; }
  if ! cmp -s "$WORK/dead_literals.hosted.out" "$WORK/dead_literals.port.out"; then
    echo "decisive: the port's dead-literals build prints otherwise than hosted's"
    return 1
  fi
}

# A generic trait instance (`Enumerable(Int32)`) laid out as a stored value: hosted lays it out as the union of the types that
# implement it with those arguments, or as the one implementer, and the port does the same (typer.iyi llvm_type): the fixture
# builds and prints as hosted's.
trait_instance_stored_at_expected() {
  local target=()
  case "$HOST_ID" in
    linux-x86_64) target=(--target x86_64-unknown-linux-gnu) ;;
    windows-x86_64) target=(--target x86_64-pc-windows-msvc) ;;
  esac
  "$IYI" build -o "$WORK_NATIVE/trait_stored_compiler$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/trait_stored_build.log" 2>&1 || { body_build_failed "$WORK/trait_stored_build.log"; return $?; }
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/trait_stored_compiler$EXE"; then
    echo "  INVALID MUTANT: compiler signature failed" >&9
    return 2
  fi
  local fixture="$REPO/bench/fixtures/bodies_trait_instance_stored.iyi"
  if ! ( cd "$WORK" && "$IYI" build --no-debug -o "$WORK_NATIVE/trait_stored_hosted$EXE" "$(native_path "$fixture")" ) > "$WORK/trait_stored.hosted.err" 2>&1; then
    echo "INVALID PROOF: hosted did not build the generic trait instance fixture" >&9
    cat "$WORK/trait_stored.hosted.err" >&9
    return 2
  fi
  rm -f "$WORK/trait_stored_port$EXE"
  if ! "$WORK/trait_stored_compiler$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/trait_stored_port$EXE" --pipeline typed --prelude ${target[@]+"${target[@]}"} > "$WORK/trait_stored.port.err" 2>&1; then
    echo "decisive: the port refused the generic trait instance fixture: $(grep -m1 '^iyi-compile-native' "$WORK/trait_stored.port.err")"
    return 1
  fi
  [ "$HOST_ID" = darwin-arm64 ] || [ "$HOST_ID" = linux-x86_64 ] || [ "$HOST_ID" = windows-x86_64 ] || return 0
  "$WORK/trait_stored_hosted$EXE" > "$WORK/trait_stored.hosted.out" 2>&1 || { echo "INVALID PROOF: the hosted build did not run" >&9; return 2; }
  "$WORK/trait_stored_port$EXE" > "$WORK/trait_stored.port.out" 2>&1 || { echo "decisive: the port's build of the generic trait instance fixture failed to run"; return 1; }
  if ! cmp -s "$WORK/trait_stored.hosted.out" "$WORK/trait_stored.port.out"; then
    echo "decisive: the port's generic trait instance build prints otherwise than hosted's"
    return 1
  fi
}

# dead_untyped_literals_at_expected for the proofs of what a narrowed-out yield with an untyped value leaves of its block
# (bodies_dead_yield_live, bodies_dead_yield_widen). Two rules keep such a yield from retyping a block a live yield typed:
# type_yielded_block binds none of its values, and Yield#visit does not retype a block typed before. The fixtures' live
# yield comes first, so either rule alone gives hosted's result and a proof that removes one is not decisive: this check
# switches the second off in the mutated copy first (the proof's own copy of the file is restored by prove_mutation).
dead_untyped_no_retype_at_expected() {
  local rule="      if block_typed_before && yielded.any? { |given| given.nil? }" off="      if false && yielded.any? { |given| given.nil? }"
  grep -qF -- "$rule" "$MAIN_VISITOR" || { echo "  INVALID MUTANT: the retyping rule is not where the check switches it off" >&9; return 2; }
  # The clean baseline calls this too: the file is put back as it was found, whoever mutated it.
  mutation_with_line "$MAIN_VISITOR" "$rule" "$off" dead_untyped_literals_at_expected "$@"
}

# nested_blocks_bounded_at_expected FIXTURE SECONDS: the port compiles FIXTURE (blocks nested deep that each widen a
# captured variable) in under SECONDS: a block typed again with the entry it learned costs the depth, typed again at every
# level it costs two to the power of the depth.
nested_blocks_bounded_at_expected() {
  local target=()
  case "$HOST_ID" in
    linux-x86_64) target=(--target x86_64-unknown-linux-gnu) ;;
    windows-x86_64) target=(--target x86_64-pc-windows-msvc) ;;
  esac
  "$IYI" build -o "$WORK_NATIVE/nested_blocks_compiler$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/nested_blocks_build.log" 2>&1 || { body_build_failed "$WORK/nested_blocks_build.log"; return $?; }
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/nested_blocks_compiler$EXE"; then
    echo "  INVALID MUTANT: compiler signature failed" >&9
    return 2
  fi
  local fixture="$REPO/bench/fixtures/$1.iyi" started=$SECONDS elapsed
  rm -f "$WORK/nested_blocks_port$EXE"
  if ! "$WORK/nested_blocks_compiler$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/nested_blocks_port$EXE" --pipeline typed --prelude ${target[@]+"${target[@]}"} > "$WORK/nested_blocks.port.err" 2>&1; then
    echo "decisive: the port refused $1: $(grep -m1 -E 'Error|BUG|panic|refused|undefined' "$WORK/nested_blocks.port.err")"
    return 1
  fi
  elapsed=$((SECONDS - started))
  if [ "$elapsed" -ge "$2" ]; then
    echo "decisive: the port took $elapsed s to compile $1, over the $2 s bound"
    return 1
  fi
}

# A `while` whose condition narrows a variable out has a body hosted types all the same, leaving what depends on the
# variable untyped (an array literal of `t.v`, a block-less `b = blk` for a `blk` that is only nil in one instance of
# the def): the port's build must run as hosted's does (where the port has no target the host runs, it must build it).
dead_while_run_at_expected() {
  local target=() runs=1
  case "$HOST_ID" in
    darwin-arm64) ;;
    linux-x86_64) target=(--target x86_64-unknown-linux-gnu) ;;
    windows-x86_64) target=(--target x86_64-pc-windows-msvc) ;;
    *) runs=0 ;;
  esac
  "$IYI" build -o "$WORK_NATIVE/dead_while_compiler$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/dead_while_build.log" 2>&1 || { body_build_failed "$WORK/dead_while_build.log"; return $?; }
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/dead_while_compiler$EXE"; then
    echo "  INVALID MUTANT: compiler signature failed" >&9
    return 2
  fi
  local fixture="$REPO/bench/fixtures/bodies_dead_while_cond.iyi"
  if ! ( cd "$WORK" && "$IYI" build --no-debug -o "$WORK_NATIVE/dead_while_hosted$EXE" "$(native_path "$fixture")" ) > "$WORK/dead_while.hosted.err" 2>&1 ||
     ! "$WORK/dead_while_hosted$EXE" > "$WORK/dead_while.hosted.out" 2>&1 || [ ! -s "$WORK/dead_while.hosted.out" ]; then
    echo "INVALID PROOF: hosted did not build and run the dead-while fixture" >&9
    cat "$WORK/dead_while.hosted.err" "$WORK/dead_while.hosted.out" >&9
    return 2
  fi
  rm -f "$WORK/dead_while_port$EXE"
  if ! "$WORK/dead_while_compiler$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/dead_while_port$EXE" --pipeline typed --prelude ${target[@]+"${target[@]}"} > "$WORK/dead_while.port.err" 2>&1; then
    echo "decisive: the port refused the dead-while fixture: $(grep -m1 -E 'Error|BUG|panic|refused|undefined|cannot be typed' "$WORK/dead_while.port.err")"
    return 1
  fi
  [ "$runs" = 1 ] || return 0
  "$WORK/dead_while_port$EXE" > "$WORK/dead_while.port.out" 2>&1 || { echo "decisive: the port's dead-while build failed to run"; return 1; }
  if ! cmp -s "$WORK/dead_while.hosted.out" "$WORK/dead_while.port.out"; then
    echo "decisive: the port's dead-while build prints otherwise than hosted's"
    return 1
  fi
}

# Literals and proc literals with an untyped part in a narrowed-out `if` branch are typed from their other parts, as
# hosted binds them, and widen the defs they reach: the functions both compilers emit must be the same
# (`dtl_arr<DtlMod+>:(Array(Int32) | Int32)`), and the port's build for the host's own target must run as hosted's.
dead_typed_literals_at_expected() {
  local target=() runs=1 side
  case "$HOST_ID" in
    darwin-arm64) ;;
    linux-x86_64) target=(--target x86_64-unknown-linux-gnu) ;;
    windows-x86_64) target=(--target x86_64-pc-windows-msvc) ;;
    *) runs=0 ;;
  esac
  "$IYI" build -o "$WORK_NATIVE/dead_typed_compiler$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/dead_typed_build.log" 2>&1 || { body_build_failed "$WORK/dead_typed_build.log"; return $?; }
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/dead_typed_compiler$EXE"; then
    echo "  INVALID MUTANT: compiler signature failed" >&9
    return 2
  fi
  local fixture="$REPO/bench/fixtures/bodies_dead_typed_literals.iyi"
  rm -f "$WORK/dead_typed_hosted.ll" "$WORK/dead_typed_port.ll" "$WORK/dead_typed_run$EXE"
  if ! ( cd "$WORK" && "$IYI" build --no-debug --emit llvm-ir -o "$WORK_NATIVE/dead_typed_hosted$EXE" "$(native_path "$fixture")" ) > "$WORK/dead_typed.hosted.err" 2>&1 ||
     ! "$WORK/dead_typed_hosted$EXE" > "$WORK/dead_typed.hosted.out" 2>&1 || [ ! -s "$WORK/dead_typed.hosted.out" ]; then
    echo "INVALID PROOF: hosted did not build and run the dead-typed-literals fixture" >&9
    cat "$WORK/dead_typed.hosted.err" "$WORK/dead_typed.hosted.out" >&9
    return 2
  fi
  if ! "$WORK/dead_typed_compiler$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/dead_typed_port.ll" --pipeline typed --prelude --emit ir > "$WORK/dead_typed.port.err" 2>&1; then
    echo "decisive: the port refused the dead-typed-literals fixture: $(grep -m1 -E 'Error|BUG|panic|refused|undefined' "$WORK/dead_typed.port.err")"
    return 1
  fi
  for side in hosted port; do
    defined_names "$WORK/dead_typed_$side.ll" '*dtl_' > "$WORK/dead_typed.$side.names"
  done
  if ! grep -Fxq '*dtl_arr<DtlMod+>:(Array(Int32) | Int32)' "$WORK/dead_typed.hosted.names"; then
    echo "INVALID PROOF: hosted did not widen dtl_arr with the narrowed-out branch's Array(Int32)" >&9
    cat "$WORK/dead_typed.hosted.names" >&9
    return 2
  fi
  if ! cmp -s "$WORK/dead_typed.hosted.names" "$WORK/dead_typed.port.names"; then
    echo "decisive: the dead-typed-literals fixture's functions differ from hosted's"
    diff -u "$WORK/dead_typed.hosted.names" "$WORK/dead_typed.port.names" >&9
    return 1
  fi
  if ! "$WORK/dead_typed_compiler$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/dead_typed_run$EXE" --pipeline typed --prelude ${target[@]+"${target[@]}"} > "$WORK/dead_typed.run.err" 2>&1; then
    echo "decisive: the port did not build the dead-typed-literals fixture: $(grep -m1 -E 'Error|BUG|panic|refused|undefined' "$WORK/dead_typed.run.err")"
    return 1
  fi
  [ "$runs" = 1 ] || return 0
  "$WORK/dead_typed_run$EXE" > "$WORK/dead_typed.port.out" 2>&1 || { echo "decisive: the port's dead-typed-literals build failed to run"; return 1; }
  if ! cmp -s "$WORK/dead_typed.hosted.out" "$WORK/dead_typed.port.out"; then
    echo "decisive: the port's dead-typed-literals build prints otherwise than hosted's"
    return 1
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
  "    if false" -- strict_typing_at_expected "^no overload matches 'VirtualCopy\.new'$" \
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
  "      elsif cond_var && then_frame.kept?(name, then_var, cond_var) && else_frame.kept?(name, else_var, cond_var)" \
  "      elsif cond_var && false" -- emitted_names_at_expected bodies_if_restore '^\*restore_' \
  '*restore_take_a<(RestoreGMeta | RestoreMod+ | Nil)>:Int32' '*restore_take_d<(RestoreGMeta | RestoreMod+ | Nil)>:Int32' || status=1
# Hosted visit(Call): a call with a block rebinds every variable, so an enclosing `if` merges them again.
body_prove prove_mutation "a call with a block rebinds every variable" "$MAIN_VISITOR" \
  "    note_rebind_all if node.block || node.block_arg" \
  "    nil" -- emitted_names_at_expected bodies_block_call_rebind '^\*blockcall_' \
  '*blockcall_subs_a<BlockCallTy+>:Array(BlockCallTy+)' || status=1
# Hosted codegen_type_filter: an is_a? test matches the object's type filtered by the tested type.
body_prove prove_mutation "an is_a? test matches the object's filtered type" "$REPO/src/compiler/lower/lower.iyi" \
  "  low.last = match_type_id(low, ot, ft, tid)" \
  "  low.last = match_type_id(low, ot, const_t.as(Type), tid)" -- emitted_names_at_expected bodies_isa_filter_match '^(\*isa_filter_|~match<)' \
  '~match<(IsaFilterGMeta | IsaFilterMeta+)>' || status=1
body_prove prove_mutation "a callee first typed from a narrowed-out branch is typed on its own" "$MAIN_VISITOR" \
  "    @dead_depth = 0" \
  "    @dead_depth = old_dead_depth" -- dead_first_callee_at_expected || status=1
body_prove prove_mutation "a block a narrowed-out branch writes may leave its yield untyped" "$MAIN_VISITOR" \
  "    body_type = child_type(blk.body) unless body_type || blk_dead_extra > 0" \
  "    body_type = child_type(blk.body) unless body_type" -- dead_block_at_expected || status=1
body_prove prove_mutation "a captured block a narrowed-out branch writes keeps its declared output" "$MAIN_VISITOR" \
  "                if block_type.nil? && (@dead_depth > 0 || captured_leaf)" \
  "                if false" -- dead_block_at_expected || status=1
body_prove prove_mutation "what a narrowed-out block or the flow after it refuses is still refused" "$MAIN_VISITOR" \
  "    nodes.each_with_index { |refused, index| refuse_live(refused, messages[index]) }" \
  "    nil" -- dead_refusal_at_expected || status=1
body_prove prove_mutation "a captured block's body must fit its declared output" "$MAIN_VISITOR" \
  "                    unless expected.is_a?(VoidType) || return_fits?(bt, expected)" \
  "                    unless true" -- dead_refusal_at_expected || status=1
body_prove prove_mutation "a cast no filtering of the object by its target allows is refused where the cast is typed" "$MAIN_VISITOR" \
  "    refuse_impossible_cast(node)" \
  "    nil" -- dead_refusal_at_expected || status=1
body_prove prove_mutation "a cast of a local a loop assigns is not judged with the type before the loop's assignments" "$MAIN_VISITOR" \
  "    message = nil if message && loop_assigned_object?(node)" \
  "    nil" -- dead_untyped_literals_at_expected bodies_cast_loop_widened || status=1
body_prove prove_mutation "an assignment in a branch or block of a body is no initializer: the class variable starts with the last direct one" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  $'  def initializer_here? : Bool\n    @outside_def && @initializer_nest == 0\n  end' \
  $'  def initializer_here? : Bool\n    @outside_def\n  end' -- dead_untyped_literals_at_expected bodies_cvar_body_order || status=1
body_prove prove_mutation "an assignment in a branch or block of a body is a store that runs where the body runs it, not its variable's initializer again" "$REPO/src/compiler/lower/lower.iyi" \
  "    if in_class_body?(low) && low.analysed.program.class_var_initializer_values.has_key?(node.as(Assign).value.object_id)" \
  "    if in_class_body?(low)" -- dead_untyped_literals_at_expected bodies_cvar_nested_runs || status=1
body_prove prove_mutation "a class variable declared with a type and assigned by a later statement of the body takes that value as its initializer" "$MAIN_VISITOR" \
  '          kept = @program.class_var_last_initializer["#{mod_type.full_name} #{cvar_node.name}"]? if kept.nil?' \
  '          nil' -- dead_untyped_literals_at_expected bodies_cvar_body_order || status=1
body_prove prove_mutation "a block is checked as the code that wrote it, not as the dead branch of the callee that yields it" "$MAIN_VISITOR" \
  "      @inert_depth = owner.inert_depth" \
  "      nil" -- dead_refusal_at_expected || status=1
for fixture in bodies_inert_cast_unread bodies_inert_cast_yield; do
  body_prove prove_mutation "a cast in a block written in a branch the cleanup never walks is not refused, whatever the callee does with the block ($fixture)" "$MAIN_VISITOR" \
    "      @inert_depth = owner.inert_depth" \
    "      nil" -- dead_untyped_literals_at_expected "$fixture" || status=1
done
body_prove prove_mutation "a cast to Object, Reference or Class is refused" "$REPO/src/compiler/semantic/type_nodes.iyi" \
  '  return "can'"'"'t cast to Object yet" if id == program.types["Object"].object_id' \
  "  nil" -- dead_refusal_at_expected || status=1
body_prove prove_mutation "a class variable assigned another's assignment is guessed as its value is" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '      return guess_type(node.as(Assign).value) if assigned.is_a?(Var) || assigned.is_a?(ClassVar) || assigned.is_a?(InstanceVar)' \
  '      return guess_type(node.as(Assign).value) if assigned.is_a?(Var)' -- dead_untyped_literals_at_expected bodies_cvar_assign_value || status=1
body_prove prove_mutation "a yield outside any def is refused where it is typed" "$MAIN_VISITOR" \
  '      return refuse(node, "can'"'"'t use `yield` outside a method")' \
  "      return false" -- dead_refusal_at_expected || status=1
body_prove prove_mutation "a parameter assigned to a variable takes the variable's type as its restriction (hosted RestrictionsAugmenter)" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '  augment_restrictions(program)' \
  '  nil' -- dead_untyped_literals_at_expected bodies_restriction_augment || status=1
body_prove prove_mutation "an enum new of a literal whose enum has a base type other than Int32 passes the base's width, not an i32" "$REPO/src/compiler/lower/primitives.iyi" \
  $'      base = enum_type.as(EnumType).base_type\n    end\n    if base && numeric_literal_autocast?' \
  $'      base = nil\n    end\n    if base && numeric_literal_autocast?' -- dead_untyped_literals_at_expected bodies_enum_new_base || status=1
body_prove prove_mutation "a variable an initialize assigns takes the merge with every other assignment of the class, not the first initialize's type alone" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  $'            if guess = og.guesses[pi.name]?\n              arg_type = program.type_merge(arg_type, guess.type)\n            end' \
  $'            nil' -- dead_untyped_literals_at_expected bodies_initialize_merge || status=1
body_prove prove_mutation "a class variable of type Nil is the empty Nil struct" "$REPO/src/compiler/lower/class_var.iyi" \
  $'  return ir if cvar.type.is_a?(NilType)' \
  $'  nil' -- dead_untyped_literals_at_expected bodies_cvar_nil_zero || status=1
body_prove prove_mutation "a class variable of any type declared without a value is zero, as hosted's get_global_var makes it" "$REPO/src/compiler/lower/class_var.iyi" \
  $'  if !nilable_reference_type?(cvar.type)\n    return nilable_proc_global(low, cvar, name, cvar_ir_type(low, cvar), st)\n  end' \
  $'  if !nilable_reference_type?(cvar.type)\n    refuse_port("lower: class variable #{cvar.name} is declared without an initialiser and is not a nilable reference, proc or union: its zero value is not ported yet (hosted class_var.cr: declare_class_var)")\n  end' -- dead_untyped_literals_at_expected bodies_cvar_nil_zero || status=1
body_prove prove_mutation "StaticArray(U, N).new written in a StaticArray method reads the instance's own N beside a free U" "$MAIN_VISITOR" \
  $'      return own.as(StaticArrayInstanceType).size_int if vars.size == 2 && name == vars[1]' \
  $'      nil' -- dead_untyped_literals_at_expected bodies_static_array_map || status=1
body_prove prove_mutation "a StaticArray method's written return type reads the instance's own N beside a free U" "$REPO/src/compiler/semantic/restrictions.iyi" \
  $'          elsif size_node.as(Path).names[0] == base_type.as(GenericClassType).type_vars[1]' \
  $'          elsif false' -- dead_untyped_literals_at_expected bodies_static_array_map || status=1
body_prove prove_mutation "a symbol literal matches a parameter that is an enum with a member of its name" "$REPO/src/compiler/semantic/match.iyi" \
  $'      return target.is_a?(EnumType) && !target.as(EnumType).find_member(node.as(SymbolLiteral).value).nil?' \
  $'      return false' -- dead_untyped_literals_at_expected bodies_symbol_enum_arg || status=1
body_prove prove_mutation "a symbol passed to an enum parameter is the member of that name" "$REPO/src/compiler/lower/call.iyi" \
  $'    elsif at.full_name != target_type.full_name && (member = symbol_enum_member_value(low, arg_node, target_type))' \
  $'    elsif false && (member = symbol_enum_member_value(low, arg_node, target_type))' -- dead_untyped_literals_at_expected bodies_symbol_enum_arg || status=1
body_prove prove_mutation "a symbol passed to an enum parameter of a dispatched call is the member of that name" "$REPO/src/compiler/lower/call.iyi" \
  $'        elsif member = symbol_enum_member_value(low, arguments[i], params[i])' \
  $'        elsif false && (member = symbol_enum_member_value(low, arguments[i], params[i]))' -- dead_untyped_literals_at_expected bodies_symbol_enum_arg || status=1
body_prove prove_mutation "a symbol literal default of an enum parameter is the member of that name" "$MAIN_VISITOR" \
  $'      if member = symbol_enum_member_path(node.value, allowed_type)' \
  $'      if false && (member = symbol_enum_member_path(node.value, allowed_type))' -- dead_untyped_literals_at_expected bodies_symbol_enum_arg || status=1
body_prove prove_mutation "a symbol literal assigned to a variable of an enum type is the member of that name" "$MAIN_VISITOR" \
  $'    if assign && (member = symbol_enum_member_path(value, declared))' \
  $'    if false && assign && (member = symbol_enum_member_path(value, declared))' -- dead_untyped_literals_at_expected bodies_symbol_enum_arg || status=1
body_prove prove_mutation "a symbol literal that declares a local of an enum type is the member of that name" "$MAIN_VISITOR" \
  $'        elsif node.var.is_a?(Var) && (member = symbol_enum_member_path(val, decl_type))' \
  $'        elsif false && node.var.is_a?(Var) && (member = symbol_enum_member_path(val, decl_type))' -- dead_untyped_literals_at_expected bodies_symbol_enum_arg || status=1
body_prove prove_mutation "a symbol literal that initializes an instance variable of an enum type is accepted as that member" "$MAIN_VISITOR" \
  $'        elsif (node.var.is_a?(InstanceVar) || node.var.is_a?(ClassVar)) && (enum_type = symbol_enum_target(val, decl_type))' \
  $'        elsif false && (node.var.is_a?(InstanceVar) || node.var.is_a?(ClassVar)) && (enum_type = symbol_enum_target(val, decl_type))' -- dead_untyped_literals_at_expected bodies_symbol_enum_arg || status=1
body_prove prove_mutation "a symbol literal initializer is no mismatch with its instance variable's enum type when an instance is typed" "$MAIN_VISITOR" \
  $'          unless val_type.subtype_of?(declared) || !symbol_enum_target(value, declared).nil?' \
  $'          unless val_type.subtype_of?(declared)' -- dead_untyped_literals_at_expected bodies_symbol_enum_arg || status=1
body_prove prove_mutation "a symbol literal that initializes an instance variable of an enum type is stored as that member" "$REPO/src/compiler/lower/primitives.iyi" \
  $'      if (enum_type = symbol_enum_target(init.value, declared)) && (member = symbol_enum_member_value(low, init.value, declared))' \
  $'      if false && (enum_type = symbol_enum_target(init.value, declared)) && (member = symbol_enum_member_value(low, init.value, declared))' -- dead_untyped_literals_at_expected bodies_symbol_enum_arg || status=1
body_prove prove_mutation "an instance of a generic made with a class named like a type parameter (Array of a class T) is no instance of the parameter" "$REPO/src/compiler/types/types.iyi" \
  $'    type.is_a?(TypeParameterType) ? "\'" + type.full_name : type.full_name' \
  $'    type.full_name' -- dead_untyped_literals_at_expected bodies_typevar_named_class || status=1
body_prove prove_mutation "replacing a type parameter by a class of the same name is a replacement, not no change" "$REPO/src/compiler/types/types.iyi" \
  $'      return inst if replaced.object_id == element.object_id' \
  $'      return inst if replaced.full_name == element.full_name' -- dead_untyped_literals_at_expected bodies_typevar_named_class || status=1
body_prove prove_mutation "a list of type arguments replaced by classes named like the parameters is a replacement" "$REPO/src/compiler/types/types.iyi" \
  $'      return false unless a[i].object_id == b[i].object_id' \
  $'      return false unless a[i].full_name == b[i].full_name' -- dead_untyped_literals_at_expected bodies_typevar_named_class || status=1
body_prove prove_mutation "a module member of a union receiver is looked up over its includers" "$MAIN_VISITOR" \
  $'        if TypeIndirection.includer_dispatch?(member)\n          includers = TypeIndirection.includers_value_type(member)' \
  $'        if false && TypeIndirection.includer_dispatch?(member)\n          includers = TypeIndirection.includers_value_type(member)' -- dead_untyped_literals_at_expected bodies_module_union || status=1
body_prove prove_mutation "a module nothing includes has no arm in a union receiver" "$MAIN_VISITOR" \
  $'          next if includers.object_id == member.object_id' \
  $'' -- dead_untyped_literals_at_expected bodies_module_union || status=1
body_prove prove_mutation "a generic module nothing includes is i1, so a nilable variable of it is typed" "$REPO/src/compiler/lower/typer.iyi" \
  $'      return @table.int1\n    end\n    if (type.is_a?(NonGenericModuleType)' \
  $'      raise "BUG: create_llvm_type for #{type.full_name} is not ported yet (hosted llvm_typer.cr)"\n    end\n    if (type.is_a?(NonGenericModuleType)' -- dead_untyped_literals_at_expected bodies_module_union || status=1
body_prove prove_mutation "a symbol literal that initializes a class variable of an enum type is that member" "$REPO/src/compiler/lower/class_var.iyi" \
  $'  if literal.is_a?(SymbolLiteral) && !symbol_enum_target(literal, cvar.type).nil?' \
  $'  if false && literal.is_a?(SymbolLiteral) && !symbol_enum_target(literal, cvar.type).nil?' -- dead_untyped_literals_at_expected bodies_symbol_enum_arg || status=1
body_prove prove_mutation "a receiverless call in a method of Nil's metaclass is a call on that class" "$REPO/src/compiler/lower/call.iyi" \
  $'      if ct.is_a?(NonGenericClassType) || ct.is_a?(NonGenericModuleType) || ct.is_a?(EnumType) || ct.is_a?(GenericClassType) || TypeQueries.class_itself?(ct)' \
  $'      if ((ct.is_a?(NonGenericClassType) || ct.is_a?(NonGenericModuleType) || ct.is_a?(EnumType) || ct.is_a?(GenericClassType)) && !ct.is_a?(NilType)) || TypeQueries.class_itself?(ct)' -- dead_untyped_literals_at_expected bodies_module_class || status=1
body_prove prove_mutation "class of a value typed as a module with one includer is evaluated as that includer's metaclass" "$REPO/src/compiler/lower/call.iyi" \
  $'    if primitive == "class" && node.obj\n' \
  $'    if false && node.obj\n' -- dead_untyped_literals_at_expected bodies_module_class || status=1
body_prove prove_mutation "class of a value typed as a module with one includer is the includer's metaclass, not the module's" "$REPO/src/compiler/lower/primitives.iyi" \
  $'    t1 = trait_class_receiver || receiver_type(low, obj.as(ASTNode))' \
  $'    t1 = receiver_type(low, obj.as(ASTNode))' -- dead_untyped_literals_at_expected bodies_module_class || status=1
body_prove prove_mutation "an instance of a generic trait is laid out as the union of its implementers" "$REPO/src/compiler/lower/typer.iyi" \
  '    if type.is_a?(GenericModuleInstanceType) || type.is_a?(GenericTraitInstanceType)
      implementors = module_implementors(type)' \
  '    if type.is_a?(GenericModuleInstanceType)
      implementors = module_implementors(type)' -- trait_instance_stored_at_expected || status=1
body_prove prove_mutation "an instance variable written in a def at the top level is refused where it is assigned" "$MAIN_VISITOR" \
  '      if target_type.is_a?(SemanticProgram)
        return refuse(node, "can'"'"'t use instance variables at the top level")' \
  '      if false
        return refuse(node, "can'"'"'t use instance variables at the top level")' -- dead_refusal_at_expected || status=1
body_prove prove_mutation "a class variable written in a def at the top level is refused where it is assigned" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '    raise_at target, "can'"'"'t use class variables at the top level" if target.is_a?(ClassVar)' \
  '    nil if target.is_a?(ClassVar)' -- dead_refusal_at_expected || status=1
body_prove prove_mutation "a proc literal a narrowed-out block writes still refuses what its body refused" "$MAIN_VISITOR" \
  "    inner.surface_dead_refusals(0) if @dead_depth > 0" \
  "    nil" -- dead_refusal_at_expected || status=1
body_prove prove_mutation "an untyped typeof leaves its generic untyped, not refused" "$REPO/src/compiler/semantic/type_nodes.iyi" \
  "  return if arg.is_a?(TypeOf)" \
  "  nil" -- dead_untyped_literals_at_expected bodies_dead_while_cond || status=1
body_prove prove_mutation "a proc literal a narrowed-out branch writes reads its untyped locals as no type" "$MAIN_VISITOR" \
  "      inner.untyped_locals = @untyped_locals.dup" \
  "      nil" -- dead_untyped_literals_at_expected bodies_dead_typed_literals || status=1
body_prove prove_mutation "a narrowed-out branch's proc literal with an untyped body is a NoReturn proc, not refused" "$MAIN_VISITOR" \
  "    body_type = @program.no_return_type if body_type.nil? && @dead_depth > 0" \
  "    nil" -- dead_untyped_literals_at_expected bodies_dead_typed_literals || status=1
body_prove prove_mutation "a local untyped on both paths of an if stays untyped after it" "$MAIN_VISITOR" \
  "      elsif else_unreachable || (!then_unreachable && else_untyped.has_key?(name))
        merged_untyped[name] = reason" \
  "      elsif else_unreachable || (!then_unreachable && else_untyped.has_key?(name))
        nil" -- dead_untyped_literals_at_expected || status=1
body_prove prove_mutation "a local untyped past an if whose then branch returns stays untyped" "$MAIN_VISITOR" \
  "        merged_untyped[name] = reason unless then_vars.has_key?(name) || else_vars.has_key?(name) || cond_vars.has_key?(name)" \
  "        nil" -- dead_untyped_literals_at_expected || status=1
# The block a narrowed-out branch passes stays narrowed out while its live callee yields it: typed live, its proc
# literals (`->{ t }`) would read the narrowed-out `t` as never assigned. (sem_bodies_narrowed_block_capture's `other`
# no longer tells: a local narrowed out on the path past its `if`s now reads as no type there too.)
body_prove prove_mutation "a yielded block keeps its writer's narrowed-out branch" "$MAIN_VISITOR" \
  "      @dead_depth = @dead_depth + owner.dead_depth" \
  "      @dead_depth = old_yield_dead_depth" -- dead_untyped_literals_at_expected || status=1
body_prove prove_mutation "a narrowed-out if branch still refuses what it refused on typed values" "$MAIN_VISITOR" \
  "    surface_dead_refusals(then_mark) if then_dead" \
  "    nil" -- dead_refusal_at_expected || status=1
# The body of a `while` whose condition narrows a variable out is a narrowed-out body: nothing it leaves untyped is
# refused as an untyped read, and what it refused on typed values (`1.nope`, `a.nope` before `a` widens) is the
# program's, by the first pass's text.
body_prove prove_mutation "a while body whose condition narrows a variable out is typed as live code" "$MAIN_VISITOR" \
  "      @dead_depth = @dead_depth + 1 if body_dead" \
  "      nil" -- dead_while_run_at_expected || status=1
body_prove prove_mutation "a narrowed-out while body keeps what its passes refused on typed values" "$MAIN_VISITOR" \
  "      if @speculation.depth == @loop_speculation" \
  "      if @speculation.depth == 0" -- dead_refusal_at_expected || status=1
body_prove prove_mutation "a narrowed-out while loop still refuses what its body refused on typed values" "$MAIN_VISITOR" \
  "      surface_dead_refusals(loop_dead_mark)" \
  "      nil" -- dead_refusal_at_expected || status=1
body_prove prove_mutation "a narrowed-out while body's widened pass keeps its refusals for the first pass's text" "$MAIN_VISITOR" \
  "      discard_loop_pass(entry_mark, refusal_mark)" \
  "      discard_loop_pass(entry_mark, refusal_mark)
      drop_dead_refusals(loop_dead_mark)" -- dead_refusal_at_expected || status=1
body_prove prove_mutation "a narrowed-out else branch still refuses what it refused on typed values" "$MAIN_VISITOR" \
  "    surface_dead_refusals(else_mark) if else_dead" \
  "    nil" -- dead_refusal_at_expected || status=1
body_prove prove_mutation "a narrowed-out branch's typeof has the type of its typed expressions" "$REPO/src/compiler/semantic/type_nodes.iyi" \
  "  return false if types.empty? || !(complete || visitor.dead?)" \
  "  return false if types.empty? || !complete" -- dead_typed_literals_at_expected || status=1
# A `while` in a narrowed-out branch (bodies_dead_refuse_while, _while_cond), a call whose receiver has no type
# (_recv_arg, _recv_call_arg, _generic_callee) and an `||` with an untyped operand (_or, _or_right) are typed all the
# same, and what they refuse on typed values is the program's.
body_prove prove_mutation "a loop's settled pass keeps what its narrowed-out branch refused" "$MAIN_VISITOR" \
  "      if @speculation.depth == @loop_speculation" \
  "      if @speculation.depth == 0" -- dead_refusal_at_expected || status=1
body_prove prove_mutation "a loop in a narrowed-out branch keeps what each of its passes refused, the first first" "$MAIN_VISITOR" \
  "      discard_loop_pass(entry_mark, refusal_mark)
      if exits = block_exits" \
  "      discard_loop_pass(entry_mark, refusal_mark)
      drop_dead_refusals(0)
      if exits = block_exits" -- dead_refusal_at_expected || status=1
body_prove prove_mutation "a call on an untyped receiver in a narrowed-out branch still types its arguments" "$MAIN_VISITOR" \
  "        if @total || @speculation.depth > 0 || @dead_depth > 0" \
  "        if @total || @speculation.depth > 0" -- dead_refusal_at_expected || status=1
body_prove prove_mutation "an if in a narrowed-out branch with an untyped then side takes its else side's type" "$MAIN_VISITOR" \
  "    elsif else_type && (then_unreachable || then_dead || speculative || @dead_depth > 0)" \
  "    elsif else_type && (then_unreachable || then_dead || speculative)" -- dead_refusal_at_expected || status=1
body_prove prove_mutation "an if in a narrowed-out branch with an untyped else side takes its then side's type" "$MAIN_VISITOR" \
  "    elsif then_type && (else_unreachable || else_dead || speculative || @dead_depth > 0)" \
  "    elsif then_type && (else_unreachable || else_dead || speculative)" -- dead_refusal_at_expected || status=1
# A yield in a narrowed-out branch of a value with no type binds nothing to the block's parameter, so reading it is
# untyped and not refused (bodies_dead_yield_param, outside a loop and inside one).
body_prove prove_mutation "a block parameter a narrowed-out yield gives no value is untyped, not read before assignment" "$MAIN_VISITOR" \
  "    unless binds
      blk.args.each do |arg|" \
  "    if false
      blk.args.each do |arg|" -- dead_untyped_literals_at_expected bodies_dead_yield_param || status=1
# A dead yield of a block a live yield already typed leaves the parameters' types alone (bodies_dead_yield_live): untyped,
# the block body is typed again without them and the lowering emits unreachable code (the program dies with SIGILL).
body_prove prove_mutation "a block parameter a live yield typed stays typed under a narrowed-out yield of the same block" "$MAIN_VISITOR" \
  "        if bound = type_of?(arg)
          @vars[arg.name] = bound
          next
        end
" \
  "" -- dead_untyped_no_retype_at_expected bodies_dead_yield_live || status=1
# A yield in a narrowed-out branch that passes a value with no type binds none of its values to the block's parameters,
# the typed ones included (bodies_dead_yield_widen): hosted's gather_yield_block_arg_types stops at the first untyped
# value, and a typed one would widen a parameter a live yield typed.
body_prove prove_mutation "a narrowed-out yield with an untyped value binds none of its typed values to the block's parameters" "$MAIN_VISITOR" \
  "    while binds && i < blk.args.size" \
  "    while i < blk.args.size" -- dead_untyped_no_retype_at_expected bodies_dead_yield_widen || status=1
# A block's captured variable starts the block at the type of the writer's flow joined with what the block leaves it
# (bodies_block_entry_widen): hosted binds the block's entry variable to its exit variable (main_visitor.cr visit(Block)),
# for a callee that yields once as for one that yields in a loop.
body_prove prove_mutation "a block that leaves a captured variable with another type is typed again with it at its start" "$MAIN_VISITOR" \
  "          revisit = true unless after.subtype_of?(entry)" \
  "          revisit = false" -- dead_untyped_literals_at_expected bodies_block_entry_widen || status=1
body_prove prove_mutation "the flow at a next of a block is not joined to the block's start" "$MAIN_VISITOR" \
  "      @block_next_states << @vars.dup" \
  "      nil" -- dead_untyped_literals_at_expected bodies_block_entry_widen || status=1
# The block is typed again until no entry grows (bodies_block_entry_chain): hosted propagates the binding to a fixed point.
body_prove prove_mutation "a block that widens a chain of captured variables is typed again only once" "$MAIN_VISITOR" \
  "        revisit = true unless block_entry_bound(name, passes < SHRINKING_PASSES ? before : entry) == entry" \
  "        revisit = false" -- dead_untyped_literals_at_expected bodies_block_entry_chain || status=1
# The widening write may sit in a branch or loop the run does not reach, in a nested block after a read, or in a generic def
# (bodies_block_entry_branch): the block's start is what the block leaves, not what the writes the run reaches leave.
body_prove prove_mutation "a block that leaves a captured variable with another type in a branch is typed again with it at its start" "$MAIN_VISITOR" \
  "          revisit = true unless after.subtype_of?(entry)" \
  "          revisit = false" -- dead_untyped_literals_at_expected bodies_block_entry_branch || status=1
# Nested blocks that each widen a captured variable are typed in time that grows with the depth (bodies_block_entry_nested):
# a block remembers the entry it learned within the typing of the outermost block it is written in.
if nested_blocks_bounded_at_expected bodies_block_entry_nested 10; then
  echo "  bodies_block_entry_nested compiles in the bound"
else
  echo "  FAIL: bodies_block_entry_nested does not compile in the bound"
  status=1
fi
# A block a loop yields to is typed again only when what it left a captured variable is wider than what it started with
# (bodies_block_nested_maps): typed again whatever it left, each level of nested `map`s doubled the typing of the levels
# inside it, 2^14 times for these fourteen.
if nested_blocks_bounded_at_expected bodies_block_nested_maps 15; then
  echo "  bodies_block_nested_maps compiles in the bound"
else
  echo "  FAIL: bodies_block_nested_maps does not compile in the bound"
  status=1
fi
# A def that yields from a loop and binds no free output (bodies_block_nested_rep) has no scratch typing of its block: the
# bound holds by the revisit condition alone, which the proof below removes. (The nested maps above stay linear by the
# scratch typing, so they no longer guard this condition.)
if nested_blocks_bounded_at_expected bodies_block_nested_rep 15; then
  echo "  bodies_block_nested_rep compiles in the bound"
else
  echo "  FAIL: bodies_block_nested_rep does not compile in the bound"
  status=1
fi
body_prove prove_mutation "a block in a loop-yielding def is typed again whatever it left a captured variable" "$MAIN_VISITOR" \
  $'    revisit = false\n    if ctx = callee_context_vars' \
  $'    revisit = @block_may_repeat\n    if ctx = callee_context_vars' -- nested_blocks_bounded_at_expected bodies_block_nested_rep 15 || status=1
# A call whose def binds its free output from the block (`map`) types the block before the body and again at the yield, and
# a block written inside it was reached by both (bodies_block_nested_maps_scratch): the typing before the body is kept for
# the outermost call, so each level costs the depth, not twice the levels inside it.
if nested_blocks_bounded_at_expected bodies_block_nested_maps_scratch 15; then
  echo "  bodies_block_nested_maps_scratch compiles in the bound"
else
  echo "  FAIL: bodies_block_nested_maps_scratch does not compile in the bound"
  status=1
fi
body_prove prove_mutation "a block typed before its call's body is typed again at every call that reaches it" "$MAIN_VISITOR" \
  $'    if @call_depth > 1 && @dead_depth == 0 &&' \
  $'    if false && @call_depth > 1 && @dead_depth == 0 &&' -- nested_blocks_bounded_at_expected bodies_block_nested_maps_scratch 15 || status=1
if block_local_init_at_expected; then
  echo "  bodies_block_local_init: a variable first assigned in a block gets no nil before its assignment, as hosted's"
else
  echo "  FAIL: bodies_block_local_init: the port stores a nil hosted does not"
  status=1
fi
body_prove prove_mutation "a block in a loop-yielding def is typed again, and its variables start from the first typing's" "$MAIN_VISITOR" \
  $'    revisit = false\n    if ctx = callee_context_vars' \
  $'    revisit = @block_may_repeat\n    if ctx = callee_context_vars' -- block_local_init_at_expected || status=1
body_prove prove_mutation "a block typed again starts from no entry it learned" "$MAIN_VISITOR" \
  "    close_loop_hint(blk.object_id, entry_now)" \
  "    @loop_hint_depth -= 1" -- nested_blocks_bounded_at_expected bodies_block_entry_nested 10 || status=1
body_prove prove_mutation "a narrowed-out block with a free output and no type cannot infer its return type" "$MAIN_VISITOR" \
  "      if @dead_depth > 0 && @speculation.depth == 0" \
  "      if false" -- dead_refusal_at_expected || status=1
body_prove prove_mutation "the tail after a narrowed-out branch's returning if still refuses what it refused" "$MAIN_VISITOR" \
  "        surface_dead_refusals(dead_mark)" \
  "        nil" -- dead_refusal_at_expected || status=1
body_prove prove_mutation "a narrowed-out block a callee yields from its own block may stay untyped" "$MAIN_VISITOR" \
  "      if final_blk_t = ((written_dead || untyped_reason?(blk).nil?) ? type_of?(blk) : child_type(blk))" \
  "      if final_blk_t = child_type(blk)" -- dead_typed_literals_at_expected || status=1
strict_fixture="$REPO/bench/fixtures/sem_bodies_digest_reach.iyi"
body_prove prove_mutation "an unnameable virtual Self probe stays caller-typed" "$REPO/src/compiler/semantic/definition_typing.iyi" \
  "    written.is_a?(Self) && TypeQueries.virtual_type(scope).is_a?(VirtualType)" \
  "    false" -- strict_typing_at_expected "^no overload matches 'BodiesDigestReachHelper::ConcreteDigest\.new'$" \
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
# The port's refusal of a top-level return, found by the greps at the end (a build that succeeds has neither line).
top_return_refused() {
  "$1" "$(native_path "$REPO/bench/fixtures/$2.iyi")" -o "$WORK_NATIVE/$2.native" --pipeline typed --prelude --probe-phase > "$WORK/$2.port.log" 2>&1 || true
  grep -Fxq "iyi: panic: can't return from top level" "$WORK/$2.port.log" && grep -Fxq "iyi-compile-native: bodies: can't return from top level" "$WORK/$2.port.log"
}
# A `return` outside any def (top-level code, a block written there) is refused as hosted refuses it, at the `return`.
for top_return in bodies_return_top_block bodies_return_top_level bodies_return_top_dead; do
  if "$IYI" build --no-codegen "$REPO_NATIVE/bench/fixtures/$top_return.iyi" > "$WORK/$top_return.hosted.log" 2>&1 ||
     ! grep -Fxq "Error: can't return from top level" "$WORK/$top_return.hosted.log"; then
    echo "  FAIL: hosted did not refuse $top_return with its message"
    cat "$WORK/$top_return.hosted.log"
    status=1
  fi
  if ! top_return_refused "$WORK/leaf_bad.compiler$EXE" "$top_return"; then
    echo "  FAIL: port did not refuse $top_return with hosted's message"
    cat "$WORK/$top_return.port.log"
    status=1
  fi
done
top_return_mutant_at_expected() {
  "$IYI" build -o "$WORK_NATIVE/return_mut$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/return_mut.build.log" 2>&1 || { body_build_failed "$WORK/return_mut.build.log"; return $?; }
  top_return_refused "$WORK/return_mut$EXE" "$1"
}
return_mismatch_mutant_at_expected() {
  "$IYI" build -o "$WORK_NATIVE/return_mut$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/return_mut.build.log" 2>&1 || { body_build_failed "$WORK/return_mut.build.log"; return $?; }
  return_mismatch_at_expected "$WORK/return_mut$EXE" "$@"
}
body_prove prove_mutation "a return written at the top level is typed as a return of the yielding method" "$MAIN_VISITOR" \
  '    if @current_def.nil? && @literal_def.nil? && @fun_inline_file.nil?' \
  '    if false' -- top_return_mutant_at_expected bodies_return_top_block || status=1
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
  '      @return_owner = owner.return_owner' \
  '      nil' -- return_mismatch_mutant_at_expected \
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
  # A refusal deferred for a late-instance retry (LateInstances) never raises in the bodies task, so no
  # `iyi: panic:` line is printed; the refusal that stands is printed by the tool as `bodies: <message>`.
  grep -Fxq "iyi: panic: $3" "$WORK/$2.port.log" && return 0
  grep -Fxq "iyi-compile-native: bodies: $3" "$WORK/$2.port.log" && return 0
  echo "decisive: the port refused $2 otherwise: $(awk 'NR == 1' "$WORK/$2.port.log")"
  return 1
}
CALL_ALIAS_LINE="expected argument #1 to 'redef_take' to be RedefC, not RedefTy"
CALL_CHAIN_LINE="expected argument #1 to 'chain_take' to be ChainC, not ChainTy"
CALL_PARTIAL_LINE="expected argument #1 to 'partial_only' to be PartialTy, not PartialTy"
CALL_SENTENCE_LINE="expected argument #1 to 'sentence_take' to be Array(SentenceTy), Int32, SentenceC or String, not Float64"
CALL_OVERLOAD_LINE="expected argument #1 to 'partial_ov' to be PartialOvC, not PartialOvTy"
CALL_SECOND_LINE="expected argument #2 to 'partial_sec' to be PartialSecTy, not PartialSecTy"
CALL_OWNER_LINE="undefined method 'try' for OwnerA (compile-time type is (OwnerBase | Nil))"
CALL_ALIAS_EXPECTED_LINE="expected argument #1 to 'alias_take' to be AliasTy or String, not Int32"
for call_case in \
  "bodies_call_partial_union;$CALL_PARTIAL_LINE" \
  "bodies_call_partial_nilable;expected argument #1 to 'nilable_take' to be (NilableTy | Nil) or NilableC, not (NilableTy | Nil)" \
  "bodies_call_union_receiver;undefined method 'only_ty' for Int32 (compile-time type is (Int32 | ReceiverTy))" \
  "bodies_call_alias_redefine;$CALL_ALIAS_LINE" \
  "bodies_call_alias_chain;$CALL_CHAIN_LINE" \
  "bodies_call_expected_sentence;$CALL_SENTENCE_LINE" \
  "bodies_call_partial_overload;$CALL_OVERLOAD_LINE" \
  "bodies_call_partial_second;$CALL_SECOND_LINE" \
  "bodies_call_virtual_generic_owner;$CALL_OWNER_LINE" \
  "bodies_call_alias_expected;$CALL_ALIAS_EXPECTED_LINE"; do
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
  '          whole = r.is_a?(Union) ? union_takes_whole?(r.as(Union), arg_t, rec_type, d) : true' \
  '          whole = true' -- call_refusal_mutant_at_expected \
  bodies_call_partial_union "$CALL_PARTIAL_LINE" || status=1
prove_mutation "an argument-type mismatch names the argument's virtual type" "$MAIN_VISITOR" \
  '      actual_type_str = shown_name(e_actual[e_key.index { |key| key == found_key }.as(Int32)].devirtualize)' \
  '      actual_type_str = e_actual[e_key.index { |key| key == found_key }.as(Int32)].full_name' -- call_refusal_mutant_at_expected \
  bodies_call_partial_union "$CALL_PARTIAL_LINE" || status=1
prove_mutation "several expected types are joined with or alone" "$MAIN_VISITOR" \
  '      expected_types_str = CallError.to_sentence(uniq_exp.sorted)' \
  '      expected_types_str = uniq_exp.sorted.join(" or ")' -- call_refusal_mutant_at_expected \
  bodies_call_expected_sentence "$CALL_SENTENCE_LINE" || status=1
prove_mutation "a partial mismatch also names the overloads that take none of the argument" "$MAIN_VISITOR" \
  '        expected_list << e_expected[k] if e_extra[k] && e_key[k] == chosen && !expected_list.includes?(e_expected[k])' \
  '        expected_list << e_expected[k] if e_key[k] == chosen && !expected_list.includes?(e_expected[k])' -- call_refusal_mutant_at_expected \
  bodies_call_partial_overload "$CALL_OVERLOAD_LINE" || status=1
prove_mutation "a partial mismatch is not named before a whole one" "$MAIN_VISITOR" \
  '    first_extra = e_extra.index { |extra| extra }' \
  '    first_extra = nil.as(Int32?)' -- call_refusal_mutant_at_expected \
  bodies_call_partial_second "$CALL_SECOND_LINE" || status=1
prove_mutation "an alias of an alias of a union is not followed to the union" "$REPO/src/compiler/semantic/top_level.iyi" \
  '      while found.is_a?(AliasType) && seen < 64' \
  '      while false && found.is_a?(AliasType)' -- call_refusal_mutant_at_expected \
  bodies_call_alias_chain "$CALL_CHAIN_LINE" || status=1
prove_mutation "an alias of a hierarchy union is compared as its members' union" "$REPO/src/compiler/semantic/top_level.iyi" \
  '        if first_found.virtual?' \
  '        if false' -- call_refusal_mutant_at_expected \
  bodies_call_alias_redefine "$CALL_ALIAS_LINE" || status=1
prove_mutation "a def restricted by an alias of a union keeps its declaration-pass place" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    @alias_placed_owners.each_with_index { |owner, i| owner.place_again(@alias_placed_names[i]) }' \
  '    nil' -- call_refusal_mutant_at_expected \
  bodies_call_alias_redefine "$CALL_ALIAS_LINE" || status=1
# An abstract Base+'s undefined method names Base's first concrete subtype in hosted subtypes order, which leaves the
# generic class out (types.cr collect_subtypes): OwnerGen is declared first, OwnerA is named.
prove_mutation "an abstract base's undefined method names the port walk's first subtype" "$MAIN_VISITOR" \
  '        if concrete = virtual.hosted_subtypes.find { |t| !t.abstract? }' \
  '        if concrete = virtual.subtypes.first?' -- call_refusal_mutant_at_expected \
  bodies_call_virtual_generic_owner "$CALL_OWNER_LINE" || status=1
prove_mutation "hosted subtypes keep a generic class" "$REPO/src/compiler/types/types.iyi" \
  '    unless type.is_a?(GenericClassType) || type.is_a?(GenericModuleType) || TypeQueries.unbound?(type)' \
  '    unless TypeQueries.unbound?(type)' -- call_refusal_mutant_at_expected \
  bodies_call_virtual_generic_owner "$CALL_OWNER_LINE" || status=1
# The expected type of an alias restriction is named resolved (call_error.cr:967 lookup_type?), not by the alias.
prove_mutation "an alias restriction is named by the alias" "$MAIN_VISITOR" \
  '            e_expected << @program.remove_alias(exp_t)' \
  '            e_expected << exp_t' -- call_refusal_mutant_at_expected \
  bodies_call_alias_expected "$CALL_ALIAS_EXPECTED_LINE" || status=1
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
  'if restricted.nil? && written.is_a?(Generic)
          generic_match' \
  'if false && restricted.nil? && written.is_a?(Generic)
          generic_match' -- array_restriction_matches || status=1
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

# A bare generic written as an ivar's type refuses as hosted's does, in each shape: a field
# declaration, a union member of one, a generic module field, and an `@ivar : T` initialize
# argument (alone, in a union, used, and in a struct). The instantiated spelling builds and
# runs as hosted's does.
bare_ivar_at_expected() {
  local target=() runs=1
  case "$HOST_ID" in
    darwin-arm64) ;;
    linux-x86_64) target=(--target x86_64-unknown-linux-gnu) ;;
    windows-x86_64) target=(--target x86_64-pc-windows-msvc) ;;
    *) runs=0 ;;
  esac
  "$IYI" build -o "$WORK_NATIVE/bare_ivar_compiler$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/bare_ivar_build.log" 2>&1 || { body_build_failed "$WORK/bare_ivar_build.log"; return $?; }
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/bare_ivar_compiler$EXE"; then
    echo "  INVALID MUTANT: compiler signature failed" >&9
    return 2
  fi
  local name message row fixture rc
  for row in \
    "field:can't declare variable of generic non-instantiated type Box(T)" \
    "field_union:can't use Box(T) in unions yet, use a more specific type" \
    "field_module:can't use Greet(T) as the type of an instance variable yet, use a more specific type" \
    "init:can't infer the type of instance variable '@b' of Holder" \
    "init_union:can't use Box(T) in unions yet, use a more specific type" \
    "init_used:can't infer the type of instance variable '@b' of Holder" \
    "nested_if:can't infer the type of instance variable '@b' of Holder" \
    "nested_while:can't infer the type of instance variable '@b' of Holder" \
    "modifier:can't infer the type of instance variable '@b' of Holder" \
    "paren:can't infer the type of instance variable '@b' of Holder" \
    "nested_union:can't use Box(T) in unions yet, use a more specific type" \
    "nested_declared:instance variable '@b' of Holder must be Box(Int32), not Nil" \
    "diff_string:instance variable '@b' of Holder must be String, not Box(Int32)" \
    "diff_string_rev:instance variable '@b' of Holder must be String, not Box(Int32)" \
    "diff_box_string:instance variable '@b' of Holder must be Box(String), not Box(Int32)" \
    "diff_int:instance variable '@b' of Holder must be Int32, not Box(Int32)" \
    "seq_diff:instance variable '@b' of Holder must be Box(String), not Box(Int32)" \
    "diff_case_string:instance variable '@b' of Holder must be String, not Box(Int32)" \
    "case_else_only_declared:instance variable '@b' of Holder must be Box(Int32), not Nil" \
    "case_empty_when_declared:instance variable '@b' of Holder must be Box(Int32), not Nil" \
    "struct_init:can't infer the type of instance variable '@b' of Holder"; do
    name="${row%%:*}"
    message="${row#*:}"
    fixture="$REPO/bench/fixtures/bodies_bare_ivar_$name.iyi"
    if "$IYI" build --no-codegen "$(native_path "$fixture")" > "$WORK/bare_ivar_$name.hosted.err" 2>&1 ||
       ! grep -Fq "Error: $message" "$WORK/bare_ivar_$name.hosted.err"; then
      echo "INVALID PROOF: hosted did not refuse bodies_bare_ivar_$name with \"$message\"" >&9
      cat "$WORK/bare_ivar_$name.hosted.err" >&9
      return 2
    fi
    rc=0
    "$WORK/bare_ivar_compiler$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/bare_ivar_$name.port$EXE" --pipeline typed --prelude > "$WORK/bare_ivar_$name.port.out" 2> "$WORK/bare_ivar_$name.port.err" || rc=$?
    # A bare generic written as a union member is refused where the declarations are made (the written-union check of
    # the lookup, top_level.iyi); every other sentence here comes from the body pass.
    site=src/compiler/semantic/main_visitor.iyi
    case "$name" in *_union) site=src/compiler/semantic/top_level.iyi ;; esac
    if ! expected_refusal "$rc" "$WORK/bare_ivar_$name.port.err" "$site" "^$(printf '%s' "$message" | sed 's/[][\\.*^$()+?{}|]/\\&/g')$"; then
      echo "decisive: the port did not refuse bodies_bare_ivar_$name as hosted does (exit $rc)"
      return 1
    fi
  done
  local ok_name
  for ok_name in ok declared_assign declared_shorthand declared_generic_owner declared_cvar declared_union declared_paren declared_else_both cond_reset cond_reset_while declared_before_conditional declared_after_conditional declared_default_conditional case_all_declared both_branch_bare_concrete both_branch_concrete_bare case_bare_concrete_undeclared seq_concrete; do
    fixture="$REPO/bench/fixtures/bodies_bare_ivar_$ok_name.iyi"
    "$IYI" run "$(native_path "$fixture")" > "$WORK/bare_ivar_$ok_name.hosted.out" 2> "$WORK/bare_ivar_$ok_name.hosted.err" || { echo "INVALID PROOF: hosted did not run bodies_bare_ivar_$ok_name" >&9; cat "$WORK/bare_ivar_$ok_name.hosted.err" >&9; return 2; }
    rc=0
    "$WORK/bare_ivar_compiler$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/bare_ivar_$ok_name.port$EXE" --pipeline typed --prelude ${target[@]+"${target[@]}"} > "$WORK/bare_ivar_$ok_name.port.out" 2> "$WORK/bare_ivar_$ok_name.port.err" || rc=$?
    if [ "$rc" -ne 0 ]; then
      echo "decisive: the port refused bodies_bare_ivar_$ok_name (exit $rc)"
      return 1
    fi
    if [ "$runs" = 1 ]; then
      "$WORK_NATIVE/bare_ivar_$ok_name.port$EXE" > "$WORK/bare_ivar_$ok_name.port.run" 2>&1 || { echo "decisive: the port's bodies_bare_ivar_$ok_name did not run"; return 1; }
      if ! cmp -s "$WORK/bare_ivar_$ok_name.hosted.out" "$WORK/bare_ivar_$ok_name.port.run"; then
        echo "decisive: bodies_bare_ivar_$ok_name prints differently"
        return 1
      fi
    fi
  done
}
# Two rules refuse an instance variable no guess types: the call reads what the `initialize` assigns, and the assignment
# itself asks for the variable. A proof about the first switches the second off.
bare_ivar_from_the_call() {
  mutation_with_line "$MAIN_VISITOR" \
    '          return refuse(node, untyped_variable(node, "instance variable", ivar_node.name, mod_type))' '          nil' \
    bare_ivar_at_expected
}
# An `initialize` that leaves a variable that is not nilable unassigned on some path is refused as hosted refuses it
# (the variable would be Nil there): a read before the assignment, an assignment on some paths only, in a block or a
# proc, after a call that read it or after `self` went out, a `return` before it is set. Every path that assigns it
# builds and runs as hosted's does.
# Two rules refuse an instance variable the flow of an initialize leaves without a value on some path: the flow rule
# (check_initialize_assign / check_initialize_end, hosted's bind_initialize_instance_vars) and the first-assignment rule
# (block_first_ivar_assign?, which reads a block's first write and the paths of the body). They refuse the same
# fixtures, so a mutant of the flow rule alone changes no verdict: this check switches the first-assignment rule off in the
# mutated copy first (prove_mutation restores the proof's own copy of the file), which leaves the flow rule alone.
ivarinit_at_expected() {
  local rule='    return nil if d.nil? || d.name != "initialize" || !d.receiver.nil?' off='    return nil'
  grep -qF -- "$rule" "$MAIN_VISITOR" || { echo "  INVALID MUTANT: the first-assignment rule is not where the check switches it off" >&9; return 2; }
  # The clean baseline calls this too: the file is put back as it was found, whoever mutated it.
  mutation_with_line "$MAIN_VISITOR" "$rule" "$off" ivarinit_flow_at_expected "$@"
}
ivarinit_flow_at_expected() {
  local target=() runs=1
  case "$HOST_ID" in
    darwin-arm64) ;;
    linux-x86_64) target=(--target x86_64-unknown-linux-gnu) ;;
    windows-x86_64) target=(--target x86_64-pc-windows-msvc) ;;
    *) runs=0 ;;
  esac
  "$IYI" build -o "$WORK_NATIVE/ivarinit_compiler$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/ivarinit_build.log" 2>&1 || { body_build_failed "$WORK/ivarinit_build.log"; return $?; }
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/ivarinit_compiler$EXE"; then
    echo "  INVALID MUTANT: compiler signature failed" >&9
    return 2
  fi
  local name message row fixture rc
  for row in \
    "read_before:instance variable '@count' of Counter must be Int32, not Nil" \
    "conditional:instance variable '@count' of Counter must be Int32, not Nil" \
    "branch_only:instance variable '@count' of Counter must be Int32, not Nil" \
    "loop_only:instance variable '@count' of Counter must be Int32, not Nil" \
    "in_block:instance variable '@count' of Counter must be Int32, not Nil" \
    "in_proc:instance variable '@count' of Counter must be Int32, not Nil" \
    "after_call:instance variable '@count' of Counter must be Int32, not Nil" \
    "after_self:instance variable '@count' of Counter must be Int32, not Nil" \
    "super_read:instance variable '@id' of Base must be Int32, not Nil" \
    "super_call_read:instance variable '@id' of Base must be Int32, not Nil" \
    "while_true_break:instance variable '@a' of W must be Int32, not Nil" \
    "return_order:\`return\` can't leave \`initialize\` before @a, @b are assigned" \
    "struct_conditional:instance variable '@left' of Pair must be Int32, not Nil" \
    "generic_conditional:instance variable '@value' of Box(Int32) must be Int32, not Nil" \
    "return_early:\`return\` can't leave \`initialize\` before @count is assigned"; do
    name="${row%%:*}"
    message="${row#*:}"
    fixture="$REPO/bench/fixtures/bodies_ivarinit_$name.iyi"
    if "$IYI" build --no-codegen "$(native_path "$fixture")" > "$WORK/ivarinit_$name.hosted.err" 2>&1 ||
       ! grep -Fq "Error: $message" "$WORK/ivarinit_$name.hosted.err"; then
      echo "INVALID PROOF: hosted did not refuse bodies_ivarinit_$name with \"$message\"" >&9
      cat "$WORK/ivarinit_$name.hosted.err" >&9
      return 2
    fi
    rc=0
    "$WORK/ivarinit_compiler$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/ivarinit_$name.port$EXE" --pipeline typed --prelude > "$WORK/ivarinit_$name.port.out" 2> "$WORK/ivarinit_$name.port.err" || rc=$?
    if ! expected_refusal "$rc" "$WORK/ivarinit_$name.port.err" src/compiler/semantic/main_visitor.iyi "^$(printf '%s' "$message" | sed 's/[][\\.*^$()+?{}|]/\\&/g')$"; then
      echo "decisive: the port did not refuse bodies_ivarinit_$name as hosted does (exit $rc)"
      return 1
    fi
  done
  local ok_name
  for ok_name in ok_both_branches ok_flow ok_super ok_nilable ok_return_after ok_self_after ok_dead_branch ok_self_then_param; do
    fixture="$REPO/bench/fixtures/bodies_ivarinit_$ok_name.iyi"
    "$IYI" run "$(native_path "$fixture")" > "$WORK/ivarinit_$ok_name.hosted.out" 2> "$WORK/ivarinit_$ok_name.hosted.err" || { echo "INVALID PROOF: hosted did not run bodies_ivarinit_$ok_name" >&9; cat "$WORK/ivarinit_$ok_name.hosted.err" >&9; return 2; }
    rc=0
    "$WORK/ivarinit_compiler$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/ivarinit_$ok_name.port$EXE" --pipeline typed --prelude ${target[@]+"${target[@]}"} > "$WORK/ivarinit_$ok_name.port.out" 2> "$WORK/ivarinit_$ok_name.port.err" || rc=$?
    if [ "$rc" -ne 0 ]; then
      echo "decisive: the port refused bodies_ivarinit_$ok_name (exit $rc)"
      return 1
    fi
    if [ "$runs" = 1 ]; then
      "$WORK_NATIVE/ivarinit_$ok_name.port$EXE" > "$WORK/ivarinit_$ok_name.port.run" 2>&1 || { echo "decisive: the port's bodies_ivarinit_$ok_name did not run"; return 1; }
      if ! cmp -s "$WORK/ivarinit_$ok_name.hosted.out" "$WORK/ivarinit_$ok_name.port.run"; then
        echo "decisive: bodies_ivarinit_$ok_name prints differently"
        return 1
      fi
    fi
  done
}
body_prove prove_mutation "a variable read before the initialize assigns it is not refused" "$MAIN_VISITOR" \
  "    return nil if @typeof_nest > 0
    return nil if @vars.has_key?(node.name)" \
  "    return nil" -- ivarinit_at_expected || status=1
body_prove prove_mutation "a variable assigned on some paths only is not refused at the end of the initialize" "$MAIN_VISITOR" \
  "      next unless flow.nilable?
      ivar = scope_type.lookup_instance_var?(name)" \
  "      next
      ivar = scope_type.lookup_instance_var?(name)" -- ivarinit_at_expected || status=1
body_prove prove_mutation "a variable assigned in a block is not refused" "$MAIN_VISITOR" \
  "elsif @init_block_depth > 0" \
  "elsif false" -- ivarinit_at_expected || status=1
body_prove prove_mutation "a variable read by a self call before it is assigned is not refused" "$MAIN_VISITOR" \
  "      elsif !collector.ivars.empty?" \
  "      elsif false" -- ivarinit_at_expected || status=1
body_prove prove_mutation "a variable assigned after self was stored is not refused" "$MAIN_VISITOR" \
  "      if value.is_a?(Var) && value.as(Var).name == \"self\" && initialize_scope?" \
  "      if false" -- ivarinit_at_expected || status=1
body_prove prove_mutation "a call on an ancestor's def is walked for the variables it reads" "$MAIN_VISITOR" \
  "      next if obj.nil? && node.name == \"super\"" \
  "      next if true" -- ivarinit_at_expected || status=1
body_prove prove_mutation "super does not set the variables of the ancestors" "$MAIN_VISITOR" \
  "      else
        @vars[name] = ivar.type
      end
    end
    nil
  end" \
  "      end
    end
    nil
  end" -- ivarinit_at_expected || status=1
body_prove prove_mutation "a variable read before super assigns it is not refused" "$MAIN_VISITOR" \
  "      if used && used.has_key?(name)
        refuse_ivar_nil(node, name, ivar, scope_type, used_before_initialized(name), [node] of ASTNode)" \
  "      if false
        refuse_ivar_nil(node, name, ivar, scope_type, used_before_initialized(name), [node] of ASTNode)" -- ivarinit_at_expected || status=1
body_prove prove_mutation "a return before the variables are assigned is not refused" "$MAIN_VISITOR" \
  "    check_initialize_return(node) if initialize_scope?" \
  "    nil" -- ivarinit_at_expected || status=1
body_prove prove_mutation "a refusal names the type that declares the variable" "$MAIN_VISITOR" \
  "        return holder.object_id == scope_type.object_id ? holder.full_name : holder_label(scope_type.as(ModuleType), holder)" \
  "        return scope_type.full_name" -- ivarinit_at_expected || status=1
body_prove prove_mutation "a variable assigned in a proc literal is not refused" "$MAIN_VISITOR" \
  "    inner.init_block_depth = @init_block_depth + 1" \
  "    inner.init_block_depth = @init_block_depth" -- ivarinit_at_expected || status=1
body_prove prove_mutation "an assignment on a branch the argument types leave dead is not recorded" "$MAIN_VISITOR" \
  "      elsif node.target.is_a?(InstanceVar) && initialize_scope?" \
  "      elsif false && node.target.is_a?(InstanceVar) && initialize_scope?" -- ivarinit_at_expected || status=1
body_prove prove_mutation "a variable the flow lost past a loop that only a break leaves is not refused" "$MAIN_VISITOR" \
  "    unless @unreachable
      @init_assigned_any.each do |name|" \
  "    if false
      @init_assigned_any.each do |name|" -- ivarinit_at_expected || status=1
body_prove prove_mutation "the variables a return leaves unset are listed in the order of the flow" "$MAIN_VISITOR" \
  "    ordered_ivars(scope_type, all).each do |name|
      ivar = all[name]" \
  "    all.each_key do |name|
      ivar = all[name]" -- ivarinit_at_expected || status=1
body_prove prove_mutation "a variable assigned on every path is refused" "$MAIN_VISITOR" \
  "    @vars[name] = ivar.type
    note_rebind(name)
    handler_assign(name, ivar.type)" \
  "    note_rebind(name)
    handler_assign(name, ivar.type)" -- ivarinit_at_expected || status=1
body_prove prove_mutation "a bare generic field type is not refused" "$MAIN_VISITOR" \
  " || node.var.is_a?(InstanceVar) || node.var.is_a?(Path))" \
  " || node.var.is_a?(Path))" -- bare_ivar_at_expected || status=1
body_prove prove_mutation "a bare generic initialize argument is not refused" "$MAIN_VISITOR" \
  "      if restriction_node = param.restriction" \
  "      if false && (restriction_node = param.restriction)" -- bare_ivar_at_expected || status=1
body_prove prove_mutation "a bare generic assigned to an already declared ivar is refused" "$MAIN_VISITOR" \
  "owner_type.lookup_instance_var?(assigned_name)" \
  "nil" -- bare_ivar_at_expected || status=1
body_prove prove_mutation "a bare generic assigned only inside a conditional is not refused" "$MAIN_VISITOR" \
  "      then_found = param_ivar_assign_scan?(node.then, name)" \
  "      then_found = [] of String" -- bare_ivar_from_the_call || status=1
body_prove prove_mutation "a guessed bare ivar entry counts as a declaration" "$MAIN_VISITOR" \
  "    return true if type.is_a?(GenericClassType) || type.is_a?(GenericModuleType)" \
  "    return false if type.is_a?(GenericClassType) || type.is_a?(GenericModuleType)" -- bare_ivar_at_expected || status=1
body_prove prove_mutation "an undeclared ivar assigned bare beside a compatible concrete branch is not inferred" "$MAIN_VISITOR" \
  "if bare_t.subtype_of?(merged_concrete)" \
  "if false" -- bare_ivar_at_expected || status=1
body_prove prove_mutation "an undeclared ivar assigned bare beside an incompatible concrete branch is not refused must-be" "$MAIN_VISITOR" \
  "if bare_t.subtype_of?(merged_concrete)" \
  "if true" -- bare_ivar_at_expected || status=1
bodies_verdict
