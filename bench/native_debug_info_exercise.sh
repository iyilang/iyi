#!/usr/bin/env bash
# A program the native back end builds with `--debug` tells a debugger its variables, their types and the scopes they are seen in.
#
#     bash bench/native_debug_info_exercise.sh
#
# What it proves, in order:
#   1. bench/debug_info.py --port: the entries the program carries, its own DWARF (bench/lib/dwarf_info.py: a Linux program, the
#      `.dwarf` beside a macOS one) or its program database (bench/lib/pdb_info.py), and the values the debugger reads at the
#      lines bench/fixtures/debug_info marks: gdb on Linux, lldb on macOS and Windows, and cdb on Windows. The same of an
#      optimized program, whose code `--debug` changes no byte of.
#   2. The entries of a Windows program on every host, which any of them builds: a database no debugger here can read.
#   3. A build without `--debug` is what it was: the compiler describes nothing, and no section of the program is another one.
#   4. Broken copies of the lowering, the selector, the inliner and the writers, each caught by the first check or the second.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)" || exit 1
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then
  echo 'a functional Python interpreter is required' >&2
  exit 1
fi
. "$REPO/bench/lib/mutation.sh" || exit 1
REPO_NATIVE="$(native_path "$REPO")" || exit 1
WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-debug-info.XXXXXX")" || exit 1
WORK_NATIVE="$(native_path "$WORK")" || exit 1
trap 'rm -rf "$WORK"' EXIT INT TERM
HOSTED="${IYI_COMPILER:-$REPO/bin/iyi}"
export IYI_PATH="$REPO_NATIVE/src"
export IYI_CACHE_DIR="$WORK_NATIVE/cache"
status=0

fail() {
  echo "  FAIL: $1"
  status=1
}

case "$HOST_ID" in
  linux-x86_64 | darwin-arm64 | windows-x86_64) ;;
  *)
    host_limited 'the native back end builds programs for Linux x86_64, macOS arm64 and Windows x86_64'
    exit 0
    ;;
esac

build_tool() { # build_tool <name>
  "$HOSTED" build -o "$WORK_NATIVE/$1$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/$1.build" 2>&1 || {
    tail -20 "$WORK/$1.build"
    return 2
  }
}

# tells <tool> [arguments]: what a program of that compiler tells, as bench/debug_info.py asks it.
tells() { IYI="$WORK_NATIVE/$1$EXE" "$PY" "$REPO/bench/debug_info.py" --port --tool "${@:2}"; }

echo '== 1. what a debugger is told, and what it reads'
if ! build_tool tool; then
  fail 'the native compiler tool did not build'
  exit 1
fi
tells tool || fail 'a program of a --debug build does not tell a debugger what it should'

echo '== 2. the program database of a Windows program'
WINDOWS_TARGET=(--target x86_64-pc-windows-msvc)
if [ "$HOST_OS" = windows ]; then
  echo '  this host reads its own above'
else
  tells tool "${WINDOWS_TARGET[@]}" || fail 'a Windows program does not tell a debugger what it should'
fi

echo '== 3. a build without --debug'
target=()
[ "$HOST_ID" = linux-x86_64 ] && target=(--target x86_64-unknown-linux-gnu)
[ "$HOST_ID" = windows-x86_64 ] && target=("${WINDOWS_TARGET[@]}")
"$WORK/tool$EXE" "$REPO_NATIVE/bench/fixtures/debug_info/shapes.iyi" -o "$WORK_NATIVE/plain$EXE" --prelude ${target[@]+"${target[@]}"} > "$WORK/plain.build" 2>&1 || { cat "$WORK/plain.build"; fail 'the program did not build'; }
if "$PY" - "$REPO_NATIVE" "$WORK_NATIVE/plain" <<'PYTHON'
import os, sys
sys.path.insert(0, sys.argv[1] + "/bench")
from lib.dwarf_info import Dwarf, sections
from lib.pdb_lines import Pdb, u32

if os.path.exists(sys.argv[2] + ".pdb"):
    types = Pdb(open(sys.argv[2] + ".pdb", "rb").read()).stream(2)
    sys.exit(f"  the program's database has {u32(types, 12) - u32(types, 8)} types" if u32(types, 12) != u32(types, 8) else 0)
beside = sys.argv[2] + ".dwarf"
data = open(beside if os.path.exists(beside) else sys.argv[2], "rb").read()
found = sections(data)
if "debug_info" not in found:
    sys.exit(0 if list(found) == ["debug_line"] else f"  a macOS program's debug file has {sorted(found)}")
if sorted(found) != ["debug_abbrev", "debug_info", "debug_line", "debug_str"]:
    sys.exit(f"  the program's debug sections are {sorted(found)}")
unit = Dwarf(data).units[0]
others = {entry.tag for entry in unit.children} - {"function"}
sys.exit(f"  the program tells of {others}" if others or any(entry.children for entry in unit.children) else 0)
PYTHON
then
  echo '  the lines and the names of its functions, and nothing more'
else
  fail 'a build without --debug tells more than the lines and the functions'
fi

echo '== 4. broken copies of the compiler'
mutant_tells() { # mutant_tells [arguments]: 1 when a broken copy is caught, 2 when it does not build
  build_tool mutant || return 2
  tells mutant --one "$@" > "$WORK/mutant.log" 2>&1
}
# Of a Windows program: on every host, by its entries alone where it is another one's.
database_tells() {
  if [ "$HOST_OS" = windows ]; then mutant_tells; else mutant_tells "${WINDOWS_TARGET[@]}"; fi
}
LOWER="$REPO/src/compiler/lower"
NATIVE="$REPO/src/compiler/native"
OPT="$REPO/src/compiler/ir/opt"
prove_mutation 'a block has the names of the def that yields' "$LOWER/block.iyi" \
  '  body.debug_scope = scope' '  body.debug_scope = frame.debug_scope' -- mutant_tells || status=1
prove_mutation 'the yields of a block share one scope' "$LOWER/block.iyi" \
  '    scope = debug_scope(low, scope)' '    scope = 0' -- mutant_tells || status=1
prove_mutation 'a field is told of one field along' "$LOWER/debug_types.iyi" \
  '      offset = whole ? 0_i64 : low.typer.offset_of(laid, at)' '      offset = whole ? 0_i64 : low.typer.offset_of(laid, at) + 4_i64' -- mutant_tells || status=1
prove_mutation 'a union does not say what it holds' "$LOWER/debug_types.iyi" \
  'numbered_type(low, type, key + KINDS)' 'numbered_type(low, low.analysed.program.types["UInt32"], "UInt32")' -- mutant_tells || status=1
prove_mutation 'a struct is looked for by the hash of its record' "$NATIVE/obj/codeview_types.iyi" \
  'forward ? "" : name) do' '"") do' -- database_tells || status=1
prove_mutation 'a type is told of under the number of a later one' "$NATIVE/obj/codeview_types.iyi" \
  '    CodeViewTypes::FIRST + @starts.size.to_i64 - 1_i64' '    CodeViewTypes::FIRST + @starts.size.to_i64' -- database_tells || status=1
prove_mutation 'the names are in the buckets of others' "$NATIVE/obj/pdb_info.iyi" \
  '      word |= 1_i64 << (k % 32)' '      word |= 1_i64 << ((k + 1) % 32)' -- database_tells || status=1
prove_mutation 'the image does not say where its sections are' "$NATIVE/obj/pdb_info.iyi" \
  'k == 5 ? PdbStreams::SECTIONS : 0xffff_i64' '0xffff_i64' -- database_tells || status=1
prove_mutation 'a scope does not say where it ends' "$NATIVE/obj/codeview_symbols.iyi" \
  '    at = (start + 8_i64).to_i32' '    at = (start + 12_i64).to_i32' -- database_tells || status=1
prove_mutation 'the blocks are not in the order of their code' "$NATIVE/obj/codeview_symbols.iyi" \
  'pieces.sort_in_place_by { |piece| piece[0] }' 'pieces.sort_in_place_by { |piece| -piece[0] }' -- database_tells || status=1
prove_mutation 'code of an inlined function is ahead of its first line' "$NATIVE/obj/codeview_symbols.iyi" \
  '      unless told && on == 0_i64' '      unless on == 0_i64' -- database_tells || status=1
prove_mutation 'a struct is told of as an argument' "$NATIVE/obj/codeview_symbols.iyi" \
  'variable.argument && !@types.passed_by_address?(variable.type) ?' 'variable.argument ?' -- database_tells || status=1
prove_mutation 'an inlined function has the code of the block around it' "$NATIVE/obj/codeview_symbols.iyi" \
  '  return nil if called < 0' '  return {row[1], row[2]} if called < 0' -- database_tells || status=1
prove_mutation 'the first instruction of optimized code is in an inlined function by its scope alone' "$NATIVE/driver.iyi" \
  'scope = own ? 0 : loc.scope # first-instruction-scope' 'scope = loc.scope' -- database_tells || status=1
prove_mutation 'a copied function keeps the numbers its scopes had' "$OPT/debug_copy.iyi" \
  'DebugLoc.new(loc.file, loc.line, loc.column, @from ? loc.scope + @base : @base)' 'DebugLoc.new(loc.file, loc.line, loc.column, loc.scope)' -- mutant_tells || status=1
prove_mutation 'a variable of an optimized program is read in its slot' "$LOWER/debug.iyi" \
  '  if low.module.debug.as(DebugInfo).optimized' '  if false && low.module.debug.as(DebugInfo).optimized' -- mutant_tells || status=1

prove_mutation 'a slot is read by the base of the frame that called' "$NATIVE/debug_places.iyi" \
  '      if role == Role::PopRecord || (role == Role::Adjust && inst.imm > 0_i64) # frame-given-back' '      if false' -- database_tells || status=1

prove_mutation 'an argument left on the stack is read where a frame record would put it' "$NATIVE/driver.iyi" \
  '+ 8_i64 if windows && mf.no_frame_record' '+ 8_i64 if false' -- database_tells || status=1
prove_mutation 'an argument is told of behind a pop that moved rsp' "$NATIVE/debug_places.iyi" \
  'elsif fn.no_frame_record && fn.isa == isa_amd64' 'elsif false' -- database_tells || status=1
# What only a debugger reads.
reader=''
case "$HOST_ID" in
  linux-x86_64) command -v gdb > /dev/null && reader=gdb ;;
  *) lldb --version > /dev/null 2>&1 || PATH="$PATH:/c/Program Files/LLVM/bin" lldb --version > /dev/null 2>&1 && reader=lldb ;;
esac
if [ -z "$reader" ]; then
  host_limited 'no gdb or lldb here: the proofs of what a debugger reads are not made'
  exit "$status"
fi
prove_mutation 'an argument is read before it is stored' "$NATIVE/driver.iyi" \
  'begins > starts ? begins : starts, size)' 'starts, size)' -- mutant_tells || status=1
prove_mutation 'an address is read as the value' "$LOWER/debug.iyi" \
  '  indirect = !var.already_loaded ||' '  indirect = false && !var.already_loaded ||' -- mutant_tells || status=1
prove_mutation 'an argument is still where it was when something else is there' "$NATIVE/debug_places.iyi" \
  '    inst.defs.each { |operand| table.registers[operand.reg] = -1 if operand.kind == OperandKind::Physical }' '    nil' -- mutant_tells || status=1
prove_mutation 'a call leaves the registers as they were' "$NATIVE/debug_places.iyi" \
  '    inst.clobbers.each { |r| table.registers[r] = -1 }' '    nil' -- mutant_tells || status=1
prove_mutation 'a line is stopped at where its work is done ahead' "$NATIVE/driver.iyi" \
  'stop = mf.debug_optimized ? mf.stops[at] : true' 'stop = true' -- mutant_tells || status=1
prove_mutation 'the branches of a loop written out have no line' "$OPT/unroll.iyi" \
  '    made.loc = term.loc' '    nil' -- mutant_tells || status=1
prove_mutation 'the branches of a loop copied without its checks have no line' "$OPT/bounds.iyi" \
  'jump.loc = term.loc # bounds-jump-place' 'nil' -- mutant_tells || status=1
case "$HOST_ID" in
  linux-x86_64)
    prove_mutation 'a register is told of under the frame of a call' "$NATIVE/debug_places.iyi" \
      'ends = inst.call || inst.defs' 'ends = inst.defs' -- mutant_tells || status=1
    prove_mutation 'an argument is read where a result is half made' "$NATIVE/debug_places.iyi" \
      ' ? from + 1 : to # debug-run-written' ' ? (inst.call ? from + 1 : to) : to # debug-run-written' -- mutant_tells || status=1
    prove_mutation 'an argument set aside is lost' "$NATIVE/debug_places.iyi" \
      '      aside.each { |slot| @spills[slot] = true } # debug-slot-aside' '      nil' -- mutant_tells || status=1
    prove_mutation 'an argument in the frame is lost where it is read' "$NATIVE/debug_places.iyi" \
      ' || leaves_slots?(@fn.isa, inst) # debug-slot-read' ' # debug-slot-read' -- mutant_tells || status=1
    prove_mutation 'a slot is a word off its place' "$NATIVE/driver.iyi" \
      'above += mf.no_frame_record ? 8_i64 : 16_i64' 'above += mf.no_frame_record ? 16_i64 : 24_i64' -- mutant_tells || status=1
    prove_mutation 'a stop at a function is before its arguments are stored' "$NATIVE/obj/dwarf.iyi" \
      '      w.put_le(10_i64, 1) # DW_LNS_set_prologue_end' '      nil' -- mutant_tells || status=1
    prove_mutation 'the arguments are stored by the first statement' "$LOWER/fun.iyi" \
      '    fn.debug.as(DebugBody).entry = low.builder.debug_loc' '    nil' -- mutant_tells || status=1
    prove_mutation 'a variable is what its slot held before' "$LOWER/debug.iyi" \
      '  store_aligned(low, low.builder.const_zero(laid), slot)' '  nil' -- mutant_tells || status=1
    prove_mutation 'an instruction has no line but a call' "$NATIVE/amd64/isel.iyi" \
      '!inst.asm.nil? || @mf.debug_in_place?' '!inst.asm.nil?' -- mutant_tells || status=1
    prove_mutation 'what follows a node is given its line' "$LOWER/lower.iyi" \
      '  low.builder.set_debug_loc(around) if low.module.debug' '  nil' -- mutant_tells || status=1
    ;;
  darwin-arm64)
    prove_mutation 'a slot is measured from another register' "$NATIVE/driver.iyi" \
      '  above = frame.record_pushed > 0_i64 ? 0_i64 : frame.frame_size' '  above = frame.record_pushed > 0_i64 ? -8_i64 : frame.frame_size - 8_i64' -- mutant_tells || status=1
    prove_mutation 'lldb finds no unit by an address' "$NATIVE/obj/dwarf_info.iyi" \
      '    add_span(starts[first], finish - starts[first]) if addresses' '    nil' -- mutant_tells || status=1
    ;;
  windows-x86_64)
    prove_mutation 'a slot is measured without the registers pushed' "$NATIVE/driver.iyi" \
      '    above += 8_i64 * frame.callee_saved' '    above += 0_i64 * frame.callee_saved' -- mutant_tells || status=1
    ;;
esac

exit "$status"
