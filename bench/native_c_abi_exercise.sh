#!/usr/bin/env bash
# native_c_abi: the port calls C, and is called by it, as clang does. bench/native_c_abi.py makes the programs: random
# signatures of every scalar, C structs and unions, packed ones, arrays in them and 128-bit integers, by value both ways,
# in lib calls (some variadic), in procs, in the program's own `fun`s and in external variables.
#
#   1. the hosted compiler builds the port's tool and the object driver
#   2. for x86_64 and arm64 Linux, x86_64 Windows and arm64 darwin, on every host: each signature in the IR the port writes is the one
#      clang writes, register by register
#   3. the programs, linked with clang's C at -O2, print what they must on this host, at both tiers, and as wasm32-wasi
#      modules under wasmtime, where there is a wasi-sdk (WASI_SDK_PATH, WASMTIME)
#   4. broken copies: of the rules of src/compiler/lower/c_abi.iyi, seen by the signatures of the target each is of, and
#      of the native back ends, seen by the programs
#
# clang is needed (C_ABI_CLANG names one); a host without it only builds. C_ABI_ONLY=wasm32 runs what is wasm32's alone.
#
#   bash bench/native_c_abi_exercise.sh
set -uo pipefail
export LC_ALL=C

REPO="$(cd "$(dirname "$0")/.." && pwd -P)" || exit 1
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
[ -n "$PY" ] || { echo 'FAIL: a working Python interpreter is required' >&2; exit 1; }
. "$REPO/bench/lib/mutation.sh" || exit 1
cd "$REPO" || exit 1
WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-c-abi.XXXXXX")" || exit 1
WORK="$(cd "$WORK" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT

IYI="${IYI_COMPILER:-$REPO/bench/lib/hosted}"
CHECK="$REPO/bench/native_c_abi.py"
TOOL="$WORK/tool$EXE"
DRIVER="$WORK/driver$EXE"
LINUX=x86_64-unknown-linux-gnu
WINDOWS=x86_64-pc-windows-msvc
DARWIN=aarch64-apple-darwin
ARM_LINUX=aarch64-unknown-linux-gnu
case "$HOST_ID" in
  linux-x86_64) TRIPLE=$LINUX ;;
  darwin-arm64) TRIPLE=$DARWIN ;;
  windows-x86_64) TRIPLE=$WINDOWS ;;
  *) TRIPLE= ;;
esac
unset IYI_OPTS IYI_NATIVE_REGALLOC IYI_NATIVE_PEEPHOLE IYI_NATIVE_LIVENESS IYI_VERIFY_PASSES IYI_TIME_PASSES
IYI_PATH="$(native_path "$REPO/src")"
IYI_CACHE_DIR="$(native_path "$WORK/cache")"
export IYI_PATH IYI_CACHE_DIR
failures=0
fail() { echo "FAIL: $*"; failures=$((failures + 1)); }

build() { # build <output> <tool's name under src/compiler/tools>
  "$IYI" build -o "$(native_path "$1")" "$(native_path "$REPO/src/compiler/tools/$2.iyi")" >"$WORK/build.log" 2>&1 && [ -f "$1" ]
}

echo '== 1. the tool and the object driver'
if ! build "$TOOL" compile_native || ! build "$DRIVER" native_cg; then
  tail -n 20 "$WORK/build.log"
  fail 'the tools did not build'
  exit 1
fi

only_wasm() { [ "${C_ABI_ONLY:-}" = wasm32 ]; }
CLANG="${C_ABI_CLANG:-}"
for candidate in clang clang-21 clang-20 clang-19 clang-18 /usr/lib/llvm-*/bin/clang '/c/Program Files/LLVM/bin/clang.exe'; do
  [ -z "$CLANG" ] || break
  CLANG="$(command -v "$candidate" 2>/dev/null)" || CLANG=
done
if only_wasm; then
  :
elif [ -z "$CLANG" ]; then
  if [ "$HOST_OS" = linux ]; then
    host_limited 'native_c_abi: no clang on this host; Windows and darwin have one'
    exit 0
  fi
  fail 'clang is required: it compiles the C half'
  exit 1
fi
[ -z "$CLANG" ] || CLANG="$(native_path "$CLANG")"

# signatures <tool> <triple> <first> <last>, and programs <tool> <driver> <first> <last> [tier...]
signatures() {
  "$PY" "$(native_path "$CHECK")" signatures "$(native_path "$WORK/signatures")" "$(native_path "$1")" "$CLANG" "$2" "$3" "$4"
}
programs() {
  local tool="$1" driver="$2"
  shift 2
  "$PY" "$(native_path "$CHECK")" run "$(native_path "$WORK/programs")" "$(native_path "$tool")" "$(native_path "$driver")" "$CLANG" "$TRIPLE" "$@"
}

echo '== 2. signatures as clang writes them'
for triple in $(only_wasm || echo $LINUX $WINDOWS $DARWIN $ARM_LINUX); do
  signatures "$TOOL" "$triple" 1 40 || fail "a C signature for $triple differs from clang's"
done

echo '== 3. programs with a C half'
if only_wasm; then
  TRIPLE=
elif [ -z "$TRIPLE" ]; then
  host_limited 'native_c_abi: the programs run on Linux x86_64, macOS arm64 and Windows x86_64'
else
  programs "$TOOL" "$DRIVER" 1 30 || fail 'a program and its C half disagree'
  # A packed struct whose last field is a padded one, on the stack.
  programs "$TOOL" "$DRIVER" 65 65 || fail 'a program with a packed struct on the stack and its C half disagree'
fi

WASI_CLANG="${WASI_SDK_PATH:-/opt/wasi-sdk}/bin/clang$EXE"
export WASMTIME="${WASMTIME:-$HOME/.wasmtime/bin/wasmtime$EXE}"
wasm_programs() { # <tool> <driver> <first> <last> [tier...]
  local tool="$1" driver="$2"
  shift 2
  "$PY" "$(native_path "$CHECK")" run "$(native_path "$WORK/wasm")" "$(native_path "$tool")" "$(native_path "$driver")" "$(native_path "$WASI_CLANG")" wasm32-wasi "$@"
}
WASM=
if [ -x "$WASI_CLANG" ] && [ -x "$WASMTIME" ]; then
  WASM=1
elif only_wasm; then
  fail 'C_ABI_ONLY=wasm32 needs a wasi-sdk (WASI_SDK_PATH) and wasmtime (WASMTIME)'
fi
if [ -n "$WASM" ]; then
  wasm_programs "$TOOL" "$DRIVER" 1 40 || fail 'a wasm program and its C half disagree'
else
  host_limited 'native_c_abi: the wasm programs need a wasi-sdk and wasmtime'
fi

echo '== 4. broken copies'
# lowering_differs <triple> <seed>...: whether the tool built from the broken copy writes another signature for one of the seeds.
lowering_differs() {
  local triple="$1" status
  shift
  build "$WORK/mutant$EXE" compile_native || { tail -n 20 "$WORK/build.log"; return 2; }
  signatures "$WORK/mutant$EXE" "$triple" "$1" "$2" >"$WORK/mutant.log" 2>&1
  status=$?
  grep -v '^      ' "$WORK/mutant.log" | tail -n 2
  return "$status"
}
# back_end_differs <first> <last> <tier>: whether a program compiled by the driver built from the broken copy goes wrong.
back_end_differs() {
  local status
  build "$WORK/mutant-driver$EXE" native_cg || { tail -n 20 "$WORK/build.log"; return 2; }
  programs "$TOOL" "$WORK/mutant-driver$EXE" "$@" >"$WORK/mutant.log" 2>&1
  status=$?
  tail -n 2 "$WORK/mutant.log"
  return "$status"
}
broken() { # broken <label> <file> <old> <new> <check...>
  local label="$1" file="$2" old="$3" new="$4"
  shift 4
  prove_mutation "$label" "$REPO/src/compiler/$file" "$old" "$new" -- "$@" || failures=$((failures + 1))
}
C_ABI=lower/c_abi.iyi
if ! only_wasm; then
  broken 'an eightbyte of an integer and a float is a float' $C_ABI \
    '      if held.any? { |leaf| !leaf.float } # integer-class-wins' \
    '      if held.all? { |leaf| !leaf.float }' \
    lowering_differs $LINUX 1 12
  broken 'a struct is split between the last register and the stack' $C_ABI \
    '      if integers <= @integers && floats <= @floats' \
    '      if integers <= @integers || floats <= @floats' \
    lowering_differs $LINUX 1 40
  broken 'a packed field off its alignment travels in a register' $C_ABI \
    '    return nil if leaves.any? { |leaf| leaf.offset % leaf.bytes != 0 } # unaligned-field-in-memory' \
    '' \
    lowering_differs $LINUX 55 60
  broken 'an argument that finds no register takes one from a later struct' $C_ABI \
    '      elsif @integers > 0' \
    '      else' \
    lowering_differs $LINUX 1 40
  broken 'Win64 passes 16 bytes as a value' $C_ABI \
    '      return nil unless size == 1 || size == 2 || size == 4 || size == 8 # win64-register-sizes' \
    '      return nil unless size == 1 || size == 2 || size == 4 || size == 8 || size == 16' \
    lowering_differs $WINDOWS 1 12
  broken 'five floats are a homogeneous aggregate' $C_ABI \
    '    return nil if size % bytes != 0 || size // bytes > 4 # homogeneous-floats-at-most-four' \
    '    return nil if size % bytes != 0 || size // bytes > 8' \
    lowering_differs $DARWIN 1 12
  broken 'a number narrower than an int goes to C with what lies above it' $C_ABI \
    '  return none unless kind == "bool" || (kind == "int" && abi != Abi::Win64 && primitive_bytes(number) < 4) # win64-narrow-undefined' \
    '  return none unless kind == "bool"' \
    lowering_differs $DARWIN 1 12
fi
# wasm_differs <first> <last>: whether a wasm program goes wrong with the tool built from the broken copy.
wasm_differs() {
  local status
  build "$WORK/mutant$EXE" compile_native || { tail -n 20 "$WORK/build.log"; return 2; }
  wasm_programs "$WORK/mutant$EXE" "$DRIVER" "$1" "$2" default >"$WORK/mutant.log" 2>&1
  status=$?
  tail -n 1 "$WORK/mutant.log"
  return "$status"
}
if [ -n "$WASM" ]; then
  broken 'a wasm struct of one number travels by its address' $C_ABI \
    '      held = lone_scalar(type)' \
    '      held = nil.as(IrType?)' \
    wasm_differs 1 12
fi
if [ -n "$TRIPLE" ]; then
  broken 'the branch of a closure calls the C function in a proc as C' "native/$([ "$HOST_ARCH" = arm64 ] && echo aarch64 || echo amd64)/isel.iyi" \
    ' && !(aux.is_a?(CallAux) && aux.as(CallAux).fn_type != callee.as(Function).fn_type) # other-type-own-convention' \
    '' \
    back_end_differs 1 10 release
  if [ "$HOST_ID" = linux-x86_64 ]; then
    broken 'a packed struct ends before the padding of its last field' ir/layout.iyi \
      '(t.packed_struct? ? alloc_size(f) : store_size(f)) # packed-keeps-field-padding' \
      'store_size(f)' \
      back_end_differs 65 65 default
  fi
  if [ "$HOST_ARCH" = arm64 ]; then
    broken 'every argument on the stack takes eight bytes on darwin' native/lower.iyi \
      '    own = desc.darwin && !variadic # apple-packs-named-arguments' \
      '    own = false' \
      back_end_differs 24 28 default
    broken 'a struct that found no registers leaves them to a later argument' native/lower.iyi \
      '          fpr_next = desc.fp_args.size # floats-exhausted' \
      '          fpr_next = fpr_next + 0' \
      back_end_differs 1 30 default
    broken 'a narrow argument widened for one call stays widened in blocks the call is not on the way to' native/aarch64/isel.iyi \
      $'            v = zext(v, loc.leaf_type)\n' \
      $'            v = zext(v, loc.leaf_type)\n            vals[j] = v\n' \
      back_end_differs 15 21 default
    broken 'the register of a result by address is free again before the call' native/aarch64/isel.iyi \
      '      m.uses << pop(@desc.indirect_result) if room # call-reads-result-room' '' \
      back_end_differs 11 11 default
  fi
fi

if [ "$failures" -ne 0 ]; then
  echo "native_c_abi: $failures failed"
  exit 1
fi
echo 'native_c_abi: ok'
