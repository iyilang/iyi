#!/usr/bin/env bash
# Body typing, S1d, the second half of the gate: the body checks and mutation proofs
# from "a refused body with declared return is cached" on.
# bench/selfhost_bodies_1_exercise.sh checks every fixture
# (bench/fixtures/sem_bodies_*.iyi) against its floor (bench/selfhost_bodies.floor)
# and makes the checks and proofs before these. The two are one gate cut in two for
# time (bench/lib/selfhost_bodies.sh says why and holds what they share). A fixture is
# analysed by the hosted compiler's oracle and by the port's typed dump, both built by
# the shared part; this half reads the floors and never writes them.
#
#   bash bench/selfhost_bodies_2_exercise.sh
#
# Exit status 0 when every check and proof holds, 1 otherwise.
set -u
set -o pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/selfhost_bodies.sh" || exit 1


echo
echo "== 4. Mutation proofs: a patch to the port's body typing must drop a fixture below its floor"
# A nilable property setter is typed as the assigned value (hosted type_assign
# binds the Assign to the value, main_visitor.cr 1037-1038). Returns 0 only
# when that fixture's typed dump is identical to the hosted oracle.
setter_typed_as_value() {
  if ! "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/setter_mut_build.log" 2>&1; then
    body_build_failed "$WORK/setter_mut_build.log"
    return $?
  fi
  fx="$REPO/bench/fixtures/sem_bodies_setter_value.iyi"
  "$ORACLE" "$(native_path "$fx")" > "$WORK/setter_mut.hosted" 2>"$WORK/body_mut_run.err" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fx")" "$REPO_NATIVE/src" > "$WORK/setter_mut.port" 2>"$WORK/body_mut_run.err" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  diff -q "$WORK/setter_mut.hosted" "$WORK/setter_mut.port" >/dev/null
}
body_prove prove_mutation_all "a refused body with declared return is cached" "$MAIN_VISITOR" \
  "remember_def_instance(cache_key, target_def," \
  "nil # " -- bodies_at_floor || status=1
body_prove prove_mutation "a generic pointer restriction is not bound from the receiver" "$REPO/src/compiler/semantic/restrictions.iyi" \
  "            arg = ArgRestriction.lookup_bound(ts, scope, arg_node, owner)" \
  "            arg = ArgRestriction.lookup_bound(ts, scope, arg_node, owner)
            arg = LookupError.new(\"unbound\") if arg.is_a?(Type)" -- bodies_at_floor || status=1
body_prove prove_mutation "a splat call is not resolved by the calls lookup" "$REPO/src/compiler/semantic/match.iyi" \
  "    splat = definition.splat_index" \
  "    splat = definition.splat_index
    return MatchAttempt.none unless splat.nil?" -- bodies_at_floor || status=1
body_prove prove_mutation "a union restriction is not instantiated from its members" "$REPO/src/compiler/semantic/restrictions.iyi" \
  "      return ArgRestriction.lookup_union(ts, scope, node.as(Union), owner)" \
  "      return LookupError.new(\"unbound union\")" -- bodies_at_floor || status=1
body_prove prove_mutation "pointer_set types the assigned value" "$MAIN_VISITOR" \
  "set_type(node, pst)" \
  "set_type(node, @program.nil_type)" -- bodies_at_floor || status=1
body_prove prove_mutation "a Nil return annotation discards the body value" "$MAIN_VISITOR" \
  "    contract.nil_type? || resolved.subtype_of?(contract) || proc_contract?(resolved, contract)" \
  "    resolved.subtype_of?(contract) || proc_contract?(resolved, contract)" -- bodies_at_floor || status=1
body_prove prove_mutation "a non-returning body gives a Nil-declared def NoReturn" "$MAIN_VISITOR" \
  "if bt.is_a?(NoReturnType) && !error_contract?(declared_ret)" \
  "if false" -- bodies_at_floor || status=1
body_prove prove_mutation "an error contract survives a non-returning body" "$MAIN_VISITOR" \
  "if bt.is_a?(NoReturnType) && !error_contract?(declared_ret)" \
  "if bt.is_a?(NoReturnType)" -- bodies_at_floor || status=1

body_prove prove_mutation "metaclass owner binds its instance parameters" "$MAIN_VISITOR" \
  "    if instance = receiver_instance(owner)
      found = ArgRestriction.lookup_bound(type_node_system(@program), @current_type, node, instance)" \
  "    if instance = receiver_instance(owner)
      found = ArgRestriction.lookup_bound(type_node_system(@program), @current_type, node, owner)" -- bodies_at_floor || status=1
body_prove prove_mutation "typeof inside type arguments yields the instance type" "$REPO/src/compiler/semantic/type_nodes.iyi" \
  "  if depth > 0" \
  "  if false" -- bodies_at_floor || status=1
body_prove prove_mutation "enum members have the enum type" "$MAIN_VISITOR" \
  "        set_type(node, enum_type)" \
  "        set_type(node, @program.int32_type)" -- bodies_at_floor || status=1
generic_union_matches_hosted() {
  if ! "$IYI" build -o "$WORK_NATIVE/union_calls$EXE" "$REPO_NATIVE/bench/selfhost_semantic_calls_exercise.iyi" > "$WORK/union_calls_build.log" 2>&1; then
    body_build_failed "$WORK/union_calls_build.log"
    return $?
  fi
  "$WORK/union_calls$EXE" "$REPO_NATIVE/bench/fixtures/semcall_match_union_generic.iyi" > "$WORK/union_calls.port" 2>&1 || { cat "$WORK/union_calls.port" >&9; return 2; }
  diff -q "$WORK/union_calls.hosted" "$WORK/union_calls.port" >/dev/null
}
CRYSTAL_PATH="$REPO_NATIVE/src" "$CRYSTAL" build -Di_know_what_im_doing -o "$WORK_NATIVE/union_calls_oracle$EXE" "$REPO_NATIVE/bench/selfhost_semantic_calls_oracle.cr" > "$WORK/union_calls_oracle_build.log" 2>&1 || { cat "$WORK/union_calls_oracle_build.log"; exit 1; }
"$WORK/union_calls_oracle$EXE" "$REPO_NATIVE/bench/fixtures/semcall_match_union_generic.iyi" > "$WORK/union_calls.hosted" || exit 1
generic_union_matches_hosted || status=1
body_prove prove_mutation "a generic union member retains its arguments" "$REPO/src/compiler/semantic/restrictions.iyi" \
  "      member = ArgRestriction.lookup_bound(ts, scope, node.types[i], owner)" \
  "      member_node = node.types[i]
      member_node = member_node.as(Generic).name if member_node.is_a?(Generic)
      member = ArgRestriction.lookup_bound(ts, scope, member_node, owner)" -- generic_union_matches_hosted || status=1
type_lookup_at_expected() {
  if ! "$IYI" build -o "$WORK_NATIVE/type_lookup_probe$EXE" "$REPO_NATIVE/bench/selfhost_type_lookup_probe.iyi" > "$WORK/type_lookup_probe.build.log" 2>&1; then
    body_build_failed "$WORK/type_lookup_probe.build.log"
    return $?
  fi
  body_assertion_probe 'selfhost_type_lookup_probe\.iyi:(17|20)' \
    'written class must be virtual|static array lookup lost element or size' "$WORK/type_lookup_probe$EXE"
}
type_lookup_at_expected || status=1
body_prove prove_mutation "written class types are virtualized" "$MAIN_VISITOR" \
  "      return TypeQueries.virtual_type(quiet)" \
  "      return quiet" -- type_lookup_at_expected || status=1
body_prove prove_mutation "a call types its receiver before its arguments" "$MAIN_VISITOR" \
  "    rec_type : Type
    if obj = node.obj
      obj.accept(self)
      if ot = child_type(obj)
        rec_type = ot
      else
        # Total analysis still records independent argument nodes when the
        # receiver cannot be typed. The call itself remains unresolved.
        if @total || @speculation.depth > 0
          node.args.each do |arg|
            arg.accept(self)
          end
          if named = node.named_args
            named.each do |arg|
              arg.value.accept(self)
            end
          end
        end
        @needs_type_filters = saved_call_ntf
        @type_filters = nil
        return false
      end
    else
      rec_type = @scope || @current_type
    end
    return false unless expand_call_splats(node)
    node.args.each do |arg|
      arg.accept(self)
    end" \
  "    node.args.each do |arg|
      arg.accept(self)
    end
    rec_type : Type
    if obj = node.obj
      obj.accept(self)
      if ot = child_type(obj)
        rec_type = ot
      else
        # Total analysis still records independent argument nodes when the
        # receiver cannot be typed. The call itself remains unresolved.
        if @total || @speculation.depth > 0
          node.args.each do |arg|
            arg.accept(self)
          end
          if named = node.named_args
            named.each do |arg|
              arg.value.accept(self)
            end
          end
        end
        @needs_type_filters = saved_call_ntf
        @type_filters = nil
        return false
      end
    else
      rec_type = @scope || @current_type
    end
    return false unless expand_call_splats(node)" -- bodies_at_floor || status=1
body_prove prove_mutation "a proc literal inherits its enclosing scope" "$MAIN_VISITOR" \
  "    inner.scope = @scope" \
  "    inner.scope = @program" -- bodies_at_floor || status=1
body_prove prove_mutation "unit definitions resolve in their lexical scope" "$MAIN_VISITOR" \
  "      if mod.iyi_unit" \
  "      if false" -- bodies_at_floor || status=1
body_prove prove_mutation "splat arguments bind a tuple" "$REPO/src/compiler/semantic/default_arguments.iyi" \
  "body << Assign.new(Var.new(splat.name).at(splat), TupleLiteral.new(elements).at(splat)).at(splat)" \
  "body << Assign.new(Var.new(splat.name).at(splat), TupleLiteral.new([] of ASTNode).at(splat)).at(splat)" -- bodies_at_floor || status=1
body_prove prove_mutation "Assign typed as its target" "$MAIN_VISITOR" \
  "        set_type(node, val_type)
      elsif target_type.is_a?(GenericClassInstanceType)" \
  "        set_type(node, ivar.type)
      elsif target_type.is_a?(GenericClassInstanceType)" -- setter_typed_as_value || status=1

# Assignment conditions carry the value's filters onto the assigned local.
flow_assign_at_floor() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return 2; }
  local fixture="$REPO/bench/fixtures/sem_bodies_flow_assign.iyi"
  "$ORACLE" "$(native_path "$fixture")" > "$WORK/flow_o.txt" 2>"$WORK/body_mut_run.err" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" > "$WORK/flow_p.txt" 2>"$WORK/body_mut_run.err" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  sort "$WORK/flow_o.txt" > "$WORK/flow_o.sorted"
  sort "$WORK/flow_p.txt" > "$WORK/flow_p.sorted"
  local matched floor
  matched=$(comm -12 "$WORK/flow_o.sorted" "$WORK/flow_p.sorted" | wc -l | tr -d ' ')
  floor=$(awk '$1 == "bench/fixtures/sem_bodies_flow_assign.iyi" { print $2 }' "$FLOOR_FILE")
  [ "$matched" -ge "${floor:-0}" ]
}
body_prove prove_mutation "assignment condition narrows its target" "$MAIN_VISITOR" \
  "@type_filters = TypeFilters.assign_var(value_type_filters, v.name)" \
  "@type_filters = value_type_filters" -- flow_assign_at_floor || status=1

# A written ensure is refused with the iyi prelude; the handler mechanism is
# compared against the hosted compiler without that prelude.
ensure_at_floor() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return 2; }
  local fixture="$REPO/bench/fixtures/sem_bodies_ensure.iyi"
  cp "$fixture" "$WORK/ensure.cr"
  "$ORACLE" --bare "$WORK_NATIVE/ensure.cr" > "$WORK/ensure_o.txt" 2>"$WORK/body_mut_run.err" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" > "$WORK/ensure_p.txt" 2>"$WORK/body_mut_run.err" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  sort "$WORK/ensure_o.txt" > "$WORK/ensure_o.sorted"
  sort "$WORK/ensure_p.txt" > "$WORK/ensure_p.sorted"
  local matched floor
  matched=$(comm -12 "$WORK/ensure_o.sorted" "$WORK/ensure_p.sorted" | wc -l | tr -d ' ')
  floor=$(awk '$1 == "bench/fixtures/sem_bodies_ensure.iyi" { print $2 }' "$FLOOR_FILE")
  [ "$matched" -ge "${floor:-0}" ]
}
body_prove prove_mutation "ensure assignments reach following code" "$MAIN_VISITOR" \
  "          @vars[name] = type" \
  "          nil" -- ensure_at_floor || status=1

# The oracle and port both normalize this fixture with the iyi prelude mode.
defer_at_floor() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return 2; }
  local fixture="$REPO/bench/fixtures/sem_bodies_defer.iyi"
  "$ORACLE" "$(native_path "$fixture")" > "$WORK/defer_o.txt" 2>"$WORK/body_mut_run.err" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" --iyi-defer "$(native_path "$fixture")" "$REPO_NATIVE/src" > "$WORK/defer_p.txt" 2>"$WORK/body_mut_run.err" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  sort "$WORK/defer_o.txt" > "$WORK/defer_o.sorted"
  sort "$WORK/defer_p.txt" > "$WORK/defer_p.sorted"
  local matched floor
  matched=$(comm -12 "$WORK/defer_o.sorted" "$WORK/defer_p.sorted" | wc -l | tr -d ' ')
  floor=$(awk '$1 == "bench/fixtures/sem_bodies_defer.iyi" { print $2 }' "$FLOOR_FILE")
  [ "$matched" -ge "${floor:-0}" ]
}
body_prove prove_mutation "defer cleanup is typed" "$MAIN_VISITOR" \
  "      cleanup.accept(self)" \
  "      nil" -- defer_at_floor || status=1

ensure_refusal_check() {
  "$IYI" build -o "$WORK_NATIVE/ensure_refusal$EXE" "$REPO_NATIVE/bench/selfhost_ensure_refusal.iyi" > "$WORK/ensure_refusal_build.log" 2>&1 || { body_build_failed "$WORK/ensure_refusal_build.log"; return 2; }
  body_assertion_probe 'selfhost_ensure_refusal\.iyi:21' 'missing refusal: iyi has no `ensure`' "$WORK/ensure_refusal$EXE"
}
echo "== 4c. Written ensure refusal and nested-loop exits"
ensure_refusal_check || status=1
body_prove prove_mutation "written ensure is refused under the prelude" "$MAIN_VISITOR" \
  "if @program.iyi_prelude? && !node.iyi_defer?" \
  "if false" -- ensure_refusal_check || status=1

# The return targets its instantiated def (hosted main_visitor.cr 2096).
ensure_targets_check() {
  "$IYI" build -o "$WORK_NATIVE/ensure_targets$EXE" "$REPO_NATIVE/bench/selfhost_ensure_targets.iyi" > "$WORK/ensure_targets_build.log" 2>&1 || { body_build_failed "$WORK/ensure_targets_build.log"; return 2; }
  body_assertion_probe 'selfhost_ensure_targets\.iyi:(17|99|114|130|131)' \
    'return targets a different def|return targets: .*|jump targets: .*|captured block target: .*|captured next targets another def' "$WORK/ensure_targets$EXE"
}
echo "== 4d. Return target identity"
ensure_targets_check || status=1
body_prove prove_mutation "return identifies its typed def" "$MAIN_VISITOR" \
  "    node.target = @current_def" \
  "    node.target = nil" -- ensure_targets_check || status=1
body_prove prove_mutation "break identifies its block call" "$MAIN_VISITOR" \
  "      node.target = @jump_block_calls[block]?" \
  "      node.target = nil" -- ensure_targets_check || status=1
body_prove prove_mutation "next identifies its block" "$MAIN_VISITOR" \
  "      node.target = block" \
  "      node.target = nil" -- ensure_targets_check || status=1
body_prove prove_mutation "captured next identifies its proc def" "$MAIN_VISITOR" \
  "                @jump_proc = literal_def" \
  "                @jump_proc = nil" -- ensure_targets_check || status=1

echo
echo "== 4b. A name no module defines is never typed in another module's def body (port only)"
leak_typed=$("$TYPED" "$REPO_NATIVE/bench/fixtures/bodies_scope_leak_b.iyi" "$REPO_NATIVE/src" 2>/dev/null | awk '$1 ~ /^5:/' | wc -l | tr -d ' ')
if [ "${leak_typed:-1}" -eq 0 ]; then
  echo "  refused: bodies_scope_leak_b.iyi line 5 (scope_value_nowhere) is untyped"
else
  echo "  NOT REFUSED: bodies_scope_leak_b.iyi line 5 has $leak_typed typed node(s)"
  status=1
fi

echo
echo "== 4c. A macro site in a def body sees the receiver's type parameters and the def's free variables"
# Rebuilds the typed dump from the patched source and checks the macro-bindings fixture alone.
macro_bindings_at_floor() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return $?; }
  fixture="$REPO/bench/fixtures/sem_bodies_macro_bindings.iyi"
  rel="bench/fixtures/sem_bodies_macro_bindings.iyi"
  "$ORACLE" "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mp.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  matched=$(comm -12 "$WORK/mo.txt" "$WORK/mp.txt" | wc -l | tr -d ' ')
  floor=$(awk -v r="$rel" '$1 == r { print $2 }' "$FLOOR_FILE" 2>/dev/null)
  [ -n "${floor:-}" ] || return 1
  [ "$matched" -ge "$floor" ]
}
body_prove prove_mutation "a macro site in a def body does not see the receiver's type parameters" "$MAIN_VISITOR" \
  "    MacroBindings.of(@scope, free)" \
  "    MacroBindings.of(nil, free)" -- macro_bindings_at_floor || status=1
body_prove prove_mutation_all "a macro site in a def body does not see the def's free variables" "$MAIN_VISITOR" \
  "@def_free_types[target_def] = free_types unless free_types.empty?" \
  "        nil" -- macro_bindings_at_floor || status=1
echo
echo "== 4d. A macro site in an enum method sees its constants"
macro_enum_facts_at_floor() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return 2; }
  fixture="$REPO/bench/fixtures/sem_bodies_macro_enum_facts.iyi"
  "$ORACLE" "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/eo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/ep.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  matched=$(comm -12 "$WORK/eo.txt" "$WORK/ep.txt" | wc -l | tr -d ' ')
  [ "$matched" -ge 6 ]
}
body_prove prove_mutation_all "enum macro facts are not passed to the body splice" "$MAIN_VISITOR" \
  "MacroBindings.facts(@scope)" \
  "nil" -- macro_enum_facts_at_floor || status=1
macro_ivars_at_floor() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return 2; }
  fixture="$REPO/bench/fixtures/sem_bodies_macro_ivars.iyi"
  "$ORACLE" "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/eo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/ep.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  matched=$(comm -12 "$WORK/eo.txt" "$WORK/ep.txt" | wc -l | tr -d ' ')
  [ "$matched" -ge 10 ]
}
body_prove prove_mutation "instance variable facts are not passed to the body splice" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
  "      facts.instance_vars_known = true
      owner.as(ModuleType).all_instance_vars.each" \
  "      facts.instance_vars_known = false
      owner.as(ModuleType).all_instance_vars.each" -- macro_ivars_at_floor || status=1
macro_annotations_at_floor() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return 2; }
  fixture="$REPO/bench/fixtures/sem_bodies_macro_annotations.iyi"
  "$ORACLE" "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/eo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/ep.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  matched=$(comm -12 "$WORK/eo.txt" "$WORK/ep.txt" | wc -l | tr -d ' ')
  [ "$matched" -ge 12 ]
}
body_prove prove_mutation "enum annotations are not supplied to macro sites" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
  "facts.annotations_known = true" \
  "facts.annotations_known = false" -- macro_annotations_at_floor || status=1
macro_value_at_floor() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return 2; }
  fixture="$REPO/bench/fixtures/sem_bodies_macro_value.iyi"
  "$ORACLE" "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/eo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/ep.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  matched=$(comm -12 "$WORK/eo.txt" "$WORK/ep.txt" | wc -l | tr -d ' ')
  [ "$matched" -ge 9 ]
}
body_prove prove_mutation "a value-position macro expansion is not typed" "$MAIN_VISITOR" \
  "    expanded.accept(self)
    if et = child_type(expanded)
      set_type(node, et)
    end
    false
  end

  def visit(node : MacroFor)" \
  "    nil
    if et = child_type(expanded)
      set_type(node, et)
    end
    false
  end

  def visit(node : MacroFor)" -- macro_value_at_floor || status=1
macro_empty_at_floor() {
  if ! "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1; then
    body_build_failed "$WORK/mut_build.log"
    return $?
  fi
  fixture="$REPO/bench/fixtures/sem_bodies_macro_empty.iyi"
  "$ORACLE" "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/eo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/ep.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  matched=$(comm -12 "$WORK/eo.txt" "$WORK/ep.txt" | wc -l | tr -d ' ')
  [ "$matched" -ge 18 ]
}
body_prove prove_mutation "an empty def-body macro is dropped, so the preceding expression types the def" "$REPO/src/compiler/semantic/inline_macros.iyi" \
  "        out << n if keep_empty" \
  "        nil" -- macro_empty_at_floor || status=1
macro_uninitialized_at_floor() {
  "$IYI" build -o "$WORK_NATIVE/macro_uninitialized$EXE" "$REPO_NATIVE/bench/selfhost_macro_uninitialized_exercise.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return 2; }
  local rc=0
  "$WORK/macro_uninitialized$EXE" "$REPO_NATIVE/bench/fixtures/sem_bodies_macro_uninitialized.iyi" >"$WORK/macro_uninitialized.log" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] && return 0
  if [ "$rc" -eq 1 ] && grep -Fxq 'later expansion did not parse the uninitialized local as a variable' "$WORK/macro_uninitialized.log"; then return 1; fi
  cat "$WORK/macro_uninitialized.log" >&9
  return 2
}
macro_uninitialized_at_floor || status=1
body_prove prove_mutation "uninitialized locals are unavailable to later macro sites" "$REPO/src/compiler/semantic/inline_macros.iyi" \
  "  def visit(node : UninitializedVar) : Bool
    add_name(node.var)" \
  "  def visit(node : UninitializedVar) : Bool
    nil" -- macro_uninitialized_at_floor || status=1
free_types_at_floor() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return $?; }
  fixture="$REPO/bench/fixtures/sem_bodies_free_types.iyi"
  "$ORACLE" "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mp.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  matched=$(comm -12 "$WORK/mo.txt" "$WORK/mp.txt" | wc -l | tr -d ' ')
  floor=$(awk '$1 == "bench/fixtures/sem_bodies_free_types.iyi" { print $2 }' "$FLOOR_FILE")
  [ -n "$floor" ] && [ "$matched" -ge "$floor" ]
}
body_prove prove_mutation "a callee's free types are unavailable to body and return lookup" "$MAIN_VISITOR" \
  "      if bound = @def_free_types[cd]?
        found = ArgRestriction.lookup_free(type_node_system(@program), @current_type, node, owner, bound)" \
  "      if bound = @def_free_types[cd]?
        found = LookupError.new(\"unbound\")" -- free_types_at_floor || status=1
block_free_output_at_floor() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return $?; }
  for name in sem_bodies_block_free_output sem_bodies_block_free_body; do
    fixture="$REPO/bench/fixtures/$name.iyi"
    "$ORACLE" "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
    "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mp.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
    matched=$(comm -12 "$WORK/mo.txt" "$WORK/mp.txt" | wc -l | tr -d ' ')
    floor=$(awk -v r="bench/fixtures/$name.iyi" '$1 == r { print $2 }' "$FLOOR_FILE")
    { [ -n "$floor" ] && [ "$matched" -ge "$floor" ]; } || return 1
  done
}
body_prove prove_mutation "a yielded block's output binds its callee's free variable before the body" "$MAIN_VISITOR" \
  "@def_free_types[target_def] = output_bound unless output_bound.empty?" \
  "nil" -- block_free_output_at_floor || status=1
captured_free_output_at_floor() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return $?; }
  fixture="$REPO/bench/fixtures/sem_bodies_capture_free_output.iyi"
  "$ORACLE" "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mp.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  matched=$(comm -12 "$WORK/mo.txt" "$WORK/mp.txt" | wc -l | tr -d ' ')
  floor=$(awk '$1 == "bench/fixtures/sem_bodies_capture_free_output.iyi" { print $2 }' "$FLOOR_FILE")
  [ -n "$floor" ] && [ "$matched" -ge "$floor" ]
}
body_prove prove_mutation "captured block output binds its callee's free variable" "$MAIN_VISITOR" \
  "                      if FreeBindings.bind(output, bt, free_names, bound)
                        @def_free_types[target_def] = bound unless bound.empty?" \
  "                      if FreeBindings.bind(output, bt, free_names, bound)
                        nil" -- captured_free_output_at_floor || status=1
captured_wildcard_at_expected() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return $?; }
  fixture="$REPO/bench/fixtures/bodies_capture_wildcard.iyi"
  "$ORACLE" "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mp.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  diff -q "$WORK/mo.txt" "$WORK/mp.txt" >/dev/null
}
captured_wildcard_at_expected || status=1
body_prove prove_mutation "captured wildcard block has its hosted NoReturn type" "$MAIN_VISITOR" \
  "                    # Block NoReturn, while the Proc keeps its body's type.
                    set_type(blk, @program.no_return_type)" \
  "                    # Block NoReturn, while the Proc keeps its body's type.
                    nil" -- captured_wildcard_at_expected || status=1
generic_rebuild_at_floor() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return $?; }
  [ "${_PM_ARMED:-0}" != 1 ] || touch "$WORK/imported_generic_mutant_built"
  fixture="$REPO/bench/fixtures/sem_bodies_owner_typeof.iyi"
  "$ORACLE" "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mp.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  matched=$(comm -12 "$WORK/mo.txt" "$WORK/mp.txt" | wc -l | tr -d ' ')
  floor=$(awk '$1 == "bench/fixtures/sem_bodies_owner_typeof.iyi" { print $2 }' "$FLOOR_FILE")
  if [ "${_PM_ARMED:-0}" = 1 ]; then printf '%s of floor %s\n' "$matched" "$floor" > "$WORK/imported_generic_mutant_count"; fi
  [ -n "$floor" ] && [ "$matched" -ge "$floor" ]
}
rm -f "$WORK/imported_generic_mutant_built" "$WORK/imported_generic_mutant_count"
body_prove prove_mutation "a generic with typed arguments is rebuilt" "$REPO/src/compiler/semantic/type_nodes.iyi" \
  "  resolved = generic_of_typed_args(visitor, node)" \
  "  resolved = nil" -- generic_rebuild_at_floor || status=1
if [ "${MUTATION_SKIP:-0}" != 1 ] && [ ! -f "$WORK/imported_generic_mutant_built" ]; then
  echo "  FAIL: generic rebuild mutation did not build"
  status=1
fi
if [ -f "$WORK/imported_generic_mutant_count" ]; then
  echo "  generic rebuild mutant matched $(<"$WORK/imported_generic_mutant_count")"
fi
writer_type_at_floor() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return $?; }
  fixture="$REPO/bench/fixtures/sem_bodies_block_writer_type.iyi"
  "$ORACLE" "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mp.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  matched=$(comm -12 "$WORK/mo.txt" "$WORK/mp.txt" | wc -l | tr -d ' ')
  floor=$(awk '$1 == "bench/fixtures/sem_bodies_block_writer_type.iyi" { print $2 }' "$FLOOR_FILE")
  [ -n "$floor" ] && [ "$matched" -ge "$floor" ]
}
body_prove prove_mutation "block body uses the writer's current type" "$MAIN_VISITOR" \
  "        if writer_type = owner.writer_type
          @current_type = writer_type" \
  "        if writer_type = owner.writer_type
          nil" -- writer_type_at_floor || status=1
captured_input_at_floor() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return $?; }
  fixture="$REPO/bench/fixtures/sem_bodies_capture_none.iyi"
  "$ORACLE" "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mp.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  matched=$(comm -12 "$WORK/mo.txt" "$WORK/mp.txt" | wc -l | tr -d ' ')
  floor=$(awk '$1 == "bench/fixtures/sem_bodies_capture_none.iyi" { print $2 }' "$FLOOR_FILE")
  [ -n "$floor" ] && [ "$matched" -ge "$floor" ]
}
body_prove prove_mutation "captured block parameters use restriction inputs" "$MAIN_VISITOR" \
  "                    @vars[arg.name] = input_types[index]" \
  "                    @vars[arg.name] = @program.nil_type" -- captured_input_at_floor || status=1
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
untyped_call_arguments_safe() {
  if ! "$IYI" build -o "$WORK_NATIVE/untyped_call_tool$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/untyped_call_build.log" 2>&1; then
    body_build_failed "$WORK/untyped_call_build.log"
    return $?
  fi
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/untyped_call_tool$EXE"; then return 2; fi
  body_table_probe "$WORK/untyped_call_tool$EXE" "$REPO_NATIVE/bench/fixtures/sem_bodies_untyped_call_argument.iyi" untyped_call || return 2
  if [ -e "$WORK/untyped_call" ] || ! grep -Eq '^iyi-compile-native: lower: body typing recorded [1-9][0-9]* refusal\(s\); whole-program lowering is unavailable$' "$WORK/untyped_call.err"; then
    echo "INVALID PROOF: untyped-call probe did not refuse whole-program lowering" >&9
    cat "$WORK/untyped_call.log" "$WORK/untyped_call.err" >&9
    return 2
  fi
  if grep -q 'BUG:' "$WORK/untyped_call.log" "$WORK/untyped_call.err"; then
    echo "INVALID PROOF: untyped-call probe reported a compiler BUG" >&9
    return 2
  fi
  [ -f "$WORK/untyped_call.refusals" ] || { echo "INVALID PROOF: no untyped-call refusal table" >&9; return 2; }
  grep -Fq '[phase] bodies: pass' "$WORK/untyped_call.log" || return 1
  grep -Eq '^table: sem_bodies_untyped_call_argument refusal 4 owner=.* reason=an argument was not typed: fresh ' "$WORK/untyped_call.log" || return 1
  awk -F '\t' '
    $1 == "lowering" && $2 == "CensusDerived+#compute" && $4 ~ /^(body typing|depends on )/ { derived = 1 }
    $1 == "lowering" && $2 == "CensusLeaf#compute" && $4 ~ /^(body typing|depends on )/ { leaf = 1 }
    END { exit !(derived && leaf) }
  ' "$WORK/untyped_call.refusals"
}
if ! untyped_call_arguments_safe; then
  echo "  UNTYPED CALL: positional and named arguments must be refused without a bodies panic"
  status=1
fi
body_prove prove_mutation "an untyped positional argument stops before call matching" "$MAIN_VISITOR" \
  'return untyped(node, "an argument was not typed: #{arg}") if child_type(arg).nil?' \
  'set_type(arg, @program.nil_type) if child_type(arg).nil?' -- untyped_call_arguments_safe || status=1
body_prove prove_mutation "an untyped named argument stops before call matching" "$MAIN_VISITOR" \
  'return untyped(node, "an argument was not typed: #{arg.value}") if child_type(arg.value).nil?' \
  'set_type(arg.value, @program.nil_type) if child_type(arg.value).nil?' -- untyped_call_arguments_safe || status=1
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
  "      if free_types = FreeBindings.of_def(target_def, call_arg_types, type_node_system(@program))
        @def_free_types[target_def] = free_types unless free_types.empty?" \
  "      if free_types = FreeBindings.of_def(target_def, call_arg_types, type_node_system(@program))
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
  '"StaticArray(#{@element_type.devirtualize.arg_full_name}, #{@size_int})"' \
  '"StaticArray(#{@element_type.full_name}, #{@size_int})"' -- static_array_return_at_floor || status=1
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
  "        matching = rec_def.args[param_index(rec_def, named.name)]
        new_args << Arg.new(matching.name, nil, copy_node(matching.restriction), named.name)" \
  "        matching = rec_def.args[param_index(rec_def, named.name)]
        nil" -- bare_splat_bounds || status=1
body_prove prove_mutation "a splat expansion retains its call-site name" "$REPO/src/compiler/semantic/default_arguments.iyi" \
  '        new_name = "#{new_name}:#{named.name}"
        matching = rec_def.args[param_index(rec_def, named.name)]' \
  '        new_name = rec_def.name
        matching = rec_def.args[param_index(rec_def, named.name)]' -- bare_splat_bounds || status=1
body_prove prove_mutation "a bare splat rejects excess positionals" "$REPO/src/compiler/semantic/default_arguments.iyi" \
  "    if rec_def.args[index].name.empty? && given > index" \
  "    if false" -- bare_splat_bounds || status=1
body_prove prove_mutation "invalid or duplicate names are rejected" "$REPO/src/compiler/semantic/default_arguments.iyi" \
  "        if named_index < before || named_index == index || seen.includes?(named.name)" \
  "        if false" -- bare_splat_bounds || status=1
body_prove prove_mutation "a supplied named parameter is not defaulted" "$REPO/src/compiler/semantic/default_arguments.iyi" \
  "      if k != index && !named_given?(named_args, rec_def.args[k].external_name)" \
  "      if k != index" -- bare_splat_bounds || status=1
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
bodies_verdict
