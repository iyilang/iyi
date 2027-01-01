#!/usr/bin/env bash
# The machine code of a program's functions, kept from one build to the next (src/compiler/native/code_cache.iyi): a build
# over what an earlier one left writes what it would write alone, whatever changed in between and whatever became of the file.
# bench/code_cache_edits.py asks the same of whole programs, edited at random (bench/selfhost_stage_one_exercise.sh runs it).
#
# 1. The driver (bench/native_code_cache_exercise.iyi) builds.
# 2. What a function's code is found by: every single change of bench/fixtures/native_code_cache/changes.txt changes the
#    digest, but for the ones that change no code; and the object over the pack of the module before the change is the one
#    without it. The target, the switches of the back end and the compiler are in it too.
# 3. A module of 60 functions for x86_64 Linux, aarch64 darwin and x86_64 Windows, at one thread and at eight: the second and
#    third build over one cache take every function from it, and write the bytes of the build without one. The same with the
#    default tier's passes run on each function (CACHE_PASSES=default), whose code is no other tier's.
#    A function the release tier's passes made a number's constant for, whether its code still reads it or not, is made
#    again each time, so the constants stand in the same order with and without the cache.
#    A program without a pack reads the newest one of another program built the same way, and leaves one of its own.
# 4. A pack with a byte changed or its end cut off is as good as none. The least lately used packs go first.
# 5. The proofs: each part of the digest and each check of the pack left out in turn.
#
#   bench/native_code_cache_exercise.sh
set -uo pipefail
export LC_ALL=C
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
unset IYI_COMPILER_THREADS IYI_WORKERS IYI_OPTS IYI_GC_GROWTH IYI_NATIVE_REGALLOC
WORK=$(mktemp -d "${TMPDIR:-/tmp}/native-code-cache.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
export IYI_CACHE_DIR="$(native_path "$WORK/cache")"
failed=0
fail() { echo "FAIL: $*"; failed=1; }
. bench/lib/bounded_run.sh
. bench/lib/mutation.sh

DRV="$WORK/cache-driver$EXE"
FIX=bench/fixtures/native_code_cache
build_driver() {
  ./bin/iyi build -o "$(native_path "$1")" "$(native_path bench/native_code_cache_exercise.iyi)" >"$1.log" 2>&1
}

# driver DRV ARG...: the driver, at most 300 seconds; 0 when it exited 0, 1 for a check it says failed, 2 for anything else. Its
# output is in $WORK/run.out and $WORK/run.err.
driver() {
  local drv=$1
  shift
  bounded_run 300 "$drv" "$WORK/run" "$@"
  case $? in
    0) ;;
    1) echo "the driver did not end in 300 s: $*"; return 1 ;;
    *) echo "the driver could not be run: $*"; exit 2 ;;
  esac
  case "$(cat "$WORK/run.status")" in
    0) return 0 ;;
    1) cat "$WORK/run.err"; return 1 ;;
    *) echo "status $(cat "$WORK/run.status"): $*"; cat "$WORK/run.err"; return 2 ;;
  esac
}

digests() {
  rm -rf "$WORK/packs"
  mkdir -p "$WORK/packs"
  driver "$1" digests "$(native_path "$FIX/base.ir")" "$(native_path "$FIX/changes.txt")" "$(native_path "$WORK/packs")"
}
with_passes() { CACHE_PASSES=default "$@"; }
optimized() { with_passes digests "$1"; }
tiers() {
  rm -rf "$WORK/packs"
  mkdir -p "$WORK/packs"
  driver "$1" tiers "$(native_path "$FIX/base.ir")" "$(native_path "$WORK/packs")"
}
shared() { driver "$1" shared "$(native_path "$FIX/base.ir")"; }
tails() {
  rm -rf "$WORK/packs"
  mkdir -p "$WORK/packs"
  driver "$1" tail "$(native_path "$FIX/base.ir")" "$(native_path "$WORK/packs")"
}

# A function the passes made a constant for, whose code no longer reads it, over what was kept of it.
floats() {
  rm -rf "$WORK/packs"
  mkdir -p "$WORK/packs"
  driver "$1" floats "$(native_path "$FIX/floats.ir")" "$(native_path "$WORK/packs")"
}

# The digest under another allocator is another one; without the variable it is the one it was.
switches() {
  local plain other
  driver "$1" seed "$(native_path "$FIX/base.ir")" || return $?
  plain=$(cat "$WORK/run.out")
  IYI_NATIVE_REGALLOC=pin driver "$1" seed "$(native_path "$FIX/base.ir")" || return $?
  other=$(cat "$WORK/run.out")
  [ "$plain" != "$other" ] && return 0
  echo "IYI_NATIVE_REGALLOC=pin leaves the digest as it is"
  return 1
}

objects() {
  local drv=$1 name threads
  for name in linux darwin windows; do
    for threads in 1 8; do
      rm -rf "$WORK/packs"
      mkdir -p "$WORK/packs"
      IYI_COMPILER_THREADS=$threads driver "$drv" object "$(native_path "$WORK/$name.ir")" "$(native_path "$WORK/$name.o")" "$(native_path "$WORK/packs")" 4 || return $?
      tr -d '\r' <"$WORK/run.out" | grep -qx '62 of 62 functions kept' ||
        { echo "$name at $threads threads: $(cat "$WORK/run.out")"; return 1; }
    done
  done
}

# A function compiled while another image's global was named, met again before the module has that global.
streamed() {
  rm -rf "$WORK/packs"
  mkdir -p "$WORK/packs"
  IYI_COMPILER_THREADS=2 driver "$1" streamed "$(native_path "$FIX/base.ir")" "$(native_path "$WORK/packs")"
}

borrowed() {
  rm -rf "$WORK/packs"
  mkdir -p "$WORK/packs"
  driver "$1" borrowed "$(native_path "$FIX/base.ir")" "$(native_path "$WORK/packs")"
}

damage() {
  rm -rf "$WORK/packs"
  mkdir -p "$WORK/packs"
  driver "$1" damage "$(native_path "$FIX/base.ir")" "$(native_path "$WORK/packs")" 5
}

# What a damaged pack does to a copy that does not look: another object, or an end of the driver.
damage_told() {
  damage "$1"
  [ $? -eq 0 ]
}

trimmed() {
  rm -rf "$WORK/trim"
  mkdir -p "$WORK/trim"
  driver "$1" trim "$(native_path "$WORK/trim")" || return $?
  tr -d '\r' <"$WORK/run.out" | grep -qx 'code-a code-b.13.tmp code-d up-to-date-x' && return 0
  echo "left: $(cat "$WORK/run.out")"
  return 1
}

echo "== 1. build the driver"
build_driver "$DRV" || { cat "$DRV.log"; echo "the driver does not build"; exit 1; }
"$PY" - "$(native_path "$WORK")" <<'PY' || { echo "the modules could not be written"; exit 1; }
import sys

def module(triple, layout, count=60):
    out = ['; iyi-ir 1', 'module "cache"', f'target triple = "{triple}"', f'target datalayout = "{layout}"', 'file "/a/one.iyi"', 'file "/a/two.iyi"',
           '@table = internal global [4 x i64] zeroinitializer, align 8', '@away = external global i64']
    for k in range(count):
        out.append(f'%S{k} = type {{ i8, i{8 << (k % 4)}, [{k % 5 + 1} x i32], double, ptr }}')
    for k in range(count):
        out += ['', f'define internal i64 @f{k}(i64 %n, ptr %p) {{', 'entry:', f'  %s = alloca %S{k}, align 8',
                f'  %a = getelementptr %S{k}, ptr %s, i64 0, i32 2, i64 {k % 5}', f'  store i32 {k}, ptr %a, align 4',
                f'  %d = getelementptr %S{k}, ptr %s, i64 0, i32 3', '  store double 0x3FF0000000000000, ptr %d, align 8',
                f'  %v = load %S{k}, ptr %s, align 8', f'  %i = extractvalue %S{k} %v, 3', '  %x0 = fptosi double %i to i64']
        last = 'x0'
        for j in range(1 + (k * 37) % 60):
            op = ('add', 'xor', 'mul', 'sub')[j % 4]
            out.append(f'  %x{j + 1} = {op} i64 %{last}, {"%n" if j % 3 else str(1000 + j * k)}')
            last = f'x{j + 1}'
        out.append('  store ptr @away, ptr %p, align 8' if k % 2 else
                   '  intrinsic llvm.memcpy.p0.p0.i64(ptr %p, ptr @table, i64 100, i1 false)')
        if k:
            out.append(f'  %c = call i64 (i64, ptr) @f{k - 1}(i64 %{last}, ptr @table) !loc({k % 2}, {k + 3}, 5)')
            last = 'c'
        if k % 6 == 0:
            out.append(f'  switch i64 %{last}, label %done [ {", ".join(f"i64 {j}, label %case{j}" for j in range(8))} ]')
            for j in range(8):
                out += [f'case{j}:', f'  ret i64 {j * k}']
            out.append('done:')
        out += [f'  ret i64 %{last}', '}']
    out += ['', 'define ptr @memcpy(ptr %to, ptr %from, i64 %n) {', 'entry:', '  ret ptr %to', '}', '',
            'define i32 @main() {', 'entry:', f'  %r = call i64 (i64, ptr) @f{count - 1}(i64 3, ptr @table) !loc(0, 1, 1)',
            '  %t = trunc i64 %r to i32', '  ret i32 %t', '}', '']
    return '\n'.join(out)

targets = {
    'linux': ('x86_64-unknown-linux-gnu', 'e-m:e-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128'),
    'darwin': ('aarch64-apple-darwin', 'e-m:o-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-n32:64-S128-Fn32'),
    'windows': ('x86_64-pc-windows-msvc', 'e-m:w-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128'),
}
for name, target in targets.items():
    with open(f'{sys.argv[1]}/{name}.ir', 'w', newline='\n') as out:
        out.write(module(*target))
PY

echo "== 2. what a function's code is found by"
digests "$DRV" || fail "a change is not told"
cat "$WORK/run.out"
shared "$DRV" || fail "what stands in two places is not told"
switches "$DRV" || fail "a switch of the back end is not told"
optimized "$DRV" || fail "a change is not told when the default tier runs"
tiers "$DRV" || fail "the tiers share code, or a pass changed what was handed over"
tails "$DRV" || fail "what the release tier's tail reads of the module is not told"

echo "== 3. the same object over what was kept"
objects "$DRV" || fail "the object depends on the cache"
with_passes objects "$DRV" || fail "the object depends on the cache when the default tier runs"
streamed "$DRV" || fail "the object depends on what the module had when the cache was asked"
floats "$DRV" || fail "the object of a module with constants of the passes depends on the cache"
with_passes streamed "$DRV" || fail "the object depends on what the module had when the default tier runs"

borrowed "$DRV" || fail "a first build does not take what other programs left, or takes what is not its own"

echo "== 4. a damaged pack, and the room packs take"
damage "$DRV" || fail "the object depends on a damaged pack"
cat "$WORK/run.out"
trimmed "$DRV" || fail "the packs that go are not the least lately used"

echo "== 5. mutation proofs"
MUTANT="$WORK/mutant$EXE"
caught_by() {
  build_driver "$MUTANT" || { cat "$MUTANT.log"; echo "the mutant does not build"; return 2; }
  "$1" "$MUTANT"
}
proof() { prove_mutation "$@" || failed=1; }
CACHE=src/compiler/native/code_cache.iyi
DRIVER=src/compiler/native/driver.iyi
# left_out LABEL OLD NEW [CHECK]: the digest without a part of what it reads.
left_out() { proof "the digest leaves out $1" "$CACHE" "$2" "$3" -- caught_by "${4:-digests}"; }
left_out "the target" '    mix.text(target)
' '    mix.text("")
'
left_out "the switches of the back end" '      mix.text(name)
      mix.text(Program.env(name) || "")
' '' switches
left_out "the function's type" '    type(fn.fn_type)
    word(fn.cc' '    word(fn.cc'
left_out "the function's convention" 'word(fn.cc.value.to_u64 |' 'word(0_u64 |'
left_out "the function's linkage" ' | fn.linkage.value.to_u64.unsafe_shl(8_u64)' ''
left_out "the function's visibility" ' | fn.visibility.value.to_u64.unsafe_shl(16_u64)' ''
left_out "whether the function stays in its image" ' | flag(fn.dso_local).unsafe_shl(24_u64)' ''
left_out "the function's alignment" ' | fn.alignment.to_i64.unsafe_to_u64.unsafe_shl(32_u64)' ''
left_out "the function's section" '    text?(fn.section)
' ''
left_out "the function's attributes" '    attributes(fn.attrs)
' ''
left_out "the attributes of the result" '    attributes(fn.ret_attrs)
' ''
left_out "the attributes of the parameters" '    attribute_lists(fn.param_attrs)
' ''
left_out "an attribute's name" '      @mix.text(given.name)
' ''
left_out "an attribute's number" '      word(given.int_value)
' ''
left_out "an attribute's string" '      text?(given.string_value)
' ''
left_out "an attribute's type" '        type(stated)
' '        word(0_u64)
'
left_out "whether a block may be vectorized" ' | flag(block.no_vectorize)' ''
left_out "whether a branch is a loop's back edge" ' | flag(edge).unsafe_shl(6_u64)' ''
left_out "the opcode" '    word(inst.op.value.to_u64 | parts' '    word(parts'
left_out "an instruction's type" '    type(inst.type)
' ''
left_out "an instruction's number" '    word(inst.aux_int.unsafe_to_u64)
' ''
left_out "which calls are at one place" '    word(place_met(loc)) if loc
' '    word(1_u64) if loc
' shared
left_out "that another place came between" '    return @last_place if @last_loc == loc.object_id
' '    return @last_place if @last_loc != 0_u64
' shared
left_out "a branch's targets" '      inst.each_target { |block| word(block.number.to_u64) }
' ''
left_out "a switch's cases" '    longs(cases) if cases
' ''
left_out "the words of a wide constant" '      longs(value.stored_aux_words)
' ''
left_out "a value's name" '    @mix.text(name) unless name.empty?
' ''
left_out "which value an operand is" '      word(1_u64 | value.number.to_u64.unsafe_shl(8_u64))
    elsif' '      word(1_u64)
    elsif'
left_out "that one constant stands in two places" '      return nil if met?(value)
' '' shared
left_out "a constant's kind" '      word(3_u64 | value.op.value.to_u64.unsafe_shl(8_u64)' '      word(3_u64'
left_out "a constant's number" '      word(value.aux_int.unsafe_to_u64)
' ''
left_out "what a constant or an asm has beside" '      aux(value.aux)
      longs' '      longs'
left_out "the parts of a constant" '      value.each_arg { |arg| operand(arg, false) }
' ''
left_out "the convention of the function called" '      word(4_u64 | value.cc.value.to_u64.unsafe_shl(8_u64)' '      word(4_u64'
left_out "whether the function called has a body" ' | flag(bodiless).unsafe_shl(16_u64) | flag(away).unsafe_shl(17_u64)' ''
proof "a call by C's convention is read with whether its callee has a body" "$CACHE" ' && !(called && @by_c && value.cc == CallConv::C) # callee-by-c' '' -- caught_by digests
left_out "whether a call of a C function names the module's convention" 'called && @by_c && value.cc' 'called && value.cc' shared
left_out "whether the function called by C's name has the module's convention" ' && value.cc == CallConv::C) # callee-by-c' ') # callee-by-c' shared
left_out "a global's name" '      @mix.text(value.name)
    else' '    else'
left_out "a function's name" '      @mix.text(value.name)
    elsif value.is_a?(Global)' '    elsif value.is_a?(Global)'
left_out "whether a global is a thread's" ' | value.tls.value.to_u64.unsafe_shl(8_u64)' ''
left_out "whether a global is this image's" ' | flag(away).unsafe_shl(16_u64)' ''
left_out "whether a global is read through the import table" ' | flag(value.dll_import).unsafe_shl(17_u64)' '' shared
left_out "a getelementptr's type" '      type(value.source_type)
' ''
left_out "whether a getelementptr is in bounds" '      word(1_u64 | flag(value.inbounds).unsafe_shl(8_u64))' '      word(1_u64)'
left_out "whether an access is volatile" ' | flag(value.volatile).unsafe_shl(8_u64)' ''
left_out "whether an access is atomic for the thread alone" ' | flag(value.single_thread).unsafe_shl(9_u64)' ''
left_out "whether a cmpxchg is weak" ' | flag(value.weak).unsafe_shl(10_u64)' ''
left_out "the ordering" ' | value.ordering.value.to_u64.unsafe_shl(16_u64)' ''
left_out "the failure ordering" ' | value.failure_ordering.value.to_u64.unsafe_shl(24_u64)' ''
left_out "an access's alignment" ' | value.align.to_i64.unsafe_to_u64.unsafe_shl(32_u64)' ''
left_out "the atomic operation" '      @mix.text(value.rmw_op)
' ''
left_out "the convention a call names" '      word(3_u64 | value.cc.value.to_u64.unsafe_shl(8_u64)' '      word(3_u64'
left_out "whether a call is a tail call" ' | flag(value.tail).unsafe_shl(16_u64)' ''
left_out "the signature a call names" '      type(value.fn_type)
' ''
left_out "a call's attributes" '      attributes(value.fn_attrs)
' ''
left_out "the attributes of a call's result" '      attributes(value.ret_attrs)
' ''
left_out "the attributes of a call's arguments" '      attributes(value.ret_attrs)
      attribute_lists(value.param_attrs)
' '      attributes(value.ret_attrs)
'
left_out "whether an asm has effects" ' | flag(value.side_effects).unsafe_shl(8_u64)' ''
left_out "whether an asm aligns the stack" ' | flag(value.align_stack).unsafe_shl(9_u64)' ''
left_out "whether an asm unwinds" ' | flag(value.unwind).unsafe_shl(10_u64)' ''
left_out "an asm's dialect" ' | value.dialect.value.to_u64.unsafe_shl(16_u64)' ''
left_out "an asm's text" '      @mix.text(value.template)
' ''
left_out "an asm's constraints" '      @mix.text(value.constraints)
' ''
left_out "the intrinsic" '      word(5_u64 | value.id.value.to_u64.unsafe_shl(8_u64)' '      word(5_u64'
left_out "the attributes of an intrinsic's arguments" '      value.overload.each { |given| type(given) }
      attribute_lists(value.param_attrs)
' '      value.overload.each { |given| type(given) }
'
left_out "the fields of a struct" '    given.fields.each { |field| whole = false unless type_words(field) }
' ''
left_out "whether a struct is packed" ' | flag(given.packed).unsafe_shl(8_u64)' ''
left_out "that a struct had no body yet" '    whole = !given.opaque?
' '    whole = true
' shared
left_out "that a function called has got its body" '    @awaited.all? { |fn| fn.declaration? }' '    true' shared
proof "the code of another tier is taken" "$DRIVER" '    @passes.each { |id| kind = kind + " " + pass_name(id) } # digest-passes
' '' -- caught_by tiers
left_out "whether a function called returns a bit test" 'flag(callee.bit_tests == true) |' 'flag(false) |' tails
left_out "whether a function called returns twice" ' | flag(twice).unsafe_shl(1_u64)) # digest-callee' ') # digest-callee' tails
left_out "what the head left settled" '    word(fn.settled) # digest-settled
' '' tails
left_out "what a load of an immutable global folds to" '      folded_value(value) if @tail
' '' tails
left_out "what a load of a part of an immutable global folds to" '    return nil unless folds && !met?(global)' '    return nil unless folds && (global.value_type.int? || global.value_type.pointer?) && !met?(global)' tails
left_out "which calls are written at one place" '    word(written_at(loc)) if loc && @tail && inst.op == Op::Call # digest-written
' '' tails
left_out "whether a global the tail names is defined" ' | flag(value.nil?).unsafe_shl(1_u64)) # digest-folded' ') # digest-folded' tails
left_out "a loop's mark on a block" '      word(flag(block.loop_id != 0)) if @tail # digest-loop
' '' tails
left_out "whether the tail may put jumps into a function" '    word(flag(fn.jump_free)) if @tail # digest-jumps
' '' tails
left_out "whether a function called is on the cycle" 'word(jumps ? 1_u64 + extension(callee.ret_attrs).to_u64 : 0_u64) # digest-callee-jumps' 'word(0_u64) # digest-callee-jumps' tails
left_out "how a function of the cycle fills its result" '1_u64 + extension(callee.ret_attrs).to_u64' '1_u64' tails
proof "an entry with a personality is followed" src/compiler/ir/opt/pipeline.iyi 'allocating_entries(mod).reject { |entry| !entry.personality.nil? } # entry-personality' 'allocating_entries(mod)' -- caught_by tails
proof "reading a constant's operands writes in it" src/compiler/ir/inst.iyi '@args = words if @op.value > Op::ConstZero.value # leaf-args' '@args = words' -- caught_by tails
proof "a helper the selector alone calls is swept" "$DRIVER" '        reach_implicit(live, work) # implicit-helpers
' '' -- caught_by tails
proof "the tail's digests leave out the module's facts" "$DRIVER" '  seed = " contained=#{facts.contained} partitioned=#{facts.partitioned}" # seed-module' '  seed = ""' -- caught_by tails
proof "the tail's digests leave out the barrier's functions" "$DRIVER" '  facts.barrier.each { |fn| seed = seed + " #{fn.name}:#{fn.fn_type.key}:#{fn.declaration?}" }
' '' -- caught_by tails
proof "the tail's digests leave out the followed entries" "$DRIVER" '    seed = seed + (probe.read(body) ? " #{body.name}:#{probe.high}.#{probe.low}" : " #{body.name}") # seed-entries
' '' -- caught_by tails
proof "a function the passes made a constant for is kept" "$DRIVER" ' && !@pooled[at] # kept-pooled' ' # kept-pooled' -- caught_by floats
proof "the passes run on the function the lowering made" "$DRIVER" '    made = fn.copied(view.numbers)' '    made = fn' -- caught_by tiers
proof "a pass reads a global whose value may still change" src/compiler/ir/opt/simplify.iyi '@mod.globals_open || ' '' -- caught_by optimized
proof "a kept source place is the build's before" "$CACHE" '    places.times { mf.locs << digest.locs[from.int] }' '    places.times { mf.locs << DebugLoc.new(0, from.int, 1) }' -- caught_by objects
proof "a kept symbol is the first one the function names" "$DRIVER" 'symbols.add(digest.symbols[kept].name)' 'symbols.add(digest.symbols[0].name)' -- caught_by objects
proof "a kept function has no jump tables" "$CACHE" '      mf.jump_tables << JumpTable.new(low, targets)
' '' -- caught_by objects
proof "a kept function has no frame events" "$CACHE" '    made.frame_events = frame
' '' -- caught_by objects
proof "a function that takes the address of what may yet be defined is taken as it is" "$DRIVER" '    if digest.foreign && !@whole
      @left << fn
      return true
    end
    entry' '    entry' -- caught_by streamed
proof "an entry is taken without its check" "$CACHE" '        return nil unless check.high == words[3] # entry-check
' '' -- caught_by damage_told
proof "a function's symbols are placed as the function before had them" "$DRIVER" '    @round += 1
' '' -- caught_by objects
proof "an entry is written over the one before" "$CACHE" '    @used = at + size
' '' -- caught_by objects
proof "a pack's table is read without its check" "$CACHE" '    return nil unless words[5] == table.high && words[6] == table.low # pack-table-check
' '' -- caught_by damage_told
proof "a pack that is cut off is read" "$CACHE" '    return nil unless text.bytesize.to_u64 == HEADER.to_u64 + slots * SLOT.to_u64 + size # pack-whole
' '' -- caught_by damage_told
proof "another compiler's pack is read" "$CACHE" ' && words[1] == writer.high && words[2] == writer.low' '' -- caught_by damage
proof "a first build reads a pack of another kind" "$CACHE" ' || !name.starts_with?(kind)' '' -- caught_by borrowed
proof "a first build reads the oldest pack" "$CACHE" 'info.modification_time > time)' 'info.modification_time < time)' -- caught_by borrowed
proof "a first build that found every function leaves no pack" "$CACHE" '    if !@borrowed && entries.all?' '    if entries.all?' -- caught_by borrowed
proof "the most lately used packs go first" "$CACHE" '    packs.sort_in_place_by { |pack| pack[0] }' '    packs.sort_in_place_by { |pack| -pack[0] }' -- caught_by trimmed
proof "a pack just written may go" "$CACHE" ' unless name == newest' '' -- caught_by trimmed

if [ "$failed" -ne 0 ]; then
  echo "SOME NATIVE CODE CACHE CHECKS FAILED"
  exit 1
fi
echo "ALL NATIVE CODE CACHE CHECKS PASSED"
