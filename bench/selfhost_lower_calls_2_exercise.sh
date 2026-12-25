#!/usr/bin/env bash
# The second part of the calls gate: the mutation proofs from "a class method through the bare generic name names
# its scope without type variables" on. They were the end of bench/selfhost_lower_calls_exercise.sh until that gate
# took 4,645 s of a Linux shard's 5,400 on a slow runner (run 47488069430).
# bench/selfhost_lower_calls_1_exercise.sh makes the rest. Both share bench/lib/selfhost_lower_calls.sh and run in
# separate workspaces, so this part builds the port driver and compares every fixture with the hosted module before
# its first proof: that comparison writes the hosted modules and the unmutated port's summaries its proofs read.
#
#   bash bench/selfhost_lower_calls_2_exercise.sh
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/selfhost_lower_calls.sh" || exit 1

echo "== 1. Building the port driver"
calls_build_port

echo
echo "== 2. Each fixture: the hosted module against the port's lowering"
calls_fixture_comparison

echo
echo "== 4. Mutation proofs: the gate must catch each patch to the ported code"
if ! lower_calls_check; then
  echo "  baseline: the unmutated port does not match the hosted module, so no mutation below is counted"
  exit 1
fi
driver_assertion_result() {
  local file="$1" result="$2" message="$3" line="$4"
  if [ "$result" -eq 0 ]; then return 0; fi
  if [ "$result" -eq 1 ] &&
     grep -Fxq "iyi: panic: $message" "$file" &&
     tr '\\' '/' < "$file" | grep -Fq "bench/selfhost_lower_calls_exercise.iyi:$line"; then
    return 1
  fi
  echo "INVALID: driver did not reach its expected assertion"
  cat "$file"
  return 2
}

triple_check() {
  "$IYI" build -o "$WORK_NATIVE/triple-mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/triple-mut.build.log" 2>&1 || { invalid_mutation "$WORK/triple-mut.build.log"; return 2; }
  "$WORK/triple-mut$EXE" triple > "$WORK/triple-mut.out" 2>&1
  driver_assertion_result "$WORK/triple-mut.out" "$?" 'macOS target lacks frame pointers' 39
}

prove_mutation "a class method through the bare generic name names its scope without type variables" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    "#{full_name}(#{printed.join(", ")})"' '    full_name' -- lower_calls_check || status=1
prove_mutation "TypeNode#name(generic_args: false) keeps the generic arguments" "$REPO/src/compiler/macros/methods.iyi" \
  '              return MacroId.new(bare)' '              return MacroId.new(name)' -- lower_calls_check || status=1
prove_mutation "a lib call omits the unreachable after NoReturn" "$REPO/src/compiler/lower/call.iyi" \
  "    low.builder.unreachable
    low.last = llvm_nil(low)
  elsif ret.is_a?(NilType)
    low.last = llvm_nil(low)
  elsif ret.is_a?(ProcInstanceType)" "    low.last = llvm_nil(low)
  elsif ret.is_a?(NilType)
    low.last = llvm_nil(low)
  elsif ret.is_a?(ProcInstanceType)" -- lower_calls_check || status=1
prove_mutation "the return after a terminated block is not skipped" "$REPO/src/compiler/lower/fun.iyi" \
  "  return if block_ended?(low)" "  low.last = low.last" -- lower_calls_check || status=1
prove_mutation "a def's unwind table is async on aarch64" "$REPO/src/compiler/lower/fun.iyi" \
  'return "sync"' 'return "async"' -- lower_calls_check || status=1
prove_mutation "a def loses its darwin frame pointers" "$REPO/src/compiler/lower/fun.iyi" \
  '"all", nil) if darwin_triple?(triple)' '"all", nil) if false' -- lower_calls_check || status=1
prove_mutation "a macOS triple loses its frame pointers" "$REPO/src/compiler/lower/fun.iyi" \
  '  triple.includes?("darwin") || triple.includes?("macosx")' '  triple.includes?("darwin")' -- triple_check || status=1
prove_mutation "the printer writes uwtable as an attribute, not uwtable(sync)" "$REPO/src/compiler/ir/printer.iyi" \
  '        return s == "async" ? "uwtable" : "uwtable(" + s + ")"' '        return "uwtable=" + ir_quote(s)' -- lower_calls_check || status=1
prove_mutation "a NoReturn def carries no noreturn attribute" "$REPO/src/compiler/lower/fun.iyi" \
  'Attribute.new("noreturn", 0_u64, nil, nil)' 'Attribute.new("nounwind", 0_u64, nil, nil)' -- lower_calls_check || status=1
prove_mutation "a call to a def passes no arguments" "$REPO/src/compiler/lower/call.iyi" \
  'inst = call_or_invoke(low, function_aux(func), func, args, !low.rescue_block' 'inst = call_or_invoke(low, function_aux(func), func, [] of Value, !low.rescue_block' -- lower_calls_check || status=1
prove_mutation "a NoReturn def call is not followed by unreachable" "$REPO/src/compiler/lower/call.iyi" \
  "  if ret.is_a?(NoReturnType)
    low.builder.unreachable" "  if ret.is_a?(NilType)
    low.builder.unreachable" -- lower_calls_check || status=1
prove_mutation "a block argument is never stored at a yield" "$REPO/src/compiler/lower/block.iyi" \
  "        store_local(low, var.as(LowerVar), exp_types[i], exp_values[i])" "        low.last = low.last" -- lower_calls_check || status=1
prove_mutation "a yield of an expression that never returns is lowered as a yield" "$REPO/src/compiler/lower/block.iyi" \
  "  if node.exps.any? { |exp| (exp_type = low.analysed.type_of?(exp)).nil? || exp_type.is_a?(NoReturnType) }" "  if node.exps.any? { |exp| (exp_type = low.analysed.type_of?(exp)).nil? || exp_type.is_a?(NoReturnType) }
    pending_visit_node(\"a yield of a never-returning expression\")
  end
  if false" -- lower_calls_check '^lower: visit\(a yield of a never-returning expression\) \(hosted codegen\.cr\) is not ported yet$' lowcall_block_yield_noreturn || status=1
prove_mutation "a block argument of the NoReturn type gets no variable" "$REPO/src/compiler/lower/block.iyi" \
  $'  if t.is_a?(NoReturnType)\n    return\n  end\n  if t.is_a?(VoidType)' $'  pending_visit_node("a NoReturn local #{name}") if t.is_a?(NoReturnType)\n  if t.is_a?(VoidType)' -- lower_calls_check '^lower: visit\(a NoReturn local v\) \(hosted codegen\.cr\) is not ported yet$' lowcall_block_yield_noreturn || status=1
prove_mutation "a block call's value is merged as a non-final branch" "$REPO/src/compiler/lower/call.iyi" \
  "  phi.add(low, low.last, true)" "  phi.add(low, low.last, false)" -- lower_calls_check || status=1
prove_mutation "a block call allocates an extra variable" "$REPO/src/compiler/lower/call.iyi" \
  '  allocate_block_vars(low, block, block_ctx.vars, captured)' '  allocate_block_vars(low, block, block_ctx.vars, captured)
  alloca_local(low, block_ctx.vars, "__extra_mutant", low.analysed.program.int32_type)' -- lower_calls_check || status=1
prove_mutation "an inlined def's argument is allocated with the nil type" "$REPO/src/compiler/lower/call.iyi" \
  "      alloca_local(low, vars, arg.name, storage)" "      alloca_local(low, vars, arg.name, low.analysed.program.nil_type)" -- lower_calls_check '^lower: visit\(assign Int32 to Nil \(hosted assign_distinct, not ported\)\) \(hosted codegen\.cr\) is not ported yet$' lowcall_block_args || status=1
prove_mutation "a block branch's value is merged as the last branch" "$REPO/src/compiler/lower/block.iyi" \
  "  phi.add_branch(low, value, false)" "  phi.add_branch(low, value, true)" -- lower_calls_check || status=1
prove_mutation "a block branch's value is dropped" "$REPO/src/compiler/lower/block.iyi" \
  "      value = v.as(Value)" "      value = nil" -- lower_calls_check || status=1
prove_mutation "a block break skips its by-value join conversion" "$REPO/src/compiler/lower/block.iyi" \
  '        value = join_pointer(low, branch, got, join_t)' '        value = branch' -- lower_calls_check || status=1
prove_mutation "a break from a block drops its value" "$REPO/src/compiler/lower/lower.iyi" \
  "    branch_to_phi(low, block_phi.as(BranchPhi), node.exp, jump_target(node, low.current_context.break_target))" "    branch_to_phi(low, block_phi.as(BranchPhi), nil, jump_target(node, low.current_context.break_target))" -- lower_calls_check '^lower: visit\(upcast Nil to Int32 \(hosted cast\.cr: upcast_distinct\)\) \(hosted codegen\.cr\) is not ported yet$' 'lowcall_block_break lowcall_block_break_if' || status=1
prove_mutation "a return from an inlined def drops its value" "$REPO/src/compiler/lower/lower.iyi" \
  "    branch_to_phi(low, rp.as(BranchPhi), node.exp, jump_target(node, low.current_context.return_target))" "    branch_to_phi(low, rp.as(BranchPhi), nil, jump_target(node, low.current_context.return_target))" -- lower_calls_check '^lower: visit\(upcast Nil to Int32 \(hosted cast\.cr: upcast_distinct\)\) \(hosted codegen\.cr\) is not ported yet$' lowcall_block_return_def || status=1
prove_mutation "a method's receiver is not passed to the call" "$REPO/src/compiler/lower/call.iyi" \
  "    out << sv.as(Value)" "    out.size" -- lower_calls_check || status=1
prove_mutation "a method's mangled name has no owner" "$REPO/src/compiler/lower/fun.iyi" \
  '      text << owner_segment(st, name, false, defining) << "#"' '      text << "#"' -- lower_calls_check || status=1
prove_mutation "a block call does not bind self in the inlined def" "$REPO/src/compiler/lower/call.iyi" \
  '      frame.vars["self"] = LowerVar.new(sv.as(Value), st, !self_by_pointer?(st))' '      frame.vars.size' -- lower_calls_check || status=1
prove_mutation "a method's self is not the first parameter" "$REPO/src/compiler/lower/fun.iyi" \
  '    first = 1' '    first = 0' -- lower_calls_check || status=1
prove_mutation "a lib call passes no arguments" "$REPO/src/compiler/lower/call.iyi" \
  'func.call_convention), func, values, !low.rescue_block' 'func.call_convention), func, [] of Value, !low.rescue_block' -- lower_calls_check || status=1
prove_mutation "a lib fun is declared with the iyi calling convention" "$REPO/src/compiler/lower/call.iyi" \
  'made = low.module.add_function(callee, low.module.types.func(params, result, lib_fun.varargs?), CallConv::C)' 'made = low.module.add_function(callee, low.module.types.func(params, result, lib_fun.varargs?), CallConv::Iyi)' -- lower_calls_check || status=1
# The mutant's first failing fixture is lowcall_clib_calloc: a nil result type leaves `a` undefined, which the IR printer
# refuses. lowcall_block_lexical_locals no longer fails under it since a fun the module already defines is called with its
# own type (main-return-type 512505616, as hosted codegen_call_or_invoke).
prove_mutation "a lib call's function type returns nil" "$REPO/src/compiler/lower/call.iyi" \
  'low.module.types.func(params, result, lib_fun.varargs?)' 'low.module.types.func(params, low.typer.llvm_return_type(low.analysed.program.nil_type), lib_fun.varargs?)' -- lower_calls_check '^a value is used but not defined in this function$' lowcall_clib_calloc src/compiler/ir/printer.iyi || status=1
prove_mutation "a lib call's result is declared as an integer (a pointer result is caught)" "$REPO/src/compiler/lower/call.iyi" \
  'low.module.types.func(params, result, lib_fun.varargs?)' 'low.module.types.func(params, low.module.types.int32, lib_fun.varargs?)' -- lower_calls_check || status=1

intrinsic_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/intrinsic_mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/intrinsic_mut.build.log" 2>&1; then
    cat "$WORK/intrinsic_mut.build.log" | tee "$WORK/intrinsic.invalid"
    return 2
  fi
  local result=0
  "$WORK/intrinsic_mut$EXE" lower "$REPO_NATIVE/bench/fixtures/lowcall_clib_intrinsics.iyi" "$WORK_NATIVE/lowcall_clib_intrinsics.oracle.ll" > "$WORK/intrinsic_mut.out" 2> "$WORK/intrinsic_mut.err" || result=$?
  if [ "$result" -ne 0 ]; then
    if [ "${1:-}" = ordinary ] && [ -f "$WORK/intrinsic.baseline" ] &&
       expected_refusal "$result" "$WORK/intrinsic_mut.err" src/compiler/lower/pending.iyi '^lower: the lib fun exit binds exit, which is not an intrinsic the IR accepts \(ir/intrinsics\.iyi intrinsic_match; hosted codegen/ast\.cr llvm_intrinsic\?\)$'; then
      echo "decisive: $(refusal_note "$result" "$WORK/intrinsic_mut.err")"
      return 1
    fi
    echo 'INVALID: intrinsic fixture failed outside its expected refusal'
    cat "$WORK/intrinsic_mut.out" "$WORK/intrinsic_mut.err"
    return 2
  fi
  summary_check "$WORK/intrinsic_mut.out" || return $?
  intrinsic_refusal_checks "$WORK/intrinsic_mut$EXE" > /dev/null
}
if ! intrinsic_check; then
  echo "  LLVM intrinsic baseline failed; mutations cannot prove coverage"
  status=1
else
  : > "$WORK/intrinsic.baseline"
  prove_mutation "an LLVM-named lib fun is called as a C function" "$REPO/src/compiler/lower/call.iyi" \
    '  if real.starts_with?("llvm.")' '  if false' -- intrinsic_check || status=1
  prove_mutation "an ordinary C fun is taken for an LLVM intrinsic" "$REPO/src/compiler/lower/call.iyi" \
    '  if real.starts_with?("llvm.")' '  if true' -- intrinsic_check ordinary || status=1
  prove_mutation "an LLVM binding's declared signature is not checked" "$REPO/src/compiler/lower/call.iyi" \
    '  unless params == signature[1] && result == signature[0]' '  unless true' -- intrinsic_check || status=1
  prove_mutation "a variadic LLVM binding is accepted" "$REPO/src/compiler/lower/call.iyi" \
    '  if lib_fun.varargs?' '  if false' -- intrinsic_check || status=1
fi
if [ -e "$WORK/intrinsic.invalid" ]; then
  echo "  FAIL: an LLVM intrinsic mutation did not compile; no behavioral detection was proved"
  cat "$WORK/intrinsic.invalid"
  status=1
fi

prove_mutation "a class method is named with the instance separator (# not ::)" "$REPO/src/compiler/lower/fun.iyi" \
  '      text << owner_segment(co, name, true, defining) << "::"' '      text << owner_segment(co, name, true, defining) << "#"' -- lower_calls_check || status=1
prove_mutation "a stored struct receiver is passed by value instead of address" "$REPO/src/compiler/lower/instance_var.iyi" \
  '  passed_by_value?(s)' '  false' -- lower_calls_check || status=1
prove_mutation "a virtual struct's method takes its self by value instead of address" "$REPO/src/compiler/lower/instance_var.iyi" \
  '  return false unless s.is_a?(ClassType) || s.is_a?(GenericClassInstanceType) || s.is_a?(VirtualType)' '  return false unless s.is_a?(ClassType) || s.is_a?(GenericClassInstanceType)' -- lower_calls_check || status=1
prove_mutation "a virtual struct's field is read at the union's type id" "$REPO/src/compiler/lower/instance_var.iyi" \
  '      if actual.is_a?(UnionType)' '      if false' -- lower_calls_check || status=1
prove_mutation "an empty (Nop) body is not inlined" "$REPO/src/compiler/lower/call.iyi" \
  'body.is_a?(Nop) || body.is_a?(NilLiteral)' 'body.is_a?(NilLiteral)' -- lower_calls_check || status=1
prove_mutation "a def is emitted with the C calling convention (a struct result is then refused)" "$REPO/src/compiler/lower/fun.iyi" \
  'return CallConv::Iyi if name.starts_with?(safe_mangling(target, "*"))' 'return CallConv::C if name.starts_with?(safe_mangling(target, "*"))' -- lower_calls_check || status=1
prove_mutation "a struct call result is returned as the aggregate, not its spill address (hosted call.cr:707-713)" "$REPO/src/compiler/lower/call.iyi" \
  '        low.last = temp' '        low.last = inst' -- lower_calls_check || status=1
cat > "$WORK/build-filter-probe.iyi" <<'IYI'
import bench/lib/lower_gate::{build_names, normalised_lines}
build = %(@"Crystal::BUILD_COMMIT" = internal global ptr null)
program = %(@"User::VALUE" = internal global ptr null)
text = %(  store ptr @"'compiler'", ptr @"Crystal::BUILD_COMMIT", align 8\n) + build + "\n" + program + "\n"
lines = normalised_lines(text, build_names(text, "::"))
puts "BUILD-GLOBAL=#{lines.includes?(build) ? "present" : "filtered"}"
puts "PROGRAM-GLOBAL=#{lines.includes?(program) ? "kept" : "missing"}"
IYI
build_filter_check() {
  if ! IYI_PATH="$PROBE_IYI_PATH" "$IYI" build -o "$WORK_NATIVE/build-filter-probe$EXE" "$WORK_NATIVE/build-filter-probe.iyi" > "$WORK/build-filter.build.log" 2>&1; then
    echo 'INVALID: build-constant filter probe did not build'
    cat "$WORK/build-filter.build.log"
    return 2
  fi
  if ! "$WORK/build-filter-probe$EXE" > "$WORK/build-filter.out" 2>"$WORK/build-filter.err"; then
    echo 'INVALID: build-constant filter probe failed'
    cat "$WORK/build-filter.out" "$WORK/build-filter.err"
    return 2
  fi
  if ! grep -Fxq 'PROGRAM-GLOBAL=kept' "$WORK/build-filter.out"; then
    echo 'INVALID: ordinary program global was not preserved'
    cat "$WORK/build-filter.out"
    return 2
  fi
  if grep -Fxq 'BUILD-GLOBAL=filtered' "$WORK/build-filter.out"; then return 0; fi
  if [ -f "$WORK/build-filter.baseline" ] && grep -Fxq 'BUILD-GLOBAL=present' "$WORK/build-filter.out"; then
    echo 'decisive: hosted BUILD_COMMIT global was retained by the module filter'
    return 1
  fi
  echo 'INVALID: build-constant filter probe returned an unexpected result'
  cat "$WORK/build-filter.out"
  return 2
}
if build_filter_check; then
  : > "$WORK/build-filter.baseline"
  prove_mutation "a build identity global is kept by the module filter" "$REPO/bench/lib/lower_gate.iyi" \
    'next if stripped.starts_with?("@") && build_constant?(stripped, builds) || stripped.starts_with?("%Nil = type")' 'next if stripped.starts_with?("%Nil = type")' -- build_filter_check || status=1
else
  echo 'FAIL: build-constant filter baseline did not pass'
  status=1
fi
noreturn_phi_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/noreturn_phi$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/noreturn_phi.build.log" 2>&1; then
    invalid_mutation "$WORK/noreturn_phi.build.log"
    return $?
  fi
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/noreturn_phi$EXE" > "$WORK/noreturn_phi.signature.log" 2>&1; then
    invalid_mutation "$WORK/noreturn_phi.signature.log"
    return $?
  fi
  "$WORK/noreturn_phi$EXE" noreturn-phi > "$WORK/noreturn_phi.out" 2>&1
  driver_assertion_result "$WORK/noreturn_phi.out" "$?" 'NoReturn body left an open block' 99
}
if noreturn_phi_check; then
  prove_mutation "a NoReturn body leaves an open block" "$REPO/src/compiler/lower/call.iyi" \
    '  if ret.is_a?(NoReturnType) || body_t.is_a?(NoReturnType)' '  if ret.is_a?(NoReturnType)' -- noreturn_phi_check || status=1
else
  echo "  FAIL: NoReturn phi baseline did not pass"
  status=1
fi
prove_mutation "a top-level fun with a body is emitted with the iyi calling convention" "$REPO/src/compiler/lower/fun.iyi" \
  "  CallConv::C
end" "  CallConv::Iyi
end" -- lower_calls_check || status=1
prove_mutation "an instantiated generic parameter is resolved in program scope" "$REPO/src/compiler/lower/call.iyi" \
  '    param_type = low.analysed.type_of?(def_node.args[i])' '    param_type = def_node.args[i].restriction ? low.analysed.program.lookup_type_node(def_node.args[i].restriction.as(ASTNode), low.analysed.program) : low.analysed.type_of?(def_node.args[i])' -- lower_calls_check || status=1
prove_mutation "generic allocation skips preparing its metaclass receiver" "$REPO/src/compiler/lower/call.iyi" \
  '      type_id_value(low, inst) if inst.is_a?(GenericClassInstanceMetaclassType) && node.generic_receiver' '      type_id_value(low, inst) if false' -- lower_calls_check || status=1
prove_mutation "a computed metaclass receiver is not evaluated" "$REPO/src/compiler/lower/call.iyi" \
  '      unless node.obj.as(ASTNode).is_a?(Path)' '      if false' -- lower_calls_check || status=1
prove_mutation "an inherited call loses its defining owner" "$REPO/src/compiler/lower/call.iyi" \
  '    if defining = low.analysed.program.def_owner(target)' '    if defining = nil' -- lower_calls_check '^lower: visit\(a call to identity inherited from a superclass of Child \(hosted call\.cr: target_def\.owner is the defining type\)\) \(hosted codegen\.cr\) is not ported yet$' lowcall_inherited_owner || status=1
prove_mutation "an inherited dispatch arm loses its defining owner" "$REPO/src/compiler/lower/call.iyi" \
  '        return owner if low.analysed.program.def_owner(target)' '        return owner if false' -- lower_calls_check '^lower: visit\(a call to in\? inherited from a superclass of String \(hosted call\.cr: target_def\.owner is the defining type\)\) \(hosted codegen\.cr\) is not ported yet$' lowcall_dispatch_free_vars || status=1
prove_mutation "a recursive named call targets an untyped clone" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '@call_target_defs[call] = frame.definition' '@call_target_defs[call] = target_def' -- lower_calls_check '^lower: visit\(an untyped instantiated parameter 0 of (recursive_named_mixed|mixed_value) \(hosted call\.cr: prepare_call_args\)\) \(hosted codegen\.cr\) is not ported yet$' 'lowcall_recursive_named_mixed lowcall_recursive_named_mixed_inferred' || status=1
prove_mutation "a named argument key drops its name" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        sized_text(key, named[j].name)' \
  '        nil' -- lower_calls_check || status=1
prove_mutation "a yielded block loses its writer's narrowed-out locals" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '@untyped_locals = writer_untyped.dup' '@untyped_locals = Hash(String, String).new' -- lower_calls_check "^read before assignment to local variable 'other'$" lowcall_narrowed_block_capture src/compiler/semantic/main_visitor.iyi || status=1
prove_mutation "a repeated block loses its narrowed-out entry locals" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '@untyped_locals = entry_untyped_locals.dup' '@untyped_locals = Hash(String, String).new' -- lower_calls_check "^read before assignment to local variable 'other'$" lowcall_narrowed_block_capture src/compiler/semantic/main_visitor.iyi || status=1
prove_mutation "a nil receiver is not accepted" "$REPO/src/compiler/lower/call.iyi" \
  '  return owner if owner.is_a?(NilType)' '  pending_visit_node("nil receiver") if owner.is_a?(NilType)' -- lower_calls_check '^lower: visit\(nil receiver\) \(hosted codegen\.cr\) is not ported yet$' || status=1
prove_mutation "an aggregate dispatch argument remains a pointer" "$REPO/src/compiler/lower/call.iyi" \
  '        passed = to_rhs(low, passed, params[i])' '        passed = values[i]' -- lower_calls_check || status=1
nil_phi_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/nil_phi$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/nil_phi.build.log" 2>&1; then
    invalid_mutation "$WORK/nil_phi.build.log"
    return $?
  fi
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/nil_phi$EXE" > "$WORK/nil_phi.signature.log" 2>&1; then
    invalid_mutation "$WORK/nil_phi.signature.log"
    return $?
  fi
  "$WORK/nil_phi$EXE" nil-phi > "$WORK/nil_phi.out" 2>&1
  driver_assertion_result "$WORK/nil_phi.out" "$?" 'nil phi collected a value' 82
}
if nil_phi_check; then
  prove_mutation "a nil block call collects its body value" "$REPO/src/compiler/lower/phi.iyi" \
    '    if @needs_value && !@node_type.is_a?(NilType) && !@node_type.is_a?(VoidType)' '    if @needs_value' -- nil_phi_check || status=1
else
  echo "  FAIL: nil phi baseline did not pass"
  status=1
fi
prove_mutation "an aggregate dispatch result uses a value phi" "$REPO/src/compiler/lower/call.iyi" \
  '  phi_type = passed_by_value?(ret) ? low.module.types.ptr(0) : low.typer.llvm_type(ret) if phi_wants' '  phi_type = low.typer.llvm_type(ret) if phi_wants' -- lower_calls_check || status=1
prove_mutation "a typed block declaration is refused" "$REPO/src/compiler/lower/locals.iyi" \
  '      declaration = node.as(TypeDeclaration)' '      declaration = node.as(TypeDeclaration)
      refuse_port("lower: visit(typed block declaration) (hosted codegen.cr) is not ported yet") if @typed' -- lower_calls_check '^lower: visit\(typed block declaration\) \(hosted codegen\.cr\) is not ported yet$' || status=1
prove_mutation "primitive dispatch loses its receiver" "$REPO/src/compiler/lower/call.iyi" \
  '      prim_values = [self_value.as(Value)] of Value' '      prim_values = [] of Value' -- lower_calls_check '^lower: visit\(binary primitive with 0 arguments \(hosted codegen_primitive_binary\)\) \(hosted codegen\.cr\) is not ported yet$' lowcall_dispatch_primitive || status=1
prove_mutation "enum dispatch receivers are refused" "$REPO/src/compiler/lower/call.iyi" \
  '  if owner.is_a?(MetaclassType) || (owner.is_a?(ModuleType) && !owner.is_a?(ClassType) && !owner.is_a?(EnumType))' \
  '  if owner.is_a?(MetaclassType) || (owner.is_a?(ModuleType) && !owner.is_a?(ClassType))' -- lower_calls_check '^lower: visit\(a dispatched call on unsupported receiver Kind\) \(hosted codegen\.cr\) is not ported yet$' lowcall_dispatch_enum || status=1
prove_mutation "global dispatch arms are repeated for virtual subtypes" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return base_matches.matches if global_only' '      return base_matches.matches if false' -- lower_calls_check || status=1
prove_mutation "global dispatch arms are treated as runtime receivers" "$REPO/src/compiler/lower/call.iyi" \
  '    if receiver_dynamic && !arm.receiver.is_a?(VirtualType) && !global_arm' \
  '    if receiver_dynamic && !arm.receiver.is_a?(VirtualType)' -- lower_calls_check '^lower: visit\(a dispatched call on unsupported receiver main\) \(hosted codegen\.cr\) is not ported yet$' 'lowcall_dispatch_virtual_global lowcall_dispatch_virtual_global_default' || status=1
prove_mutation "dispatch drops the argument type test" "$REPO/src/compiler/lower/call.iyi" \
  '        matches = low.builder.bitwise_and(matches, match_type_id(low, arg_types[i], params[i], arg_tids[i]))' \
  '        matches = int1(low, 1_i64)' -- lower_calls_check || status=1
prove_mutation "dispatch drops the argument downcast" "$REPO/src/compiler/lower/call.iyi" \
  '          passed = downcast(low, passed, params[i], arg_types[i], true)' \
  '          passed = values[i]' -- lower_calls_check || status=1
prove_mutation "dispatch evaluates an argument in every arm" "$REPO/src/compiler/lower/call.iyi" \
  '      passed = values[i]' '      visit_node(low, arguments[i])
      passed = values[i]' -- lower_calls_check || status=1
# Arms that default differently each take their own def's magic defaults (hosted prepare_call_args appends them per
# target def). The first fixture to dispatch over such arms is lowcall_dispatch_union_magic.
prove_mutation "dispatch arms share the first arm's magic defaults" "$REPO/src/compiler/lower/call.iyi" \
  '    if magic = arm.magic' '    if magic = targets[0].magic' -- lower_calls_check || status=1
prove_mutation "dispatch arms lose their magic defaults" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    magic = arguments[written_count, arguments.size - written_count]' '    magic = [] of ASTNode' -- lower_calls_check '^lower: visit\(a dispatched call with default arguments or a splat\) \(hosted codegen\.cr\) is not ported yet$' lowcall_dispatch_union_magic || status=1
prove_mutation "dispatch evaluates the first arm's magic defaults for every arm" "$REPO/src/compiler/lower/call.iyi" \
  '  arguments = expanded[0, expanded.size - (targets[0].magic || [] of ASTNode).size]' '  arguments = expanded' -- lower_calls_check '^lower: visit\(a dispatched call with default arguments or a splat\) \(hosted codegen\.cr\) is not ported yet$' lowcall_dispatch_union_magic || status=1
prove_mutation "named arguments lose written order" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      named.each { |arg| arguments << arg.value }' '      named.reverse_each { |arg| arguments << arg.value }' -- lower_calls_check '^lower: visit\(downcast Int32 to Bool \(hosted cast\.cr downcast_distinct, not ported\)\) \(hosted codegen\.cr\) is not ported yet$' lowcall_dispatch_named_arg || status=1
prove_mutation "generic bindings ignore matched argument types" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          call_arg_type = matched[index] if index < matched.size' '          call_arg_type = matched[index] if false' -- lower_calls_check '^undefined constant T$' lowcall_named_generic_widen refuse_port 5 || status=1
# A widening cast of the literal folds to the same constant (the builder folds as hosted's does), so these keep the
# literal's own type instead of the parameter's.
prove_mutation "numeric arguments ignore their matched type" "$REPO/src/compiler/lower/call.iyi" \
  '      converted = lib_number_value(low, arg_node.as(NumberLiteral), target_type)' \
  '      converted = lib_number_value(low, arg_node.as(NumberLiteral), at)' -- lower_calls_check || status=1
prove_mutation "dispatched numeric arguments ignore their matched type" "$REPO/src/compiler/lower/call.iyi" \
  '          passed = lib_number_value(low, arguments[i].as(NumberLiteral), params[i])' \
  '          passed = lib_number_value(low, arguments[i].as(NumberLiteral), arg_types[i])' -- lower_calls_check || status=1
# A typing pass that writes its argument list back over the written one is first seen at the first fixture in order that
# types a call with named arguments again (lowcall_dispatch_named_arg, an arm at a time): the names go with a list that has them placed.
prove_mutation "typing mutates the written argument list" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    CallExpansion.new(target, arguments)' '    node.args = arguments
    CallExpansion.new(target, arguments)' -- lower_calls_check '^not ported: splat or unmatched default arguments$' lowcall_dispatch_named_arg src/compiler/semantic/main_visitor.iyi || status=1
prove_mutation "named argument match types are dropped" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      result << arg.type' '      result << arg.type if false' -- lower_calls_check || status=1
prove_mutation "magic arguments precede named arguments" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      arguments << materialized_magic(node, value.as(MagicConstant), @program.generated_new?(definition) ? definition : node)' \
  '      arguments.unshift(materialized_magic(node, value.as(MagicConstant), @program.generated_new?(definition) ? definition : node))' -- lower_calls_check || status=1
prove_mutation "lowering ignores recorded argument order" "$REPO/src/compiler/lower/call.iyi" \
  '  low.analysed.call_arguments[node]? || node.args' '  node.args' -- lower_calls_check '^lower: visit\(a call with default arguments or a splat \(hosted call\.cr\)\) \(hosted codegen\.cr\) is not ported yet$' lowcall_bare_splat_new || status=1
prove_mutation "recursion keys omit the written overload signature" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        sized_text(key, restriction.as(ASTNode).to_s)' '        nil' -- lower_calls_check '^lower: visit\(downcast B to A \(hosted cast\.cr downcast_distinct, not ported\)\) \(hosted codegen\.cr\) is not ported yet$' lowcall_dispatch_nested_overload || status=1
prove_mutation "virtual field reads lose their base scope" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    target_type = target_type.as(VirtualType).base_type if target_type.is_a?(VirtualType)' \
  '    target_type = target_type.as(VirtualType).base_type if false' -- lower_calls_check "^can't infer the type of instance variable '@value' of Base\\+$" lowcall_dispatch_virtual_self_fields src/compiler/semantic/main_visitor.iyi || status=1
prove_mutation "virtual field writes lose their base scope" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      target_type = target_type.as(VirtualType).base_type if target_type.is_a?(VirtualType)' \
  '      target_type = target_type.as(VirtualType).base_type if false' -- lower_calls_check "^can't use instance variables in Base\\+$" lowcall_dispatch_virtual_self_fields src/compiler/semantic/main_visitor.iyi || status=1
prove_mutation "virtual class primitive loses its metaclass" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        if meta = type_node_metaclass(sc)' '        if meta = (sc.is_a?(VirtualType) ? nil : type_node_metaclass(sc))' -- lower_calls_check '^primitive class without a declared return type$' lowcall_dispatch_virtual_class src/compiler/semantic/main_visitor.iyi || status=1
prove_mutation "virtual methods lose priority over global functions" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if rec_type.is_a?(VirtualType)
      collect_candidate_defs(rec_type.as(VirtualType).base_type, name, result, visited)' \
  '    if false
      collect_candidate_defs(rec_type.as(VirtualType).base_type, name, result, visited)' -- lower_calls_check || status=1
prove_mutation "subtype groups use the base match" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      groups[i].each { |match| result << match }' \
  '      base_matches.matches.each { |match| result << match }' -- lower_calls_check "^no overload matches '(Answer\\+?|Left)#code'$" lowcall_block_cached_writes src/compiler/semantic/main_visitor.iyi || status=1
prove_mutation "a nil argument is passed as the visit left it, not as the nil value (hosted zeroinitializer)" "$REPO/src/compiler/lower/call.iyi" \
  'passed = at.is_a?(NilType) ? low.builder.const_zero(low.typer.nil_type).as(Value) : value.as(Value)' 'passed = value.as(Value)' -- lower_calls_check || status=1
prove_mutation "an unqualified class-method call loses its class owner" "$REPO/src/compiler/lower/call.iyi" \
  '          class_owner = ct' '          class_owner = nil' -- lower_calls_check '^lower: visit\(a class method native inherited from a superclass of Choice::Kind \(hosted call\.cr: target_def\.owner is the defining type\)\) \(hosted codegen\.cr\) is not ported yet$' lowcall_enum_class_methods || status=1
prove_mutation "a generic metaclass call passes no self type id" "$REPO/src/compiler/lower/call.iyi" \
  '      self_value = type_id_value(low, recv_type)' '      self_value = nil' -- lower_calls_check || status=1
prove_mutation "a builtin metaclass receiver is refused" "$REPO/src/compiler/lower/call.iyi" \
  '  unless inst.is_a?(NonGenericClassType) || inst.is_a?(NonGenericModuleType) || inst.is_a?(EnumType) || inst.is_a?(TraitType) || inst.is_a?(GenericClassType)' '  unless (inst.is_a?(NonGenericClassType) || inst.is_a?(NonGenericModuleType) || inst.is_a?(EnumType) || inst.is_a?(TraitType) || inst.is_a?(GenericClassType)) && primitive_kind(inst) == ""' -- lower_calls_check '^lower: visit\(a class method call on Int32\.class \(hosted call\.cr: prepare_call_args, a generic or builtin metaclass\)\) \(hosted codegen\.cr\) is not ported yet$' || status=1
prove_mutation "an implicit builtin class call is refused" "$REPO/src/compiler/lower/call.iyi" \
  '      if ct.is_a?(NonGenericClassType) || ct.is_a?(NonGenericModuleType) || ct.is_a?(EnumType) || ct.is_a?(GenericClassType) || TypeQueries.class_itself?(ct)' '      if ((ct.is_a?(NonGenericClassType) || ct.is_a?(NonGenericModuleType) || ct.is_a?(EnumType) || ct.is_a?(GenericClassType)) && primitive_kind(ct) == "") || TypeQueries.class_itself?(ct)' -- lower_calls_check '^lower: visit\(a call to identity with no receiver inside a generic or builtin class method \(hosted call\.cr: prepare_call_args, the metaclass owner\)\) \(hosted codegen\.cr\) is not ported yet$' lowcall_meta_builtin_implicit || status=1
prove_mutation "a computed metaclass receiver is not evaluated" "$REPO/src/compiler/lower/call.iyi" \
  '      unless node.obj.as(ASTNode).is_a?(Path)' '      if false' -- lower_calls_check || status=1
prove_mutation "a captured block precedes self in the call" "$REPO/src/compiler/lower/call.iyi" \
  '      emit_def_call(low, node, def_node, func, self_value, values, ret)' '      emit_def_call(low, node, def_node, func, nil, call_arguments(self_value, values).reversed, ret)' -- lower_calls_check || status=1
recursion_owner_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/recursion_mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/recursion_mut.build.log" 2>&1; then
    echo "INVALID MUTANT: recursion driver failed to build" >&2
    cat "$WORK/recursion_mut.build.log" >&2
    return 2
  fi
  local fixture name result
  for fixture in "$REPO"/bench/fixtures/lowcall_recursion_*.iyi; do
    name="$(basename "$fixture" .iyi)"
    result=0
    "$WORK/recursion_mut$EXE" lower "$(native_path "$fixture")" "$WORK_NATIVE/$name.oracle.ll" > "$WORK/recursion_mut.out" 2> "$WORK/recursion_mut.err" || result=$?
    if [ "$result" -ne 0 ]; then
      if [ -f "$WORK/recursion.baseline" ] && [ "$name" = lowcall_recursion_mutual ] &&
         expected_refusal "$result" "$WORK/recursion_mut.err" src/compiler/lower/pending.iyi '^lower: visit\(an untyped instantiated parameter 0 of a \(hosted call\.cr: prepare_call_args\)\) \(hosted codegen\.cr\) is not ported yet$'; then
        echo "decisive: $name: $(refusal_note "$result" "$WORK/recursion_mut.err")"
        return 1
      fi
      echo "INVALID: recursive fixture $name failed outside the expected refusal"
      cat "$WORK/recursion_mut.out" "$WORK/recursion_mut.err"
      return 2
    fi
    summary_check "$WORK/recursion_mut.out" || return $?
  done
  if ! "$IYI" build -o "$WORK_NATIVE/recursion_target_mut$EXE" "$REPO_NATIVE/bench/selfhost_recursion_target_probe.iyi" > "$WORK/recursion_target_mut.build.log" 2>&1; then
    echo "INVALID MUTANT: recursion target probe failed to build" >&2
    cat "$WORK/recursion_target_mut.build.log" >&2
    return 2
  fi
  if ! "$WORK/recursion_target_mut$EXE" "$REPO_NATIVE/bench/fixtures/lowcall_recursion_top.iyi" "$REPO_NATIVE/src" > "$WORK/recursion_target_mut.out" 2>"$WORK/recursion_target_mut.err"; then
    echo "INVALID MUTANT: recursion target probe failed to run" >&2
    cat "$WORK/recursion_target_mut.err" >&2
    return 2
  fi
  if grep -q '^cycle_a target=.* untyped-params' "$WORK/recursion_target_mut.out"; then return 1; fi
  return 0
}
# The clean comparison must succeed before its failure can count as a catch.
if recursion_owner_check; then
  : > "$WORK/recursion.baseline"
  prove_mutation "a recursive call targets a fresh clone" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '      instantiated_def = hit.definition
      @call_target_defs[node] = instantiated_def' \
    '      instantiated_def = target_def.clone
      @call_target_defs[node] = instantiated_def' -- recursion_owner_check || status=1
else
  echo 'FAIL: recursion owner baseline did not pass'
  status=1
fi

generic_frame_owner_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/frame_owner$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/frame_owner.build.log" 2>&1; then
    invalid_mutation "$WORK/frame_owner.build.log"
    return $?
  fi
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/frame_owner$EXE" > "$WORK/frame_owner.signature.log" 2>&1; then
    invalid_mutation "$WORK/frame_owner.signature.log"
    return $?
  fi
  "$WORK/frame_owner$EXE" generic-frame "$REPO_NATIVE/bench/fixtures/lowcall_generic_self_new.iyi" > "$WORK/frame_owner.out" 2>&1
  driver_assertion_result "$WORK/frame_owner.out" "$?" 'generic owner lost its metaclass context' 124
}
if ! generic_frame_owner_check; then
  echo "  baseline: generic owner lost its metaclass context"
  status=1
else
  prove_mutation "a generic class method drops its metaclass context" "$REPO/src/compiler/lower/fun.iyi" \
    '      return owner.as(GenericClassInstanceType).metaclass' \
    '      return owner' -- generic_frame_owner_check || status=1
fi

# A generic class method compiled without a runtime self (the typed probe drops
# it) must still lower a receiverless new. Hosted fun.cr:289 keeps the metaclass
# as context; call.cr:95 passes that type id as self.
generic_frame_check() {
  if ! "$IYI" build -o "$WORK_NATIVE/frame_lower$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/frame_lower.build.log" 2>&1; then
    invalid_mutation "$WORK/frame_lower.build.log"
    return $?
  fi
  if [ "$HOST_OS" = darwin ] && ! codesign -v --strict "$WORK/frame_lower$EXE" > "$WORK/frame_lower.signature.log" 2>&1; then
    invalid_mutation "$WORK/frame_lower.signature.log"
    return $?
  fi
  local result=0
  "$WORK/frame_lower$EXE" generic-frame-lower "$REPO_NATIVE/bench/fixtures/lowcall_generic_self_new.iyi" > "$WORK/frame_lower.out" 2>"$WORK/frame_lower.err" || result=$?
  if [ "$result" -ne 0 ]; then
    if [ -f "$WORK/frame.baseline" ] &&
       expected_refusal "$result" "$WORK/frame_lower.err" src/compiler/lower/pending.iyi '^lower: visit\(a call to new with no receiver inside a generic or builtin class method \(hosted call\.cr: prepare_call_args, the metaclass owner\)\) \(hosted codegen\.cr\) is not ported yet$'; then
      echo "decisive: generic self new: $(refusal_note "$result" "$WORK/frame_lower.err")"
      return 1
    fi
    echo 'INVALID: generic frame failed outside its expected refusal'
    cat "$WORK/frame_lower.out" "$WORK/frame_lower.err"
    return 2
  fi
  if ! "$IYI" build -o "$WORK_NATIVE/frame_native$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/frame_native.build.log" 2>&1; then
    invalid_mutation "$WORK/frame_native.build.log"
    return $?
  fi
  "$WORK/frame_native$EXE" "$REPO_NATIVE/bench/fixtures/lowcall_generic_self_new.iyi" -o "$WORK_NATIVE/frame.probe.exe$EXE" --pipeline typed --probe-phase --keep-going > "$WORK/frame.probe" 2>&1
  result=$?
  if [ "$result" -gt 1 ]; then echo "INVALID: generic frame probe exited $result"; cat "$WORK/frame.probe"; return 2; fi
  if grep -E 'no receiver inside a generic or builtin class method|no receiver inside a class method' "$WORK/frame.probe"; then
    echo 'INVALID: generic frame probe reported an unpinned refusal'
    cat "$WORK/frame.probe"
    return 2
  fi
  if ! awk '/^table: .* defs-lowered-clean=/ { found = 1 } END { exit !found }' "$WORK/frame.probe"; then
    echo 'INVALID: generic frame probe did not produce a lowering table'
    cat "$WORK/frame.probe"
    return 2
  fi
  return 0
}
if ! generic_frame_check; then
  echo "  baseline: generic class-method context did not lower a receiverless new"
  exit 1
fi
: > "$WORK/frame.baseline"
echo "  generic class-method context lowers a receiverless new"
prove_mutation "a receiverless call in a generic class method is treated as builtin" "$REPO/src/compiler/lower/call.iyi" \
  '      elsif class_meta = receiverless_class_metaclass(ct)' \
  '      elsif class_meta = nil' -- generic_frame_check || status=1

calls_verdict 2
