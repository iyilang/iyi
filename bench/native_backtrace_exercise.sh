#!/usr/bin/env bash
# A program the native backend builds prints the frames of a panic that a hosted build of it prints (std/debug).
#
#     bash bench/native_backtrace_exercise.sh
#
# The walk of std/debug reads three things of its own program, and the backend writes each:
#   Linux    `.eh_frame` and the `.eh_frame_hdr` index of it (the stack walk), `.debug_info` (a function's name) and
#            `.debug_line` (the line of a call), read through PT_GNU_EH_FRAME and the section headers;
#   Darwin   the line table in `<program>.dwarf` beside the executable (dladdr names the functions);
#   Windows  a program database `<program>.pdb`, which the CodeView record of the image's debug directory names.
# Only calls have rows and lines: a backtrace asks for the line of the call each frame is at.
#
# What it proves, in order:
#   1. The tables the ELF linker writes, from hand-made objects that make every case: three objects, two functions
#      each, whose descriptions come in the wrong order, for x86_64 and for aarch64. bench/lib/elf_tables.py reads the
#      image as the walk does and prints the function names, the CFA rule along each function and the place of each
#      call; the output is held to a reviewed copy (elf_tables_<arch>.expected), and the reader itself refuses a
#      search table that is unsorted, short, or names a description that is not where its row says.
#   2. The program database: bench/lib/pdb_lines.py walks it as PdbReader does (the GUID, the DBI stream, the module's
#      procedure records and line blocks) and answers for each address what a Windows backtrace would print.
#   3. Seven broken copies of the writers, each caught by the check above that reads what it wrote.
#   4. On Linux x86_64 and macOS arm64 (the frames of a macOS one compared without the address and the binary's name
#      libc's backtrace prints): programs whose panic the hosted compiler and the native one print the same (stdout, stderr and
#      status), through nested calls, blocks, generics, macros, a required file, a task, primitives and procs,
#      a class variable, and a C library's callback; and broken copies of the compiler's own half (the offset a call's
#      row is written at, and the place a call is given; on macOS also a naked body's row and the frame pointer of
#      __iyi_main and of the initializers), each caught by those programs.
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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-backtrace.XXXXXX")" || exit 1
WORK_NATIVE="$(native_path "$WORK")" || exit 1
trap 'rm -rf "$WORK"' EXIT INT TERM
IYI="${IYI_COMPILER:-$REPO/bin/iyi}"
export IYI_PATH="$REPO_NATIVE/src"
export IYI_CACHE_DIR="$WORK_NATIVE/cache"
export LC_ALL=C
FX="$REPO/bench/fixtures/backtrace"
FXN="$REPO_NATIVE/bench/fixtures/backtrace"
status=0

fail() {
  echo "  FAIL: $1"
  status=1
}

# ── 1 and 2. the tables, written by the linkers from objects made by hand
build_harness() { # build_harness <fixture> <name>: the program that writes a table, built with the hosted compiler
  "$IYI" build -o "$WORK_NATIVE/$2$EXE" "$FXN/$1.iyi" > "$WORK/$2.build" 2>&1 || {
    cat "$WORK/$2.build"
    return 1
  }
}

# The ELF tables of one target, as the reader prints them, against the reviewed copy; 0 when they are equal.
elf_tables_equal() { # elf_tables_equal <arch> <triple>
  "$WORK/elf_tables$EXE" "$WORK_NATIVE/image-$1" "$2" > "$WORK/image-$1.log" 2>&1 || {
    cat "$WORK/image-$1.log"
    return 1
  }
  # A Windows Python ends its lines with \r\n.
  "$PY" "$(native_path "$REPO/bench/lib/elf_tables.py")" "$WORK_NATIVE/image-$1" 2>&1 | tr -d '\r' > "$WORK/tables-$1.out"
  cmp -s "$WORK/tables-$1.out" "$FX/elf_tables_$1.expected" && return 0
  diff "$FX/elf_tables_$1.expected" "$WORK/tables-$1.out" | sed -n '1,8p'
  return 1
}

GUID=0102030405060708090a0b0c0d0e0f10
pdb_lines_equal() {
  "$WORK/pdb_tables$EXE" "$WORK_NATIVE/tables.pdb" > "$WORK/tables-pdb.log" 2>&1 || {
    cat "$WORK/tables-pdb.log"
    return 1
  }
  "$PY" "$(native_path "$REPO/bench/lib/pdb_lines.py")" "$WORK_NATIVE/tables.pdb" $GUID 1 16 20 21 35 36 55 57 58 78 79 2>&1 | tr -d '\r' > "$WORK/pdb.out"
  cmp -s "$WORK/pdb.out" "$FX/pdb_tables.expected" && return 0
  diff "$FX/pdb_tables.expected" "$WORK/pdb.out" | sed -n '1,8p'
  return 1
}

check_tables() { # one rebuild of both harnesses and every check; 1 when a table is not as reviewed, 2 when one does not build
  build_harness elf_tables elf_tables || return 2
  build_harness pdb_tables pdb_tables || return 2
  elf_tables_equal x86_64 x86_64-unknown-linux-gnu && elf_tables_equal aarch64 aarch64-unknown-linux-gnu && pdb_lines_equal
}

echo '== 1. the unwind and line tables of a linked ELF image, x86_64 and aarch64'
echo '== 2. the program database, read as std/debug reads it'
if check_tables; then
  echo '  x86_64 and aarch64 images: .eh_frame, its sorted index, the names, the rows and the CFA rules as reviewed'
  echo '  the program database answers the names and lines of the calls as reviewed'
else
  fail 'the tables are not as reviewed'
fi

echo '== 3. broken copies of the writers'
check_tables_quiet() { check_tables > "$WORK/quiet.log" 2>&1; }
prove_mutation 'a frame pointer set names no register' "$REPO/src/compiler/native/obj/dwarf.iyi" \
  'put_uleb(w, 29_i64)' 'put_uleb(w, 30_i64)' -- check_tables_quiet || status=1
prove_mutation 'a stack adjustment moves the CFA by the wrong amount' "$REPO/src/compiler/native/obj/dwarf.iyi" \
  '      w.put_le(0x0e_i64, 1) # DW_CFA_def_cfa_offset
      put_uleb(w, e.value)' '      w.put_le(0x0e_i64, 1) # DW_CFA_def_cfa_offset
      put_uleb(w, e.value + 8_i64)' -- check_tables_quiet || status=1
prove_mutation 'the place rbp is saved at is a word off' "$REPO/src/compiler/native/obj/dwarf.iyi" \
  'put_uleb(w, e.value // 8_i64)' 'put_uleb(w, e.value // 8_i64 + 1_i64)' -- check_tables_quiet || status=1
prove_mutation 'a call row has the wrong column' "$REPO/src/compiler/native/obj/dwarf.iyi" \
  'put_uleb(w, row.column.to_i64)' 'put_uleb(w, row.column.to_i64 + 1_i64)' -- check_tables_quiet || status=1
prove_mutation 'the search index is not sorted' "$REPO/src/compiler/native/link/elf_exe.iyi" \
  'order = order.sorted_by { |i| starts[i] } unless sorted' 'order.sorted_by { |i| starts[i] } unless sorted' -- check_tables_quiet || status=1
prove_mutation 'the program header of the index is left out' "$REPO/src/compiler/native/link/elf_exe.iyi" \
  '@nph = @nph + 1_i64 if @fde_count > 0_i64' '@nph = @nph + 0_i64 if @fde_count > 0_i64' -- check_tables_quiet || status=1
prove_mutation 'a line block names the wrong line' "$REPO/src/compiler/native/obj/pdb.iyi" \
  'body.put_le(row[2].to_i64 & 0xffffff_i64 | 0x80000000_i64, 4)' 'body.put_le((row[2].to_i64 + 1_i64) & 0xffffff_i64 | 0x80000000_i64, 4)' -- check_tables_quiet || status=1

# ── 4. programs, hosted against native (Linux x86_64, where the native build runs here)
case "$HOST_ID" in
  linux-x86_64)
    TARGET_ARGS="--target x86_64-unknown-linux-gnu"
    ;;
  darwin-arm64)
    # libc's backtrace_symbols_fd prints the binary's name and an address no two builds share; the rest of a frame is compared.
    TARGET_ARGS=""
    ;;
  *)
    host_limited 'native backtraces are compared with hosted ones on Linux x86_64 and macOS arm64; Windows has its companion (bench/lib/pdb_lines.py), measured on that host'
    exit "$status"
    ;;
esac
# The frames of a stderr, comparable between two builds: on macOS, the address and the binary's name of each frame are left out.
frames_of() { # frames_of < stderr
  if [ "$HOST_ID" = darwin-arm64 ]; then
    sed -E 's/0x[0-9a-f]+/0xADDR/g; s/^([0-9]+ +)[^ ]+( +0xADDR)/\1BIN\2/'
  else
    cat
  fi
}

echo '== 4. a panic prints the same frames, hosted and native'
TOOL="$WORK/typed$EXE"
build_tool() {
  "$IYI" build -o "$WORK_NATIVE/typed$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/tool.build" 2>&1 || {
    cat "$WORK/tool.build"
    return 1
  }
}
if ! build_tool; then
  fail 'the native compiler tool did not build'
  exit 1
fi

PROGRAMS="bt_nested bt_blocks bt_generic bt_macro bt_require bt_task bt_primitive bt_proc bt_state bt_callback"
run_status() { # run_status <exe> <out> <err>: the exit status, with the output kept
  "$1" > "$2" 2> "$3"
  echo $?
}

# Each program built both ways and run; 1 for the first that differs, with what differs.
programs_equal() { # programs_equal <native tool>
  local tool="$1" name
  for name in $PROGRAMS; do
    "$IYI" build -o "$WORK_NATIVE/h-$name" "$FXN/$name.iyi" > "$WORK/h-$name.build" 2>&1 || { cat "$WORK/h-$name.build"; return 1; }
    "$tool" "$FXN/$name.iyi" -o "$WORK_NATIVE/p-$name" $TARGET_ARGS --pipeline typed --prelude > "$WORK/p-$name.build" 2>&1 || { cat "$WORK/p-$name.build"; return 1; }
    hs=$(run_status "$WORK/h-$name" "$WORK/h-$name.out" "$WORK/h-$name.err")
    ps=$(run_status "$WORK/p-$name" "$WORK/p-$name.out" "$WORK/p-$name.err")
    frames_of < "$WORK/h-$name.err" > "$WORK/h-$name.frames"
    frames_of < "$WORK/p-$name.err" > "$WORK/p-$name.frames"
    if [ "$hs" != "$ps" ] || ! cmp -s "$WORK/h-$name.out" "$WORK/p-$name.out" || ! cmp -s "$WORK/h-$name.frames" "$WORK/p-$name.frames"; then
      echo "  $name: hosted status $hs, native $ps"
      diff "$WORK/h-$name.frames" "$WORK/p-$name.frames" | sed -n '1,8p'
      return 1
    fi
  done
  return 0
}

if programs_equal "$TOOL"; then
  for name in $PROGRAMS; do
    echo "  $name: $(grep -c '^[0-9]' "$WORK/p-$name.err") frames, as hosted prints them"
  done
else
  fail 'a native build prints other frames than the hosted one'
fi

# A System V function has rbp for a register like any other, and saves it where its unwind row says: a frame of C's under
# it may be measured from rbp. The rows of the stack pointer and of rbp are held to the code at every instruction.
rows_hold() { # rows_hold <native tool>
  local name
  for name in bt_nested bt_late; do
    "$1" "$FXN/$name.iyi" -o "$WORK_NATIVE/rbp" $TARGET_ARGS --pipeline typed --prelude --release > "$WORK/rbp.build" 2>&1 || { cat "$WORK/rbp.build"; return 2; }
    "$PY" "$(native_path "$REPO/bench/native_frame_flow.py")" "$WORK_NATIVE/rbp" 2>&1 || return 1
  done
}
if [ "$HOST_ID" = linux-x86_64 ]; then
  if rows_hold "$TOOL" > "$WORK/rbp.log"; then
    sed 's/^/  /' "$WORK/rbp.log"
  else
    cat "$WORK/rbp.log"
    fail 'the unwind table does not say where the frame is'
  fi
fi

# A broken copy of the compiler is a tool built again, and the programs run against it.
check_rows_mutant() { # as check_mutant, by the unwind rows
  "$IYI" build -o "$WORK_NATIVE/mutant$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/mutant.build" 2>&1 || return 2
  rows_hold "$WORK/mutant$EXE" > "$WORK/mutant.log"
}
mutant_tool_fails() {
  "$IYI" build -o "$WORK_NATIVE/mutant$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/mutant.build" 2>&1 || return 2
  programs_equal "$WORK/mutant$EXE" > "$WORK/mutant.log" 2>&1
}
check_mutant() { # 1 when the programs catch it, 2 when the broken compiler did not build, 0 when they do not
  mutant_tool_fails
  case $? in
    1) return 1 ;;
    2) return 2 ;;
    *) return 0 ;;
  esac
}
if [ "$HOST_ID" = linux-x86_64 ]; then
prove_mutation 'a saved rbp has no unwind row' "$REPO/src/compiler/native/amd64/encode_fn.iyi" \
  '        events << FrameEvent.new(enc.here.to_i32, FrameOp::SaveReg, 0, cfa - inst.imm)' '        nil' -- check_rows_mutant || status=1
prove_mutation 'the save of rbp waits for a later block' "$REPO/src/compiler/native/frame.iyi" \
  '    next if reg == at_entry # rbp-saved-at-entry' '    nil # rbp-saved-at-entry' -- check_rows_mutant || status=1
prove_mutation 'a call row is written at the end of the call' "$REPO/src/compiler/native/amd64/encode_fn.iyi" \
  'rows << {start.to_i32, inst.loc} if inst.loc != -1' 'rows << {enc.here.to_i32, inst.loc} if inst.loc != -1' -- check_mutant || status=1
prove_mutation 'the lines stay where they were behind the jumps made short' "$REPO/src/compiler/native/amd64/encode_fn.iyi" \
  '    rows.each_with_index { |row, i| rows[i] = {enc.moved(row[0].to_i64).to_i32, row[1]} } # short-jump-rows' '    nil # short-jump-rows' -- check_mutant || status=1
prove_mutation 'the unwind rows stay where they were behind the jumps made short' "$REPO/src/compiler/native/amd64/encode_fn.iyi" \
  '    events.each_with_index { |event, i| events[i] = FrameEvent.new(enc.moved(event.offset.to_i64).to_i32, event.op, event.reg, event.value) } # short-jump-events' '    nil # short-jump-events' -- check_rows_mutant || status=1
else
# macOS arm64 (T20Batch): the same two halves of the compiler's own, for its selector and encoder, and the three things that
# make its frames the hosted ones: a naked body's row (a fiber's root frame is named by it), and __iyi_main's and the
# initializers' frame pointer, which hosted leaves alone so libc's walk shows no frame for them.
prove_mutation 'a call row is written at the end of the call' "$REPO/src/compiler/native/aarch64/encode.iyi" \
  'rows << {start.to_i32, inst.loc} if inst.loc != -1' 'rows << {enc.here.to_i32, inst.loc} if inst.loc != -1' -- check_mutant || status=1
prove_mutation 'a naked body is given no line row' "$REPO/src/compiler/native/driver.iyi" \
  '      note_lines(obj, fn, mf.as(MFunction), enc, index) if mod.debug_lines' '      note_lines(obj, fn, mf.as(MFunction), enc, index) if mod.debug_lines && !mf.as(MFunction).naked' -- check_mutant || status=1
prove_mutation 'the asm of a naked body carries no place' "$REPO/src/compiler/native/aarch64/isel.iyi" \
  '      @cur_loc = i.loc
      lower_asm(' '      @cur_loc = nil
      lower_asm(' -- check_mutant || status=1
prove_mutation '__iyi_main sets the frame pointer' "$REPO/src/compiler/native/aarch64/isel.iyi" \
  '@mf.omit_frame_pointer = @darwin && (@fn.name == "__iyi_main" ||' '@mf.omit_frame_pointer = @darwin && (false ||' -- check_mutant || status=1
prove_mutation 'an initializer sets the frame pointer' "$REPO/src/compiler/native/aarch64/isel.iyi" \
  ' || @fn.name.ends_with?(":init") || @fn.name.ends_with?(":const_init"))' ')' -- check_mutant || status=1
fi
prove_mutation 'a def call is given no place' "$REPO/src/compiler/lower/call.iyi" \
  '  set_debug_location(low, node) # hosted codegen_call_or_invoke (call.cr:638)
  mark = 0
  if low.marks
    mark = fun_raises(low, target, func.name)' '  mark = 0
  if low.marks
    mark = fun_raises(low, target, func.name)' -- check_mutant || status=1

exit "$status"
