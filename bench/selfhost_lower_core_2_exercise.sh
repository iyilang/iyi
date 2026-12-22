#!/usr/bin/env bash
# The back half of the lower-core gate: the direct checks and mutation proofs from "The long string name" on.
# bench/selfhost_lower_core_1_exercise.sh holds the fixture comparison, the module floor and the first half of the
# proofs. Both halves share their helpers through bench/lib/selfhost_lower_core.sh and run in separate workspaces,
# so this half builds, before its first proof, each unmutated baseline a proof here compares against: the quoted
# callee, the port and native drivers, the context probe, the hosted oracles of the fixtures it names, the
# cross-target modules and the unsettled-raise baselines. It writes no module floor.
#
#   bash bench/selfhost_lower_core_2_exercise.sh
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/selfhost_lower_core.sh" || exit 1

# Unmutated baselines, built here, before any proof below is decided against them.
if ! quoted_callee_check; then
  echo "FAIL: the unmutated quoted-callee oracle did not pass"
  exit 1
fi
if ! "$IYI" build -o "$WORK_NATIVE/port$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/port.build.log" 2>&1; then
  echo "FAIL: the port driver failed to build"
  cat "$WORK/port.build.log"
  exit 1
fi
if ! "$WORK/port$EXE" context > "$WORK/context.out" 2>&1 ||
   ! grep -Fxq 'CONTEXT OK' "$WORK/context.out"; then
  echo "FAIL: the unmutated context baseline did not pass"
  cat "$WORK/context.out"
  exit 1
fi
if ! "$IYI" build -o "$WORK_NATIVE/compile_native$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/tool.build.log" 2>&1; then
  echo "FAIL: the native tool did not build"
  cat "$WORK/tool.build.log"
  exit 1
fi

PART2_ORACLE_FIXTURES="lower_atomic_return lower_case lower_case_actual_types lower_case_enum_value lower_case_nilable_struct lower_exit lower_expanded_array
lower_folded_effects lower_folded_logic lower_folded_paths lower_folded_shapes lower_generic_ivar lower_interpolation lower_interpolation_constant
lower_macro_expansions lower_name_generic lower_name_metaclass lower_name_owner lower_name_pointer_union lower_name_return lower_named_tuple
lower_pointer_malloc lower_pointerof_ivar lower_responds_and_else lower_responds_receiver lower_responds_runtime_module lower_responds_runtime_union lower_responds_runtime_virtual lower_responds_union
lower_same_struct_cast
lower_string_collide lower_string_long lower_string_nonascii lower_struct_class_var lower_struct_if_join lower_struct_receiver
lower_symbol lower_tuple lower_tuple_literal lower_tuple_storage lower_union_read lower_virtual_ivar_read lower_visibility lower_visibility_macro"
prepared=""
for name in $CORE_CHECK_FIXTURES $PART2_ORACLE_FIXTURES; do
  case " $prepared " in *" $name "*) continue ;; esac
  oracle_target=()
  oracle_output="$WORK_NATIVE/$name$EXE"
  if [ "$HOST_ID" != darwin-arm64 ]; then
    oracle_target=(--cross-compile --target aarch64-apple-darwin)
    oracle_output="$WORK_NATIVE/$name.o"
  fi
  if ! "$IYI" build ${oracle_target[@]+"${oracle_target[@]}"} --prelude empty --emit llvm-ir --no-debug -o "$oracle_output" "$REPO_NATIVE/bench/fixtures/$name.iyi" > "$WORK/$name.oracle.log" 2>&1 ||
     [ ! -s "$WORK/$name.ll" ] ||
     ! awk "$CALL_TYPES" "$WORK/$name.ll" > "$WORK/$name.oracle.ll"; then
    echo "FAIL: the hosted compiler did not prepare $name's oracle"
    cat "$WORK/$name.oracle.log"
    exit 1
  fi
  prepared="$prepared $name"
done

# These callbacks accept a named refusal only after the unmutated fixture
# matched the hosted module. Their .port.out files were made by part 1's
# fixture loop in the unsplit gate, so make them locally before any mutation.
for name in lower_yield_captured_block lower_nilable_reference_union_assign lower_virtual_ivar_read lower_tuple_literal; do
  if ! "$WORK/port$EXE" lower "$REPO_NATIVE/bench/fixtures/$name.iyi" "$WORK_NATIVE/$name.oracle.ll" > "$WORK/$name.port.out" 2> "$WORK/$name.port.err" ||
     ! awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); if (a[2] == b[2] && b[2] > 0) ok=1 } END { exit !ok }' "$WORK/$name.port.out"; then
    echo "FAIL: $name did not match its unmutated oracle"
    cat "$WORK/$name.port.out" "$WORK/$name.port.err"
    exit 1
  fi
done

# A mutant must compare against hosted modules and named refusals made before
# that mutation, not against a missing or newly generated baseline.
msvc_handlers="lower_defer_closure lower_proc_yielded_blocks lower_indirect_defer lowcross_defer_overflow lowcross_defer_nested"
cross_target_fixtures "$WORK/port$EXE" cross_core_text 0 lower_proc_same_line lower_defer_closure lower_proc_yielded_blocks lower_indirect_defer || exit 1
cross_target_fixtures "$WORK/port$EXE" cross_core_text 1 lowcross_defer_overflow lowcross_defer_nested lowcross_defer_invoke lowcross_defer_marks lowcross_defer_cycle lowcross_defer_cycleorder lowcross_defer_yieldorder lowcross_defer_recursive lowcross_defer_rethrow_end lowens_invoke lowprim_float_to_int_checked lowprim_float_to_int_sat || exit 1
CROSS_TARGET=x86_64-unknown-linux-gnu cross_target_fixtures "$WORK/port$EXE" cross_core_text 1 lowcross_utf8_name || exit 1
for unsettled in wait_lowcross_defer_cycleplain:def:plain_of wait_lowcross_defer_constdead:def:reads_dead wait_lowcross_defer_constexit:def:reads_dead wait_lowcross_defer_consthelper:def:reads_dead wait_lowcross_defer_constfunreach:def:helper wait_lowcross_defer_constfunassign:def:helper wait_lowcross_defer_constfunafter:def:reads_dead wait_lowcross_defer_constfunfun:fun:late_reader wait_lowcross_defer_constfunearly:fun:early wait_lowcross_defer_constfunlater:fun:late wait_lowcross_defer_constfunnested:fun:late wait_lowcross_defer_constwellknown:def:reads_dead wait_lowcross_defer_constfunfolded:fun:late wait_lowcross_defer_yieldheld:def:go wait_lowcross_defer_yieldnever:block; do
  what="${unsettled#*:}"
  what="${what/:/ }"
  if ! unsettled_raises_check "$WORK/port$EXE" "${unsettled%%:*}" "$what"; then
    echo "FAIL: ${unsettled%%:*} did not reach its unmutated named refusal"
    exit 1
  fi
done

# The long-string name: a string constant longer than 18 bytes is named by its first 19 bytes and `...` (hosted
# codegen.cr:3463). The fixture's module differs only in the String type id (NEEDS.md row 16), so the gate
# compares the name in the port's own module text rather than the whole module.
long_name_check() {
  "$IYI" build -o "$WORK_NATIVE/port-n$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/n.build.log" 2>&1 || { cat "$WORK/n.build.log"; return 2; }
  "$WORK/port-n$EXE" emit "$REPO_NATIVE/bench/fixtures/lower_string_long.iyi" "$WORK_NATIVE/lower_string_long.oracle.ll" > "$WORK/n.ll" 2>&1 || { cat "$WORK/n.ll"; return 2; }
  needle="a string constant l...'"
  awk -v n="$needle" 'index($0, n) > 0 { ok = 1 } END { exit !ok }' "$WORK/n.ll"
}
echo "  the long string constant is named by its hosted truncated name:"
if long_name_check; then
  echo "    yes"
else
  echo "    NO: the long-string name differs from the hosted truncated name"
  status=1
fi
string_name_check() {
  "$IYI" build -o "$WORK_NATIVE/port-n$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/n.build.log" 2>&1 || { cat "$WORK/n.build.log"; return 2; }
  "$WORK/port-n$EXE" emit "$REPO_NATIVE/bench/fixtures/$1.iyi" "$WORK_NATIVE/$1.oracle.ll" > "$WORK/n.ll" 2>&1 || { cat "$WORK/n.ll"; return 2; }
  NEEDLE="$2" awk 'index($0, ENVIRON["NEEDLE"]) > 0 { ok = 1 } END { exit !ok }' "$WORK/n.ll"
}
# A non-ASCII long text is cut by character (codegen.cr:3463), and its bytes are written in the port's text form.
nonascii_name_check() {
  string_name_check lower_string_nonascii "'h\\xc3\\xa9llo w\\xc3\\xb6rld \\xc3\\xbcn\\xc3\\xafcode...'"
}
# Two texts with one 19-character cut: the second global takes the module's next number (LLVM's makeUniqueName).
collide_name_check() {
  string_name_check lower_string_collide "'a string constant l...'.1"
}
echo "  the non-ASCII long string constant is cut by character, and the second of two colliding names is renamed:"
if nonascii_name_check && collide_name_check; then
  echo "    yes"
else
  echo "    NO: a string constant name differs from the hosted name"
  status=1
fi

pointer_malloc_check() {
  "$IYI" build -o "$WORK_NATIVE/port-n$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/n.build.log" 2>&1 || { cat "$WORK/n.build.log"; return 2; }
  local result=0
  "$WORK/port-n$EXE" emit "$REPO_NATIVE/bench/fixtures/lower_pointer_malloc.iyi" "$WORK_NATIVE/lower_pointer_malloc.oracle.ll" > "$WORK/ptr_malloc.ir" 2>"$WORK/ptr_malloc.err" || result=$?
  if [ "$result" -ne 0 ]; then
    if [ -f "$WORK/ptr-malloc.baseline" ] &&
       expected_refusal "$result" "$WORK/ptr_malloc.err" src/compiler/lower/pending.iyi '^lower: visit\(Pointer#malloc with a count that is not the size type \(hosted generic_array_malloc: builder\.mul of the size and the count\)\) \(hosted codegen\.cr\) is not ported yet$'; then
      echo "decisive: $(refusal_note "$result" "$WORK/ptr_malloc.err")"
      return 1
    fi
    echo 'INVALID: Pointer#malloc probe failed outside its expected refusal'
    cat "$WORK/ptr_malloc.ir" "$WORK/ptr_malloc.err"
    return 2
  fi
  awk '/call ptr.*@malloc\(i64/ { m = 1 } /intrinsic llvm\.memset\.p0\.i64/ { s = 1 } END { exit !(m && s) }' "$WORK/ptr_malloc.ir"
}
echo "  Pointer(UInt8).malloc emits C malloc and memset:"
if pointer_malloc_check; then
  echo "    yes"
  : > "$WORK/ptr-malloc.baseline"
else
  echo "    no"
  status=1
fi
echo "  the mutation check passes on the unmutated code:"
if lower_core_check; then
  echo "    yes"
else
  echo "    NO: the mutation proofs below would prove nothing"
  status=1
fi
prove_mutation "a by-value block call joins by value, not by address" "$REPO/src/compiler/lower/call.iyi" \
  "    merge = passed_by_value?(ret) ? low.module.types.ptr(0) : low.typer.llvm_type(ret)" \
  "    merge = low.typer.llvm_type(ret)" -- lower_core_check || status=1
prove_mutation "a by-value yield tail joins without its address" "$REPO/src/compiler/lower/block.iyi" \
  "      low.last = join_pointer(low, value.as(Value), body_type.as(Type), bt.as(Type))" \
  "      low.last = low.last" -- lower_core_check || status=1
# A call on a struct receiver is handed the receiver's own address in every form hosted hands it one
# (bench/fixtures/lower_struct_receiver.iyi: section 2 finds each function identical to the hosted module, and on
# darwin-arm64 section 2b runs it to the hosted exit). A broken copy that copies one form makes the function holding
# that call differ; its first differing line decides.
struct_receiver_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/port-struct-recv$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/struct-recv.build.log" 2>&1; then
    cat "$WORK/struct-recv.build.log"
    return 2
  fi
  "$WORK/port-struct-recv$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_struct_receiver.iyi" "$WORK_NATIVE/lower_struct_receiver.oracle.ll" > "$WORK/struct-recv.out" 2> "$WORK/struct-recv.err" || { cat "$WORK/struct-recv.out" "$WORK/struct-recv.err"; return 2; }
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/struct-recv.out" && return 0
  awk '/: differs at line [0-9]+$/ { sub(/^ +/, ""); at = $0; getline o; getline p; sub(/^ +/, "", o); sub(/^ +/, "", p)
       print "decisive: lower_struct_receiver " at "; " o "; " p; found = 1; exit } END { exit !found }' "$WORK/struct-recv.out" || return 2
  return 1
}
# The lowering keeps each owner's instance variable table (OwnerTables), by the owner's object. The fixture reads the fields of
# several owners (Counter, Wrap, Holder), so a table kept under one key for every owner answers the second owner's field with
# the first owner's table: the lowering stops on a field it cannot find, which is what decides the proof.
owner_tables_check() {
  struct_receiver_check > "$WORK/owner-tables.log" 2>&1
  rc=$?
  if [ "$rc" -eq 2 ] && grep -Fq "has no instance variable" "$WORK/owner-tables.log"; then
    echo "decisive: lower_struct_receiver: a field read finds the instance variable table of another owner"
    return 1
  fi
  cat "$WORK/owner-tables.log"
  return "$rc"
}
if struct_receiver_check; then
  prove_mutation "an owner's instance variable table is kept under the owner, not under one key for every owner" "$REPO/src/compiler/lower/instance_var.iyi" \
    "OwnerTables.table_of(owner, owner.object_id) # owner-table-key" "OwnerTables.table_of(owner, 0_u64) # owner-table-key" -- owner_tables_check || status=1
  prove_mutation "a struct instance variable receiver is passed as a copy" "$REPO/src/compiler/lower/call.iyi" \
    "  if o.is_a?(InstanceVar)" "  if false && o.is_a?(InstanceVar)" -- struct_receiver_check || status=1
  prove_mutation "an obj.@x struct receiver is passed as a copy" "$REPO/src/compiler/lower/call.iyi" \
    "  if o.is_a?(ReadInstanceVar)" "  if false && o.is_a?(ReadInstanceVar)" -- struct_receiver_check || status=1
  prove_mutation "an inlined @x getter receiver is passed as a copy" "$REPO/src/compiler/lower/call.iyi" \
    "      field = address ?" "      field = false ?" -- struct_receiver_check || status=1
  prove_mutation "an inlined self body receiver is passed as a copy" "$REPO/src/compiler/lower/call.iyi" \
    "          keep = self_by_pointer?(st) && (address || low.typer.passed_indirectly?(st))" "          keep = false" -- struct_receiver_check || status=1
  prove_mutation "the struct owner of an obj.@x receiver is read as a copy" "$REPO/src/compiler/lower/call.iyi" \
    "  pointer = struct_address(low, read.obj, owner)" "  wants = low.needs_value
  low.needs_value = true
  visit_node(low, read.obj)
  low.needs_value = wants
  pointer = self_argument(low, read.obj, low.last.as(Value), owner)" -- struct_receiver_check || status=1
  prove_mutation "a struct receiver of a call dispatched on its argument is passed as a copy" "$REPO/src/compiler/lower/call.iyi" \
    "      receiver = struct_address(low, receiver_node, runtime_type)" \
    "      receiver = self_argument(low, receiver_node, lower_receiver(low, node), runtime_type)" -- struct_receiver_check || status=1
else
  echo "FAIL: lower_struct_receiver does not match the hosted module"
  awk 'NR<=8' "$WORK/struct-recv.build.log" "$WORK/struct-recv.out" "$WORK/struct-recv.err"
  status=1
fi
prove_mutation "a long string constant is truncated after twenty characters" "$REPO/src/compiler/lower/helpers.iyi" \
  'name_text = first_chars(name_text, 19) + "..."' 'name_text = first_chars(name_text, 20) + "..."' -- long_name_check || status=1
prove_mutation "a non-ASCII long string constant is cut in bytes, not characters" "$REPO/src/compiler/lower/helpers.iyi" \
  'name_text = first_chars(name_text, 19) + "..."' 'name_text = name_text[0, 19] + "..."' -- nonascii_name_check || status=1
# lower_sizeof_generic (in CORE_CHECK_FIXTURES) hands each inlined size to a call, so a wrong size or a sizeof body
# called instead of inlined differs from the hosted module in __crystal_main.
prove_mutation "a sizeof measures the alignment" "$REPO/src/compiler/lower/lower.iyi" \
  '  size = subject.is_a?(VoidType) ? 1_i64 : low.typer.size_of(low.typer.llvm_type(subject))' \
  '  size = subject.is_a?(VoidType) ? 1_i64 : low.typer.align_of(low.typer.llvm_type(subject)).to_i64' -- lower_core_check || status=1
prove_mutation "a def whose body is a folded sizeof is called, not inlined" "$REPO/src/compiler/lower/call.iyi" \
  ' || (body.is_a?(SizeOf) && folded_size_of?(low, body.as(SizeOf)))' '' -- lower_core_check || status=1
prove_mutation "a renamed global takes the number after the next" "$REPO/src/compiler/lower/helpers.iyi" \
  'candidate = name + "." + low.last_unique.to_s' 'candidate = name + "." + (low.last_unique + 1_i64).to_s' -- collide_name_check || status=1
prove_mutation "a taken global name receives a nonstandard suffix" "$REPO/src/compiler/lower/helpers.iyi" \
  'candidate = name + "." + low.last_unique.to_s' 'candidate = name + ".collision" + low.last_unique.to_s' -- collide_name_check || status=1
prove_mutation "a runtime fun's name is external, not internal" "$REPO/src/compiler/lower/lower.iyi" \
  'if name.starts_with?("__crystal_")' 'if name.starts_with?("__crystal_no_such_")' -- lower_core_check || status=1
prove_mutation "marking one fun emitted suppresses a different fun" "$REPO/src/compiler/lower/lower.iyi" \
  'low.fun_defs_done[name] = true' 'low.fun_defs_done[name] = true
  low.fun_defs_done["__iyi_probe"] = true if name == "__crystal_raise_overflow"' -- lower_core_check || status=1
prove_mutation "argv is stored from the argc parameter" "$REPO/src/compiler/lower/lower.iyi" \
  "store_aligned(low, fn.param(1), argv_global)" "store_aligned(low, fn.param(0), argv_global)" -- lower_core_check || status=1
prove_mutation "main returns 1" "$REPO/src/compiler/lower/lower.iyi" \
  "low.builder.ret(low.builder.const_int(i32, 0))" "low.builder.ret(low.builder.const_int(i32, 1))" -- lower_core_check || status=1
prove_mutation "a declared variable's value is not stored" "$REPO/src/compiler/lower/lower.iyi" \
  "assign(low, slot.pointer, slot.type, vt.as(Type), v.as(Value))" "low.last = v" -- lower_core_check || status=1
prove_mutation "a return of a constant zero" "$REPO/src/compiler/lower/lower.iyi" \
  "low.builder.ret(returned)" "low.builder.ret(low.builder.const_zero(ret_ir))" -- lower_core_check || status=1
prove_mutation "a declared variable is read without a load" "$REPO/src/compiler/lower/lower.iyi" \
  "low.last = downcast(low, v.pointer, read_type.as(Type), v.type, v.already_loaded)" "low.last = downcast(low, v.pointer, read_type.as(Type), v.type, true)" -- lower_core_check || status=1
prove_mutation "the alloca block is named after the entry block" "$REPO/src/compiler/lower/context.iyi" \
  '    alloca = new_block("alloca")
    entry = new_block("entry")' '    entry = new_block("entry")
    alloca = new_block("alloca")' -- lower_core_check context-assert 'CONTEXT FAILED: a function starts with blocks entry,alloca, not alloca,entry' || status=1
prove_mutation "a bool literal is false" "$REPO/src/compiler/lower/lower.iyi" \
  "return 1_i64" "return 0_i64" -- lower_core_check || status=1
prove_mutation "a store is aligned to one byte" "$REPO/src/compiler/lower/helpers.iyi" \
  "set_align(st, low.typer.access_align(value.type))" "set_align(st, 1)" -- lower_core_check || status=1
prove_mutation "the then and else branches are swapped" "$REPO/src/compiler/lower/lower.iyi" \
  "low.builder.cond_br(cond_value, then_block, else_block)" "low.builder.cond_br(cond_value, else_block, then_block)" -- lower_core_check || status=1
prove_mutation "the while body is the condition" "$REPO/src/compiler/lower/lower.iyi" \
  "codegen_node(low, node.body)" "codegen_node(low, node.cond)" -- lower_core_check || status=1
prove_mutation "a typed break target is ignored" "$REPO/src/compiler/lower/lower.iyi" \
  "when Break  then node.target" "when Break  then node" -- lower_core_check context '^lower: typed jump target disagrees with lexical target \(hosted execute_ensures_until\)$' || status=1
prove_mutation "mismatched jump targets are accepted" "$REPO/src/compiler/lower/lower.iyi" \
  'typed.object_id != lexical.object_id' 'typed.object_id == lexical.object_id' -- lower_core_check || status=1
prove_mutation "a char is its code point plus one" "$REPO/src/compiler/lower/lower.iyi" \
  "node.value.ord.to_i64)" "node.value.ord.to_i64 + 1_i64)" -- lower_core_check || status=1
prove_mutation "an empty alloca block is kept" "$REPO/src/compiler/lower/context.iyi" \
  "current_fun.blocks.delete(alloca)" "alloca.name" -- lower_core_check context-assert 'CONTEXT FAILED: an empty alloca block was kept (2 blocks)' || status=1
prove_mutation "an unused fun is not recorded for the deferred body pass" "$REPO/src/compiler/lower/lower.iyi" \
  "low.unused_fun_defs << node" "low.unused_fun_defs.size" -- lower_core_check || status=1
prove_mutation "the deferred pass that defines unused funs is not run" "$REPO/src/compiler/lower/lower.iyi" \
  "  emit_unused_fun_defs(low)" "  low.unused_fun_defs.size" -- lower_core_check || status=1
prove_mutation "a fun definition is internal, not external" "$REPO/src/compiler/lower/lower.iyi" \
  "fn.linkage = Linkage::External" "fn.linkage = Linkage::Internal" -- lower_core_check || status=1
prove_mutation "an implicit self call passes no self" "$REPO/src/compiler/lower/call.iyi" \
  "self_value = implicit_self_value(low)" "self_value = nil" -- lower_core_check || status=1
prove_mutation "the oracle rewriter reads a quoted callee name to its first parenthesis" "$REPO/bench/lib/lower_oracle.sh" \
  'if (substr(s, i, 1) == "\"") return i' 'if (substr(s, i, 1) == "\"") return index(s, "(") - 1' -- quoted_callee_check || status=1
prove_mutation "an asm-referenced runtime fun is internal, not external" "$REPO/src/compiler/lower/lower.iyi" \
  'if asm_referenced_fun?(name) || name == "__iyi_new"' 'if name == "__iyi_new"' -- lower_core_check || status=1
prove_mutation "a UInt64 literal past Int64 max loses its high bit" "$REPO/src/compiler/lower/lower.iyi" \
  "const_int(ir, uint64_bits(node.value.to_u64))" "const_int(ir, uint64_bits(node.value.to_u64 & 9223372036854775807_u64))" -- lower_core_check || status=1
prove_mutation "a proc literal's name uses the file as given, not relative to the working directory" "$REPO/src/compiler/lower/proc.iyi" \
  'symbol_text(relative_filename(loc.filename))' 'symbol_text(loc.filename)' -- lower_core_check || status=1
cross_core_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/cross-m$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/cross-m.build.log" 2>&1; then
    cat "$WORK/cross-m.build.log" | tee "$WORK/m.invalid"
    return 2
  fi
  cross_target_fixtures "$WORK/cross-m$EXE" cross_core_text "${CROSS_MODULE:-0}" "$@"
}
# The same, with the module compared whole: a global's initializer is outside every function.
cross_module_check() {
  CROSS_MODULE=1 cross_core_check "$@"
}
prove_mutation "an MSVC target's second proc of a name is counted before the escaping" "$REPO/src/compiler/lower/proc.iyi" \
  '    return name[0, 5] + count.to_s + name[5, name.size - 5]' '    return safe_mangling(low.module.target, "~proc" + count.to_s + rest)' -- cross_core_check lower_proc_same_line || status=1
prove_mutation "an MSVC target's exception handler leaves its function without the personality" "$REPO/src/compiler/lower/ensure.iyi" \
  '    low.current_context.fun.personality = windows_personality_fun(low)' '    windows_personality_fun(low)' -- cross_core_check $msvc_handlers || status=1
prove_mutation "an MSVC target's exception handler writes only its normal exits" "$REPO/src/compiler/lower/ensure.iyi" \
  '  rescue_at = msvc ? low.new_block("rescue") : nil' '  rescue_at = msvc && false ? low.new_block("rescue") : nil' -- cross_core_check $msvc_handlers || status=1
prove_mutation "an MSVC target's nested rethrow is a call, not an invoke into the enclosing handler" "$REPO/src/compiler/lower/ensure.iyi" \
  '    low.builder.invoke(throw.fn_type, throw, args, out_block, outer)' '    low.builder.call(throw.fn_type, throw, args)' -- cross_core_check lowcross_defer_nested || status=1
prove_mutation "an MSVC target's nested catchswitch unwinds to the caller" "$REPO/src/compiler/lower/ensure.iyi" \
  '[catch_body] of Block, low.rescue_block)' '[catch_body] of Block, nil)' -- cross_core_check lowcross_defer_nested || status=1
prove_mutation "an MSVC target's overflow raise in a handler body is a call, not an invoke" "$REPO/src/compiler/lower/primitives.iyi" \
  'call_or_invoke(low, function_aux(raise_fn), raise_fn, args, true)' 'call_or_invoke(low, function_aux(raise_fn), raise_fn, args, false)' -- cross_core_check lowcross_defer_overflow || status=1
prove_mutation "an MSVC target's 128-bit conversion takes an exponent of 127 past the range" "$REPO/src/compiler/lower/primitives.iyi" \
  'past = b.icmp(IntPredicate::SGE, exponent, b.const_int(rep, 128_i64))' 'past = b.icmp(IntPredicate::SGE, exponent, b.const_int(rep, 127_i64))' -- cross_core_check lowprim_float_to_int_checked || status=1
prove_mutation "an MSVC target's saturating 128-bit conversion does not clamp below the range" "$REPO/src/compiler/lower/primitives.iyi" \
  '    converted = low.builder.select(below, min, converted)' '    nil' -- cross_core_check lowprim_float_to_int_sat || status=1
# The exceptional exit's pieces, read from an MSVC module on every host.
prove_mutation 'an MSVC handler catches into no slot' "$REPO/src/compiler/lower/ensure.iyi" \
  '  slot = low.alloca(exception_ir, "")' '  slot = low.builder.const_null_pointer' -- cross_core_check lowcross_defer_overflow || status=1
prove_mutation 'an MSVC handler rethrows with no throw info' "$REPO/src/compiler/lower/ensure.iyi" \
  '  args = [slot, info] of Value' '  args = [slot, low.builder.const_null_pointer] of Value' -- cross_core_check lowcross_defer_overflow || status=1
prove_mutation 'the void* type descriptor is named for another type' "$REPO/src/compiler/lower/ensure.iyi" \
  'low.builder.const_string(".PEAX")' 'low.builder.const_string(".PEAH")' -- cross_module_check lowcross_defer_overflow || status=1
# A rethrow after a cleanup that never returns, with an outer handler open: the `invoke_out` block hosted still writes,
# in a def the ensure makes NoReturn.
prove_mutation "an MSVC target's rethrow after a cleanup that ended writes no invoke_out block" "$REPO/src/compiler/lower/ensure.iyi" \
  '  ended = at_terminator?(low)' '  return if at_terminator?(low)
  ended = false' -- cross_core_check lowcross_defer_rethrow_end || status=1
prove_mutation "a handler whose ensure never returns keeps its body's type" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'type = cleanup_type if cleanup_type.is_a?(NoReturnType)' 'nil' -- cross_core_check lowcross_defer_rethrow_end || status=1
# A call whose target raises, inside an MSVC handler's body (hosted codegen_call_or_invoke, `target_def.raises?`).
prove_mutation "an MSVC target's call to a def that raises is a call, not an invoke" "$REPO/src/compiler/lower/call.iyi" \
  'invoke_target?(low, mark, "the def #{target.name}", func.name)' 'false' -- cross_core_check lowcross_defer_invoke || status=1
prove_mutation "an MSVC target's call to a fun that raises is a call, not an invoke" "$REPO/src/compiler/lower/call.iyi" \
  'invoke_target?(low, mark, "the fun #{lib_fun.name}", nil, real)' 'false' -- cross_core_check lowens_invoke || status=1
prove_mutation "a call to a target that raises does not mark its caller" "$REPO/src/compiler/lower/helpers.iyi" \
  '  return if mark == 0' '  return' -- cross_core_check lowcross_defer_invoke || status=1
prove_mutation "a cast does not mark its def" "$REPO/src/compiler/lower/helpers.iyi" \
  '  target.raises || body_casts?(low, target.body)' '  target.raises' -- cross_core_check lowcross_defer_invoke || status=1
prove_mutation "a call in a proc literal does not mark the def it is written in" "$REPO/src/compiler/lower/proc.iyi" \
  '  note_read(low, name, low.raise_calls[name]? || 2)' '  nil' -- cross_core_check lowcross_defer_invoke || status=1
prove_mutation "an MSVC target's proc call in a handler body is a call, not an invoke" "$REPO/src/compiler/lower/primitives.iyi" \
  'fun_ptr, args, true)' 'fun_ptr, args, false)' -- cross_core_check lowcross_defer_invoke || status=1
prove_mutation "a def's @[Raises] is dropped" "$REPO/src/compiler/semantic/top_level.iyi" \
  '        node.raises = true if annotation_type.object_id == @program.types["Raises"].object_id' '        nil' -- cross_core_check lowcross_defer_invoke || status=1
prove_mutation "a fun's @[Raises] is dropped" "$REPO/src/compiler/semantic/top_level.iyi" \
  'record.raises = true if annotation_type == @program.types["Raises"]' 'nil' -- cross_core_check lowens_invoke || status=1
# A def still being emitted gives a call to it the marks its body met so far, as the hosted cleanup walking the cycle
# does (lowcross_defer_cycleorder: show_first does not raise, show_third does).
prove_mutation "a def still being emitted gives its caller no mark, though its body already raised" "$REPO/src/compiler/lower/helpers.iyi" \
  '    return low.raise_calls[name]? || 0' '    return 0' -- cross_core_check lowcross_defer_cycleorder || status=1
prove_mutation "a def still being emitted gives its caller a raise its body has not met yet" "$REPO/src/compiler/lower/helpers.iyi" \
  '    return low.raise_calls[name]? || 0' '    return 1' -- cross_core_check lowcross_defer_cycleorder || status=1
prove_mutation "a call to a def still being emitted, not marked raising yet, is a call, not an invoke, in a handler" "$REPO/src/compiler/lower/helpers.iyi" \
  '    low.pending_invokes[name] = what
    return true' '    low.pending_invokes[name] = what
    return false' -- cross_core_check lowcross_defer_cycle || status=1
# Each mark site of the hosted cleanup a call in a handler's body reads (lowcross_defer_marks).
prove_mutation "a raising primitive does not mark its caller" "$REPO/src/compiler/lower/call.iyi" \
  'note_raises(low, 1) if def_raises?(low, def_node) && call_kept?(low, node)' 'nil' -- cross_core_check lowcross_defer_marks || status=1
prove_mutation "an inlined target that raises does not mark its caller" "$REPO/src/compiler/lower/call.iyi" \
  '  if literal_body?(low, body)
    note_raises(low, 1) if def_raises?(low, def_node)' '  if literal_body?(low, body)' -- cross_core_check lowcross_defer_marks || status=1
prove_mutation "a yielding def's own mark does not reach its caller" "$REPO/src/compiler/lower/call.iyi" \
  '  low.context = caller
  note_raises(low, 1) if def_raises?(low, def_node)' '  low.context = caller' -- cross_core_check lowcross_defer_marks || status=1
# A target marks its caller once its body is lowered, as the hosted cleanup marks it after transforming the target
# (lowcross_defer_cycleorder: show_fourth and show_fifth meet their caller before the target's own mark reaches it).
prove_mutation "a target that raises by itself marks its caller before its body is lowered" "$REPO/src/compiler/lower/call.iyi" \
  '  body = inline_body(low, def_node)
  if literal_body?(low, body)' '  note_raises(low, 1) if def_raises?(low, def_node)
  body = inline_body(low, def_node)
  if literal_body?(low, body)' -- cross_core_check lowcross_defer_cycleorder || status=1
prove_mutation "a yielding def that raises by itself marks its caller before its body is lowered" "$REPO/src/compiler/lower/call.iyi" \
  '  set_ensure_exception_handler(low, node)' '  set_ensure_exception_handler(low, node)
  note_raises(low, 1) if def_raises?(low, def_node)' -- cross_core_check lowcross_defer_cycleorder || status=1
prove_mutation "a raising primitive marks its caller before its receiver is lowered" "$REPO/src/compiler/lower/call.iyi" \
  '    lower_primitive_call(low, node, def_node, trait_class_receiver)
    note_raises(low, 1) if def_raises?(low, def_node) && call_kept?(low, node)' '    note_raises(low, 1) if def_raises?(low, def_node) && call_kept?(low, node)
    lower_primitive_call(low, node, def_node, trait_class_receiver)' -- cross_core_check lowcross_defer_cycleorder || status=1
# A call with a block on an MSVC target replays the cleanup's walk when it ends: the block first, then the yielding
# def's body as a def of its own (lowcross_defer_yieldorder: show_a reads full_a after the block's checked add, show_b
# before each_b's reaches full_b, the cycles are entered where the block enters them, the block reads VALUE_E first).
prove_mutation "a call with a block keeps the marks of the lowering's walk" "$REPO/src/compiler/lower/call.iyi" \
  '    replay_block_marks(low, low.mark_record.as(MarkRecord))' '    nil' -- cross_core_check lowcross_defer_yieldorder || status=1
prove_mutation "the replay of a call with a block leaves the block out" "$REPO/src/compiler/lower/call.iyi" \
  '  replay_steps(low, replay, window.block_steps, node)
  replay.bodies = replay.bodies + 1' '  replay.bodies = replay.bodies + 1' -- cross_core_check lowcross_defer_yieldorder || status=1
prove_mutation "the yielding def's body marks its caller as it is walked, not when it ends" "$REPO/src/compiler/lower/call.iyi" \
  '  replay_steps(low, replay, window.body_steps, body)' '  replay_steps(low, replay, window.body_steps, node)' -- cross_core_check lowcross_defer_yieldorder || status=1
prove_mutation "a read inside a call with a block keeps the mark the lowering found" "$REPO/src/compiler/lower/helpers.iyi" \
  '  record_step(low, MarkEvent.new(MarkStep::Read, name, mark))' '  record_step(low, MarkEvent.new(MarkStep::Note, name, mark))' -- cross_core_check lowcross_defer_yieldorder || status=1
prove_mutation "a constant first read inside a call with a block marks no reader" "$REPO/src/compiler/lower/call.iyi" \
  '    replay_add(replay, node, replay_read(low, replay, init, step.mark)) if replay.record.const_first[init]? == true' '    nil' -- cross_core_check lowcross_defer_yieldorder || status=1
prove_mutation "a default-argument wrapper drops its def's @[Raises]" "$REPO/src/compiler/semantic/default_arguments.iyi" \
  '    wrapper.free_vars = DefaultArguments.copy_free_vars(rec_def.free_vars)
    wrapper.calls_super = rec_def.calls_super
    wrapper.calls_initialize = rec_def.calls_initialize
    wrapper.calls_previous_def = rec_def.calls_previous_def
    wrapper.share_annotated = rec_def.share_annotated
    wrapper.no_preempt = rec_def.no_preempt
    wrapper.raises = rec_def.raises' '    wrapper.free_vars = DefaultArguments.copy_free_vars(rec_def.free_vars)
    wrapper.calls_super = rec_def.calls_super
    wrapper.calls_initialize = rec_def.calls_initialize
    wrapper.calls_previous_def = rec_def.calls_previous_def
    wrapper.share_annotated = rec_def.share_annotated
    wrapper.no_preempt = rec_def.no_preempt' -- cross_core_check lowcross_defer_marks || status=1
prove_mutation "a constant's initialiser lowered at its first read does not mark the reading def" "$REPO/src/compiler/lower/const.iyi" \
  '  mark_caller(low, st.unsettled && mark != 0 ? 2 : mark)' '  nil' -- cross_core_check lowcross_defer_marks || status=1
prove_mutation "a constant first read in a fun body written before still marks the def that reads it next" "$REPO/src/compiler/lower/const.iyi" \
  '  first = st.init_fn.nil? && !st.cleaned' '  first = st.init_fn.nil?' -- cross_core_check lowcross_defer_marks || status=1
prove_mutation "a folded constant's raising value does not mark the def that first reads it" "$REPO/src/compiler/lower/const.iyi" \
  '    note_folded_read(low, c, true)' '    nil' -- cross_core_check lowcross_defer_marks || status=1
prove_mutation "a folded constant's path value does not clean the constant it names" "$REPO/src/compiler/lower/const.iyi" \
  '      return if target.nil?' '      return' -- cross_core_check lowcross_defer_marks || status=1
prove_mutation "a folded constant's call that does not raise marks its reader" "$REPO/src/compiler/lower/helpers.iyi" \
  'call_target_raises(low, call, [] of String)' '1' -- cross_core_check lowcross_defer_marks || status=1
prove_mutation "an integer constant's value global starts as null, not zero" "$REPO/src/compiler/lower/const.iyi" \
  'ir.int? ? low.builder.const_int(ir, 0_i64) :' 'false ? low.builder.const_int(ir, 0_i64) :' -- cross_module_check lowcross_defer_marks || status=1
# A literal constant a fun body not lowered yet reads marks nothing: the call to later_lit is a call, not refused.
literal_read_check() {
  local rc=0
  cross_core_check lowcross_defer_marks || rc=$?
  if [ "$rc" -eq 2 ] && grep -Fq "a call to the fun later_lit inside an MSVC handler's body" "$WORK/lowcross_defer_marks.cross.$CROSS_TARGET.err"; then
    return 1
  fi
  return "$rc"
}
prove_mutation "a literal constant a fun body not lowered yet reads leaves the fun's mark unsettled" "$REPO/src/compiler/lower/const.iyi" \
  '    return folded_value_raises?(low, c) ? 2 : 0' '    return 2' -- literal_read_check || status=1
# A fun the main code calls before its definition is lowered (later_lit) was declared at that call: the deferred-fun path
# reuses the declaration as hosted codegen_fun does (fun.cr:717-725), so defining it afresh panics by its name.
redeclared_fun_check() {
  local rc=0
  cross_core_check lowcross_defer_marks || rc=$?
  if [ "$rc" -eq 2 ] && grep -Fq "a function or global named later_lit already exists" "$WORK/lowcross_defer_marks.cross.$CROSS_TARGET.err"; then
    echo "decisive: the port panicked: a function or global named later_lit already exists"
    return 1
  fi
  return "$rc"
}
prove_mutation "a deferred fun's body does not reuse the declaration an earlier call made" "$REPO/src/compiler/lower/lower.iyi" \
  '    fn = declared_or_defined_fun(low, name, fun_def_type(low, rec, ret))' '    fn = low.module.define_function(name, fun_def_type(low, rec, ret))' -- redeclared_fun_check || status=1
# The once entry is `__crystal_once` without the iyi prelude: one named otherwise is not in the module, and the port
# refuses the read by that name.
once_name_check() {
  local rc=0
  cross_core_check lowcross_defer_marks || rc=$?
  if [ "$rc" -eq 2 ] && grep -Fq "__iyi_once is not declared in the module" "$WORK/lowcross_defer_marks.cross.$CROSS_TARGET.err"; then
    return 1
  fi
  return "$rc"
}
prove_mutation "a program without the iyi prelude is initialised through __iyi_once" "$REPO/src/compiler/lower/const.iyi" \
  '? "__crystal_once" : "__iyi_once"' '? "__iyi_once" : "__iyi_once"' -- once_name_check || status=1
const_order_mutant() {
  if ! "$IYI" build -o "$WORK_NATIVE/cross-m$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/cross-m.build.log" 2>&1; then
    cat "$WORK/cross-m.build.log" | tee "$WORK/m.invalid"
    return 2
  fi
  unsettled_raises_check "$WORK/cross-m$EXE" "$1" "${2:-def reads_dead}"
}
prove_mutation "a call to a def whose mark is not settled inside an MSVC handler's body is guessed, not refused" "$REPO/src/compiler/lower/helpers.iyi" \
  '  if mark == 2' '  if false' -- const_order_mutant wait_lowcross_defer_constdead || status=1
prove_mutation "a constant read in a branch of a fun body is cleaned there, as if the branch were kept" "$REPO/src/compiler/lower/const.iyi" \
  '      @now = false
      node.as(If).then.accept(self)' '      node.as(If).then.accept(self)' -- const_order_mutant wait_lowcross_defer_constdead || status=1
prove_mutation "a constant read after a call that never returns in a fun body is cleaned there" "$REPO/src/compiler/lower/const.iyi" \
  '    @now = false if node.is_a?(Return)' '    nil if node.is_a?(Return)' -- const_order_mutant wait_lowcross_defer_constexit || status=1
prove_mutation "a constant a fun body reaches through a def call is not recorded" "$REPO/src/compiler/lower/const.iyi" \
  '    record_targets(node.as(Call)) if node.is_a?(Call)' '    nil' -- const_order_mutant wait_lowcross_defer_consthelper || status=1
prove_mutation "an unsettled constant's raising initialiser marks its later reader as raising" "$REPO/src/compiler/lower/const.iyi" \
  'st.unsettled && mark != 0 ? 2 : mark' 'mark' -- const_order_mutant wait_lowcross_defer_consthelper || status=1
prove_mutation "a fun a fun body calls is not followed" "$REPO/src/compiler/lower/const.iyi" \
  '            @items << node.as(FunDef)
            @live << false' '            nil' -- const_order_mutant wait_lowcross_defer_constfunafter || status=1
prove_mutation "only the first reader of an unsettled constant is marked" "$REPO/src/compiler/lower/const.iyi" \
  '  return if init.nil? || !(first || st.unsettled)' '  return if init.nil? || !first' -- const_order_mutant wait_lowcross_defer_constfunreach "def helper" || status=1
prove_mutation "a read of an unsettled constant after its assignment marks nothing" "$REPO/src/compiler/lower/const.iyi" \
  '    note_const_read(low, st, false)' '    nil' -- const_order_mutant wait_lowcross_defer_constfunassign "def helper" || status=1
prove_mutation "a fun called before it is written is cleaned where it is written" "$REPO/src/compiler/lower/call.iyi" \
  '    unsettle_fun_consts(low, fun_node.as(FunDef)) unless low.fun_defs_done[real]?' '    nil' -- const_order_mutant wait_lowcross_defer_constfunearly "fun early" || status=1
prove_mutation "a fun body not lowered yet takes no mark from its constant reads" "$REPO/src/compiler/lower/call.iyi" \
  'fun_const_mark(low, lib_fun, [] of String))' '0)' -- const_order_mutant wait_lowcross_defer_constfunlater "fun late" || status=1
prove_mutation "a fun body not lowered yet takes no mark from the funs it calls" "$REPO/src/compiler/lower/const.iyi" \
  '        mark = raise_union(mark, fun_const_mark(low, callee.as(LibFun), seen))' '        nil' -- const_order_mutant wait_lowcross_defer_constfunnested "fun late" || status=1
prove_mutation "a well-known fun lowered on entry settles the reads it reaches" "$REPO/src/compiler/lower/lower.iyi" \
  '      unsettle_fun_consts(low, node)
      codegen_fun_def(low, node, false)' '      codegen_fun_def(low, node, false)' -- const_order_mutant wait_lowcross_defer_constwellknown || status=1
# A folded constant whose value raises, read in a fun body not lowered yet, leaves the fun's mark unsettled.
prove_mutation "a folded constant a fun body not lowered yet reads marks nothing, as a bare literal does" "$REPO/src/compiler/lower/const.iyi" \
  '    return folded_value_raises?(low, c) ? 2 : 0' '    return 0' -- const_order_mutant wait_lowcross_defer_constfunfolded "fun late" || status=1
prove_mutation "a call invoked into a def still being emitted holds when the def's body ends without raising" "$REPO/src/compiler/lower/helpers.iyi" \
  '  return if what.nil? || low.raise_calls[name]? == 1' '  return' -- const_order_mutant wait_lowcross_defer_cycleplain "def plain_of" || status=1
prove_mutation "a call in a handler lowered inside a call with a block keeps the mark its target had then" "$REPO/src/compiler/lower/call.iyi" \
  '    if mark == 2 || (mark == 1) != decision.invoked' '    if false' -- const_order_mutant wait_lowcross_defer_yieldheld "def go" || status=1
prove_mutation "a block its def never yields to is left out of the walk" "$REPO/src/compiler/lower/call.iyi" \
  '  if !window.as(MarkWindow).block_seen && block_marks?(low, block.body)' '  if false' -- const_order_mutant wait_lowcross_defer_yieldnever block || status=1
linux_core_check() {
  CROSS_TARGET=x86_64-unknown-linux-gnu cross_core_check "$@"
}
prove_mutation_all "a quoted name's \\HH byte is read as the code point U+00HH" "$REPO/src/compiler/ir/parser.iyi" \
  'io.write_byte(code.to_u8)' 'io << code.to_i32.unsafe_chr' -- linux_core_check lowcross_utf8_name || status=1
prove_mutation "an uninitialized variable's value is the slot itself, not a load of it" "$REPO/src/compiler/lower/lower.iyi" \
  "low.last = to_lhs(low, slot.pointer, nt)" "low.last = slot.pointer" -- lower_core_check || status=1
prove_mutation "Pointer#malloc refuses a UInt64 count by inverting the size_t check" "$REPO/src/compiler/lower/primitives.iyi" \
  "  if count.type != low.typer.size_t" "  if count.type == low.typer.size_t" -- pointer_malloc_check || status=1
prove_mutation "Cast nil to Pointer emits llvm_nil instead of null pointer" "$REPO/src/compiler/lower/lower.iyi" \
  "      low.last = low.builder.const_null(low.typer.llvm_type(to_type))" "      low.last = llvm_nil(low)" -- lower_core_check || status=1
prove_mutation "a decided condition's branch keeps its own type, not the if's" "$REPO/src/compiler/lower/lower.iyi" \
  "    low.last = upcast(low, value, b, m)" "    low.last = value" -- lower_core_check || status=1
prove_mutation "a proc literal returns its body's type, not its declared wider return type" "$REPO/src/compiler/lower/proc.iyi" \
  "ret_ir, proc.return_type, class_owner" "ret_ir, low.analysed.type_of?(node.def.body).as(Type), class_owner" -- lower_core_check || status=1
prove_mutation "a dispatched arm with a block inlines at the call's type, not the arm's" "$REPO/src/compiler/lower/call.iyi" \
  "codegen_call_with_block(low, node, block.as(Block), arm.definition, arm_ret," "codegen_call_with_block(low, node, block.as(Block), arm.definition, ret," -- lower_core_check || status=1
prove_mutation "a yield through a captured block is not expanded to block.call" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  "    if ba = captured_block_param" "    if ba = (false ? captured_block_param : nil)" -- lower_core_check lower_yield_captured_block \
  '^lower: visit\(yield with no block in scope \(hosted codegen\.cr: visit\(Yield\), a block of an enclosing block body\)\) \(hosted codegen\.cr\) is not ported yet$' || status=1
prove_mutation "NilableCast branches swap matches and doesnt_match" "$REPO/src/compiler/lower/lower.iyi" \
  '    doesnt_match_block = low.new_block("doesnt_match")
    low.builder.cond_br(cmp, matches_block, doesnt_match_block)

    low.builder.position_at_end(doesnt_match_block)
    nil_val = llvm_nil(low)' \
  '    doesnt_match_block = low.new_block("doesnt_match")
    low.builder.cond_br(cmp, doesnt_match_block, matches_block)

    low.builder.position_at_end(doesnt_match_block)
    nil_val = llvm_nil(low)' -- lower_core_check || status=1
prove_mutation "an assigned parameter's local copy starts at zero" "$REPO/src/compiler/lower/fun.iyi" \
  "          store_aligned(low, val, pointer)" "          store_aligned(low, low.builder.const_zero(val.type), pointer)" -- lower_core_check || status=1
prove_mutation "is_a? on NilableType tests non-null instead of null" "$REPO/src/compiler/lower/cast.iyi" \
  "    is_null = low.builder.icmp(IntPredicate::EQ, value, low.builder.const_null_pointer)" "    is_null = low.builder.icmp(IntPredicate::NE, value, low.builder.const_null_pointer)" -- lower_core_check || status=1
# Anchored on the union branch's own member test: the virtual metaclass branch above it has the same `acc =` line.
prove_mutation "union match function combines members with AND instead of OR" "$REPO/src/compiler/lower/cast.iyi" \
  $'cond = match_any_type_id(low, sub_type, param_tid)\n        if cur = acc\n          acc = low.builder.bitwise_or(cur, cond)' \
  $'cond = match_any_type_id(low, sub_type, param_tid)\n        if cur = acc\n          acc = low.builder.bitwise_and(cur, cond)' -- lower_core_check || status=1
# A symbol is its index in the order typing first numbers it (lower_symbol_order: the definition-site probes number
# `:picked` and `:early` before the program's own code reads `:early` again).
prove_mutation "every symbol is numbered 0" "$REPO/src/compiler/semantic/top_level.iyi" \
  "    @symbol_indexes[name] = @symbols.size" "    @symbol_indexes[name] = 0" -- lower_core_check || status=1
prove_mutation "a symbol typed again is numbered again" "$REPO/src/compiler/semantic/top_level.iyi" \
  "    return if @symbol_indexes.has_key?(name)" "    return if false" -- lower_core_check || status=1
# The symbol table itself: lower_gate.iyi drops every line that names a string constant (`@"'`), the table's
# initialiser included, so the function comparison sees only the indexes. symbol_check compares, for each fixture,
# every function (lower) and the names the `:symbol_table` initialiser lists, in order, against the hosted module.
# The initializer, constant and macro orders are checked by the calls gate (lowcall_symbol_*: its driver keeps the
# instance-variable initializers `new` runs).
SYMBOL_FIXTURES="lower_symbol_order lower_symbol"
symbol_table_names() {
  awk '/^@":symbol_table" = / { s = $0; while (match(s, /@"\x27[^"]*\x27"/)) { print substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH) } }' "$1"
}
symbol_check() {
  "$IYI" build -o "$WORK_NATIVE/port-sym$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/sym.build.log" 2>&1 || { cat "$WORK/sym.build.log"; return 2; }
  local n result
  for n in $SYMBOL_FIXTURES; do
    [ -s "$WORK/$n.oracle.ll" ] || { echo "INVALID: $n has no hosted module"; return 2; }
    result=0
    "$WORK/port-sym$EXE" lower "$REPO_NATIVE/bench/fixtures/$n.iyi" "$WORK_NATIVE/$n.oracle.ll" > "$WORK/sym.out" 2> "$WORK/sym.err" || result=$?
    if [ "$result" -ne 0 ]; then
      echo "decisive: $n did not lower: $(awk 'NR==1' "$WORK/sym.err")"
      return 1
    fi
    awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); exit !(a[2] == b[2] && b[2] > 0) }' "$WORK/sym.out" || { echo "decisive: $n: a function differs"; return 1; }
    "$WORK/port-sym$EXE" emit "$REPO_NATIVE/bench/fixtures/$n.iyi" "$WORK_NATIVE/$n.oracle.ll" > "$WORK/sym.ll" 2> "$WORK/sym.emit.err" || { echo "decisive: $n did not emit: $(awk 'NR==1' "$WORK/sym.emit.err")"; return 1; }
    symbol_table_names "$WORK/$n.oracle.ll" > "$WORK/sym.hosted.names"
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
else
  echo "    FAIL: a symbol table differs from hosted (see above)"
  status=1
fi

# The module-level count: how many CORE_CHECK_FIXTURES match the hosted module in every item, module-level included.
# A patch that changes only module-level text lowers the count, and this check catches it.
core_module_count() {
  same=0
  for n in $CORE_CHECK_FIXTURES; do
    if ! "$1" lower "$REPO_NATIVE/bench/fixtures/$n.iyi" "$WORK_NATIVE/$n.oracle.ll" > "$WORK/cmc.out" 2> "$WORK/cmc.err"; then
      echo "INVALID: core module count failed to lower $n" >&2
      cat "$WORK/cmc.err" >&2
      return 2
    fi
    if awk '/^SUMMARY/ { split($4, a, "="); exit !(a[2] == 1) }' "$WORK/cmc.out"; then
      same=$((same + 1))
    fi
  done
  echo "$same"
}
module_count_check() {
  "$IYI" build -o "$WORK_NATIVE/port-mm$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/mm.build.log" 2>&1 || { cat "$WORK/mm.build.log"; return 2; }
  local count
  count="$(core_module_count "$WORK/port-mm$EXE")" || return 2
  [ "$count" -ge "$module_baseline" ]
}
module_baseline="$(core_module_count "$WORK/port$EXE")" || { echo 'FAIL: core module baseline could not be measured'; exit 1; }
echo "  module-level baseline over the checked fixtures: $module_baseline"
prove_mutation "the argc global is external, not internal (module-level text only)" "$REPO/src/compiler/lower/lower.iyi" \
  "argc_global.linkage = Linkage::Internal" "argc_global.linkage = Linkage::External" -- module_count_check || status=1
# lowconst_runtime_init: a string's address is the initialiser of a constant global, and an Int32 constant's global
# starts at `i32 0` (hosted create_initialize_const_function); each differs only at module level.
prove_mutation "a constant initialised with a string's address is stored at run time" "$REPO/src/compiler/lower/const.iyi" \
  '    elsif constant_value?(val)' '    elsif false' -- module_count_check || status=1
prove_mutation "a run-time-initialised Int constant's global starts as null, not 0" "$REPO/src/compiler/lower/const.iyi" \
  '      global.initializer = ir.int? ? low.builder.const_int(ir, 0_i64) : (ir.float? ? low.builder.const_float(ir, 0.0) : low.builder.const_null(ir))' \
  '      global.initializer = low.builder.const_null(ir)' -- module_count_check || status=1

# A class allocated before the use that makes its virtual type. The oracle is built against the
# minimal arena prelude (IYI_PATH ends so the hosted compiler's iyi_prelude? is true and the
# allocation loads @"Base:headed"). The port analyses the prelude and the fixture as one source.
# Compared: the new function's body and the headed globals. The rest of the module is the
# compiler's own identity and the injected builtins, which this check does not claim.
headed_late_ir() {
  local portbin="$1"
  local pre="$REPO/bench/fixtures/lower_headed_prelude"
  local fix="$REPO/bench/fixtures/lower_headed_late.iyi"
  local target=() output="$WORK_NATIVE/headed$EXE"
  if [ "$HOST_ID" != darwin-arm64 ]; then target=(--cross-compile --target aarch64-apple-darwin); output="$WORK_NATIVE/headed.o"; fi
  IYI_PATH="$(native_path "$pre")" "$IYI" build ${target[@]+"${target[@]}"} --emit llvm-ir --no-debug -o "$output" "$(native_path "$fix")" > "$WORK/headed.hosted.log" 2>&1 || { cat "$WORK/headed.hosted.log"; return 2; }
  [ -s "$WORK/headed.ll" ] || return 1
  awk "$CALL_TYPES" "$WORK/headed.ll" > "$WORK/headed.rewritten.ll" || return 1
  "$portbin" oracle "$WORK_NATIVE/headed.rewritten.ll" > "$WORK/headed.hostnorm" 2> "$WORK/headed.oracle.err" || { cat "$WORK/headed.oracle.err"; return 2; }
  "$portbin" emit "$(native_path "$fix")" "$WORK_NATIVE/headed.ll" "$(native_path "$pre")/iyi/prelude.iyi" > "$WORK/headed.port.ll" 2> "$WORK/headed.port.err" || { cat "$WORK/headed.port.err"; return 2; }
  "$PY" - "$WORK_NATIVE/headed.hostnorm" "$WORK_NATIVE/headed.port.ll" << 'PY' || return 1
import sys
def grab(text):
    out = []
    on = False
    for line in text.splitlines():
        if not on and "Base::new:Base" in line and line.startswith("define"):
            on = True
            continue
        if on:
            out.append(line)
            if line == "}":
                break
    return out
def headed(text):
    return [line for line in text.splitlines() if line.startswith('@"Base:headed"') or line.startswith('@"Child:headed"')]
host = open(sys.argv[1]).read()
port = open(sys.argv[2]).read()
hb, pb = grab(host), grab(port)
hh, ph = headed(host), headed(port)
if hb != pb or hh != ph or not hb or not hh:
    sys.stderr.write("headed body or global differs\n")
    sys.exit(1)
PY
}
headed_late_check() {
  "$IYI" build -o "$WORK_NATIVE/port-h$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/headed.build.log" 2>&1 || { cat "$WORK/headed.build.log"; return 2; }
  headed_late_ir "$WORK/port-h$EXE"
}
echo
echo "== 2c. Headed byte is a global filled after every def"
if headed_late_check; then
  echo "  lower_headed_late: *Base::new:Base body and headed globals identical to the hosted module"
  if ! "$IYI" build -o "$WORK_NATIVE/compile_native$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/headed.tool.log" 2>&1 ||
     ! "$WORK/compile_native$EXE" "$WORK_NATIVE/headed.port.ll" -o "$WORK_NATIVE/headed.native" > "$WORK/headed.native.log" 2>&1; then
    echo "  lower_headed_late: the native tool could not emit Mach-O"
    cat "$WORK/headed.tool.log" "$WORK/headed.native.log" 2>/dev/null
    status=1
  elif [ "$HOST_ID" != darwin-arm64 ]; then
    host_limited 'headed byte: AArch64 Mach-O signature and execution require macOS arm64'
  elif codesign -v --strict "$WORK/headed.native" > /dev/null 2>&1; then
    timeout 30 "$WORK/headed.native" > "$WORK/headed.native.out" 2>&1; ns=$?
    timeout 30 "$WORK/headed$EXE" > "$WORK/headed.hosted.out" 2>&1; hs=$?
    if [ "$ns" = "$hs" ] && cmp -s "$WORK/headed.native.out" "$WORK/headed.hosted.out"; then
      echo "  lower_headed_late: native executable runs to the hosted result (status $hs)"
    else
      echo "  lower_headed_late: native status $ns, hosted $hs"
      status=1
    fi
  else
    echo "  lower_headed_late: native signature verification failed"
    status=1
  fi
else
  echo "  lower_headed_late: DIVERGED"
  awk 'NR<=8' "$WORK/headed.port.err" "$WORK/headed.hosted.log" "$WORK/headed.oracle.err"
  status=1
fi
prove_mutation "the headed byte is a constant chosen at the allocation" "$REPO/src/compiler/lower/primitives.iyi" \
  'load_aligned(low, low.module.types.int8, headed_global(low, t))' \
  'low.builder.const_int(low.module.types.int8, 0_i64)' -- headed_late_check || status=1

string_fields_ir() {
  local portbin="$1"
  local pre="$REPO/bench/fixtures/lower_headed_prelude"
  local fix="$REPO/bench/fixtures/lower_string_fields.iyi"
  local target=() output="$WORK_NATIVE/sfields$EXE"
  if [ "$HOST_ID" != darwin-arm64 ]; then target=(--cross-compile --target aarch64-apple-darwin); output="$WORK_NATIVE/sfields.o"; fi
  IYI_PATH="$(native_path "$pre")" "$IYI" build ${target[@]+"${target[@]}"} --emit llvm-ir --no-debug -o "$output" "$(native_path "$fix")" > "$WORK/sfields.hosted.log" 2>&1 || { cat "$WORK/sfields.hosted.log"; return 2; }
  [ -s "$WORK/sfields.ll" ] || return 1
  "$portbin" emit "$(native_path "$fix")" "$WORK_NATIVE/sfields.ll" "$(native_path "$pre")/iyi/prelude.iyi" > "$WORK/sfields.port.ll" 2> "$WORK/sfields.port.err" || { cat "$WORK/sfields.port.err"; return 2; }
  "$PY" - "$WORK_NATIVE/sfields.ll" "$WORK_NATIVE/sfields.port.ll" << 'PY' || return 1
import sys
def lines(text):
    globals = []
    pointers = []
    contexts = set()
    for line in text.splitlines():
        stripped = line.strip()
        if stripped.startswith("@\"'hi'\" ="):
            globals.append(stripped.split("=", 1)[1].strip())
        start = 0
        needle = "getelementptr inbounds ({ i64,"
        while True:
            at = stripped.find(needle, start)
            if at < 0:
                break
            end = stripped.find(")", at)
            piece = stripped[at:end + 1] if end >= 0 else stripped[at:]
            if "\"'hi'\"" in piece and "i32 0, i32 1" in piece:
                pointers.append(piece)
                if stripped.startswith('@GREETING ='):
                    contexts.add("constant")
                elif stripped.startswith('@":symbol_table" ='):
                    contexts.add("symbol")
                elif ' call ' in stripped:
                    contexts.add("call")
            start = at + len(needle)
    return globals, pointers, contexts
host_g, host_p, host_c = lines(open(sys.argv[1]).read())
port_g, port_p, port_c = lines(open(sys.argv[2]).read())
if host_g != port_g or host_p != port_p or len(host_g) != 1 or len(host_p) < 4 or host_c != {"constant", "symbol", "call"} or port_c != host_c:
    sys.stderr.write("string literal lines differ\n")
    sys.exit(1)
PY
}
string_fields_check() {
  "$IYI" build -o "$WORK_NATIVE/port-sf$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/sfields.build.log" 2>&1 || { cat "$WORK/sfields.build.log"; return 2; }
  string_fields_ir "$WORK/port-sf$EXE" || return $?
  "$IYI" build -o "$WORK_NATIVE/sfields.tool$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/sfields.tool.log" 2>&1 || { cat "$WORK/sfields.tool.log"; return 2; }
  "$WORK/sfields.tool$EXE" "$WORK_NATIVE/sfields.port.ll" -o "$WORK_NATIVE/sfields.native" > "$WORK/sfields.native.log" 2>&1 || { cat "$WORK/sfields.native.log"; return 2; }
  if [ "$HOST_ID" != darwin-arm64 ]; then
    host_limited 'string fields: AArch64 Mach-O signature and execution require macOS arm64'
    return 0
  fi
  codesign -v --strict "$WORK/sfields.native" > /dev/null 2>&1 || { echo "  lower_string_fields: FAIL, native signature invalid"; return 2; }
  timeout 30 "$WORK/sfields.native" > "$WORK/sfields.native.out" 2>&1; ns=$?
  timeout 30 "$WORK/sfields$EXE" > "$WORK/sfields.hosted.out" 2>&1; hs=$?
  [ "$ns" = "$hs" ] && cmp -s "$WORK/sfields.native.out" "$WORK/sfields.hosted.out"
}
echo
echo "== 2c4. An iyi string literal is the object past the header word"
if string_fields_check; then
  if [ "$HOST_ID" = darwin-arm64 ]; then
    echo "  lower_string_fields: literal lines identical to hosted, native status matches"
  else
    echo "  lower_string_fields: literal lines identical to hosted, AArch64 Mach-O emitted"
  fi
  prove_mutation "an iyi string literal is the global, not the object" "$REPO/src/compiler/lower/helpers.iyi" \
    '  if low.typer.iyi_layout' \
    '  if false' -- string_fields_check || status=1
else
  echo "  lower_string_fields: DIVERGED"
  awk 'NR<=12' "$WORK/sfields.port.err" "$WORK/sfields.hosted.log" "$WORK/sfields.native.log"
  status=1
fi

probe_reuse_check() {
  "$IYI" build -o "$WORK_NATIVE/port-p$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/probe.build.log" 2>&1 || { cat "$WORK/probe.build.log"; return 2; }
  local result=0
  "$WORK/port-p$EXE" probe-reuse "$REPO_NATIVE/bench/fixtures/lower_probe_reuse.iyi" > "$WORK/probe.out" 2>"$WORK/probe.err" || result=$?
  if [ "$result" -eq 0 ] && grep -Fxq 'callee-clean=0' "$WORK/probe.out"; then
    : > "$WORK/probe.baseline"
    return 0
  fi
  if [ "$result" -eq 1 ] && [ -f "$WORK/probe.baseline" ] &&
     grep -Fxq 'callee-clean=1' "$WORK/probe.out" &&
     expected_refusal 1 "$WORK/probe.err" src/compiler/lower/pending.iyi '^lower: visit\(next outside a while or a block \(hosted codegen\.cr: visit\(Next\)\)\) \(hosted codegen\.cr\) is not ported yet$'; then
    echo 'decisive: callee-clean=1'
    return 1
  fi
  echo 'INVALID: probe-reuse did not complete or report its expected marker'
  cat "$WORK/probe.out" "$WORK/probe.err"
  return 2
}
echo
echo "== 2d. A failed probe does not leave a callee a later call records clean"
if probe_reuse_check; then
  echo "  lower_probe_reuse: the callee is not clean"
else
  echo "  lower_probe_reuse: the callee was recorded clean"
  awk 'NR<=8' "$WORK/probe.err" "$WORK/probe.out" "$WORK/probe.build.log"
  status=1
fi
prove_mutation "the completed-emission check dropped" "$REPO/src/compiler/lower/fun.iyi" \
  'return existing.as(Function) if fun_emission_done?(low.module, name) || low.emitting[name]?' \
  'return existing.as(Function)' -- probe_reuse_check || status=1
struct_join_check() {
  "$IYI" build -o "$WORK_NATIVE/port-join$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/join.build.log" 2>&1 || { cat "$WORK/join.build.log"; return 2; }
  "$WORK/port-join$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_struct_if_join.iyi" "$WORK_NATIVE/lower_struct_if_join.oracle.ll" > "$WORK/join.out" 2> "$WORK/join.err" || { cat "$WORK/join.err"; return 2; }
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/join.out"
}
if struct_join_check; then
  prove_mutation "a struct does not join by pointer" "$REPO/src/compiler/lower/lower.iyi" \
    '  passed_by_value?(t)' '  false' -- struct_join_check || status=1
else
  echo "FAIL: struct join does not match the hosted module"
  status=1
fi
struct_cast_check() {
  "$IYI" build -o "$WORK_NATIVE/port-struct-cast$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/struct-cast.build.log" 2>&1 || { cat "$WORK/struct-cast.build.log"; return 2; }
  for name in lower_case_nilable_struct lower_same_struct_cast; do
    "$WORK/port-struct-cast$EXE" lower "$REPO_NATIVE/bench/fixtures/$name.iyi" "$WORK_NATIVE/$name.oracle.ll" > "$WORK/struct-cast.out" 2> "$WORK/struct-cast.err" || { cat "$WORK/struct-cast.err"; return 2; }
    awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/struct-cast.out" || return 1
  done
}
if struct_cast_check; then
  prove_mutation "a narrowed struct cast reads the union tag as the struct" "$REPO/src/compiler/lower/lower.iyi" \
    '      if !lv.already_loaded && TypeIndirection.remove_indirection(lv.type).full_name == obj_type.full_name' \
    '      if !lv.already_loaded' -- struct_cast_check || status=1
else
  echo "FAIL: struct casts do not match hosted modules"
  status=1
fi
# A folded branch (hosted codegen.cr: visit(If), truthy? and falsey?) lowers its condition for its effects and the
# kept arm only, and converts the arm's value to the type of the whole expression. The fixtures hold each way a
# condition folds and each type the arm is converted to; their modules are the hosted ones, function for function.
folded_branch_check() {
  "$IYI" build -o "$WORK_NATIVE/port-folded$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/folded.build.log" 2>&1 || { cat "$WORK/folded.build.log"; return 2; }
  local name
  for name in "$@"; do
    "$WORK/port-folded$EXE" lower "$REPO_NATIVE/bench/fixtures/$name.iyi" "$WORK_NATIVE/$name.oracle.ll" > "$WORK/folded.out" 2> "$WORK/folded.err" || { cat "$WORK/folded.err"; return 2; }
    awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/folded.out" || return 1
  done
}
echo
echo "== 2e. A folded branch gives its kept arm the type of the whole expression"
if folded_branch_check lower_folded_paths lower_folded_shapes lower_folded_effects lower_folded_logic; then
  echo "  lower_folded_paths, lower_folded_shapes, lower_folded_effects, lower_folded_logic: IR identical to hosted"
  prove_mutation "a branch folded by a literal keeps its arm's type" "$REPO/src/compiler/lower/lower.iyi" \
    $'    taken = cond_node.is_a?(BoolLiteral) && cond_node.as(BoolLiteral).value\n    codegen_folded_branch(low, node, taken ? then_node : else_node, join_address)' \
    $'    taken = cond_node.is_a?(BoolLiteral) && cond_node.as(BoolLiteral).value\n    codegen_node(low, taken ? then_node : else_node)' -- folded_branch_check lower_folded_paths lower_folded_shapes || status=1
  prove_mutation "a branch folded by a type test keeps its arm's type" "$REPO/src/compiler/lower/lower.iyi" \
    $'      taken = negated ? !decided.as(Bool) : decided.as(Bool)\n      codegen_folded_branch(low, node, taken ? then_node : else_node, join_address)' \
    $'      taken = negated ? !decided.as(Bool) : decided.as(Bool)\n      codegen_node(low, taken ? then_node : else_node)' -- folded_branch_check lower_folded_paths lower_folded_effects || status=1
  prove_mutation "a branch folded by a settled condition keeps its arm's type" "$REPO/src/compiler/lower/lower.iyi" \
    '    codegen_folded_branch(low, node, settled.as(Bool) ? then_node : else_node, join_address)' \
    '    codegen_node(low, settled.as(Bool) ? then_node : else_node)' -- folded_branch_check lower_folded_paths lower_folded_logic || status=1
  prove_mutation "the dropped arm of a settled condition is lowered ahead of the kept one" "$REPO/src/compiler/lower/lower.iyi" \
    '    codegen_folded_branch(low, node, settled.as(Bool) ? then_node : else_node, join_address)' \
    $'    codegen_node(low, settled.as(Bool) ? else_node : then_node)\n    codegen_folded_branch(low, node, settled.as(Bool) ? then_node : else_node, join_address)' -- folded_branch_check lower_folded_effects lower_folded_logic || status=1
  prove_mutation "a folded type test runs its receiver twice" "$REPO/src/compiler/lower/lower.iyi" \
    $'        codegen_node(low, folded_obj)\n' \
    $'        codegen_node(low, folded_obj)\n        codegen_node(low, folded_obj)\n' -- folded_branch_check lower_folded_effects || status=1
else
  echo "FAIL: folded branches do not match the hosted modules"
  awk 'NR<=12' "$WORK/folded.err" "$WORK/folded.out" "$WORK/folded.build.log"
  status=1
fi
if folded_branch_check lower_responds_receiver; then
  echo "  lower_responds_receiver: IR identical to hosted"
  prove_mutation "responds_to? does not run a receiver that is not a variable" "$REPO/src/compiler/lower/lower.iyi" \
    '  return if obj.is_a?(Var) || obj.is_a?(InstanceVar) || obj.is_a?(ClassVar)' \
    '  return' -- folded_branch_check lower_responds_receiver || status=1
  prove_mutation "a branch folded by responds_to? keeps its arm's type" "$REPO/src/compiler/lower/lower.iyi" \
    '      codegen_folded_branch(low, node, folded.as(Bool) ? then_node : else_node, join_address)' \
    '      codegen_node(low, folded.as(Bool) ? then_node : else_node)' -- folded_branch_check lower_folded_paths lower_responds_receiver || status=1
else
  echo "FAIL: responds_to? of a receiver that is not a variable does not match the hosted module"
  awk 'NR<=12' "$WORK/folded.err" "$WORK/folded.out" "$WORK/folded.build.log"
  status=1
fi
# A union or virtual receiver whose types all answer alike folds as the hosted cleanup folds it; one whose
# types answer differently is matched by type id at run time against the types that answer (hosted codegen.cr:
# visit(RespondsTo), codegen_type_filter with filter_by_responds_to), and the test narrows the variable it tests
# in its branch (RespondsToTypeFilter), so the call there is typed on the types that answer.
responds_runtime_check() {
  "$IYI" build -o "$WORK_NATIVE/port-responds$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/responds.build.log" 2>&1 || { cat "$WORK/responds.build.log"; return 2; }
  local name result
  for name in lower_responds_runtime_union lower_responds_runtime_virtual lower_responds_runtime_module lower_responds_and_else; do
    "$WORK/port-responds$EXE" lower "$REPO_NATIVE/bench/fixtures/$name.iyi" "$WORK_NATIVE/$name.oracle.ll" > "$WORK/responds.out" 2> "$WORK/responds.err"
    result=$?
    if [ "$result" -ne 0 ]; then
      if expected_refusal "$result" "$WORK/responds.err" src/compiler/semantic/main_visitor.iyi "^undefined method 'available' for "; then
        echo "decisive: $name: the call in the narrowed branch is refused: $(awk 'NR == 1' "$WORK/responds.err")"
        return 1
      fi
      # The branch a decided `&&` never takes is lowered, and its responds_to? receiver has no type there.
      if expected_refusal "$result" "$WORK/responds.err" src/compiler/lower/call.iyi "^BUG: the analysed program has no type for the receiver of responds_to"; then
        echo "decisive: $name: an untaken branch is lowered: $(awk 'NR == 1' "$WORK/responds.err")"
        return 1
      fi
      echo "INVALID: $name failed outside the narrowed call"
      cat "$WORK/responds.err"
      return 2
    fi
    awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/responds.out" ||
      { echo "decisive: $name: the module differs from hosted's"; return 1; }
  done
}
if folded_branch_check lower_responds_union && responds_runtime_check; then
  echo "  lower_responds_union: IR identical to hosted; lower_responds_runtime_union, lower_responds_runtime_virtual, lower_responds_runtime_module, lower_responds_and_else: matched at run time, IR identical to hosted"
  prove_mutation "an && decided by responds_to? still lowers the branch it never takes" "$REPO/src/compiler/lower/lower.iyi" \
    '    return responds_to_value(low, node.as(RespondsTo))' \
    '    return nil' -- responds_runtime_check || status=1
  prove_mutation "responds_to? of a union or virtual receiver is answered from the static type alone" "$REPO/src/compiler/lower/call.iyi" \
    '  static_responds_to(TypeIndirection.remove_indirection(t.as(Type)), node.name)' \
    '  TypeFiltering.has_def?(t.as(Type), node.name).as(Bool?)' -- folded_branch_check lower_responds_union || status=1
  prove_mutation "responds_to? of a receiver whose types answer differently is folded to false" "$REPO/src/compiler/lower/call.iyi" \
    $'    return false if answering == 0\n    return nil' \
    $'    return false if answering == 0\n    return false' -- responds_runtime_check || status=1
  prove_mutation "responds_to? of a virtual receiver ignores its subclasses" "$REPO/src/compiler/lower/call.iyi" \
    '    return answering.empty? ? false : nil' \
    '    return false' -- responds_runtime_check || status=1
  prove_mutation "responds_to? does not find a method an included module gives" "$REPO/src/compiler/types/filtering.iyi" \
    '    mt.parents.any? { |parent| has_def?(parent, name, seen) }' \
    '    mt.parents.any? { |parent| parent.is_a?(ClassType) && has_def?(parent, name, seen) }' -- responds_runtime_check || status=1
  prove_mutation "responds_to? does not find a method a generic instance's generic defines" "$REPO/src/compiler/types/filtering.iyi" \
    '    if type.is_a?(GenericInstanceType)' \
    '    if false && type.is_a?(GenericInstanceType)' -- responds_runtime_check || status=1
  prove_mutation "responds_to? at run time matches every type of the receiver" "$REPO/src/compiler/lower/lower.iyi" \
    '  low.last = match_type_id(low, ot, answering.as(Type), tid)' \
    '  low.last = match_type_id(low, ot, ot, tid)' -- responds_runtime_check || status=1
  prove_mutation "responds_to? leaves the variable it tests unnarrowed" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        @type_filters = TypeFilters.single(vname, TypeFilterSpec.new("responds_to", nil, node.name))' \
    '        @type_filters = nil' -- responds_runtime_check || status=1
  prove_mutation "a generic class instance below a class merges as if at depth 0, outside its base's virtual type" "$REPO/src/compiler/types/merge.iyi" \
    '      return class_depth(t.as(GenericClassInstanceType).generic_type)' \
    '      return 0' -- responds_runtime_check || status=1
else
  echo "FAIL: responds_to? of a union or virtual receiver does not match the hosted module"
  awk 'NR<=12' "$WORK/folded.err" "$WORK/folded.out" "$WORK/responds.err" "$WORK/folded.build.log"
  status=1
fi
virtual_ivar_check() {
  local expected_mutant_refusal="${1:-}" expected_site="${2:-src/compiler/lower/pending.iyi}"
  "$IYI" build -o "$WORK_NATIVE/port-virtual-ivar$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/virtual-ivar.build.log" 2>&1 || { cat "$WORK/virtual-ivar.build.log"; return 2; }
  "$WORK/port-virtual-ivar$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_virtual_ivar_read.iyi" "$WORK_NATIVE/lower_virtual_ivar_read.oracle.ll" > "$WORK/virtual-ivar.out" 2> "$WORK/virtual-ivar.err"
  local result=$?
  if [ "$result" -ne 0 ]; then
    if [ -n "$expected_mutant_refusal" ] && core_expected_refusal "$result" "$WORK/virtual-ivar.err" lower_virtual_ivar_read "$expected_site" "$expected_mutant_refusal"; then return 1; fi
    cat "$WORK/virtual-ivar.err"
    return 2
  fi
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/virtual-ivar.out"
}
if virtual_ivar_check; then
  prove_mutation "virtual receiver fields have no base type" "$REPO/src/compiler/lower/lower.iyi" \
    '    if owner.is_a?(VirtualType)
      owner = owner.as(VirtualType).base_type
    end
    if owner.is_a?(UnionType)' \
    '    if owner.is_a?(VirtualType)
      pending_visit_node("virtual receiver fields require a base type")
    end
    if owner.is_a?(UnionType)' -- virtual_ivar_check '^lower: visit\(virtual receiver fields require a base type\) \(hosted codegen\.cr\) is not ported yet$' || status=1
  prove_mutation "explicit instance-variable reads are not lowered" "$REPO/src/compiler/lower/lower.iyi" \
    '  if node.is_a?(ReadInstanceVar)' '  if false' -- virtual_ivar_check '^lower: visit\(ReadInstanceVar\) \(hosted codegen\.cr\) is not ported yet$' || status=1
  prove_mutation "virtual receiver fields cannot be typed" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    owner = owner.as(VirtualType).base_type if owner.is_a?(VirtualType)' \
    '    owner = TypeIndirection.remove_indirection(owner)' -- virtual_ivar_check "^can't infer the type of instance variable '@value' of Holder\\+$" src/compiler/semantic/main_visitor.iyi || status=1
else
  echo "FAIL: virtual receiver field does not match the hosted module"
  status=1
fi
case_paths_check() {
  "$IYI" build -o "$WORK_NATIVE/port-case-paths$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/case-paths.build.log" 2>&1 || { cat "$WORK/case-paths.build.log"; return 2; }
  for name in lower_case_enum_value lower_case_actual_types; do
    "$WORK/port-case-paths$EXE" lower "$REPO_NATIVE/bench/fixtures/$name.iyi" "$WORK_NATIVE/$name.oracle.ll" > "$WORK/case-paths.out" 2> "$WORK/case-paths.err" || { cat "$WORK/case-paths.err"; return 2; }
    awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/case-paths.out" || return 1
  done
}
if case_paths_check; then
  prove_mutation "a constant case condition is not rewritten to equality" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '          @expansions[node] = comparison' '          @expansions[node] = node.const' -- case_paths_check || status=1
  prove_mutation "a rewritten case condition is folded as a type test" "$REPO/src/compiler/lower/lower.iyi" \
    '  if test_node.is_a?(IsA) && low.analysed.expansions[test_node]?.nil?' \
    '  if test_node.is_a?(IsA)' -- case_paths_check || status=1
  prove_mutation "a rewritten case condition is not emitted" "$REPO/src/compiler/lower/lower.iyi" \
    '  if isa_expanded = low.analysed.expansions[node]?' '  if isa_expanded = (false ? low.analysed.expansions[node]? : nil)' -- case_paths_check || status=1
else
  echo "FAIL: constant and type case paths do not match hosted modules"
  status=1
fi
generic_ivar_check() {
  "$IYI" build -o "$WORK_NATIVE/port-g$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/g.build.log" 2>&1 || { cat "$WORK/g.build.log"; return 2; }
  local result=0
  "$WORK/port-g$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_generic_ivar.iyi" "$WORK_NATIVE/lower_generic_ivar.oracle.ll" > "$WORK/g.out" 2> "$WORK/g.err" || result=$?
  if [ "$result" -ne 0 ]; then
    if [ -f "$WORK/generic-ivar.baseline" ] && expected_refusal "$result" "$WORK/g.err" src/compiler/lower/pending.iyi '^lower: instance variable @value of Box\(Int32\): not a class or struct \(hosted instance_var_ptr, union or virtual owner\) \(slice S2a\)$'; then
      echo "decisive: $(refusal_note "$result" "$WORK/g.err")"
      return 1
    fi
    echo 'INVALID: generic ivar failed outside its expected refusal'
    cat "$WORK/g.out" "$WORK/g.err"
    return 2
  fi
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); exit !(a[2] == b[2] && a[2] > 0) }' "$WORK/g.out"
}
if generic_ivar_check; then
  : > "$WORK/generic-ivar.baseline"
  prove_mutation "a generic class instance has no instance variables" "$REPO/src/compiler/lower/instance_var.iyi" \
    "  if owner.is_a?(GenericClassInstanceType)" \
    "  if false" -- generic_ivar_check || status=1
else
  echo 'FAIL: generic instance-variable baseline differs'
  status=1
fi
pointerof_ivar_check() {
  "$IYI" build -o "$WORK_NATIVE/port-pivar$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/pivar.build.log" 2>&1 || { cat "$WORK/pivar.build.log"; return 2; }
  "$WORK/port-pivar$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_pointerof_ivar.iyi" "$WORK_NATIVE/lower_pointerof_ivar.oracle.ll" > "$WORK/pivar.out" 2> "$WORK/pivar.err" || { cat "$WORK/pivar.err"; return 2; }
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); exit !(a[2] == b[2] && a[2] > 0) }' "$WORK/pivar.out"
}
if ! pointerof_ivar_check; then
  echo "FAIL: lower_pointerof_ivar does not match the hosted module (the baseline of the proof below)"
  awk 'NR<=8' "$WORK/pivar.err" "$WORK/pivar.out"
  status=1
fi
prove_mutation "pointerof of an instance variable returns self" "$REPO/src/compiler/lower/instance_var.iyi" \
  "  low.last = instance_var_pointer(low, owner.as(Type), node.name, self_var.as(LowerVar).pointer)" \
  "  low.last = self_var.as(LowerVar).pointer" -- pointerof_ivar_check || status=1
struct_class_var_check() {
  "$IYI" build -o "$WORK_NATIVE/port-struct-cvar$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/struct-cvar.build.log" 2>&1 || { cat "$WORK/struct-cvar.build.log"; return 2; }
  "$WORK/port-struct-cvar$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_struct_class_var.iyi" "$WORK_NATIVE/lower_struct_class_var.oracle.ll" > "$WORK/struct-cvar.out" 2> "$WORK/struct-cvar.err" || { cat "$WORK/struct-cvar.err"; return 2; }
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/struct-cvar.out"
}
if struct_class_var_check; then
  prove_mutation "an address-valued struct receiver is spilled again" "$REPO/src/compiler/lower/instance_var.iyi" \
    '  return value if passed_by_value?(st) && value.type.pointer?' \
    '  return value if false' -- struct_class_var_check || status=1
  prove_mutation "a global first-field address is not folded" "$REPO/src/compiler/lower/instance_var.iyi" \
    '  return pointer if index == 0 && pointer.is_a?(Global)' \
    '  return pointer if false' -- struct_class_var_check || status=1
else
  echo "FAIL: struct class-variable receiver does not match the hosted module"
  awk 'NR<=8' "$WORK/struct-cvar.err" "$WORK/struct-cvar.out" "$WORK/struct-cvar.build.log"
  status=1
fi
bare_return_check() {
  "$IYI" build -o "$WORK_NATIVE/port-return$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/return.build.log" 2>&1 || { cat "$WORK/return.build.log"; return 2; }
  "$WORK/port-return$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_return_bare.iyi" "$WORK_NATIVE/lower_return_bare.oracle.ll" > "$WORK/return.out" 2> "$WORK/return.err" || { cat "$WORK/return.err"; return 2; }
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); exit !(a[2] == b[2] && a[2] > 0) }' "$WORK/return.out"
}
if bare_return_check; then
  prove_mutation "a bare return skips the Nil upcast" "$REPO/src/compiler/lower/lower.iyi" \
    "    returned = upcast(low, llvm_nil(low), nil_type, ret_type.as(Type))" \
    "    returned = llvm_nil(low)" -- bare_return_check || status=1
else
  echo "FAIL: unmutated bare return does not match the hosted module"
  status=1
fi
visibility_check() {
  "$IYI" build -o "$WORK_NATIVE/port-vis$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/vis.build.log" 2>&1 || { cat "$WORK/vis.build.log"; return 2; }
  "$WORK/port-vis$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_visibility.iyi" "$WORK_NATIVE/lower_visibility.oracle.ll" > "$WORK/vis.out" 2> "$WORK/vis.err"
  local result=$?
  if [ "$result" -ne 0 ]; then
    if expected_refusal "$result" "$WORK/vis.err" src/compiler/lower/pending.iyi 'visibility wrapper'; then return 1; fi
    cat "$WORK/vis.err"
    return 2
  fi
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/vis.out"
}
if visibility_check; then
  prove_mutation "visibility wrappers do not visit their expression" "$REPO/src/compiler/lower/lower.iyi" \
    '    codegen_node(low, node.as(VisibilityModifier).exp)' \
    '    pending_visit_node("visibility wrapper")' -- visibility_check || status=1
else
  echo "FAIL: visibility wrapper fixture does not match the hosted module"
  awk 'NR<=8' "$WORK/vis.err" "$WORK/vis.out" "$WORK/vis.build.log"
  status=1
fi
visibility_macro_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/port-vis-macro$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/vis-macro.build.log" 2>&1; then
    cat "$WORK/vis-macro.build.log" | tee "$WORK/vis-macro.invalid"
    return 2
  fi
  local fixture
  for fixture in lower_visibility_macro lower_macro_expansions; do
    "$WORK/port-vis-macro$EXE" lower "$REPO_NATIVE/bench/fixtures/$fixture.iyi" "$WORK_NATIVE/$fixture.oracle.ll" > "$WORK/vis-macro.out" 2> "$WORK/vis-macro.err" || { cat "$WORK/vis-macro.err"; return 2; }
    awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/vis-macro.out" || return 1
  done
}
if visibility_macro_check; then
  prove_mutation "an expanded macro is not lowered" "$REPO/src/compiler/lower/lower.iyi" \
    '    if expanded = low.analysed.expansions[node]?
      codegen_part(low, macro_address, expanded)' \
    '    if expanded = low.analysed.expansions[node]?
      nil' -- visibility_macro_check || status=1
else
  echo "FAIL: wrapped macro fixture does not match the hosted module"
  awk 'NR<=8' "$WORK/vis-macro.err" "$WORK/vis-macro.out" "$WORK/vis-macro.build.log"
  status=1
fi
if [ -e "$WORK/vis-macro.invalid" ]; then
  echo "FAIL: the expanded-macro mutant did not compile"
  status=1
fi
atomic_return_check() {
  "$IYI" build -o "$WORK_NATIVE/port-atomic-return$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/atomic-return.build.log" 2>&1 || { cat "$WORK/atomic-return.build.log"; return 2; }
  "$WORK/port-atomic-return$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_atomic_return.iyi" "$WORK_NATIVE/lower_atomic_return.oracle.ll" > "$WORK/atomic-return.out" 2> "$WORK/atomic-return.err" || { cat "$WORK/atomic-return.err"; return 2; }
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/atomic-return.out"
}
if atomic_return_check; then
  prove_mutation "a by-value return skips loading the aggregate" "$REPO/src/compiler/lower/fun.iyi" \
    '  converted = to_rhs(low, converted, return_type.as(Type)) if converted.type.pointer?' \
    '  converted = to_rhs(low, converted, return_type.as(Type)) if false' -- atomic_return_check || status=1
else
  echo "FAIL: atomic aggregate return does not match the hosted module"
  awk 'NR<=8' "$WORK/atomic-return.err" "$WORK/atomic-return.out" "$WORK/atomic-return.build.log"
  status=1
fi
array_expansion_check() {
  "$IYI" build -o "$WORK_NATIVE/port-array$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/array.build.log" 2>&1 || { cat "$WORK/array.build.log"; return 2; }
  "$WORK/port-array$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_expanded_array.iyi" "$WORK_NATIVE/lower_expanded_array.oracle.ll" > "$WORK/array.out" 2> "$WORK/array.err"
  local result=$?
  if [ "$result" -ne 0 ]; then
    if expected_refusal "$result" "$WORK/array.err" src/compiler/lower/pending.iyi 'lower: visit\(ArrayLiteral\)'; then return 1; fi
    cat "$WORK/array.err"
    return 2
  fi
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/array.out"
}
if array_expansion_check; then
  prove_mutation "an array literal ignores its typed expansion" "$REPO/src/compiler/lower/lower.iyi" \
    '  if node.is_a?(ArrayLiteral)' \
    '  if false' -- array_expansion_check || status=1
else
  echo "FAIL: array expansion fixture does not match the hosted module"
  awk 'NR<=8' "$WORK/array.err" "$WORK/array.out" "$WORK/array.build.log"
  status=1
fi
interpolation_check() {
  "$IYI" build -o "$WORK_NATIVE/port-interpolation$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/interpolation.build.log" 2>&1 || { cat "$WORK/interpolation.build.log"; return 2; }
  "$WORK/port-interpolation$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_interpolation.iyi" "$WORK_NATIVE/lower_interpolation.oracle.ll" > "$WORK/interpolation.out" 2> "$WORK/interpolation.err"
  local result=$?
  if [ "$result" -ne 0 ]; then
    if expected_refusal "$result" "$WORK/interpolation.err" src/compiler/lower/pending.iyi 'lower: visit\(StringInterpolation\)'; then return 1; fi
    cat "$WORK/interpolation.err"
    return 2
  fi
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/interpolation.out"
}
if interpolation_check; then
  prove_mutation "an interpolation ignores its typed expansion" "$REPO/src/compiler/lower/lower.iyi" \
    '  if node.is_a?(StringInterpolation)' \
    '  if false' -- interpolation_check || status=1
else
  echo "FAIL: interpolation fixture does not match the hosted module"
  awk 'NR<=8' "$WORK/interpolation.err" "$WORK/interpolation.out" "$WORK/interpolation.build.log"
  status=1
fi
interpolation_constant_check() {
  "$IYI" build -o "$WORK_NATIVE/port-interpolation-constant$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/interpolation-constant.build.log" 2>&1 || { cat "$WORK/interpolation-constant.build.log"; return 2; }
  "$WORK/port-interpolation-constant$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_interpolation_constant.iyi" "$WORK_NATIVE/lower_interpolation_constant.oracle.ll" > "$WORK/interpolation-constant.out" 2> "$WORK/interpolation-constant.err" || { cat "$WORK/interpolation-constant.err"; return 2; }
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/interpolation-constant.out"
}
if interpolation_constant_check; then
  prove_mutation "a constant interpolation is not folded" "$REPO/src/compiler/lower/lower.iyi" \
    '    if constant = interpolation_constant(low, node.as(StringInterpolation))' \
    '    if constant = (false ? interpolation_constant(low, node.as(StringInterpolation)) : nil)' -- interpolation_constant_check || status=1
else
  echo "FAIL: constant interpolation fixture does not match the hosted module"
  awk 'NR<=8' "$WORK/interpolation-constant.err" "$WORK/interpolation-constant.out" "$WORK/interpolation-constant.build.log"
  status=1
fi
named_tuple_check() {
  "$IYI" build -o "$WORK_NATIVE/port-named-tuple$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/named-tuple.build.log" 2>&1 || { cat "$WORK/named-tuple.build.log"; return 2; }
  "$WORK/port-named-tuple$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_named_tuple.iyi" "$WORK_NATIVE/lower_named_tuple.oracle.ll" > "$WORK/named-tuple.out" 2> "$WORK/named-tuple.err" || { cat "$WORK/named-tuple.err"; return 2; }
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/named-tuple.out"
}
if named_tuple_check; then
  prove_mutation "named tuple literal reverses entry evaluation" "$REPO/src/compiler/lower/lower.iyi" \
    '  node.entries.each do |entry|' \
    '  node.entries.reverse_each do |entry|' -- named_tuple_check || status=1
else
  echo "FAIL: named tuple fixture does not match the hosted module"
  awk 'NR<=8' "$WORK/named-tuple.err" "$WORK/named-tuple.out" "$WORK/named-tuple.build.log"
  status=1
fi
while_true_check() {
  "$IYI" build -o "$WORK_NATIVE/port-while-true$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/while-true.build.log" 2>&1 || { cat "$WORK/while-true.build.log"; return 2; }
  "$WORK/port-while-true$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_while_true.iyi" "$WORK_NATIVE/lower_while_true.oracle.ll" > "$WORK/while-true.out" 2> "$WORK/while-true.err" || { cat "$WORK/while-true.err"; return 2; }
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/while-true.out"
}
if while_true_check; then
  prove_mutation "an endless loop emits a conditional" "$REPO/src/compiler/lower/lower.iyi" \
    '  if cond.is_a?(BoolLiteral) && cond.as(BoolLiteral).value' \
    '  if false && cond.is_a?(BoolLiteral) && cond.as(BoolLiteral).value' -- while_true_check || status=1
else
  echo "FAIL: endless loop fixture differs from hosted"
  awk 'NR<=8' "$WORK/while-true.err" "$WORK/while-true.out" "$WORK/while-true.build.log"
  status=1
fi
case_expansion_check() {
  "$IYI" build -o "$WORK_NATIVE/port-case$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/case.build.log" 2>&1 || { cat "$WORK/case.build.log"; return 2; }
  local result=0
  "$WORK/port-case$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_case.iyi" "$WORK_NATIVE/lower_case.oracle.ll" > "$WORK/case.out" 2> "$WORK/case.err" || result=$?
  if [ "$result" -ne 0 ]; then
    if [ -f "$WORK/case.baseline" ] && expected_refusal "$result" "$WORK/case.err" src/compiler/lower/pending.iyi '^lower: visit\(Case\) \(hosted codegen\.cr\) is not ported yet$'; then
      echo "decisive: $(refusal_note "$result" "$WORK/case.err")"
      return 1
    fi
    echo 'INVALID: case fixture failed outside its expected refusal'
    cat "$WORK/case.out" "$WORK/case.err"
    return 2
  fi
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/case.out"
}
if case_expansion_check; then
  : > "$WORK/case.baseline"
  prove_mutation "case expansion is not visited" "$REPO/src/compiler/lower/lower.iyi" \
    '  if node.is_a?(Case)' '  if false && node.is_a?(Case)' -- case_expansion_check || status=1
else
  echo "FAIL: case fixture does not match the hosted module"
  awk 'NR<=8' "$WORK/case.err" "$WORK/case.out" "$WORK/case.build.log"
  status=1
fi
union_read_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/port-union-read$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/union-read.build.log" 2>&1; then
    cat "$WORK/union-read.build.log" | tee "$WORK/union-read.invalid"
    return 2
  fi
  "$WORK/port-union-read$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_union_read.iyi" "$WORK_NATIVE/lower_union_read.oracle.ll" > "$WORK/union-read.out" 2> "$WORK/union-read.err" || { cat "$WORK/union-read.err"; return 2; }
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/union-read.out"
}
if union_read_check; then
  prove_mutation "a narrowed union read keeps its storage type" "$REPO/src/compiler/lower/lower.iyi" \
    '  low.last = downcast(low, v.pointer, read_type.as(Type), v.type, v.already_loaded)' \
    '  low.last = downcast(low, v.pointer, v.type, v.type, v.already_loaded)' -- union_read_check || status=1
else
  echo "FAIL: union read fixture does not match the hosted module"
  awk 'NR<=8' "$WORK/union-read.err" "$WORK/union-read.out" "$WORK/union-read.build.log"
  status=1
fi
# This is a native behavioral check: a broken driver or invalid mutant must not
# be counted as a caught mutation.
aggregate_store_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/port-aggregate-store$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/aggregate-store.build.log" 2>&1; then
    cat "$WORK/aggregate-store.build.log"
    touch "$WORK/aggregate-store.invalid"
    return 2
  fi
  "$WORK/port-aggregate-store$EXE" emit "$REPO_NATIVE/bench/fixtures/lowcast_struct_union.iyi" "$WORK_NATIVE/aggregate-store.ll" > "$WORK/aggregate-store.ir" 2> "$WORK/aggregate-store.err" || { cat "$WORK/aggregate-store.err"; touch "$WORK/aggregate-store.invalid"; return 2; }
  "$WORK/compile_native$EXE" "$WORK_NATIVE/aggregate-store.ir" -o "$WORK_NATIVE/aggregate-store.native" > "$WORK/aggregate-store.native.log" 2>&1 || { cat "$WORK/aggregate-store.native.log"; touch "$WORK/aggregate-store.invalid"; return 2; }
  if [ "$HOST_ID" != darwin-arm64 ]; then
    if [ ! -f "$WORK/aggregate-store.baseline.ir" ]; then cp "$WORK/aggregate-store.ir" "$WORK/aggregate-store.baseline.ir"; return 0; fi
    cmp -s "$WORK/aggregate-store.baseline.ir" "$WORK/aggregate-store.ir"
    return $?
  fi
  codesign -v --strict "$WORK/aggregate-store.native" > /dev/null 2>&1 || { echo "  lowcast_struct_union: FAIL, native signature invalid"; touch "$WORK/aggregate-store.invalid"; return 2; }
  timeout 30 "$WORK/aggregate-store.native" > "$WORK/aggregate-store.native.out" 2>&1; local ns=$?
  timeout 30 "$WORK/aggregate-store.hosted$EXE" > "$WORK/aggregate-store.hosted.out" 2>&1; local hs=$?
  if [ "$hs" -ne 7 ] || { [ "$ns" -ne 7 ] && [ "$ns" -ne 200 ]; }; then
    touch "$WORK/aggregate-store.invalid"
    return 2
  fi
  [ "$ns" = "$hs" ] && cmp -s "$WORK/aggregate-store.native.out" "$WORK/aggregate-store.hosted.out"
}
aggregate_target=()
aggregate_output="$WORK_NATIVE/aggregate-store.hosted$EXE"
if [ "$HOST_ID" != darwin-arm64 ]; then
  aggregate_target=(--cross-compile --target aarch64-apple-darwin)
  aggregate_output="$WORK_NATIVE/aggregate-store.o"
  host_limited 'aggregate store: AArch64 Mach-O signature and runtime result require macOS arm64'
fi
if "$IYI" build ${aggregate_target[@]+"${aggregate_target[@]}"} --prelude empty --emit llvm-ir --no-debug -o "$aggregate_output" "$REPO_NATIVE/bench/fixtures/lowcast_struct_union.iyi" > "$WORK/aggregate-store.hosted.log" 2>&1 &&
   [ -s "$WORK/aggregate-store.ll" ] && aggregate_store_check; then
  prove_mutation "aggregate store preserves the loaded value" "$REPO/src/compiler/lower/lower.iyi" \
    '      stored = load_aligned(low, low.typer.llvm_type(vt), v)' \
    '      stored = low.builder.const_zero(low.typer.llvm_type(vt))' -- aggregate_store_check || status=1
  if [ -e "$WORK/aggregate-store.invalid" ]; then
    echo "FAIL: aggregate store mutant did not compile or exit meaningfully"
    status=1
  fi
else
  echo "FAIL: aggregate store baseline differs from hosted"
  awk 'NR<=12' "$WORK/aggregate-store.hosted.log" "$WORK/aggregate-store.err"
  status=1
fi
tuple_literal_check() {
  "$IYI" build -o "$WORK_NATIVE/port-tuple$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/tuple.build.log" 2>&1 || { cat "$WORK/tuple.build.log"; return 2; }
  local result=0
  "$WORK/port-tuple$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_tuple_literal.iyi" "$WORK_NATIVE/lower_tuple_literal.oracle.ll" > "$WORK/tuple.out" 2> "$WORK/tuple.err" || result=$?
  if [ "$result" -ne 0 ]; then
    if core_expected_refusal "$result" "$WORK/tuple.err" lower_tuple_literal src/compiler/lower/pending.iyi '^lower: visit\(assign Int32 to Int64 \(hosted assign_distinct, not ported\)\) \(hosted codegen\.cr\) is not ported yet$'; then return 1; fi
    echo 'INVALID: tuple fixture failed outside the expected refusal'
    cat "$WORK/tuple.out" "$WORK/tuple.err"
    return 2
  fi
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/tuple.out"
}
if tuple_literal_check; then
  prove_mutation "tuple literal reverses entry evaluation" "$REPO/src/compiler/lower/lower.iyi" \
    '  node.elements.each_with_index do |element, index|' \
    '  node.elements.reversed.each_with_index do |element, index|' -- tuple_literal_check || status=1
else
  echo "FAIL: tuple literal fixture does not match the hosted module"
  awk 'NR<=8' "$WORK/tuple.err" "$WORK/tuple.out" "$WORK/tuple.build.log"
  status=1
fi
tuple_storage_check() {
  "$IYI" build -o "$WORK_NATIVE/port-tuple-storage$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/tuple-storage.build.log" 2>&1 || { cat "$WORK/tuple-storage.build.log"; return 2; }
  "$WORK/port-tuple-storage$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_tuple_storage.iyi" "$WORK_NATIVE/lower_tuple_storage.oracle.ll" > "$WORK/tuple-storage.out" 2> "$WORK/tuple-storage.err" || { cat "$WORK/tuple-storage.err"; return 2; }
  awk '/^SUMMARY/ { split($2,a,"="); split($3,b,"="); split($4,c,"="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/tuple-storage.out"
}
if ! tuple_storage_check; then
  echo "FAIL: lower_tuple_storage does not match the hosted module (the baseline of the proof below)"
  awk 'NR<=8' "$WORK/tuple-storage.err" "$WORK/tuple-storage.out"
  status=1
fi
prove_mutation "a tuple literal loses its storage pointer" "$REPO/src/compiler/lower/lower.iyi" \
  '  low.needs_value = wants
  low.last = tuple
end

pub def codegen_node' '  low.needs_value = wants
  low.last = load_aligned(low, ir_type, tuple)
end

pub def codegen_node' -- tuple_storage_check || status=1
tuple_entry_check() {
  "$IYI" build -o "$WORK_NATIVE/port-tuple-entry$EXE" "$REPO_NATIVE/bench/selfhost_lower_core_exercise.iyi" > "$WORK/tuple-entry.build.log" 2>&1 || { cat "$WORK/tuple-entry.build.log"; return 2; }
  "$WORK/port-tuple-entry$EXE" emit "$REPO_NATIVE/bench/fixtures/lower_tuple.iyi" "$WORK_NATIVE/lower_tuple.oracle.ll" > "$WORK/tuple-entry.ir" 2> "$WORK/tuple-entry.err" || { cat "$WORK/tuple-entry.err"; return 2; }
  local verify_status=0
  "$WORK/compile_native$EXE" "$WORK_NATIVE/tuple-entry.ir" -o "$WORK_NATIVE/tuple-entry.native" > "$WORK/tuple-entry.native.out.log" 2>"$WORK/tuple-entry.native.log" || verify_status=$?
  if [ "$verify_status" -ne 0 ]; then
    if [ "$verify_status" -eq 1 ] && [ -f "$WORK/tuple-entry.baseline" ] &&
       grep -Fq '@__crystal_main' "$WORK/tuple-entry.ir" &&
       grep -Fxq "iyi-compile-native: $WORK_NATIVE/tuple-entry.ir: in function __crystal_main: @__crystal_main uses the C convention but returns %\"Tuple(Int32, Int32)\"" "$WORK/tuple-entry.native.log" &&
       grep -Fxq "iyi-compile-native: $WORK_NATIVE/tuple-entry.ir: in function main: a C-convention call returns %\"Tuple(Int32, Int32)\"" "$WORK/tuple-entry.native.log" &&
       grep -Fxq "iyi-compile-native: $WORK_NATIVE/tuple-entry.ir: the IR is not well formed" "$WORK/tuple-entry.native.log" &&
       ! grep -Eiq 'panic|BUG:' "$WORK/tuple-entry.native.out.log" "$WORK/tuple-entry.native.log"; then
      echo 'decisive: lower_tuple __crystal_main aggregate return rejected under C convention'
      return 1
    fi
    echo 'INVALID: tuple entry did not reach the expected native-IR verifier rejection'
    cat "$WORK/tuple-entry.native.out.log" "$WORK/tuple-entry.native.log"
    return 2
  fi
  if [ "$HOST_ID" != darwin-arm64 ]; then
    host_limited 'tuple entry: AArch64 Mach-O runtime calling convention requires macOS arm64; inspecting IR convention'
    # The fixture is built against --prelude empty, whose program entry is __crystal_main.
    grep -Eq '^define .*@__crystal_main\(' "$WORK/tuple-entry.ir" || { echo 'INVALID: no program entry in tuple IR'; return 2; }
    grep -Eq '^define .*iyicc .*@__crystal_main\(' "$WORK/tuple-entry.ir"
    return $?
  fi
  codesign -v --strict "$WORK/tuple-entry.native" > /dev/null 2>&1 || { echo "  lower_tuple: FAIL, native signature invalid"; return 2; }
  run_fixture_status "$WORK/tuple-entry.native" "$WORK/tuple-entry.native.out" "$WORK/tuple-entry.native.status" || return 2
  run_fixture_status "$WORK/lower_tuple$EXE" "$WORK/tuple-entry.hosted.out" "$WORK/tuple-entry.hosted.status" || return 2
  local ns hs
  ns="$(< "$WORK/tuple-entry.native.status")"
  hs="$(< "$WORK/tuple-entry.hosted.status")"
  [ "$ns" = "$hs" ] && cmp -s "$WORK/tuple-entry.native.out" "$WORK/tuple-entry.hosted.out"
}
if tuple_entry_check; then
  : > "$WORK/tuple-entry.baseline"
  prove_mutation "a bare aggregate entry uses the C convention" "$REPO/src/compiler/lower/lower.iyi" \
    '  fn.call_convention = CallConv::Iyi' \
    '  fn.call_convention = CallConv::C' -- tuple_entry_check || status=1
else
  echo "FAIL: tuple entry does not run to the hosted result"
  awk 'NR<=8' "$WORK/tuple-entry.err" "$WORK/tuple-entry.build.log" "$WORK/tuple-entry.native.log"
  status=1
fi
entry_oracle_check() {
  local lib="$REPO/bench/lib/lower_oracle.sh"
  local text rewritten
  text="$(bash -c '. "$1"; awk "$CALL_TYPES" "$2"' _ "$lib" "$WORK/lower_tuple.ll")" || return 1
  printf '%s\n' "$text" > "$WORK/entry-rewritten.ll"
  "$WORK/port$EXE" lower "$REPO_NATIVE/bench/fixtures/lower_tuple.iyi" "$WORK_NATIVE/entry-rewritten.ll" > "$WORK/entry-rewritten.out" 2>&1 || { cat "$WORK/entry-rewritten.out"; return 2; }
  awk '/^SUMMARY/ { split($2, a, "="); split($3, b, "="); split($4, c, "="); exit !(a[2] == b[2] && a[2] > 0 && c[2] == 1) }' "$WORK/entry-rewritten.out" || return 1
  rewritten="$(bash -c '. "$1"; awk "$CALL_TYPES" <<'"'"'EOF'"'"'
define internal void @__iyi_main(i32 %argc, ptr %argv) {
  call void @__iyi_main(i32 %argc, ptr %argv)
  invoke void @__crystal_main(i32 %argc, ptr %argv) #1 to label %ok unwind label %rescue
EOF' _ "$lib")" || return 1
  [[ "$rewritten" == *'define internal iyicc void @__iyi_main('* ]] &&
    [[ "$rewritten" == *'call iyicc void (i32, ptr) @__iyi_main('* ]] &&
    [[ "$rewritten" == *'invoke iyicc void (i32, ptr) @__crystal_main(i32 %argc, ptr %argv) to label %ok unwind label %rescue'* ]]
}
if entry_oracle_check; then
  prove_mutation "the oracle leaves the entry definition in the C convention" "$REPO/bench/lib/lower_oracle.sh" \
    ' || line ~ /^define .* @(__crystal_main|__iyi_main)\(/' '' -- entry_oracle_check || status=1
else
  echo "FAIL: entry oracle normalization differs on lower_tuple or its call forms"
  status=1
fi




# naming lane (mangled_name)
# The program-level lower of lower_name_owner waits: call.iyi refuses a call inherited
# from a superclass. The name itself is the hosted symbol, probed on the def alone.
name_owner_result() {
  local out="$1" err="$2" result="$3"
  if [ "$result" -eq 0 ] && grep -Fxq 'NAME-OWNER MATCH' "$out"; then
    : > "$out.baseline"
    return 0
  fi
  if [ "$result" -eq 1 ] && [ -f "$out.baseline" ] && [ ! -s "$err" ] &&
     grep -Eq '^NAME-OWNER MISMATCH port=.+ hosted=.+$' "$out"; then
    grep '^NAME-OWNER MISMATCH ' "$out" | while IFS= read -r line; do echo "decisive: $line"; done
    return 1
  fi
  echo 'INVALID: name-owner probe did not report its expected comparison'
  cat "$out" "$err"
  return 2
}
name_owner_check() {
  "$IYI" build -o "$WORK_NATIVE/name-port$EXE" "$REPO_NATIVE/bench/selfhost_lower_name_owner.iyi" > "$WORK/name.build.log" 2>&1 || { cat "$WORK/name.build.log"; return 2; }
  local result=0
  "$WORK/name-port$EXE" "$REPO_NATIVE/bench/fixtures/lower_name_owner.iyi" "$WORK_NATIVE/lower_name_owner.oracle.ll" > "$WORK/name.out" 2> "$WORK/name.err" || result=$?
  name_owner_result "$WORK/name.out" "$WORK/name.err" "$result"
}
echo
echo "== naming lane (mangled_name)"
if name_owner_check; then
  echo "  lower_name_owner: *Child^Base#flag<Int32>:Int32"
else
  echo "  lower_name_owner: the defining-owner segment differs from the hosted symbol"
  awk 'NR<=8' "$WORK/name.err" "$WORK/name.out" "$WORK/name.build.log"
  status=1
fi
prove_mutation "an inherited method drops its defining owner" "$REPO/src/compiler/lower/fun.iyi" \
  'shown + "^" + defined_spell' \
  'shown' -- name_owner_check || status=1

name_metaclass_check() {
  "$IYI" build -o "$WORK_NATIVE/name-meta-port$EXE" "$REPO_NATIVE/bench/selfhost_lower_name_owner.iyi" > "$WORK/name-meta.build.log" 2>&1 || { cat "$WORK/name-meta.build.log"; return 2; }
  local result=0
  "$WORK/name-meta-port$EXE" "$REPO_NATIVE/bench/fixtures/lower_name_metaclass.iyi" "$WORK_NATIVE/lower_name_metaclass.oracle.ll" metaclass > "$WORK/name-meta.out" 2> "$WORK/name-meta.err" || result=$?
  name_owner_result "$WORK/name-meta.out" "$WORK/name-meta.err" "$result"
}
if name_metaclass_check; then
  echo "  lower_name_metaclass: *NameOwner::class_flag<Int32>:Int32"
else
  echo "  lower_name_metaclass: metaclass name differs from the hosted symbol"
  awk 'NR<=8' "$WORK/name-meta.err" "$WORK/name-meta.out" "$WORK/name-meta.build.log"
  status=1
fi
prove_mutation "a metaclass is named as an instance" "$REPO/src/compiler/lower/fun.iyi" \
  '      if st.is_a?(MetaclassType)' \
  '      if false' -- name_metaclass_check || status=1

name_return_check() {
  "$IYI" build -o "$WORK_NATIVE/name-return-port$EXE" "$REPO_NATIVE/bench/selfhost_lower_name_owner.iyi" > "$WORK/name-return.build.log" 2>&1 || { cat "$WORK/name-return.build.log"; return 2; }
  local result=0
  "$WORK/name-return-port$EXE" "$REPO_NATIVE/bench/fixtures/lower_name_return.iyi" "$WORK_NATIVE/lower_name_return.oracle.ll" return > "$WORK/name-return.out" 2> "$WORK/name-return.err" || result=$?
  name_owner_result "$WORK/name-return.out" "$WORK/name-return.err" "$result"
}
if name_return_check; then
  echo "  lower_name_return: *NameReturn::write<UInt64>:Nil"
else
  echo "  lower_name_return: declared return differs from the hosted symbol"
  awk 'NR<=8' "$WORK/name-return.err" "$WORK/name-return.out" "$WORK/name-return.build.log"
  status=1
fi
prove_mutation "the probe names the body type instead of the def type" "$REPO/src/compiler/lower/lower.iyi" \
  '  result_t = analysed.type_of?(target) || body_t' \
  '  result_t = body_t' -- name_return_check || status=1

name_generic_check() {
  "$IYI" build -o "$WORK_NATIVE/name-generic-port$EXE" "$REPO_NATIVE/bench/selfhost_lower_name_owner.iyi" > "$WORK/name-generic.build.log" 2>&1 || { cat "$WORK/name-generic.build.log"; return 2; }
  local result=0
  "$WORK/name-generic-port$EXE" "$REPO_NATIVE/bench/fixtures/lower_name_generic.iyi" "$WORK_NATIVE/lower_name_generic.oracle.ll" generic > "$WORK/name-generic.out" 2> "$WORK/name-generic.err" || result=$?
  name_owner_result "$WORK/name-generic.out" "$WORK/name-generic.err" "$result"
}
if name_generic_check; then
  echo "  lower_name_generic: *Box(Int32)^Box(T)#get<Int32>:Int32"
else
  echo "  lower_name_generic: generic defining owner differs from the hosted symbol"
  awk 'NR<=8' "$WORK/name-generic.err" "$WORK/name-generic.out" "$WORK/name-generic.build.log"
  status=1
fi
prove_mutation "a generic instance drops its defining generic owner" "$REPO/src/compiler/lower/fun.iyi" \
  '  if receiver.is_a?(GenericInstanceType)' \
  '  if false' -- name_generic_check || status=1

name_pointer_check() {
  "$IYI" build -o "$WORK_NATIVE/name-pointer-port$EXE" "$REPO_NATIVE/bench/selfhost_lower_name_owner.iyi" > "$WORK/name-pointer.build.log" 2>&1 || { cat "$WORK/name-pointer.build.log"; return 2; }
  local result=0
  "$WORK/name-pointer-port$EXE" "$REPO_NATIVE/bench/fixtures/lower_name_pointer_union.iyi" "$WORK_NATIVE/lower_name_pointer_union.oracle.ll" pointer > "$WORK/name-pointer.out" 2> "$WORK/name-pointer.err" || result=$?
  name_owner_result "$WORK/name-pointer.out" "$WORK/name-pointer.err" "$result"
}
if name_pointer_check; then
  echo "  lower_name_pointer_union: *pass_pointer<Pointer(Int32 | Nil)>:Pointer(Int32 | Nil)"
else
  echo "  lower_name_pointer_union: pointer union name differs from the hosted symbol"
  awk 'NR<=8' "$WORK/name-pointer.err" "$WORK/name-pointer.out" "$WORK/name-pointer.build.log"
  status=1
fi
prove_mutation "a pointer union gains extra parentheses" "$REPO/src/compiler/lower/fun.iyi" \
  'skip_union_parens: true, codegen: true' \
  'skip_union_parens: false, codegen: true' -- name_pointer_check || status=1

name_block_check() {
  local target=() output="$WORK_NATIVE/name-block-oracle$EXE"
  if [ "$HOST_ID" != darwin-arm64 ]; then target=(--cross-compile --target aarch64-apple-darwin); output="$WORK_NATIVE/name-block-oracle.o"; fi
  "$IYI" build ${target[@]+"${target[@]}"} --prelude empty --emit llvm-ir --no-debug -o "$output" "$REPO_NATIVE/bench/fixtures/nameblock_capture.iyi" > "$WORK/name-block.oracle.log" 2>&1 || { cat "$WORK/name-block.oracle.log"; return 2; }
  "$IYI" build -o "$WORK_NATIVE/name-block-port$EXE" "$REPO_NATIVE/bench/selfhost_lower_name_owner.iyi" > "$WORK/name-block.build.log" 2>&1 || { cat "$WORK/name-block.build.log"; return 2; }
  local result=0
  "$WORK/name-block-port$EXE" "$REPO_NATIVE/bench/fixtures/nameblock_capture.iyi" "$WORK_NATIVE/name-block-oracle.ll" block > "$WORK/name-block.out" 2> "$WORK/name-block.err" || result=$?
  name_owner_result "$WORK/name-block.out" "$WORK/name-block.err" "$result"
}
if name_block_check; then
  echo "  nameblock_capture: captured block names match the hosted symbols"
else
  echo "  nameblock_capture: captured block names differ from the hosted symbols"
  for log in "$WORK/name-block.err" "$WORK/name-block.out" "$WORK/name-block.build.log" "$WORK/name-block.oracle.log"; do
    [ ! -f "$log" ] || awk 'NR<=8' "$log"
  done
  status=1
fi
prove_mutation "a captured block loses its ampersand" "$REPO/src/compiler/lower/fun.iyi" \
  '        text << "&" << symbol_type(bt)' \
  '        text << symbol_type(bt)' -- name_block_check || status=1
prove_mutation "a pointer union value stores into a nilable reference union" "$REPO/src/compiler/lower/cast.iyi" \
  '    if TypeQueries.reference_like?(value_type)' \
  '    if !value_type.is_a?(UnionType) && TypeQueries.reference_like?(value_type)' -- lower_core_check lower_nilable_reference_union_assign '^lower: visit\(assign \(Waiter \| Nil\) to \(Fiber \| Waiter \| Nil\) \(union into a non-mixed target, hosted assign_distinct\)\) \(hosted codegen\.cr\) is not ported yet$' || status=1

# A fully annotated definition is checked even when user code never calls it.
# A trait argument is checked against exactly its requirements, via the witness.
# A probe's call that names a macro is hosted's "must be defined before this point" (refuse_definition_macro_later).
definition_probe_refusals() {
  local tool="$1" kind expected result refused=0
  for kind in return trait virtual_union macro_later; do
    case "$kind" in
      return) expected="method ::bad must return String but it is returning Int32" ;;
      trait) expected="undefined method 'length' for IyiDefTypeWitness_Sized" ;;
      virtual_union) expected="method ::bad must return Int32 but it is returning String" ;;
      macro_later) expected="macro 'mac' must be defined before this point but is defined later" ;;
    esac
    rm -f "$WORK/definition-$kind.native"
    timeout 120 "$tool" "$REPO_NATIVE/bench/fixtures/refuse_definition_$kind.iyi" \
      -o "$WORK_NATIVE/definition-$kind.native" --pipeline typed --probe-phase \
      > "$WORK/definition-$kind.log" 2>&1
    result=$?
    if [ "$result" -eq 0 ]; then
      echo "  uncalled $kind definition was accepted"
    elif [ "$result" -eq 1 ] &&
         grep -Fxq "bodies: fail: $expected" "$WORK/definition-$kind.log" &&
         [ ! -e "$WORK/definition-$kind.native" ]; then
      echo "  uncalled $kind definition refused: $expected"
      refused=$((refused + 1))
    else
      echo "  invalid definition-probe result ($kind, exit $result)"
      cat "$WORK/definition-$kind.log"
      return 2
    fi
  done
  [ "$refused" -eq 4 ]
}
definition_probe_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/definition-probes$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" \
    > "$WORK/definition-probes.build.log" 2>&1; then
    cat "$WORK/definition-probes.build.log"
    touch "$WORK/definition-probes.invalid"
    return 2
  fi
  definition_probe_refusals "$WORK/definition-probes$EXE"
}
echo "== Definition-site typing rejects uncalled invalid definitions"
if definition_probe_refusals "$WORK/compile_native$EXE"; then
  prove_mutation "definition-site probes are not prepended" "$REPO/src/compiler/semantic/definition_typing.iyi" \
    '    root.expressions = @probes + root.expressions' \
    '    root.expressions = root.expressions' -- definition_probe_check || status=1
  prove_mutation "a probe's call expands the macro it names" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    if @in_definition_probe && @current_def.nil?' \
    '    if false && @in_definition_probe' -- definition_probe_check || status=1
  if [ -e "$WORK/definition-probes.invalid" ]; then
    echo "FAIL: definition-site typing mutation did not produce a valid compiler result"
    status=1
  fi
else
  echo "FAIL: uncalled invalid definitions did not reach their named refusals"
  status=1
fi

for invalid in "$WORK/m.invalid" "$WORK/union-read.invalid"; do
  if [ -e "$invalid" ]; then
    echo "FAIL: a core mutation did not compile; no behavioral detection was proved"
    cat "$invalid"
    status=1
  fi
done

# The lowering long tail: constructs hosted codegen lowers and the port once refused by name. Each lowtail_* fixture is
# built by hosted and by the port (typed pipeline, iyi prelude, the host's own target) and both programs run; their
# output and status must agree. lowtail_fence is also compared on its module: hosted's fence instructions
# against the port's, sorted, since the two order their functions apart (a fence leaves no trace in a single-threaded
# run). A mutation that makes the port refuse a fixture
# by name is caught as well as one that changes its output.
LOWTAIL_FIXTURES="lowtail_layouts lowtail_symbol lowtail_fence lowtail_next_value lowtail_module_cvar lowtail_module_cvar_includer_refused"
lowtail_fences() { # lowtail_fences FILE: the fence instructions of a module, one per line, sorted
  awk '$1 == "fence" { $1 = ""; sub(/^ /, ""); print }' "$1" | sort
}
# A *_refused fixture is one the port must refuse with LOWTAIL_REFUSED (the includer's copy of a module's class
# variable is not ported); building it, or stopping with anything else, is decisive.
LOWTAIL_REFUSED="which is not a class: its owner is not ported yet"
# lowtail_one TOOL NAME: 0 runs as hosted's, 1 differs or is refused by name (decisive), 2 no verdict.
lowtail_one() {
  local tool="$1" n="$2" fixture="$REPO_NATIVE/bench/fixtures/$2.iyi" w="$WORK/lowtail.$2" hs ps=0
  case "$n" in
    *_refused)
      rm -f "$WORK/lowtail.$n.port$EXE"
      if "$tool" "$fixture" -o "$WORK_NATIVE/lowtail.$n.port$EXE" --pipeline typed --prelude --target "$LOWTAIL_TARGET" > "$w.port.log" 2>&1; then
        echo "decisive: $n was built; it must be refused: $LOWTAIL_REFUSED"
        return 1
      fi
      grep -Fq -- "$LOWTAIL_REFUSED" "$w.port.log" && return 0
      echo "decisive: $n is not refused by name: $(awk 'NR == 1' "$w.port.log")"
      return 1
      ;;
  esac
  if [ ! -f "$w.hosted.status" ]; then
    "$IYI" build -o "$WORK_NATIVE/lowtail.$n.hosted$EXE" "$fixture" > "$w.hosted.log" 2>&1 || { cat "$w.hosted.log"; return 2; }
    hs=0
    "$WORK/lowtail.$n.hosted$EXE" > "$w.hosted.out" 2>&1 || hs=$?
    echo "$hs" > "$w.hosted.status"
  fi
  rm -f "$WORK/lowtail.$n.port$EXE"
  if ! "$tool" "$fixture" -o "$WORK_NATIVE/lowtail.$n.port$EXE" --pipeline typed --prelude --target "$LOWTAIL_TARGET" > "$w.port.log" 2>&1; then
    if grep -q 'is not ported yet' "$w.port.log"; then
      echo "decisive: $n is refused: $(grep -m1 'is not ported yet' "$w.port.log")"
      return 1
    fi
    cat "$w.port.log"
    return 2
  fi
  "$WORK/lowtail.$n.port$EXE" > "$w.port.out" 2>&1 || ps=$?
  if [ "$(cat "$w.hosted.status")" != "$ps" ] || ! cmp -s "$w.hosted.out" "$w.port.out"; then
    echo "decisive: $n: hosted status $(cat "$w.hosted.status") prints $(tr '\n' ' ' < "$w.hosted.out")but the port's status $ps prints $(tr '\n' ' ' < "$w.port.out")"
    return 1
  fi
  if [ "$n" = lowtail_fence ]; then
    if [ ! -s "$w.hosted.fences" ]; then
      "$IYI" build --single-module --emit llvm-ir --no-debug -o "$WORK_NATIVE/lowtail.$n.hosted.o" "$fixture" > "$w.hosted-ir.log" 2>&1 || { cat "$w.hosted-ir.log"; return 2; }
      lowtail_fences "$WORK/lowtail.$n.hosted.ll" > "$w.hosted.fences"
      [ "$(wc -l < "$w.hosted.fences")" -ge 4 ] || { echo "INVALID: hosted's module of $n has fewer than four fences"; return 2; }
    fi
    "$tool" "$fixture" -o "$WORK_NATIVE/lowtail.$n.port.ir" --pipeline typed --prelude --emit ir --target "$LOWTAIL_TARGET" > "$w.port-ir.log" 2>&1 || { cat "$w.port-ir.log"; return 2; }
    lowtail_fences "$WORK/lowtail.$n.port.ir" > "$w.port.fences"
    if ! cmp -s "$w.hosted.fences" "$w.port.fences"; then
      echo "decisive: $n: hosted's fences $(tr '\n' ';' < "$w.hosted.fences") but the port's $(tr '\n' ';' < "$w.port.fences")"
      return 1
    fi
  fi
  return 0
}
lowtail_check() {
  local n rc verdict=0
  "$IYI" build -o "$WORK_NATIVE/lowtail-cn$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/lowtail.build.log" 2>&1 || { cat "$WORK/lowtail.build.log"; return 2; }
  for n in $LOWTAIL_FIXTURES; do
    rc=0
    lowtail_one "$WORK/lowtail-cn$EXE" "$n" || rc=$?
    case "$rc" in 0) ;; 1) verdict=1 ;; *) return 2 ;; esac
  done
  return "$verdict"
}
echo "== The lowering long tail runs as hosted's"
case "$HOST_ID" in
  linux-x86_64|darwin-arm64)
    LOWTAIL_TARGET=aarch64-apple-darwin
    # lowtail_wide_float needs the x86_64 native helpers; the aarch64 selector still refuses a 128-bit to float
    # conversion by name.
    [ "$HOST_ID" = linux-x86_64 ] && LOWTAIL_TARGET=x86_64-unknown-linux-gnu && LOWTAIL_FIXTURES="$LOWTAIL_FIXTURES lowtail_wide_float"
    lowtail_rc=0
    lowtail_check || lowtail_rc=$?
    if [ "$lowtail_rc" -eq 0 ]; then
      echo "  $LOWTAIL_FIXTURES: built by the port and run to hosted's output and status (a *_refused one refused by name)"
      prove_mutation "alignof measures the size" "$REPO/src/compiler/lower/lower.iyi" \
        '  align = subject.is_a?(VoidType) ? 1 : low.typer.align_of(low.typer.llvm_type(subject))' \
        '  align = subject.is_a?(VoidType) ? 1 : low.typer.size_of(low.typer.llvm_type(subject)).to_i32' -- lowtail_check || status=1
      prove_mutation "instance_sizeof and instance_alignof are swapped" "$REPO/src/compiler/lower/lower.iyi" \
        '  value = align ? low.typer.align_of(struct_type).to_i64 : low.typer.size_of(struct_type)' \
        '  value = align ? low.typer.size_of(struct_type) : low.typer.align_of(struct_type).to_i64' -- lowtail_check || status=1
      prove_mutation "Symbol#to_s reads the first symbol" "$REPO/src/compiler/lower/symbols.iyi" \
        '  string_ptr = low.builder.gep(table_type, table.as(Value), [zero, index] of Value)' \
        '  string_ptr = low.builder.gep(table_type, table.as(Value), [zero, zero] of Value)' -- lowtail_check || status=1
      prove_mutation "a fence is dropped" "$REPO/src/compiler/lower/primitives.iyi" \
        '  low.builder.fence(ordering, flag.as(BoolLiteral).value)' '  ordering' -- lowtail_check || status=1
      prove_mutation "a while's next drops its value unevaluated" "$REPO/src/compiler/lower/lower.iyi" \
        '    codegen_node(low, exp.as(ASTNode))
    low.needs_value = wants
    return if block_ended?(low)' \
        '    low.needs_value = wants
    return if block_ended?(low)' -- lowtail_check || status=1
      if [ "$HOST_ID" = linux-x86_64 ]; then
        prove_mutation "checked UInt128 to Float32 raises at Float32::MAX itself" "$REPO/src/compiler/lower/primitives.iyi" \
          'low.builder.icmp(IntPredicate::UGT, value, max_value_as_int)' 'low.builder.icmp(IntPredicate::UGE, value, max_value_as_int)' -- lowtail_check || status=1
        prove_mutation "checked UInt128 to Float32 does not check" "$REPO/src/compiler/lower/primitives.iyi" \
          '      raise_overflow_cond(low, low.builder.icmp(IntPredicate::UGT, value, max_value_as_int))' '      max_value_as_int' -- lowtail_check || status=1
        prove_mutation "a native 128-bit to float conversion drops the sticky bit" "$REPO/src/compiler/native/rt/builtins_text.iyi" \
          'lines << "  %v = or i64 %h, %sticky"' 'lines << "  %v = or i64 %h, 0"' -- lowtail_check || status=1
      fi
      prove_mutation "an includer's read of a module's class variable is a BUG, not a refusal" "$REPO/src/compiler/lower/class_var.iyi" \
        '      refuse_port("lower: class variable #{name} is declared in #{mod.full_name}, which is not a class' \
        '      mod.full_name || refuse_port("lower: class variable #{name} is declared in #{mod.full_name}, which is not a class' -- lowtail_check || status=1
      prove_mutation "a module's own class variable read from its class methods is refused" "$REPO/src/compiler/lower/class_var.iyi" \
        '  own_module_read = !o.class_vars[name]?.nil? && ' '  own_module_read = false && ' -- lowtail_check || status=1
    else
      echo "FAIL: a lowtail_* fixture is refused by the port, or does not run as hosted's"
      status=1
    fi
    ;;
  *) host_limited "selfhost_lower_core_2: the lowtail_* run check needs a host that runs the programs it builds" ;;
esac

echo "== Concurrent GC write barriers"
bash "$REPO/bench/selfhost_lower_gc_barrier_exercise.sh" || status=1

echo
echo
if [ "$status" -eq 0 ]; then
  echo "== ALL LOWER CORE PART 2 CHECKS PASSED"
else
  echo "== SOME LOWER CORE PART 2 CHECKS FAILED"
fi
exit "$status"
