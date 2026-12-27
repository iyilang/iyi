#!/usr/bin/env bash
# The iyi-written compiler builds for arm64 Linux: programs built on another host run there, and so does the compiler itself.
#
#   bash bench/native_arm_linux_exercise.sh        on x86-64 Linux, macOS arm64 or Windows
#   bash bench/native_arm_linux_exercise.sh DIR    on arm64 Linux: DIR is what the x86-64 Linux run left (3)
#
# On the build hosts:
#   1. `--target aarch64-linux-gnu` and `-musl` write a static position-independent executable that asks for no loader, and
#      `--cross-compile` an object, in both modes; a program that calls C beyond the C subset is refused by a sentence that
#      names the target.
#   2. On x86-64 Linux every fixture the pipeline gate runs, the std exercises and the runtime's own (threads, stops, the
#      collector, tasks across cores, a panic's frames) are built for both processors by bench/lib/native_arm_linux.py, three
#      of them for musl too, where the collector finds the variables in .bss alone: the x86-64 ones run here. With
#      an emulator (QEMU_AARCH64, or qemu-aarch64 on PATH) the runtime's and the fixtures run in it and must do as on x86-64.
#   3. With SELFHOST_ARTIFACT_DIR set they are left there with the compiler built for arm64 Linux, for the run on a real
#      kernel: an emulator on x86-64 shows no fault of memory order and few of signals.
# On arm64 Linux:
#   4. All of them do as on x86-64, the runtime's exercises ARM_LINUX_REPEAT times each (default 10).
#   5. The compiler builds programs there that run, and builds itself: the compiler it makes builds the same bytes again.
#      Its programs work with C compiled by `cc`: random signatures (bench/native_c_abi.py), a shared library by its name,
#      that library's thread-local variable, and glibc from threads of the runtime's. gdb reads its variables after --debug.
#   6. Broken copies of the compiler are caught by the two programs made for it (fixtures/arm_linux_*.iyi) and by 5.
#   7. A program keeps its objects on a kernel whose pages are longer than 4 KiB, 16 and 64: qemu-system-aarch64
#      (QEMU_SYSTEM_AARCH64) starts the kernels in ARM_LINUX_KERNELS (bench/lib/arm_pages.py fetch), on x86-64 too.
# With an emulator the broken copies run on x86-64 Linux too.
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
FROM=
if [ "$#" -gt 0 ]; then FROM="$(cd "$1" && pwd)" || exit 1; fi
WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-arm-linux.XXXXXX")" || exit 1
WORK_NATIVE="$(native_path "$WORK")" || exit 1
trap 'rm -rf "$WORK"' EXIT INT TERM
cd "$REPO" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
export IYI_CACHE_DIR="$WORK_NATIVE/cache"
export LC_ALL=C
TARGET=aarch64-linux-gnu
PROGRAMS="$REPO_NATIVE/bench/lib/native_arm_linux.py"
IMAGE="$REPO_NATIVE/bench/fixtures/arm_linux_image.iyi"
FAR="$REPO_NATIVE/bench/fixtures/arm_linux_far_tls.iyi"
SUBSET="$REPO_NATIVE/bench/fixtures/calls_c_tls_threads.iyi"
status=0

fail() {
  echo "  FAIL: $1"
  status=1
}

# The compiler that builds, and what runs an arm64 Linux program here: nothing before it, an emulator, or no way at all.
RUNNER=()
runs=0
if [ -n "$FROM" ]; then
  [ "$HOST_ID" = linux-arm64 ] || { echo "FAIL: the programs in $FROM run on arm64 Linux, not on $HOST_ID"; exit 1; }
  PORT="$FROM/iyi"
  chmod +x "$PORT" || exit 1
  runs=1
else
  PORT="$WORK/iyi$EXE"
  echo '== The compiler, built by the hosted one'
  if ! "${IYI_COMPILER:-$REPO/bin/iyi}" build -o "$WORK_NATIVE/iyi$EXE" "$REPO_NATIVE/src/compiler/stage1.iyi" > "$WORK/port.log" 2>&1; then
    cat "$WORK/port.log"
    echo 'FAIL: the compiler did not build'
    exit 1
  fi
  emulator="${QEMU_AARCH64:-$(command -v qemu-aarch64 || command -v qemu-aarch64-static || true)}"
  if [ "$HOST_ID" = linux-x86_64 ] && [ -n "$emulator" ]; then
    RUNNER=(--runner "$emulator")
    runs=1
  fi
fi

# answers <compiler> <flags...>: whether the three programs made for the image do what they must, built by <compiler>:
# 0 when they do, 1 when one does not, 2 when the check itself failed.
answers() {
  local port="$1" out="$WORK_NATIVE/answers" said code expected
  shift
  mkdir -p "$out"
  "$port" build "$@" --target "$TARGET" -o "$out/image" "$IMAGE" > "$out/log" 2>&1 &&
    "$port" build "$@" --prelude empty --target "$TARGET" -o "$out/far" "$FAR" >> "$out/log" 2>&1 &&
    "$port" build "$@" --target "$TARGET" -o "$out/subset" "$SUBSET" >> "$out/log" 2>&1 || {
    cat "$out/log"
    return 2
  }
  expected=$'nought one two three four five six many\n42003\n43010\n42005\n44017\n9999'
  said="$(timeout 120 ${RUNNER[1]:+"${RUNNER[1]}"} "$out/image" 2>&1)"
  code=$?
  [ "$code" -eq 0 ] && [ "$said" = "$expected" ] || { printf '  the image program: exit %s, %s\n' "$code" "$(printf '%s' "$said" | tail -n 3 | tr '\n' '|')"; return 1; }
  timeout 120 ${RUNNER[1]:+"${RUNNER[1]}"} "$out/far" > "$out/far.log" 2>&1
  code=$?
  [ "$code" -eq 104 ] || { echo "  the far thread-local: exit $code, not 104"; return 1; }
  said="$(timeout 120 ${RUNNER[1]:+"${RUNNER[1]}"} "$out/subset" 2>&1)"
  code=$?
  [ "$code" -eq 0 ] && [ "$said" = 'main: 70, thread: 7' ] || { printf '  the C subset'"'"'s thread: exit %s, %s\n' "$code" "$(printf '%s' "$said" | tail -n 1)"; return 1; }
}

broken_answers() { # broken_answers <flags...>: `answers` of the compiler built from the tree as it is now
  "$PORT" build -o "$WORK_NATIVE/broken$EXE" "$REPO_NATIVE/src/compiler/stage1.iyi" > "$WORK/broken.log" 2>&1 || { cat "$WORK/broken.log"; return 2; }
  answers "$WORK/broken$EXE" "$@"
}

# static_roots <compiler>: whether what this host's musl program keeps in its variables outlives a collection. The musl
# program of a compiler that puts a variable anywhere but in .bss ends in a panic or prints what took the place.
static_roots() {
  local out="$WORK_NATIVE/roots" said
  "$1" build --target "$(uname -m)-linux-musl" -o "$out" "$REPO_NATIVE/bench/fixtures/static_roots.iyi" > "$WORK/roots.log" 2>&1 || { cat "$WORK/roots.log"; return 2; }
  said="$(timeout 120 "$out" 2>&1 | tail -n 12 | tr '\n' '|')"
  [ "$said" = 'node 42 < second 42 < third 42|pair 42|42|text first 42|number first 42|list 42|called 42|early 1 and 42|name 0,name 42|constant 1 < under it 1|constant pair 1|42 kept|' ] ||
    { echo "  the variables of a musl program: $said"; return 1; }
}

# far_data <compiler>: whether it refuses a program whose variables lie farther apart than an address reaches, by a sentence
# that says so, on Linux and on macOS.
far_data() {
  local target
  for target in "$TARGET" aarch64-darwin; do
    if "$1" build --target "$target" -o "$WORK_NATIVE/far-data" "$REPO_NATIVE/bench/fixtures/arm_linux_far_data.iyi" > "$WORK/far-data.log" 2>&1; then
      echo "  $target: a program with two variables 5 GB apart was linked"
      return 1
    fi
    grep -Eq '^Error: .*(reaches ArmLinuxFarData::Far::high out of|bytes away, past) the 4 GiB an adrp spans' "$WORK/far-data.log" || { cat "$WORK/far-data.log"; return 2; }
  done
}

broken_far_data() {
  "$PORT" build -o "$WORK_NATIVE/broken$EXE" "$REPO_NATIVE/src/compiler/stage1.iyi" > "$WORK/broken.log" 2>&1 || { cat "$WORK/broken.log"; return 2; }
  far_data "$WORK/broken$EXE"
}

broken_roots() {
  "$PORT" build -o "$WORK_NATIVE/broken$EXE" "$REPO_NATIVE/src/compiler/stage1.iyi" > "$WORK/broken.log" 2>&1 || { cat "$WORK/broken.log"; return 2; }
  static_roots "$WORK/broken$EXE"
}

if [ -z "$FROM" ]; then
  echo '== 1. What is written'
  cat > "$WORK/calls_c.iyi" <<'IYI'
@[Unsafe("calls getppid in libc, which the C subset does not have")]
lib LibC
  fun getppid : Int32
end
puts LibC.getppid > 0
IYI
  # An image: aarch64, position-independent, no interpreter and no dynamic section. An object: aarch64, relocatable.
  cat > "$WORK/elf.py" <<'PY'
import struct, sys
data = open(sys.argv[1], "rb").read()
kind, machine = struct.unpack_from("<HH", data, 16)
if data[:7] != b"\x7fELF\x02\x01\x01" or machine != 183 or kind != {"image": 3, "object": 1}[sys.argv[2]]:
    sys.exit(f"  {sys.argv[1]}: no arm64 ELF {sys.argv[2]}: type {kind}, machine {machine}")
if sys.argv[2] == "image":
    at, size, count = struct.unpack_from("<Q", data, 32)[0], *struct.unpack_from("<HH", data, 54)
    types = [struct.unpack_from("<I", data, at + n * size)[0] for n in range(count)]
    if 2 in types or 3 in types or 7 not in types:
        sys.exit(f"  {sys.argv[1]}: program headers {types}: a dynamic section, an interpreter or no thread-local block")
PY
  for triple in aarch64-linux-gnu aarch64-linux-musl; do
    for mode in "" --release; do
      "$PORT" build $mode --target "$triple" -o "$WORK_NATIVE/image" "$IMAGE" > "$WORK/log" 2>&1 || { cat "$WORK/log"; fail "$triple $mode: no executable"; continue; }
      "$PORT" build $mode --cross-compile --target "$triple" -o "$WORK_NATIVE/object" "$IMAGE" > "$WORK/log" 2>&1 || { cat "$WORK/log"; fail "$triple $mode: no object"; continue; }
      "$PY" "$WORK_NATIVE/elf.py" "$WORK_NATIVE/image" image && "$PY" "$WORK_NATIVE/elf.py" "$WORK_NATIVE/object.o" object || fail "$triple $mode"
    done
  done
  if (unset CC; "$PORT" build --target "$TARGET" -o "$WORK_NATIVE/calls_c" "$WORK_NATIVE/calls_c.iyi") > "$WORK/log" 2>&1; then
    fail 'a program that calls getppid was linked without a C library for arm64'
  elif ! grep -Fq 'the program calls getppid, which is not in the C subset, and only a linker of aarch64-unknown-linux-gnu links that' "$WORK/log"; then
    cat "$WORK/log"
    fail 'the refusal does not name the function and the target'
  fi
  far_data "$PORT" || fail 'variables 5 GB apart are not refused'
  [ "$status" -ne 0 ] || echo '  static images and objects, for gnu and musl, default and --release'

  if [ "$HOST_ID" != linux-x86_64 ]; then
    host_limited 'arm64 Linux: the programs are built beside x86-64 Linux answers, on that host'
    exit "$status"
  fi
  echo '== 2. Programs for both processors'
  sets=(--set corpus)
  [ -z "${SELFHOST_ARTIFACT_DIR:-}" ] || sets=(--set all)
  # ARM_LINUX_ANSWERS: the programs.json of an earlier run, whose x86-64 answers hold while those programs do.
  [ -z "${ARM_LINUX_ANSWERS:-}" ] || sets+=(--answers "$ARM_LINUX_ANSWERS")
  programs="$WORK/programs"
  "$PY" "$PROGRAMS" build "$PORT" "$programs" "${sets[@]}" || fail 'a program does not build for arm64 as for x86-64'
  "$PY" "$PROGRAMS" build "$PORT" "$WORK/runtime" --set runtime || fail 'a runtime exercise does not build, or does not hold for x86_64-linux-musl'
  if [ "$runs" -eq 1 ]; then
    "$PY" "$PROGRAMS" run "$WORK/runtime" "${RUNNER[@]}" || fail 'a runtime exercise fails in the emulator'
    [ "${sets[1]}" = all ] || "$PY" "$PROGRAMS" run "$programs" "${RUNNER[@]}" || fail 'a program does otherwise in the emulator than on x86-64'
  else
    host_limited 'arm64 Linux: no emulator here (QEMU_AARCH64); the programs run in the job selfhost-linux-arm64'
  fi
  if [ -n "${SELFHOST_ARTIFACT_DIR:-}" ]; then
    echo '== 3. The compiler for arm64 Linux'
    if "$PORT" build --release --target "$TARGET" -o "$programs/iyi" "$REPO_NATIVE/src/compiler/stage1.iyi" > "$WORK/arm.log" 2>&1; then
      if [ "$status" -eq 0 ]; then
        mkdir -p "$SELFHOST_ARTIFACT_DIR" && tar -C "$programs" -czf "$SELFHOST_ARTIFACT_DIR/arm-linux.tar.gz" . || fail 'the programs could not be left for the arm64 job'
        ls -l "$SELFHOST_ARTIFACT_DIR"
      fi
    else
      cat "$WORK/arm.log"
      fail 'the compiler does not build for arm64 Linux'
    fi
  fi
else
  echo '== 4. The programs built on x86-64 Linux'
  "$PY" "$PROGRAMS" run "$FROM" --port "$PORT" --jobs 4 --repeat "${ARM_LINUX_REPEAT:-10}" || fail 'a program does otherwise on arm64 Linux'

  echo '== 5. The compiler on arm64 Linux'
  for mode in "" --release; do
    answers "$PORT" $mode || fail "a program the compiler built here ${mode:-by default} does otherwise"
  done
  built=0
  for next in second third; do
    before="$PORT"
    [ "$next" = second ] || before="$WORK/second"
    if /usr/bin/time -v "$before" build --release -o "$WORK/$next" src/compiler/stage1.iyi > "$WORK/$next.log" 2>&1 || "$before" build --release -o "$WORK/$next" src/compiler/stage1.iyi > "$WORK/$next.log" 2>&1; then
      built=$((built + 1))
      grep -E 'Elapsed|Maximum resident' "$WORK/$next.log" | sed "s/^[[:space:]]*/  $next: /"
    else
      tail -n 30 "$WORK/$next.log"
      fail "the compiler does not build itself ($next)"
      break
    fi
  done
  if [ "$built" -eq 2 ]; then
    if cmp "$WORK/second" "$WORK/third"; then echo '  the compiler built by itself builds itself, byte for byte'; else fail 'the compiler built by itself builds another one'; fi
  fi
  # What `--debug` tells gdb of a program's variables, and that it changes no code of an optimized one.
  if command -v gdb > /dev/null 2>&1; then
    IYI="$PORT" "$PY" bench/debug_info.py --port || fail 'a debugger does not read what a program holds'
  else
    fail 'gdb is required: it reads a program built with --debug'
  fi
  if command -v cc > /dev/null 2>&1; then
    c_halves() { # c_halves <compiler> <first seed> <last seed>
      "$1" build -o "$WORK/tool" src/compiler/tools/compile_native.iyi > "$WORK/tool.log" 2>&1 && "$1" build -o "$WORK/driver" src/compiler/tools/native_cg.iyi >> "$WORK/tool.log" 2>&1 || { cat "$WORK/tool.log"; return 2; }
      "$PY" bench/native_c_abi.py run "$WORK/c" "$WORK/tool" "$WORK/driver" cc aarch64-unknown-linux-gnu "$2" "$3"
    }
    # A shared library's functions and its thread-local variable, and glibc's own state on the runtime's threads.
    c_library() { # c_library <compiler>
      local name out="$WORK/c-library" said
      mkdir -p "$out"
      cc -shared -fPIC -DZORK_THREAD -o "$out/libzorkthread.so" bench/fixtures/link_libraries/zork.c || return 2
      for name in link_libraries/thread_local libc_threads libc_pthread_user; do
        IYI_LIBRARY_PATH="$out" "$1" build -o "$out/program" "bench/fixtures/$name.iyi" > "$out/log" 2>&1 || { cat "$out/log"; return 2; }
        said="$(LD_LIBRARY_PATH="$out" timeout 120 "$out/program" 2>&1 | tr '\n' '|')"
        case "$name:$said" in
          link_libraries/thread_local:'5|9|' | libc_threads:*': tasks: 0 wrong, thread: 0 wrong|' | libc_pthread_user:'create 0|join 0 ret 1234|cell 42|') ;;
          *) echo "  $name: $said"; return 1 ;;
        esac
      done
    }
    c_halves "$PORT" 1 30 || fail 'a program and its C half disagree'
    c_library "$PORT" || fail 'a program and its C library disagree'
  else
    fail 'cc is required: it compiles the C half'
  fi
fi

if [ "$status" -eq 0 ]; then
  static_roots "$PORT" || fail 'a musl program loses what its variables hold'
  prove_mutation 'a variable that starts as zero lies in .data, where a musl program looks for no root' "$REPO/src/compiler/native/driver.iyi" \
    '    zero_variable = desc.object_format == ObjFormat::Elf && !g.constant && zero_initializer?(g.initializer) # zero-variables-in-bss' \
    '    zero_variable = false' -- broken_roots || status=1
  prove_mutation 'the page an adrp names is written without asking whether it reaches' "$REPO/src/compiler/native/link/elf_exe.iyi" \
    '      unless fits_signed?(imm, 21_i64)' '      if false' -- broken_far_data || status=1
  prove_mutation 'nor does the macOS linker ask' "$REPO/src/compiler/native/link/link.iyi" \
    '      if delta < 0_i64 - LinkConst::ADRP_REACH || delta >= LinkConst::ADRP_REACH' '      if false' -- broken_far_data || status=1
fi
if [ "$runs" -ne 1 ]; then
  host_limited 'arm64 Linux: the broken copies are run in the job selfhost-linux-arm64'
elif [ "$status" -eq 0 ]; then
  echo '== 6. Broken copies'
  C="$REPO/src/compiler"
  # A `case` is a jump table in a --release build.
  prove_mutation 'a jump table lies in read-only data, which the start code cannot relocate' "$C/native/driver.iyi" \
    '    elsif desc.object_format == ObjFormat::Elf # jump-tables-relocated' \
    '    elsif desc.isa == isa_amd64' -- broken_answers --release || status=1
  prove_mutation 'an offset from the thread pointer leaves out the 16 bytes that stand at it' "$C/native/link/elf_exe.iyi" \
    '    exe_align(ExeConst::TLS_TCB, @tls_align) + off' '    off' -- broken_answers || status=1
  prove_mutation 'the high half of a thread-local offset is written as a low one' "$C/native/aarch64/encode.iyi" \
    '      word(0xD2A00000_i64 | field(inst.defs[0].reg))' '      word(0xD2800000_i64 | field(inst.defs[0].reg))' -- broken_answers || status=1
  prove_mutation 'the high half of an accessor'"'"'s offset is added unshifted' "$C/native/aarch64/encode.iyi" \
    '      word(0x91400000_i64 | (field(inst.uses[0].reg) << 5) | field(inst.defs[0].reg))' \
    '      word(0x91000000_i64 | (field(inst.uses[0].reg) << 5) | field(inst.defs[0].reg))' -- broken_answers || status=1
  prove_mutation 'a C subset thread'"'"'s variables lie at its thread pointer, not above it' "$C/native/rt/libc_linux_arm64_text.iyi" \
    '  lines << "  %block = add i64 %tp, %head16"' '  lines << "  %block = add i64 %tp, 0"' -- broken_answers || status=1
  if [ -n "$FROM" ]; then
    broken_library() {
      "$PORT" build -o "$WORK/broken" src/compiler/stage1.iyi > "$WORK/broken.log" 2>&1 || { cat "$WORK/broken.log"; return 2; }
      c_library "$WORK/broken"
    }
    prove_mutation 'a C library'"'"'s thread-local is looked for without the thread pointer' "$C/native/aarch64/isel.iyi" \
      '      m.uses << vop(tp) # initial-exec-address' '      m.uses << vop(offset)' -- broken_library || status=1
    broken_halves() { c_halves "$PORT" 1 12; }
    prove_mutation 'a 128-bit argument starts at any register, as on macOS' "$C/native/lower.iyi" \
      '        gpr_next = gpr_next + 1 if wide && !desc.darwin && gpr_next % 2 == 1 # even-register-pair' '' -- broken_halves || status=1
  else
    host_limited 'arm64 Linux: the broken copy of the C convention needs a C compiler of the target'
  fi
fi
if [ -z "${QEMU_SYSTEM_AARCH64:-}" ] || [ -z "${ARM_LINUX_KERNELS:-}" ]; then
  host_limited 'arm64 Linux: no kernels of longer pages here (QEMU_SYSTEM_AARCH64, ARM_LINUX_KERNELS); the job selfhost-linux-arm64 has them'
elif [ "$status" -eq 0 ]; then
  echo '== 7. Kernels of 16 KiB and 64 KiB pages'
  longer_pages() { # longer_pages <flags...>: the program that is all of the machine, built with the prelude as it is now
    "$PORT" build "$@" -o "$WORK_NATIVE/pages" "$REPO_NATIVE/bench/fixtures/arm_pages.iyi" > "$WORK/pages.log" 2>&1 || { cat "$WORK/pages.log"; return 2; }
    "$PY" "$REPO_NATIVE/bench/lib/arm_pages.py" run "$QEMU_SYSTEM_AARCH64" "$ARM_LINUX_KERNELS" "$WORK/pages"
  }
  longer_pages --target aarch64-linux-gnu || fail 'a program loses objects, or its stacks, where the pages are longer'
  longer_pages --release --target aarch64-linux-musl || fail 'a --release program for musl does, where the pages are longer'
  if [ "$status" -eq 0 ]; then
    prove_mutation 'the kernel is handed a run of the heap'"'"'s pages as it is, and rounds its length up' "$REPO/src/iyi/prelude.iyi" \
      '      return {address, length} if page == 4096_u64' '      return {address, length}' -- longer_pages --target aarch64-linux-gnu || status=1
    prove_mutation 'what is left of a run beside the kernel'"'"'s pages is not cleared' "$REPO/src/iyi/prelude.iyi" \
      '      clear(high, stop)' '      clear(stop, stop)' -- longer_pages --target aarch64-linux-gnu || status=1
    prove_mutation 'a run that holds no page of the kernel'"'"'s is taken for one' "$REPO/src/iyi/prelude.iyi" \
      '      low = high = stop if low >= high # kernel-page-none-whole' '      return {address, length} if low >= high' -- longer_pages --target aarch64-linux-gnu || status=1
    prove_mutation 'the end of the stack is asked for at a page that does not start there, with no /proc' "$REPO/src/iyi/prelude.iyi" \
      '          while asked == 0{% if flag?(:aarch64) %} || asked == -22{% end %} # EINVAL: no start of a longer page' '          while asked == 0' -- longer_pages --target aarch64-linux-gnu || status=1
  fi
fi
[ "$status" -eq 0 ] && echo 'ALL CHECKS PASSED'
exit "$status"
