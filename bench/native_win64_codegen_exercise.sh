#!/usr/bin/env bash
# x86_64 Windows code generation gate. Every host compiles the native_cg fixtures retargeted to
# x86_64-pc-windows-msvc and checks that each one ends as a COFF object or as a refusal that names its reason;
# reads each object's function table, prologues and unwind data back (fixtures/native_win64_cg/check_obj.py);
# compiles the Windows start code with the native backend; and links each object through the PE executable linker
# into an image that passes structural inspection (fixtures/native_pe/check_pe.py). Windows x86_64 also runs
# them: through the PE executable linker with the natively compiled start code, and linked by clang with the C
# runtime. It runs the Win64 conformance fixture against clang-compiled C in both directions, the frame fixture,
# the unwind probe, a differential run of generated programs against a Python reference, and the mutation proofs.
#
#   bash bench/native_win64_codegen_exercise.sh
#   NATIVE_WIN64_CODEGEN_RAISE=1 bash bench/native_win64_codegen_exercise.sh   write the floor up to what was measured
#   NATIVE_WIN64_CODEGEN_COMPILE_ONLY=1 bash bench/native_win64_codegen_exercise.sh   on Windows x86_64, what any other host runs
#
# bench/native_win64_codegen.floor is exact: one row per fixture, `<fixture> <state> [<refusal>]`. The states, low
# to high, are `refused` (with the refusal's text), `unlinked` (an object the PE linker refuses, with the linker's
# text), `run-equal-crt` (equal to the hosted twin linked by clang with the C runtime) and `run-equal` (equal
# through the PE executable linker with the native start code too). A fixture below its row fails; so does one
# above it, until its row is raised; so does a refusal whose text is not the row's; and an object whose program
# does not run equal is a failure whatever its row says. Nothing is in between.
set -u
cd "$(dirname "$0")/.." || exit 1
REPO=$(pwd -P)
source "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then
  echo "a working python3 or python is required" >&2
  exit 1
fi
source "$REPO/bench/lib/bounded_run.sh" || exit 1

FLOOR="$REPO/bench/native_win64_codegen.floor"
RAISE="${NATIVE_WIN64_CODEGEN_RAISE:-0}"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/native-win64-codegen.XXXXXX") || exit 1
RESTORE_FILE=""
RESTORE_BACKUP=""
restore_all() {
  if [ -n "$RESTORE_FILE" ] && ! cp "$RESTORE_BACKUP" "$RESTORE_FILE"; then
    echo "could not restore $RESTORE_FILE; backup kept at $RESTORE_BACKUP" >&2
    return 1
  fi
  rm -rf "$WORK"
}
trap restore_all EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

failed=0
fail() { echo "FAIL: $*"; failed=1; }
# Every program this gate runs, native, hosted or reference, runs under one bound.
RUN_SECONDS=20
# run_program EXE PREFIX: bounded_run under RUN_SECONDS, saying which program the bound ended.
run_program() {
  local rc
  bounded_run "$RUN_SECONDS" "$1" "$2"
  rc=$?
  [ "$rc" -ne 1 ] || echo "TIMEOUT: $(basename "$1") did not finish within $RUN_SECONDS s"
  [ "$rc" -ne 2 ] || echo "NOT RUN: $(basename "$1") could not be started or observed"
  return "$rc"
}
FIX="$REPO/bench/fixtures/native_cg"
XFIX="$REPO/bench/fixtures/native_amd64_cg"
WFIX="$REPO/bench/fixtures/native_win64_cg"
IYI="$REPO/bin/iyi"
DRV="$WORK/native_cg$EXE"
LINKER="$WORK/link_pe$EXE"
ENTRY=__iyi_start
TABLE="$REPO/src/compiler/native/link/pe_imports.iyi"
TRIPLE='target triple = "x86_64-pc-windows-msvc"'
LAYOUT='target datalayout = "e-m:w-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128"'
printf 'revision: %s\n' "$(git rev-parse HEAD)"

# The LLVM tools the PE gates use: llvm-readobj for a second reading of the objects, clang for the C halves.
root=$REPO
work=$WORK
HOSTED_COMPILER=$IYI
source "$REPO/bench/lib/native_pe.sh" || exit 1
pe_find_tools

# Windows x86_64 runs what it builds. Any other host compiles, inspects and links;
# NATIVE_WIN64_CODEGEN_COMPILE_ONLY=1 takes that path on Windows x86_64 too, to check it where it can be compared.
runs=0
if [ "$HOST_ID" = windows-x86_64 ] && [ "${NATIVE_WIN64_CODEGEN_COMPILE_ONLY:-0}" != 1 ]; then
  if [ -n "$clang_tool" ]; then
    runs=1
  else
    fail "clang is required on Windows x86_64: it compiles the stand-in runtime and the C half of the conformance fixture"
  fi
else
  host_limited "x86_64 Windows executables run on Windows x86_64 only; this host compiles the fixtures, inspects the objects and links the images"
fi

build_tool() {
  local output=$1 tool=$2
  "$IYI" build -o "$(native_path "$output")" "$(native_path "$REPO/src/compiler/tools/$tool.iyi")" >"$WORK/build.$(basename "$output").log" 2>&1 \
    && [ -f "$output" ]
}

echo "== 1. build the drivers with the hosted compiler"
if ! build_tool "$DRV" native_cg; then
  cat "$WORK/build.$(basename "$DRV").log"
  echo "FAIL: the native_cg driver does not build"
  exit 1
fi
if ! build_tool "$LINKER" link_pe; then
  cat "$WORK/build.$(basename "$LINKER").log"
  echo "FAIL: the link_pe driver does not build"
  exit 1
fi

# retarget IN OUT: the fixture with the x86_64 Windows triple and data layout.
retarget() {
  sed -e "s/^target triple = .*/$TRIPLE/" -e "s/^target datalayout = .*/$LAYOUT/" "$1" >"$2"
}

# emit DRV IR OBJ LOG: 0 when an object was written, 1 when the driver refused cleanly (exit 1, one reason line, no
# object), 2 for anything else.
emit() {
  local drv=$1 ir=$2 obj=$3 log=$4 status
  rm -f "$obj"
  "$drv" obj "$(native_path "$ir")" "$(native_path "$obj")" >"$log" 2>&1
  status=$?
  if [ "$status" -eq 0 ] && [ -s "$obj" ]; then
    return 0
  fi
  if [ "$status" -eq 1 ] && [ ! -e "$obj" ] && [ "$(wc -l <"$log" | tr -d ' ')" = 1 ] && grep -q '^native_cg: [^ ]*: ' "$log"; then
    return 1
  fi
  return 2
}

# inspect_object OBJ IR [--tls]: check_obj.py on the object, with the IR's naked functions named.
inspect_object() {
  local obj=$1 ir=$2 name
  shift 2
  local -a naked=()
  for name in $(sed -n 's/^define .*@\([A-Za-z0-9_.]*\)(.*\[naked\].*/\1/p' "$ir"); do
    naked+=(--naked "$name")
  done
  "$PY" "$(native_path "$WFIX/check_obj.py")" "$(native_path "$obj")" ${naked[@]+"${naked[@]}"} "$@"
}

# twin_of BASE: the hosted program of a fixture: BASE.iyi beside it, or for a Windows twin win64_NAME the program
# of the fixture it stands in for (NAME.iyi, or x86_NAME.iyi).
twin_of() {
  local base=$1 name=${1#win64_}
  if [ -f "$FIX/$base.iyi" ]; then
    echo "$FIX/$base.iyi"
  elif [ -f "$XFIX/$base.iyi" ]; then
    echo "$XFIX/$base.iyi"
  elif [ "$name" != "$base" ] && [ -f "$FIX/$name.iyi" ]; then
    echo "$FIX/$name.iyi"
  elif [ "$name" != "$base" ] && [ -f "$XFIX/x86_$name.iyi" ]; then
    echo "$XFIX/x86_$name.iyi"
  fi
}

echo "== 2. every fixture, retargeted, is a COFF object or a refusal that names its function and its reason"
mkdir -p "$WORK/x"
: >"$WORK/measured"
fixture_total=0
objects=""
# The fixtures: every native_cg one, retargeted; the x86_64 twins of the ones whose inline asm is written for
# aarch64 (native_amd64_cg/x86_*.ir), but for the two whose naked templates read System V's argument registers
# (win64_naked.ir is their program for Win64, held to a C twin below: their hosted programs are not Windows');
# and the Windows twins (native_win64_cg/win64_*.ir with a hosted program) of the fixtures that are another
# convention's program as written: the two that return more than 8 bytes as a value, and the one that reads
# libc's `environ`.
for ir in "$FIX"/*.ir "$XFIX"/x86_*.ir "$WFIX"/win64_*.ir; do
  [ -f "$ir" ] || continue
  base=$(basename "$ir" .ir)
  case "$base" in
    x86_asm_naked_addimm | x86_asm_naked_pair) continue ;;
    win64_*) [ -n "$(twin_of "$base")" ] || continue ;;
  esac
  fixture_total=$((fixture_total + 1))
  retarget "$ir" "$WORK/x/$base.ir"
  emit "$DRV" "$WORK/x/$base.ir" "$WORK/x/$base.obj" "$WORK/x/$base.log"
  case $? in
    0)
      objects="$objects $base"
      printf '%s\tobject\t\n' "$base" >>"$WORK/measured"
      ;;
    1) printf '%s\trefused\t%s\n' "$base" "$(sed -e 's/^native_cg: //' "$WORK/x/$base.log" | tr -d '\r')" >>"$WORK/measured" ;;
    *)
      cat "$WORK/x/$base.log"
      fail "$base: neither an object nor a clean refusal"
      printf '%s\tbroken\t\n' "$base" >>"$WORK/measured"
      ;;
  esac
done
[ "$fixture_total" -gt 0 ] || fail "no codegen fixtures found"
echo "compiled $fixture_total fixtures: $(echo $objects | wc -w | tr -d ' ') objects, $(grep -c "$(printf '\trefused\t')" "$WORK/measured") refusals"

# check_target DRV: an x86_64 Windows module is a COFF object under either spelling of its triple, the one LLVM
# prints and the one the hosted compiler writes; and a module for a triple no native target compiles for is
# refused by its triple, with one line, no object and a nonzero exit. A wasm32 module is a WebAssembly object. Returns 0 when
# all are so and 1 otherwise.
check_target() {
  local drv=$1 triple layout want status begins bad=0
  while IFS='|' read -r triple layout want; do
    sed -e "s/^target triple = .*/target triple = \"$triple\"/" -e "s/^target datalayout = .*/target datalayout = \"$layout\"/" \
      "$XFIX/no_target.ir" >"$WORK/target.ir"
    rm -f "$WORK/target.obj"
    "$drv" obj "$(native_path "$WORK/target.ir")" "$(native_path "$WORK/target.obj")" >"$WORK/target.log" 2>&1
    status=$?
    if [ "$want" = 6486 ] || [ "$want" = 0061 ]; then
      begins=$(head -c 2 "$WORK/target.obj" 2>/dev/null | od -An -tx1 | tr -d ' \n')
      printf '%s: exit %s: an object that begins %s\n' "$triple" "$status" "${begins:-with nothing}"
      [ "$status" -eq 0 ] && [ "$begins" = "$want" ] || bad=1
      continue
    fi
    printf '%s: exit %s: %s\n' "$triple" "$status" "$(head -n 1 "$WORK/target.log" | tr -d '\r')"
    if [ "$status" -eq 0 ] || [ -e "$WORK/target.obj" ] || [ "$(wc -l <"$WORK/target.log" | tr -d ' ')" != 1 ] \
        || ! grep -qF -- "$want" "$WORK/target.log"; then
      bad=1
    fi
  done <<'TRIPLES'
x86_64-pc-windows-msvc|e-m:w-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128|6486
x86_64-windows-msvc|e-m:w-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128|6486
wasm32-wasi|e-m:e-p:32:32-p10:8:8-p20:8:8-i64:64-i128:128-n32:64-S128-ni:1:10:20|0061
x86_64-pc-windows-gnu|e-m:w-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128|x86_64-pc-windows-gnu
TRIPLES
  return "$bad"
}
echo "== 2b. an x86_64 Windows module is a COFF object under either spelling of its triple, a wasm32 one WebAssembly; another triple is refused by name"
if check_target "$DRV" >"$WORK/target.check.log" 2>&1; then
  sed -e 's/^/  /' "$WORK/target.check.log"
else
  cat "$WORK/target.check.log"
  fail "an x86_64 Windows module is not a COFF object, or a wasm32 one not WebAssembly, or a module for a triple with no native target was not refused by name"
fi

# check_refusals DRV: what the x86_64 Linux selector lowers and Windows does not is refused by name, with one line,
# no object and exit 1: `threadpointer`, a load through %fs and one through %gs, the asm statement that reads a
# thread-local's offset from the thread pointer, and a C result over 8 bytes written as a value. Returns 0 when
# every one is refused so and 1 otherwise.
check_refusals() {
  local drv=$1 name want status bad=0
  while IFS='|' read -r name want; do
    rm -f "$WORK/$name.obj"
    "$drv" obj "$(native_path "$WFIX/$name.ir")" "$(native_path "$WORK/$name.obj")" >"$WORK/$name.log" 2>&1
    status=$?
    printf '%s: exit %s: %s\n' "$name" "$status" "$(head -n 1 "$WORK/$name.log" | tr -d '\r' | sed -e 's/^native_cg: //')"
    if [ "$status" -ne 1 ] || [ -e "$WORK/$name.obj" ] || [ "$(wc -l <"$WORK/$name.log" | tr -d ' ')" != 1 ] \
        || [ "$(tr -d '\r' <"$WORK/$name.log")" != "native_cg: $want" ]; then
      bad=1
    fi
  done <<'REFUSALS'
refuse_threadpointer|tp: threadpointer 0 is not read on this target: x86_64 Windows reads %gs
refuse_fs_load|through_fs: a load through a pointer in address space 257 is not lowered for x86_64 Windows: %fs is no thread pointer there
refuse_gs_store|through_gs: a store through a pointer in address space 256 is not lowered for x86_64
refuse_tpoff|offset: an asm `@TPOFF` read is not lowered for x86_64 Windows: a thread-local is reached through _tls_index
refuse_wide_result|pair: a result of 16 bytes is returned through sret: Win64 returns 1, 2, 4 or 8 bytes in rax
REFUSALS
  return "$bad"
}
echo "== 2c. what Windows does not lower is refused by name: %fs as the thread pointer, a load through %fs, a store through %gs, the @TPOFF statement, a wide C result"
if check_refusals "$DRV" >"$WORK/refusals.check.log" 2>&1; then
  sed -e 's/^/  /' "$WORK/refusals.check.log"
else
  cat "$WORK/refusals.check.log"
  fail "a construct Windows does not lower was not refused by name with no object"
fi

# check_far_save DRV: an xmm save lies just above the outgoing arguments, and its unwind code states its offset in
# 16 bits of 16-byte units. A call of 131,070 integers puts the save at the last offset a code reaches, and the
# function compiles to an object that reads back; two more arguments put it past, and the function is refused by
# name: one line, no object, exit 1. Returns 0 when both are so and 1 otherwise.
check_far_save() {
  local drv=$1 count status
  for count in 131070 131072; do
    "$PY" - "$count" "$(native_path "$WORK/far$count.ir")" <<'PY'
import sys
n = int(sys.argv[1])
sig = ", ".join(["i64"] * n)
args = ", ".join("i64 %d" % k for k in range(n))
with open(sys.argv[2], "w", encoding="utf-8", newline="\n") as f:
    f.write('; iyi-ir 1\nmodule "far"\ntarget triple = "x86_64-pc-windows-msvc"\n'
            'target datalayout = "e-m:w-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128"\n'
            "declare external i64 @many(%s)\ndefine double @far(double %%x) {\nentry:\n  %%y = fmul double %%x, %%x\n"
            "  %%r = call i64 (%s) @many(%s)\n  %%f = sitofp i64 %%r to double\n  %%s = fadd double %%f, %%y\n"
            "  ret double %%s\n}\n" % (sig, sig, args))
PY
    rm -f "$WORK/far$count.obj"
    "$drv" obj "$(native_path "$WORK/far$count.ir")" "$(native_path "$WORK/far$count.obj")" >"$WORK/far$count.log" 2>&1
    status=$?
    if [ "$count" = 131070 ]; then
      printf 'a call of %s arguments: exit %s: %s\n' "$count" "$status" "$(inspect_object "$WORK/far$count.obj" "$WORK/far$count.ir" 2>&1 | head -n 1)"
      [ "$status" -eq 0 ] && inspect_object "$WORK/far$count.obj" "$WORK/far$count.ir" | grep -q ' 1 xmm saves' || return 1
    else
      printf 'a call of %s arguments: exit %s: %s\n' "$count" "$status" "$(head -n 1 "$WORK/far$count.log" | tr -d '\r' | sed -e 's/^native_cg: //')"
      if [ "$status" -ne 1 ] || [ -e "$WORK/far$count.obj" ] || [ "$(wc -l <"$WORK/far$count.log" | tr -d ' ')" != 1 ] \
          || [ "$(tr -d '\r' <"$WORK/far$count.log")" != "native_cg: far: xmm6 is saved 1048576 bytes above the stack pointer, and an unwind code reaches 1048560: the outgoing arguments of a call in this function are too many" ]; then
        return 1
      fi
    fi
  done
  return 0
}
echo "== 2c2. an xmm save at the last offset an unwind code reaches is written; one past it is refused by name"
if check_far_save "$DRV" >"$WORK/far.check.log" 2>&1; then
  sed -e 's/^/  /' "$WORK/far.check.log"
else
  cat "$WORK/far.check.log"
  fail "an xmm save past what an unwind code reaches was not refused by name, or the last one in reach was not written"
fi

# The objects the conformance fixtures and the probe compile to, beside the floor's.
STANDALONE="win64_abi win64_frames win64_indirect win64_naked win64_teb win64_unwind"
echo "== 2d. each object's function table, prologues and unwind data read back as the frame the code generator states"
shape_total=0
for base in $objects $STANDALONE; do
  if [ -f "$WFIX/$base.ir" ] && [ ! -f "$WORK/x/$base.obj" ]; then
    cp "$WFIX/$base.ir" "$WORK/x/$base.ir"
    if ! emit "$DRV" "$WORK/x/$base.ir" "$WORK/x/$base.obj" "$WORK/x/$base.log"; then
      cat "$WORK/x/$base.log"
      fail "$base: the fixture does not compile to an object"
      continue
    fi
  fi
  if inspect_object "$WORK/x/$base.obj" "$WORK/x/$base.ir" >"$WORK/x/$base.shape" 2>&1; then
    shape_total=$((shape_total + 1))
  else
    fail "$base: $(grep -m 1 -e '^decisive: ' -e 'CHECK NOT RUN' "$WORK/x/$base.shape" | sed -e 's/^decisive: //')"
  fi
done
"$PY" - "$(native_path "$WORK/x")" <<'PY'
import glob
import os
import re
import sys

totals = [0] * 6
for path in glob.glob(os.path.join(sys.argv[1], "*.shape")):
    found = re.findall(r"\d+", open(path, encoding="utf-8").read())
    if len(found) == 6:
        totals = [a + int(b) for a, b in zip(totals, found)]
print("  %d functions, %d unwind rows, %d pushes, %d xmm saves, %d probed frames, %d thread-local reads" % tuple(totals))
PY
echo "  $shape_total objects hold"
if [ -n "$readobj_tool" ]; then
  # A second reader: llvm-readobj lists as many rows of the function table as the object's own reading found.
  readobj_bad=0
  for base in $objects $STANDALONE; do
    [ -f "$WORK/x/$base.shape" ] || continue
    ours=$(sed -n 's/^[0-9]* functions, \([0-9]*\) unwind rows.*/\1/p' "$WORK/x/$base.shape")
    theirs=$("$readobj_tool" --unwind "$(native_path "$WORK/x/$base.obj")" 2>"$WORK/x/$base.readobj.err" | grep -c 'RuntimeFunction {')
    if [ "$ours" != "$theirs" ] || [ -s "$WORK/x/$base.readobj.err" ]; then
      readobj_bad=1
      fail "$base: llvm-readobj lists $theirs rows of the function table and the object holds $ours: $(head -n 1 "$WORK/x/$base.readobj.err")"
    fi
  done
  [ "$readobj_bad" -ne 0 ] || echo "  llvm-readobj reads the same number of rows from each object's function table"
fi

# The start code and the runtime of the PE executable link.
START="$WORK/start.obj"
RT="$WORK/rt_win64.obj"
RTCRT="$WORK/rt_win64_crt.obj"
have_link=0
echo "== 3. the Windows start code compiles with the native backend"
if emit "$DRV" "$REPO/src/compiler/native/rt/start_windows_x86_64.ir" "$START" "$WORK/start.log" \
    && inspect_object "$START" "$REPO/src/compiler/native/rt/start_windows_x86_64.ir" >"$WORK/start.shape" 2>&1; then
  echo "start code: $(cat "$WORK/start.shape")"
  have_link=1
else
  cat "$WORK/start.log" "$WORK/start.shape" 2>/dev/null
  fail "the Windows start code does not compile with the native backend"
fi
# c_object SOURCE OBJECT [FLAG...]: one C file for x86_64 Windows by clang, freestanding, with unwind tables (which
# clang leaves out of a freestanding object, and without which no unwinder passes its frames).
c_object() {
  local source=$1 object=$2
  shift 2
  "$clang_tool" -c --target=x86_64-pc-windows-msvc -O2 -ffreestanding -fno-builtin -funwind-tables "$@" \
    -o "$(native_path "$object")" "$(native_path "$source")" >"$object.clang" 2>&1
}
# The fixtures' names: rt_win64.c by clang where there is one, and where there is none link_stub.ir, compiled
# here, whose definitions return zero and whose image is inspected and never run.
if [ "$have_link" -eq 1 ]; then
  if [ -n "$clang_tool" ]; then
    if ! c_object "$WFIX/rt_win64.c" "$RT"; then
      cat "$RT.clang"
      fail "the stand-in runtime does not compile"
      have_link=0
    fi
  elif emit "$DRV" "$WFIX/link_stub.ir" "$RT" "$WORK/link_stub.log"; then
    host_limited "no clang writes a COFF object here; the images are linked with link_stub.ir's names, inspected and never run"
  else
    cat "$WORK/link_stub.log"
    fail "link_stub.ir does not compile"
    have_link=0
  fi
fi

# link_image LINKER OUT OBJ...: the objects behind the native start code, by the PE executable linker.
link_image() {
  local linker=$1 out=$2 obj
  shift 2
  local -a inputs=("$(native_path "$START")")
  for obj in "$@"; do
    inputs+=("$(native_path "$obj")")
  done
  "$linker" link "$(native_path "$out")" "$ENTRY" "${inputs[@]}" >"$out.link.log" 2>&1
}
# link_refusal LOG: what the linker says of a link it refuses, without the path of the image.
link_refusal() {
  tr -d '\r' <"$1" | sed -n -e '1s/^iyi: panic: link of [^:]*\(:[\\/][^:]*\)\{0,1\}: //p'
}
# inspect_image IMAGE OBJ: check_pe.py on a linked image, held to the import count the linker reported, and with
# the object's thread-locals to its TLS directory.
inspect_image() {
  local image=$1 obj=$2
  local -a extra=()
  if grep -q '[1-9][0-9]* thread-local reads' "${obj%.obj}.shape" 2>/dev/null; then
    extra=(--expect-tls --input "$(native_path "$START")" --input "$(native_path "$obj")")
  fi
  "$PY" "$(native_path "$REPO/bench/fixtures/native_pe/check_pe.py")" "$(native_path "$image")" --table "$(native_path "$TABLE")" \
    --imports "$(sed -n 's/^LINKED .* imports \([0-9]*\) dlls .*/\1/p' "$image.link.log" | tr -d '\r')" ${extra[@]+"${extra[@]}"}
}
# same_run PREFIX REFERENCE: the run recorded at PREFIX has the reference's stdout, line ends aside, and status.
same_run() {
  [ "$(tr -d '\r' <"$1.out" | cksum)" = "$(tr -d '\r' <"$2.out" | cksum)" ] && [ "$(cat "$1.status")" = "$(cat "$2.status")" ]
}
# crt_link OUT OBJ...: the objects by clang with the C runtime, where the platform's libraries are at hand.
crt_link() {
  local out=$1 obj
  shift
  local -a inputs=()
  for obj in "$@"; do
    inputs+=("$(native_path "$obj")")
  done
  "$clang_tool" --target=x86_64-pc-windows-msvc "${inputs[@]}" -o "$(native_path "$out")" >"$out.link.log" 2>&1
}

echo "== 4. each object links through the PE executable linker into an image that passes inspection"
: >"$WORK/measured.link"
linked=0
while IFS="$(printf '\t')" read -r base state reason; do
  if [ "$state" = object ] && [ "$have_link" -eq 1 ]; then
    if link_image "$LINKER" "$WORK/x/$base.exe" "$WORK/x/$base.obj" "$RT"; then
      if inspect_image "$WORK/x/$base.exe" "$WORK/x/$base.obj" >"$WORK/x/$base.check" 2>&1; then
        linked=$((linked + 1))
        state=linked
      else
        fail "$base: the image does not pass inspection: $(grep -m 1 -e '^decisive: ' -e 'CHECK NOT RUN' "$WORK/x/$base.check" | sed -e 's/^decisive: //')"
        state=broken
      fi
    elif [ -n "$(link_refusal "$WORK/x/$base.exe.link.log")" ] && [ ! -e "$WORK/x/$base.exe" ]; then
      state=unlinked
      reason=$(link_refusal "$WORK/x/$base.exe.link.log")
    else
      cat "$WORK/x/$base.exe.link.log"
      fail "$base: the link neither wrote an image nor refused by name"
      state=broken
    fi
  fi
  printf '%s\t%s\t%s\n' "$base" "$state" "$reason" >>"$WORK/measured.link"
done <"$WORK/measured"
mv "$WORK/measured.link" "$WORK/measured"
echo "linked $linked images, $(grep -c "$(printf '\tunlinked\t')" "$WORK/measured") refused by the linker"

crt_limited=0
if [ "$runs" -eq 1 ]; then
  echo "== 5. each image runs equal to the hosted twin: through the PE executable linker, and linked by clang with the C runtime"
  printf 'int main(void) { return 0; }\n' >"$WORK/crt_probe.c"
  if ! "$clang_tool" -c --target=x86_64-pc-windows-msvc -O2 -DRT_CRT -o "$(native_path "$RTCRT")" "$(native_path "$WFIX/rt_win64.c")" >"$RTCRT.clang" 2>&1; then
    cat "$RTCRT.clang"
    fail "the stand-in runtime does not compile for the C runtime"
    crt_limited=1
  elif ! "$clang_tool" -c --target=x86_64-pc-windows-msvc -o "$(native_path "$WORK/crt_probe.obj")" "$(native_path "$WORK/crt_probe.c")" >"$WORK/crt_probe.log" 2>&1 \
      || ! crt_link "$WORK/crt_probe.exe" "$WORK/crt_probe.obj"; then
    host_limited "clang does not link with the C runtime here ($(tail -n 1 "$WORK/crt_probe.exe.link.log" 2>/dev/null | tr -d '\r' | cut -c 1-160)); run-equal-crt rows are not measured, and run-equal rows are held to the PE executable linker's image alone"
    crt_limited=1
  fi
  : >"$WORK/measured.run"
  while IFS="$(printf '\t')" read -r base state reason; do
    if [ "$state" != linked ]; then
      printf '%s\t%s\t%s\n' "$base" "$state" "$reason" >>"$WORK/measured.run"
      continue
    fi
    state=differs
    twin=$(twin_of "$base")
    pe_equal=0
    crt_equal=0
    if [ -z "$twin" ]; then
      fail "$base.ir has no equivalent hosted program"
    elif ! "$IYI" build "$(native_path "$twin")" -o "$(native_path "$WORK/x/$base.hosted$EXE")" >"$WORK/x/$base.hosted.log" 2>&1; then
      tail -n 5 "$WORK/x/$base.hosted.log"
      fail "$base: the hosted twin does not build"
    elif ! run_program "$WORK/x/$base.hosted$EXE" "$WORK/x/$base.hosted"; then
      fail "$base: the hosted twin did not run to its end"
    else
      if run_program "$WORK/x/$base.exe" "$WORK/x/$base.pe" && same_run "$WORK/x/$base.pe" "$WORK/x/$base.hosted"; then
        pe_equal=1
      fi
      if [ "$crt_limited" -eq 0 ]; then
        if crt_link "$WORK/x/$base.crt.exe" "$WORK/x/$base.obj" "$RTCRT" && run_program "$WORK/x/$base.crt.exe" "$WORK/x/$base.crt" \
            && same_run "$WORK/x/$base.crt" "$WORK/x/$base.hosted"; then
          crt_equal=1
        else
          echo "$base: with the C runtime, status $(cat "$WORK/x/$base.crt.status" 2>/dev/null), hosted status $(cat "$WORK/x/$base.hosted.status")"
          tail -n 2 "$WORK/x/$base.crt.exe.link.log" 2>/dev/null
          diff <(tr -d '\r' <"$WORK/x/$base.crt.out" 2>/dev/null) <(tr -d '\r' <"$WORK/x/$base.hosted.out") | head -n 6
        fi
      fi
      if [ "$pe_equal" -eq 1 ] && { [ "$crt_equal" -eq 1 ] || [ "$crt_limited" -eq 1 ]; }; then
        state=run-equal
      elif [ "$crt_equal" -eq 1 ]; then
        state=run-equal-crt
      else
        echo "$base: through the PE executable linker, status $(cat "$WORK/x/$base.pe.status" 2>/dev/null), hosted status $(cat "$WORK/x/$base.hosted.status")"
        diff <(tr -d '\r' <"$WORK/x/$base.pe.out" 2>/dev/null) <(tr -d '\r' <"$WORK/x/$base.hosted.out") | head -n 6
        fail "$base: the program does not run equal to the hosted twin"
      fi
      # The reference allocator must agree: a second object, the link that ran equal, the same run.
      if [ "$state" != differs ]; then
        if IYI_NATIVE_REGALLOC=pin "$DRV" obj "$(native_path "$WORK/x/$base.ir")" "$(native_path "$WORK/x/$base.pin.obj")" >"$WORK/x/$base.pin.log" 2>&1 \
            && { if [ "$pe_equal" -eq 1 ]; then link_image "$LINKER" "$WORK/x/$base.pin.exe" "$WORK/x/$base.pin.obj" "$RT"; else crt_link "$WORK/x/$base.pin.exe" "$WORK/x/$base.pin.obj" "$RTCRT"; fi; } \
            && run_program "$WORK/x/$base.pin.exe" "$WORK/x/$base.pin" && same_run "$WORK/x/$base.pin" "$WORK/x/$base.hosted"; then
          :
        else
          state=differs
          fail "$base: the program does not run equal under IYI_NATIVE_REGALLOC=pin"
        fi
      fi
    fi
    printf '%s\t%s\t\n' "$base" "$state" >>"$WORK/measured.run"
  done <"$WORK/measured"
  mv "$WORK/measured.run" "$WORK/measured"
  echo "run-equal: $(grep -c "$(printf '\trun-equal\t')" "$WORK/measured") through both links, $(grep -c "$(printf '\trun-equal-crt\t')" "$WORK/measured") with the C runtime only"
else
  host_limited "the run-equal comparison of each fixture needs Windows x86_64; its floor row is checked against a linked image only"
fi

echo "== 6. the floor: each fixture is at its row"
"$PY" - "$(native_path "$WORK/measured")" "$(native_path "$FLOOR")" "$RAISE" "$runs" "$crt_limited" "$have_link" <<'PY'
import sys
from pathlib import Path

measured_path, floor_path, raising, runs = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3] == "1", sys.argv[4] == "1"
crt_limited, have_link = sys.argv[5] == "1", sys.argv[6] == "1"
rank = {"refused": 0, "unlinked": 1, "run-equal-crt": 2, "run-equal": 3}
measured = {}
for line in measured_path.read_text(encoding="utf-8").splitlines():
    name, state, reason = line.split("\t")
    measured[name] = (state, reason)
floor = {}
if floor_path.exists():
    for line in floor_path.read_text(encoding="utf-8").splitlines():
        if line.startswith("#") or not line.strip():
            continue
        parts = line.split(" ", 2)
        floor[parts[0]] = (parts[1] if len(parts) > 1 else "", parts[2] if len(parts) > 2 else "")
bad = 0
rows = {}
for name in sorted(set(measured) | set(floor)):
    if name not in measured:
        print(f"  STALE ROW: {name} is in the floor and is not a fixture")
        bad += 1
        continue
    state, reason = measured[name]
    row = floor.get(name)
    rows[name] = row
    if state in ("differs", "broken"):
        print(f"  NOT EQUAL: {name} is an object whose program does not run equal, whose image does not hold, or neither an object nor a refusal")
        bad += 1
        continue
    if state in ("object", "linked"):
        # This host cannot run the program (or, with no start code, link it): the row must say it runs.
        if row is None:
            print(f"  NO FLOOR: {name} has no floor row")
            bad += 1
        elif row[0] in ("refused", "unlinked"):
            print(f"  RAISE THE FLOOR: {name} is {'an object' if state == 'object' else 'a linked image'} and its row says {row[0]}; raise it on Windows x86_64")
            bad += 1
        continue
    if row is None:
        print(f"  NO FLOOR: {name} is {state} and has no floor row (NATIVE_WIN64_CODEGEN_RAISE=1)")
        rows[name] = (state, reason)
        bad += 0 if raising else 1
    elif row[0] not in rank:
        print(f"  BAD ROW: {name} has the state {row[0]!r}")
        bad += 1
    elif crt_limited and state == "run-equal" and row[0] == "run-equal-crt":
        # The C runtime's link is not measured here, so the image of the PE linker alone stands for the row.
        rows[name] = row
    elif rank[state] < rank[row[0]]:
        print(f"  BELOW FLOOR: {name} is {state}, floor {row[0]}")
        bad += 1
    elif rank[state] > rank[row[0]]:
        print(f"  RAISE THE FLOOR: {name} is {state}, floor {row[0]} (NATIVE_WIN64_CODEGEN_RAISE=1)")
        rows[name] = (state, reason)
        bad += 0 if raising else 1
    elif state in ("refused", "unlinked") and reason != row[1]:
        print(f"  REASON CHANGED: {name} is {state} with {reason!r}; its row says {row[1]!r} (NATIVE_WIN64_CODEGEN_RAISE=1)")
        rows[name] = (state, reason)
        bad += 0 if raising else 1
if raising and runs and not crt_limited:
    out = ["# The native_cg fixtures on x86_64 Windows, exact: <fixture> <state> [<refusal>]. The states, low to high:",
           "# refused (with the refusal the driver prints), unlinked (an object the PE executable linker refuses, with",
           "# what it says), run-equal-crt (equal to the hosted twin linked by clang with the C runtime) and run-equal",
           "# (equal through the PE executable linker with the native start code too).",
           "# A state may only rise. Raise with NATIVE_WIN64_CODEGEN_RAISE=1 bash bench/native_win64_codegen_exercise.sh"]
    for name in sorted(rows):
        if rows[name] is None:
            continue
        state, reason = rows[name]
        out.append(f"{name} {state}" + (f" {reason}" if reason else ""))
    floor_path.write_text("\n".join(out) + "\n", encoding="utf-8", newline="\n")
    print(f"  floor written: {len(rows)} rows")
counts = {}
for state, _ in measured.values():
    counts[state] = counts.get(state, 0) + 1
print("  " + ", ".join(f"{counts[s]} {s}" for s in sorted(counts)))
sys.exit(1 if bad else 0)
PY
[ "$?" -eq 0 ] || fail "the fixtures are not at their floor rows"

# build_reference NAME: NAME_twin.c, and NAME_c.c when the fixture has a C half, by clang with the C runtime: the
# program whose lines the native build of NAME.ir must print. Leaves $WORK/t/NAME_c.obj for the native links.
build_reference() {
  local name=$1
  local -a objs=()
  mkdir -p "$WORK/t"
  c_object "$WFIX/${name}_twin.c" "$WORK/t/${name}_twin.obj" || { cat "$WORK/t/${name}_twin.obj.clang"; return 1; }
  objs+=("$WORK/t/${name}_twin.obj")
  if [ -f "$WFIX/${name}_c.c" ]; then
    c_object "$WFIX/${name}_c.c" "$WORK/t/${name}_c.obj" || { cat "$WORK/t/${name}_c.obj.clang"; return 1; }
    objs+=("$WORK/t/${name}_c.obj")
  fi
  if [ "$crt_limited" -eq 0 ]; then
    crt_link "$WORK/t/${name}_twin.exe" "${objs[@]}" "$RTCRT" || { cat "$WORK/t/${name}_twin.exe.link.log"; return 1; }
  else
    link_image "$LINKER" "$WORK/t/${name}_twin.exe" "${objs[@]}" "$RT" || { cat "$WORK/t/${name}_twin.exe.link.log"; return 1; }
  fi
  run_program "$WORK/t/${name}_twin.exe" "$WORK/t/${name}_twin"
}
# check_twin DRV NAME [crt]: NAME.ir, compiled by DRV and linked through the PE executable linker (or, with `crt`,
# by clang with the C runtime) with the fixture's C half, prints what the reference printed. Returns 0 for a
# match, 1 for a mismatch and 124 when it could not be measured.
check_twin() {
  local drv=$1 name=$2 how=${3:-pe} tag
  tag="$name.$how.${IYI_NATIVE_REGALLOC:-linear}"
  local -a objs=("$WORK/t/$tag.obj")
  [ -f "$WORK/t/${name}_twin.out" ] || return 124
  rm -f "$WORK/t/$tag.obj" "$WORK/t/$tag.exe"
  if ! "$drv" obj "$(native_path "$WFIX/$name.ir")" "$(native_path "$WORK/t/$tag.obj")" >"$WORK/t/$tag.log" 2>&1 || [ ! -s "$WORK/t/$tag.obj" ]; then
    cat "$WORK/t/$tag.log"
    return 124
  fi
  [ ! -f "$WORK/t/${name}_c.obj" ] || objs+=("$WORK/t/${name}_c.obj")
  if [ "$how" = crt ]; then
    crt_link "$WORK/t/$tag.exe" "${objs[@]}" "$RTCRT" || { cat "$WORK/t/$tag.exe.link.log"; return 124; }
  else
    link_image "$LINKER" "$WORK/t/$tag.exe" "${objs[@]}" "$RT" || { cat "$WORK/t/$tag.exe.link.log"; return 124; }
  fi
  run_program "$WORK/t/$tag.exe" "$WORK/t/$tag"
  [ "$?" -ne 2 ] || return 124
  printf '%s status %s, reference status %s\n' "$name" "$(cat "$WORK/t/$tag.status")" "$(cat "$WORK/t/${name}_twin.status")"
  diff <(tr -d '\r' <"$WORK/t/$tag.out") <(tr -d '\r' <"$WORK/t/${name}_twin.out") | head -n 8
  same_run "$WORK/t/$tag" "$WORK/t/${name}_twin"
}
check_abi() { check_twin "$1" win64_abi; }
check_indirect() { check_twin "$1" win64_indirect; }
check_frames() { check_twin "$1" win64_frames; }
check_teb() { check_twin "$1" win64_teb; }
# check_asm_clobber DRV: x86_asm_clobber, whose template writes rbx and r12..r15 under the caller's live values,
# runs equal to its hosted twin (Windows only).
check_asm_clobber() { check_fixture "$1" x86_asm_clobber; }
# check_fixture DRV BASE: the fixture, compiled by DRV and linked through the PE executable linker, runs equal to
# the hosted twin of step 5.
check_fixture() {
  local drv=$1 base=$2
  [ -f "$WORK/x/$base.hosted.out" ] && [ -f "$WORK/x/$base.hosted.status" ] || return 124
  rm -f "$WORK/m.$base.obj" "$WORK/m.$base.exe"
  if ! "$drv" obj "$(native_path "$WORK/x/$base.ir")" "$(native_path "$WORK/m.$base.obj")" >"$WORK/m.$base.log" 2>&1 || [ ! -s "$WORK/m.$base.obj" ]; then
    cat "$WORK/m.$base.log"
    return 124
  fi
  link_image "$LINKER" "$WORK/m.$base.exe" "$WORK/m.$base.obj" "$RT" || { cat "$WORK/m.$base.exe.link.log"; return 124; }
  run_program "$WORK/m.$base.exe" "$WORK/m.$base"
  [ "$?" -ne 2 ] || return 124
  printf '%s status %s, hosted status %s\n' "$base" "$(cat "$WORK/m.$base.status")" "$(cat "$WORK/x/$base.hosted.status")"
  diff <(tr -d '\r' <"$WORK/m.$base.out") <(tr -d '\r' <"$WORK/x/$base.hosted.out") | head -n 8
  same_run "$WORK/m.$base" "$WORK/x/$base.hosted"
}
# check_shape DRV NAME...: each fixture, compiled by DRV, reads back as check_obj.py requires. The object's own
# bytes are the evidence, so this detector measures on every host. Returns 1 for an object that does not hold.
check_shape() {
  local drv=$1 name ir
  shift
  for name in "$@"; do
    ir="$WORK/x/$name.ir"
    rm -f "$WORK/s.$name.obj"
    if ! "$drv" obj "$(native_path "$ir")" "$(native_path "$WORK/s.$name.obj")" >"$WORK/s.$name.log" 2>&1 || [ ! -s "$WORK/s.$name.obj" ]; then
      cat "$WORK/s.$name.log"
      return 124
    fi
    inspect_object "$WORK/s.$name.obj" "$ir" >"$WORK/s.$name.shape" 2>&1
    case $? in
      0) ;;
      1)
        printf '%s: %s\n' "$name" "$(grep -m 1 '^decisive: ' "$WORK/s.$name.shape" | sed -e 's/^decisive: //')"
        return 1
        ;;
      *)
        cat "$WORK/s.$name.shape"
        return 124
        ;;
    esac
  done
  return 0
}
# check_tls_shape DRV: every thread-local access of tls_two reads _tls_index beside its offset, and there is one.
check_tls_shape() {
  local drv=$1
  rm -f "$WORK/s.tls_two.obj"
  if ! "$drv" obj "$(native_path "$WORK/x/tls_two.ir")" "$(native_path "$WORK/s.tls_two.obj")" >"$WORK/s.tls_two.log" 2>&1 || [ ! -s "$WORK/s.tls_two.obj" ]; then
    cat "$WORK/s.tls_two.log"
    return 124
  fi
  inspect_object "$WORK/s.tls_two.obj" "$WORK/x/tls_two.ir" --tls >"$WORK/s.tls_two.shape" 2>&1
  case $? in
    0) return 0 ;;
    1)
      printf 'tls_two: %s\n' "$(grep -m 1 '^decisive: ' "$WORK/s.tls_two.shape" | sed -e 's/^decisive: //')"
      return 1
      ;;
  esac
  cat "$WORK/s.tls_two.shape"
  return 124
}
# check_probe DRV: a frame of a page or more is entered through __chkstk: frame64k's object says so, and on
# Windows its program, whose first store is 64 KiB below the stack pointer it was entered with, runs equal.
check_probe() {
  check_shape "$1" frame64k || return $?
  [ "$runs" -eq 1 ] || return 0
  check_fixture "$1" frame64k
}
# check_unwind DRV: the unwind probe. On Windows the system's unwinder walks its frames: in the image the PE
# executable linker writes, RtlCaptureStackBackTrace finds the return addresses the frame-pointer chain holds, and
# linked with the C runtime, RtlVirtualUnwind restores every callee-saved register on the way out and an
# exception passes through to its handler. And on every host its object reads back as the frames it has: where
# the program cannot run, that reading is the detector.
check_unwind() {
  local drv=$1 tag="win64_unwind.${IYI_NATIVE_REGALLOC:-linear}"
  if [ "$runs" -eq 1 ]; then
    unwind_runs "$drv" "$tag" || return $?
  fi
  check_shape "$drv" win64_unwind
}
unwind_runs() {
  local drv=$1 tag=$2
  [ -f "$WORK/t/win64_unwind_c.obj" ] || return 124
  rm -f "$WORK/t/$tag.obj"
  if ! "$drv" obj "$(native_path "$WORK/x/win64_unwind.ir")" "$(native_path "$WORK/t/$tag.obj")" >"$WORK/t/$tag.log" 2>&1 || [ ! -s "$WORK/t/$tag.obj" ]; then
    cat "$WORK/t/$tag.log"
    return 124
  fi
  link_image "$LINKER" "$WORK/t/$tag.exe" "$WORK/t/$tag.obj" "$WORK/t/win64_unwind_c.obj" "$RT" || { cat "$WORK/t/$tag.exe.link.log"; return 124; }
  run_program "$WORK/t/$tag.exe" "$WORK/t/$tag"
  [ "$?" -ne 2 ] || return 124
  if [ "$(tr -d '\r' <"$WORK/t/$tag.out")" != "$(head -n 2 "$WFIX/win64_unwind.expected")" ] || [ "$(cat "$WORK/t/$tag.status")" != 0 ]; then
    echo "in the PE executable linker's image, status $(cat "$WORK/t/$tag.status"):"
    diff <(tr -d '\r' <"$WORK/t/$tag.out") <(head -n 2 "$WFIX/win64_unwind.expected") | head -n 6
    return 1
  fi
  [ "$crt_limited" -eq 0 ] || return 0
  crt_link "$WORK/t/$tag.full.exe" "$WORK/t/$tag.obj" "$WORK/t/win64_unwind_full.obj" "$RTCRT" || { cat "$WORK/t/$tag.full.exe.link.log"; return 124; }
  run_program "$WORK/t/$tag.full.exe" "$WORK/t/$tag.full"
  [ "$?" -ne 2 ] || return 124
  if [ "$(tr -d '\r' <"$WORK/t/$tag.full.out")" != "$(cat "$WFIX/win64_unwind.expected")" ] || [ "$(cat "$WORK/t/$tag.full.status")" != 0 ]; then
    echo "linked with the C runtime, status $(cat "$WORK/t/$tag.full.status"):"
    diff <(tr -d '\r' <"$WORK/t/$tag.full.out") "$WFIX/win64_unwind.expected" | head -n 6
    return 1
  fi
  return 0
}

if [ "$runs" -eq 1 ]; then
  echo "== 7. Win64 conformance and indirect calls against clang-compiled C, in both directions, and the frame, naked and thread-environment-block fixtures against their C twins"
  for name in win64_abi win64_indirect win64_frames win64_naked win64_teb; do
    if ! build_reference "$name"; then
      fail "the C reference of $name does not build and run"
      continue
    fi
    for allocator in linear pin; do
      for how in pe crt; do
        [ "$how" = pe ] || [ "$crt_limited" -eq 0 ] || continue
        if IYI_NATIVE_REGALLOC=$allocator check_twin "$DRV" "$name" "$how" >"$WORK/$name.$how.$allocator.log" 2>&1; then
          echo "$name under $allocator, $([ "$how" = pe ] && echo "through the PE executable linker" || echo "linked with the C runtime"): $(wc -l <"$WORK/t/${name}_twin.out" | tr -d ' ') lines equal to the C reference"
        else
          cat "$WORK/$name.$how.$allocator.log"
          fail "the fixture $name under $allocator ($how)"
        fi
      done
    done
  done

  echo "== 8. the system's unwinder walks the native frames: the back trace, the registers a virtual unwind restores, an exception"
  if ! c_object "$WFIX/win64_unwind_c.c" "$WORK/t/win64_unwind_c.obj"; then
    cat "$WORK/t/win64_unwind_c.obj.clang"
    fail "the unwind probe's C half does not compile"
  elif [ "$crt_limited" -eq 0 ] && ! "$clang_tool" -c --target=x86_64-pc-windows-msvc -O2 -DUNWIND_FULL -o "$(native_path "$WORK/t/win64_unwind_full.obj")" \
      "$(native_path "$WFIX/win64_unwind_c.c")" >"$WORK/t/win64_unwind_full.obj.clang" 2>&1; then
    cat "$WORK/t/win64_unwind_full.obj.clang"
    fail "the unwind probe's C half does not compile with <windows.h>"
  else
    for allocator in linear pin; do
      if IYI_NATIVE_REGALLOC=$allocator check_unwind "$DRV" >"$WORK/unwind.$allocator.log" 2>&1; then
        echo "under $allocator: $(tr -d '\r' <"$WORK/t/win64_unwind.$allocator$([ "$crt_limited" -eq 0 ] && echo .full).out" | sed -n -e 1p -e 3,4p -e 6p | tr '\n' ';')"
      else
        cat "$WORK/unwind.$allocator.log"
        fail "the unwind probe under $allocator"
      fi
    done
  fi

  echo "== 9. differential run: generated programs print what the Python reference computed"
  SEEDS="1 2 3 5 8 13 21 34 55 89 144 233 377 610 987 1597 2584 4181 6765 10946 17711 28657 46368 75025"
  generated=0
  for seed in $SEEDS; do
    if ! "$PY" "$(native_path "$REPO/bench/native_amd64_gen.py")" "$seed" "$(native_path "$WORK/g$seed.linux.ir")" "$(native_path "$WORK/g$seed.expected")"; then
      fail "seed $seed: the generator failed"
      continue
    fi
    retarget "$WORK/g$seed.linux.ir" "$WORK/g$seed.ir"
    for allocator in linear pin; do
      if IYI_NATIVE_REGALLOC=$allocator "$DRV" obj "$(native_path "$WORK/g$seed.ir")" "$(native_path "$WORK/g$seed.obj")" >"$WORK/g$seed.log" 2>&1 \
          && link_image "$LINKER" "$WORK/g$seed.exe" "$WORK/g$seed.obj" "$RT" \
          && run_program "$WORK/g$seed.exe" "$WORK/g$seed" \
          && { tr -d '\r' <"$WORK/g$seed.out"; echo "status $(cat "$WORK/g$seed.status")"; } >"$WORK/g$seed.got" \
          && tr -d '\r' <"$WORK/g$seed.expected" >"$WORK/g$seed.want" && cmp -s "$WORK/g$seed.got" "$WORK/g$seed.want"; then
        generated=$((generated + 1))
      else
        cat "$WORK/g$seed.log" "$WORK/g$seed.exe.link.log" 2>/dev/null
        diff "$WORK/g$seed.got" "$WORK/g$seed.want" 2>/dev/null | head -n 6
        fail "seed $seed under $allocator: the program does not print what the reference computed"
      fi
    done
  done
  echo "$generated generated runs equal to the reference (24 seeds, two allocators)"
  [ "$generated" -eq 48 ] || fail "not every generated program ran equal"
else
  host_limited "the Win64 conformance fixture, the frame fixture, the unwind probe's run and the differential run need Windows x86_64"
fi

# A detector returns 0 for a match, 1 for a real mismatch and 124 for an invalid setup. prove_mutation's sixth
# argument says where the detector measures: `run` for one that runs an x86_64 Windows program, which every other
# host reports as host-limited, and `any` for one that reads the object, which measures everywhere.
mutation_total=0
mutation_caught=0
mutation_limited=0
prove_mutation() {
  local name=$1 file="$REPO/$2" old=$3 new=$4 check=$5 where=${6:-run}
  local backup mut patch_status check_status
  mutation_total=$((mutation_total + 1))
  if [ "$where" = run ] && [ "$runs" -ne 1 ]; then
    host_limited "mutation $name: its detector runs an x86_64 Windows program"
    mutation_limited=$((mutation_limited + 1))
    return 0
  fi
  "$check" "$DRV" >"$WORK/mutation-baseline.log" 2>&1
  check_status=$?
  if [ "$check_status" -ne 0 ]; then
    cat "$WORK/mutation-baseline.log"
    fail "mutation $name: INVALID pristine detector (status $check_status)"
    return 1
  fi
  backup="$WORK/backup.$mutation_total.$RANDOM"
  if ! cp "$file" "$backup"; then
    fail "mutation $name: cannot back up $file"
    return 1
  fi
  RESTORE_FILE=$file
  RESTORE_BACKUP=$backup
  "$PY" - "$(native_path "$file")" "$old" "$new" <<'PY'
import sys
from pathlib import Path
path = Path(sys.argv[1])
old, new = (value.encode("utf-8") for value in sys.argv[2:])
data = path.read_bytes()
count = data.count(old)
if count != 1:
    print(f"mutation text must occur exactly once, found {count}", file=sys.stderr)
    sys.exit(3)
if old == new:
    print("PATCH CHANGED NOTHING", file=sys.stderr)
    sys.exit(4)
path.write_bytes(data.replace(old, new, 1))
PY
  patch_status=$?
  mut="$WORK/mutant.$mutation_total.$RANDOM$EXE"
  if [ "$patch_status" -ne 0 ]; then
    fail "mutation $name: INVALID patch (status $patch_status)"
  elif ! build_tool "$mut" native_cg; then
    tail -n 20 "$WORK/build.$(basename "$mut").log"
    fail "mutation $name: INVALID mutant native_cg build"
  else
    "$check" "$mut" >"$WORK/mutation-check.log" 2>&1
    check_status=$?
    case "$check_status" in
      0) fail "mutation $name: NOT caught" ;;
      1)
        mutation_caught=$((mutation_caught + 1))
        echo "caught: $name"
        sed -e 's/^/    /' "$WORK/mutation-check.log" | head -n 6
        ;;
      *)
        cat "$WORK/mutation-check.log"
        fail "mutation $name: INVALID detector setup (status $check_status)"
        ;;
    esac
  fi
  if ! cp "$RESTORE_BACKUP" "$RESTORE_FILE"; then
    echo "could not restore $RESTORE_FILE; backup kept at $RESTORE_BACKUP" >&2
    exit 1
  fi
  RESTORE_FILE=""
  RESTORE_BACKUP=""
}

echo "== 10. mutations are each caught"
ISEL=src/compiler/native/amd64/isel.iyi
ABI=src/compiler/native/amd64/abi.iyi
FRAME=src/compiler/native/amd64/win64.iyi
ENCODE=src/compiler/native/amd64/encode_fn.iyi
DRIVER=src/compiler/native/driver.iyi
prove_mutation "shadow space: a call reserves no bytes above the callee's return address" "$ABI" \
  '  stack = win64_shadow_bytes if stack < win64_shadow_bytes # win64-shadow-space' \
  '  stack = stack - win64_shadow_bytes # win64-shadow-space' \
  check_abi
prove_mutation "stack arguments: the fifth argument is at the area's start, as if no shadow space lay under it" "$ABI" \
  '    off = 8_i64 * i.to_i64 # win64-stack-slot' \
  '    off = 8_i64 * i.to_i64 - 32_i64 # win64-stack-slot' \
  check_abi
prove_mutation "positional slots: a floating-point argument takes the xmm register after its slot's" "$ABI" \
  '        args << [LeafLoc.new(1, desc.fp_args[i], -1_i64, t.bits, true, t)] # win64-positional-xmm' \
  '        args << [LeafLoc.new(1, desc.fp_args[(i + 1) % 4], -1_i64, t.bits, true, t)] # win64-positional-xmm' \
  check_abi
prove_mutation "aggregates: a struct of 16 bytes is passed by value, in its slot" "$ABI" \
  '(aggregate?(t) && !win64_by_value(layout.alloc_size(t))) # win64-by-reference' \
  '(aggregate?(t) && layout.alloc_size(t) > 16_i64) # win64-by-reference' \
  check_abi
prove_mutation "hidden result pointer: a function with an sret parameter does not return the pointer in rax" "$ISEL" \
  '      move(phys(@desc.integer_results[0]), vop(@sret_vreg), false)' \
  '      move(phys(@desc.integer_results[0]), vop(const_gpr(0_i64)), false)' \
  check_abi
prove_mutation "callee-saved xmm: a written xmm6..xmm15 is not saved" "$FRAME" \
  '    f.callee_saved << reg if written.includes?(reg) && !f.callee_saved.includes?(reg) # win64-written-saved' \
  '    f.callee_saved << reg if false && written.includes?(reg) && !f.callee_saved.includes?(reg) # win64-written-saved' \
  check_abi
prove_mutation "callee-saved registers: a general register an asm template writes is not saved, so x86_asm_clobber's caller loses rbx" "$FRAME" \
  '  pool = regs_of(fn).callee_gprs.to_a + regs_of(fn).callee_fprs.to_a' \
  '  pool = regs_of(fn).callee_fprs.to_a' \
  check_asm_clobber
prove_mutation "callee-saved xmm: the save writes 8 bytes of the register, not 16" "$ENCODE" \
  '        put(with_mem(movaps_store(reg(inst.uses[0]), 0), mem_base(rsp, inst.imm))) # xmm-save-128' \
  '        put(with_mem(sse_store(true, reg(inst.uses[0]), 0), mem_base(rsp, inst.imm))) # xmm-save-128' \
  check_abi
prove_mutation "callee-saved xmm: the save slots are 8 bytes apart" "$FRAME" \
  '  offset = offset + 16_i64 * fprs.size.to_i64 # win64-xmm-slot' \
  '  offset = offset + 8_i64 * fprs.size.to_i64 # win64-xmm-slot' \
  check_abi
prove_mutation "callee-saved registers: rdi and rsi are volatile, as under System V" "$ABI" \
  '  return [rbx, rbp, rdi, rsi, r12, r13, r14, r15, xmm(6), xmm(7), xmm(8), xmm(9), xmm(10), xmm(11), xmm(12), xmm(13), xmm(14), xmm(15)]
end

pub def sysv_caller_saved : Array(Int32)
  return [rax, rcx, rdx, rsi, rdi, r8, r9, r10, r11, xmm(0), xmm(1), xmm(2), xmm(3), xmm(4), xmm(5), xmm(6), xmm(7), xmm(8), xmm(9), xmm(10), xmm(11), xmm(12), xmm(13), xmm(14), xmm(15)]
end

pub def win64_caller_saved : Array(Int32)
  return [rax, rcx, rdx, r8, r9, r10, r11, xmm(0), xmm(1), xmm(2), xmm(3), xmm(4), xmm(5)]' \
  '  return [rbx, rbp, r12, r13, r14, r15, xmm(6), xmm(7), xmm(8), xmm(9), xmm(10), xmm(11), xmm(12), xmm(13), xmm(14), xmm(15)]
end

pub def sysv_caller_saved : Array(Int32)
  return [rax, rcx, rdx, rsi, rdi, r8, r9, r10, r11, xmm(0), xmm(1), xmm(2), xmm(3), xmm(4), xmm(5), xmm(6), xmm(7), xmm(8), xmm(9), xmm(10), xmm(11), xmm(12), xmm(13), xmm(14), xmm(15)]
end

pub def win64_caller_saved : Array(Int32)
  return [rax, rcx, rdx, rsi, rdi, r8, r9, r10, r11, xmm(0), xmm(1), xmm(2), xmm(3), xmm(4), xmm(5)]' \
  check_abi
prove_mutation "variadic call: a floating-point register argument is not copied into its slot's integer register" "$ISEL" \
  '            if variadic && !iyi && win64? && loc.kind == 1' \
  '            if false && variadic && !iyi && win64? && loc.kind == 1' \
  check_abi
prove_mutation "byval: the callee is given the caller's object, not a copy" "$ISEL" \
  '        if (iyi || win64?) && byval[0][k] > 0_i64' \
  '        if iyi && byval[0][k] > 0_i64' \
  check_abi
prove_mutation "frame: an odd number of pushes leaves the stack 8 bytes off at every call" "$FRAME" \
  '  f.frame_size = f.frame_size + 8_i64 if gprs.size % 2 == 1 # win64-frame-parity' \
  '  f.frame_size = f.frame_size + 8_i64 if false # win64-frame-parity' \
  check_unwind any
prove_mutation "frame: a function with no record and an even number of pushes leaves the stack 8 bytes off at its calls" "$FRAME" \
  '    f.frame_size = f.frame_size + 8_i64 if aligned && gprs.size % 2 == 0 # win64-recordless-parity' \
  '    f.frame_size = f.frame_size + 8_i64 if false # win64-recordless-parity' \
  check_abi
prove_mutation "frame: a frame of a page or more is entered without __chkstk" "$FRAME" \
  '  if f.frame_size >= win64_probe_bytes # win64-chkstk' \
  '  if false # win64-chkstk' \
  check_probe any
prove_mutation "unwind data: a pushed register has no unwind code" "$FRAME" \
  '      groups << unwind_code(at, uwop_push_nonvol, inst.uses[0].reg, 0_i64, 0) # unwind-push-code' \
  '      probed = 0_i64 # unwind-push-code' \
  check_unwind any
prove_mutation "unwind data: the allocation's code states 16 bytes less than the prologue takes" "$FRAME" \
  '      groups << alloc_code(at, -inst.imm) # unwind-alloc-code' \
  '      groups << alloc_code(at, -inst.imm - 16_i64) # unwind-alloc-code' \
  check_unwind any
prove_mutation "unwind data: a saved xmm register has no unwind code" "$FRAME" \
  '      groups << unwind_code(at, uwop_save_xmm128, hw(inst.uses[0].reg), slot, 2) # unwind-xmm-code' \
  '      probed = 0_i64 # unwind-xmm-code' \
  check_unwind any
prove_mutation "function table: a row ends 16 bytes after its function begins" "$DRIVER" \
  '      pdata.reloc(RelocKind::CoffAddr32Nb, row[0], row[2]) # pdata-end-address' \
  '      pdata.reloc(RelocKind::CoffAddr32Nb, row[0], row[1] + 16_i64) # pdata-end-address' \
  check_unwind any
prove_mutation "indirect call: the call goes through rcx, which the argument setup has loaded with the first argument" "$ISEL" \
  '      m.uses << vop(target) # indirect-call-target' \
  '      m.uses << phys(@desc.integer_args[0]) # indirect-call-target' \
  check_indirect
prove_mutation "internal convention: a call of scalars through a pointer takes the internal walk, and a proc that holds a C function hands it its fifth argument in the shadow space" "$ISEL" \
  '    if win64? && types.all? { |t| (t.int? && t.bits <= 64) || t.pointer? || t.float? } # win64-internal-is-c' \
  '    if false && win64? && types.all? { |t| (t.int? && t.bits <= 64) || t.pointer? || t.float? } # win64-internal-is-c' \
  check_indirect
prove_mutation "unwind data: an allocation over 512 KiB is stated in two slots, as its size over 8 in 16 bits" "$FRAME" \
  '  if size <= 524280_i64' \
  '  if size <= 99999999_i64' \
  check_unwind any
prove_mutation "unwind data: an xmm save past what a code reaches is written, with its offset wrapped" "$FRAME" \
  '      if slot > 65535_i64 # unwind-xmm-reach' \
  '      if false # unwind-xmm-reach' \
  check_far_save any
prove_mutation "thread-locals: the image's index is scaled by 4, not by the 8 bytes of a block's address" "$ISEL" \
  'tied_imm(XOp::ShlImm, index, 3_i64)' \
  'tied_imm(XOp::ShlImm, index, 2_i64)' \
  check_tls_shape any
prove_mutation "thread-locals: the image's index is not read, and the variable's own address stands in for it" "$ISEL" \
  '    m.uses << vop(symbol_address("_tls_index", false)) # tls-index-read' \
  '    m.uses << vop(symbol_address(g.name, false)) # tls-index-read' \
  check_tls_shape any
prove_mutation "targets: an x86_64 Windows module has no native target" src/compiler/native/targets.iyi \
  '  if arch == "x86_64" && mod.target.msvc? # x86_64-windows-msvc-only' \
  '  if false && mod.target.msvc? # x86_64-windows-msvc-only' \
  check_target any
prove_mutation "thread environment block: the block's own address is read at 0x38, not 0x30" "$ISEL" \
  '    m.imm = 48_i64 # teb-self-offset' \
  '    m.imm = 56_i64 # teb-self-offset' \
  check_teb
prove_mutation "thread environment block: a load through %gs reads at the pointer alone, without the block's address" "$ISEL" \
  '      return vop(tied(XOp::Add, teb_self, first_leaf(pointer))) # gs-relative-load-base' \
  '      return vop(first_leaf(pointer)) # gs-relative-load-base' \
  check_teb
printf 'mutations: %s total, %s caught, %s host-limited\n' "$mutation_total" "$mutation_caught" "$mutation_limited"
[ "$mutation_total" -eq 28 ] || fail "the mutation inventory is not 28"
if [ "$runs" -eq 1 ]; then
  [ "$mutation_caught" -eq 28 ] || fail "not every mutation was caught"
else
  [ "$mutation_limited" -eq 17 ] || fail "the host-limited mutation inventory is incomplete"
  [ "$mutation_caught" -eq 11 ] || fail "not every mutation whose detector reads the object was caught"
fi

echo
if [ "$failed" -eq 0 ]; then
  echo "== THE NATIVE WIN64 CODEGEN CHECKS PASS"
  exit 0
fi
echo "== SOME NATIVE WIN64 CODEGEN CHECKS FAILED"
exit 1
