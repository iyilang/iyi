#!/usr/bin/env bash
# Body typing, S1d, the third part of the gate: the checks and mutation proofs
# from the total-mode body-table probe onward. This part reads the floors and
# never writes them. The shared setup builds its own oracle and typed dump.
#
# CI runs this part as two gates, bench/selfhost_bodies_3a_exercise.sh and bench/selfhost_bodies_3b_exercise.sh, with
# MUTATION_PART=1/2 and 2/2 (bench/lib/mutation.sh): each makes every check and half of the proofs. Alone it makes
# every proof. It took 8,000 s on a slow Windows runner (run 50210606115: Windows shard 3 was cancelled at its 150
# minutes) and 5,649 s on Linux (run 50036820528), against the 9,000 and 10,800 s of those jobs.
#
#   bash bench/lib/selfhost_bodies_3.sh
#
# Exit status 0 when every check and proof holds, 1 otherwise.
set -u
set -o pipefail

REPO="$(cd "$(dirname "$0")/../.." && pwd)"
. "$REPO/bench/lib/selfhost_bodies.sh" || exit 1

# A total-mode probe with refused bodies must write its table and exit 1,
# rather than reaching whole-program lowering with incomplete types.
body_table_probe() {
  local tool="$1" input="$2" stem="$3" rc=0
  rm -f "$WORK/$stem" "$WORK/$stem.refusals" "$WORK/$stem.names"
  "$tool" "$input" -o "$WORK_NATIVE/$stem" --pipeline typed --prelude --probe-phase --keep-going >"$WORK/$stem.log" 2>"$WORK/$stem.err" || rc=$?
  if grep -q 'BUG:' "$WORK/$stem.log" "$WORK/$stem.err" ||
     { grep '^iyi: panic:' "$WORK/$stem.err" | grep -Ev '^iyi: panic: body typing refused call [^ ]+ at .+: .+' >/dev/null; }; then
    echo "INVALID PROOF: $stem panicked" >&9
    cat "$WORK/$stem.log" "$WORK/$stem.err" >&9
    return 2
  fi
  if [ "$rc" -eq 1 ] && [ ! -e "$WORK/$stem" ] &&
     grep -Eq '^iyi-compile-native: lower: body typing recorded [1-9][0-9]* refusal\(s\); whole-program lowering is unavailable$' "$WORK/$stem.err"; then
    return 0
  fi
  if [ "$rc" -eq 0 ] && [ -f "$WORK/$stem" ]; then return 0; fi
  echo "INVALID PROOF: $stem did not produce a valid output or the expected body refusal (exit $rc)" >&9
  cat "$WORK/$stem.log" "$WORK/$stem.err" >&9
  return 2
}

atomic_free_at_floor() {
  "$IYI" build -o "$WORK_NATIVE/atomic_body_probe$EXE" "$REPO_NATIVE/bench/selfhost_bodies_atomic_probe.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return $?; }
  if ! "$WORK/atomic_body_probe$EXE" "$REPO_NATIVE/bench/fixtures/sem_bodies_match_atomics.iyi" > "$WORK/atomic.body" 2>"$WORK/atomic.err"; then
    echo "INVALID PROOF: atomic body analysis did not finish" >&9
    cat "$WORK/atomic.body" "$WORK/atomic.err" >&9
    return 2
  fi
  if ! grep -Fxq 'bodies: pass' "$WORK/atomic.body" || [ -s "$WORK/atomic.err" ]; then
    echo "INVALID PROOF: atomic body analysis did not complete cleanly" >&9
    cat "$WORK/atomic.body" "$WORK/atomic.err" >&9
    return 2
  fi
  awk -F '\t' '
    $1 == "body" && $2 ~ /^MatchAtomic\((UInt64|Int64)\)#(get|set|add|compare_and_set)$/ {
      bad = 1
      if ($3 ~ /(undefined constant T|<unresolved T>)/ && !evidence) evidence = $2 ": " $3
    }
    $1 == "reached" && $2 ~ /^MatchAtomic\((UInt64|Int64)\)#(get|set|add|compare_and_set)$/ { seen[$2] = 1 }
    END {
      for (name in seen) count++
      if (evidence) {
        print "decisive: pointer restriction failed to bind T in " evidence
        exit 1
      }
      if (bad || count != 8) {
        print "INVALID PROOF: unexpected atomic refusal or reach count " count > "/dev/stderr"
        exit 2
      }
    }
  ' "$WORK/atomic.body"
}
 # A block call must not match the generated initialize new. Returns non-zero
 # when that filter is gone and the fixture no longer matches the hosted dump.
 array_new_yields() {
   if ! "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/array_mut_build.log" 2>&1; then
     body_build_failed "$WORK/array_mut_build.log"
     return $?
   fi
   fx="$REPO/bench/fixtures/sem_bodies_array_new.iyi"
   "$ORACLE" "$(native_path "$fx")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/array_mut.hosted" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
   "$MUT_TD" "$(native_path "$fx")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/array_mut.port" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
   if diff -q "$WORK/array_mut.hosted" "$WORK/array_mut.port" >/dev/null; then
     return 0
   fi
   return 1
 }
body_prove prove_mutation "a block call matches only a yielding new" "$MAIN_VISITOR" \
  "        next unless CallMatch.yields?(definition) == !call_node.block.nil?" \
  "        next if CallMatch.yields?(definition) == !call_node.block.nil?" -- array_new_yields || status=1
if ! atomic_free_at_floor; then
  echo "  ATOMIC: one of the instantiated atomic bodies was refused or not reached"
  status=1
fi
# A local assigned only in a branch the narrowing empties (`unless node.is_a?(Leaf)` on a `Leaf`) is declared and read as Nil
# after the `if`, as hosted types it (merge_if_var), so a call that takes it positionally or by name is typed: the fixture builds,
# and runs as hosted's.
untyped_call_arguments_safe() {
  if ! "$IYI" build -o "$WORK_NATIVE/untyped_call_tool$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/untyped_call_build.log" 2>&1; then
    body_build_failed "$WORK/untyped_call_build.log"
    return $?
  fi
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/untyped_call_tool$EXE"; then return 2; fi
  local rc=0 fixture="$REPO_NATIVE/bench/fixtures/sem_bodies_untyped_call_argument.iyi" target=() runs=1
  case "$HOST_ID" in
    linux-x86_64) target=(--target x86_64-unknown-linux-gnu) ;;
    windows-x86_64) target=(--target x86_64-pc-windows-msvc) ;;
    darwin-arm64) ;;
    *) runs=0 ;;
  esac
  rm -f "$WORK/untyped_call_port$EXE"
  "$WORK/untyped_call_tool$EXE" "$fixture" -o "$WORK_NATIVE/untyped_call_port$EXE" --pipeline typed --prelude --probe-phase ${target[@]+"${target[@]}"} > "$WORK/untyped_call.log" 2> "$WORK/untyped_call.err" || rc=$?
  if grep -q 'BUG:' "$WORK/untyped_call.log" "$WORK/untyped_call.err"; then
    echo "INVALID PROOF: untyped-call probe reported a compiler BUG" >&9
    return 2
  fi
  if [ "$rc" -ne 0 ] || [ ! -f "$WORK/untyped_call_port$EXE" ] || ! grep -Fq '[phase] bodies: pass' "$WORK/untyped_call.log"; then
    echo "decisive: the port refused the fixture hosted types: $(grep -m1 '^iyi-compile-native' "$WORK/untyped_call.err")"
    return 1
  fi
  if [ "$runs" = 1 ]; then
    "$WORK/untyped_call_port$EXE" > "$WORK/untyped_call.port.out" 2>&1 || { echo "decisive: the port's build of the fixture failed to run"; return 1; }
    [ ! -s "$WORK/untyped_call.port.out" ] || { echo "decisive: the port's build prints $(head -c 100 "$WORK/untyped_call.port.out"), hosted's prints nothing"; return 1; }
  fi
  return 0
}
if ! untyped_call_arguments_safe; then
  echo "  UNTYPED CALL: a local assigned only in an emptied branch must be Nil after it, as hosted types it"
  status=1
fi
body_prove prove_mutation "a local assigned an untyped value in one branch only is Nil after the if" "$MAIN_VISITOR" \
  '      if !then_unreachable && !else_unreachable && !else_untyped.has_key?(name)' \
  '      if false && !then_unreachable && !else_unreachable && !else_untyped.has_key?(name)' -- untyped_call_arguments_safe || status=1
body_prove prove_mutation "a local assigned an untyped value in the else branch only is Nil after the if" "$MAIN_VISITOR" \
  '    elsif !then_unreachable && !else_unreachable
      else_untyped.each do |name, reason|' \
  '    elsif false && !then_unreachable && !else_unreachable
      else_untyped.each do |name, reason|' -- untyped_call_arguments_safe || status=1
generic_alias_restriction_safe() {
  if ! "$IYI" build -o "$WORK_NATIVE/alias_tool$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/alias_build.log" 2>&1; then
    body_build_failed "$WORK/alias_build.log"
    return $?
  fi
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/alias_tool$EXE"; then return 2; fi
  if ! "$WORK/alias_tool$EXE" "$REPO_NATIVE/bench/fixtures/sem_bodies_generic_alias_restriction.iyi" \
    -o "$WORK_NATIVE/alias_probe.ll" --pipeline typed --prelude --probe-phase --emit ir > "$WORK/alias_probe.log" 2>&1; then
    cat "$WORK/alias_probe.log" >&9
    return 2
  fi
  [ -s "$WORK/alias_probe.ll" ] && grep -Fq '[phase] verify: pass' "$WORK/alias_probe.log"
}
generic_alias_restriction_safe || status=1
CRYSTAL_PATH="$REPO_NATIVE/src" "$CRYSTAL" build -Di_know_what_im_doing -o "$WORK_NATIVE/alias_types_oracle$EXE" "$REPO_NATIVE/bench/selfhost_semantic_types_oracle.cr" > "$WORK/alias_types_oracle_build.log" 2>&1 || { cat "$WORK/alias_types_oracle_build.log"; exit 1; }
"$WORK/alias_types_oracle$EXE" "$REPO_NATIVE/bench/fixtures/semty_nested_alias_lookup.iyi" > "$WORK/alias_types.hosted" || exit 1
generic_alias_lookup_matches() {
  if ! "$IYI" build -o "$WORK_NATIVE/alias_types$EXE" "$REPO_NATIVE/bench/selfhost_semantic_types_exercise.iyi" > "$WORK/alias_types_build.log" 2>&1; then
    body_build_failed "$WORK/alias_types_build.log"
    return $?
  fi
  "$WORK/alias_types$EXE" "$REPO_NATIVE/bench/fixtures/semty_nested_alias_lookup.iyi" > "$WORK/alias_types.port" 2>"$WORK/alias_types.err" || { cat "$WORK/alias_types.err" >&9; return 2; }
  diff -q "$WORK/alias_types.hosted" "$WORK/alias_types.port" >/dev/null
}
generic_alias_lookup_matches || status=1
body_prove prove_mutation "generic arguments resolve their aliases before instantiation" "$REPO/src/compiler/types/lookup.iyi" \
  "      return expand(target.as(Type))" \
  "      return type" -- generic_alias_lookup_matches || status=1
body_prove prove_mutation "a resolved pointer restriction binds its free variable" "$MAIN_VISITOR" \
  "      if free_types = (kept || FreeBindings.of_def(target_def, call_arg_types, type_node_system(@program)))
        @def_free_types[target_def] = free_types unless free_types.empty?" \
  "      if free_types = (kept || FreeBindings.of_def(target_def, call_arg_types, type_node_system(@program)))
        nil" -- atomic_free_at_floor || status=1
# Concrete static array annotations retain their element type and size.
static_array_return_at_floor() {
  if ! "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/static_array_mut_build.log" 2>&1; then
    body_build_failed "$WORK/static_array_mut_build.log"
    return $?
  fi
  fx="$REPO/bench/fixtures/sem_bodies_static_array_return.iyi"
  rel="bench/fixtures/sem_bodies_static_array_return.iyi"
  "$ORACLE" "$(native_path "$fx")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/static_array_mut.hosted" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fx")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/static_array_mut.port" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  matched=$(comm -12 "$WORK/static_array_mut.hosted" "$WORK/static_array_mut.port" | wc -l | tr -d ' ')
  floor=$(awk -v r="$rel" '$1 == r { print $2 }' "$FLOOR_FILE" 2>/dev/null)
  # Without a floor the mutation must not be credited as caught.
  [ "$matched" -ge "${floor:-0}" ]
}
body_prove prove_mutation "a static array return annotation is typed as the bare StaticArray(T, N)" "$REPO/src/compiler/semantic/top_level.iyi" \
  "hook.resolve_node?(node, current_type)" \
  "hook.resolve_node?(g.name, current_type)" -- type_lookup_at_expected || status=1
body_prove prove_mutation "a static array prints its element's virtual type" "$REPO/src/compiler/types/types.iyi" \
  '"StaticArray(#{@element_type.devirtualize.arg_full_name}, #{@size_literal.to_s})"' \
  '"StaticArray(#{@element_type.full_name}, #{@size_literal.to_s})"' -- static_array_return_at_floor || status=1
bare_splat_bounds() {
  if ! "$IYI" build -o "$WORK_NATIVE/bare_splat_bounds$EXE" "$REPO_NATIVE/bench/selfhost_bare_splat_arity_probe.iyi" > "$WORK/bare_splat_build.log" 2>&1; then
    body_build_failed "$WORK/bare_splat_build.log"
    return $?
  fi
  body_assertion_probe 'selfhost_bare_splat_arity_probe\.iyi:(12|13|34|35|38|39|40|41|42|43|44|45|46|54|58)' \
    'wrong argument bounds|wrong minimum|omitted expansion failed|omitted expansion arity|named expansion failed|named expansion arity|named expansion label|named argument overwritten by default|missing default assignment|extra positional accepted|unknown named argument accepted|duplicate named argument accepted|duplicate positional argument accepted|splat named restriction lost|wrapper named restriction lost' \
    "$WORK/bare_splat_bounds$EXE"
}
bare_splat_bounds || status=1
body_prove prove_mutation "the first default sets the minimum" "$MAIN_VISITOR" \
  "        default_index = i" "        default_index = -1" -- bare_splat_bounds || status=1
body_prove prove_mutation "a bare splat limits positional arguments" "$MAIN_VISITOR" \
  "        max_size = splat_index" "        max_size = d.args.size" -- bare_splat_bounds || status=1
body_prove prove_mutation "a default before a splat lowers the minimum" "$MAIN_VISITOR" \
  "        min_size = default_index" "        min_size = splat_index" -- bare_splat_bounds || status=1
body_prove prove_mutation "a restricted named splat needs an argument" "$MAIN_VISITOR" \
  "            min_size = min_size + 1" "            min_size = splat_index" -- bare_splat_bounds || status=1
body_prove prove_mutation "a named splat has an unbounded maximum" "$MAIN_VISITOR" \
  "        max_size = 2147483647" "        max_size = d.args.size" -- bare_splat_bounds || status=1
body_prove prove_mutation "a tuple restriction permits an empty splat" "$MAIN_VISITOR" \
  "if !restriction.is_a?(Splat) && !(default_index >= 0 && default_index < splat_index)" \
  "if !(default_index >= 0 && default_index < splat_index)" -- bare_splat_bounds || status=1
body_prove prove_mutation "a named argument survives splat expansion" "$REPO/src/compiler/semantic/default_arguments.iyi" \
  "          new_args << Arg.new(matching.name, nil, copy_node(matching.restriction), named.name)" \
  "          nil" -- bare_splat_bounds || status=1
body_prove prove_mutation "a splat expansion retains its call-site name" "$REPO/src/compiler/semantic/default_arguments.iyi" \
  '        new_name = "#{new_name}:#{named.name}"' \
  '        new_name = rec_def.name' -- bare_splat_bounds || status=1
body_prove prove_mutation "a bare splat rejects excess positionals" "$REPO/src/compiler/semantic/default_arguments.iyi" \
  "    if index && rec_def.args[index.as(Int32)].name.empty? && given > splat_at" \
  "    if false" -- bare_splat_bounds || status=1
body_prove prove_mutation "invalid or duplicate names are rejected" "$REPO/src/compiler/semantic/default_arguments.iyi" \
  "        if named_index < before || named_index == splat_at || seen.includes?(named.name)" \
  "        if false" -- bare_splat_bounds || status=1
body_prove prove_mutation "a supplied named parameter is not defaulted" "$REPO/src/compiler/semantic/default_arguments.iyi" \
  "      if k != splat_at && !named_given?(named_args, rec_def.args[k].external_name)" \
  "      if k != splat_at" -- bare_splat_bounds || status=1
restriction_scope_at_floor() {
  if ! "$IYI" build -o "$WORK_NATIVE/scope_tool$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/scope_tool_build.log" 2>&1; then
    body_build_failed "$WORK/scope_tool_build.log"
    return $?
  fi
  local rc=0
  if [ "$HOST_ID" = darwin-arm64 ]; then
    "$WORK/scope_tool$EXE" "$REPO_NATIVE/bench/fixtures/sem_bodies_restriction_scope.iyi" \
      -o "$WORK_NATIVE/scope_native$EXE" --pipeline typed --prelude --probe-phase > "$WORK/scope_phase.log" 2> "$WORK/scope_build.log" || rc=$?
  else
    host_limited "restriction-scope Mach-O execution requires the Darwin arm64 kernel; inspecting its IR instead"
    "$WORK/scope_tool$EXE" "$REPO_NATIVE/bench/fixtures/sem_bodies_restriction_scope.iyi" \
      -o "$WORK_NATIVE/scope_native.ll" --pipeline typed --prelude --probe-phase --emit ir > "$WORK/scope_phase.log" 2> "$WORK/scope_build.log" || rc=$?
  fi
  if [ "$rc" -ne 0 ]; then
    if [ "${_PM_ARMED:-0}" = 1 ] &&
       grep -Eq 'bodies: refused at .*t6_scope[/\\]call\.iyi:7:' "$WORK/scope_phase.log" &&
       expected_refusal "$rc" "$WORK/scope_build.log" src/compiler/semantic/main_visitor.iyi "^no overload matches 'T6Scope::Visitor::Visitor#check' with type T6Scope::Types::Call$"; then
      return 1
    fi
    echo "INVALID MUTANT: scope fixture failed for an unexpected reason" >&9
    cat "$WORK/scope_phase.log" "$WORK/scope_build.log" >&9
    return 2
  fi
  if [ "$HOST_ID" != darwin-arm64 ]; then
    [ -s "$WORK/scope_native.ll" ] && grep -Fq '[phase] verify: pass' "$WORK/scope_phase.log"
    return $?
  fi
  if ! codesign -v --strict "$WORK/scope_native$EXE" > "$WORK/scope_sign.log" 2>&1; then
    echo "INVALID PROOF: scope fixture did not pass strict codesign" >&9
    cat "$WORK/scope_sign.log" >&9
    return 2
  fi
  local output
  output="$("$WORK/scope_native$EXE" 2>"$WORK/scope_run.err")" || { cat "$WORK/scope_run.err" >&9; return 2; }
  [ "$output" = 42 ]
}
restriction_scope_at_floor || status=1
body_prove prove_mutation "a restriction resolves in its definition owner scope" "$MAIN_VISITOR" \
  "        enter_file_scope(definition)" \
  "        nil" -- restriction_scope_at_floor || status=1
# Visibility, as hosted Call#check_visibility (call_error.cr:2050-2089): each refusal fixture is
# refused by hosted and by the port with hosted's message, and the allowed fixture builds with
# both and the port's program prints what hosted's prints. The port's compiler is built once
# per text of src/compiler, so a proof's clean run reuses the clean build.
VISIBILITY_FIXTURES="$REPO/bench/fixtures"
VISIBILITY_ROWS="$WORK/visibility_rows.tsv"
cat > "$VISIBILITY_ROWS" <<'ROWS'
bodies_visibility_private_new.iyi	private method 'new' called for VisHidden.class
bodies_visibility_private_class_method.iyi	private method 'sec' called for VisClassSecret.class
bodies_visibility_private_inherited.iyi	private method 'sec' called for VisPrivateBase
bodies_visibility_private_dispatch.iyi	private method 'foo' called for VisArmChild
bodies_visibility_late_protected_broken.iyi	protected method 'shown' called for VisLateSpace::GenLateImpl(T)
bodies_visibility_initialize_outside_new.iyi	private method 'initialize' called for VisSelfMade
bodies_visibility_protected_unrelated.iyi	protected method 'prot' called for VisGuarded
bodies_visibility_protected_top_level.iyi	protected method 'prot' called for VisGuardedTop
bodies_visibility_unit/outside.iyi	App::Dep does not export 'helper'. Only what a module marks `pub` is reachable from outside it — see SPEC.md R-2
bodies_visibility_unit/inside.iyi	App::Selfref does not export 'helper', and a qualified name reaches only what a module exports, from inside it too: write `helper` here, or mark it `pub` — see SPEC.md R-2
bodies_visibility_unit/top_block.iyi	App::Blockref does not export 'helper', and a qualified name reaches only what a module exports, from inside it too: write `helper` here, or mark it `pub` — see SPEC.md R-2
bodies_visibility_protected_block_top_level.iyi	protected method 'p' called for VisBlockHeld
bodies_visibility_private_module_method.iyi	private method 'sec' called for VisModSecret:Module
bodies_visibility_protected_program.iyi	protected method 'vis_top_prot' called for <Program>
bodies_visibility_initialize_from_super.iyi	private method 'initialize' called for VisSuperNew
bodies_visibility_private_getter.iyi	private method 'y' called for VisPrivGetter
bodies_visibility_protected_getter.iyi	protected method 'z' called for VisProtGetter
bodies_visibility_private_macro.iyi	private method 'hid' called for VisMacroHidden
bodies_visibility_private_property.iyi	private method 'w' called for VisPropHidden
bodies_visibility_private_setter.iyi	private method 'z=' called for VisSetterHidden
ROWS
VISIBILITY_ALLOWED=bodies_visibility_allowed.iyi
VISIBILITY_ALLOWED_OUTPUT="$(printf '%s\n' 18 4 6 7 8 7 7 9 10 11)"
VISIBILITY_LATE_SUBCLASS=bodies_visibility_late_subclass.iyi
VISIBILITY_LATE_SUBCLASS_OUTPUT="$(printf '%s\n' 2 1)"
VISIBILITY_TOOL="$WORK/visibility_tool$EXE"
# The host's own target, whose program this host runs; none where the port has no target the
# host can run, which then checks the allowed fixture's IR instead.
VISIBILITY_TARGET=()
VISIBILITY_RUNS=1
case "$HOST_ID" in
  darwin-arm64) ;;
  linux-x86_64) VISIBILITY_TARGET=(--target x86_64-unknown-linux-gnu) ;;
  windows-x86_64) VISIBILITY_TARGET=(--target x86_64-pc-windows-msvc) ;;
  *) VISIBILITY_RUNS=0 ;;
esac

echo
echo "== Visibility: hosted's refusals and acceptances"
while IFS=$'\t' read -r rel message; do
  if "$IYI" build --no-codegen "$(native_path "$VISIBILITY_FIXTURES/$rel")" > "$WORK/visibility.hosted.log" 2>&1 ||
     ! grep -Fxq "Error: $message" "$WORK/visibility.hosted.log"; then
    echo "  FAIL: hosted did not refuse $rel with: $message"
    cat "$WORK/visibility.hosted.log"
    status=1
  fi
done < "$VISIBILITY_ROWS"
if ! hosted_output="$("$IYI" run "$(native_path "$VISIBILITY_FIXTURES/$VISIBILITY_ALLOWED")" 2> "$WORK/visibility.hosted.err")" ||
   [ "$hosted_output" != "$VISIBILITY_ALLOWED_OUTPUT" ]; then
  echo "  FAIL: hosted did not run $VISIBILITY_ALLOWED to its output"
  cat "$WORK/visibility.hosted.err"
  status=1
fi

# Builds the port's compiler unless the current src/compiler is the text it was built from.
visibility_tool() {
  local key
  key="$(find "$REPO/src/compiler" -type f -name '*.iyi' | LC_ALL=C sort | xargs cat | cksum)"
  if [ ! -f "$WORK/visibility_tool.key" ] || [ "$(cat "$WORK/visibility_tool.key")" != "$key" ]; then
    rm -f "$WORK/visibility_tool.key"
    "$IYI" build -o "$(native_path "$VISIBILITY_TOOL")" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/visibility_build.log" 2>&1 ||
      { body_build_failed "$WORK/visibility_build.log"; return $?; }
    printf '%s\n' "$key" > "$WORK/visibility_tool.key"
  fi
}

# visibility_refused <fixture> <message>: the port refuses the fixture with hosted's message.
visibility_refused() {
  local rc=0 first
  "$VISIBILITY_TOOL" "$(native_path "$VISIBILITY_FIXTURES/$1")" -o "$WORK_NATIVE/visibility_refused$EXE" \
    --pipeline typed --prelude --probe-phase > "$WORK/visibility.port.log" 2>&1 || rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "decisive: the port builds $1, which hosted refuses: $2"
    return 1
  fi
  first="$(grep -m 1 '^iyi: panic: ' "$WORK/visibility.port.log")"
  # A refusal deferred for a late-instance retry never raises, so no panic line is printed; the
  # tool prints it as `bodies: <message>` (the form bodies_1's call_refusal_at_expected accepts).
  deferred="$(grep -m 1 '^iyi-compile-native: bodies: ' "$WORK/visibility.port.log")"
  deferred="${deferred#iyi-compile-native: bodies: }"
  message="${first#iyi: panic: }"
  [ -n "$first" ] || message="$deferred"
  if [ -z "$message" ]; then
    echo "INVALID PROOF: $1 failed without a refusal" >&9
    cat "$WORK/visibility.port.log" >&9
    return 2
  fi
  if [ "$message" != "$2" ]; then
    echo "decisive: the port refuses $1 with: $message"
    return 1
  fi
}

# visibility_build <fixture> <out>: the port builds a fixture hosted builds, to <out> (its IR where the port has no
# target this host runs). Returns 1 with the decisive line when the port refuses it, 2 when it failed without a
# refusal.
visibility_build() {
  local fixture="$1" out="$2" rc=0 first
  if [ "$VISIBILITY_RUNS" = 0 ]; then
    host_limited "the port has no target $HOST_ID runs; inspecting the fixture's IR instead"
    "$VISIBILITY_TOOL" "$(native_path "$VISIBILITY_FIXTURES/$fixture")" -o "$(native_path "$out")" \
      --pipeline typed --prelude --probe-phase --emit ir > "$WORK/visibility.allowed.log" 2>&1 || rc=$?
  else
    "$VISIBILITY_TOOL" "$(native_path "$VISIBILITY_FIXTURES/$fixture")" -o "$(native_path "$out")" \
      --pipeline typed --prelude --probe-phase ${VISIBILITY_TARGET[@]+"${VISIBILITY_TARGET[@]}"} > "$WORK/visibility.allowed.log" 2>&1 || rc=$?
  fi
  if [ "$rc" -ne 0 ]; then
    first="$(grep -m 1 '^iyi: panic: ' "$WORK/visibility.allowed.log")"
    if [ -n "$first" ]; then
      echo "decisive: the port refuses $fixture, which hosted builds: ${first#iyi: panic: }"
      return 1
    fi
    # A deferred refusal (late-instance retry) prints no panic; the tool's `bodies:` line is it.
    first="$(grep -m 1 '^iyi-compile-native: bodies: ' "$WORK/visibility.allowed.log")"
    if [ -n "$first" ]; then
      echo "decisive: the port refuses $fixture, which hosted builds: ${first#iyi-compile-native: bodies: }"
      return 1
    fi
    # A refusal with a place prints hosted's `Error: <message>` over its `source:` line.
    first="$(grep -m 1 '^Error: ' "$WORK/visibility.allowed.log")"
    if [ -n "$first" ]; then
      echo "decisive: the port refuses $fixture, which hosted builds: ${first#Error: }"
      return 1
    fi
    echo "INVALID PROOF: $fixture failed without a refusal" >&9
    cat "$WORK/visibility.allowed.log" >&9
    return 2
  fi
}

# visibility_allowed [fixture output]: the port builds the allowed fixture (VISIBILITY_ALLOWED by
# default) and its program prints hosted's output.
visibility_allowed() {
  local fixture="${1:-$VISIBILITY_ALLOWED}" expected="${2:-$VISIBILITY_ALLOWED_OUTPUT}"
  local rc=0 output out="$WORK/visibility_allowed$EXE"
  [ "$VISIBILITY_RUNS" = 0 ] && out="$WORK/visibility_allowed.ll"
  visibility_build "$fixture" "$out" || return $?
  if [ "$VISIBILITY_RUNS" = 0 ]; then
    [ -s "$out" ] && grep -Fq '[phase] verify: pass' "$WORK/visibility.allowed.log"
    return $?
  fi
  output="$("$out" 2> "$WORK/visibility.allowed.err")" || { cat "$WORK/visibility.allowed.err" >&9; return 2; }
  if [ "$output" != "$expected" ]; then
    echo "decisive: the port's $fixture prints $(printf '%s' "$output" | tr '\n' ' '), hosted's $(printf '%s' "$expected" | tr '\n' ' ')"
    return 1
  fi
}

# overflow_outcome <program> <file>: what a program that runs out of its stack leaves, written to <file>: its stdout,
# its exit status, and the first line of its stderr.
overflow_outcome() {
  local rc=0
  "$1" > "$2.out" 2> "$2.err" < /dev/null || rc=$?
  { cat "$2.out"; echo "rc=$rc"; head -n 1 "$2.err"; } > "$2"
}

# visibility_overflows <fixture>: the port builds a fixture whose program runs out of its stack under hosted, and its
# program ends as hosted's did: the same output, exit status and panic.
visibility_overflows() {
  local fixture="$1" out="$WORK/visibility_overflow$EXE"
  local hosted="$WORK/typecheck_overflow.$(printf '%s' "$fixture" | tr '/' '_').hosted"
  if [ "$VISIBILITY_RUNS" = 0 ]; then
    out="$WORK/visibility_overflow.ll"
    visibility_build "$fixture" "$out" || return $?
    [ -s "$out" ] && grep -Fq '[phase] verify: pass' "$WORK/visibility.allowed.log"
    return $?
  fi
  visibility_build "$fixture" "$out" || return $?
  overflow_outcome "$out" "$WORK/typecheck_overflow.port"
  if ! cmp -s "$hosted" "$WORK/typecheck_overflow.port"; then
    echo "decisive: the port's $fixture ends $(tr '\n' ' ' < "$WORK/typecheck_overflow.port"), hosted's $(tr '\n' ' ' < "$hosted")"
    return 1
  fi
}

# visibility_at_expected [fixture]: the port matches hosted on the one fixture named, every
# fixture without one.
visibility_at_expected() {
  local only="${1:-}" rel message rc
  visibility_tool || return $?
  while IFS=$'\t' read -r rel message; do
    [ -z "$only" ] || [ "$only" = "$rel" ] || continue
    rc=0
    visibility_refused "$rel" "$message" || rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
  done < "$VISIBILITY_ROWS"
  if [ -z "$only" ] || [ "$only" = "$VISIBILITY_ALLOWED" ]; then
    visibility_allowed || return $?
  fi
}
if visibility_at_expected; then
  echo "  the port refuses $(wc -l < "$VISIBILITY_ROWS" | tr -d ' ') fixtures with hosted's text and runs $VISIBILITY_ALLOWED as hosted does"
else
  echo "  FAIL: the port's visibility differs from hosted's"
  status=1
fi
body_prove prove_mutation "a private def called with a receiver is refused" "$MAIN_VISITOR" \
  "      return refuse(node, \"private method '#{definition.name}' called for #{AbstractDefChecker.label(owner)}\")" \
  "      return true" -- visibility_at_expected bodies_visibility_private_class_method.iyi || status=1
body_prove prove_mutation "a private def takes self as its receiver" "$MAIN_VISITOR" \
  '      return true if obj.is_a?(Var) && obj.as(Var).name == "self"' \
  '      return true if false' -- visibility_at_expected "$VISIBILITY_ALLOWED" || status=1
body_prove prove_mutation "the initialize a new calls may be private" "$MAIN_VISITOR" \
  '      return true if node.name == "initialize" && caller.in_new' \
  '      return true if false' -- visibility_at_expected "$VISIBILITY_ALLOWED" || status=1
body_prove prove_mutation "only a def a call named new instantiated calls a private initialize" "$MAIN_VISITOR" \
  '    @current_in_new = !call_node.nil? && call_node.as(Call).name == "new"' \
  '    @current_in_new = true' -- visibility_at_expected bodies_visibility_initialize_outside_new.iyi || status=1
body_prove prove_mutation "a def new reached through super is not instantiated by new" "$MAIN_VISITOR" \
  '    @current_in_new = !call_node.nil? && call_node.as(Call).name == "new"' \
  '    @current_in_new = target_def.name == "new"' -- visibility_at_expected bodies_visibility_initialize_from_super.iyi || status=1
body_prove prove_mutation "a module unit's unmarked def is refused by R-2's wall" "$MAIN_VISITOR" \
  "        return refuse(node, iyi_not_exported(owner, \"'#{definition.name}'\", definition.name, caller.scope))" \
  '        nil' -- visibility_at_expected bodies_visibility_unit/outside.iyi || status=1
body_prove prove_mutation "R-2's wall says when the call is written inside the unit" "$MAIN_VISITOR" \
  '    if iyi_inside?(scope, unit)' \
  '    if false' -- visibility_at_expected bodies_visibility_unit/inside.iyi || status=1
body_prove prove_mutation "a protected def is refused without protected access" "$MAIN_VISITOR" \
  '    unless protected_access?(caller.scope, visibility_instance_type(owner))' \
  '    if false' -- visibility_at_expected bodies_visibility_protected_unrelated.iyi || status=1
body_prove prove_mutation "a superclass has protected access to its subclass's def" "$MAIN_VISITOR" \
  '    from.implements?(to) || to.implements?(from) || same_namespace?(from, to)' \
  '    from.implements?(to) || same_namespace?(from, to)' -- visibility_at_expected "$VISIBILITY_ALLOWED" || status=1
body_prove prove_mutation "a type in the owner's namespace has protected access" "$MAIN_VISITOR" \
  '    from.implements?(to) || to.implements?(from) || same_namespace?(from, to)' \
  '    from.implements?(to) || to.implements?(from)' -- visibility_at_expected "$VISIBILITY_ALLOWED" || status=1
body_prove prove_mutation "a generic instance asks for protected access as its generic" "$MAIN_VISITOR" \
  '    from = from.as(GenericInstanceType).generic_type if from.is_a?(GenericInstanceType)' \
  '    from = from.as(GenericInstanceType).generic_type if from.is_a?(GenericInstanceType) && false' -- visibility_at_expected "$VISIBILITY_ALLOWED" || status=1
body_prove prove_mutation "a dispatched call checks each arm's visibility" "$MAIN_VISITOR" \
  '    return nil unless check_visibility(node, arm.definition, caller)' \
  '    nil' -- visibility_at_expected bodies_visibility_private_dispatch.iyi || status=1
# A generic implementer made after the call was typed: the program is typed again with it made first (LateInstances), as for a
# generic class's and a virtual receiver's late instance, so what the recalculation gives the call the first time is thrown away
# and no mutation of it shows: with the scope of the def that makes the instance, a call that may reach the arm still does, and
# one that may not (bodies_visibility_late_protected_broken) is still refused. The program is held to its answer: the call
# reaches the arm from the scope it is written in.
visibility_late_subclass() {
  visibility_tool || return $?
  visibility_allowed "$VISIBILITY_LATE_SUBCLASS" "$VISIBILITY_LATE_SUBCLASS_OUTPUT"
}
if visibility_late_subclass; then
  echo "  bodies_visibility_late_subclass: the late implementer's private arm is reached from the scope the call is written in"
else
  echo "  FAIL: bodies_visibility_late_subclass does not print $VISIBILITY_LATE_SUBCLASS_OUTPUT"
  status=1
fi
body_prove prove_mutation "a block written outside a def is typed in its writer's scope" "$MAIN_VISITOR" \
  '      @scope = owner.scope' \
  '      @scope = owner.scope || @scope' -- visibility_at_expected "$VISIBILITY_ALLOWED" || status=1
body_prove prove_mutation "a top-level block's protected call is refused in the program's scope" "$MAIN_VISITOR" \
  '      @scope = owner.scope' \
  '      @scope = owner.scope || @scope' -- visibility_at_expected bodies_visibility_protected_block_top_level.iyi || status=1
body_prove prove_mutation "a unit's top-level block is inside the unit" "$MAIN_VISITOR" \
  '      @scope = owner.scope' \
  '      @scope = owner.scope || @scope' -- visibility_at_expected bodies_visibility_unit/top_block.iyi || status=1
# Since 9d57204b5 a module metaclass's own to_s spells `M:Module`, so label(owner) == owner.to_s here
# (the <Program> case label adds is the protected proof below's); name the owner by its instance type instead.
body_prove prove_mutation "a private def's owner is named as hosted names it" "$MAIN_VISITOR" \
  "      return refuse(node, \"private method '#{definition.name}' called for #{AbstractDefChecker.label(owner)}\")" \
  "      return refuse(node, \"private method '#{definition.name}' called for #{visibility_instance_type(owner)}\")" -- visibility_at_expected bodies_visibility_private_module_method.iyi || status=1
body_prove prove_mutation "a protected def's owner is named as hosted names it" "$MAIN_VISITOR" \
  "      return refuse(node, \"protected method '#{definition.name}' called for #{AbstractDefChecker.label(owner)}\")" \
  "      return refuse(node, \"protected method '#{definition.name}' called for #{owner.to_s}\")" -- visibility_at_expected bodies_visibility_protected_program.iyi || status=1
body_prove prove_mutation "a macro call's visibility reaches the defs it writes" "$REPO/src/compiler/macros/engine.iyi" \
  '    parser.visibility = call.visibility' \
  '    parser.visibility = nil' -- visibility_at_expected bodies_visibility_private_getter.iyi || status=1
body_prove prove_mutation "every def a macro writes takes its call's visibility" "$REPO/src/compiler/syntax/parser.iyi" \
  '      node.visibility = vis' \
  "$(printf '      node.visibility = vis\n      @visibility = nil')" -- visibility_at_expected bodies_visibility_private_setter.iyi || status=1
body_prove prove_mutation_all "a call a macro writes takes its call's visibility" "$REPO/src/compiler/syntax/parser.iyi" \
  'check_type_declaration { set_visibility(parse_var_or_call(location)) }' \
  'check_type_declaration { parse_var_or_call(location) }' -- visibility_at_expected bodies_visibility_private_property.iyi || status=1
# Type checks, as hosted: a private type or constant reached through its namespace's path, in
# every type position (path_lookup.cr:118-126, call_error.cr:51-63), an undefined method on a
# virtual receiver (call_error.cr:1611-1626), Object's macros in a module's body
# (call.cr:1226-1230), a bare undefined name, and previous_def (call.cr:1113-1141). Each refusal
# fixture is refused by hosted and by the port with hosted's message; the allowed fixture builds
# with both and the port's program prints what hosted's prints. Each fixture of the named rows
# is refused by the port by name, where hosted runs it to the output given or refuses it (`!`). The port's
# compiler is the visibility section's build.
TYPECHECK_ROWS="$WORK/typecheck_rows.tsv"
cat > "$TYPECHECK_ROWS" <<'ROWS'
bodies_private_type_path.iyi	private constant TcHidden::Inn referenced
bodies_private_const_path.iyi	private constant TcConsts::LIMIT referenced
bodies_private_type_macro.iyi	private constant TcMade::Inn referenced
bodies_private_pos_decl.iyi	private constant TcPos::Inn referenced
bodies_private_pos_decl_uncalled.iyi	private constant TcPos::Inn referenced
bodies_private_pos_return.iyi	private constant TcPos::Inn referenced
bodies_private_pos_ivar.iyi	private constant TcPos::Inn referenced
bodies_private_pos_cvar.iyi	private constant TcPos::Inn referenced
bodies_private_pos_getter.iyi	private constant TcPos::Inn referenced
bodies_private_pos_super.iyi	private constant TcPos::Inn referenced
bodies_private_pos_include.iyi	private constant TcPos::Mod referenced
bodies_private_pos_alias.iyi	private constant TcPos::Inn referenced
bodies_private_pos_proc.iyi	private constant TcPos::Inn referenced
bodies_private_pos_block.iyi	private constant TcPos::Inn referenced
bodies_private_pos_block_type.iyi	private constant TcPos::Inn referenced
bodies_private_pos_alias_decl.iyi	private constant TcPosMod::N referenced
bodies_visibility_unit/outside_type.iyi	App::HiddenType does not export App::HiddenType::Inner. Only what a module marks `pub` is reachable from outside it — see SPEC.md R-2
bodies_visibility_unit/outside_alias.iyi	App::HiddenType does not export App::HiddenType::Num. Only what a module marks `pub` is reachable from outside it — see SPEC.md R-2
bodies_visibility_unit/inside_type.iyi	App::Selftype does not export App::Selftype::Inner, and a qualified name reaches only what a module exports, from inside it too: write `Inner` here, or mark it `pub` — see SPEC.md R-2
bodies_undefined_virtual.iyi	undefined method 'zzz' for TcBase (compile-time type is TcBase+)
bodies_undefined_virtual_abstract.iyi	undefined method 'zzz' for TcAbsK (compile-time type is TcAbsBase+)
bodies_undefined_virtual_metaclass.iyi	undefined method 'zzz' for TcMetaBase.class (compile-time type is TcMetaBase+.class)
bodies_module_getter_private.iyi	private method 'mv' called for TcGetMod
bodies_module_getter_generic.iyi	private method 'mv' called for TcGenMod(T)
bodies_undefined_bare.iyi	undefined local variable or method 'undefined_thing' for TcBare
bodies_previous_def_private_new.iyi	private method 'initialize' called for TcPrevNew
bodies_previous_def_none.iyi	there is no previous definition of 'p'
bodies_previous_def_outside.iyi	can't use 'previous_def' outside method
bodies_regex_literal_unimported.iyi	a regex literal is `Regex.compile` from `std/regex`, iyi's own engine, and nothing in this program imports it: `import std/regex::{Regex}`
bodies_previous_def_top_proc.iyi	there is no previous definition of '->'
bodies_previous_def_expansion_proc.iyi	there is no previous definition of 'p'
bodies_with_yield_undefined.iyi	undefined local variable or method 'w' for TcWyInner (with ... yield) and top-level (current scope)
bodies_with_yield_union.iyi	undefined local variable or method 'v' for (TcWyUa | TcWyUb) (with ... yield) and top-level (current scope)
bodies_with_yield_protected.iyi	protected method 'prot' called for TcWyProt
bodies_named_type_args_array.iyi	can only use named arguments with NamedTuple
bodies_named_type_args_const.iyi	can't use constant as type for NamedTuple
bodies_named_type_args_positional.iyi	can only instantiate NamedTuple with named arguments
bodies_type_arg_object.iyi	can't use Reference as generic type argument yet, use a more specific type
bodies_type_arg_object_plain.iyi	can't use Number as generic type argument yet, use a more specific type
bodies_type_arg_unbound.iyi	can't use Tuple(*T) as generic type argument yet, use a more specific type
bodies_type_arg_underscore.iyi	can't use underscore as generic type argument
bodies_type_arg_const_name.iyi	NTA_NAME is not a type, it's a constant
bodies_cast_object.iyi	can't cast to Object yet
bodies_cast_class_nilable.iyi	can't cast to Reference yet
bodies_free_name_cast_ambiguous.iyi	ambiguous call, implicit cast of 3_u8 matches all of UInt64, Int32
bodies_free_name_cast_ambiguous_written.iyi	ambiguous call, implicit cast of 2_i64 matches all of Int32, Float64
bodies_free_name_cast_ambiguous_exact.iyi	ambiguous call, implicit cast of 1_u8 matches all of Int32, Int64
bodies_free_name_cast_ambiguous_named.iyi	ambiguous call, implicit cast of 12_i8 matches all of Int32, Int64
bodies_free_name_cast_ambiguous_closed.iyi	ambiguous call, implicit cast of 300 matches all of Int64, Float64
bodies_named_tuple_overload_abstract.iyi	can't use Int as a generic type argument yet, use a more specific type
bodies_super_dispatch_uncovered.iyi	expected argument #1 to 'SgBase#m' to be Int32, not (Int32 | String)
bodies_super_proc_named_expansion.iyi	undefined method 'm:k' for Object
bodies_generic_unused_null.iyi	undefined method 'null' for Pointer(UInt8).class
bodies_generic_unused_mismatch.iyi	instance variable '@x' of GenUnusedMismatch(Int8) must be Int32, not String
bodies_generic_unused_infer.iyi	can't infer the type of instance variable '@x' of GenUnusedInfer(T)
ROWS
TYPECHECK_ALLOWED=bodies_type_checks_allowed.iyi
TYPECHECK_ALLOWED_OUTPUT="$(printf '%s\n' 5 12 7 8 9 10022 10060 1016 5 11 108 203 307 393 6 s 1005 11 267)"
TYPECHECK_NAMED="$WORK/typecheck_named.tsv"
cat > "$TYPECHECK_NAMED" <<'ROWS'
bodies_with_yield_module.iyi	!	not ported: a receiverless call in a with ... yield block whose scope is the module type TcWyMod (hosted call.cr:285 looks in the module's including types, and hosted itself fails at call.cr:622 for two of them)
bodies_with_yield_two_scopes.iyi	2	not ported: yields with different with ... yield scopes to one block (hosted types the block once, with the first yield's scope, and casts each later yield's scope to it)
bodies_previous_def_named_mismatch.iyi	!	not ported: previous_def with named arguments the previous def does not match (hosted call.cr:1128-1130 raise_matches_not_found)
ROWS
# Fixtures hosted runs to the output given (`\n` between lines) and the port builds to the same output: previous_def
# and super in blocks, captured blocks and proc literals (call.cr:1143-1155 enclosing_def), super with a block
# (types.cr:617-620), previous_def through a forwarding default-argument expansion (default_arguments.cr:258-294),
# and super in a proc literal or captured block of a def a subclass inherits (call.cr:1074 reads the typed def's owner).
# Regex literals (hosted LiteralExpander#iyi_regex_literal: a constant per pattern and flags, or the compile call for an
# interpolated pattern) and `other.@v` on a generic instance.
TYPECHECK_BUILT="$WORK/typecheck_built.tsv"
cat > "$TYPECHECK_BUILT" <<'ROWS'
bodies_previous_def_block.iyi	3
bodies_previous_def_proc.iyi	1
bodies_previous_def_forwards.iyi	101
bodies_previous_def_literals.iyi	62\n4x!\n12\n307\n27\n14\n15\n40\n1/z.\n21\n101
bodies_previous_def_dispatch_expansion.iyi	50\n1
bodies_super_literal_inherited.iyi	1011\n2021\n30\n60\n1111\n2121\n1011\n2021\n1011\n2021\n1111\n2121\n30\n35\n1016\n1011
bodies_super_generic_owner.iyi	base init\nmid init\nleaf foo\nmid foo\nbase foo 3 Int32\nmid foo\nbase foo 3 Int32\n3\nbase init\nmid init\nleaf foo\nmid foo\nbase foo t String\nmid foo\nbase foo t String\nt\nbase init\nmid init\nmid foo\nbase foo 6 Int32\n6\nbase init\nmid init\n5\nbase init\nmid init\n8\n8\nbase init\nmid init\n13\nbase init\nmid init\n2 9|2 5\nbase init\nmid init\n2 3|2 5\nbase init\nmid init\n2 6 cc2 6 cc\nbase init\nswap String Int32\nbase foo 4 Int32\n4\nbase init\nbase foo 10 Int32\n10\nimpl abs 0\ngennon\ngennon
bodies_super_dispatch.iyi	int 1 SgBase\nchild int 1 SgChild\nchild str a SgGrand\nnone\nsome 3\nk1\nk2\n2\n21\nis 1 x\nsi y 2\nii 3 4\nss a b\n8\n6\ngchild int Char\ngchild str Bool\nchild str a SgChild\nchild str a SgGrand
bodies_super_module_owner.iyi	person outer greeter bob\nloud plain\nkid2 loud plain\nshout Int32 base 1\nshout String base s\nbox greeter 3\nouter greeter 4
bodies_super_block_arg.iyi	42\n13\n3\n33\n4\na!
bodies_super_class_method.iyi	2
bodies_super_class_method_generic.iyi	42
bodies_super_class_method_dispatch.iyi	2\n4
bodies_super_proc_named_plain.iyi	11
bodies_previous_def_literal_other_type.iyi	three(two(ones))
bodies_proc_generic_class_method.iyi	[1, 1, 1]\n["s", "s", "s"]\n[2]\n["t"]\n1\n["u"]\n3\nq\n9\n5
bodies_regex_literal.iyi	123\nfalse\ntrue\ntrue\nb\ntrue\nIGNORE_CASE | EXTENDED\ntrue\na/b\n1.25\nccd\nIGNORE_CASE\nc+d\n6\noo,-\ntrue\nfalse
bodies_regex_literal_sites.iyi	num\nword\nother\nzz\nx\nabc\nqq\nrr\nee\nee\n0+\ni\n1+\ni\n2+\ni\ndflt\nBb\nxy\ntrue\n/a/
bodies_read_ivar_generic.iyi	true\nfalse\n2\ntrue\nfalse
bodies_generic_unused_allowed.iyi	true\nGenUnusedSub
bodies_regex_literal_text.iyi	true\n6\nfalse\n12\nfalse\n7\nfalse\n4\nfalse\n8\n/a b/x\n/a\/b/i\n%r()\n/\ #{x}/\n/a#{x}\/b#{x}/i\n/\d+\s*/m\n/\ lead/x\nfalse\n9\nfalse\n9\ntrue\nprop\ntrue\ntrue\ntrue\nfalse
bodies_macro_string_text.iyi	"a#{x}c"\n8\n"a#{x.size}\\n\\"q\\"c"\n20\n"\\#{b}"\n7\n"a\\#{b}c#{x}"\n13\n"#{x}\\#{x}"\n11\n"a\\#{b}#{x}"\n12\n"tab\\there\\e[0m\\u0000end"\n25\n"é日本\\u200B😀"\n12\n"#{x ? "q\\"r" : "s"}"\n21\n"#{1 + 2}#{:a}"\n15\na#{b}c\n6\nline\nbreak\n10\n#{\n2\n\\#\n2\n"a\\#{b}"\n8\n'\\n'\n'\\''\n'"'\n'\\\\'\n'\\u0001'\n'é'\n'#'\n"\\#{b}"\n:"\\"\\\\\\#{b}\\""\n"a b\\n"\n:"\\"a b\\\\n\\""\n"ab"\n[:i, :m, :x] of ::Symbol\n"a#{x}c"\n[:m] of ::Symbol\n""\n[] of ::Symbol
bodies_macro_expr_text.iyi	"#{arr.map do |e| "#{e}" end}"\n"#{(x\ny)}"\n"#{(->(a : Int32) do\n  a\nend).call(1)}"\narr.map do |e| e end\narr.map do |e|\n  e\nend\narr.map do |e|\n  e\n  e\nend\narr.map do |e|\n  arr.map do |f|\n    f\n  end\nend\narr.each do\nend\n(x\ny)\n(x\ny)\nbegin\n  x\n  y\nend\n->(a : Int32) do\n  a\nend\n-> do\n  x\nend\n->(a : Int32) do\n  a\n  a\nend\n->(a : Int32) : Int32 do\n  a\nend\n[1, 2].size\n([] of Int32).size\n{1 => 2}.size\n{1, 2}.size\nx[1].foo\nx[1] = 2\nx.foo = 2\n-x\n(!x).foo\n(x + 1).foo\nx + (y + 1)\n(x.as(Int32)).foo\narr.map(&.to_s)\narr.map do |e|\n  if e\n    1\n  elsif x\n    2\n  else\n    3\n  end\nend\narr.map do |e|\n  if e\n    2\n  else\n    1\n  end\nend\narr.each do |e|\n  while e\n    x\n    y\n  end\nend\narr.each do |e|\n  while !e\n    x\n  end\nend\n"#{(begin\n  x\n  y\nend)}"\n30\n10\n["a", x, "b"]\n3\n[x, y]\n2\n[1, 2]
bodies_macro_heredoc_text.iyi	begin\n  foo("  a\\n  b")\n  "c"\nend\nbegin\n  bar("  a", "  b\\n  c")\n  "d"\nend\n[1].map do |e|\n  foo("  a")\n  e\nend\n[1].each do |e|\n  if e\n    foo("  a\\n  b")\n    e\n  end\nend
bodies_named_type_args.iyi	7\nHash(NamedTuple(a: Int32, b: String), Int32)\n[{a: 1, b: "s"}]\nArray(NamedTuple(b: String, a: Int32))\n{a: "s", n: nil, t: {1, 'c'}}\nNamedTuple(a: String, n: Nil, t: Tuple(Int32, Char))\ntrue\nfalse\n{a: 5}\ntrue\nArray(NamedTuple(v: Int32, w: Array(Int32)))\nArray(NamedTuple(v: String, w: Array(String)))\nArray(NamedTuple(x: Int32, y: Int32))\nArray(NamedTuple(inner: NamedTuple(deep: NamedTuple(x: Int32))))\nArray(NamedTuple("a b": Int32, if: String))\nNamedTuple("a b": Int32)\nArray(NamedTuple())\nNamedTuple(a: Int32)\nHash(NamedTuple(a: Int32), Array(NamedTuple(b: Char)))\n16
bodies_named_type_args_restrictions.iyi	free Int32\nfree String\nfallback\n{Int32, String}\nInt32\nInt32\nint\nunion\nunion\norder\nInt32\nInt32\nowner Int32\nint32\nstring\nproc\nany
bodies_free_name_cast.iyi	2 Int64\n2 Int32\n2 Int64\n2 Int32\n2 Int64\n20 Int64\n2.5 Float64\n4.0 Float64\n255 Int32\nInt32\nInt32\nInt64\nInt64\nInt32\nInt64\nFloat64\nFloat32\nUInt64\nInt32\nInt8\nInt32\nInt64\nInt32\nInt8\nInt32\nInt64\nInt32\nInt64
bodies_named_tuple_overload_order.iyi	second\nsecond\nnarrow\nwide\nnarrow\nwide\nnil\nnilable\nnarrow\nwide\ngeneric
bodies_alias_class_class.iyi	Array(Object.class)\nArray(Object.class)
bodies_free_name_cast_union.iyi	int32\nint32\nint32\nfloat32\nTuple(Int64, Int64)\nTuple(Int32, Int32)\nTuple(UInt64, UInt64)\nTuple(UInt64, UInt64)\nInt8\nInt32\nfirst\nnested\nabstract\nabstract\nnumber\nnested\nnested\nnested\nString\nString\nTuple(Char, Int64)
bodies_with_yield_autocast_virtual.iyi	scope-i64\nown-h
bodies_free_name_cast_closed.iyi	Int64\nUInt8\nInt64\nInt16\n300
bodies_with_yield_macro.iyi	7
bodies_with_yield_macro_scope.iyi	2\n5\nB\n40\n3\n9\n1
ROWS
# Programs hosted builds and whose run ends in the stack overflow panic, after the `0` they print first: previous_def
# in a proc literal or captured block of a def that previous_def reached (codegen/ast.cr:36-40 gives the literal's
# target, one `'`, the symbol of the def holding it, so the literal calls that def again). The port builds each one
# and its program ends as hosted's does.
TYPECHECK_OVERFLOWS="$WORK/typecheck_overflows.txt"
cat > "$TYPECHECK_OVERFLOWS" <<'ROWS'
bodies_previous_def_literal_reached.iyi
bodies_previous_def_overflow_literal.iyi
bodies_previous_def_overflow_captured.iyi
bodies_previous_def_overflow_block_in_literal.iyi
bodies_previous_def_overflow_depth2.iyi
bodies_previous_def_overflow_twice.iyi
bodies_previous_def_overflow_block_reached.iyi
ROWS

echo
echo "== Type checks: hosted's refusals and acceptances"
while IFS=$'\t' read -r rel message; do
  if "$IYI" build --no-codegen "$(native_path "$VISIBILITY_FIXTURES/$rel")" > "$WORK/typecheck.hosted.log" 2>&1 ||
     ! grep -Fxq "Error: $message" "$WORK/typecheck.hosted.log"; then
    echo "  FAIL: hosted did not refuse $rel with: $message"
    cat "$WORK/typecheck.hosted.log"
    status=1
  fi
done < "$TYPECHECK_ROWS"
if ! hosted_output="$("$IYI" run "$(native_path "$VISIBILITY_FIXTURES/$TYPECHECK_ALLOWED")" 2> "$WORK/typecheck.hosted.err")" ||
   [ "$hosted_output" != "$TYPECHECK_ALLOWED_OUTPUT" ]; then
  echo "  FAIL: hosted did not run $TYPECHECK_ALLOWED to its output"
  cat "$WORK/typecheck.hosted.err"
  status=1
fi
while IFS=$'\t' read -r rel expected message; do
  case "$expected" in
    !) ! "$IYI" build --no-codegen "$(native_path "$VISIBILITY_FIXTURES/$rel")" > "$WORK/typecheck.hosted.err" 2>&1 ;;
    *) hosted_output="$("$IYI" run "$(native_path "$VISIBILITY_FIXTURES/$rel")" 2> "$WORK/typecheck.hosted.err")" &&
         [ "$hosted_output" = "$expected" ] ;;
  esac || {
    echo "  FAIL: hosted did not take $rel as its row says ($expected)"
    cat "$WORK/typecheck.hosted.err"
    status=1
  }
done < "$TYPECHECK_NAMED"
while IFS=$'\t' read -r rel expected; do
  if ! hosted_output="$("$IYI" run "$(native_path "$VISIBILITY_FIXTURES/$rel")" 2> "$WORK/typecheck.hosted.err")" ||
     [ "$hosted_output" != "$(printf '%b' "$expected")" ]; then
    echo "  FAIL: hosted did not run $rel to its output"
    cat "$WORK/typecheck.hosted.err"
    status=1
  fi
done < "$TYPECHECK_BUILT"
while IFS= read -r rel; do
  hosted_exe="$WORK/typecheck_overflow_hosted$EXE"
  hosted_out="$WORK/typecheck_overflow.$(printf '%s' "$rel" | tr '/' '_').hosted"
  if "$IYI" build -o "$(native_path "$hosted_exe")" "$(native_path "$VISIBILITY_FIXTURES/$rel")" > "$WORK/typecheck.hosted.err" 2>&1; then
    overflow_outcome "$hosted_exe" "$hosted_out"
    if [ "$(sed -n 1p "$hosted_out")" != 0 ] || ! sed -n 3p "$hosted_out" | grep -q '^iyi: panic: stack overflow'; then
      echo "  FAIL: hosted's $rel did not end in the stack overflow panic after printing 0"
      cat "$hosted_out"
      status=1
    fi
  else
    echo "  FAIL: hosted did not build $rel"
    cat "$WORK/typecheck.hosted.err"
    status=1
  fi
done < "$TYPECHECK_OVERFLOWS"
# The functions of the defs previous_def reaches: one ' after the name per later def (codegen/ast.cr:36-40), as
# hosted's IR defines them for the allowed fixture, and for the literals fixture, where the def a proc literal or
# captured block reaches counts the literal's def as its later def. An MSVC target escapes a symbol's punctuation as
# `.XX.` (`*` is `.2A.`, `'` is `.27.`) and leaves it unquoted, so names are read back unescaped and quoted before
# matching.
previous_def_names() {
  perl -ne 'next unless /define [^@]*@(?:"([^"]*)"|([^\s(]+))/; my $n = defined $1 ? $1 : $2;
    $n =~ s/\.([0-9A-F]{2})\./chr hex $1/ge; print "\"$n\"\n" if $n =~ /\x27/' "$1" | LC_ALL=C sort -u
}
TYPECHECK_NAMES_LITERALS=bodies_previous_def_literals.iyi
# The fixtures whose literal reaches a def of its own symbol, and the one whose literal's target has a symbol apart.
TYPECHECK_NAMES_REACHED="bodies_previous_def_literal_other_type.iyi $(tr '\n' ' ' < "$TYPECHECK_OVERFLOWS")"
for names_fixture in "$TYPECHECK_ALLOWED" "$TYPECHECK_NAMES_LITERALS" $TYPECHECK_NAMES_REACHED; do
  if "$IYI" build --emit llvm-ir --no-debug -o "$(native_path "$WORK/typecheck_hosted")" \
       "$(native_path "$VISIBILITY_FIXTURES/$names_fixture")" > "$WORK/typecheck.hosted.log" 2>&1 &&
     previous_def_names "$WORK/typecheck_hosted.ll" > "$WORK/typecheck_previous.$names_fixture.hosted" &&
     [ -s "$WORK/typecheck_previous.$names_fixture.hosted" ]; then
    :
  else
    echo "  FAIL: hosted's IR for $names_fixture defines no function previous_def reaches"
    cat "$WORK/typecheck.hosted.log"
    status=1
  fi
done

# typecheck_at_expected [pattern]: the port matches hosted on the fixtures the glob pattern names,
# every fixture without one: refused with hosted's text, refused by name (the named rows), or built
# to hosted's output (the allowed fixture).
typecheck_at_expected() {
  local only="${1:-*}" rel expected message rc
  visibility_tool || return $?
  while IFS=$'\t' read -r rel message; do
    [[ "$rel" == $only ]] || continue
    rc=0
    visibility_refused "$rel" "$message" || rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
  done < "$TYPECHECK_ROWS"
  while IFS=$'\t' read -r rel expected message; do
    [[ "$rel" == $only ]] || continue
    rc=0
    visibility_refused "$rel" "$message" || rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
  done < "$TYPECHECK_NAMED"
  while IFS=$'\t' read -r rel expected; do
    [[ "$rel" == $only ]] || continue
    visibility_allowed "$rel" "$(printf '%b' "$expected")" || return $?
  done < "$TYPECHECK_BUILT"
  while IFS= read -r rel; do
    [[ "$rel" == $only ]] || continue
    rc=0
    visibility_overflows "$rel" || rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
  done < "$TYPECHECK_OVERFLOWS"
  if [[ "$TYPECHECK_ALLOWED" == $only ]]; then
    visibility_allowed "$TYPECHECK_ALLOWED" "$TYPECHECK_ALLOWED_OUTPUT" || return $?
  fi
}

# typecheck_with_yield: the port builds bodies_with_yield.iyi and it prints hosted's 1 (`with self yield` makes the
# block's receiverless `p` the scope's private method; pipeline_with_yield runs the other shapes against hosted).
typecheck_with_yield() {
  visibility_tool || return $?
  visibility_allowed bodies_with_yield.iyi 1
}

# typecheck_previous_def_names [fixture]: the port's IR for the fixture (the allowed fixture by default) defines the
# functions previous_def reaches under hosted's names.
typecheck_previous_def_names() {
  local fixture="${1:-$TYPECHECK_ALLOWED}" rc=0 ir="$WORK/typecheck_previous.ll"
  local hosted_names="$WORK/typecheck_previous.$fixture.hosted"
  visibility_tool || return $?
  "$VISIBILITY_TOOL" "$(native_path "$VISIBILITY_FIXTURES/$fixture")" -o "$(native_path "$ir")" \
    --pipeline typed --prelude --probe-phase --emit ir > "$WORK/typecheck_previous.log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then
    if grep -q '^iyi: panic: ' "$WORK/typecheck_previous.log"; then
      echo "decisive: the port refuses $fixture: $(grep -m 1 '^iyi: panic: ' "$WORK/typecheck_previous.log")"
      return 1
    fi
    if grep -q '^iyi-compile-native: bodies: ' "$WORK/typecheck_previous.log"; then
      echo "decisive: the port refuses $fixture: $(grep -m 1 '^iyi-compile-native: bodies: ' "$WORK/typecheck_previous.log")"
      return 1
    fi
    echo "INVALID PROOF: the port's IR for $fixture failed without a refusal" >&9
    cat "$WORK/typecheck_previous.log" >&9
    return 2
  fi
  previous_def_names "$ir" > "$WORK/typecheck_previous.port"
  if ! cmp -s "$hosted_names" "$WORK/typecheck_previous.port"; then
    echo "decisive: the port defines $(tr '\n' ' ' < "$WORK/typecheck_previous.port")for the defs previous_def reaches in $fixture, hosted $(tr '\n' ' ' < "$hosted_names")"
    return 1
  fi
}
# typecheck_previous_def_names_reached: the same for every fixture of TYPECHECK_NAMES_REACHED.
typecheck_previous_def_names_reached() {
  local fixture
  for fixture in $TYPECHECK_NAMES_REACHED; do
    typecheck_previous_def_names "$fixture" || return $?
  done
}
if typecheck_at_expected && typecheck_previous_def_names && typecheck_previous_def_names "$TYPECHECK_NAMES_LITERALS" && typecheck_previous_def_names_reached; then
  echo "  the port refuses $(wc -l < "$TYPECHECK_ROWS" | tr -d ' ') fixtures with hosted's text, refuses $(wc -l < "$TYPECHECK_NAMED" | tr -d ' ') by name, runs $TYPECHECK_ALLOWED and $(wc -l < "$TYPECHECK_BUILT" | tr -d ' ') more as hosted does, builds $(wc -l < "$TYPECHECK_OVERFLOWS" | tr -d ' ') programs that run out of stack as hosted's do and names its previous_def functions as hosted"
else
  echo "  FAIL: the port's type checks differ from hosted's"
  status=1
fi
# A generic class's initializers are typed in every instance it makes (T19Macro2; hosted GenericClassType#instantiate): in one a
# superclass, a type argument or `sizeof` only names, and a variable hosted cannot guess is refused where the class is read.
body_prove prove_mutation "the initializers of a generic instance nothing allocates are not typed" "$REPO/src/compiler/lower/program.iyi" \
  '  typed.visitor.type_unallocated_instance_initializers' '  nil' -- typecheck_at_expected 'bodies_generic_unused_*' || status=1
body_prove prove_mutation "a generic class's variable hosted cannot guess is read as typed" "$MAIN_VISITOR" \
  '        if @program.uninferable_ivars.includes?("#{@current_type.full_name} #{name}")' \
  '        if false && @program.uninferable_ivars.includes?("#{@current_type.full_name} #{name}")' -- typecheck_at_expected bodies_generic_unused_infer.iyi || status=1
body_prove prove_mutation "a number literal does not take the type an initializer declares" "$MAIN_VISITOR" \
  '            cast = assign_autocast(value, val_type, declared)' '            cast = val_type' -- typecheck_at_expected bodies_generic_unused_allowed.iyi || status=1
body_prove prove_mutation "a private type after a path's first name is refused" "$REPO/src/compiler/semantic/top_level.iyi" \
  '      return target if item && item.private?' \
  '      return target if false' -- typecheck_at_expected bodies_private_type_path.iyi || status=1
body_prove prove_mutation "a definition probe's own path to a private type is not the program's" "$MAIN_VISITOR" \
  '    if !node.iyi_synthetic && (message = @program.private_path_error?(node, @current_type))' \
  '    if message = @program.private_path_error?(node, @current_type)' -- typecheck_at_expected "$TYPECHECK_ALLOWED" || status=1
body_prove prove_mutation "a class definition's name reaches its private type (reopening is not a reference)" "$MAIN_VISITOR" \
  $'  def visit(node : ClassDef) : Bool\n    t = declared_scope_in_file(node, node.name, @current_type)\n    return refuse(node, "the class #{node.name} names no declared type where it is typed") if t.nil?' \
  $'  def visit(node : ClassDef) : Bool\n    t = @program.lookup_type_path?(node.name, @current_type)' \
  -- typecheck_at_expected "$TYPECHECK_ALLOWED" || status=1
body_prove prove_mutation "a reopened private type's initializers are collected by its definition's name" "$MAIN_VISITOR" \
  $'      t = declared_scope_in_file(node, node.as(ClassDef).name, owner)\n      raise("the class #{node.as(ClassDef).name} names no declared type where its initializers are collected") if t.nil?' \
  '      t = @program.lookup_type_path?(node.as(ClassDef).name, owner)' \
  -- typecheck_at_expected "$TYPECHECK_ALLOWED" || status=1
body_prove prove_mutation "a module definition's name reaches its private module (reopening is not a reference)" "$MAIN_VISITOR" \
  $'  def visit(node : ModuleDef) : Bool\n    t = declared_scope_in_file(node, node.name, @current_type)\n    return refuse(node, "the module #{node.name} names no declared type where it is typed") if t.nil?' \
  $'  def visit(node : ModuleDef) : Bool\n    t = @program.lookup_type_path?(node.name, @current_type)' \
  -- typecheck_at_expected "$TYPECHECK_ALLOWED" || status=1
body_prove prove_mutation "a reopened private module's initializers are collected by its definition's name" "$MAIN_VISITOR" \
  $'      t = declared_scope_in_file(node, node.as(ModuleDef).name, owner)\n      raise("the module #{node.as(ModuleDef).name} names no declared type where its initializers are collected") if t.nil?' \
  '      t = @program.lookup_type_path?(node.as(ModuleDef).name, owner)' \
  -- typecheck_at_expected "$TYPECHECK_ALLOWED" || status=1
body_prove prove_mutation "lowering enters a reopened private class by its definition's name" "$REPO/src/compiler/lower/class_var.iyi" \
  $'pub def class_body_enter(low : Lowerer, node : ClassDef) : Bool\n  t = low.analysed.program.lookup_type_path_any?' \
  $'pub def class_body_enter(low : Lowerer, node : ClassDef) : Bool\n  t = low.analysed.program.lookup_type_path' \
  -- typecheck_at_expected "$TYPECHECK_ALLOWED" || status=1
body_prove prove_mutation "lowering enters a reopened private module by its definition's name" "$REPO/src/compiler/lower/class_var.iyi" \
  $'pub def module_body_enter(low : Lowerer, node : ModuleDef) : Bool\n  t = low.analysed.program.lookup_type_path_any?' \
  $'pub def module_body_enter(low : Lowerer, node : ModuleDef) : Bool\n  t = low.analysed.program.lookup_type_path' \
  -- typecheck_at_expected "$TYPECHECK_ALLOWED" || status=1
body_prove prove_mutation "a private constant after a path's first name is refused" "$REPO/src/compiler/semantic/top_level.iyi" \
  '      return target if item && item.private?' \
  '      return target if item && item.private? && !item.const?' -- typecheck_at_expected bodies_private_const_path.iyi || status=1
body_prove prove_mutation "a unit's unmarked type reached through its path meets R-2's wall" "$REPO/src/compiler/semantic/top_level.iyi" \
  '      return iyi_not_exported(unit.as(ModuleType), hidden.to_s, path.names.last, current_type)' \
  '      nil' -- typecheck_at_expected bodies_visibility_unit/outside_type.iyi || status=1
# One check on the program's type path lookup refuses a written path to a private item in every type position.
body_prove prove_mutation "every type position refuses a path to a private item" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    if path.names.size > 1 && !path.iyi_synthetic && path.location' \
  '    if false' -- typecheck_at_expected 'bodies_private_pos_*' || status=1
body_prove prove_mutation "a block parameter's type refuses a path to a private item at a call with a block" "$MAIN_VISITOR" \
  '        if message = private_path_in_type?(restriction, writer_type)' \
  '        if (message = private_path_in_type?(restriction, writer_type)) && false' -- typecheck_at_expected bodies_private_pos_block_type.iyi || status=1
body_prove prove_mutation "a virtual receiver's undefined method names its base type" "$MAIN_VISITOR" \
  '      owner = virtual.base_type' \
  '      owner = virtual' -- typecheck_at_expected bodies_undefined_virtual.iyi || status=1
body_prove prove_mutation "an abstract virtual base's undefined method names its first concrete subtype" "$MAIN_VISITOR" \
  '      if owner.abstract?' \
  '      if false' -- typecheck_at_expected bodies_undefined_virtual_abstract.iyi || status=1
body_prove prove_mutation "a virtual receiver's undefined method names its compile-time type" "$MAIN_VISITOR" \
  '    elsif obj_t.is_a?(VirtualType) || obj_t.is_a?(VirtualMetaclassType)' \
  '    elsif obj_t.is_a?(VirtualMetaclassType)' -- typecheck_at_expected bodies_undefined_virtual.iyi || status=1
body_prove prove_mutation "a virtual metaclass receiver's undefined method names its compile-time type" "$MAIN_VISITOR" \
  '    elsif obj_t.is_a?(VirtualType) || obj_t.is_a?(VirtualMetaclassType)' \
  '    elsif obj_t.is_a?(VirtualType)' -- typecheck_at_expected bodies_undefined_virtual_metaclass.iyi || status=1
body_prove prove_mutation "a module's body expands Object's macros" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    if scope_instance.is_a?(NonGenericModuleType) || scope_instance.is_a?(GenericModuleType) || scope_instance.is_a?(TraitType)' \
  '    if false' -- typecheck_at_expected "$TYPECHECK_ALLOWED" || status=1
body_prove prove_mutation "a private getter a module writes is refused with a receiver" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    if scope_instance.is_a?(NonGenericModuleType) || scope_instance.is_a?(GenericModuleType) || scope_instance.is_a?(TraitType)' \
  '    if false' -- typecheck_at_expected bodies_module_getter_private.iyi || status=1
body_prove prove_mutation "a bare undefined name may have meant a local variable" "$MAIN_VISITOR" \
  '    bare = args_size == 0 && !call_node.has_parentheses && name != "and" && name != "or" && name != "not"' \
  '    bare = false' -- typecheck_at_expected bodies_undefined_bare.iyi || status=1
body_prove prove_mutation "previous_def types the def its enclosing def redefined" "$MAIN_VISITOR" \
  '      return visit_previous_def(node)' \
  '      nil' -- typecheck_at_expected bodies_previous_def_private_new.iyi || status=1
body_prove prove_mutation "a def previous_def reaches is not a recursive call of the def that redefined it" "$MAIN_VISITOR" \
  '    key << "|redefines=" << redefined if redefined > 0' \
  '    nil' -- typecheck_at_expected bodies_previous_def_private_new.iyi || status=1
# The two places a def instance is made record the written def it came from; previous_def asks that def. Both sit in
# the `else` of a reusable clone (local-decl), one level deeper than on train6. An instance cloned from the written
# def keeps its previous too, so only an expansion's instance needs the written def: a dispatched call reaches one in
# bodies_previous_def_dispatch_expansion.
body_prove prove_mutation "a dispatched call's def instance keeps its written def" "$MAIN_VISITOR" \
  "$(printf '%s\n' '        # Hosted call.cr:702: the instance is typed with the written def as its untyped def (`previous_def`).' '        instantiated_def.origin = original_def')" \
  '        nil' -- typecheck_at_expected bodies_previous_def_dispatch_expansion.iyi || status=1
body_prove prove_mutation "a call's def instance keeps its written def" "$MAIN_VISITOR" \
  "$(printf '%s\n' '        instantiated_def.origin = original_def' '        defaults_bind_splat(original_def, instantiated_def, node.args, node)')" \
  '        defaults_bind_splat(original_def, instantiated_def, node.args, node)' -- typecheck_at_expected "$TYPECHECK_ALLOWED" || status=1
body_prove prove_mutation "previous_def in a default-argument expansion asks the written def" "$MAIN_VISITOR" \
  '      enclosing = current.origin || current' \
  '      enclosing = current' -- typecheck_at_expected "$TYPECHECK_ALLOWED" || status=1
body_prove prove_mutation "previous_def matches the previous def with its named arguments and free variables" "$MAIN_VISITOR" \
  '    match = signature_match(node, scope, previous)' \
  '    match = nil' -- typecheck_at_expected "$TYPECHECK_ALLOWED" || status=1
body_prove prove_mutation "previous_def in a def that redefined nothing is refused" "$MAIN_VISITOR" \
  '    previous = enclosing.previous' \
  '    previous = enclosing.previous || enclosing' -- typecheck_at_expected bodies_previous_def_none.iyi || status=1
body_prove prove_mutation "previous_def outside a def is refused" "$MAIN_VISITOR" \
  "      refuse_call(node, \"can't use 'previous_def' outside method\")" \
  '      refuse_call(node, "previous_def outside a def")' -- typecheck_at_expected bodies_previous_def_outside.iyi || status=1
body_prove prove_mutation "previous_def in a proc literal is typed through the def the literal is written in" "$MAIN_VISITOR" \
  '      enclosing = @literal_enclosing || literal' \
  '      enclosing = literal' -- typecheck_at_expected bodies_previous_def_proc.iyi || status=1
body_prove prove_mutation "a block keeps the literal it is written in" "$MAIN_VISITOR" \
  '      @literal_def = owner.literal_def' \
  '      @literal_def = nil' -- typecheck_at_expected bodies_previous_def_literals.iyi || status=1
body_prove prove_mutation "a captured block is typed through the def it is written in" "$MAIN_VISITOR" \
  '                @literal_enclosing = @literal_enclosing || @current_def' \
  '                @literal_enclosing = nil' -- typecheck_at_expected bodies_previous_def_literals.iyi || status=1
body_prove prove_mutation_all "a def instance keeps the previous of the def it was cloned from, which an expansion lacks" "$MAIN_VISITOR" \
  '        instantiated_def.previous = target_def.previous' \
  '        instantiated_def.previous = original_def.previous' -- typecheck_at_expected bodies_previous_def_expansion_proc.iyi || status=1
body_prove prove_mutation "previous_def in a proc literal of a def previous_def reached is typed, not refused (its target has a symbol of its own)" "$MAIN_VISITOR" \
  "    # reuses the function of that name already in the module, as hosted's target_def_fun does." \
  "$(printf '%s\n%s\n%s\n%s' "    # reuses the function of that name already in the module, as hosted's target_def_fun does." '    if !literal.nil?' '      refuse_call(node, "not ported: previous_def inside a proc literal or captured block of a def that previous_def reached")' '      return false
    end')" -- typecheck_at_expected bodies_previous_def_literal_other_type.iyi || status=1
body_prove prove_mutation "the def a proc literal's previous_def reaches has the literal's def as its next, whatever the symbols of the others are" "$MAIN_VISITOR" \
  '      next_def = literal' \
  '      next_def = nil' -- typecheck_previous_def_names bodies_previous_def_literal_other_type.iyi || status=1
body_prove prove_mutation "the defs previous_def reaches in the proc literal fixtures are named with one ' per later def" "$REPO/src/compiler/lower/fun.iyi" \
  "    next_depth.times { text << \"'\" }" \
  '    nil' -- typecheck_previous_def_names_reached || status=1
body_prove prove_mutation "a proc literal in a generic class's method carries the instance's metaclass for its receiverless calls" "$REPO/src/compiler/lower/proc.iyi" \
  '  if frame.is_a?(GenericClassInstanceMetaclassType) && carried.nil?' \
  '  if false' -- typecheck_at_expected bodies_proc_generic_class_method.iyi || status=1
body_prove prove_mutation "super with a block looks for an ancestor def that yields" "$MAIN_VISITOR" \
  '        return true if CallMatch.yields?(definition) == block' \
  '        return true unless CallMatch.yields?(definition)' -- typecheck_at_expected bodies_previous_def_literals.iyi || status=1
body_prove prove_mutation "a super whose union argument the parent's overloads do not all answer is refused" "$MAIN_VISITOR" \
  '      unless arms.cover_all?' \
  '      unless true' -- typecheck_at_expected bodies_super_dispatch_uncovered.iyi || status=1
body_prove prove_mutation "super in a class method walks the metaclass parents" "$MAIN_VISITOR" \
  '    elsif owner.is_a?(MetaclassType) && super_meta_instance?(owner.as(MetaclassType).instance_type)' \
  '    elsif false' -- typecheck_at_expected bodies_super_class_method.iyi || status=1
body_prove prove_mutation "a class method's super needs no instance self" "$REPO/src/compiler/lower/call.iyi" \
  '    class_method_super = !ct.nil? && target_owner.is_a?(MetaclassType) &&' \
  '    class_method_super = false && target_owner.is_a?(MetaclassType) &&' -- typecheck_at_expected bodies_super_class_method.iyi || status=1
body_prove prove_mutation "previous_def with named arguments the previous def does not match is refused by name" "$MAIN_VISITOR" \
  '    elsif node.named_args' \
  '    elsif false' -- typecheck_at_expected bodies_previous_def_named_mismatch.iyi || status=1
body_prove prove_mutation "a def previous_def reached is its own function" "$MAIN_VISITOR" \
  '      instance.next = next_def' \
  '      nil' -- typecheck_previous_def_names || status=1
body_prove prove_mutation "a def previous_def reached from a proc literal or captured block has the literal's def as its next" "$MAIN_VISITOR" \
  '      next_def = literal' \
  '      next_def = nil' -- typecheck_previous_def_names "$TYPECHECK_NAMES_LITERALS" || status=1
body_prove prove_mutation "super in a proc literal looks up its typed def's name, not the written def's (a named-argument expansion is 'm:k')" "$MAIN_VISITOR" \
  '    name = current.name' \
  '    name = (current.origin || current).name' -- typecheck_at_expected bodies_super_proc_named_expansion.iyi || status=1
body_prove prove_mutation "super in a proc literal or captured block walks from the owner of its def as typed" "$MAIN_VISITOR" \
  '      owner = @super_owners[current]? || scope' \
  '      owner = @super_owners[current]? || @program.def_owner(current)' -- typecheck_at_expected bodies_super_literal_inherited.iyi || status=1
body_prove prove_mutation_all "a def a super reached has the ancestor super found it in as its owner" "$MAIN_VISITOR" \
  '          @super_owners[instantiated_def] = lookup' \
  '          nil' -- typecheck_at_expected bodies_super_literal_inherited.iyi || status=1
body_prove prove_mutation "super in a proc literal of a def typed for a virtual self walks from its base type" "$MAIN_VISITOR" \
  '      owner = owner.as(VirtualType).base_type if owner.is_a?(VirtualType)' \
  '      nil' -- typecheck_at_expected bodies_super_literal_inherited.iyi || status=1
body_prove prove_mutation_all "a def a super reached is an instance apart from the plain call's for the same self" "$MAIN_VISITOR" \
  '      dkey = "#{key}|super"' \
  '      dkey = key' -- typecheck_at_expected bodies_super_literal_inherited.iyi || status=1
body_prove prove_mutation "a def previous_def reached is named with one ' per later def" "$REPO/src/compiler/lower/fun.iyi" \
  "    next_depth.times { text << \"'\" }" \
  '    nil' -- typecheck_previous_def_names || status=1
body_prove prove_mutation "with ... yield parses its scope" "$REPO/src/compiler/syntax/parser.iyi" \
  '          parse_yield_with_scope' \
  '          parse_yield' -- typecheck_with_yield || status=1
body_prove prove_mutation "a with scope that is a call ends at yield" "$REPO/src/compiler/syntax/parser.iyi" \
  '        return nil if @stop_on_yield > 0 && !next_comes_colon_space?' \
  '        nil' -- typecheck_with_yield || status=1
body_prove prove_mutation "an undefined call in a with block names the with scope" "$MAIN_VISITOR" \
  '    if (ws = @with_scope) && call_node.obj.nil? && ws.full_name != rec_type.full_name' \
  '    if (ws = @with_scope) && false' -- typecheck_at_expected bodies_with_yield_undefined.iyi || status=1
body_prove prove_mutation "a with scope's private method answers as it does receiverless" "$MAIN_VISITOR" \
  '      return true if obj.nil? || node.with_scope_receiver' \
  '      return true if obj.nil?' -- typecheck_with_yield || status=1
body_prove prove_mutation "a with scope's protected method is checked against the call's own scope" "$MAIN_VISITOR" \
  '    return true if node.iyi_synthetic' \
  '    return true if node.iyi_synthetic || node.with_scope_receiver' -- typecheck_at_expected bodies_with_yield_protected.iyi || status=1
body_prove prove_mutation "a module-typed with scope is refused by name" "$MAIN_VISITOR" \
  '    if (ws.is_a?(NonGenericModuleType) && !ws.is_a?(SemanticProgram) && !ws.is_a?(FileModule) && !ws.is_a?(LibType)) || ws.is_a?(GenericModuleInstanceType)' \
  '    if false' -- typecheck_at_expected bodies_with_yield_module.iyi || status=1
body_prove prove_mutation "a macro only the with scope defines is not found" "$MAIN_VISITOR" \
  '          if ws_found.is_a?(Macro)' \
  '          if false' -- typecheck_at_expected bodies_with_yield_macro.iyi || status=1
body_prove prove_mutation "a def of the name in the with scope does not end the macro lookup" "$MAIN_VISITOR" \
  '          elsif ws_found == true' \
  '          elsif false' -- typecheck_at_expected bodies_with_yield_macro_scope.iyi || status=1
body_prove prove_mutation "yields with different scopes to one block are refused by name" "$MAIN_VISITOR" \
  '        if recorded.nil? != scope_type.nil? || (recorded && scope_type && recorded.as(Type).full_name != scope_type.as(Type).full_name)' \
  '        if false' -- typecheck_at_expected bodies_with_yield_two_scopes.iyi || status=1
body_prove prove_mutation "a virtual self's own scope is looked up before the autocast is tried" "$MAIN_VISITOR" \
  '      return !own_virtual_scope_covers?(node, rec_type.as(VirtualType), infer)' \
  '      return true' -- typecheck_at_expected bodies_with_yield_autocast_virtual.iyi || status=1
body_prove prove_mutation "a literal's flags are Regex::Options of the same number" "$MAIN_VISITOR" \
  '    return Call.new(regex, "compile", [value] of ASTNode).at(at) if options.value == 0' \
  '    return Call.new(regex, "compile", [value] of ASTNode).at(at)' -- typecheck_at_expected bodies_regex_literal.iyi || status=1
body_prove prove_mutation "a literal's constant is named for its flags too" "$MAIN_VISITOR" \
  '    key = "f#{node.options.value}:#{key}" unless node.options.value == 0' \
  '    nil' -- typecheck_at_expected bodies_regex_literal.iyi || status=1
body_prove prove_mutation "a literal without std/regex is refused with hosted's sentence" "$MAIN_VISITOR" \
  'and nothing in this program imports it:' \
  'and nothing imports it:' -- typecheck_at_expected bodies_regex_literal_unimported.iyi || status=1
body_prove prove_mutation "the parser reads i after a regex literal" "$REPO/src/compiler/syntax/parser.iyi" \
  '        options = options | RegexOptions::IGNORE_CASE' \
  '        options = options | RegexOptions::None' -- typecheck_at_expected bodies_regex_literal.iyi || status=1
body_prove prove_mutation "an interpolated regex literal stays a regex literal" "$REPO/src/compiler/syntax/parser.iyi" \
  '      if delimiter_state.kind == DelimiterKind::REGEX
        RegexLiteral.new(interpolation, options).at(location)' \
  '      if false
        RegexLiteral.new(interpolation, options).at(location)' -- typecheck_at_expected bodies_regex_literal.iyi || status=1
body_prove prove_mutation "the lowering follows a regex literal's expansion" "$REPO/src/compiler/lower/lower.iyi" \
  '|| node.is_a?(RangeLiteral) || node.is_a?(RegexLiteral) ||' \
  '|| node.is_a?(RangeLiteral) ||' -- typecheck_at_expected bodies_regex_literal.iyi || status=1
body_prove prove_mutation "an instance variable's type is guessed from a regex literal" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '      return std_regex_type' \
  '      return nil' -- typecheck_at_expected bodies_regex_literal_sites.iyi || status=1
body_prove prove_mutation "a read of a generic instance's field names the instance's own field" "$MAIN_VISITOR" \
  '      elsif owner.is_a?(GenericClassInstanceType)
        ivar = owner.as(GenericClassInstanceType).lookup_instance_var?(node.name)' \
  '      elsif false
        ivar = owner.as(GenericClassInstanceType).lookup_instance_var?(node.name)' -- typecheck_at_expected bodies_read_ivar_generic.iyi || status=1
body_prove prove_mutation "a regex literal written back as text is its pattern, not a quoted string" "$REPO/src/compiler/syntax/ast.iyi" \
  '      if value.is_a?(StringLiteral)
        sb << "\\" if starts_with_space?(value.value)
        append_regex_source(value.value, sb)' \
  '      if value.is_a?(StringLiteral) && value.value == "never written"
        sb << "\\" if starts_with_space?(value.value)
        append_regex_source(value.value, sb)' -- typecheck_at_expected bodies_regex_literal_text.iyi || status=1
body_prove prove_mutation "a regex literal's slash is escaped when it is written back" "$REPO/src/compiler/syntax/ast.iyi" \
  '        sb << "\\/"' \
  '        sb << c' -- typecheck_at_expected bodies_regex_literal_text.iyi || status=1
body_prove prove_mutation "an empty regex literal is written back as %r()" "$REPO/src/compiler/syntax/ast.iyi" \
  '    if value.is_a?(StringLiteral) && value.value.empty?' \
  '    if false' -- typecheck_at_expected bodies_regex_literal_text.iyi || status=1
body_prove prove_mutation "an interpolated regex literal is written back with its interpolations" "$REPO/src/compiler/syntax/ast.iyi" \
  '      elsif value.is_a?(StringInterpolation)' \
  '      elsif value.is_a?(StringInterpolation) && value.expressions.empty?' -- typecheck_at_expected bodies_regex_literal_text.iyi || status=1
body_prove prove_mutation "an interpolated regex literal with a leading space is written back with its backslash" "$REPO/src/compiler/syntax/ast.iyi" \
  '        if first.is_a?(StringLiteral) && starts_with_space?(first.value)' \
  '        if first.is_a?(StringLiteral) && first.value == "never written"' -- typecheck_at_expected bodies_regex_literal_text.iyi || status=1
body_prove prove_mutation "a string a macro writes back is escaped, so an interpolation's text stays text" "$REPO/src/compiler/macros/interpreter.iyi" \
  '          @str << val.as(StringLiteral).value.inspect' \
  '          @str << "\"" + val.as(StringLiteral).value + "\""' -- typecheck_at_expected bodies_macro_string_text.iyi || status=1
body_prove prove_mutation "an interpolated string is written back with its #{...} pieces" "$REPO/src/compiler/syntax/ast.iyi" \
  '        sb << '"'"'#'"'"' << '"'"'{'"'"'
        print_interpolated(e, sb)
        sb << "}"
      end
      i += 1' \
  '        print_interpolated(e, sb)
      end
      i += 1' -- typecheck_at_expected bodies_macro_string_text.iyi || status=1
body_prove prove_mutation "the pieces of an interpolated string are escaped as one run" "$REPO/src/compiler/syntax/ast.iyi" \
  '        while i + 1 < @expressions.size && (next_piece = @expressions[i + 1]).is_a?(StringLiteral)' \
  '        while false && i + 1 < @expressions.size && (next_piece = @expressions[i + 1]).is_a?(StringLiteral)' -- typecheck_at_expected bodies_macro_string_text.iyi || status=1
body_prove prove_mutation "a char literal is written back as its escaped literal" "$REPO/src/compiler/syntax/ast.iyi" \
  '    sb << @value.inspect
  end
end

pub class StringLiteral < ASTNode' \
  '    sb << "'"'"'" << @value << "'"'"'"
  end
end

pub class StringLiteral < ASTNode' -- typecheck_at_expected bodies_macro_string_text.iyi || status=1
body_prove prove_mutation "a regex literal's source is its pattern" "$REPO/src/compiler/macros/nodes.iyi" \
  '      return node.value if method == "source"' \
  '      return NilLiteral.new if method == "source"' -- typecheck_at_expected bodies_macro_string_text.iyi || status=1
body_prove prove_mutation "a regex literal's options are its flags" "$REPO/src/compiler/macros/nodes.iyi" \
  '      flags << SymbolLiteral.new("x") if node.options.includes?(RegexOptions::EXTENDED)' \
  '      flags << SymbolLiteral.new("x") if false' -- typecheck_at_expected bodies_macro_string_text.iyi || status=1
body_prove prove_mutation "a block that ends on the line it starts on is written on one line" "$REPO/src/compiler/syntax/ast.iyi" \
  '      single_line = body_end.line_number == start.line_number' \
  '      single_line = false' -- typecheck_at_expected bodies_macro_expr_text.iyi || status=1
body_prove prove_mutation "a block's statements are written one level deeper" "$REPO/src/compiler/syntax/ast.iyi" \
  '  sb.indent = sb.indent + 1
  sb.append_indent unless statements
  node.to_s(sb)' \
  '  sb.append_indent unless statements
  node.to_s(sb)
  sb.indent = sb.indent + 1' -- typecheck_at_expected bodies_macro_expr_text.iyi || status=1
body_prove prove_mutation "a parenthesized sequence is written one statement per line" "$REPO/src/compiler/syntax/ast.iyi" \
  '        sb.newline unless (paren || ends_no_line) && i == @expressions.size - 1' \
  '        sb << "; " unless (paren || ends_no_line) && i == @expressions.size - 1' -- typecheck_at_expected bodies_macro_expr_text.iyi || status=1
body_prove prove_mutation "a proc literal is written with its return type" "$REPO/src/compiler/syntax/ast.iyi" \
  '    if rt = @def.return_type
      sb << " : "
      rt.to_s(sb)
    end
    sb << " do"' \
  '    sb << " do"' -- typecheck_at_expected bodies_macro_expr_text.iyi || status=1
body_prove prove_mutation "an array literal receiver is written without parentheses" "$REPO/src/compiler/syntax/ast.iyi" \
  '    !obj.as(ArrayLiteral).of.nil?' \
  '    true' -- typecheck_at_expected bodies_macro_expr_text.iyi || status=1
body_prove prove_mutation "an index is written in brackets" "$REPO/src/compiler/syntax/ast.iyi" \
  '      if (@name == "[]" || @name == "[]?") && block.nil?' \
  '      if false && block.nil?' -- typecheck_at_expected bodies_macro_expr_text.iyi || status=1
body_prove prove_mutation "a setter is written with its equals sign" "$REPO/src/compiler/syntax/ast.iyi" \
  '    if @name.size > 1 && @name.ends_with?("=") && call_name_ident?(@name)' \
  '    if false' -- typecheck_at_expected bodies_macro_expr_text.iyi || status=1
body_prove prove_mutation "an unary operator is written before its receiver" "$REPO/src/compiler/syntax/ast.iyi" \
  '      elsif ["+", "-", "~", "&+", "&-"].includes?(@name) && @args.size == 0 && no_extras' \
  '      elsif false' -- typecheck_at_expected bodies_macro_expr_text.iyi || status=1
body_prove prove_mutation "a block of the shape &.name is written as an argument" "$REPO/src/compiler/syntax/ast.iyi" \
  '      if b.args.size == 1 && b.args[0].name.starts_with?("__arg")' \
  '      if false' -- typecheck_at_expected bodies_macro_expr_text.iyi || status=1
body_prove prove_mutation "an interpolation's expressions are its pieces" "$REPO/src/compiler/macros/nodes.iyi" \
  '    elsif node.is_a?(StringInterpolation)
      method == "expressions" ? list(node.expressions) : nil' \
  '    elsif node.is_a?(StringInterpolation)
      method == "expressions" ? ArrayLiteral.new([] of ASTNode) : nil' -- typecheck_at_expected bodies_macro_expr_text.iyi || status=1
body_prove prove_mutation "an else holding only an if is written as elsif" "$REPO/src/compiler/syntax/ast.iyi" \
  '        if else_node.is_a?(If) && !else_node.as(If).ternary' \
  '        if false && else_node.is_a?(If) && !else_node.as(If).ternary' -- typecheck_at_expected bodies_macro_expr_text.iyi || status=1
body_prove prove_mutation "an interpolated statement sequence is written in parentheses" "$REPO/src/compiler/syntax/ast.iyi" \
  '  if exp.is_a?(Expressions) && exp.as(Expressions).keyword != Expressions::Keyword::Paren && exp.as(Expressions).expressions.size > 1' \
  '  if false && exp.is_a?(Expressions)' -- typecheck_at_expected bodies_macro_expr_text.iyi || status=1
body_prove prove_mutation "a parameter is written without its external name when it has none" "$REPO/src/compiler/syntax/ast.iyi" \
  '    if @external_name != @name' \
  '    if true' -- typecheck_at_expected bodies_macro_expr_text.iyi || status=1
body_prove prove_mutation "an interpolation holds a do block as hosted reads it" "$REPO/src/compiler/syntax/parser.iyi" \
  $'    exp = preserve_stop_on_do { parse_expression }\n    skip_space_or_newline\n    raise_syntax_error("Unterminated string interpolation")' \
  $'    exp = parse_expression\n    skip_space_or_newline\n    raise_syntax_error("Unterminated string interpolation")' -- typecheck_at_expected bodies_macro_expr_text.iyi || status=1
body_prove prove_mutation "a string literal ends where its closing quote does, so a block holding it is one line" "$REPO/src/compiler/syntax/parser.iyi" \
  '      interpolation = StringInterpolation.new(nodes).at(location).at_end(@delimiter_end_location)' \
  '      interpolation = StringInterpolation.new(nodes).at(location)' -- typecheck_at_expected bodies_macro_expr_text.iyi || status=1
body_prove prove_mutation "a heredoc ends where its terminator does" "$REPO/src/compiler/syntax/parser.iyi" \
  '      node.at_end(@delimiter_end_location)
      expressions = remove_heredoc_indent' \
  '      expressions = remove_heredoc_indent' -- typecheck_at_expected bodies_macro_heredoc_text.iyi || status=1
body_prove prove_mutation "a NamedTuple members keep the names they were written with" "$REPO/src/compiler/semantic/type_nodes.iyi" \
  '      entries << NamedArgumentType.new(named[i].name, TypeQueries.virtual_type(arg_type))' \
  '      entries << NamedArgumentType.new(named[0].name, TypeQueries.virtual_type(arg_type))' -- typecheck_at_expected bodies_named_type_args.iyi || status=1
body_prove prove_mutation "the types of a generics named arguments are typed with the others" "$REPO/src/compiler/semantic/type_nodes.iyi" \
  '      named[i].value.accept(visitor)' \
  '      named[i].value.accept(visitor) if false' -- typecheck_at_expected bodies_named_type_args.iyi || status=1
body_prove prove_mutation "a generic with named arguments that is not a NamedTuple is refused with hosted sentence" "$REPO/src/compiler/semantic/type_nodes.iyi" \
  'can only use named arguments with NamedTuple' \
  'only a NamedTuple takes named arguments' -- typecheck_at_expected bodies_named_type_args_array.iyi || status=1
body_prove prove_mutation "a constant is no type for a NamedTuple member" "$REPO/src/compiler/semantic/type_nodes.iyi" \
  '      if visitor.names_constant?(arg)' \
  '      if false' -- typecheck_at_expected bodies_named_type_args_const.iyi || status=1
body_prove prove_mutation "a constant written as a generics name is no type" "$REPO/src/compiler/semantic/type_nodes.iyi" \
  '  if visitor.names_constant?(node.name)' \
  '  if false' -- typecheck_at_expected bodies_type_arg_const_name.iyi || status=1
body_prove prove_mutation "the abstract roots cannot be stored in a type argument" "$REPO/src/compiler/semantic/top_level.iyi" \
  '["Object", "Reference", "Value", "Number"' \
  '["Object", "Value", "Number"' -- typecheck_at_expected bodies_type_arg_object.iyi || status=1
body_prove prove_mutation "a type argument written Number is refused as hosted refuses it" "$REPO/src/compiler/semantic/top_level.iyi" \
  '"Value", "Number", "Int"' \
  '"Value", "Int"' -- typecheck_at_expected bodies_type_arg_object_plain.iyi || status=1
body_prove prove_mutation "a splatted variable of an unbound generic is written with its star" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    printed = @type_vars.map_with_index { |var, i| i == @splat_index ? "*#{var}" : var }
    "#{base_full_name}(#{printed.join(", ")})"
  end

  # A union of a value tested against the generic writes it' \
  '    printed = @type_vars
    "#{base_full_name}(#{printed.join(", ")})"
  end

  # A union of a value tested against the generic writes it' -- typecheck_at_expected bodies_type_arg_unbound.iyi || status=1
body_prove prove_mutation "an underscore is refused as a type argument" "$MAIN_VISITOR" \
  '    return refuse(node, "can'"'"'t use underscore as generic type argument") if @in_type_args > 0' \
  '    return false if @in_type_args > 0' -- typecheck_at_expected bodies_type_arg_underscore.iyi || status=1
body_prove prove_mutation "a quoted name is a key of a NamedTuple type" "$REPO/src/compiler/syntax/parser.iyi" \
  '    if named_tuple_start? || string_literal_start?
      named_args = parse_named_type_args(TokenKind::OP_RPAREN)' \
  '    if named_tuple_start?
      named_args = parse_named_type_args(TokenKind::OP_RPAREN)' -- typecheck_at_expected bodies_named_type_args.iyi || status=1
body_prove prove_mutation "an underscore in a restriction takes no type" "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    return RestrictResult.matched(arg_type) if node.is_a?(Underscore)' \
  '' -- typecheck_at_expected bodies_named_type_args_restrictions.iyi || status=1
body_prove prove_mutation "a NamedTuple restriction is read name by name before it is looked up" "$REPO/src/compiler/semantic/match.iyi" \
  'mentions?(written.as(ASTNode), match_free) || arg_type.is_a?(UnionMetaclassType))' \
  'mentions?(written.as(ASTNode), match_free) || arg_type.is_a?(UnionMetaclassType) || ArgRestriction.writes_named_tuple?(written.as(ASTNode)))' -- typecheck_at_expected bodies_named_type_args_restrictions.iyi || status=1
body_prove prove_mutation "a free variable written in a NamedTuple restriction is bound from the argument" "$REPO/src/compiler/semantic/restrictions.iyi" \
  '        return false if !FreeBindings.bind(entry.value, tuple.name_type(entry.name).as(Type), free, bound, ts, scope)' \
  '        return false if !FreeBindings.bind(entry.value, tuple.name_type(named.as(Array(NamedArgument))[0].name).as(Type), free, bound, ts, scope)' -- typecheck_at_expected bodies_named_type_args_restrictions.iyi || status=1
body_prove prove_mutation "two overloads whose NamedTuple restrictions differ are both kept" "$REPO/src/compiler/semantic/top_level.iyi" \
  '          return true if first_free || second_free' \
  '          return true' -- typecheck_at_expected bodies_named_type_args_restrictions.iyi || status=1
body_prove prove_mutation "a cast to Object is refused as hosted refuses it" "$REPO/src/compiler/semantic/type_nodes.iyi" \
  '  return "can'"'"'t cast to Object yet" if id == program.types["Object"].object_id' \
  '  return "can'"'"'t cast to Object yet" if false' -- typecheck_at_expected bodies_cast_object.iyi || status=1
body_prove prove_mutation "a nilable cast to Reference is refused as hosted refuses it" "$REPO/src/compiler/semantic/type_nodes.iyi" \
  '  if refusal = cast_target_refusal(visitor.program, to_type)
    return visitor.refuse(node, refusal)
  end
  object_type = visitor.child_type(node.obj)
  filtered = cast_filtered(visitor, object_type, to_type, false)' \
  '  object_type = visitor.child_type(node.obj)
  filtered = cast_filtered(visitor, object_type, to_type, false)' -- typecheck_at_expected bodies_cast_class_nilable.iyi || status=1
body_prove prove_mutation "an alias of Class.class is stored" "$REPO/src/compiler/types/lookup.iyi" \
  '      if found && found.as(Type).is_a?(AliasType) && found.as(Type).as(AliasType).value.is_a?(Metaclass)' \
  '      if false' -- typecheck_at_expected bodies_alias_class_class.iyi || status=1
body_prove prove_mutation "NamedTuple restrictions are ordered by their members, not by how they are written" "$REPO/src/compiler/semantic/top_level.iyi" \
  '            return false unless restriction_of?(entry.value, match.as(NamedArgument).value, owner, first_vars, second_vars)' \
  '            return false unless true' -- typecheck_at_expected bodies_named_tuple_overload_order.iyi || status=1
body_prove prove_mutation "a generic owner's type variable written in a NamedTuple restriction leaves the order as written" "$REPO/src/compiler/semantic/top_level.iyi" \
  '              return false unless entry.value.to_s == match.as(NamedArgument).value.to_s' \
  '              return false if false' -- typecheck_at_expected bodies_named_tuple_overload_order.iyi || status=1
body_prove prove_mutation "two NamedTuple overloads whose member is an abstract root are refused as hosted refuses them" "$REPO/src/compiler/semantic/top_level.iyi" \
  '          return "can'"'"'t use #{type.as(Type).full_name} as a generic type argument yet, use a more specific type"' \
  '          return nil' -- typecheck_at_expected bodies_named_tuple_overload_abstract.iyi || status=1
body_prove prove_mutation "NamedTuple restrictions are compared member by member under the same key" "$REPO/src/compiler/semantic/top_level.iyi" \
  '            match = theirs.as(Array(NamedArgument)).find { |candidate| candidate.name == entry.name }' \
  '            match = theirs.as(Array(NamedArgument)).find { |candidate| candidate.name == candidate.name }' -- typecheck_at_expected bodies_named_tuple_overload_order.iyi || status=1
body_prove prove_mutation "a def with a free variable is tried with each argument first" "$REPO/src/compiler/semantic/match.iyi" \
  '    while rotation < count' \
  '    while rotation < 1' -- typecheck_at_expected bodies_free_name_cast.iyi || status=1
body_prove prove_mutation "a later argument is a cast of the type a bare free name is bound to" "$REPO/src/compiler/semantic/match.iyi" \
  '        return existing if node && NumericAutocast.accepts?(node.as(ASTNode), type, existing.as(Type))' \
  '        return nil' -- typecheck_at_expected bodies_free_name_cast.iyi || status=1
body_prove prove_mutation "a call with named arguments only casts them to the type a free name is bound to" "$REPO/src/compiler/semantic/match.iyi" \
  '    count = 1 if count == 0 && signature.named_args' \
  '    count = 0 if count == 0 && signature.named_args' -- typecheck_at_expected bodies_free_name_cast.iyi || status=1
body_prove prove_mutation "a union alternative that names a free variable takes a cast of it" "$REPO/src/compiler/semantic/match.iyi" \
  '      return partial[0]' \
  '      return nil' -- typecheck_at_expected bodies_free_name_cast.iyi || status=1
body_prove prove_mutation "a literal's casts are recorded as hosted records them once a match needed the retry" "$MAIN_VISITOR" \
  '    return arm_cast_ambiguity(matches, args, named_nodes) if cast' \
  '    return arm_cast_ambiguity(matches, args, named_nodes) if false' -- typecheck_at_expected bodies_free_name_cast_union.iyi || status=1
body_prove prove_mutation "a named argument's casts are recorded as a positional one's are" "$MAIN_VISITOR" \
  '    while i < args.size + named_nodes.size' \
  '    while i < args.size' -- typecheck_at_expected bodies_free_name_cast_ambiguous_named.iyi || status=1
body_prove prove_mutation "a free variable the literal's own type binds records no cast" "$MAIN_VISITOR" \
  '              next if names_free' \
  '              next if false' -- typecheck_at_expected bodies_free_name_cast_ambiguous_exact.iyi || status=1
body_prove prove_mutation "a union written in parentheses offers the literal to its alternatives" "$REPO/src/compiler/semantic/match.iyi" \
  '        CallMatch.union_alternatives(alternative.as(Union), into)' \
  '        into << alternative' -- typecheck_at_expected bodies_free_name_cast_union.iyi || status=1
body_prove prove_mutation "a union written in parentheses beside a free name holds its members" "$REPO/src/compiler/semantic/restrictions.iyi" \
  '      return alternative.as(Union).types.any? { |inner| FreeBindings.writes?(inner, member, ts, scope) }' \
  '      return false' -- typecheck_at_expected bodies_free_name_cast_union.iyi || status=1
body_prove prove_mutation "an abstract type written beside a free name takes its subtypes" "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    member.subtype_of?(allowed) || !ts.restrict(member, allowed).nil?' \
  '    false' -- typecheck_at_expected bodies_free_name_cast_union.iyi || status=1
body_prove prove_mutation "a literal cast to one alternative of a union is recorded as a cast" "$REPO/src/compiler/semantic/match.iyi" \
  '    made.cast = true if union_cast' \
  '    made.cast = true if false' -- typecheck_at_expected bodies_free_name_cast_union.iyi || status=1
body_prove prove_mutation "a literal that fits one alternative of a union of numbers takes it" "$REPO/src/compiler/semantic/match.iyi" \
  '    return LiteralCast.new(partial[0], true) if partial.size == 1' \
  '    return LiteralCast.new(partial[0], true) if false' -- typecheck_at_expected bodies_free_name_cast_union.iyi || status=1
body_prove prove_mutation "a literal that two alternatives of a retried union take is an ambiguous call" "$REPO/src/compiler/semantic/match.iyi" \
  '      if partial.size > 1 && ambiguous.empty?' \
  '      if false' -- typecheck_at_expected bodies_free_name_cast_ambiguous.iyi || status=1
body_prove prove_mutation "a literal that two written alternatives of a union take is an ambiguous call" "$REPO/src/compiler/semantic/match.iyi" \
  '    LiteralCast.new(allowed, false, ErrorSites.looked_up(node, NumericAutocast.ambiguity(node.to_s, CallMatch.in_written_order(written, partial))))' \
  '    LiteralCast.new(nil)' -- typecheck_at_expected bodies_free_name_cast_ambiguous_written.iyi || status=1
body_prove prove_mutation "a union that writes only bound variables binds nothing, so a literal that two of its alternatives take is an ambiguous call" "$REPO/src/compiler/semantic/match.iyi" \
  '    names_left = !restriction.is_a?(Union) || free.any? { |name| !bound.has_key?(name) && FreeBindings.mentions?(restriction, [name]) }' \
  '    names_left = true' -- typecheck_at_expected bodies_free_name_cast_ambiguous_closed.iyi || status=1
body_prove prove_mutation "a literal is cast to the alternative of a union of bound variables it fits, not left to the rotation that binds from it" "$REPO/src/compiler/semantic/match.iyi" \
  '    names_left = !restriction.is_a?(Union) || free.any? { |name| !bound.has_key?(name) && FreeBindings.mentions?(restriction, [name]) }' \
  '    names_left = true' -- typecheck_at_expected bodies_free_name_cast_closed.iyi || status=1
body_prove prove_mutation "an argument whose own type fits an alternative of a union of bound variables takes it as it is" "$REPO/src/compiler/semantic/match.iyi" \
  '      return type if fits' \
  '      return nil if fits' -- typecheck_at_expected bodies_free_name_cast_closed.iyi || status=1
body_prove prove_mutation "an instance is keyed by the types the match gave a cast argument" "$MAIN_VISITOR" \
  '      if cast.full_name != name && ((NumericAutocast.numeric?(type) && NumericAutocast.numeric?(cast)) || (cast.is_a?(EnumType) && type.full_name == "Symbol"))' \
  '      if cast.full_name != name && (false || (cast.is_a?(EnumType) && type.full_name == "Symbol"))' -- typecheck_at_expected bodies_free_name_cast.iyi || status=1
bodies_verdict
