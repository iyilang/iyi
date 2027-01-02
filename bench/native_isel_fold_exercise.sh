#!/usr/bin/env bash
# AArch64 selector folds: MIR shape, hosted execution parity and mutations.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
REPO=$(pwd)
. bench/lib/host.sh || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then
  echo "a functional Python interpreter is required" >&2
  exit 1
fi
if [ "$HOST_OS" = darwin ]; then
  export PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:"$PATH"
  export LIBRARY_PATH=${LIBRARY_PATH:-/opt/homebrew/opt/bdw-gc/lib}
fi
export IYI_PATH="$(native_path "$REPO/src")"
unset IYI_NATIVE_REGALLOC
WORK=$(mktemp -d "${TMPDIR:-/tmp}/native-isel-fold.XXXXXX") || exit 1
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
failed=0
fail() { echo "FAIL: $*"; failed=1; }
. bench/lib/native_signature.sh
. bench/lib/bounded_run.sh
. bench/lib/mutation.sh
export NATIVE_SIGNATURE_FAILURE_FILE="$WORK/signature-failure"
FIX=bench/fixtures/native_isel_fold
DRV="$WORK/native_cg$EXE"
export S10_DIVISION_IR="$WORK/division.ir"
if ! "$PY" "$(native_path "$FIX/division_table.py")" "$(native_path "$WORK")"; then
  echo "SOME NATIVE ISEL FOLD CHECKS FAILED"
  exit 1
fi

build_driver() {
  ./bin/iyi build -o "$(native_path "$1")" "$(native_path src/compiler/tools/native_cg.iyi)" >"$WORK/build.$(basename "$1").log" 2>&1
}

emit_obj() {
  local drv=$1 clean=$2 ir=$3 prefix=$4
  [ -x "$drv" ] && [ -f "$ir" ] || return 2
  rm -f "$prefix.o" || return 2
  IYI_NATIVE_MIR_CLEAN=$clean "$drv" obj "$(native_path "$ir")" "$(native_path "$prefix.o")" >"$prefix.obj.log" 2>&1 || return 2
  [ -s "$prefix.o" ] || return 2
}

run_obj() {
  local prefix=$1
  cc "$prefix.o" bench/fixtures/native_cg/rt_stub.c -o "$prefix.bin" >"$prefix.link.log" 2>&1 || return 2
  native_signature_ok "$prefix.bin" || return 2
  bounded_run 20 "$prefix.bin" "$prefix"
}

# A mismatch or a timeout is a detected behavioral defect; setup failures are invalid.
check_output() {
  local drv=$1 clean=$2 key=$3 prefix="$WORK/check.$3.$2" rc ext ir="$FIX/$3.ir"
  [ "$key" != division ] || ir="$WORK/division.ir"
  [ -f "$WORK/expected.$key.out" ] && [ -f "$WORK/expected.$key.status" ] || return 2
  emit_obj "$drv" "$clean" "$ir" "$prefix" || { cat "$prefix.obj.log" 2>/dev/null || true; return 2; }
  run_obj "$prefix"
  rc=$?
  [ "$rc" -ne 1 ] || { echo "decisive: $key timed out"; return 1; }
  [ "$rc" -eq 0 ] || { cat "$prefix.link.log" 2>/dev/null || true; return 2; }
  for ext in out status; do
    cmp -s "$prefix.$ext" "$WORK/expected.$key.$ext"
    rc=$?
    [ "$rc" -ne 1 ] || { echo "decisive: $key $ext differs from the hosted twin"; return 1; }
    [ "$rc" -eq 0 ] || return 2
  done
  return 0
}

echo "== 1. build the native codegen driver"
if ! build_driver "$DRV"; then
  cat "$WORK/build.$(basename "$DRV").log"
  echo "SOME NATIVE ISEL FOLD CHECKS FAILED"
  exit 1
fi

echo "== 1b. check branch bounds and far-branch relaxation"
cat >"$WORK/branch_bounds.iyi" <<'IYI'
module branch_bounds

import compiler/native/mir::{MFunction, MBlock, MInst, MOp, Operand, OperandKind, FrameInfo}
import compiler/native/aarch64/encode::{Encoder, encode_function}
import compiler/native/emit::{EncodedFunction, EncodeError}

def check(op : MOp, delta : Int64, accepted : Bool) : Nil
  enc = Encoder.new(FrameInfo.new)
  branch = MInst.new(op.value.to_i32)
  branch.uses << Operand.new(OperandKind::Physical, 1)
  branch.target = 1
  enc.emit(branch)
  enc.finish([0_i64, delta])
  raise "branch range #{op} #{delta}" unless enc.failure.nil? == accepted
end
def check_long(bytes : Array(UInt8), pos : Int32, middle : UInt8, high : UInt8, target : Int64) : Nil
  raise "wrong inverse branch" unless bytes[pos] == 0x41_u8 && bytes[pos + 1] == 0_u8 && bytes[pos + 2] == middle && bytes[pos + 3] == high
  word = bytes[pos + 4].to_i64 | (bytes[pos + 5].to_i64 << 8) | (bytes[pos + 6].to_i64 << 16) | (bytes[pos + 7].to_i64 << 24)
  raise "missing long branch" unless (word & 0xFC000000_i64) == 0x14000000_i64
  delta = word & 0x3FFFFFF_i64
  delta = delta - 0x4000000_i64 if delta >= 0x2000000_i64
  raise "wrong long-branch target" unless (pos + 4).to_i64 + delta * 4_i64 == target
end

def check_relaxation : Nil
  fn = MFunction.new("relaxed")
  first = MBlock.new(0, "first")
  last = MBlock.new(1, "last")
  fn.blocks << first
  fn.blocks << last
  [MOp::Bcond, MOp::Cbz, MOp::Cbnz, MOp::Tbz, MOp::Tbnz].each do |op|
    branch = MInst.new(op.value.to_i32)
    branch.target = 1
    branch.imm = 5_i64
    branch.uses << Operand.new(OperandKind::Physical, 1)
    first.insts << branch
  end
  filler = MInst.new(MOp::Brk.value.to_i32)
  n = 0
  while n < 262144
    first.insts << filler
    n = n + 1
  end
  back = MInst.new(MOp::Tbz.value.to_i32)
  back.target = 0
  back.imm = 5_i64
  back.uses << Operand.new(OperandKind::Physical, 1)
  last.insts << back
  result = encode_function(fn)
  raise result.as(EncodeError).message if result.is_a?(EncodeError)
  encoded = result.as(EncodedFunction)
  target = encoded.block_offsets[1]
  check_long(encoded.bytes, 0, 0_u8, 0x54_u8, target)
  check_long(encoded.bytes, 8, 0_u8, 0xB5_u8, target)
  check_long(encoded.bytes, 16, 0_u8, 0xB4_u8, target)
  check_long(encoded.bytes, 24, 0x28_u8, 0x37_u8, target)
  check_long(encoded.bytes, 32, 0x28_u8, 0x36_u8, target)
  check_long(encoded.bytes, target.to_i32, 0x28_u8, 0x37_u8, 0_i64)
end


check(MOp::Cbz, 1048572_i64, true)
check(MOp::Cbz, 1048576_i64, false)
check(MOp::Cbnz, -1048576_i64, true)
check(MOp::Cbnz, -1048580_i64, false)
check(MOp::Bcond, 1048572_i64, true)
check(MOp::Bcond, 1048576_i64, false)
check(MOp::Tbz, 32764_i64, true)
check(MOp::Tbz, 32768_i64, false)
check(MOp::Tbnz, -32768_i64, true)
check(MOp::Tbnz, -32772_i64, false)
check_relaxation
puts "far branch relaxation: 5 forward forms and 1 backward form checked"
puts "branch displacement bounds: 10 checked"
IYI
if ! ./bin/iyi build -o "$(native_path "$WORK/branch_bounds$EXE")" "$(native_path "$WORK/branch_bounds.iyi")" >"$WORK/branch_bounds.log" 2>&1; then
  cat "$WORK/branch_bounds.log"
  fail "branch displacement check did not build"
elif ! "$WORK/branch_bounds$EXE"; then
  fail "branch displacement check failed"
fi

cat >"$WORK/check_mir.py" <<'PY'
import os
import re
import subprocess
import sys
from pathlib import Path

drv, fixture_dir = sys.argv[1:]
fixture_dir = Path(fixture_dir)
errors = []
defects = []
checks = 0

def dump(fixture, function, clean):
    env = dict(os.environ, IYI_NATIVE_MIR_CLEAN=str(clean))
    try:
        ir = Path(os.environ["S10_DIVISION_IR"]) if fixture == "division" else fixture_dir / (fixture + ".ir")
        proc = subprocess.run([drv, "mir", str(ir), function],
                              env=env, capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired) as exc:
        errors.append(f"{function}: cannot run MIR driver: {exc}")
        return ""
    if proc.returncode or not proc.stdout.startswith("function " + function + "\n"):
        errors.append(f"{function}: invalid MIR: {proc.stderr.strip()}")
        return ""
    return proc.stdout

def expect(fixture, function, required, forbidden=(), clean=1):
    global checks
    text = dump(fixture, function, clean)
    if not text:
        return
    checks += 1
    for pattern in required:
        if not re.search(pattern, text, re.MULTILINE):
            defects.append(f"{function}: missing {pattern}")
    for pattern in forbidden:
        if re.search(pattern, text, re.MULTILINE):
            defects.append(f"{function}: unexpected {pattern}")

op = lambda name: r"^  " + name + r"/"
expect("branches", "compare", [op("CmpImm"), r"#imm=5", op("Bcond")], [op("Cset"), op("Cmp")])
expect("branches", "shared_cmp", [op("Cset")])
expect("branches", "null_eq", [op("Cbnz")], [op("Cset"), op("CmpImm")])
for fn, original, inverse in [("zero_eq", "Cbz", "Cbnz"), ("zero_ne", "Cbnz", "Cbz"),
                              ("bit_zero", "Tbz", "Tbnz"), ("bit_one", "Tbnz", "Tbz")]:
    absent = [op("Cset"), op("Cmp"), op("CmpImm"), op("And"), op("AndImm")]
    expect("branches", fn, [op(original) + r".*target=1"], absent, 0)
    expect("branches", fn, [op(inverse) + r".*target=2"], [op(original)] + absent, 1)
expect("memory", "frame", [r"StrFrame/64 .*slot0\+16", r"LdrFrame/64 .*slot0\+16"], [op("AddrFrame")])
expect("memory", "read_next", [r"Ldr/64 .*#imm=8"], [op("Add"), op("AddImm"), op("AddrFrame")])
expect("memory", "read_prev", [r"Ldr/64 .*#imm=-8"], [op("Add"), op("AddImm"), op("AddrFrame")])
expect("memory", "big_frame", [r"StrFrame/64 .*slot0\+65536", r"LdrFrame/64 .*slot0\+65536"], [op("AddrFrame")])
expect("immediates", "add_small", [op("AddImm"), r"#imm=4095"], [op("Add"), op("MovImm")])
expect("immediates", "add_negative", [op("SubImm"), r"#imm=37"], [op("Add"), op("MovImm")])
expect("immediates", "sub_negative", [op("AddImm"), r"#imm=42"], [op("Sub"), op("MovImm")])
expect("immediates", "add_large", [op("MovImm"), r"#imm=4096", op("Add")], [op("AddImm")])
expect("immediates", "logic", [op("AndImm"), op("OrrImm"), op("EorImm")], [op("And"), op("Orr"), op("Eor")])
expect("immediates", "repeat_mask", [op("EorImm")], [op("Eor"), op("MovImm")])
expect("immediates", "shifts", [op("LslImm"), op("LsrImm"), op("AsrImm")], [op("Lsl"), op("Lsr"), op("Asr")])
expect("immediates", "negative_compare", [op("CmnImm"), r"#imm=42", op("Bcond")], [op("Cmp"), op("Cset")])
expect("immediates", "large_compare", [op("MovImm"), r"#imm=4096", op("Cmp")], [op("CmpImm"), op("Cset")])
expect("immediates", "unsigned_narrow_compare", [op("CmpImm") + r".*#imm=200$", op("Bcond")], [op("CmnImm"), op("Cset")])
for fn, arithmetic in [("sadd64", "Adds"), ("ssub64", "Subs"), ("uadd64", "Adds"),
                       ("usub64", "Subs"), ("smul64", "Smulh"), ("umul64", "Umulh"),
                       ("sadd8", "Add"), ("uadd8", "Add")]:
    expect("overflow", fn, [op(arithmetic), op("Bcond")], [op("Cset")])
expect("overflow", "early_value", [op("Cset"), op("Cbz")])
# An unsigned i32 add or subtract reads the carry of the 64-bit result, never the signed 32-bit V flag.
expect("overflow", "uadd32", [op("Add"), op("Cmp")], [op("Adds")])
expect("overflow", "usub32", [op("Sub"), op("Cmp")], [op("Subs")])
for fn in ("overflow_zero", "overflow_narrow_zero"):
    expect("deferred", fn, [op("Bcond"), r"^  Cb(n)?z/"], [op("Tbz"), op("Tbnz"), op("Cset")])
expect("deferred", "overflow_compare", [op("Adds"), op("CmnImm"), op("Bcond")], [op("Cset")])
expect("deferred", "multi_bit", [op("AndImm"), r"^  Cb(n)?z/"], [op("Tbz"), op("Tbnz"), op("Cset")])
expect("deferred", "nested_compare", [op("Bcond")], [op("Cset"), op("Tbz"), op("Tbnz")])
expect("deferred", "hint_compare", [op("Cset"), r"^  Cb(n)?z/"], [op("Tbz"), op("Tbnz")])
expect("deferred", "gep_other", [op("AddImm"), op("Ldr"), r"^  Cb(n)?z/"], [op("Tbz"), op("Tbnz")])
for fn in ("load64", "load32", "load16", "load8"):
    expect("indexed", fn, [op("LdrReg")], [op("Mul")])
for fn in ("store64", "store32", "store16", "store8"):
    expect("indexed", fn, [op("StrReg")], [op("Mul")])
expect("indexed", "wrong_scale", [op("LslImm"), op("Ldr")], [op("LdrReg"), op("Mul")])
expect("indexed", "shared_address", [op("LdrReg"), op("StrReg")], [op("Mul"), op("LslImm")])
for fn in ("shared_mixed", "shared_value", "shared_across", "frame_across"):
    expect("indexed", fn, [op("Ldr")], [op("LdrReg")])
expect("indexed", "shared_field", [r"Ldr/64 .*#imm=8", r"Str/64 .*#imm=8"], [op("AddImm")])
# An address ahead of its base, or at a number of elements the program computes, is held itself over a call: the collector may be
# asked in it, and the base can be the end of the buffer.
expect("indexed", "held_behind", [op("SubImm") + r".*#imm=8", op("Ldr")], [r"Ldr/64 .*#imm=-8"])
expect("indexed", "held_index", [op("Ldr")], [op("LdrReg")])
expect("indexed", "held_pair", [op("SubImm") + r".*#imm=8", op("SubImm") + r".*#imm=16"], [r"^  Ldp/64 .*#imm=-16"])
# A call that stands on another way holds nothing.
expect("indexed", "held_apart", [r"Ldr/64 .*#imm=-8"], [op("SubImm") + r".*#imm=8$"])
expect("indexed", "named_behind", [r"Ldr/64 .*#imm=-8", r"Str/64 .*#imm=-8"], [op("SubImm") + r".*#imm=8$"])
for fn in ("trunc_zext", "trunc_sext"):
    expect("indexed", fn, [], [op("Ubfm") + r".*#imm=32", op("Sbfm") + r".*#imm=32"])
for fn in ("s16_m7", "u8_p3", "u16_p7", "u32_p10", "u64_p7"):
    expect("division", fn, [op("Umulh"), op("Msub")], [op("Sdiv"), op("Udiv")])
# A positive signed divisor takes a signed reciprocal: no magnitude, no sign mask to restore.
for fn in ("s8_p3", "s32_p10", "s64_p7", "s64_p25"):
    expect("division", fn, [op("Smulh"), op("Msub")], [op("Sdiv"), op("Udiv"), op("Umulh")])
for fn in ("u8_p2", "u16_p64", "u32_p2", "u64_p64"):
    expect("division", fn, [op("LsrImm"), op("Msub")], [op("Sdiv"), op("Udiv"), op("Umulh")])
# A negative signed divisor flips the quotient's sign mask: the magnitude quotient of |d| is negated once more.
for bits in (8, 16, 32, 64):
    for d in (3, 7, 10):
        expect("division", f"s{bits}_m{d}", [r"^  MovImm/64 x\d+ #imm=-1$"])
        expect("division", f"s{bits}_p{d}", [], [r"^  MovImm/64 x\d+ #imm=-1$"])
for fn in ("add_left", "add_right", "narrow"):
    expect("mulacc", fn, [op("Madd")], [op("Mul")])
expect("mulacc", "sub_left", [op("Neg"), op("Madd")], [op("Mul")])
expect("mulacc", "sub_right", [op("Msub")], [op("Mul")])
expect("rotate", "rotate", [r"^  RorImm/64 .*#imm=51"], [op("LslImm"), op("LsrImm"), op("Orr")])
expect("rotate", "rotate_narrow", [r"^  RorImm/32 .*#imm=27"], [op("LslImm"), op("LsrImm"), op("Orr")])
expect("rotate", "not_rotate_amounts", [op("LslImm"), op("LsrImm"), op("Orr")], [r"^  RorImm/"])
expect("rotate", "not_rotate_values", [op("LslImm"), op("LsrImm"), op("Orr")], [r"^  RorImm/"])
expect("rotate", "xor_rotate", [r"^  RorImm/64", op("Eor")], [op("LslImm"), op("LsrImm"), op("Orr")])
expect("zload", "byte_zext", [r"^  Ldr/8 "], [op("Sbfm"), op("Ubfm")])
expect("zload", "half_zext", [r"^  Ldr/16 "], [op("Sbfm"), op("Ubfm")])
expect("zload", "byte_at", [r"^  LdrReg/8 "], [op("Sbfm"), op("Ubfm")])
expect("zload", "byte_shared", [r"^  Ldr/8 ", op("Ubfm")])
expect("incr", "bumped", [r"^  Ldr/32 ", r"^  AddsImm/32 ", r"^  Str/32 "], [op("Sbfm")])
expect("incr", "bumped_and_read", [r"^  SubsImm/32 ", op("Sbfm"), r"^  Str/32 "])
expect("mulacc", "shared_mul", [op("Mul")], [op("Madd"), op("Msub")])
expect("mulacc", "constant_add", [op("Mul"), op("AddImm")], [op("Madd"), op("Msub")])
expect("mulacc", "constant_sub", [op("Mul"), op("SubImm")], [op("Madd"), op("Msub")])
for fn in ("choose", "choose_hint"):
    expect("select", fn, [op("CmpImm"), op("Csel")], [op("Cset")])
expect("select", "choose_shared", [op("Cset"), op("Csel")])
for fn in ("float_ordered", "float_unordered"):
    expect("select", fn, [op("FCmp"), op("Csel")], [op("Cset")])
expect("select", "float_composite", [op("FCmp"), op("Cset"), op("Csel")])
# A float constant one of a branch's several compares takes is read where that compare is made, so the compare reads it from memory.
expect("float_range", "inside", [op("OpMemSym")])
# A branch on floats is the compare and its conditions, two where neither less nor greater alone says it; one on several tests is a
# branch each, to the way one of them settles.
branches = lambda *ways: r"".join(rf"(?:^  (?!Bcond)\S.*\n)*^  Bcond/64 cond={cond} target={target}\n" for cond, target in ways)
none = [op("Cset"), op("Cbz"), op("Cbnz")]
expect("float_branch", "is_olt", [branches((5, 2))], none)
expect("float_branch", "is_one", [branches((4, 1), (13, 2))], none)
expect("float_branch", "is_ueq", [branches((0, 1), (7, 2))], none)
expect("float_branch", "or_olt_oge", [branches((4, 1), (11, 2))], none)
expect("float_branch", "and_olt_oge", [branches((5, 2), (11, 2))], none)
expect("float_branch", "and_one_ueq", [branches((0, 2), (6, 2), (4, 2), (12, 2))], none)
expect("float_branch", "mixed", [branches((10, 2), (5, 2))], none)
expect("float_branch", "shared", [op("Cset")])
expect("float_branch", "numbers", [r"^  FMovImm/64f .*#imm=64$", r"^  FMovImm/64f .*#imm=191$", r"^  FMovImm/64f .*#imm=127$", r"^  FMovImm/64f .*#imm=-1$",
                                   r"^  MovImm/64 .*#imm=4629700416936869888$", r"^  MovImm/64 .*#imm=4593390144941195264$", r"^  MovImm/64 .*#imm=4628774364263491830$"])
for fn in ("load_pair", "interleaved", "reverse_pair", "narrow_pair", "float_pair"):
    expect("pairs", fn, [op("Ldp")], [op("Ldr")])
expect("pairs", "store_pair", [op("Stp")], [op("Str")])
for fn in ("load_gap", "different_bases"):
    expect("pairs", fn, [op("Ldr")], [op("Ldp")])
# Volatile and atomic loads, and an integer load beside a floating one, are never combined.
for fn in ("volatile_pair", "mixed_pair"):
    expect("pairs", fn, [op("Ldr")], [op("Ldp")])
expect("pairs", "atomic_pair", [op("Ldar")], [op("Ldp")])
expect("leaf", "plain_leaf", [op("Ret")], [op("StpFpLr"), op("MovFp"), op("LdpFpLr"), op("SpAdjust")])
expect("leaf", "slot_leaf", [op("StpFpLr"), op("LdrFrame"), op("StrFrame"), op("LdpFpLr")])
expect("leaf", "stack_arg", [op("StpFpLr"), r"Ldr/64 .*x29", op("LdpFpLr")])
expect("leaf", "asm_leaf", [op("StpFpLr"), op("InlineAsm"), op("LdpFpLr")])
expect("leaf", "saved_leaf", [op("StpFpLr"), op("Stp"), op("Ldp"), op("LdpFpLr")])
expect("leaf", "nonleaf", [op("StpFpLr"), op("Bl"), op("LdpFpLr")])
# A small frame with no outgoing area moves sp once, with its record's push and pop.
once = lambda bytes: [r"^  StpFpLr/64 #imm=" + str(bytes) + "$", r"^  LdpFpLr/64 #imm=" + str(bytes) + "$"]
twice = [r"^  StpFpLr/64$", op("SpAdjust"), r"^  LdpFpLr/64$"]
expect("leaf", "slot_caller", once(32), [op("SpAdjust")])
expect("leaf", "big_slot", once(496), [op("SpAdjust")])
expect("leaf", "too_big_slot", twice)
expect("leaf", "stack_kept", twice + [r"Ldr/64 .*x29 #imm=16$"])
expect("leaf", "main", [r"^  StpFpLr/64$", op("SpAdjust")])
# Darwin's `__iyi_main` and initializers keep hosted's frame: the record is saved and x29 is not pointed at it (std/debug's
# backtrace has no `__iyi_program` and no `__iyi_main` under an initializer).
expect("leaf", "__iyi_main", [op("StpFpLr"), op("Bl"), op("LdpFpLr")], [op("MovFp")])
expect("leaf", "~Leaf::value:init", [op("StpFpLr"), op("Bl"), op("LdpFpLr")], [op("MovFp")])
expect("leaf", "~Leaf::state:const_init", [op("StpFpLr"), op("Bl"), op("LdpFpLr")], [op("MovFp")])
# R6, narrow selection: a signed i32 checked add or subtract uses the 32-bit flag-setting form and branches on vs;
# nsw and unsigned constant division skip the canonicalising extension. The entry canonicalisation of the parameters
# comes before each operation, so each forbidden shape looks after the operation.
for clean in (0, 1):
    expect("narrow", "sadd32", [r"^  Adds/32 ", op("Bcond")], [r"^  Adds/64", op("Cmp"), op("Cset")], clean)
    expect("narrow", "ssub32", [r"^  Subs/32 ", op("Bcond")], [r"^  Subs/64", op("Cmp"), op("Cset")], clean)
    expect("narrow", "sadd32_value", [r"^  Adds/32 ", op("Cset")], [r"^  Adds/64", op("Cmp")], clean)
    expect("narrow", "ssub32_value", [r"^  Subs/32 ", op("Cset")], [r"^  Subs/64", op("Cmp")], clean)
    expect("narrow", "wrap_add32", [r"^  Add/64[\s\S]*^  Sbfm/"], [], clean)
    expect("narrow", "nsw_add32", [r"^  Add/64"], [r"^  Add/64[\s\S]*^  Sbfm/"], clean)
    expect("narrow", "nsw_mul16", [r"^  Mul/64"], [r"^  Mul/64[\s\S]*^  Sbfm/"], clean)
    expect("narrow", "nsw_sub8", [r"^  Sub/64"], [r"^  Sub/64[\s\S]*^  Sbfm/"], clean)
    expect("narrow", "urem7", [r"^  Msub/64"], [r"^  Msub/64[\s\S]*^  Sbfm/"], clean)
    expect("narrow", "udiv3", [r"^  Umulh/64"], [r"^  Umulh/64[\s\S]*^  Sbfm/"], clean)
    expect("narrow", "udiv1", [r"^  Ubfm/64[\s\S]*^  Sbfm/"], [], clean)
    for fn, instruction in (("and32", "And"), ("or16", "Orr"), ("xor8", "Eor"), ("and_mask32", "AndImm"), ("ashr8", "Asr"), ("ashr_imm16", "AsrImm"), ("lshr_imm32", "LsrImm")):
        expect("narrow", fn, [op(instruction)], [op(instruction) + r"[\s\S]*^  Sbfm/"], clean)
    expect("narrow", "lshr_zero32", [r"^  LsrImm/64[\s\S]*^  Sbfm/"], [], clean)
# N1: selection changes and their refused forms, before and after MIR cleanup.
for clean in (0, 1):
    expect("n1_imm_checked", "sadd", [r"^  AddsImm/64 .*#imm=1", op("Bcond")], [r"^  MovImm/64 .*#imm=1$"], clean)
    expect("n1_imm_checked", "sneg", [r"^  AddsImm/32 .*#imm=1", op("Cset")], [r"^  SubsImm/"], clean)
    expect("n1_imm_checked", "uadd", [r"^  AddsImm/32 .*#imm=1", op("Bcond")], [r"^  MovImm/64 .*#imm=1$"], clean)
    expect("n1_imm_checked", "usub", [r"^  SubsImm/64 .*#imm=1", op("Bcond")], [r"^  MovImm/64 .*#imm=1$"], clean)
    expect("n1_imm_checked", "outside", [op("Adds"), r"^  MovImm/64 .*#imm=4096"], [op("AddsImm")], clean)
    expect("n1_imm_checked", "unsigned_negative", [op("Subs"), r"^  MovImm/64 .*#imm=-1"], [op("SubsImm")], clean)
    for fn, instruction in (("nsw_add", "AddImm"), ("nsw_sub", "SubImm"), ("nsw_shift", "LslImm")):
        expect("n1_nsw_imm", fn, [op(instruction)], [op(instruction) + r"[\s\S]*^  Sbfm/"], clean)
    for fn, instruction in (("wrap_add", "AddImm"), ("wrap_shift", "LslImm")):
        expect("n1_nsw_imm", fn, [op(instruction) + r"[\s\S]*^  Sbfm/"], [], clean)
    expect("n1_ldpsw", "load_signed_pair", [r"^  Ldp/32 "], [r"^  Ldp/32 [\s\S]*^  Sbfm/"], clean)
    expect("n1_ldpsw", "load_64_pair", [r"^  Ldp/64 "], [op("Ldr")], clean)
    expect("n1_movn", "negative_constant", [r"^  MovImm/64 .*#imm=-65538"], [], clean)
    expect("n1_movn", "positive_constant", [r"^  MovImm/64 .*#imm=4660"], [], clean)
    expect("n1_pow2", "div2", [op("AsrImm"), op("LsrImm"), op("Add")], [op("Sdiv"), op("Umulh"), op("Eor")], clean)
    expect("n1_pow2", "rem2", [op("AsrImm"), op("LsrImm"), op("LslImm"), op("Sub")], [op("Sdiv"), op("Msub")], clean)
    expect("n1_pow2", "negative_divisor", [op("Eor")], [], clean)
    expect("n1_pow2", "mul4", [op("LslImm"), op("AsrImm"), op("Cmp")], [op("Mul"), op("Smulh")], clean)
    expect("n1_pow2", "umul4", [op("LslImm"), op("LsrImm"), op("Cset")], [op("Mul"), op("Umulh")], clean)
    expect("n1_pow2", "mul3", [op("Mul"), op("Smulh")], [op("LslImm")], clean)
    expect("n1_pow2", "mulmin", [op("Mul"), op("Smulh")], [op("LslImm")], clean)
    # A narrow operand's sign is bit 31's: nothing reads past it, so the branch tests the W register (aarch64/narrow.iyi).
    for fn, bit in (("slt_zero", 63), ("sge_zero", 63), ("sgt_negative_one", 63), ("sle_negative_one", 63), ("slt_narrow", 31)):
        expect("n1_sign_branch", fn, [r"^  Tb(n)?z/64 .*#imm=%d" % bit], [op("Cset"), op("Cmp"), op("CmpImm"), op("CmnImm")], clean)
    expect("n1_sign_branch", "shared_sign", [op("Cset")], [op("Tbz"), op("Tbnz")], clean)
    for fn in ("slt_i1", "sge_i1"):
        expect("n1_sign_branch_i1", fn, [op("Bcond")], [op("Tbz"), op("Tbnz")], clean)
for problem in errors:
    print("INVALID: " + problem)
for problem in defects:
    print("decisive: " + problem)
print(f"MIR shape checks: {checks}")
if errors or checks == 0:
    sys.exit(2)
if defects:
    sys.exit(1)
PY

echo "== 2. assert folded and retained MIR shapes"
if ! "$PY" "$(native_path "$WORK/check_mir.py")" "$(native_path "$DRV")" "$(native_path "$FIX")"; then
  fail "MIR shape checks"
fi
# For each width, the shift must consume the zero-extension, not the signed input.
check_unsigned_shift_shape() {
  "$PY" - "$(native_path "$1")" "$(native_path "$FIX/unsigned_shift.ir")" <<'PY'
import os
import re
import subprocess
import sys

driver, fixture = sys.argv[1:]
checks = 0
for clean in ("0", "1"):
    for bits in (8, 16, 32):
        name = f"shift{bits}"
        try:
            proc = subprocess.run([driver, "mir", fixture, name],
                                  env=dict(os.environ, IYI_NATIVE_MIR_CLEAN=clean,
                                           IYI_NATIVE_REGALLOC="linear"),
                                  capture_output=True, text=True, timeout=60)
        except (OSError, subprocess.TimeoutExpired) as exc:
            print(f"INVALID {name}: {exc}")
            sys.exit(2)
        if proc.returncode or not proc.stdout.startswith(f"function {name}\n"):
            print(f"INVALID {name}: {proc.stderr or proc.stdout}")
            sys.exit(2)
        lines = proc.stdout.splitlines()
        shifts = [(index, re.fullmatch(r"  LsrImm/64 x\d+, (x\d+) #imm=1", line))
                  for index, line in enumerate(lines)]
        shifts = [(index, match) for index, match in shifts if match]
        if len(shifts) != 1:
            print(f"decisive: {name} clean={clean} expected one immediate shift")
            sys.exit(1)
        index, shift = shifts[0]
        expected = rf"  Ubfm/64 {shift.group(1)}, x\d+ #imm={bits}"
        if index == 0 or not re.fullmatch(expected, lines[index - 1]):
            print(f"decisive: {name} clean={clean} shift input is not zero-extended from {bits} bits")
            sys.exit(1)
        checks += 1
print(f"unsigned narrow shifts: {checks} zero-extension data-flow checks")
PY
}

if ! check_unsigned_shift_shape "$DRV"; then
  fail "unsigned immediate shift shape"
fi

if [ "$HOST_ID" = darwin-arm64 ]; then
  if ! ./bin/iyi build -o "$(native_path "$WORK/unsigned_shift.hosted$EXE")" \
      "$(native_path "$FIX/unsigned_shift.iyi")" >"$WORK/unsigned_shift.hosted.log" 2>&1; then
    cat "$WORK/unsigned_shift.hosted.log"
    fail "unsigned_shift: hosted twin did not build"
  elif ! bounded_run 20 "$WORK/unsigned_shift.hosted$EXE" "$WORK/expected.unsigned_shift" ||
       [ "$(cat "$WORK/expected.unsigned_shift.status")" != 0 ]; then
    fail "unsigned_shift: hosted twin could not be observed"
  else
    for mode in 0 1; do
      if ! check_output "$DRV" "$mode" unsigned_shift; then
        fail "unsigned_shift: clean=$mode differs from hosted negative-input twin"
      else
        echo "parity: unsigned_shift negative inputs (clean=$mode)"
      fi
    done
  fi
fi


echo "== 3. compare native execution with hosted twins"
if [ "$HOST_ID" = darwin-arm64 ]; then
  for tool in cc perl; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      fail "required runtime tool is missing: $tool"
      echo "SOME NATIVE ISEL FOLD CHECKS FAILED"
      exit 1
    fi
  done
  for key in branches memory immediates overflow deferred indexed division mulacc rotate select pairs leaf zload incr n1_imm_checked n1_nsw_imm n1_ldpsw n1_movn n1_pow2 n1_sign_branch n1_sign_branch_i1 float_branch; do
    source="$FIX/$key.iyi"
    [ "$key" != division ] || source="$WORK/division.iyi"
    if ! ./bin/iyi build -o "$(native_path "$WORK/$key.hosted$EXE")" "$(native_path "$source")" >"$WORK/$key.hosted.log" 2>&1; then
      cat "$WORK/$key.hosted.log"
      fail "$key: hosted twin did not build"
      continue
    fi
    if ! bounded_run 20 "$WORK/$key.hosted$EXE" "$WORK/expected.$key"; then
      fail "$key: hosted twin could not be observed"
      continue
    fi
    expected_status=0
    [ "$key" != n1_imm_checked ] || expected_status=133
    if [ "$(cat "$WORK/expected.$key.status")" != "$expected_status" ]; then
      fail "$key: hosted twin exited nonzero"
      continue
    fi
    parity_ok=1
    for mode in 0 1; do
      if ! check_output "$DRV" "$mode" "$key"; then
        parity_ok=0
        fail "$key: clean=$mode differs from hosted"
      fi
      if [ "$key" = pairs ] && ! IYI_NATIVE_REGALLOC=pin check_output "$DRV" "$mode" "$key"; then
        parity_ok=0
        fail "$key: pin allocator clean=$mode differs from hosted"
      fi
    done
    [ "$parity_ok" -eq 0 ] || echo "parity: $key (clean=0,1)"
  done
  # R6: narrow overflow, wrap, nsw and unsigned constant division, against the hosted twin.
  if ! ./bin/iyi build -o "$(native_path "$WORK/narrow.hosted$EXE")" "$(native_path "$FIX/narrow.iyi")" >"$WORK/narrow.hosted.log" 2>&1; then
    cat "$WORK/narrow.hosted.log"
    fail "narrow: hosted twin did not build"
  elif ! bounded_run 20 "$WORK/narrow.hosted$EXE" "$WORK/expected.narrow"; then
    fail "narrow: hosted twin could not be observed"
  elif [ "$(cat "$WORK/expected.narrow.status")" != 0 ]; then
    fail "narrow: hosted twin exited nonzero"
  else
    parity_ok=1
    for mode in 0 1; do
      if ! check_output "$DRV" "$mode" narrow; then
        parity_ok=0
        fail "narrow: clean=$mode differs from hosted"
      fi
    done
    [ "$parity_ok" -eq 0 ] || echo "parity: narrow (clean=0,1)"
  fi
else
  host_limited "Darwin objects cannot be linked or executed on $HOST_ID"
fi

MUTATION_INVALID="$WORK/mutation.invalid"
check_mutant() {
  local key=$1 mutant="$WORK/mutant$EXE" rc
  if ! build_driver "$mutant"; then
    cat "$WORK/build.$(basename "$mutant").log"
    touch "$MUTATION_INVALID"
    return 2
  fi
  if [ "$key" = deferred ]; then
    if ! "$mutant" mir "$(native_path "$FIX/deferred.ir")" overflow_zero >"$WORK/mutant.deferred.log" 2>&1; then
      if grep -q 'index 1 out of range for 1 elements' "$WORK/mutant.deferred.log"; then
        echo "decisive: deferred overflow leaf was mistaken for a bit test"
        return 1
      fi
      cat "$WORK/mutant.deferred.log"
      touch "$MUTATION_INVALID"
      return 2
    fi
  fi
  check_output "$mutant" 1 "$key"
  rc=$?
  if [ "$rc" -eq 2 ]; then
    touch "$MUTATION_INVALID"
    return 2
  fi
  return "$rc"
}

prove_fold_mutation() {
  local label=$1 file=$2 old=$3 new=$4 key=$5
  rm -f "$MUTATION_INVALID"
  if ! prove_mutation "$label" "$file" "$old" "$new" -- check_mutant "$key"; then
    fail "mutation was not caught: $label"
  fi
  [ ! -e "$MUTATION_INVALID" ] || fail "mutation check had invalid setup: $label"
}

check_unsigned_shift_mutant() {
  local mutant="$WORK/mutant.shift$EXE" rc=0
  if ! build_driver "$mutant"; then
    cat "$WORK/build.$(basename "$mutant").log"
    touch "$MUTATION_INVALID"
    return 0
  fi
  check_unsigned_shift_shape "$mutant" || rc=$?
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 1 ]; then
    touch "$MUTATION_INVALID"
    return 0
  fi
  return "$rc"
}

if ! prove_mutation "unsigned immediate shift: omit zero-extension" \
    src/compiler/native/aarch64/isel.iyi \
    '    a = zext(a, i.type) if op == Op::LShr' \
    '    a = zext(a, i.type) if false' \
    -- check_unsigned_shift_mutant; then
  fail "unsigned immediate shift mutation was not caught"
fi
[ ! -e "$MUTATION_INVALID" ] || fail "unsigned immediate shift mutation had invalid setup"

# Broken copies that hosted parity cannot see (paired volatile, acquire or mixed-class loads) or that only macOS runs
# (the unsigned i32 overflow form, a negative divisor's sign): each changes a MIR shape the checks hold on every host.
check_shape_mutant() {
  local mutant="$WORK/mutant.shape$EXE" rc=0
  if ! build_driver "$mutant"; then
    cat "$WORK/build.$(basename "$mutant").log"
    touch "$MUTATION_INVALID"
    return 2
  fi
  "$PY" "$(native_path "$WORK/check_mir.py")" "$(native_path "$mutant")" "$(native_path "$FIX")" || rc=$?
  [ "$rc" -le 1 ] || touch "$MUTATION_INVALID"
  return "$rc"
}
prove_shape_mutation() {
  local label=$1 old=$2 new=$3 source=${4:-src/compiler/native/aarch64/isel.iyi}
  rm -f "$MUTATION_INVALID"
  if ! prove_mutation "$label" "$source" "$old" "$new" -- check_shape_mutant; then
    fail "mutation was not caught: $label"
  fi
  [ ! -e "$MUTATION_INVALID" ] || fail "mutation check had invalid setup: $label"
}
prove_shape_mutation "address: a shared address read as a value is folded away" \
  '(@uses[v]? || 0) == (@mem_uses[v]? || 0) # address-only-uses' 'true # address-only-uses'
prove_shape_mutation "address: a shared index folds outside its own block" '(@inst_blocks[gep]? == block && scales_by_access?' '(scales_by_access?'
prove_shape_mutation "address: one that leaves its base is named by its parts behind a call" \
  'if folds && !@held.held?(gep) # held-address' 'if folds # held-address'
prove_shape_mutation "address: a call is not seen between an address and its load" \
  '@stretch = @stretch + 1 # held-call' 'nil # held-call' src/compiler/native/held_addresses.iyi
prove_shape_mutation "address: a block that ends on another way counts as a call between" \
  'last != @firsts[k] # held-way' 'true # held-way' src/compiler/native/held_addresses.iyi
prove_shape_mutation "pair: two loads name the base their addresses leave" \
  'return {pointer, 0_i64} if leaves_base?(gep) && @deferred[gep]? != DeferredKind::Address # held-pair' 'nil # held-pair'
prove_shape_mutation "pair: two volatile loads become one Ldp" 'a.volatile || b.volatile || ' ''
prove_shape_mutation "pair: two acquire loads become one Ldp" \
  ' || a.ordering != Ordering::NotAtomic || b.ordering != Ordering::NotAtomic' ''
prove_shape_mutation "pair: an integer load and a floating load share one Ldp" ' && ta.float? == tb.float?' ''
prove_shape_mutation "narrow overflow: an unsigned i32 add tests the signed V flag" \
  'elsif t.bits == 32 && form.signed && !form.mul' 'elsif t.bits == 32 && !form.mul'
prove_shape_mutation "entry: darwin's __iyi_main points the frame pointer at its record" \
  '(@fn.name == "__iyi_main" || ' '(false || '
prove_shape_mutation "entry: darwin's initializers point the frame pointer at their record" \
  ' || @fn.name.ends_with?(":init") || @fn.name.ends_with?(":const_init"))' ' || false)'
prove_shape_mutation "division: a negative divisor leaves the quotient's sign unflipped" \
  'sign = binop(MOp::Eor, sign, const_gpr(-1_i64)) if raw < 0_i64' 'sign = binop(MOp::Eor, sign, const_gpr(0_i64)) if raw < 0_i64'
prove_shape_mutation "tests: an integer's opposite is itself" ': cond_invert(int_cond(test.aux_int)), target) # tests-inverse' ': int_cond(test.aux_int), target) # tests-inverse'
prove_shape_mutation "tests: a float's opposite is itself" 'holds ? cond : cond_invert(cond), target) # tests-float-inverse' 'cond, target) # tests-float-inverse'
prove_shape_mutation "tests: less or greater is equal or unordered" '(test.aux_int == 6_i64) == holds' '(test.aux_int == 6_i64) != holds'
prove_shape_mutation "tests: one of an and goes where all go" 'any, any ? t_dest : f_dest) } # tests-way' 'any, t_dest) } # tests-way'
prove_shape_mutation "tests: a float constant is read ahead of both compares" \
  'from.is_a?(Global) && from.as(Global).name.starts_with?("~float") # pool-read-at-compare' 'false # pool-read-at-compare' src/compiler/native/amd64/isel.iyi
prove_shape_mutation "number: an fmov says 32" 'exponent <= 7_i64 # float-immediate-exponent' 'exponent <= 8_i64 # float-immediate-exponent'
prove_shape_mutation "number: an fmov says what has more than four bits of fraction" '- 1_i64) == 0_i64 # float-immediate-fraction' '- 1_i64) != 1_i64 # float-immediate-fraction'

echo "== 4. mutation proofs"
if [ "$HOST_ID" = darwin-arm64 ]; then
  prove_fold_mutation "fusion: wrong comparison condition" src/compiler/native/aarch64/isel.iyi '        bc.cond = int_cond(cmp.aux_int) # fold-compare-condition' '        bc.cond = cond_eq # fold-compare-condition' branches
  prove_fold_mutation "frame: dropped slot offset" src/compiler/native/aarch64/isel.iyi '      return {Operand.new(OperandKind::FrameSlot, slot, offset), 0_i64} # fold-frame-offset' '      return {Operand.new(OperandKind::FrameSlot, slot, 0_i64), 0_i64} # fold-frame-offset' memory
  prove_fold_mutation "immediate: accept an out-of-range value" src/compiler/native/aarch64/fold.iyi '  value >= -4095_i64 && value <= 4095_i64 # fold-immediate-range' '  value >= -4095_i64 && value <= 4096_i64 # fold-immediate-range' immediates
  prove_fold_mutation "inversion: leave zero branch unchanged" src/compiler/native/target.iyi '      inst.opcode = MOp::Cbnz.value.to_i32 # invert-zero-branch' '      inst.opcode = inst.opcode # invert-zero-branch' branches
  prove_fold_mutation "deferred: overflow leaf is not a bit test" src/compiler/native/aarch64/isel.iyi '          if other.is_a?(Inst) && @deferred[other]? == DeferredKind::BitTest && bit_test(other) >= 0 # deferred-bit-test' '          if other.is_a?(Inst) && @deferred.has_key?(other) # deferred-bit-test' deferred
  prove_fold_mutation "indexed: omit access-size scale" src/compiler/native/aarch64/encode.iyi '    base = base | 0x1000_i64 if inst.size > 8 # indexed-access-scale' '    base = base | 0_i64 if inst.size > 8 # indexed-access-scale' indexed
  prove_fold_mutation "indexed: a mixed-width shared address stays indexed" src/compiler/native/aarch64/isel.iyi '      @deferred.delete(gep) # mixed-width-address' '      0 # mixed-width-address' indexed
  prove_fold_mutation "cast: a zero extension's own width is taken for canonical" src/compiler/native/aarch64/isel.iyi 'from.bits <= t.bits : from.bits < t.bits # canonical-extension' 'from.bits <= t.bits : from.bits <= t.bits # canonical-extension' indexed
  prove_fold_mutation "division: reciprocal constant off by one" src/compiler/native/aarch64/fold.iyi '  multiplier = quotient &+ 1_u64 # division-magic' '  multiplier = quotient &+ 2_u64 # division-magic' division
  prove_fold_mutation "division: signed reciprocal constant short by one" src/compiler/native/aarch64/fold.iyi '  multiplier = q2 &+ 1_u64 # signed-magic' '  multiplier = q2 # signed-magic' division
  prove_fold_mutation "division: signed reciprocal drops the add step" src/compiler/native/aarch64/isel.iyi 'quotient = binop(MOp::Add, quotient, dividend) if magic.adjust # signed-magic-adjust' '# signed-magic-adjust' division
  prove_fold_mutation "division: a negative dividend's quotient is not rounded toward zero" src/compiler/native/aarch64/isel.iyi 'binop(MOp::Add, quotient, immediate_shift(MOp::LsrImm, quotient, 63)) # signed-magic-sign' 'quotient # signed-magic-sign' division
  prove_fold_mutation "multiply-subtract: exchange the addend" src/compiler/native/aarch64/isel.iyi '    m.uses << vop(addend) # fused-mul-addend' '    m.uses << vop(a)
    a = addend # fused-mul-addend' mulacc
  prove_fold_mutation "rotate: any two shift amounts are a rotate" src/compiler/native/aarch64/isel.iyi 'k1.as(Int64) + k2.as(Int64) == t.bits.to_i64 # rotate-amounts' 'k1.as(Int64) + k2.as(Int64) > 0_i64 # rotate-amounts' rotate
  prove_fold_mutation "rotate: shifts of two values are a rotate" src/compiler/native/aarch64/isel.iyi 'left.args[0] == right.args[0] # rotate-source' 'true # rotate-source' rotate
  prove_fold_mutation "zero load: loaded sign-extended all the same" src/compiler/native/aarch64/isel.iyi 'm.signed = lt.int? && lt.bits > 1 && !@zero_loaded.has_key?(i)' 'm.signed = lt.int? && lt.bits > 1' zload
  prove_fold_mutation "zero load: a byte another reader extends by its sign" src/compiler/native/aarch64/isel.iyi '|| (@uses[value]? || 0) != 1' '' zload
  prove_fold_mutation "increment: a sum read as 64 bits is left as its word" src/compiler/native/aarch64/isel.iyi 'return false unless u.op == Op::Store && u.args[0] == user && u.args[1] != user # stored-word-uses' 'next # stored-word-uses' incr
  prove_fold_mutation "select: exchange conditional arms" src/compiler/native/aarch64/isel.iyi '        regs << csel_cond(tv[k], fv[k], cond) # select-arms' '        regs << csel_cond(fv[k], tv[k], cond) # select-arms' select
  prove_fold_mutation "pair: accept the wrong second offset" src/compiler/native/aarch64/isel.iyi '    return false unless high == low + scale # pair-adjacent-offset' '    return false unless high == low + scale * 2_i64 # pair-adjacent-offset' pairs
  prove_fold_mutation "narrow overflow: branch on the wrong flag" src/compiler/native/aarch64/isel.iyi 'cond = cond_vs # narrow-overflow-cond' 'cond = cond_vc # narrow-overflow-cond' narrow
  prove_fold_mutation "narrow wrap: skip the extension of a plain add" src/compiler/native/aarch64/isel.iyi 'if (op == Op::Add || op == Op::Sub || op == Op::Mul) && i.aux_int & 2_i64 != 0_i64 && t.int? && (t.bits == 8 || t.bits == 16 || t.bits == 32) # nsw-skip-canon' 'if (op == Op::Add || op == Op::Sub || op == Op::Mul) # nsw-skip-canon' narrow
  prove_fold_mutation "canon: an add is taken for closed" src/compiler/native/aarch64/isel.iyi 'if op == Op::And || op == Op::Or || op == Op::Xor || op == Op::AShr # canon-closed' 'if op != Op::Mul # canon-closed' narrow
  prove_fold_mutation "canon: a logical shift by zero is taken for extended" src/compiler/native/aarch64/isel.iyi '(op == Op::LShr && value >= 1_i64) # canon-immediate' '(op == Op::LShr && value >= 0_i64) # canon-immediate' narrow
  prove_fold_mutation "n1 checked immediate: exchange unsigned direction" src/compiler/native/aarch64/isel.iyi '    subtract = sub != (signed && value < 0_i64) # n1-unsigned-direction' '    subtract = (sub != (signed && value < 0_i64)) != !signed # n1-unsigned-direction' n1_imm_checked
  prove_fold_mutation "n1 immediate nsw: accept wrapping arithmetic" src/compiler/native/aarch64/isel.iyi ' && i.aux_int & 2_i64 != 0_i64 && i.type.int?' ' && i.type.int?' n1_nsw_imm
  prove_fold_mutation "n1 ldpsw: lose sign extension" src/compiler/native/aarch64/encode.iyi '      base = if load && inst.size == 32 && inst.signed' '      base = if false' n1_ldpsw
  prove_fold_mutation "n1 signed multiply: the least integer is taken for a positive power of two" src/compiler/native/aarch64/isel.iyi '    return -1 if signed && raw <= 0_i64' '    return -1 if signed && raw == 0_i64' n1_pow2
  prove_fold_mutation "n1 signed division: drop bias" src/compiler/native/aarch64/isel.iyi '        adjusted = binop(MOp::Add, dividend, bias) # n1-div-bias' '        adjusted = dividend # n1-div-bias' n1_pow2
  prove_fold_mutation "n1 sign branch: test bit 31" src/compiler/native/aarch64/isel.iyi '            bc.imm = 63_i64 # n1-sign-bit' '            bc.imm = 31_i64 # n1-sign-bit' n1_sign_branch
  prove_fold_mutation "n1 sign branch: accept i1" src/compiler/native/aarch64/isel.iyi 'cmp.args[0].type.bits > 1 # n1-sign-width' 'cmp.args[0].type.bits > 0 # n1-sign-width' n1_sign_branch_i1
  prove_fold_mutation "leaf: discard a required slot frame" src/compiler/native/frame.iyi '  return false unless f.slots.empty? # frameless-no-slots' '  return false unless true # frameless-no-slots' leaf
  prove_fold_mutation "leaf: pop a record past the pair's reach" src/compiler/native/frame.iyi '  return unless f.frame_size > 0_i64 && f.frame_size + 16_i64 <= 504_i64                  # merged-record-reach' '  return unless f.frame_size > 0_i64' leaf
  prove_fold_mutation "leaf: move the record under a stack argument" src/compiler/native/frame.iyi '        return if op.kind == OperandKind::Physical && op.reg == fp # merged-record-stack-arguments' '        op' leaf
else
  host_limited "runtime selector mutation proofs (macOS arm64)"
fi
[ ! -e "$NATIVE_SIGNATURE_FAILURE_FILE" ] || fail "a native executable failed signature verification"
echo
if [ "$failed" -eq 0 ]; then
  echo "ALL NATIVE ISEL FOLD CHECKS PASSED!"
  exit 0
fi
echo "SOME NATIVE ISEL FOLD CHECKS FAILED"
exit 1
