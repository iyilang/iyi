#!/usr/bin/env bash
# A program the native back end builds with `--debug` tells a debugger its variables, their types and the scopes they are seen in.
#
#     bash bench/native_debug_info_exercise.sh
#
# What it proves, in order:
#   1. bench/debug_info.py --port: the entries of the program's own DWARF, read by bench/lib/dwarf_info.py on every host that
#      writes DWARF (a Linux program, the `.dwarf` beside a macOS one), and on Linux with a gdb and on macOS the values the debugger
#      reads at the lines bench/fixtures/debug_info/shapes.iyi marks.
#   2. A build without `--debug` is what it was: the compiler describes nothing, and no section of the program is another one.
#   3. Broken copies of the lowering, the selector and the writer, each caught by the first check.
# Windows' debuggers read CodeView, which has no variables here: iyi-hosted builds `--debug` there (selfhost_tools_exercise.sh).
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)" || exit 1
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then
  echo 'a functional Python interpreter is required' >&2
  exit 1
fi
. "$REPO/bench/lib/mutation.sh" || exit 1
WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-debug-info.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT INT TERM
HOSTED="${IYI_COMPILER:-$REPO/bin/iyi}"
export IYI_PATH="$REPO/src"
export IYI_CACHE_DIR="$WORK/cache"
status=0

fail() {
  echo "  FAIL: $1"
  status=1
}

case "$HOST_ID" in
  linux-x86_64 | darwin-arm64) ;;
  *)
    host_limited 'the native back end writes the variables of a program for a debugger as DWARF, on Linux x86_64 and macOS arm64'
    exit 0
    ;;
esac

build_tool() { # build_tool <name>
  "$HOSTED" build -o "$WORK/$1" "$REPO/src/compiler/tools/compile_native.iyi" > "$WORK/$1.build" 2>&1 || {
    tail -20 "$WORK/$1.build"
    return 2
  }
}

echo '== 1. what a debugger is told, and what it reads'
if ! build_tool tool; then
  fail 'the native compiler tool did not build'
  exit 1
fi
tells() { IYI="$WORK/$1" "$PY" "$REPO/bench/debug_info.py" --port --tool "${@:2}"; } # tells <tool> [--one]
tells tool || fail 'a program of a --debug build does not tell a debugger what it should'

echo '== 2. a build without --debug'
target=()
[ "$HOST_ID" = linux-x86_64 ] && target=(--target x86_64-unknown-linux-gnu)
"$WORK/tool" "$REPO/bench/fixtures/debug_info/shapes.iyi" -o "$WORK/plain" --prelude ${target[@]+"${target[@]}"} > "$WORK/plain.build" 2>&1 || { cat "$WORK/plain.build"; fail 'the program did not build'; }
if "$PY" - "$REPO" "$WORK/plain" <<'PYTHON'
import os, sys
sys.path.insert(0, sys.argv[1] + "/bench")
from lib.dwarf_info import Dwarf, sections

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

echo '== 3. broken copies of the compiler'
mutant_tells() { # 1 when a broken copy is caught, 2 when it does not build
  build_tool mutant || return 2
  tells mutant --one > "$WORK/mutant.log" 2>&1
}
LOWER="$REPO/src/compiler/lower"
NATIVE="$REPO/src/compiler/native"
prove_mutation 'a block has the names of the def that yields' "$LOWER/block.iyi" \
  '  body.debug_scope = scope' '  body.debug_scope = frame.debug_scope' -- mutant_tells || status=1
prove_mutation 'the yields of a block share one scope' "$LOWER/block.iyi" \
  '    scope = debug_scope(low, scope)' '    scope = 0' -- mutant_tells || status=1
prove_mutation 'a field is told of one field along' "$LOWER/debug_types.iyi" \
  '      offset = whole ? 0_i64 : low.typer.offset_of(laid, at)' '      offset = whole ? 0_i64 : low.typer.offset_of(laid, at) + 4_i64' -- mutant_tells || status=1
prove_mutation 'a union does not say what it holds' "$LOWER/debug_types.iyi" \
  'numbered_type(low, type, key + KINDS)' 'numbered_type(low, low.analysed.program.types["UInt32"], "UInt32")' -- mutant_tells || status=1
prove_mutation 'an address is read as the value' "$LOWER/debug.iyi" \
  '    indirect = !var.already_loaded ||' '    indirect = false && !var.already_loaded ||' -- mutant_tells || status=1
if [ "$HOST_ID" = linux-x86_64 ]; then
  # What only a debugger reads.
  if command -v gdb > /dev/null; then
    prove_mutation 'a slot is a word off its place' "$NATIVE/driver.iyi" \
      'above += mf.no_frame_record ? 8_i64 : 16_i64' 'above += mf.no_frame_record ? 16_i64 : 24_i64' -- mutant_tells || status=1
    prove_mutation 'a stop at a function is before its arguments are stored' "$NATIVE/obj/dwarf.iyi" \
      '      w.put_le(10_i64, 1) # DW_LNS_set_prologue_end' '      nil' -- mutant_tells || status=1
    prove_mutation 'the arguments are stored by the first statement' "$LOWER/fun.iyi" \
      '    fn.debug.as(DebugBody).entry = low.builder.debug_loc' '    nil' -- mutant_tells || status=1
    prove_mutation 'a variable is what its slot held before' "$LOWER/debug.iyi" \
      '  store_aligned(low, low.builder.const_zero(laid), slot)' '  nil' -- mutant_tells || status=1
    prove_mutation 'an instruction has no line but a call' "$NATIVE/amd64/isel.iyi" \
      '!inst.asm.nil? || !@mf.debug_homes.nil?)' '!inst.asm.nil?)' -- mutant_tells || status=1
    prove_mutation 'what follows a block is given its line' "$LOWER/lower.iyi" \
      '  low.builder.set_debug_loc(around) if low.module.debug' '  nil' -- mutant_tells || status=1
  else
    host_limited 'no gdb here: six proofs of what a debugger reads are not made'
  fi
elif command -v lldb > /dev/null; then
  prove_mutation 'a slot is measured from another register' "$NATIVE/driver.iyi" \
    '  above = frame.frame_size' '  above = frame.frame_size - 8_i64' -- mutant_tells || status=1
  prove_mutation 'lldb finds no unit by an address' "$NATIVE/obj/dwarf_info.iyi" \
    '    add_span(starts[first], finish - starts[first]) if addresses' '    nil' -- mutant_tells || status=1
fi

exit "$status"
