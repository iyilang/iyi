#!/usr/bin/env bash
# The two writers of a wasm32 program: our own linker (src/compiler/native/wasm/link.iyi) and the object file for wasi-sdk's
# (relocatable.iyi), with the entry (rt/start_wasi.ir) and the DWARF of both.
#
#   bench/native_wasm_link_exercise.sh
#
# Steps, in order:
#   1. the tools build, and the entry's embedded text is in sync with its source;
#   2. a program and its runtime made by hand (link_hand.iyi) check themselves as our linker puts them together: names of two
#      objects, tables, addresses with addends, zero data, the stack's place, an import. What nothing reaches is left out,
#      a backtrace names file and line, and what cannot be linked is refused by name;
#   3. the same two as one object file: a valid module, linked by wasi-sdk's clang, and the answers are the same;
#   4. C compiled to several objects: our linker, wasm-ld, and wasm-ld over our object file answer the same, and our module is
#      the smallest. A program with C of its own is linked by wasi-sdk, and refused by name without one;
#   5. a whole program of the hosted compiler, linked by both;
#   6. broken copies of each writer are caught.
#
# wasmtime (on PATH, or WASMTIME) runs the modules and wasi-sdk (WASI_SDK) has the other linker. A step without its tool is
# reported as host-limited, never as passed.
set -u
cd "$(dirname "$0")/.." || exit 1
REPO="$(pwd -P)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then echo "a working Python interpreter is required" >&2; exit 1; fi
REPO_NATIVE="$(native_path "$REPO")" || exit 1
if [ "$HOST_OS" = windows ]; then PSEP=';'; else PSEP=':'; fi
IYI="${IYI:-$REPO/bench/lib/hosted}"
FIX="$REPO_NATIVE/bench/fixtures/native_wasm"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/native-wasm-link.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
WORK_NATIVE="$(native_path "$WORK")" || exit 1
cd "$WORK" || exit 1
unset IYI_WASI_CC
export WASMTIME_BACKTRACE_DETAILS=1

WASMTIME=${WASMTIME:-$(command -v wasmtime 2>/dev/null || true)}
if [ -z "$WASMTIME" ] && [ -x "$HOME/.wasmtime/bin/wasmtime$EXE" ]; then
  WASMTIME="$HOME/.wasmtime/bin/wasmtime$EXE"
fi
CLANG="${WASI_SDK:-/opt/wasi-sdk}/bin/clang$EXE"
[ -x "$CLANG" ] || CLANG=""

failed=0
fail() { echo "FAIL: $*"; failed=1; }

# build_tools DIR SEARCH TOOL...: the tools in DIR, of the first of each source in the search path.
build_tools() {
  local dir=$1 search=$2 tool
  shift 2
  mkdir -p "$dir"
  for tool in "$@"; do
    IYI_PATH="$search" "$IYI" build -o "$WORK_NATIVE/$dir/$tool$EXE" "$FIX/$tool.iyi" >"$dir/$tool.log" 2>&1 || { tail -n 20 "$dir/$tool.log"; return 1; }
  done
}

# answers MODULE [ARG...]: what a run of the module prints, and its status.
answers() {
  local module=$1 status
  shift
  "$WASMTIME" "$module" "$@" >"$WORK/run.out" 2>"$WORK/run.err" </dev/null
  status=$?
  cat "$WORK/run.out"
  echo "status $status"
  grep -a 'wasm trap' "$WORK/run.err"
}

# Every check below answers 0 when all is well, and otherwise says what is not and answers 1.
wrong() { echo "$*"; return 1; }

# hand_check N: what the N-th check of the hand-made program is about.
hand_check() { sed -n 's/^    checks << "\(.*\)"$/\1/p' "$FIX/link_hand.iyi" | sed -n "$1p"; }

# hand_runs MODULE: the hand-made program finds no fault in the module it is in.
hand_runs() {
  "$WASMTIME" "$1" >run.out 2>run.err
  local status=$?
  if [ "$status" != 0 ]; then
    if [ "$status" -gt 100 ] && [ "$status" -lt 120 ]; then
      wrong "$1: check $((status - 100)) fails: $(hand_check $((status - 100)))"
    else
      wrong "$1 does not run (status $status): $(grep -m 1 -E '^ +[0-9]: |trap' run.err | tail -n 1)"
    fi
    return 1
  fi
  [ "$("$WASMTIME" --invoke answer "$1" 2>/dev/null)" = 42 ] || { wrong "$1 does not export answer"; return 1; }
  "$WASMTIME" --invoke crash "$1" >run.out 2>run.err && { wrong "$1: crash does not trap"; return 1; }
  grep -q -- '- crash' run.err && grep -q '/made/up/hand.iyi:12:3$' run.err ||
    { cat run.err; wrong "$1: the backtrace does not name line 12, column 3 of hand.iyi"; return 1; }
}

check_own_hand() { # DIR
  "./$1/link_hand$EXE" link "$1/hand.wasm" || { wrong "our linker refuses the hand-made program"; return 1; }
  if LC_ALL=C grep -a -q 'dead_in\|nowhere' "$1/hand.wasm" || [ "$(wc -c <"$1/hand.wasm")" -gt 9000 ]; then
    wrong "the module holds what nothing reaches"
    return 1
  fi
  hand_runs "$1/hand.wasm" || return 1
  WASMTIME_BACKTRACE_DETAILS=0 "$WASMTIME" --invoke crash "$1/hand.wasm" 2>&1 | grep -q -- '- hand!crash$' ||
    { wrong "the module does not say its own name"; return 1; }
  local case want got
  got=$("./$1/link_hand$EXE" freestanding)
  [ "$got" = "exports memory answer crash __stack_pointer, 0 imports" ] || { wrong "without an entry: $got"; return 1; }
  while IFS='|' read -r case want; do
    got=$("./$1/link_hand$EXE" refusal "$case")
    [ "$got" = "$want" ] || { wrong "refusal of $case: '$got'"; return 1; }
  done <<'CASES'
undefined|no object defines first_missing, second_missing
twice|two objects define forty_two
signature|forty_two is called with another signature than it is defined with
export|two exports are called same
entry|no object defines _start
CASES
}

check_hand_object() { # DIR
  "./$1/link_hand$EXE" object "$1/hand.o" || { wrong "no object file"; return 1; }
  "$WASMTIME" compile "$1/hand.o" -o "$1/hand.cwasm" >run.err 2>&1 || { head -n 6 run.err; wrong "the object file is no valid module"; return 1; }
  "$CLANG" --target=wasm32-wasi -nostartfiles -Wl,-z,stack-size=1048576 "$1/hand.o" -o "$1/hand.ld" 2>run.err ||
    { head -n 6 run.err; wrong "wasm-ld refuses the object file"; return 1; }
  hand_runs "$1/hand.ld"
}

# The entry as clang reads it: the dialect of IR differs from LLVM's in a few words.
entry_object() { # IR OUT
  sed -e '/^; iyi-ir/d' -e '/^module/d' -e '/^target datalayout/d' -e 's/declare external/declare/' \
    -e 's/define external/define/' -e '/ phi /s/label //g' -e 's/= intrinsic llvm\./= call i32 @llvm./' "$1" >"$2.ll"
  echo 'declare i32 @llvm.wasm.memory.grow.i32(i32, i32)' >>"$2.ll"
  "$CLANG" --target=wasm32-wasi -Wno-override-module -O1 -c "$2.ll" -o "$2"
}

compile_c() {
  local name
  for name in args other calls lib; do
    "$CLANG" --target=wasm32-wasi -O1 -ffunction-sections -fdata-sections -c "$FIX/link_$name.c" -o "$name.o" || return 1
  done
  "$CLANG" --target=wasm32-wasi args.o other.o -o args.ld
}

check_c() { # DIR [ENTRY]
  local tool="./$1/link_objects$EXE" words want got module
  entry_object "${2:-$REPO/src/compiler/native/rt/start_wasi.ir}" "$1/start.o" || { wrong "clang does not read the entry"; return 1; }
  "$tool" link "$1/args.wasm" args.o other.o "$1/start.o" || { wrong "our linker refuses clang's objects"; return 1; }
  "$tool" object "$1/args.re.o" args.o other.o || { wrong "no object file"; return 1; }
  "$CLANG" --target=wasm32-wasi "$1/args.re.o" -o "$1/args.re" 2>run.err || { cat run.err; wrong "wasm-ld refuses clang's objects from us"; return 1; }
  # No argument, a few, more than fit between __heap_base and the end of its page.
  for words in "" "a bb ccc" "$(seq 1 20000)"; do
    # shellcheck disable=SC2086
    want=$(answers args.ld $words)
    for module in "$1/args.wasm" "$1/args.re"; do
      # shellcheck disable=SC2086
      got=$(answers "$module" $words)
      [ "$got" = "$want" ] || { wrong "$module answers '$got' where wasm-ld's answers '$want'"; return 1; }
    done
  done
  "$tool" program "$1/calls.wasm" "$1/start.o" calls.o lib.o 2>run.err || { cat run.err; wrong "a program with C of its own is not linked"; return 1; }
  got=$(answers "$1/calls.wasm")
  [ "$got" = "from c 41
status 12" ] || { wrong "a program with C of its own answers '$got'"; return 1; }
}

# ---- 1 ---------------------------------------------------------------------------------------------------------
echo "== 1. the tools build, and the entry's text is in sync"
"$PY" "$REPO_NATIVE/bench/native_wasm_gen.py" --check || fail "the embedded runtime text is out of date"
build_tools good "$REPO_NATIVE/src" link_hand link_objects || { echo "FAIL: the tools do not build"; exit 1; }

# ---- 2 and 3 ---------------------------------------------------------------------------------------------------
echo "== 2. a program made by hand, linked by our linker"
if [ -z "$WASMTIME" ]; then
  host_limited "the modules run under wasmtime"
elif check_own_hand good; then
  echo "hand-made program: every check holds, $(wc -c <good/hand.wasm | tr -d ' ') bytes, line 12 named, 5 refusals by name"
else
  fail "our linker"
fi
echo "== 3. the same as one object file, linked by wasi-sdk"
if [ -z "$WASMTIME" ] || [ -z "$CLANG" ]; then
  host_limited "wasi-sdk's linker needs WASI_SDK, and its module wasmtime"
elif check_hand_object good; then
  echo "object file: a valid module; linked by wasm-ld every check holds"
else
  fail "the object file"
fi

# ---- 4 ---------------------------------------------------------------------------------------------------------
echo "== 4. C in several objects"
if [ -z "$WASMTIME" ] || [ -z "$CLANG" ]; then
  host_limited "C needs wasi-sdk and wasmtime"
elif ! compile_c; then
  fail "clang does not compile the C fixtures"
elif check_c good; then
  "$CLANG" --target=wasm32-wasi -Wl,--strip-debug args.o other.o -o args.small
  own=$(wc -c <good/args.wasm | tr -d ' ')
  theirs=$(wc -c <args.small | tr -d ' ')
  echo "ours, wasm-ld's and wasm-ld's over our object answer the same; $own bytes ours, $theirs wasm-ld's with wasi-libc's start"
  [ "$own" -lt "$theirs" ] || fail "our module is not the smallest"
  got=$(env -u WASI_SDK HOME="$WORK" "./good/link_objects$EXE" program none.wasm good/start.o calls.o lib.o 2>&1)
  if [ -e /opt/wasi-sdk/bin/clang ]; then
    host_limited "the refusal without wasi-sdk needs a machine with none in /opt"
  else
    case "$got" in
      "the program calls "*"printf"*", which it does not define, so a wasi-sdk clang links it: there is none at /opt/wasi-sdk/bin/clang"*) echo "without wasi-sdk: $got" ;;
      *) fail "without wasi-sdk the refusal is '$got'" ;;
    esac
  fi
  got=$(IYI_WASI_CC=/nowhere/clang "./good/link_objects$EXE" program none.wasm good/start.o calls.o lib.o 2>&1)
  case "$got" in
    *"IYI_WASI_CC is /nowhere/clang, and there is no file there. Point it at wasi-sdk's clang, or unset it") ;;
    *) fail "with IYI_WASI_CC at no file the refusal is '$got'" ;;
  esac
else
  fail "C in several objects"
fi

# ---- 5 ---------------------------------------------------------------------------------------------------------
echo "== 5. a whole program of the hosted compiler"
if [ -z "$WASMTIME" ] || [ -z "$CLANG" ] || [ ! -f good/start.o ]; then
  host_limited "the hosted compiler's object needs wasi-sdk and wasmtime"
else
  for mode in plain release; do
    flag=
    [ "$mode" = release ] && flag=--release
    # shellcheck disable=SC2086
    if ! IYI_PATH="$REPO_NATIVE/src" "$IYI" build $flag --cross-compile --target wasm32-wasi -o "$WORK_NATIVE/hello_$mode" "$REPO_NATIVE/samples/iyi/hello.iyi" >hello.link 2>&1; then
      cat hello.link
      fail "hello does not compile"
      continue
    fi
    "$CLANG" --target=wasm32-wasi -Wl,--strip-debug "hello_$mode.wasm" -o hello.ld || { fail "wasm-ld refuses hello"; continue; }
    "./good/link_objects$EXE" link hello.own "hello_$mode.wasm" good/start.o || { fail "our linker refuses hello"; continue; }
    want=$(answers hello.ld)
    got=$(answers hello.own)
    own=$(wc -c <hello.own | tr -d ' ')
    theirs=$(wc -c <hello.ld | tr -d ' ')
    if [ "$got" != "$want" ]; then
      fail "hello ($mode) answers '$got' linked by us and '$want' by wasm-ld"
    elif [ "$own" -ge "$theirs" ]; then
      fail "hello ($mode) has $own bytes linked by us and $theirs by wasm-ld"
    else
      echo "hello ($mode): the same answers, $own bytes by us, $theirs by wasm-ld"
    fi
  done
fi

# ---- 6 ---------------------------------------------------------------------------------------------------------
echo "== 6. broken copies are caught"
mutations=0
caught=0
# broken LABEL FILE OLD NEW CHECK: the check must fail with the one text of the file replaced, in a copy of it that stands
# first in the search path.
broken() {
  local label=$1 file=$2 old=$3 new=$4 check=$5 tool=link_hand said rc
  [ "$check" = check_c ] && tool=link_objects
  mutations=$((mutations + 1))
  rm -rf "$WORK/broken"
  mkdir -p "$WORK/broken/src/$(dirname "$file")"
  cp "$REPO/src/$file" "$WORK/broken/src/$file"
  if ! "$PY" - "$WORK_NATIVE/broken/src/$file" "$old" "$new" <<'PY'
import sys
path, old, new = sys.argv[1:]
with open(path, encoding="utf-8", newline="") as source:
    text = source.read()
if old == new or text.count(old) != 1:
    sys.exit(f"the text occurs {text.count(old)} times, not once: {old!r}")
with open(path, "w", encoding="utf-8", newline="") as copy:
    copy.write(text.replace(old, new))
PY
  then
    fail "$label: the copy cannot be broken as written"
    return
  fi
  case "$file" in
    *.ir) mkdir -p broken/tools && cp "good/$tool$EXE" broken/tools/ && said=$("$check" broken/tools "$WORK/broken/src/$file" 2>&1); rc=$? ;;
    *)
      if ! build_tools broken/tools "$WORK_NATIVE/broken/src$PSEP$REPO_NATIVE/src" "$tool"; then
        fail "$label: the broken copy does not build, which proves nothing"
        return
      fi
      said=$("$check" broken/tools 2>&1)
      rc=$?
      ;;
  esac
  if [ "$rc" = 1 ]; then
    caught=$((caught + 1))
    echo "caught: $label ($(printf '%s\n' "$said" | tail -n 1 | cut -c1-140))"
  else
    fail "$label: nothing notices it (status $rc)"
  fi
}
LINK=compiler/native/wasm/link.iyi
OBJECT=compiler/native/wasm/relocatable.iyi
SYMBOLS=compiler/native/wasm/symbols.iyi
if [ "$failed" != 0 ] || [ -z "$WASMTIME" ]; then
  host_limited "broken copies are judged by modules that pass first, under wasmtime"
else
  broken "the first function takes the null pointer's place" "$LINK" '@slot[f] = table.size #' '@slot[f] = table.size - 1 #' check_own_hand
  broken "a function only its address names is not in the table" "$LINK" '@in_table[f] = true if f >= 0' '@in_table[f] = false if f >= 0' check_own_hand
  broken "an address loses its addend" "$LINK" ') + r.addend) & (' ') + 0_i64) & (' check_own_hand
  broken "a stretch of data stands one byte further" "$LINK" 'DATA_START + at.to_i64' 'DATA_START + at.to_i64 + 1_i64' check_own_hand
  broken "data is not aligned" "$LINK" 'at = align_address(at, s.align.to_i64)' 'at = align_address(at, 1_i64)' check_own_hand
  broken "zero data stands outside what __data_end bounds" "$LINK" '    @data_end = at' '    @data_end = at - 16_i64' check_own_hand
  broken "no room for the stack" "$LINK" ' + @options.stack_bytes, ' ', ' check_own_hand
  broken "the stack pointer starts below its top" "$LINK" 'sleb(stack_pointer, signed(@heap_base))' 'sleb(stack_pointer, signed(@heap_base) - 16_i64)' check_own_hand
  broken "a dead function is kept" "$LINK" 'all << f if @reached_function[f]' 'all << f' check_own_hand
  broken "only the first undefined name is told" "$LINK" '@undefined << name unless @undefined.includes?(name)' '@undefined << name if @undefined.empty?' check_own_hand
  broken "a call with another signature is linked" "$LINK" 'if k != symbol && @all.signature(symbol).key' 'if k == symbol && @all.signature(symbol).key' check_own_hand
  broken "two exports of one name" "$LINK" ' || @exports.any? { |e| e[0] == name }' '' check_own_hand
  broken "lines stay where the wide fields had them" "$LINK" '.offset + moved' '.offset' check_own_hand
  broken "local names are shared" "$SYMBOLS" '      next if s.local
      had' '      had' check_own_hand
  broken "runs of locals are counted as one" "$SYMBOLS" 'k == 0 || locals[k - 1] != t' 'k == 0' check_own_hand
  broken "the debug information has no addresses" compiler/native/wasm/debug.iyi '? @addresses[r.symbol] : 0_i64' '? 0_i64 : 0_i64' check_own_hand
  broken "the stack pointer is not exported" "$LINK" 'if @options.export_stack_pointer
      wasm_name' 'if false
      wasm_name' check_own_hand
  if [ -z "$CLANG" ]; then
    host_limited "broken copies of the object file's writer and of the entry need wasi-sdk"
  else
    broken "an object's relocation loses its addend" "$OBJECT" '      sleb(dst, r.addend)
    end' '      sleb(dst, 0_i64)
    end' check_hand_object
    broken "an object's fields hold no index" "$OBJECT" '      function_index(symbol).to_i64' '      0_i64' check_hand_object
    broken "a local symbol of an object is not marked" "$OBJECT" 's.local ? WasmSymbolFlag::LOCAL : 0' 's.local ? 0 : 0' check_hand_object
    broken "an import of an object loses its host module" "$OBJECT" 'wasm_name(dst, host || "env")' 'wasm_name(dst, "env")' check_hand_object
    broken "an export of an object is not marked" "$OBJECT" 'flags | WasmSymbolFlag::EXPORTED if' 'flags | 0 if' check_hand_object
    broken "zero data of an object is not zero data" "$OBJECT" 'dst.size < start + s.size.to_i32' 'dst.size < start' check_hand_object
    broken "a line of an object is placed from the instructions" "$OBJECT" 'head.size + line.offset' 'line.offset - head.size' check_hand_object
    broken "a table of an object names functions one off" "$OBJECT" 'uleb_i(dst, table < 0 ? 8 : 9)' 'uleb_i(dst, 9)' check_hand_object
    broken "the entry is given to wasi-sdk too" compiler/native/link/wasi_link.iyi 'link_with_wasi_sdk(objects, ask' 'link_with_wasi_sdk(all, ask' check_c
    broken "the entry leaves no room for the last pointer" compiler/native/rt/start_wasi.ir 'add i64 %argc64, 1' 'add i64 %argc64, 0' check_c
    broken "many arguments overwrite what is there" compiler/native/rt/start_wasi.ir 'icmp ule i64 %need, %left' 'icmp ule i64 0, %left' check_c
    broken "the entry loses the status" compiler/native/rt/start_wasi.ir '@__wasi_proc_exit(i32 %status)' '@__wasi_proc_exit(i32 1)' check_c
  fi
fi

echo "== summary"
echo "broken copies: $caught of $mutations caught"
if [ "$failed" = 0 ]; then
  echo "native_wasm_link_exercise: passed"
  exit 0
fi
echo "native_wasm_link_exercise: FAILED"
exit 1
