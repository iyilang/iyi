#!/usr/bin/env bash
# Random functions through the native back end, checked for what they do (bench/native_opt_flow.py and
# bench/native_code_flow.py). The first runs control flow through iyi-opt's passes and interprets both sides. The second runs
# functions of every width, with loops, calls and memory, through the optimizer, the selector and the allocator, and compares
# the machine code's results with those of LLVM's build of the same functions, kept in bench/fixtures/native_flow. It needs a
# Linux x86_64 host; the first runs anywhere.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
REPO=$(pwd -P)
. bench/lib/host.sh || exit 1
require_test_host || exit 1
[ -n "$PY" ] || { echo 'FAIL: a working Python interpreter is required' >&2; exit 1; }
. bench/lib/mutation.sh || exit 1
export IYI_PATH="$(native_path "$REPO/src")"
unset IYI_NATIVE_REGALLOC IYI_NATIVE_PEEPHOLE IYI_NATIVE_LIVENESS IYI_NATIVE_MIR_CLEAN IYI_VERIFY_PASSES IYI_TIME_PASSES
WORK=$(mktemp -d "${TMPDIR:-/tmp}/native-flow.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT
KNOWN="$REPO/bench/fixtures/native_flow"
FUNCTIONS=2001
LOOPS=801
failed=0
fail() { echo "FAIL: $*"; failed=1; }

build_tool() { ./bin/iyi build -o "$(native_path "$2")" "$(native_path "src/compiler/tools/$1.iyi")" >"$WORK/build.log" 2>&1; }
flow() { "$PY" bench/native_opt_flow.py "$(native_path "$1")" "$2" 0 4000; }
code_flow() { "$PY" bench/native_code_flow.py "$WORK/code" "$1" "$2" none 1 "$FUNCTIONS" --known "$KNOWN/known.txt" --passes "$3" --jobs 2; }
# The code the rules of the passes and of the back end look for, at every width (bench/lib/native_rule_flow.py).
rule_flow() { "$PY" bench/native_code_flow.py "$WORK/rule" "$1" "$2" none 1 "$FUNCTIONS" --kind rule --known "$KNOWN/rule.txt" --passes "$3" --jobs 2; }
# Walks over arrays: what the rules of loops ask, and what lies in the arrays after them (bench/lib/native_loop_flow.py).
loop_flow() { "$PY" bench/native_code_flow.py "$WORK/loop" "$1" "$2" none 1 "$LOOPS" --kind loop --known "$KNOWN/loop.txt" --passes "$3" --jobs 2; }
# Packed loops that sum numbers extended to twice their width (bench/lib/native_widen_flow.py).
widen_flow() { "$PY" bench/native_code_flow.py "$WORK/widen" "$1" "$2" none 1 "$LOOPS" --kind widen --known "$KNOWN/widen.txt" --passes "$3" --jobs 2; }
# What the integer rules look for: low halves, products by constants, small divisions, pairs of compares, stores on both ways and
# memory filled by a pointer that moves on (bench/lib/native_int_flow.py).
int_flow() { "$PY" bench/native_code_flow.py "$WORK/int" "$1" "$2" none 1 "$FUNCTIONS" --kind int --known "$KNOWN/int.txt" --passes "$3" --jobs 2; }
# Loops with ways they seldom take: what the allocator sets aside there (bench/lib/native_rare_flow.py).
rare_flow() { "$PY" bench/native_code_flow.py "$WORK/rare" "$1" "$2" none 1 "$LOOPS" --kind rare --known "$KNOWN/rare.txt" --passes "$3" --jobs 2; }
# What doubles and floats go through, bit for bit (bench/lib/native_float_flow.py).
float_flow() { "$PY" bench/native_code_flow.py "$WORK/float" "$1" "$2" none 1 "$LOOPS" --kind float --known "$KNOWN/float.txt" --passes "$3" --jobs 2; }
# What is read again and what may have written it since: calls, atomic operations, other addresses, other turns of a loop
# (bench/lib/native_field_flow.py).
field_flow() { "$PY" bench/native_code_flow.py "$WORK/field" "$1" "$2" none 1 "$FUNCTIONS" --kind field --known "$KNOWN/field.txt" --passes "$3" --jobs 2; }
# Two functions where constants stored in a row become a copy and the passes behind read the uses of the block (idiom.iyi).
stored_flow() {
  "$PY" bench/native_code_flow.py "$WORK/stored" "$1" "$2" none 820482 820483 --known "$KNOWN/stored.txt" --passes "$3" --jobs 2 &&
    "$PY" bench/native_code_flow.py "$WORK/stored-rule" "$1" "$2" none 820425 820426 --kind rule --known "$KNOWN/stored-rule.txt" --passes "$3" --jobs 2
}
# The second check is written for Python 3.12, which every Linux host of the gates has.
runs_code() { [ "$HOST_OS" = linux ] && [ "$HOST_ARCH" = x86_64 ]; }

echo '== 1. build iyi-opt and native_cg'
for tool in ir_opt native_cg; do
  build_tool "$tool" "$WORK/$tool$EXE" || { cat "$WORK/build.log"; fail "$tool did not build"; exit 1; }
done

echo '== 2. control flow, interpreted before and after the passes'
for passes in cfg-simplify simplify,cse,prove,simplify thread ifconv release; do
  flow "$WORK/ir_opt$EXE" "$passes" || fail "$passes changes what a function does"
done

echo "== 3. machine code against LLVM's"
if runs_code; then
  for passes in release cfg-simplify,mem2reg,simplify,dce,cfg-simplify ''; do
    code_flow "$WORK/ir_opt" "$WORK/native_cg" "$passes" || fail "machine code differs (passes: ${passes:-none})"
    rule_flow "$WORK/ir_opt" "$WORK/native_cg" "$passes" || fail "the rules' code differs (passes: ${passes:-none})"
    loop_flow "$WORK/ir_opt" "$WORK/native_cg" "$passes" || fail "the loops' code differs (passes: ${passes:-none})"
    widen_flow "$WORK/ir_opt" "$WORK/native_cg" "$passes" || fail "the widened sums' code differs (passes: ${passes:-none})"
    int_flow "$WORK/ir_opt" "$WORK/native_cg" "$passes" || fail "the integers' code differs (passes: ${passes:-none})"
    rare_flow "$WORK/ir_opt" "$WORK/native_cg" "$passes" || fail "the rare ways' code differs (passes: ${passes:-none})"
    float_flow "$WORK/ir_opt" "$WORK/native_cg" "$passes" || fail "the floats' code differs (passes: ${passes:-none})"
    field_flow "$WORK/ir_opt" "$WORK/native_cg" "$passes" || fail "the fields' code differs (passes: ${passes:-none})"
  done
  stored_flow "$WORK/ir_opt" "$WORK/native_cg" release || fail "the copied constants' code differs"
else
  host_limited 'the machine code is x86_64 Linux code'
fi

# 1 when the mutant tool changes what a function does, by the named check.
changes_a_function() {
  local tool="$1" check="$2" rc=0
  build_tool "$tool" "$WORK/mutant$EXE" || { cat "$WORK/build.log"; return 2; }
  if [ "$check" = flow ]; then
    flow "$WORK/mutant$EXE" release >"$WORK/mutant.log" 2>&1 || rc=$?
  elif [ "$tool" = ir_opt ]; then
    "${check}_flow" "$WORK/mutant" "$WORK/native_cg" release >"$WORK/mutant.log" 2>&1 || rc=$?
  else
    "${check}_flow" "$WORK/ir_opt" "$WORK/mutant" release >"$WORK/mutant.log" 2>&1 || rc=$?
  fi
  tail -n 2 "$WORK/mutant.log" | cut -c1-300
  [ "$rc" -ne 1 ] || grep -Eq '^seed [0-9]+: ' "$WORK/mutant.log" || return 2
  return "$rc"
}

# 1 when the mutant optimizer leaves the uses it changed unsaid, which --verify-each stops at.
loses_uses() {
  local rc=0
  build_tool ir_opt "$WORK/mutant$EXE" || { cat "$WORK/build.log"; return 2; }
  stored_flow "$WORK/mutant" "$WORK/native_cg" release >"$WORK/mutant.log" 2>&1 || rc=$?
  tail -n 2 "$WORK/mutant.log" | cut -c1-300
  [ "$rc" -ne 1 ] || grep -q 'changed unsaid' "$WORK/mutant.log" || return 2
  return "$rc"
}

echo '== 4. mutation proofs'
prove_mutation 'control flow: a way in whose answer is known goes on to the other side' src/compiler/ir/opt/cfg_simplify.iyi \
  '    target = ((bit ^ parity) == 1) ? term.targets[0] : term.targets[1]' \
  '    target = ((bit ^ parity) == 0) ? term.targets[0] : term.targets[1]' \
  -- changes_a_function ir_opt flow || fail 'the control flow check sees nothing'
if runs_code; then
  prove_mutation 'optimizer: a checked step is made whatever the bit says' src/compiler/ir/opt/ifconv.iyi \
    '  calc.args[1] = step # mutation ifconv-unconditional' \
    '  calc.args[1] = k # mutation ifconv-unconditional' \
    -- changes_a_function ir_opt code || fail 'the machine code check does not see the optimizer'
  prove_mutation 'optimizer: the uses from before its constants were copied are read' src/compiler/ir/opt/idiom.iyi \
    '    KeptTables.forget(fn) # constant-run-forget' '    nil # constant-run-forget' \
    -- loses_uses || fail 'the copied constants check does not see stale uses'
  prove_mutation 'allocator: a scratch register keeps its value across a call' src/compiler/native/regalloc_linear.iyi \
    '      cache[reg] = -1 if reg >= 0 && reg < 64 # call-clobber-invalidates-reload' \
    '      nil # call-clobber-invalidates-reload' \
    -- changes_a_function native_cg code || fail 'the machine code check does not see the allocator'
  prove_mutation 'peephole: a result goes to its place though its register is read later' src/compiler/native/amd64/peephole.iyi \
    '          if (live_after[j] & bit_of(a)) == 0_u64' \
    '          if true' \
    -- changes_a_function native_cg code || fail 'the machine code check does not see the peephole'
  prove_mutation 'optimizer: a constant of two words is passed as its low one' src/compiler/ir/opt/deadfn.iyi \
    ' && value.type.bits <= 64) # fixed-params-one-word' ') # fixed-params-one-word' \
    -- changes_a_function ir_opt rule || fail "the rules' code does not see a parameter"
  prove_mutation 'selector: a compare with a constant reads the low byte of an i32' src/compiler/native/amd64/isel.iyi \
    'bits = w == 8 || w == 32 ? w : 64 # narrow-compare-width' 'bits = w == 8 || w == 32 ? 8 : 64 # narrow-compare-width' \
    -- changes_a_function native_cg rule || fail "the rules' code does not see a width"
  prove_mutation 'optimizer: the loop behind its copy begins again' src/compiler/ir/opt/bounds.iyi \
    '      pair[0].args[at] = value(pair[0]) # bounds-goes-on' \
    '      pair[0].args[at] = pair[0].args[at] # bounds-goes-on' \
    -- changes_a_function ir_opt loop || fail "the loops' code does not see a copied loop"
  prove_mutation 'optimizer: a packed loop goes on past its bound' src/compiler/ir/opt/pack.iyi \
    '    more_turns = put(head, Op::ICmp, i1, [at, last_turn] of Value, IntPredicate::SLE.value.to_i64) # pack-goes-on' \
    '    more_turns = put(head, Op::ICmp, i1, [at, wide_bound] of Value, IntPredicate::SLE.value.to_i64) # pack-goes-on' \
    -- changes_a_function ir_opt loop || fail "the loops' code does not see a packed loop"
  prove_mutation 'selector: two lanes of four are left out of a sum' src/compiler/native/amd64/isel.iyi \
    '                packed_shuffle(v, half == 64 ? 0x4E_i64 : 0xB1_i64) # packed-fold-half' \
    '                packed_shuffle(v, half == 64 ? 0x4E_i64 : 0x4E_i64) # packed-fold-half' \
    -- changes_a_function native_cg loop || fail "the loops' code does not see a sum of lanes"
  prove_mutation 'selector: the low half of a widened sum is taken twice' src/compiler/native/amd64/isel.iyi \
    '    code = code + 8_i64 if high # packed-widen-high' \
    '    code = code + 0_i64 if high # packed-widen-high' \
    -- changes_a_function native_cg widen || fail "the widened sums' code does not see a high half"
  prove_mutation 'optimizer: a widened sum takes its numbers without their sign' src/compiler/ir/opt/pack.iyi \
    '    signed = leaf.op == Op::SExt ? 1_i64 : 0_i64 # pack-widen-sign' \
    '    signed = leaf.op == Op::SExt ? 0_i64 : 0_i64 # pack-widen-sign' \
    -- changes_a_function ir_opt widen || fail "the widened sums' code does not see a sign"
  prove_mutation 'selector: the number added to an index is taken from the address' src/compiler/native/amd64/isel.iyi \
    '      offset = offset + sum[1] # index-sum' \
    '      offset = offset - sum[1] # index-sum' \
    -- changes_a_function native_cg loop || fail "the loops' code does not see an index"
  prove_mutation 'selector: a low half shifted past its end is shifted by what is left of the count' src/compiler/native/amd64/isel.iyi \
    'parts[1] > 0 && parts[1] < 32 ? half_result(i) : 64 ' \
    'parts[1] > 0 ? half_result(i) : 64 ' \
    -- changes_a_function native_cg int || fail "the integers' code does not see it: a low half shifted past its end is shifted by what is left of the count"
  prove_mutation 'selector: a mask of the low half is left out though the high one is not clear' src/compiler/native/amd64/isel.iyi \
    '[@half_made.has_key?(i.args[0]) ? a : widen(XOp::Movzx, a, 32)]) # low-word-mask' \
    '[a]) # low-word-mask' \
    -- changes_a_function native_cg int || fail "the integers' code does not see it: a mask of the low half is left out though the high one is not clear"
  prove_mutation 'selector: a product by nine is that by five' src/compiler/native/amd64/isel.iyi \
    'm.size = parts[0] == 3_i64 ? 16 : (parts[0] == 5_i64 ? 32 : 64)' \
    'm.size = parts[0] == 3_i64 ? 16 : 32' \
    -- changes_a_function native_cg int || fail "the integers' code does not see it: a product by nine is that by five"
  prove_mutation 'selector: a division of 64 bits takes its sides for 32' src/compiler/native/amd64/isel.iyi \
    '      return false if limit.nil? || limit.as(UInt64) > 4294967295_u64 ' \
    '      return false if limit.nil? ' \
    -- changes_a_function native_cg int || fail "the integers' code does not see it: a division of 64 bits takes its sides for 32"
  prove_mutation 'optimizer: two compares are one of the first' src/compiler/ir/opt/between.iyi \
    '    return Run.new(b.first, rest < b.more ? rest : b.more)' \
    '    return Run.new(b.first, rest)' \
    -- changes_a_function ir_opt int || fail "the integers' code does not see it: two compares are one of the first"
  prove_mutation 'optimizer: a wide fill goes a turn too far' src/compiler/ir/opt/fills.iyi \
    'builder.cond_br(builder.icmp(IntPredicate::ULT, following, last), turn, rest)' \
    'builder.cond_br(builder.icmp(IntPredicate::ULE, following, last), turn, rest)' \
    -- changes_a_function ir_opt int || fail "the integers' code does not see it: a wide fill goes a turn too far"
  prove_mutation 'allocator: a value a rare way changes is set aside on it' src/compiler/native/regalloc_linear.iyi \
    '    return nil if @blocks_of[v].any? { |b| within?(b, c) } # aside-unread' '    nil # aside-unread' \
    -- changes_a_function native_cg rare || fail "the rare ways' code does not see a change on them"
  prove_mutation 'optimizer: a negative divisor turns no sign' src/compiler/ir/opt/simplify.iyi \
    '    inverse = (bits & (1_i64 << (inst.type.float32? ? 31 : 63))) | ((top - 1_i64 - exponent) << fraction)' \
    '    inverse = (top - 1_i64 - exponent) << fraction' \
    -- changes_a_function ir_opt float || fail "the floats' code does not see a quotient"
  prove_mutation 'optimizer: a field is what it was before a call' src/compiler/ir/opt/reload.iyi \
    '    writes_memory?(inst) || opaque?(inst) ? 2 : 0 # reload-calls' \
    '    writes_memory?(inst) && inst.op != Op::Call ? 2 : 0 # reload-calls' \
    -- changes_a_function ir_opt field || fail "the fields' code does not see a call"
  prove_mutation 'optimizer: a field is what it was before a fill' src/compiler/ir/opt/reload.iyi \
    '    writes_memory?(inst) || opaque?(inst) ? 2 : 0 # reload-calls' \
    '    inst.op != Op::Intrinsic && (writes_memory?(inst) || opaque?(inst)) ? 2 : 0 # reload-calls' \
    -- changes_a_function ir_opt field || fail "the fields' code does not see a fill"
  prove_mutation 'optimizer: an atomic operation writes nothing' src/compiler/ir/opt/reload.iyi \
    '    writes_memory?(inst) || opaque?(inst) ? 2 : 0 # reload-calls' \
    '    inst.op == Op::Call || inst.op == Op::Invoke || inst.op == Op::Intrinsic ? 2 : 0 # reload-calls' \
    -- changes_a_function ir_opt field || fail "the fields' code does not see an atomic operation"
  prove_mutation 'optimizer: no pointer leads to an object of the frame' src/compiler/ir/opt/reload.iyi \
    ' && other.base.is_a?(Param) || one.base.is_a?(Param) && frame?(other.base)' \
    ' || frame?(other.base)' \
    -- changes_a_function ir_opt field || fail "the fields' code does not see a pointer to the frame"
  prove_mutation 'optimizer: two places of an object share no byte' src/compiler/ir/opt/reload.iyi \
    '      return ahead.unsafe_to_u64 >= one.size.unsafe_to_u64 && (0_i64 &- ahead).unsafe_to_u64 >= other.size.unsafe_to_u64 # reload-apart' \
    '      return true # reload-apart' \
    -- changes_a_function ir_opt field || fail "the fields' code does not see a place across another"
  prove_mutation 'optimizer: a place is what its first address says' src/compiler/ir/opt/reload.iyi \
    '      if known.disputed || known.cls != memory_class(address)  # reload-class' \
    '      if false # reload-class' \
    -- changes_a_function ir_opt field || fail "the fields' code does not see what is one of two things"
  prove_mutation 'optimizer: a word two kinds of object have says there is the rest of the first' src/compiler/ir/opt/reload.iyi \
    '      known.owner = nil if known.owner != owner(address, base) # reload-owner' \
    '      nil # reload-owner' \
    -- changes_a_function ir_opt field || fail "the fields' code does not see a short object"
  prove_mutation 'optimizer: a loop is written out a turn short' src/compiler/ir/opt/unroll.iyi \
    '      return turns unless inside?' \
    '      return turns - 1 unless inside?' \
    -- changes_a_function ir_opt field || fail "the fields' code does not see a turn"
  prove_mutation 'encoder: a register is cleared though the instruction behind reads it' src/compiler/native/amd64/encode_fn.iyi \
    '    put(sse(0, 0x57, false, d, d)) unless d == source # partial-write-cleared' \
    '    put(sse(0, 0x57, false, d, d)) # partial-write-cleared' \
    -- changes_a_function native_cg float || fail "the floats' code does not see a register"
  prove_mutation 'selector: one test of an and goes where all of them go' src/compiler/native/amd64/isel.iyi \
    'any, any ? t_dest : f_dest) } # tests-way' 'any, t_dest) } # tests-way' \
    -- changes_a_function native_cg float || fail "the floats' code does not see a way"
  prove_mutation 'selector: a number is equal to one that is none' src/compiler/native/amd64/isel.iyi \
    '      branch_if(cc_p, target) # tests-unordered' '      # tests-unordered' \
    -- changes_a_function native_cg float || fail "the floats' code does not see a NaN"
  prove_mutation 'selector: an equality is asked in the middle of an or' src/compiler/native/amd64/isel.iyi \
    'test.aux_int == (op == Op::Or ? 13_i64 : 1_i64)) # tests-equality' 'true) # tests-equality' \
    -- changes_a_function native_cg float || fail "the floats' code does not see an equality"
  prove_mutation 'selector: a test that does not hold is one that does' src/compiler/native/amd64/isel.iyi \
    'holds ? cc : cc_invert(cc), target) # tests-inverse' 'cc, target) # tests-inverse' \
    -- changes_a_function native_cg float || fail "the floats' code does not see an opposite"
  prove_mutation 'peephole: a float met with itself is met with what its register held before' src/compiler/native/amd64/peephole.iyi \
    '(lop == XOp::LoadFrame && user.size < load.size)) && user.uses.size == 2 && user.uses[1].reg == r && user.uses[0].reg != r' \
    '(lop == XOp::LoadFrame && user.size < load.size)) && user.uses.size == 2 && user.uses[1].reg == r' \
    -- changes_a_function native_cg float || fail "the floats' code does not see an operand"
  prove_mutation 'selector: a field of a global is read at its first' src/compiler/native/amd64/isel.iyi \
    'load_leaf_sym(place[0], place[1] + l[0], l[1]' 'load_leaf_sym(place[0], l[0], l[1]' \
    -- changes_a_function native_cg float || fail "the floats' code does not see a global's field"
  prove_mutation 'selector: a field of a global is written at its first' src/compiler/native/amd64/isel.iyi \
    'direct[0], direct[1] + flat[k][0], lt)' 'direct[0], flat[k][0], lt)' \
    -- changes_a_function native_cg float || fail "the floats' code does not see a global's field written"
  prove_mutation 'selector: what an asm statement writes over is not said' src/compiler/native/amd64/isel.iyi \
    '    clobbered.each { |d| defs << d }' '    nil' \
    -- changes_a_function native_cg float || fail "the floats' code does not see a statement's registers"
  prove_mutation 'selector: a magnitude has its sign' src/compiler/native/amd64/isel.iyi \
    'sign ? 6_i64 : 2_i64' '6_i64' \
    -- changes_a_function native_cg float || fail "the floats' code does not see a sign"
else
  host_limited 'the proofs of the machine code check need Linux x86_64'
fi

echo
if [ "$failed" -eq 0 ]; then
  echo 'ALL NATIVE FLOW CHECKS PASSED!'
  exit 0
fi
echo 'SOME NATIVE FLOW CHECKS FAILED'
exit 1
