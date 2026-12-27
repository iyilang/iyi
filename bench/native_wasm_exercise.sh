#!/usr/bin/env bash
# The wasm32-wasi back end gate (SPEC 2.2 wasm32-wasi row, 3.3; slice D5). The back end writes one module
# from an IR program and the native runtime's IR; no linker, no host tool takes part in writing it.
#
#   bench/native_wasm_exercise.sh
#
# Steps, in order:
#   1. the back end's tool (native_cg) and the optimizer's build, and the embedded runtime text is in sync with its source;
#   2. the module writer and the reader: a hand-built module validates and runs under wasmtime, and the reader
#      lists what the writer wrote;
#   3. every fixture under bench/fixtures/native_wasm/ compiles to a module the reader accepts (imports only
#      wasi_snapshot_preview1, no producers section), runs under wasmtime, and matches its .expected stdout and
#      its .exit status. roots.ir is what a collection finds of the values a function holds, narrow.ir what C and this
#      code hand each other, deep.ir a recursion past the end of the stack;
#   4. the native_cg corpus under a wasm retarget: each program is built and valid, or refused by name;
#   5. random functions do what LLVM's wasm of them does, optimized and not, and with simd128 (bench/native_code_flow.py);
#   6. mutations of the back end are each caught;
#   7. the identity floor.
#
# wasmtime runs the modules: found on PATH, or set WASMTIME. Step 5 needs Linux, node and a wasi-sdk (WASI_SDK_PATH). What a host
# lacks is reported as host-limited, never as passed. The whole programs are other gates': bench/wasm32_exercise.sh and
# bench/wasm_*_exercise.sh, and the linker's bench/native_wasm_link_exercise.sh.
set -u
cd "$(dirname "$0")/.." || exit 1
REPO="$(pwd -P)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then echo "a working Python interpreter is required" >&2; exit 1; fi
REPO_NATIVE="$(native_path "$REPO")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/native-wasm.XXXXXX")
WORK_NATIVE="$(native_path "$WORK")" || exit 1
IYI="${IYI:-$REPO/bin/iyi}"
CG="$WORK/native_cg$EXE"
FIX=bench/fixtures/native_wasm
CG_FIX=bench/fixtures/native_cg
FIXTURES="arith control floats memory calls exit intrin smoke roots deep narrow"

trap 'rm -rf "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [ "$HOST_OS" = darwin ]; then
  export PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:"$PATH"
  export LIBRARY_PATH=${LIBRARY_PATH:-/opt/homebrew/opt/bdw-gc/lib}
fi
. bench/lib/mutation.sh || exit 1
NODE="$(command -v node 2>/dev/null || true)"

WASMTIME=${WASMTIME:-$(command -v wasmtime 2>/dev/null || true)}
if [ -z "$WASMTIME" ] && [ -x "$HOME/.wasmtime/bin/wasmtime$EXE" ]; then
  WASMTIME="$HOME/.wasmtime/bin/wasmtime$EXE"
fi

failed=0
fail() { echo "FAIL: $*"; failed=1; }
passed_modules=0
passed_fixtures=0
mutations_caught=0
mutations_checked=0
mutations_limited=0

# A numeric status denotes a normal exit, including statuses 124 through 255.
run_bounded() {
  local out="$1" err="$2"
  shift 2
  "$PY" - "$(native_path "$out")" "$(native_path "$err")" "$@" <<'PY'
import os, signal, subprocess, sys
out, err, *command = sys.argv[1:]
try:
    with open(out, "wb") as stdout, open(err, "wb") as stderr:
        proc = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=stdout, stderr=stderr,
                                start_new_session=(os.name != "nt"))
        try:
            rc = proc.wait(timeout=30)
        except subprocess.TimeoutExpired:
            if os.name == "nt":
                proc.kill()
            else:
                os.killpg(proc.pid, signal.SIGKILL)
            proc.wait()
            print("timeout")
        else:
            print(rc if 0 <= rc <= 255 else "signal:%s" % (-rc) if rc < 0 else "invalid-exit:%s" % rc)
except OSError as exc:
    print("launch-error:%s" % exc)
PY
}
native_cg_built=0
native_cg_refused=0

# ---- 1. the tools and the runtime text -------------------------------------------------------------------
echo "== 1. the tools build, and the runtime text is in sync"
for tool in native_cg ir_opt; do
  if ! "$IYI" build -o "$WORK_NATIVE/$tool$EXE" "$REPO_NATIVE/src/compiler/tools/$tool.iyi" >"$WORK/build_cg.log" 2>&1; then
    tail -n 20 "$WORK/build_cg.log"
    echo "FAIL: $tool does not build"
    exit 1
  fi
done
"$IYI" build -o "$WORK_NATIVE/hand_add$EXE" "$REPO_NATIVE/$FIX/hand_add.iyi" >"$WORK/build_hand.log" 2>&1 || { cat "$WORK/build_hand.log"; fail "hand_add does not build"; }
"$IYI" build -o "$WORK_NATIVE/inspect$EXE" "$REPO_NATIVE/$FIX/inspect.iyi" >"$WORK/build_inspect.log" 2>&1 || { cat "$WORK/build_inspect.log"; fail "inspect does not build"; }
"$PY" "$REPO_NATIVE/bench/native_wasm_gen.py" --check || fail "the embedded runtime text is out of date"

# ---- 2. the writer and the reader ------------------------------------------------------------------------
echo "== 2. the module writer and reader"
"$WORK/hand_add$EXE" "$WORK_NATIVE/hand.wasm" >/dev/null || fail "hand_add did not write its module"
"$WORK/inspect$EXE" "$WORK_NATIVE/hand.wasm" >"$WORK/hand.inspect" || fail "the reader failed on the hand-built module"
if grep -q '^export add kind=0 index=0$' "$WORK/hand.inspect" && grep -q '^export memory kind=2 index=0$' "$WORK/hand.inspect"; then
  echo "the reader lists the exports the writer wrote"
else
  cat "$WORK/hand.inspect"
  fail "the reader does not list the hand-built exports"
fi
if [ -z "$WASMTIME" ]; then
  host_limited "wasm hand-built module execution requires wasmtime"
else
  got=$("$WASMTIME" run --invoke add "$WORK_NATIVE/hand.wasm" 2 3 2>/dev/null)
  if [ "$got" = "5" ]; then
    passed_modules=$((passed_modules + 1))
    echo "hand-built add(2, 3) = 5 under wasmtime"
  else
    fail "hand-built add(2, 3) printed '$got', not 5"
  fi
fi

# ---- 3. the fixtures ----------------------------------------------------------------------------------------
echo "== 3. every fixture runs as its expected output says"
if [ -z "$WASMTIME" ]; then
  host_limited "wasm fixture output and exit checks require wasmtime"
fi
for f in $FIXTURES; do
    if ! "$CG" wasm "$REPO_NATIVE/$FIX/$f.ir" "$WORK_NATIVE/$f.wasm" >"$WORK/$f.build" 2>&1; then
      cat "$WORK/$f.build"
      fail "$f does not compile to wasm"
      continue
    fi
    "$WORK/inspect$EXE" "$WORK_NATIVE/$f.wasm" >"$WORK/$f.inspect" 2>&1 || { fail "$f: the reader failed"; continue; }
    if grep -q '^ERROR' "$WORK/$f.inspect"; then
      fail "$f: the reader rejects the module"
      continue
    fi
    bad_imports=$(awk '/^import / && $2 != "wasi_snapshot_preview1" { n++ } END { print n + 0 }' "$WORK/$f.inspect")
    producers=$(awk '$1 == "section" && $2 == 0 && $3 != "name" && $3 != "target_features" { n++ } END { print n + 0 }' "$WORK/$f.inspect")
    if [ "$bad_imports" != "0" ] || [ "$producers" != "0" ]; then
      fail "$f: a non-wasi import ($bad_imports) or a custom section other than name and target_features ($producers)"
      continue
    fi
    if [ -z "$WASMTIME" ]; then
      echo "$f: emitted and inspected; runtime unavailable"
      continue
    fi
    status="$(run_bounded "$WORK/$f.out" "$WORK/$f.err" "$(native_path "$WASMTIME")" run "$WORK_NATIVE/$f.wasm")"
    want_status=$(cat "$FIX/$f.exit")
    if [ "$status" != "$want_status" ]; then
      cat "$WORK/$f.err"
      fail "$f: wasmtime exited $status, expected $want_status"
      continue
    fi
    if ! cmp -s "$WORK/$f.out" "$FIX/$f.expected"; then
      diff "$FIX/$f.expected" "$WORK/$f.out" | head -n 10
      fail "$f: stdout differs from $FIX/$f.expected"
      continue
    fi
    passed_modules=$((passed_modules + 1))
    passed_fixtures=$((passed_fixtures + 1))
    echo "$f: $(awk 'END { print NR }' "$WORK/$f.out") lines, exit $status, equal to its expected output"
done
echo "fixtures equal to expected: $passed_fixtures of $(echo $FIXTURES | wc -w | tr -d ' ')"

# ---- 4. the native_cg corpus under a wasm retarget ---------------------------------------------------------
echo "== 4. the native_cg corpus, retargeted to wasm32-wasi"
"$PY" - "$REPO_NATIVE/$CG_FIX" "$WORK_NATIVE/cg" <<'PY'
import pathlib, sys
src, dst = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
dst.mkdir(parents=True, exist_ok=True)
for p in sorted(src.glob("*.ir")):
    out = []
    for line in p.read_text().splitlines():
        if line.startswith("target triple"):
            out.append('target triple = "wasm32-wasi"')
        elif line.startswith("target datalayout"):
            out.append('target datalayout = "e-m:e-p:32:32-p10:8:8-p20:8:8-i64:64-i128:128-n32:64-S128-ni:1:10:20"')
        else:
            out.append(line)
    (dst / p.name).write_text("\n".join(out) + "\n")
PY
for f in "$WORK"/cg/*.ir; do
  name=$(basename "$f" .ir)
  if "$CG" wasm "$(native_path "$f")" "$WORK_NATIVE/cg/$name.wasm" >"$WORK/cg/$name.log" 2>&1; then
    native_cg_built=$((native_cg_built + 1))
    if ! "$WORK/inspect$EXE" "$WORK_NATIVE/cg/$name.wasm" >"$WORK/cg/$name.inspect" 2>&1 || grep -q '^ERROR' "$WORK/cg/$name.inspect"; then
      fail "$name: generated wasm fails inspection"
    elif [ -n "$WASMTIME" ] && ! "$WASMTIME" compile -o "$WORK/cg/$name.cwasm" "$WORK/cg/$name.wasm" >"$WORK/cg/$name.valid" 2>&1; then
      cat "$WORK/cg/$name.valid"
      fail "$name: generated wasm is not valid"
    fi
  else
    rc=$?
    if [ "$rc" -ne 1 ] || ! grep -q '^native_cg: ' "$WORK/cg/$name.log"; then
      cat "$WORK/cg/$name.log"
      fail "$name: the tool crashed or failed without a refusal (exit $rc)"
      continue
    fi
    native_cg_refused=$((native_cg_refused + 1))
    echo "$name	refused: $(sed -n 's/^native_cg: \(.*\)$/\1/p' "$WORK/cg/$name.log" | head -n 1)"
  fi
done
echo "native_cg: $native_cg_built built and valid, $native_cg_refused refused by name"

# ---- 5. random functions against LLVM's wasm ---------------------------------------------------------------
# The answers are LLVM's of the same functions built for wasm32 (bench/native_code_flow.py --write), except where an address'
# width decides nothing: those are the ones every other target is held to.
echo "== 5. random functions, optimized and not, do what LLVM's do"
KNOWN="$REPO/bench/fixtures/native_flow"
FUNCTIONS=2001
LOOPS=801
runs_flow() { [ "$HOST_OS" = linux ] && [ -n "$NODE" ] && [ -x "${WASI_SDK_PATH:-/opt/wasi-sdk}/bin/clang" ]; }
flow() { # TOOL KIND PASSES [OPTION...]
  local tool=$1 kind=$2 passes=$3 known=$2 last=$FUNCTIONS
  shift 3
  case "$kind" in code) known=known ;; rule) known=rule-wasm32 ;; loop) known=loop-wasm32 last=$LOOPS ;; esac
  "$PY" bench/native_code_flow.py "$WORK/flow" "$WORK/ir_opt" "$tool" none 1 "$last" --kind "$kind" --target wasm32 \
    --known "$KNOWN/$known.txt" --passes "$passes" --jobs 2 "$@" >"$WORK/flow.log" 2>&1
}
if runs_flow; then
  for passes in release ''; do
    for kind in code rule loop; do
      flow "$CG" "$kind" "$passes" || { grep '^seed' "$WORK/flow.log" | head -5; fail "the wasm of the $kind functions differs (passes: ${passes:-none})"; }
      tail -n 1 "$WORK/flow.log"
    done
  done
  for kind in loop rule; do
    flow "$CG" "$kind" release --simd || { grep '^seed' "$WORK/flow.log" | head -5; fail "the wasm of the $kind functions differs with simd128"; }
    echo "simd128: $(tail -n 1 "$WORK/flow.log")"
  done
else
  host_limited 'random functions against LLVM need Linux, node and WASI_SDK_PATH'
fi

# ---- 6. mutations -----------------------------------------------------------------------------------------
echo "== 6. each mutation of the back end is caught"
# 1 when the mutant answers a check otherwise: KIND is a kind of random functions, or a fixture.
differs() {
  local kind=$1 rc=0
  "$IYI" build -o "$WORK_NATIVE/mutant$EXE" "$REPO_NATIVE/src/compiler/tools/native_cg.iyi" >"$WORK/mut.build" 2>&1 || { cat "$WORK/mut.build"; return 2; }
  case "$kind" in
    code | rule | loop)
      flow "$WORK/mutant$EXE" "$kind" '' || rc=$?
      grep '^seed' "$WORK/flow.log" | head -1 | cut -c1-200
      [ "$rc" -eq 0 ] && return 0
      grep -Eq '^seed [0-9]+: |^seeds .*: native_cg: ' "$WORK/flow.log" || { tail -3 "$WORK/flow.log"; return 2; }
      return 1 ;;
    *)
      "$WORK/mutant$EXE" wasm "$REPO_NATIVE/$FIX/$kind.ir" "$WORK_NATIVE/mut.wasm" >"$WORK/mut.compile" 2>&1 || { cat "$WORK/mut.compile"; return 1; }
      rc="$(run_bounded "$WORK/mut.out" "$WORK/mut.err" "$(native_path "$WASMTIME")" run "$WORK_NATIVE/mut.wasm")"
      if [ "$rc" = "$(cat "$FIX/$kind.exit")" ] && cmp -s "$WORK/mut.out" "$FIX/$kind.expected"; then return 0; fi
      echo "$kind: exit $rc, $(diff "$FIX/$kind.expected" "$WORK/mut.out" | grep -c '^>') lines differ"
      return 1 ;;
  esac
}
mutation() { # KIND LABEL FILE OLD NEW
  local kind=$1 label=$2 file=$3
  case "$kind" in
    code | rule | loop) runs_flow || { host_limited "wasm mutation: $label"; mutations_limited=$((mutations_limited + 1)); return; } ;;
    *) [ -n "$WASMTIME" ] || { host_limited "wasm mutation: $label requires wasmtime"; mutations_limited=$((mutations_limited + 1)); return; } ;;
  esac
  mutations_checked=$((mutations_checked + 1))
  prove_mutation "$label" "src/compiler/native/wasm/$file" "$4" "$5" -- differs "$kind" && mutations_caught=$((mutations_caught + 1)) || fail "$label: not caught"
}
mutation rule 'a struct is read in the middle of its store' plan.iyi \
  '          next if own.size == 1 && in_parts?(block.insts[target - first]) # nothing-read-while-it-is-written' \
  '          next if own.size == 0 && in_parts?(block.insts[target - first]) # nothing-read-while-it-is-written'
mutation rule 'a load is written behind a store to the same place' plan.iyi \
  '          next if written[target - first] != written[@at[inst.number] - first + 1] # nothing-written-between' \
  '          next if written[target - first] < written[@at[inst.number] - first + 1] # nothing-written-between'
mutation rule 'several scalars take the locals of the operands they are made from' plan.iyi \
  '        early = own.size > 1 && inst.op != Op::Call && inst.op != Op::Invoke # several-units-keep-the-operands' \
  '        early = own.size > 99 && inst.op != Op::Call && inst.op != Op::Invoke # several-units-keep-the-operands'
mutation rule 'an address cut to 16 bits keeps the others' plan.iyi \
  '      return false if inst.op == Op::PtrToInt && inst.type.bits < 32 # narrow-from-an-address' \
  '      return false if inst.op == Op::PtrToInt && inst.type.bits < 16 # narrow-from-an-address'
mutation code 'a local is given away while it is needed' plan.iyi \
  '      held[kind].each { |other| @to[other] < @from[unit] ?' \
  '      held[kind].each { |other| @to[other] <= @from[unit] + 1 ?'
mutation code 'a narrow sum keeps what overflowed' body.iyi \
  '      clear_above(type.bits) # narrow-kept-clean' \
  '      clear_above(32) # narrow-kept-clean'
mutation narrow 'a narrow result of C is taken as it is' body.iyi \
  '      clear_above(result.bits) # narrow-result-from-c' \
  '      clear_above(32) # narrow-result-from-c'
mutation narrow 'a signed narrow argument goes to C without its sign' body.iyi \
  'if attribute?(attrs, "signext") # narrow-argument-to-c' \
  'if attribute?(attrs, "zeroext") # narrow-argument-to-c'
mutation narrow 'a narrow parameter C passed is taken as it is' body.iyi \
  '      clear_above(param.type.bits) # narrow-parameter-from-c' \
  '      clear_above(32) # narrow-parameter-from-c'
mutation roots 'a number that may be an address is not kept for the collector' plan.iyi \
  '    type.pointer? || (type.int? && type.bits >= 32) # roots-of-every-word' \
  '    type.pointer? || (type.int? && type.bits >= 128) # roots-of-every-word'
mutation roots 'no value is kept for the collector' plan.iyi \
  '      next unless call > after && call < before # call-between' \
  '      next unless call > after && call < after # call-between'
mutation roots 'an address is made behind the collection it is needed over' plan.iyi \
  'call > place && call < target } # address-made-before-a-call' \
  'call > target && call < target } # address-made-before-a-call'
mutation roots 'the collector looks at what is not needed any more' body.iyi \
  '      next unless needed.includes?(local) # needed-behind-the-collection' \
  '      next if needed.nil? # needed-behind-the-collection'
mutation deep 'no function looks at the room that is left' body.iyi \
  '      check_room if @tables.calls.recursive?(@fn) || @frame >= 4096_i64 # frame-looks-at-the-room' \
  '      check_room if @frame >= 4096_i64 # frame-looks-at-the-room'
mutation deep 'a place of no bytes has no address' body.iyi \
  'room(size > 0_i64 ? size : 1_i64, align.to_i64) # a-place-of-no-bytes' \
  'room(size, align.to_i64) # a-place-of-no-bytes'
mutation control 'a branch goes one block too few out' body.iyi \
  '    @open - 1 - label
' \
  '    @open - (label == @open - 1 ? 1 : 2) - label
'
if [ "$mutations_checked" != "$mutations_caught" ]; then fail "not every mutation is caught"; fi

# ---- 7. the identity floor -------------------------------------------------------------------------------
echo "== 7. the identity floor"
if "$PY" "$REPO_NATIVE/bench/identity_floor.py" >"$WORK/identity.log" 2>&1; then
  echo "identity floor: ok"
else
  cat "$WORK/identity.log"
  fail "the identity floor fails"
fi

echo "== summary"
echo "modules validated and run under wasmtime: $passed_modules"
echo "fixtures equal to their expected output: $passed_fixtures"
echo "mutations: $mutations_caught/$mutations_checked attempted caught; $mutations_limited host-limited"
if [ $failed -eq 0 ]; then
  echo "native_wasm_exercise: passed"
  exit 0
fi
echo "native_wasm_exercise: FAILED"
exit 1
