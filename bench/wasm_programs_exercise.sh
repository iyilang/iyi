#!/usr/bin/env bash
# Whole programs on wasm32-wasi, plain and --release, against the same programs built for this host: what they print and how they
# end. bench/fixtures/wasm_programs has them: procs, memory that grows, recursion to the end of the stack, objects that only a value
# of a function holds. The last run again over a library whose every allocation collects and whose freed objects are overwritten,
# and over one whose collector does not read the stack, which has to go wrong. So has a compiler that writes a Bool over a whole
# union: built with one file of its source changed, which takes minutes and 4 GB.
#
#   IYI=... WASMTIME=... bash bench/wasm_programs_exercise.sh
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
IYI="${IYI:-$REPO/bin/iyi}"
WASMTIME="${WASMTIME:-$HOME/.wasmtime/bin/wasmtime}"
FIX="$REPO/bench/fixtures/wasm_programs"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-wasm-programs.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
for tool in "$IYI" "$WASMTIME"; do
  [ -x "$tool" ] || { echo "missing executable: $tool" >&2; exit 1; }
done
failed=0
fail() { echo "FAIL: $*"; failed=1; }

# library NAME AWK...: a copy of the library whose prelude the awk program changes; it exits 1 when it did not.
library() {
  local name=$1
  shift
  mkdir -p "$WORK/$name/iyi"
  cp -R "$REPO/src/iyi/." "$WORK/$name/iyi/"
  awk "$@" "$REPO/src/iyi/prelude.iyi" >"$WORK/$name/iyi/prelude.iyi" || { echo "the copy '$name' is not changed, so it proves nothing" >&2; exit 1; }
}
library busy '
  /^          if @@auto && IyiHeap.allocated_bytes >= IyiHeap.budget$/ { print "          if @@auto"; changed++; next }
  { print }
  /^                IyiHeap.write64\(p_obj - 8_u64, mark \| IyiHeap::FREE_FLAG\)$/ {
    print "                spoil = p_obj + 8_u64"
    print "                while spoil + 8_u64 <= head + chunk_size"
    print "                  IyiHeap.write64(spoil, 0xdddddddddddddddd_u64)"
    print "                  spoil = spoil + 8_u64"
    print "                end"
    changed++
  }
  END { exit changed == 2 ? 0 : 1 }'
sed 's/^          scan_range(sp, stack_base, visit)$/          nil/' "$WORK/busy/iyi/prelude.iyi" >"$WORK/blind.iyi"
cmp -s "$WORK/blind.iyi" "$WORK/busy/iyi/prelude.iyi" && { echo "the copy that does not read the stack is not changed" >&2; exit 1; }
mkdir -p "$WORK/blind"
cp -R "$WORK/busy/iyi" "$WORK/blind/iyi"
cp "$WORK/blind.iyi" "$WORK/blind/iyi/prelude.iyi"

# ends PROGRAM...: runs it, its output in $WORK/out with its panic, and its status behind it.
ends() {
  "$@" >"$WORK/out" 2>"$WORK/err"
  local status=$?
  grep '^iyi: panic' "$WORK/err" >>"$WORK/out"
  echo "exit $status" >>"$WORK/out"
}
# wasm NAME LIBRARY [FLAG...]
wasm() {
  local name=$1 path=$2
  shift 2
  IYI_WASI_CC=/none IYI_PATH="$path$REPO/src" "$IYI" build "$@" --target wasm32-wasi -o "$WORK/program.wasm" "$FIX/$name.iyi" >"$WORK/build.log" 2>&1 ||
    { cat "$WORK/build.log"; return 1; }
  ends "$WASMTIME" "$WORK/program.wasm"
}

for file in "$FIX"/*.iyi; do
  name="$(basename "$file" .iyi)"
  for mode in plain release; do
    flags=()
    [ "$mode" = plain ] || flags=(--release)
    IYI_PATH="$REPO/src" "$IYI" build "${flags[@]}" -o "$WORK/native" "$file" >"$WORK/build.log" 2>&1 || { cat "$WORK/build.log"; fail "$name: no native $mode build"; continue; }
    ends "$WORK/native"
    mv "$WORK/out" "$WORK/$name.$mode"
    if ! wasm "$name" "" "${flags[@]}"; then fail "$name: no wasm $mode build"; continue; fi
    cmp "$WORK/$name.$mode" "$WORK/out" || { diff "$WORK/$name.$mode" "$WORK/out" | head -5; head -5 "$WORK/err"; fail "$name $mode: wasm answers otherwise"; continue; }
    echo "$name, $mode: $(wc -l <"$WORK/out" | tr -d ' ') lines as the native program's"
  done
done

for name in values procs; do
  for mode in plain release; do
    flags=()
    [ "$mode" = plain ] || flags=(--release)
    wasm "$name" "$WORK/busy:" "${flags[@]}" || { fail "$name: no $mode build that collects at every allocation"; continue; }
    cmp "$WORK/$name.$mode" "$WORK/out" || { diff "$WORK/$name.$mode" "$WORK/out" | head -5; fail "$name $mode: an object somebody holds is collected"; continue; }
    echo "$name, $mode: the same with a collection at every allocation"
  done
done
if wasm values "$WORK/blind:" && cmp -s "$WORK/values.plain" "$WORK/out"; then
  fail 'a collector that does not read the stack goes unnoticed'
else
  echo "a collector that does not read the stack: caught ($(tail -1 "$WORK/out"))"
fi

# An area of 12, 20 or 28 bytes is no whole number of 64-bit words, and a Bool only the running program knows is stored over it.
mkdir -p "$WORK/broken/compiler/lower" "$WORK/broken/tools"
cp "$REPO/src/compiler/tools/compile_native.iyi" "$WORK/broken/tools/" # beside the library its imports would be found there first
awk '
  /^    if low\.module\.target\.architecture == "wasm32" && bits > 32 && bits % 64 != 0$/ { print "    if false"; changed++; next }
  { print }
  END { exit changed == 1 ? 0 : 1 }' "$REPO/src/compiler/lower/cast.iyi" >"$WORK/broken/compiler/lower/cast.iyi" ||
  { echo "the copy of the compiler is not changed, so it proves nothing" >&2; exit 1; }
if ! IYI_PATH="$WORK/broken:$REPO/src" "$IYI" build -o "$WORK/broken/tool" "$WORK/broken/tools/compile_native.iyi" >"$WORK/build.log" 2>&1; then
  tail -5 "$WORK/build.log"
  fail 'the broken copy of the compiler does not build'
elif IYI_PATH="$REPO/src" "$WORK/broken/tool" "$FIX/values.iyi" -o "$WORK/broken/values.wasm" --target wasm32-wasi --pipeline typed --prelude >"$WORK/build.log" 2>&1 &&
  ends "$WASMTIME" "$WORK/broken/values.wasm" && cmp -s "$WORK/values.plain" "$WORK/out"; then
  fail 'a Bool written over a union as one number goes unnoticed'
elif grep -q 'i96\|i160\|i224' "$WORK/build.log"; then
  echo "a Bool written over a union as one number: caught ($(grep -m1 -o 'a value of type i[0-9]* .*' "$WORK/build.log"))"
else
  tail -5 "$WORK/build.log"
  fail 'the broken copy of the compiler goes wrong in another way than the one looked for'
fi
[ "$failed" -eq 0 ] && echo 'wasm programs: all as native'
exit "$failed"
