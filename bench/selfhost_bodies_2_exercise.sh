#!/usr/bin/env bash
# Body typing, S1d, the second part of the gate: the body checks and mutation
# proofs from "a refused body with declared return is cached" through captured
# block parameters. Part 1 checks every fixture and owns the floors; part 3
# makes the remaining checks and proofs. Each part builds its own oracle and
# typed dump via bench/lib/selfhost_bodies.sh. This part only reads the floors.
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
  "            arg = ArgRestriction.lookup_bound(ts, scope, arg_node, owner, self_type)" \
  "            arg = ArgRestriction.lookup_bound(ts, scope, arg_node, owner, self_type)
            arg = LookupError.new(\"unbound\") if arg.is_a?(Type)" -- bodies_at_floor || status=1
body_prove prove_mutation "a splat call is not resolved by the calls lookup" "$REPO/src/compiler/semantic/match.iyi" \
  "    splat = definition.splat_index" \
  "    splat = definition.splat_index
    return MatchAttempt.none unless splat.nil?" -- bodies_at_floor || status=1
body_prove prove_mutation "a union restriction is not instantiated from its members" "$REPO/src/compiler/semantic/restrictions.iyi" \
  "      found = unmade || ArgRestriction.writes_unsized?(ts, scope, alternative, owner, self_type) ? nil : ArgRestriction.lookup_free(ts, scope, alternative, owner, bound, self_type)" \
  "      found = LookupError.new(\"unbound union\").as(Type | LookupError)" -- bodies_at_floor || status=1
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
      found = ArgRestriction.lookup_bound(type_node_system(@program), @current_type, node, nil)" -- bodies_at_floor || status=1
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
  "      member = ArgRestriction.lookup_bound(ts, scope, node.types[i], owner, self_type)" \
  "      member_node = node.types[i]
      member_node = member_node.as(Generic).name if member_node.is_a?(Generic)
      member = ArgRestriction.lookup_bound(ts, scope, member_node, owner, self_type)" -- generic_union_matches_hosted || status=1
type_lookup_at_expected || status=1
body_prove prove_mutation "written class types are virtualized" "$MAIN_VISITOR" \
  "      return TypeQueries.virtual_type(@program.remove_alias_if_simple(quiet))" \
  "      return quiet" -- type_lookup_at_expected || status=1
body_prove prove_mutation "a call types its receiver before its arguments" "$MAIN_VISITOR" \
  "    if obj = node.obj
      if tree_receiver
        node.args[0].accept(self)
        unless type_literal_tree(node, obj, child_type(node.args[0]))
          @needs_type_filters = saved_call_ntf
          @type_filters = nil
          return false
        end
      end
      obj.accept(self)
      @late_receiver = LateInstances.flow
      if ot = child_type(obj)
        # A value typed as a recursive alias is looked up as the union the alias stands for (hosted AliasType delegates
        # lookup_matches to its aliased type).
        rec_type = ot.is_a?(AliasType) ? @program.remove_alias(ot) : ot
        if !literal_tree.nil? && !tree_receiver && !type_literal_tree(node, node.args[0], ot)
          @needs_type_filters = saved_call_ntf
          @type_filters = nil
          return false
        end
      else
        # Total analysis still records independent argument nodes when the
        # receiver cannot be typed. The call itself remains unresolved.
        # So does an unreachable branch (hosted binds the arguments whatever the receiver is,
        # so \`t.v + 1.nope\` refuses \`1.nope\` though \`t\` was narrowed away).
        if @total || @speculation.depth > 0 || @dead_depth > 0
          node.args.each_with_index do |arg, index|
            arg.accept(self) unless tree_receiver && index == 0
          end
          if named = node.named_args
            named.each do |arg|
              arg.value.accept(self)
            end
          end
        end
        @untyped_reasons[node] = LEAF_CALL_REASON if leaf_call_below?(obj)
        # A pass that was typed again can have typed the call: a kept type would have it lowered on a receiver
        # that has none.
        @node_types.delete(node)
        @needs_type_filters = saved_call_ntf
        @type_filters = nil
        return false
      end
    else
      # Hosted prepare_call (main_visitor.cr:1680): \`@scope || current_type.metaclass\`, so a constant's
      # initializer (typed with no scope in its owner) calls the owner's class methods (\`A = blocks([...])\`).
      # \`::shout\` is the program's, whatever the scope has.
      rec_type = node.global ? @program : scope_self || (@current_type.is_a?(SemanticProgram) ? @current_type : @current_type.metaclass)
    end
    if !node.obj.nil? && lib_struct_named_new?(node, rec_type)
      @needs_type_filters = saved_call_ntf
      @type_filters = nil
      return lib_struct_named_new(node)
    end
    return false unless expand_call_splats(node)
    saved_annotation_arg = @annotation_arg
    node.args.each_with_index do |arg, index|
      unless tree_receiver && index == 0
        @annotation_arg = arg
        arg.accept(self)
        @late_argument = index + 1 if @late_argument == 0 && LateInstances.flow > @late_receiver
      end
    end" \
  "    saved_annotation_arg = @annotation_arg
    node.args.each_with_index do |arg, index|
      unless tree_receiver && index == 0
        @annotation_arg = arg
        arg.accept(self)
      end
    end
    if obj = node.obj
      if tree_receiver
        node.args[0].accept(self)
        unless type_literal_tree(node, obj, child_type(node.args[0]))
          @needs_type_filters = saved_call_ntf
          @type_filters = nil
          return false
        end
      end
      obj.accept(self)
      @late_receiver = LateInstances.flow
      if ot = child_type(obj)
        # A value typed as a recursive alias is looked up as the union the alias stands for (hosted AliasType delegates
        # lookup_matches to its aliased type).
        rec_type = ot.is_a?(AliasType) ? @program.remove_alias(ot) : ot
        if !literal_tree.nil? && !tree_receiver && !type_literal_tree(node, node.args[0], ot)
          @needs_type_filters = saved_call_ntf
          @type_filters = nil
          return false
        end
      else
        # Total analysis still records independent argument nodes when the
        # receiver cannot be typed. The call itself remains unresolved.
        # So does an unreachable branch (hosted binds the arguments whatever the receiver is,
        # so \`t.v + 1.nope\` refuses \`1.nope\` though \`t\` was narrowed away).
        if @total || @speculation.depth > 0 || @dead_depth > 0
          node.args.each_with_index do |arg, index|
            arg.accept(self) unless tree_receiver && index == 0
          end
          if named = node.named_args
            named.each do |arg|
              arg.value.accept(self)
            end
          end
        end
        @untyped_reasons[node] = LEAF_CALL_REASON if leaf_call_below?(obj)
        # A pass that was typed again can have typed the call: a kept type would have it lowered on a receiver
        # that has none.
        @node_types.delete(node)
        @needs_type_filters = saved_call_ntf
        @type_filters = nil
        return false
      end
    else
      # Hosted prepare_call (main_visitor.cr:1680): \`@scope || current_type.metaclass\`, so a constant's
      # initializer (typed with no scope in its owner) calls the owner's class methods (\`A = blocks([...])\`).
      # \`::shout\` is the program's, whatever the scope has.
      rec_type = node.global ? @program : scope_self || (@current_type.is_a?(SemanticProgram) ? @current_type : @current_type.metaclass)
    end
    if !node.obj.nil? && lib_struct_named_new?(node, rec_type)
      @needs_type_filters = saved_call_ntf
      @type_filters = nil
      return lib_struct_named_new(node)
    end
    return false unless expand_call_splats(node)" -- bodies_at_floor || status=1
body_prove prove_mutation "a proc literal inherits its enclosing scope" "$MAIN_VISITOR" \
  "    inner.scope = @scope
    inner.typedef_self = @typedef_self" \
  "    inner.scope = @program
    inner.typedef_self = @typedef_self" -- bodies_at_floor || status=1
body_prove prove_mutation "unit definitions resolve in their lexical scope" "$MAIN_VISITOR" \
  "      if enclosing && mod.iyi_unit && mod.defs[name]?" \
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
  "        if type = after_cleanup[name]?
          @vars[name] = type" \
  "        if type = after_cleanup[name]?
          nil" -- ensure_at_floor || status=1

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
  body_assertion_probe 'selfhost_ensure_targets\.iyi:(17|99|114|128|132|133)' \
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
  "    MacroBindings.of(defining_body_instance(@scope) || @scope, free, written)" \
  "    MacroBindings.of(nil, free, written)" -- macro_bindings_at_floor || status=1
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
  "      return MacroBindings.facts(scope)" \
  "      return nil" -- macro_enum_facts_at_floor || status=1
macro_ivars_at_floor() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return 2; }
  fixture="$REPO/bench/fixtures/sem_bodies_macro_ivars.iyi"
  "$ORACLE" "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/eo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/ep.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  matched=$(comm -12 "$WORK/eo.txt" "$WORK/ep.txt" | wc -l | tr -d ' ')
  [ "$matched" -ge 10 ]
}
body_prove prove_mutation "instance variable facts are not passed to the body splice" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
  "      collect_ancestors(owner.as(ModuleType), facts)
      facts.instance_vars_known = true
      instance_var_facts(owner).each" \
  "      collect_ancestors(owner.as(ModuleType), facts)
      facts.instance_vars_known = true
      ([] of MacroInstanceVarFact).each" -- macro_ivars_at_floor || status=1
macro_annotations_at_floor() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return 2; }
  fixture="$REPO/bench/fixtures/sem_bodies_macro_annotations.iyi"
  "$ORACLE" "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/eo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/ep.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  matched=$(comm -12 "$WORK/eo.txt" "$WORK/ep.txt" | wc -l | tr -d ' ')
  [ "$matched" -ge 12 ]
}
body_prove prove_mutation "annotations are not supplied to macro sites" "$REPO/src/compiler/semantic/top_level.iyi" \
  "    facts.annotation_of = ->(other : UInt64) : Array(Annotation)? { mine.macro_annotations(@@described[other.to_i32 - 1]) }" \
  "    facts.annotation_of = nil" -- macro_annotations_at_floor || status=1
macro_value_at_floor() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return 2; }
  fixture="$REPO/bench/fixtures/sem_bodies_macro_value.iyi"
  "$ORACLE" "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/eo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/ep.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  matched=$(comm -12 "$WORK/eo.txt" "$WORK/ep.txt" | wc -l | tr -d ' ')
  [ "$matched" -ge 9 ]
}
body_prove prove_mutation "a value-position macro expansion is not typed" "$MAIN_VISITOR" \
  "    accept_expansion(node, expanded, !@current_def.nil? || nested_expansion(node).nil?)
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
  "        out << Nop.new.at(n) if keep_empty" \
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
  "      return @def_free_types[cd]?" "      return nil" -- free_types_at_floor || status=1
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
  "                      if FreeBindings.bind(output, bt, free_names, bound, type_node_system(@program), @program.written_owner(target_def), rec_type)
                        @def_free_types[target_def] = bound unless bound.empty?" \
  "                      if FreeBindings.bind(output, bt, free_names, bound, type_node_system(@program), @program.written_owner(target_def), rec_type)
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
  "                    # wildcard; with no output written it returns nil (force_nil, call.cr:1420).
                    type_kept_block(blk, @program.no_return_type)" \
  "                    # wildcard; with no output written it returns nil (force_nil, call.cr:1420).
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
  "      if writer_type = owner.writer_type
        @current_type = writer_type" \
  "      if writer_type = owner.writer_type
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

bodies_verdict
