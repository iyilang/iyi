#!/usr/bin/env bash
# Body typing, S1d, the fourth part of the gate: the checks and mutation proofs
# from "a recursive call targets the instance still being typed" through "early
# exit in then branch narrows the rest of the body", which were the end of part
# 1. Part 1 alone took 4,317 s of a Linux shard's 5,400 on a slow runner (run
# 47488069430). This part reads the floors and never writes them. The shared
# setup builds its own oracle and typed dump.
#
#   bash bench/selfhost_bodies_4_exercise.sh
#
# Exit status 0 when every check and proof holds, 1 otherwise.
set -u
set -o pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/selfhost_bodies.sh" || exit 1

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
  '        key << proc_key(literal_type)' '        key << "&#{blk.node_id}"' -- forward_keys_at_expected || status=1
body_prove prove_mutation "forwarded cache key uses node identity" "$MAIN_VISITOR" \
  '      key << block_key(origin, blk, call_node)' '      key << "&#{blk.node_id}"' -- forward_keys_at_expected || status=1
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
  body_assertion_probe 'bodies_forward_block_key_probe\.iyi:(46|47|48|49|50|54|56|70|72)' \
    'argument type was omitted from a key|return type was omitted from a key|virtual argument type was erased|virtual return type was erased|same forwarded proc type did not share both keys|written blocks were merged|yielding blocks were merged|same-entry proc-only cache missed|proc-only cache accepted changed entry flow' \
    "$WORK/forward_components$EXE" || rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  grep -Fxq 'forwarded block key components and identity controls: passed' "$WORK/body_assertion.log" || return 2
}
forward_components_at_expected || status=1
body_prove prove_mutation "a cached block omits its proc-only captures" "$MAIN_VISITOR" \
  '      node.as(ProcLiteral).def.body.accept(self)' '      nil' -- forward_components_at_expected || status=1
body_prove prove_mutation "forwarded proc argument type is omitted" "$MAIN_VISITOR" \
  '      text = arg_type.exact_name
      parts << "#{text.bytesize}:#{text}"' '      nil' -- forward_components_at_expected || status=1
body_prove prove_mutation "forwarded proc return type is omitted" "$MAIN_VISITOR" \
  '    text = type.return_type.exact_name
    parts << "#{text.bytesize}:#{text}"' \
  '    nil' -- forward_components_at_expected || status=1
body_prove prove_mutation "forwarded proc argument type is devirtualized" "$MAIN_VISITOR" \
  '      text = arg_type.exact_name
      parts << "#{text.bytesize}:#{text}"' '      text = arg_type.devirtualize.exact_name
      parts << "#{text.bytesize}:#{text}"' -- forward_components_at_expected || status=1
body_prove prove_mutation "forwarded proc return type is devirtualized" "$MAIN_VISITOR" \
  '    text = type.return_type.exact_name' '    text = type.return_type.devirtualize.exact_name' -- forward_components_at_expected || status=1
body_prove prove_mutation "a call with named arguments is not cached" "$MAIN_VISITOR" \
  '      key << "|named("' \
  '      return nil' -- named_keys_at_expected || status=1
body_prove prove_mutation "a named argument key drops its name" "$MAIN_VISITOR" \
  '        sized_text(key, named[j].name)' \
  '        nil' -- named_keys_at_expected || status=1
# A class-variable initializer is typed in number_initializer_symbols' pre-pass (pretype_initializer, hosted
# visit_class_vars_initializers), so type_class_var_initializer's own metaclass scope only meets values that pass
# untyped (nil) or are already typed. The pre-pass sets the scope for instance-variable initializers too; the class
# variable fixture is what falls below its floor (`@@value : Int32 = make` finds no instance method make).
body_prove prove_mutation "class variable initializer uses its owner's metaclass" "$MAIN_VISITOR" \
  "    inner.scope = owner.metaclass" \
  "    inner.scope = owner" -- bodies_at_floor || status=1
body_prove prove_mutation "class variable literal is guessed before body typing" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "      assign_class_var(target.as(ClassVar), value)" \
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
  "TypeQueries.declared_type(source_type, @type_vars)" \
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
body_prove prove_mutation "a proc literal is typed as a Proc" "$MAIN_VISITOR" \
  "def visit(node : ProcLiteral) : Bool" \
  "def visit_proc_literal_off(node : ProcLiteral) : Bool" -- bodies_at_floor || status=1
body_prove prove_mutation "a call body is not typed in the scope of its owner" "$MAIN_VISITOR" \
  "    enter_owner_scope(lookup_owner)" \
  "    nil" -- bodies_at_floor || status=1
body_prove prove_mutation "a block whose declared output is _ is checked against a type" "$MAIN_VISITOR" \
  "unless out_node.is_a?(Underscore) || bt.is_a?(NoReturnType) || arrow_output_takes?(out_node, bt, cd, scope_self)" \
  $'if out_node.is_a?(Underscore)\n                    set_type(node, @program.nil_type)\n                  elsif !(bt.is_a?(NoReturnType) || arrow_output_takes?(out_node, bt, cd, scope_self))' -- typed_fixture_at_floor \
  "$REPO/bench/fixtures/sem_bodies_block_output.iyi" || status=1
# `T` of Mapper(T) in a def that Other(V) runs through `include Mapper(V)`: the scope finds the includer's V, and
# only the module instance's own T (Int32) answers it; the mutant leaves the block parameter `Int32 | V`.
# The instance's own parameter is read in three places that overlap, and either left alone still answers `T`: by
# `instance.type_vars[name]` when the scope is the generic type's own (a generic module's instance defining the scope
# reaches it), by `vars[name]` of the binding once the scope's answer is a type parameter, and by the name that answer
# carries (`vars[found.name]`; the scope's `T` is Mapper's own). The proof takes `vars[node.as(Path).names[0]]?` away at
# both its sites (prove_mutation_all) and the last read in the check, just before it builds.
module_free_var_reads_off() {
  mutation_with_line "$REPO/src/compiler/semantic/restrictions.iyi" \
    '      if solved = vars[found.as(TypeParameterType).name]?' '      if solved = vars[""]?' \
    typed_fixture_at_floor "$REPO/bench/fixtures/sem_bodies_module_free_var.iyi"
}
body_prove prove_mutation_all "a type parameter is not read as the binding instance's own parameter" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  'vars[node.as(Path).names[0]]?' \
  'vars[""]?' -- module_free_var_reads_off || status=1
body_prove prove_mutation "a call-site __LINE__ expands as a string" "$MAIN_VISITOR" \
  'literal = magic.expand_node(anchor.location, anchor.end_location).at(node)' \
  'literal = StringLiteral.new("?").at(node)' -- bodies_at_floor || status=1
body_prove prove_mutation "if x narrows a truthy variable in its then branch" "$MAIN_VISITOR" \
  "    filter_vars(negative ? TypeFilters.invert(filters) : filters)" \
  "    filter_vars(negative ? TypeFilters.invert(filters) : nil)" -- bodies_at_floor || status=1
body_prove prove_mutation "if x.nil?, unless x and !x narrow the else branch" "$MAIN_VISITOR" \
  "    filter_vars(negative ? TypeFilters.invert(filters) : filters)" \
  "    filter_vars(negative ? nil : filters)" -- bodies_at_floor || status=1
body_prove prove_mutation "while cond narrows its variable in the loop body" "$MAIN_VISITOR" \
  "      filter_vars(cond_type_filters)" \
  "      nil" -- bodies_at_floor || status=1
body_prove prove_mutation "early exit in then branch narrows the rest of the body" "$MAIN_VISITOR" \
  "      elsif then_unreachable
        merged = else_var" \
  "      elsif false
        merged = else_var" -- bodies_at_floor || status=1
# A variable no branch of an `if` rebinds keeps its type from before the `if` (hosted merge_if_var): the union
# `(GMeta | Ty+ | Nil)` a negated `&&` makes reaches ucol_sink_keep and ucol_sink_and whole, where merging the
# branches' types folds it into `(Ty+ | Nil)`. An assignment, a loop, a call with a block and an inner `if` that
# cannot reach one branch each rebind it, so ucol_sink_assign/loop/block/early get the merged `(Ty+ | Nil)`.
union_fixture="$REPO/bench/fixtures/sem_bodies_if_keeps_union.iyi"
# The branches of an `if` share the table from before it until one of them writes (LocalTable#dup).
body_prove prove_mutation "a branch writes a local's type in the table from before the if" "$REPO/src/compiler/semantic/local_table.iyi" \
  "    own_types # locals-copied-on-write" \
  "    nil" -- typed_fixture_at_floor "$union_fixture" || status=1
# Here a write to a local that is there copies both lists (set_type_at), so tables that share one share both: their sizes
# agree and the mutant types on.
body_prove prove_mutation "a branch adds a local to the table from before the if" "$REPO/src/compiler/semantic/local_table.iyi" \
  "      own_names
      own_types
      if places = @places
        places[name] = @names.size
      end
      @names << name
      @types << type
      @bits = @bits | LocalTable.name_bit(name)
      @marks = @marks | LocalTable.name_mark(name)
      note_name(name) if @near || @names.size > READ
      find_places if @names.size == SCANNED + 1
    else
      set_type_at(place, type)
    end
    type
  end

  # Tells the tables' LocalNames of the name added last, and of every one when it is made here.
  private def note_name(name : String) : Nil
    if near = @near
      near.add(name)
    else
      @near = near = LocalNames.new
      @names.each { |held| near.add(held) }
    end
    nil
  end

  # Gives the local at *place* another type.
  def set_type_at(place : Int32, type : Type) : Nil
    return nil if @types[place].object_id == type.object_id
    own_types # locals-copied-on-write" \
  "      if places = @places
        places[name] = @names.size
      end
      @names << name
      @types << type
      @bits = @bits | LocalTable.name_bit(name)
      @marks = @marks | LocalTable.name_mark(name)
      note_name(name) if @near || @names.size > READ
      find_places if @names.size == SCANNED + 1
    else
      set_type_at(place, type)
    end
    type
  end

  # Tells the tables' LocalNames of the name added last, and of every one when it is made here.
  private def note_name(name : String) : Nil
    if near = @near
      near.add(name)
    else
      @near = near = LocalNames.new
      @names.each { |held| near.add(held) }
    end
    nil
  end

  # Gives the local at *place* another type.
  def set_type_at(place : Int32, type : Type) : Nil
    return nil if @types[place].object_id == type.object_id
    own_names
    own_types # locals-copied-on-write" -- typed_fixture_at_floor "$union_fixture" || status=1
body_prove prove_mutation "a variable no branch rebinds keeps its type from before the if" "$MAIN_VISITOR" \
  "      elsif cond_var && then_frame.kept?(name, then_var, cond_var) && else_frame.kept?(name, else_var, cond_var)" \
  "      elsif cond_var && false" -- typed_fixture_at_floor "$union_fixture" || status=1
body_prove prove_mutation "an assignment in a branch rebinds its variable" "$MAIN_VISITOR" \
  "      note_write(v.name)
      handler_assign(v.name, val_type)" \
  "      nil
      handler_assign(v.name, val_type)" -- typed_fixture_at_floor "$union_fixture" || status=1
body_prove prove_mutation "a loop in a branch rebinds every variable" "$MAIN_VISITOR" \
  "    note_rebind_all
    before_cond_vars_copy = @vars.dup" \
  "    nil
    before_cond_vars_copy = @vars.dup" -- typed_fixture_at_floor "$union_fixture" || status=1
body_prove prove_mutation "a call with a block in a branch rebinds every variable" "$MAIN_VISITOR" \
  "    note_rebind_all if node.block || node.block_arg" \
  "    nil" -- typed_fixture_at_floor "$union_fixture" || status=1
body_prove prove_mutation "an inner if that does not keep a variable rebinds it for the outer branch" "$MAIN_VISITOR" \
  "    unless restored || (then_var && else_var && then_frame.untouched?(name) && else_frame.untouched?(name))" \
  "    if false" -- typed_fixture_at_floor "$union_fixture" || status=1
# ucol_dead: the then branch's filter leaves `t` no type and neither branch rebinds it, so hosted keeps the union.
body_prove prove_mutation "a variable one branch's filter left no type keeps its type from before the if" "$MAIN_VISITOR" \
  "        if cond_var && !then_unreachable && !then_frame.rebound?(name) && else_frame.kept?(name, else_var, cond_var)" \
  "        if cond_var && false" -- typed_fixture_at_floor "$union_fixture" || status=1
# ucol_untyped: an assignment whose value has no type still rebinds `t`, so the outer `if` folds the union as hosted.
body_prove prove_mutation "an assignment of a value with no type rebinds its variable" "$MAIN_VISITOR" \
  "    @untyped_locals[name] = leaf_call_below?(value) ? LEAF_CALL_REASON : \"the value of '#{name}' cannot be typed\"
    note_write(name)" \
  "    @untyped_locals[name] = leaf_call_below?(value) ? LEAF_CALL_REASON : \"the value of '#{name}' cannot be typed\"" -- typed_fixture_at_floor "$union_fixture" || status=1
bodies_verdict
