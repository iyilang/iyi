#!/usr/bin/env bash
# Whole programs through the native back end (SPEC 2.2; the back half of stage 1). The hosted compiler types and
# lowers a program with the real prelude and writes its LLVM IR; iyi-ir imports that into the iyi IR; the native back
# end compiles and links it with no LLVM and no host tool. The program must then run as the hosted executable runs.
# This is the proof that the back end carries a real program (the allocator, fibers, IO, thread-locals), separate
# from whether the front end written in iyi can produce that IR yet.
#
# 1. iyi-compile-native and iyi-ir build from source. The first links libSystem alone. iyi-ir is the bridge that
#    reads LLVM IR and links LLVM by design; it is not part of the native build.
# 2. Every samples/iyi/*.iyi and bench/fixtures/native_whole/*.iyi: the hosted build (executable and IR), the
#    import, the native build under the tripwire (bench/lib/tripwire.sh), both executables run with no stdin for at
#    most 30 seconds, stdout and exit status compared. Each program reaches a phase: import (the import refused it),
#    native (the back end refused it), run (it ran and differs), run-equal. A program the hosted compiler does not
#    build is listed and not counted.
#    Floor: bench/native_whole_program.floor, "<program> <phase>". A phase may only rise; a program below its floor
#    or missing from it fails the gate. NATIVE_WHOLE_PROGRAM_RAISE=1 writes the floor from this run, keeping the
#    higher phase.
#    A program whose lib blocks link a framework has it named beside its IR (<p.ir>.imports, SPEC 2.3: bridged IR
#    carries no @[Link]; the names are read from the hosted link command). Its executable must load libSystem, those
#    frameworks and nothing else. 2b: a sidecar naming a library the native floor does not provide is refused by name.
# 3. The compiler builds itself in the back half: the tool's own IR is built by the tool (cn1, a compiler with no
#    LLVM in it), cn1 builds the same IR (cn2), and cn1 and cn2 must be the same bytes; cn2 builds hello to the
#    bytes the tool builds it to.
# 4. The tripwire log is empty.
# 5. Mutation proofs on the pieces a whole program needs that no small fixture did.
#
# On Linux x86_64 and on Windows x86_64 every step also runs for the host's own target, x86_64-unknown-linux-gnu or
# x86_64-pc-windows-msvc, the other two the native back end links: the hosted build for the host, the import,
# `iyi-compile-native --target`, a static ELF that loads nothing or a PE image that imports from the floor's DLLs
# by the linker's table, both executables run and compared. Those rows are "<program>@linux-x86_64 <phase>" and
# "<program>@windows-x86_64 <phase>" in the same floor, exact like darwin's, and each host writes only its own
# rows. The darwin-target object checks every other host makes still run there. What a Windows program build
# refuses, and how it starts, is held on every host by two small IR modules (steps 2f to 2h): the linker reads
# nothing of the host.
#
#   bench/native_whole_program_exercise.sh
#
# The native-darwin job runs it through bench/native_gates.sh. Needs a built compiler (`make`) and LLVM for iyi-ir.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)" || exit 1
cd "$root" || exit 1
REPO="$root"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
# The LLVM bridge takes its version, targets and link flags as build arguments (src/compiler/llvm/lib_llvm.iyi): read
# them for this host once, and pass them to every build of a program that imports the bridge.
LLVM_BRIDGE_ARGS=()
llvm_bridge_text=$(llvm_bridge_build_args) || { echo "FAILED: no LLVM build arguments for this host, see the sentence above"; exit 1; }
while IFS= read -r llvm_arg; do LLVM_BRIDGE_ARGS+=("$llvm_arg"); done <<< "$llvm_bridge_text"
if [ -z "$PY" ]; then echo "a working Python interpreter is required" >&2; exit 1; fi
REPO_NATIVE="$(native_path "$REPO")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
if [ "$HOST_OS" = darwin ]; then
  export PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:"$PATH"
  export LIBRARY_PATH=${LIBRARY_PATH:-/opt/homebrew/opt/bdw-gc/lib}
fi
iyi="$REPO/bin/iyi"
TOOL_SRC=src/compiler/tools/compile_native.iyi
BRIDGE_SRC=src/compiler/tools/ir.iyi
FLOOR=bench/native_whole_program.floor
FIX=bench/fixtures/native_whole

work="$(mktemp -d "${TMPDIR:-/tmp}/native_whole.XXXXXX")" || exit 1
work_native="$(native_path "$work")" || exit 1
trap 'rm -rf "$work"' EXIT

# shellcheck source=bench/lib/tripwire.sh
. bench/lib/tripwire.sh
# shellcheck source=bench/lib/mutation.sh
. bench/lib/mutation.sh
. bench/lib/native_signature.sh
export NATIVE_SIGNATURE_FAILURE_FILE="$work/signature-failure"

failures=0
fail() {
  echo "FAIL: $*"
  failures=$((failures + 1))
}

# Numeric output is a normal exit; signals, timeouts and launch errors stay distinct.
run_bounded() {
  "$PY" - "$(native_path "$1")" "$(native_path "$2")" "$(native_path "$3")" <<'PY'
import os, signal, subprocess, sys
exe, out, err = sys.argv[1:]
try:
    with open(out, "wb") as stdout, open(err, "wb") as stderr:
        proc = subprocess.Popen([exe], stdin=subprocess.DEVNULL, stdout=stdout, stderr=stderr,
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

rank_of() {
  case "$1" in
    none) echo 0 ;;
    import) echo 1 ;;
    native) echo 2 ;;
    run) echo 3 ;;
    run-equal) echo 4 ;;
    *) echo -1 ;;
  esac
}

# build_tools DIR: the tool and the bridge from the tree as it is now.
build_tools() {
  mkdir -p "$1"
  "$iyi" build -o "$(native_path "$1/compile_native$EXE")" "$REPO_NATIVE/$TOOL_SRC" >"$1/build.tool.log" 2>&1 || return 1
  "$iyi" build "${LLVM_BRIDGE_ARGS[@]}" -o "$(native_path "$1/iyi-ir$EXE")" "$REPO_NATIVE/$BRIDGE_SRC" >"$1/build.bridge.log" 2>&1 || return 1
  if [ "$HOST_ID" != darwin-arm64 ]; then
    "$iyi" build -o "$(native_path "$1/native_cg$EXE")" "$REPO_NATIVE/src/compiler/tools/native_cg.iyi" >"$1/build.cg.log" 2>&1 || return 1
    "$iyi" build -o "$(native_path "$1/ir_core$EXE")" "$REPO_NATIVE/src/compiler/tools/ir_core.iyi" >"$1/build.ir_core.log" 2>&1 || return 1
  fi
}

# hosted_of SRC DIR: the hosted executable DIR/hosted and its IR DIR/hosted.ll, with its run recorded, and the
# frameworks its link named in DIR/frameworks (one per line; the hosted link command is the only place bridged IR's
# @[Link] survives, so --verbose prints it and the names are read from there).
hosted_of() {
  mkdir -p "$2"
  if [ "$HOST_ID" = darwin-arm64 ]; then
    "$iyi" build --no-debug --verbose --emit llvm-ir -o "$(native_path "$2/hosted$EXE")" "$(native_path "$REPO/$1")" >"$2/hosted.log" 2>&1 || return 1
    [ -f "$2/hosted.ll" ] || return 1
    awk '{ for (i = 1; i < NF; i++) if ($i == "-framework") print $(i + 1) }' "$2/hosted.log" | sort -u >"$2/frameworks"
    run_bounded "$2/hosted$EXE" "$2/h.out" "$2/h.err" >"$2/h.status"
  else
    "$iyi" build --no-debug --cross-compile --target aarch64-apple-darwin --emit llvm-ir -o "$(native_path "$2/hosted")" "$(native_path "$REPO/$1")" >"$2/hosted.log" 2>&1 || return 1
    [ -f "$2/hosted.ll" ] || return 1
    : >"$2/frameworks"
  fi
}

# import_refusal ERR OUT: why the bridge refused. iyi-ir writes a failure to read the file to stderr and a refusal of
# the import to stdout (`refused: ...`), where the IR would have gone.
import_refusal() {
  local why
  why=$(head -n 1 "$1")
  [ -n "$why" ] || why=$(head -n 1 "$2")
  printf '%s' "$why"
}

# phase_of TOOLS DIR: imports DIR/hosted.ll, builds it natively and runs it; prints the phase reached and, after a
# tab, the first line of the refusal when there is one.
phase_of() {
  local tools="$1" dir="$2"
  if ! "$tools/iyi-ir$EXE" import "$(native_path "$dir/hosted.ll")" >"$dir/p.ir" 2>"$dir/import.err"; then
    printf 'import\t%s\n' "$(import_refusal "$dir/import.err" "$dir/p.ir")"
    return
  fi
  if [ "$HOST_ID" != darwin-arm64 ]; then
    if ! "$tools/ir_core$EXE" verify "$(native_path "$dir/p.ir")" >"$dir/verify.log" 2>&1; then
      printf 'native\tIR verification failed: %s\n' "$(head -n 1 "$dir/verify.log")"
      return
    fi
    if "$tools/native_cg$EXE" obj "$(native_path "$dir/p.ir")" "$(native_path "$dir/native.o")" >"$dir/native.log" 2>&1 && [ -s "$dir/native.o" ] \
        && "$tools/native_cg$EXE" bytes "$(native_path "$dir/native.o")" >"$dir/native.bytes" 2>&1 && grep -q '^section' "$dir/native.bytes"; then
      printf 'object\tDarwin Mach-O object emitted and inspected\n'
    else
      printf 'native\t%s\n' "$(head -n 1 "$dir/native.log")"
    fi
    return
  fi
  # The sidecar of bridged IR (SPEC 2.3): the libraries the program's lib blocks link, beside the IR.
  rm -f "$dir/p.ir.imports"
  [ -s "$dir/frameworks" ] && cp "$dir/frameworks" "$dir/p.ir.imports"
  PATH="$TRIPWIRE_PATH:$PATH" "$tools/compile_native$EXE" "$(native_path "$dir/p.ir")" -o "$(native_path "$dir/native")" >"$dir/native.out" 2>"$dir/native.err"
  local native_rc=$?
  cat "$dir/native.out" "$dir/native.err" >"$dir/native.log"
  printf '%s\n' "$native_rc" >"$dir/native.rc"
  if [ "$native_rc" -ne 0 ]; then
    printf 'native\t%s\n' "$(head -n 1 "$dir/native.log")"
    return
  fi
  # The executable loads libSystem and the frameworks the hosted link named that it calls, and nothing else.
  local libs extra
  libs=$(otool -L "$dir/native" | awk 'NR > 1 { print $1 }')
  extra=$(printf '%s\n' "$libs" | awk -v list="$dir/frameworks" '
    BEGIN { while ((getline name < list) > 0) allowed["/System/Library/Frameworks/" name ".framework/" name] = 1 }
    $0 != "/usr/lib/libSystem.B.dylib" && !($0 in allowed) { print }')
  if [ -n "$extra" ] || ! printf '%s\n' "$libs" | grep -qx '/usr/lib/libSystem.B.dylib'; then
    printf 'native\tthe executable links %s\n' "$(printf '%s' "$libs" | tr '\n' ' ')"
    return
  fi
  local ns
  if ! native_signature_ok "$dir/native"; then
    printf 'native\tinvalid executable signature\n'
    return
  fi
  ns=$(run_bounded "$dir/native" "$dir/n.out" "$dir/n.err")
  printf '%s\n' "$ns" >"$dir/n.status"
  case "$ns:$(cat "$dir/h.status")" in
    *[!0-9:]*|:*) printf 'invalid\tabnormal executable termination: native %s, hosted %s\n' "$ns" "$(cat "$dir/h.status")"; return ;;
  esac
  if [ "$ns" = "$(cat "$dir/h.status")" ] && cmp -s "$dir/h.out" "$dir/n.out"; then
    printf 'run-equal\t\n'
  else
    printf 'run\tstatus %s against the hosted %s; first differing line of stdout: %s\n' "$ns" "$(cat "$dir/h.status")" "$(diff "$dir/h.out" "$dir/n.out" | head -n 2 | tail -n 1)"
  fi
}

# The host's own target, where the native back end links one beside darwin's: x86_64 Linux on a Linux x86_64 host
# and x86_64 Windows on a Windows x86_64 host. The program is built for it and run.
LINUX_TARGET=x86_64-unknown-linux-gnu
LINUX_HOST=linux-x86_64
WINDOWS_TARGET=x86_64-pc-windows-msvc
WINDOWS_HOST=windows-x86_64
runs_linux=0
runs_windows=0
runs_own=0
OWN_TARGET=""
if [ "$HOST_ID" = "$LINUX_HOST" ]; then runs_linux=1; runs_own=1; OWN_TARGET=$LINUX_TARGET; fi
if [ "$HOST_ID" = "$WINDOWS_HOST" ]; then runs_windows=1; runs_own=1; OWN_TARGET=$WINDOWS_TARGET; fi

# own_hosted_of SRC DIR: the hosted executable for this host, DIR/hosted, and its IR DIR/hosted.ll, with its run
# recorded.
own_hosted_of() {
  mkdir -p "$2"
  "$iyi" build --no-debug --emit llvm-ir -o "$(native_path "$2/hosted$EXE")" "$(native_path "$REPO/$1")" >"$2/hosted.log" 2>&1 || return 1
  [ -f "$2/hosted.ll" ] || return 1
  run_bounded "$2/hosted$EXE" "$2/h.out" "$2/h.err" >"$2/h.status"
}

# linux_static_ok EXE: an x86_64 ELF executable with no interpreter and no dynamic section: it loads nothing.
linux_static_ok() {
  readelf -hlW "$1" >"$1.readelf" 2>&1 || return 1
  grep -q 'Machine: *Advanced Micro Devices X86-64' "$1.readelf" || return 1
  ! grep -Eq '^ *(INTERP|DYNAMIC) ' "$1.readelf"
}

# The first instructions of the Windows start code's `__iyi_start` (rt/start_windows_x86_64.ir): `and rsp, -16;
# sub rsp, 32; call`. A PE image names no symbol, so its entry is told by the code it holds.
WINDOWS_ENTRY_CODE=4883e4f04883ec20e8
# windows_image_ok EXE: a PE32+ image as the own linker writes one (fixtures/native_pe/check_pe.py), which imports
# only names the linker's table lists, each from the DLL of the dependency floor it is listed under (so neither
# vcruntime140.dll nor any other C runtime DLL beyond the table's), and is entered at the start code.
windows_image_ok() {
  "$PY" "$(native_path "$REPO/bench/fixtures/native_pe/check_pe.py")" "$(native_path "$1")" \
    --table "$(native_path "$REPO/src/compiler/native/link/pe_imports.iyi")" --entry-code "$WINDOWS_ENTRY_CODE" >"$1.check_pe" 2>&1
}
# own_image_ok EXE: the executable is what the host's own target's link writes.
own_image_ok() {
  if [ "$runs_windows" -eq 1 ]; then windows_image_ok "$1"; else linux_static_ok "$1"; fi
}

# own_phase_of TOOLS DIR: phase_of for the build of DIR/hosted.ll for the host's own target.
own_phase_of() {
  local tools="$1" dir="$2" native_rc ns
  if ! "$tools/iyi-ir$EXE" import "$(native_path "$dir/hosted.ll")" >"$dir/p.ir" 2>"$dir/import.err"; then
    printf 'import\t%s\n' "$(import_refusal "$dir/import.err" "$dir/p.ir")"
    return
  fi
  rm -f "$dir/p.ir.imports" "$dir/native$EXE"
  PATH="$TRIPWIRE_PATH:$PATH" "$tools/compile_native$EXE" "$(native_path "$dir/p.ir")" -o "$(native_path "$dir/native$EXE")" --target "$OWN_TARGET" >"$dir/native.out" 2>"$dir/native.err"
  native_rc=$?
  cat "$dir/native.out" "$dir/native.err" >"$dir/native.log"
  printf '%s\n' "$native_rc" >"$dir/native.rc"
  if [ "$native_rc" -ne 0 ]; then
    printf 'native\t%s\n' "$(head -n 1 "$dir/native.log")"
    return
  fi
  if ! own_image_ok "$dir/native$EXE"; then
    if [ "$runs_windows" -eq 1 ]; then
      printf 'native\tthe executable is not a PE image of the floor entered at the start code: %s\n' "$(head -n 1 "$dir/native$EXE.check_pe")"
    else
      printf 'native\tthe executable is not an x86_64 ELF that loads nothing\n'
    fi
    return
  fi
  ns=$(run_bounded "$dir/native$EXE" "$dir/n.out" "$dir/n.err")
  printf '%s\n' "$ns" >"$dir/n.status"
  case "$ns:$(cat "$dir/h.status")" in
    *[!0-9:]*|:*) printf 'invalid\tabnormal executable termination: native %s, hosted %s\n' "$ns" "$(cat "$dir/h.status")"; return ;;
  esac
  if [ "$ns" = "$(cat "$dir/h.status")" ] && cmp -s "$dir/h.out" "$dir/n.out"; then
    printf 'run-equal\t\n'
  else
    printf 'run\tstatus %s against the hosted %s; first differing line of stdout: %s\n' "$ns" "$(cat "$dir/h.status")" "$(diff "$dir/h.out" "$dir/n.out" | head -n 2 | tail -n 1)"
  fi
}

echo "== 1. build iyi-compile-native and the bridge from source"
tools="$work/tools"
if ! build_tools "$tools"; then
  echo "FAIL: the tools do not build (see $tools)"
  tail -n 20 "$tools"/build.*.log
  exit 1
fi
if [ "$HOST_OS" = darwin ]; then
  libs=$(otool -L "$tools/compile_native$EXE" | awk 'NR > 1 { print $1 }')
  if [ "$libs" = "/usr/lib/libSystem.B.dylib" ]; then
    echo "   iyi-compile-native links only /usr/lib/libSystem.B.dylib"
  else
    fail "iyi-compile-native links: $libs"
  fi
else
  host_limited "whole-program: libSystem inspection requires macOS otool"
fi
if [ "$HOST_ID" != darwin-arm64 ]; then
  host_limited "whole-program: Darwin Mach-O link, signature, runtime comparison and bootstrap execution require macOS arm64"
fi

echo "== 2. every program: hosted IR, import, native build under the tripwire, run, equal to the hosted run"
tripwire_setup "$work/shims" "$work/tripwire.log" || { echo "FAIL: cannot set up the tripwire"; exit 1; }
table="$work/table.txt"
: >"$table"
measured="$work/measured.floor"
: >"$measured"
total=0
equal=0
objects=0
own_total=0
own_equal=0
for src in samples/iyi/*.iyi "$FIX"/*.iyi src/compiler/tools/parse.iyi; do
  [ -f "$src" ] || continue
  n=$(basename "$src" .iyi)
  dir="$work/p/$(dirname "$src" | tr '/' '_')_$n"
  if ! hosted_of "$src" "$dir"; then
    printf '  %-44s HOSTED    the hosted compiler does not build it, or wrote no IR\n' "$src" >>"$table"
    continue
  fi
  total=$((total + 1))
  result=$(phase_of "$tools" "$dir")
  if [ "${result%%$'\t'*}" = run-equal ]; then
    cp "$dir/n.err" "$dir/baseline-n.err"
    cp "$dir/n.status" "$dir/baseline-n.status"
  fi
  phase=${result%%$'\t'*}
  why=${result#*$'\t'}
  [ "$phase" = "run-equal" ] && equal=$((equal + 1))
  [ "$phase" = "object" ] && objects=$((objects + 1))
  printf '  %-44s %-10s %s\n' "$src" "$phase" "$(printf '%s' "$why" | cut -c1-160)" >>"$table"
  printf '%s %s\n' "$src" "$phase" >>"$measured"
  [ "$runs_own" -eq 1 ] || continue
  if ! own_hosted_of "$src" "$dir/own"; then
    printf '  %-44s HOSTED    the hosted compiler does not build it for this host, or wrote no IR\n' "$src@$HOST_ID" >>"$table"
    continue
  fi
  own_total=$((own_total + 1))
  result=$(own_phase_of "$tools" "$dir/own")
  phase=${result%%$'\t'*}
  why=${result#*$'\t'}
  if [ "$phase" = run-equal ]; then
    own_equal=$((own_equal + 1))
    cp "$dir/own/n.err" "$dir/own/baseline-n.err"
    cp "$dir/own/n.status" "$dir/own/baseline-n.status"
  fi
  printf '  %-44s %-10s %s\n' "$src@$HOST_ID" "$phase" "$(printf '%s' "$why" | cut -c1-160)" >>"$table"
  printf '%s %s\n' "$src@$HOST_ID" "$phase" >>"$measured"
done
cat "$table"
if [ "$HOST_ID" = darwin-arm64 ]; then
  echo "   $equal of $total programs run equal to the hosted executable"
else
  echo "   $objects of $total Darwin-target objects emitted and inspected; runtime comparisons are host-limited"
fi
if [ "$runs_own" -eq 1 ]; then
  echo "   $own_equal of $own_total programs built for $OWN_TARGET run equal to the hosted executable"
fi

echo "== 2c. parser and AST exercise over the source corpus"
parser="$work/p/src_compiler_tools_parse"
exercise="$work/p/parser_exercise"
required_phase=run-equal
if [ "$HOST_ID" != darwin-arm64 ]; then required_phase=object; fi
if ! awk -v phase="$required_phase" '$1 == "src/compiler/tools/parse.iyi" && $2 == phase { found = 1 } END { exit !found }' "$measured"; then
  fail "parser bridge did not reach $required_phase"
elif ! hosted_of bench/selfhost_parser_exercise.iyi "$exercise"; then
  fail "hosted parser exercise build failed"
else
  result=$(phase_of "$tools" "$exercise")
  if [ "${result%%$'\t'*}" != "$required_phase" ]; then
    fail "parser exercise did not reach $required_phase: $result"
  elif [ "$HOST_ID" != darwin-arm64 ]; then
    host_limited "whole-program: parser corpus comparisons require macOS arm64 Mach-O execution"
  else
    for pair in "$parser" "$exercise"; do
      if ! bash bench/lib/parse_corpus_diff.sh "$pair/hosted" "$pair/native" >"$pair/corpus.log" 2>&1; then
        grep -E '^(differ |summary:)' "$pair/corpus.log"
        fail "corpus differs for $pair"
      else
        tail -n 1 "$pair/corpus.log"
      fi
    done
  fi
fi
if [ "$runs_windows" -eq 1 ]; then
  # The parser rescues, and the import refuses the exception funclets of an MSVC module by name: its row holds
  # the phase, and there is no executable to read the corpus with.
  echo "   $OWN_TARGET: the parser is held by its floor row: $(awk -v key="src/compiler/tools/parse.iyi@$HOST_ID" '$1 == key { print $2 }' "$measured")"
elif [ "$runs_linux" -eq 1 ]; then
  if ! awk -v key="src/compiler/tools/parse.iyi@$LINUX_HOST" '$1 == key && $2 == "run-equal" { found = 1 } END { exit !found }' "$measured"; then
    fail "the parser built for $LINUX_TARGET did not run equal"
  elif ! own_hosted_of bench/selfhost_parser_exercise.iyi "$exercise/own"; then
    fail "hosted parser exercise build for this host failed"
  else
    result=$(own_phase_of "$tools" "$exercise/own")
    if [ "${result%%$'\t'*}" != run-equal ]; then
      fail "parser exercise built for $LINUX_TARGET did not run equal: $result"
    else
      for pair in "$parser/own" "$exercise/own"; do
        if ! bash bench/lib/parse_corpus_diff.sh "$pair/hosted" "$pair/native" >"$pair/corpus.log" 2>&1; then
          grep -E '^(differ |summary:)' "$pair/corpus.log"
          fail "corpus differs for $pair"
        else
          echo "   $LINUX_TARGET: $(tail -n 1 "$pair/corpus.log")"
        fi
      done
    fi
  fi
fi

echo "== 2a. the floor"
# A row "<program>" is darwin's verdict, a row "<program>@linux-x86_64" is x86_64 Linux's and a row
# "<program>@windows-x86_64" is x86_64 Windows'. A host owns the rows it measures a phase for: it holds them
# exactly and is the only one that writes them. Every other host holds a plain row to an inspected object and
# does not read another host's rows.
row_is_ours() {
  case "$1" in
    *@"$HOST_ID") return 0 ;;
    *@*) return 1 ;;
    *) [ "$HOST_ID" = darwin-arm64 ] ;;
  esac
}
# floor_problems FLOOR MEASURED: one line for each measured program that is off its row, and for each row of this
# host's that was not measured.
floor_problems() {
  local program phase floor
  while read -r program phase; do
    floor=$(awk -v p="$program" '$1 == p { print $2 }' "$1" 2>/dev/null)
    if [ -z "$floor" ]; then
      echo "   NO FLOOR: $program reached $phase and has no row in $FLOOR"
    elif ! row_is_ours "$program"; then
      [ "$phase" = object ] || echo "   BELOW OBJECT: $program reached $phase"
    elif [ "$(rank_of "$phase")" -lt "$(rank_of "$floor")" ]; then
      echo "   BELOW: $program reached $phase, its floor is $floor"
    elif [ "$(rank_of "$phase")" -gt "$(rank_of "$floor")" ]; then
      echo "   RAISE THE FLOOR: $program reached $phase, its floor is $floor"
    fi
  done <"$2"
  [ -f "$1" ] || return 0
  while read -r program phase; do
    case "$program" in '#'* | '') continue ;; esac
    case "$program" in *@*) row_is_ours "$program" || continue ;; esac
    if ! awk -v p="$program" '$1 == p { found = 1 } END { exit !found }' "$2"; then
      echo "   GONE: $program has a floor row and was not measured"
    fi
  done <"$1"
}
owns_rows=0
if [ "$HOST_ID" = darwin-arm64 ] || [ "$runs_own" -eq 1 ]; then owns_rows=1; fi
if [ "${NATIVE_WHOLE_PROGRAM_RAISE:-0}" = "1" ] && [ "$owns_rows" -ne 1 ]; then
  fail "whole-program floors can only be raised on macOS arm64, on Linux x86_64 and on Windows x86_64"
elif [ "${NATIVE_WHOLE_PROGRAM_RAISE:-0}" = "1" ]; then
  # This host's rows from this run, keeping the higher phase; the other host's rows as they are.
  while read -r program phase; do
    case "$program" in '#'* | '') continue ;; esac
    row_is_ours "$program" || printf '%s %s\n' "$program" "$phase"
  done <"$FLOOR" >"$work/kept.rows"
  while read -r program phase; do
    row_is_ours "$program" || continue
    old=$(awk -v p="$program" '$1 == p { print $2 }' "$FLOOR" 2>/dev/null)
    if [ -n "$old" ] && [ "$(rank_of "$old")" -gt "$(rank_of "$phase")" ]; then phase=$old; fi
    printf '%s %s\n' "$program" "$phase"
  done <"$measured" >"$work/ours.rows"
  {
    echo "# whole programs through the native back end: <program> <phase reached>, and <program>@linux-x86_64 or"
    echo "# <program>@windows-x86_64 <phase reached> for the same program built for that host's own target on it."
    echo "# A phase may only rise."
    echo "# Raise with NATIVE_WHOLE_PROGRAM_RAISE=1 bash bench/native_whole_program_exercise.sh (keeps the higher phase)."
    if [ "$HOST_ID" = darwin-arm64 ]; then
      cat "$work/ours.rows" "$work/kept.rows"
    else
      cat "$work/kept.rows" "$work/ours.rows"
    fi
  } >"$work/new.floor"
  cp "$work/new.floor" "$FLOOR"
  echo "   wrote $FLOOR"
fi
floor_problems "$FLOOR" "$measured" >"$work/floor.problems"
below=$(awk 'END { print NR }' "$work/floor.problems")
cat "$work/floor.problems"
if [ "$below" -eq 0 ]; then
  if [ "$HOST_ID" = darwin-arm64 ]; then
    echo "   every program is at its floor"
  else
    [ "$runs_own" -eq 1 ] && echo "   every program built for $OWN_TARGET is at its floor"
    host_limited "whole-program: darwin's floor rows reached inspected objects; their run-equal floors require macOS arm64"
  fi
else
  fail "$below program(s) are off their floor"
fi
# The floor's own check, on copies: a row of this host's lowered, a program measured below its row, and a row taken
# out must each be reported for that program.
if [ "$owns_rows" -eq 1 ]; then
  control_key=$(while read -r program phase; do
    if row_is_ours "$program" && [ "$phase" = run-equal ]; then printf '%s\n' "$program"; break; fi
  done <"$measured")
  if [ -z "$control_key" ]; then
    fail "no program of this host's ran equal, so the floor's check has nothing to be tried on"
  else
    awk -v p="$control_key" '$1 == p { $2 = "native" } { print }' "$FLOOR" >"$work/control.lowered.floor"
    awk -v p="$control_key" '$1 == p { $2 = "native" } { print }' "$measured" >"$work/control.below.measured"
    awk -v p="$control_key" '$1 != p { print }' "$FLOOR" >"$work/control.gone.floor"
    if floor_problems "$work/control.lowered.floor" "$measured" | grep -Fxq "   RAISE THE FLOOR: $control_key reached run-equal, its floor is native" \
        && floor_problems "$FLOOR" "$work/control.below.measured" | grep -Fxq "   BELOW: $control_key reached native, its floor is run-equal" \
        && floor_problems "$work/control.gone.floor" "$measured" | grep -Fq "   NO FLOOR: $control_key reached run-equal"; then
      echo "   caught on copies: a lowered row, a program below its row and a missing row, for $control_key"
    else
      fail "the floor check does not report a lowered row, a program below its row or a missing row for $control_key"
    fi
  fi
fi

echo "== 2b. a library the native floor does not provide is refused by name"
hello_p="$work/p/samples_iyi_hello"
if [ "$HOST_ID" != darwin-arm64 ]; then
  host_limited "whole-program: Bogus framework sidecar refusal occurs at Mach-O link"
elif [ -f "$hello_p/p.ir" ]; then
  mkdir -p "$work/lib"
  cp "$hello_p/p.ir" "$work/lib/p.ir"
  printf 'Bogus\n' >"$work/lib/p.ir.imports"
  if "$tools/compile_native$EXE" "$(native_path "$work/lib/p.ir")" -o "$(native_path "$work/lib/exe")" >"$work/lib/log" 2>&1; then
    fail "a program whose sidecar names the library Bogus was built"
  elif grep -q 'does not provide the framework Bogus' "$work/lib/log" && [ ! -e "$work/lib/exe" ]; then
    echo "   refused: $(head -n 1 "$work/lib/log" | sed 's/^.*p\.ir: //')"
  else
    fail "the refusal does not name the library: $(head -n 1 "$work/lib/log")"
  fi
else
  fail "hello has no imported IR to try an unknown library on"
fi
# The imported IR of hello for the host's own target; the x86_64 Linux checks below read it on a Linux host.
own_hello="$hello_p/own"
linux_hello="$own_hello"
if [ "$runs_linux" -eq 1 ]; then
  if [ -f "$linux_hello/p.ir" ]; then
    mkdir -p "$work/lib-linux"
    cp "$linux_hello/p.ir" "$work/lib-linux/p.ir"
    printf 'Bogus\n' >"$work/lib-linux/p.ir.imports"
    # A library beyond libc's own makes the program one that links libc (-lBogus); the host's linker finds none.
    if "$tools/compile_native$EXE" "$(native_path "$work/lib-linux/p.ir")" -o "$(native_path "$work/lib-linux/exe")" --target "$LINUX_TARGET" >"$work/lib-linux/log" 2>&1; then
      fail "a program for $LINUX_TARGET whose sidecar names the library Bogus was built"
    elif grep -q 'the program links with -lBogus, so it links libc with .*-lBogus' "$work/lib-linux/log" && [ ! -e "$work/lib-linux/exe" ]; then
      echo "   refused for $LINUX_TARGET: $(head -n 1 "$work/lib-linux/log" | sed 's/^.*p\.ir: //')"
    else
      fail "the refusal for $LINUX_TARGET does not name the library: $(head -n 1 "$work/lib-linux/log")"
    fi
  else
    fail "hello has no imported IR for $LINUX_TARGET to try a library on"
  fi
fi

echo "== 2d. a program that calls a C function beyond the C subset links libc for $LINUX_TARGET"
# A C function outside the C subset the static link may take (rt/libc_linux_x86_64.ir) makes the program one that
# links libc, as Go links a program that uses cgo: the host's C compiler driver links its objects with glibc
# (native/link/libc_link.iyi), so the executable has an interpreter, and it runs as the hosted build does.
if [ "$runs_linux" -ne 1 ]; then
  host_limited "whole-program: the x86_64 Linux link is run on Linux x86_64 only"
else
  mkdir -p "$work/calls_c"
  cat >"$work/calls_c/calls_c.iyi" <<'IYI'
@[Unsafe("calls getppid in libc, which the C subset does not have")]
lib LibC
  fun getppid : Int32
end
puts LibC.getppid > 0
IYI
  if ! "$iyi" build --no-debug --emit llvm-ir -o "$(native_path "$work/calls_c/hosted")" "$(native_path "$work/calls_c/calls_c.iyi")" >"$work/calls_c/hosted.log" 2>&1 || [ ! -f "$work/calls_c/hosted.ll" ]; then
    cat "$work/calls_c/hosted.log"
    fail "the hosted compiler does not build the program that calls C"
  elif ! "$tools/iyi-ir$EXE" import "$(native_path "$work/calls_c/hosted.ll")" >"$work/calls_c/p.ir" 2>"$work/calls_c/import.err"; then
    fail "the program that calls C is refused by the import: $(import_refusal "$work/calls_c/import.err" "$work/calls_c/p.ir")"
  elif ! "$tools/compile_native$EXE" "$(native_path "$work/calls_c/p.ir")" -o "$(native_path "$work/calls_c/exe")" --target "$LINUX_TARGET" >"$work/calls_c/log" 2>&1 || [ ! -x "$work/calls_c/exe" ]; then
    fail "a program that calls getppid was not linked with libc: $(head -n 1 "$work/calls_c/log")"
  elif ! readelf -lW "$work/calls_c/exe" 2>/dev/null | grep -q INTERP; then
    fail "a program that calls getppid was linked static, with no interpreter"
  elif [ "$("$work/calls_c/exe" 2>&1)" != true ]; then
    fail "the program that calls getppid prints [$("$work/calls_c/exe" 2>&1 | head -n 1)], not [true]"
  else
    echo "   linked with libc (it has an interpreter), and prints true"
  fi
fi

echo "== 2d2. a program that calls pthread_create itself links libc for $LINUX_TARGET, from its imported IR too"
# The C subset's thread functions serve only the runtime's own threads (IyiThread.start_by_libc and join). IR carries
# no typing, so the tool reads the program's own pthread_ calls from the module (native/driver.iyi ir_thread_call)
# and links glibc: bench/fixtures/libc_pthread_user.iyi then runs as the hosted executable does.
if [ "$runs_linux" -ne 1 ]; then
  host_limited "whole-program: the x86_64 Linux link is run on Linux x86_64 only"
else
  d="$work/pthread_user"
  mkdir -p "$d"
  if ! "$iyi" build --no-debug --emit llvm-ir -o "$(native_path "$d/hosted")" "$REPO_NATIVE/bench/fixtures/libc_pthread_user.iyi" >"$d/hosted.log" 2>&1 || [ ! -f "$d/hosted.ll" ] ||
     ! "$iyi" build --no-debug -o "$(native_path "$d/hosted")" "$REPO_NATIVE/bench/fixtures/libc_pthread_user.iyi" >>"$d/hosted.log" 2>&1 || [ ! -x "$d/hosted" ]; then
    cat "$d/hosted.log"
    fail "the hosted compiler does not build libc_pthread_user"
  elif ! "$tools/iyi-ir$EXE" import "$(native_path "$d/hosted.ll")" >"$d/p.ir" 2>"$d/import.err"; then
    fail "libc_pthread_user is refused by the import: $(import_refusal "$d/import.err" "$d/p.ir")"
  elif ! "$tools/compile_native$EXE" "$(native_path "$d/p.ir")" -o "$(native_path "$d/exe")" --target "$LINUX_TARGET" >"$d/log" 2>&1 || [ ! -x "$d/exe" ]; then
    fail "libc_pthread_user was not built from its IR: $(head -n 1 "$d/log")"
  elif ! readelf -lW "$d/exe" 2>/dev/null | grep -q INTERP; then
    fail "libc_pthread_user, built from its IR, is static: its own pthread_create is the C subset's"
  elif [ "$("$d/exe" 2>&1)" != "$("$d/hosted" 2>&1)" ]; then
    fail "libc_pthread_user built from its IR prints [$("$d/exe" 2>&1 | tr '\n' ' ')], the hosted build [$("$d/hosted" 2>&1 | tr '\n' ' ')]"
  else
    echo "   linked with libc (it has an interpreter), and prints as the hosted build: $("$d/exe" 2>&1 | tr '\n' ' ')"
  fi
fi

echo "== 2e. a module for another architecture's Linux is refused for $LINUX_TARGET by its target"
# check_other_linux TOOL: other_linux.ir is an aarch64 Linux module. Asked to build it for x86_64 Linux, TOOL
# refuses in one line that names the target and writes nothing: elf_program? takes x86_64 Linux and no other
# Linux, so the module never reaches the x86_64 start code, runtime or linker. The tool runs on every host.
# Returns 0 when it is refused so and 1 otherwise.
check_other_linux() {
  local tool=$1 d="$work/other_linux" rc
  mkdir -p "$d"
  rm -f "$d/exe"
  cp "$FIX/other_linux.ir" "$d/p.ir"
  "$tool" "$(native_path "$d/p.ir")" -o "$(native_path "$d/exe")" --target "$LINUX_TARGET" >"$d/log" 2>&1
  rc=$?
  if [ "$rc" -eq 1 ] && [ ! -e "$d/exe" ] && [ "$(tr -d '\r' <"$d/log")" = "iyi-compile-native: $(native_path "$d/p.ir"): the module's target is not $LINUX_TARGET" ]; then
    return 0
  fi
  echo "decisive: an aarch64 Linux module was not refused by its target (exit $rc): $(head -n 1 "$d/log")"
  return 1
}
if check_other_linux "$tools/compile_native$EXE" >"$work/other_linux.check.log" 2>&1; then
  echo "   refused: the module's target is not $LINUX_TARGET"
else
  cat "$work/other_linux.check.log"
  fail "an aarch64 Linux module was taken for an x86_64 Linux program"
fi

# x86_64 Windows, on every host: the PE linker reads no library and nothing of the host, so what a Windows program
# build links, refuses and is entered at is read from two small IR modules wherever the tool runs. Each check
# takes the tool, returns 0 when it holds and 1 with a `decisive:` line when it does not.
# check_windows_main TOOL: windows_main.ir builds into a PE image that imports by the linker's table and is entered
# at the start code; on Windows it runs and exits 7. A refusal with nothing written is the other verdict.
check_windows_main() {
  local tool=$1 d="$work/windows_main" rc ns
  rm -rf "$d"
  mkdir -p "$d"
  cp "$FIX/windows_main.ir" "$d/p.ir"
  "$tool" "$(native_path "$d/p.ir")" -o "$(native_path "$d/main.exe")" --target "$WINDOWS_TARGET" >"$d/log" 2>&1
  rc=$?
  if [ "$rc" -eq 1 ] && [ ! -e "$d/main.exe" ]; then
    echo "decisive: the smallest Windows program is refused: $(head -n 1 "$d/log" | tr -d '\r' | sed 's/^.*p\.ir: //')"
    return 1
  fi
  [ "$rc" -eq 0 ] && [ -f "$d/main.exe" ] || { echo "INVALID: unexpected result for the smallest Windows program (exit $rc)"; cat "$d/log"; return 2; }
  if ! windows_image_ok "$d/main.exe"; then
    echo "decisive: $(head -n 1 "$d/main.exe.check_pe" | tr -d '\r' | sed 's/^decisive: //')"
    return 1
  fi
  [ "$runs_windows" -eq 1 ] || return 0
  ns=$(run_bounded "$d/main.exe" "$d/n.out" "$d/n.err")
  [ "$ns" = 7 ] && return 0
  echo "decisive: the smallest Windows program exits $ns, not 7"
  return 1
}
# check_windows_triple TOOL: another Windows triple is refused by the tool's own list of targets, by name.
check_windows_triple() {
  local tool=$1 d="$work/windows_triple" rc
  rm -rf "$d"
  mkdir -p "$d"
  cp "$FIX/windows_main.ir" "$d/p.ir"
  "$tool" "$(native_path "$d/p.ir")" -o "$(native_path "$d/main.exe")" --target x86_64-pc-windows-gnu >"$d/log" 2>&1
  rc=$?
  if [ "$rc" -eq 1 ] && [ ! -e "$d/main.exe" ] && [ "$(tr -d '\r' <"$d/log")" = "iyi-compile-native: the native backend builds aarch64-apple-darwin, $LINUX_TARGET, $WINDOWS_TARGET and wasm32-wasi only, and x86_64-pc-windows-gnu was asked for" ]; then
    return 0
  fi
  echo "decisive: x86_64-pc-windows-gnu was not refused by name (exit $rc): $(head -n 1 "$d/log" | tr -d '\r')"
  return 1
}
# check_windows_unlisted TOOL: a call of a function the import table lists under no DLL is refused by its name.
check_windows_unlisted() {
  local tool=$1 d="$work/windows_unlisted" rc
  rm -rf "$d"
  mkdir -p "$d"
  cp "$FIX/windows_unlisted_import.ir" "$d/p.ir"
  "$tool" "$(native_path "$d/p.ir")" -o "$(native_path "$d/beep.exe")" --target "$WINDOWS_TARGET" >"$d/log" 2>&1
  rc=$?
  if [ "$rc" -eq 1 ] && [ ! -e "$d/beep.exe" ] && [ "$(tr -d '\r' <"$d/log")" = "iyi-compile-native: $(native_path "$d/p.ir"): undefined symbol Beep, referenced from object 1: no object defines it, and the import table (compiler/native/link/pe_imports) lists it under no DLL of the floor" ]; then
    return 0
  fi
  if [ "$rc" -eq 0 ] && [ -f "$d/beep.exe" ]; then
    echo "decisive: a program that calls Beep, which the import table lists under no DLL, was built"
    return 1
  fi
  echo "INVALID: unexpected result for the unlisted import (exit $rc)"; cat "$d/log"; return 2
}
# check_windows_library TOOL: a library that is not a DLL of the floor, named beside the IR, is refused by name,
# and one that is (kernel32) changes nothing.
check_windows_library() {
  local tool=$1 d="$work/windows_library" rc
  rm -rf "$d"
  mkdir -p "$d"
  cp "$FIX/windows_main.ir" "$d/p.ir"
  printf 'kernel32\n' >"$d/p.ir.imports"
  "$tool" "$(native_path "$d/p.ir")" -o "$(native_path "$d/floor.exe")" --target "$WINDOWS_TARGET" >"$d/floor.log" 2>&1 && [ -f "$d/floor.exe" ] ||
    { echo "INVALID: a program whose sidecar names kernel32 was not built"; cat "$d/floor.log"; return 2; }
  printf 'Bogus\n' >"$d/p.ir.imports"
  "$tool" "$(native_path "$d/p.ir")" -o "$(native_path "$d/bogus.exe")" --target "$WINDOWS_TARGET" >"$d/log" 2>&1
  rc=$?
  if [ "$rc" -eq 1 ] && [ ! -e "$d/bogus.exe" ] && grep -q 'the program links the library Bogus, and an x86_64 Windows program imports from kernel32.dll, ucrtbase.dll, advapi32.dll, ws2_32.dll, crypt32.dll only: the dependency floor' "$d/log"; then
    return 0
  fi
  if [ "$rc" -eq 0 ] && [ -f "$d/bogus.exe" ]; then
    echo "decisive: a Windows program whose sidecar names the library Bogus was built"
    return 1
  fi
  echo "INVALID: unexpected result for a Windows program with a library (exit $rc)"; cat "$d/log"; return 2
}
echo "== 2f. another Windows triple is refused for $WINDOWS_TARGET by name"
if check_windows_triple "$tools/compile_native$EXE" >"$work/windows_triple.check.log" 2>&1; then
  echo "   refused: x86_64-pc-windows-gnu is not a target the tool builds"
else
  cat "$work/windows_triple.check.log"
  fail "x86_64-pc-windows-gnu was taken for a target the native back end builds"
fi
echo "== 2g. for $WINDOWS_TARGET, an import the linker's table does not list and a library outside the floor are refused by name"
if check_windows_unlisted "$tools/compile_native$EXE" >"$work/windows_unlisted.check.log" 2>&1; then
  echo "   refused: undefined symbol Beep: the import table lists it under no DLL of the floor"
else
  cat "$work/windows_unlisted.check.log"
  fail "a Windows program that calls a function outside the import table was not refused by the symbol's name"
fi
if check_windows_library "$tools/compile_native$EXE" >"$work/windows_library.check.log" 2>&1; then
  echo "   refused: the library Bogus; kernel32, a DLL of the floor, is accepted"
else
  cat "$work/windows_library.check.log"
  fail "a Windows program that names a library outside the floor was not refused by its name"
fi
echo "== 2h. the smallest program for $WINDOWS_TARGET: the start code in front, an image of the floor entered at __iyi_start"
if check_windows_main "$tools/compile_native$EXE" >"$work/windows_main.check.log" 2>&1; then
  if [ "$runs_windows" -eq 1 ]; then
    echo "   built, inspected ($(tail -n 1 "$work/windows_main/main.exe.check_pe" | tr -d '\r' | sed 's/^.*main\.exe: //')), and it exits 7"
  else
    echo "   built and inspected: $(tail -n 1 "$work/windows_main/main.exe.check_pe" | sed 's/^.*main\.exe: //')"
    host_limited "whole-program: an x86_64 Windows program runs on Windows x86_64 only; this host builds and inspects the image"
  fi
else
  cat "$work/windows_main.check.log"
  fail "the smallest Windows program is not built into an image of the floor entered at the start code"
fi

echo "== 3. the compiler builds itself in the back half"
self="$work/self"
mkdir -p "$self/a" "$self/b" "$self/h1" "$self/h2"
hello_dir="$work/p/samples_iyi_hello"
if [ "$HOST_ID" != darwin-arm64 ]; then
  if ! hosted_of "$TOOL_SRC" "$self"; then
    cat "$self/hosted.log"
    fail "the hosted compiler wrote no Darwin IR for $TOOL_SRC"
  elif ! "$tools/iyi-ir$EXE" import "$(native_path "$self/hosted.ll")" >"$self/cn.ir" 2>"$self/import.err"; then
    fail "the tool's own IR is refused by the import: $(import_refusal "$self/import.err" "$self/cn.ir")"
  elif ! "$tools/ir_core$EXE" verify "$(native_path "$self/cn.ir")" >"$self/verify.log" 2>&1; then
    cat "$self/verify.log"
    fail "the tool's own imported IR failed verification"
  elif ! "$tools/native_cg$EXE" obj "$(native_path "$self/cn.ir")" "$(native_path "$self/cn.o")" >"$self/a.log" 2>&1 || [ ! -s "$self/cn.o" ]; then
    cat "$self/a.log"
    fail "the tool's own Darwin object was not emitted"
  elif ! "$tools/native_cg$EXE" bytes "$(native_path "$self/cn.o")" >"$self/cn.bytes" 2>&1 || ! grep -q '^section' "$self/cn.bytes"; then
    fail "the tool's Darwin object could not be inspected"
  else
    echo "   tool IR imported and its Darwin object inspected"
  fi
  host_limited "whole-program: cn1/cn2 execution and byte-identical bootstrap require macOS arm64"
elif ! "$iyi" build --no-debug --emit llvm-ir -o "$(native_path "$self/hosted")" "$REPO_NATIVE/$TOOL_SRC" >"$self/hosted.log" 2>&1 || [ ! -f "$self/hosted.ll" ]; then
  fail "the hosted compiler wrote no IR for $TOOL_SRC"
elif ! "$tools/iyi-ir$EXE" import "$(native_path "$self/hosted.ll")" >"$self/cn.ir" 2>"$self/import.err"; then
  fail "the tool's own IR is refused by the import: $(import_refusal "$self/import.err" "$self/cn.ir")"
elif ! PATH="$TRIPWIRE_PATH:$PATH" "$tools/compile_native$EXE" "$(native_path "$self/cn.ir")" -o "$(native_path "$self/a/cn")" >"$self/a.log" 2>&1; then
  fail "the tool does not build its own IR: $(head -n 1 "$self/a.log")"
elif ! native_signature_ok "$self/a/cn"; then
  fail "cn1 has an invalid signature"
elif ! PATH="$TRIPWIRE_PATH:$PATH" "$self/a/cn" "$self/cn.ir" -o "$self/b/cn" >"$self/b.log" 2>&1; then
  fail "the natively built tool does not build its own IR: $(head -n 1 "$self/b.log")"
else
  cn_libs=$(otool -L "$self/a/cn" | awk 'NR > 1 { print $1 }')
  [ "$cn_libs" = "/usr/lib/libSystem.B.dylib" ] || fail "the natively built tool links: $cn_libs"
  if cmp -s "$self/a/cn" "$self/b/cn"; then
    echo "   cn1 (built by the tool) and cn2 (built by cn1) are the same $(wc -c <"$self/a/cn" | tr -d ' ') bytes, with no LLVM linked"
  else
    fail "cn1 and cn2 differ: the natively built compiler does not compile as the hosted-built one does"
  fi
  if [ -f "$hello_dir/p.ir" ]; then
    "$tools/compile_native$EXE" "$(native_path "$hello_dir/p.ir")" -o "$(native_path "$self/h1/hello")" >/dev/null 2>&1
    if native_signature_ok "$self/b/cn"; then
      "$self/b/cn" "$(native_path "$hello_dir/p.ir")" -o "$(native_path "$self/h2/hello")" >/dev/null 2>&1
    else
      fail "cn2 has an invalid signature"
    fi
    if [ -x "$self/h2/hello" ] && cmp -s "$self/h1/hello" "$self/h2/hello"; then
      echo "   cn2 builds hello to the bytes the tool builds it to"
    else
      fail "cn2 does not build hello to the tool's bytes"
    fi
  else
    fail "hello's IR is missing, so cn2 was not exercised"
  fi
fi
if [ "$runs_linux" -eq 1 ]; then
  # The tool's IR for this host comes from the hosted IR through the import, which alone takes ten minutes.
  host_limited "whole-program: the tool is not built for $LINUX_TARGET by itself; the import of its hosted IR takes ten minutes"
fi

echo "== 4. the tripwire"
if [ "$HOST_ID" != darwin-arm64 ] && [ "$runs_linux" -ne 1 ]; then
  host_limited "whole-program tripwire: no native link was run; POSIX shims do not intercept native Windows launches"
elif tripwire_fired "$work/tripwire.log"; then
  fail "a host tool was run during a native build: $(head -n 3 "$work/tripwire.log")"
else
  echo "   no host tool ran"
fi

echo "== 5. mutation proofs"
mut_checked=0
mut_caught=0
mut_limited=0
prove_whole_mutation() {
  mut_checked=$((mut_checked + 1))
  if prove_mutation "$@"; then
    mut_caught=$((mut_caught + 1))
    return 0
  fi
  return 1
}

# A direct TLS operand, imported from LLVM IR, avoids writing through the
# deliberately wrong address. The return code observes the loaded value.
prepare_tls_operand() {
  mkdir -p "$work/tls"
  cat >"$work/tls/hosted.ll" <<'IR'
target triple = "aarch64-apple-darwin"
target datalayout = "e-m:o-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-n32:64-S128-Fn32"
@probe = internal thread_local(localexec) global i64 42, align 8
define i32 @main() {
entry:
  %value = load i64, ptr @probe, align 8
  %wrong = icmp ne i64 %value, 42
  %result = zext i1 %wrong to i32
  ret i32 %result
}
IR
  if ! "$tools/iyi-ir$EXE" import "$work_native/tls/hosted.ll" >"$work/tls/p.ir" 2>"$work/tls/import.err"; then
    echo "INVALID: read-only TLS LLVM IR did not import"; cat "$work/tls/import.err"; return 2
  fi
  if ! PATH="$TRIPWIRE_PATH:$PATH" "$tools/compile_native$EXE" "$work_native/tls/p.ir" -o "$work_native/tls/baseline" >"$work/tls/build.out" 2>"$work/tls/build.err"; then
    echo "INVALID: read-only TLS baseline did not build"; cat "$work/tls/build.out" "$work/tls/build.err"; return 2
  fi
  native_signature_ok "$work/tls/baseline" || return 2
  local rc
  rc="$(run_bounded "$work/tls/baseline" "$work/tls/baseline.out" "$work/tls/baseline.err")"
  if [ "$rc" != 0 ] || [ -s "$work/tls/baseline.out" ] || [ -s "$work/tls/baseline.err" ]; then
    echo "INVALID: read-only TLS baseline exited $rc"; cat "$work/tls/baseline.out" "$work/tls/baseline.err"; return 2
  fi
  : >"$work/tls/baseline.ok"
}

check_tls_operand() {
  [ -f "$work/tls/baseline.ok" ] || { echo "INVALID: read-only TLS baseline did not pass"; return 2; }
  if ! "$iyi" build -o "$work_native/tls/mut-tool$EXE" "$REPO_NATIVE/$TOOL_SRC" >"$work/tls/mut-build.log" 2>&1; then
    echo "INVALID: TLS mutant compiler did not build"; cat "$work/tls/mut-build.log"; return 2
  fi
  if ! PATH="$TRIPWIRE_PATH:$PATH" "$work/tls/mut-tool$EXE" "$work_native/tls/p.ir" -o "$work_native/tls/mutant" >"$work/tls/mut.out" 2>"$work/tls/mut.err"; then
    echo "INVALID: TLS mutant fixture did not build"; cat "$work/tls/mut.out" "$work/tls/mut.err"; return 2
  fi
  native_signature_ok "$work/tls/mutant" || return 2
  local rc
  rc="$(run_bounded "$work/tls/mutant" "$work/tls/run.out" "$work/tls/run.err")"
  if [ -s "$work/tls/run.out" ] || [ -s "$work/tls/run.err" ]; then
    echo "INVALID: TLS mutant produced unexpected output"; cat "$work/tls/run.out" "$work/tls/run.err"; return 2
  fi
  case "$rc" in
    0) return 0 ;;
    1) echo "decisive: the read-only TLS operand no longer reads 42"; return 1 ;;
    *) echo "INVALID: TLS mutant terminated with $rc"; return 2 ;;
  esac
}

# still_runs TOOL PROGRAM: rebuilds the one tool the mutated file belongs to (native: iyi-compile-native; bridge:
# iyi-ir) from the tree as it is now, takes the other as step 1 built it, and requires PROGRAM to still run equal.
# Each mutation names the program that exercises the mutated piece: hello (thread-locals, naked functions, constant
# expressions, conventions, numbered parameters), a result wider than the result registers, a global whose name
# holds a quote, and cores (two frameworks named beside its IR). Step 2 is the check on the unmutated tree.
still_runs() {
  local which="$1" src="$2" t="$work/mut-tools" dir result
  rm -rf "$t"
  mkdir -p "$t"
  if [ "$which" = bridge ]; then
    cp "$tools/compile_native$EXE" "$t/compile_native$EXE"
    "$iyi" build "${LLVM_BRIDGE_ARGS[@]}" -o "$(native_path "$t/iyi-ir$EXE")" "$REPO_NATIVE/$BRIDGE_SRC" >"$t/build.bridge.log" 2>&1 || { cat "$t/build.bridge.log"; return 2; }
  else
    cp "$tools/iyi-ir$EXE" "$t/iyi-ir$EXE"
    "$iyi" build -o "$(native_path "$t/compile_native$EXE")" "$REPO_NATIVE/$TOOL_SRC" >"$t/build.tool.log" 2>&1 || { cat "$t/build.tool.log"; return 2; }
  fi
  dir="$work/p/$(dirname "$src" | tr '/' '_')_$(basename "$src" .iyi)"
  [ -f "$dir/hosted.ll" ] || { echo "INVALID: no hosted IR for $src ($dir/hosted.ll)"; return 2; }
  result=$(phase_of "$t" "$dir")
  case "${result%%$'\t'*}" in
    run-equal) return 0 ;;
    run)
      local rc baseline_panic
      rc=$(cat "$dir/n.status")
      case "$rc" in ''|*[!0-9]*) echo "INVALID: abnormal fixture termination: $rc"; cat "$dir/n.err"; return 2 ;; esac
      if grep -Eiq 'panic|segmentation|bus error|illegal instruction|abort' "$dir/n.err"; then
        baseline_panic="$(head -n 1 "$dir/baseline-n.err")"
        if [ "$src" != "$FIX/float_to_int.iyi" ] ||
           [ "$baseline_panic" != 'iyi: panic: arithmetic overflow' ] ||
           [ "$(head -n 1 "$dir/n.err")" != "$baseline_panic" ] ||
           [ "$rc" != "$(cat "$dir/baseline-n.status")" ] ||
           ! grep -Fq '*FloatToInt^FloatToInt::f64_i32<Float64>:Int32' "$dir/baseline-n.err" ||
           ! grep -Fq '*FloatToInt^FloatToInt::f64_i32<Float64>:Int32' "$dir/n.err" ||
           [ "$(awk 'END { print NR }' "$dir/h.out")" != "$(awk 'END { print NR }' "$dir/n.out")" ]; then
          echo "INVALID: fixture did not reach its baseline terminal panic"; cat "$dir/n.err"; return 2
        fi
      elif ! cmp -s "$dir/baseline-n.err" "$dir/n.err"; then
        echo "INVALID: fixture stderr differs from its passing baseline"; cat "$dir/n.err"; return 2
      fi
      echo "decisive: $result"
      return 1
      ;;
    native)
      local prefix="iyi-compile-native: $(native_path "$dir/p.ir"): " message line text symbol
      if [ "$(cat "$dir/native.rc" 2>/dev/null)" = 1 ] &&
         ! grep -Eiq '^iyi: panic:|segmentation|bus error|illegal instruction|abort' "$dir/native.log"; then
        case "$label" in
          "a def imported with the C convention")
            if grep -Fxq "${prefix}in function *IyiRoots::each_register_root<Proc(UInt64, Nil)>:Nil: @*IyiRoots::each_register_root<Proc(UInt64, Nil)>:Nil uses the C convention but takes %\"->\"" "$dir/native.err" &&
               grep -Fxq "${prefix}the IR is not well formed" "$dir/native.err" &&
               grep -Fq '*IyiRoots::each_register_root<Proc(UInt64, Nil)>:Nil' "$dir/p.ir"; then
              echo "decisive: hello's each_register_root rejects the C convention"; return 1
            fi ;;
          "a ret after a naked function's template is refused")
            if grep -Fq 'a ret is refused' "$dir/native.err"; then echo "decisive: expected naked return refusal"; return 1; fi ;;
          "wide unsigned division helper is absent")
            if grep -Fxq "${prefix}*UInt128#//<UInt128>:UInt128: symbol __iyi_native_udivti3 is not in the module's symbol table" "$dir/native.err" &&
               grep -Fq '*UInt128#//<UInt128>:UInt128' "$dir/p.ir"; then
              echo "decisive: wide_division's UInt128 division lacks __iyi_native_udivti3"; return 1
            fi ;;
          "a wide internal result is never passed in memory")
            if grep -Fxq "${prefix}__iyi_main: an internal result needs more than 8 integer registers" "$dir/native.err" &&
               grep -Fq '__iyi_main' "$dir/p.ir"; then
              echo "decisive: wide_result's __iyi_main needs more than 8 integer registers"; return 1
            fi ;;
          "a quote escaped in a name ends the name"|"a numbered parameter is taken as a name")
            message="$(grep -F "${prefix}line " "$dir/native.err" | head -n 1)"
            line="$(printf '%s\n' "$message" | awk 'match($0, /line [0-9]+:/) { s = substr($0, RSTART + 5, RLENGTH - 6); print s }')"
            text="$(awk -v n="$line" 'NR == n { print; exit }' "$dir/p.ir")"
            if [ "$label" = "a quote escaped in a name ends the name" ]; then
              if [ "$message" = "${prefix}line $line: expected \`,\` but found the end of the line" ] &&
                 printf '%s\n' "$text" | grep -Fq '@"' &&
                 printf '%s\n' "$text" | grep -Fq '\"'; then
                echo "decisive: quoted_name IR line $line contains the escaped global name"; return 1
              fi
            else
              symbol="$(printf '%s\n' "$message" | awk -F 'no unnamed value | in this function' '{print $2}')"
              case "$symbol" in
                %[0-9]*) if [ "$message" = "${prefix}line $line: no unnamed value $symbol in this function" ] &&
                             printf '%s\n' "$text" | grep -Fq -- "$symbol"; then
                  echo "decisive: hello IR line $line uses $symbol"; return 1
                fi ;;
              esac
            fi ;;
          "a library named beside the IR is not loaded")
            message="$(grep -F "${prefix}undefined symbol " "$dir/native.err" | head -n 1)"
            symbol="$(printf '%s\n' "$message" | awk -F 'undefined symbol |: no object defines it' '{print $2}')"
            if [ "$message" = "${prefix}undefined symbol $symbol: no object defines it, and this system's libSystem does not export it" ] &&
               grep -Fq "$symbol" "$dir/p.ir" &&
               { case "$symbol" in CF*|kCF*) grep -Fxq CoreFoundation "$dir/frameworks" ;; Sec*|kSec*) grep -Fxq Security "$dir/frameworks" ;; *) false ;; esac; }; then
              echo "decisive: cores' framework symbol $symbol is unavailable without its sidecar"; return 1
            fi ;;
        esac
      fi
      echo "INVALID: unexpected native refusal for $src"; cat "$dir/native.log"; return 2
      ;;
    *) echo "INVALID: unexpected mutation result for $src: $result"; cat "$dir/import.err"; return 2 ;;
  esac
}
unmutated=1
for src in samples/iyi/hello.iyi "$FIX/wide_result.iyi" "$FIX/wide_division.iyi" "$FIX/float_to_int.iyi" "$FIX/quoted_name.iyi" samples/iyi/cores.iyi; do
  awk -v p="$src" '$1 == p && $2 == "run-equal" { found = 1 } END { exit !found }' "$measured" || unmutated=0
done
if [ "$HOST_ID" != darwin-arm64 ]; then
  while IFS= read -r mutation; do
    mut_limited=$((mut_limited + 1))
    host_limited "whole-program mutation: $mutation requires Darwin runtime or native link"
  done <<'LIMITED'
a def imported with the C convention
a constant field address loses its offset
a thread-local operand takes the plain symbol address
a ret after a naked function's template is refused
wide unsigned division helper is absent
a wide internal result is never passed in memory
a quote escaped in a name ends the name
a numbered parameter is taken as a name
a library named beside the IR is not loaded
an i8 saturating conversion uses the i16 clamp
the unsigned 128-bit conversion calls the signed helper
the signed 128-bit helper saturates one exponent late
LIMITED
elif [ "$unmutated" -ne 1 ]; then
  fail "a program the mutation proofs read did not run equal on the unmutated tree, so no mutation was run"
else
  status=0
  prepare_tls_operand || status=1
  prove_whole_mutation "a def imported with the C convention" src/compiler/backend/llvm/import.iyi \
    'return CallConv::Iyi if name.starts_with?("*") || name.starts_with?("~")' \
    'return CallConv::C if name.starts_with?("*") || name.starts_with?("~")' -- still_runs bridge samples/iyi/hello.iyi || status=1
  prove_whole_mutation "a constant field address loses its offset" src/compiler/native/const_expr.iyi \
    'off = off + layout.offset_of(cur, n.to_i32)' 'off = off + 0_i64' -- still_runs native samples/iyi/hello.iyi || status=1
  prove_whole_mutation "a thread-local operand takes the plain symbol address" src/compiler/native/aarch64/isel.iyi \
    'return [thread_local_address(g)] if g.tls != TlsModel::None' \
    'return [symbol_address(g.name, false, false)] if g.tls != TlsModel::None' -- check_tls_operand || status=1
  prove_whole_mutation "a ret after a naked function's template is refused" src/compiler/native/aarch64/isel.iyi \
    '      if i.op == Op::Ret
        next
      end' '      if i.op == Op::Ret
        fail("a ret is refused")
        return @mf
      end' -- still_runs native samples/iyi/hello.iyi || status=1
  prove_whole_mutation "wide unsigned division helper is absent" src/compiler/native/driver.iyi \
    '"__iyi_native_udivti3", "__iyi_native_umodti3", "__iyi_native_divti3", "__iyi_native_modti3"].each do |helper|' \
    '"__iyi_native_umodti3", "__iyi_native_divti3", "__iyi_native_modti3"].each do |helper|' -- still_runs native "$FIX/wide_division.iyi" || status=1
  prove_whole_mutation "a wide internal result is never passed in memory" src/compiler/native/lower.iyi \
    'gprs > desc.integer_args.size || fprs > desc.fp_args.size' 'false' -- still_runs native "$FIX/wide_result.iyi" || status=1
  prove_whole_mutation "a quote escaped in a name ends the name" src/compiler/ir/parser.iyi \
    'stop = stop + (line.byte_at(stop) == 92_u8 && stop + 1 < line.bytesize ? 2 : 1)' 'stop = stop + 1' -- still_runs native "$FIX/quoted_name.iyi" || status=1
  prove_whole_mutation "a numbered parameter is taken as a name" src/compiler/ir/parser.iyi \
    'param_names << (written.numeric ? "" : written.text)' 'param_names << written.text' -- still_runs native samples/iyi/hello.iyi || status=1
  prove_whole_mutation "a library named beside the IR is not loaded" src/compiler/tools/compile_native.iyi \
    'names << name unless name.empty? || name.starts_with?("#")' \
    'nil' -- still_runs native samples/iyi/cores.iyi || status=1
  prove_whole_mutation "an i8 saturating conversion uses the i16 clamp" src/compiler/native/aarch64/isel.iyi \
    '    d = clamp_narrow(d, bits, signed) if clamp' '    d = clamp_narrow(d, 16, signed) if clamp' -- still_runs native "$FIX/float_to_int.iyi" || status=1
  prove_whole_mutation "the unsigned 128-bit conversion calls the signed helper" src/compiler/native/aarch64/isel.iyi \
    'call.sym = symbol_index(signed ? "__iyi_native_fptosi_sat_i128" : "__iyi_native_fptoui_sat_i128")' \
    'call.sym = symbol_index("__iyi_native_fptosi_sat_i128")' -- still_runs native "$FIX/float_to_int.iyi" || status=1
  prove_whole_mutation "the signed 128-bit helper saturates one exponent late" src/compiler/native/rt/builtins_text.iyi \
    '%past = icmp uge i64 %exp, 1150' '%past = icmp uge i64 %exp, 1151' -- still_runs native "$FIX/float_to_int.iyi" || status=1
  [ "$status" -eq 0 ] || fail "a mutation was not caught"
fi

# x86_64 Linux: what the program build adds to the darwin one. Each mutant tool builds hello's IR for the target.
# linux_mutant_hello [LIBRARY]: rebuilds iyi-compile-native from the tree as it is now and builds hello with it,
# with LIBRARY named beside the IR when given. Leaves the status, the log and the executable in $work/mut-linux.
linux_mutant_hello() {
  local t="$work/mut-linux"
  rm -rf "$t"
  mkdir -p "$t"
  "$iyi" build -o "$(native_path "$t/compile_native$EXE")" "$REPO_NATIVE/$TOOL_SRC" >"$t/build.log" 2>&1 || { echo "INVALID: the mutant tool did not build"; cat "$t/build.log"; return 2; }
  cp "$linux_hello/p.ir" "$t/p.ir"
  [ -z "${1:-}" ] || printf '%s\n' "$1" >"$t/p.ir.imports"
  PATH="$TRIPWIRE_PATH:$PATH" "$t/compile_native$EXE" "$(native_path "$t/p.ir")" -o "$(native_path "$t/exe")" --target "$LINUX_TARGET" >"$t/log" 2>&1
  printf '%s\n' "$?" >"$t/rc"
}
# linux_mutant_runs_equal: the executable linux_mutant_hello left runs as the hosted hello does.
linux_mutant_runs_equal() {
  local t="$work/mut-linux" ns
  [ "$(cat "$t/rc")" = 0 ] && [ -x "$t/exe" ] && linux_static_ok "$t/exe" || return 1
  ns=$(run_bounded "$t/exe" "$t/n.out" "$t/n.err")
  [ "$ns" = "$(cat "$linux_hello/h.status")" ] && cmp -s "$linux_hello/h.out" "$t/n.out"
}
# check_linux_refusal REASON: 0 when hello still builds and runs equal, 1 when the build is refused with exactly
# REASON and writes nothing.
check_linux_refusal() {
  local t="$work/mut-linux"
  linux_mutant_hello || return 2
  if linux_mutant_runs_equal; then return 0; fi
  if [ "$(cat "$t/rc")" = 1 ] && [ ! -e "$t/exe" ] && [ "$(cat "$t/log")" = "iyi-compile-native: $(native_path "$t/p.ir"): $1" ]; then
    echo "decisive: hello for $LINUX_TARGET is refused: $1"
    return 1
  fi
  echo "INVALID: unexpected result for hello"; cat "$t/log"; return 2
}
# check_linux_entry: 0 when the executable's entry is _start and it runs equal, 1 when the entry is main, which
# runs with no thread pointer and no relocation applied.
check_linux_entry() {
  local t="$work/mut-linux" entry start main
  linux_mutant_hello || return 2
  [ "$(cat "$t/rc")" = 0 ] && [ -x "$t/exe" ] || { echo "INVALID: hello was not built"; cat "$t/log"; return 2; }
  entry=$(readelf -hW "$t/exe" | awk '/Entry point address:/ { print $NF }')
  start=$(readelf -sW "$t/exe" | awk '$NF == "_start" { print $2; exit }')
  main=$(readelf -sW "$t/exe" | awk '$NF == "main" { print $2; exit }')
  [ -n "$entry" ] && [ -n "$start" ] && [ -n "$main" ] || { echo "INVALID: the executable's entry, _start or main is not readable"; return 2; }
  if [ "$((entry))" -eq "$((16#$start))" ]; then
    linux_mutant_runs_equal && return 0
    echo "INVALID: hello enters at _start and does not run equal"; return 2
  fi
  if [ "$((entry))" -eq "$((16#$main))" ]; then
    echo "decisive: the executable's entry $entry is main, not _start"
    return 1
  fi
  echo "INVALID: the executable's entry $entry is neither _start nor main"; return 2
}
# check_linux_library: 0 when hello with the library Bogus named beside it goes to a libc link with -lBogus, which
# fails (under the tripwire the shim stands in for cc), so nothing is written; 1 when it is built.
check_linux_library() {
  local t="$work/mut-linux"
  linux_mutant_hello Bogus || return 2
  if [ "$(cat "$t/rc")" = 1 ] && [ ! -e "$t/exe" ] && grep -q 'the program links with -lBogus, so it links libc with ' "$t/log"; then
    return 0
  fi
  if [ "$(cat "$t/rc")" = 0 ] && [ -x "$t/exe" ]; then
    echo "decisive: a program whose sidecar names the library Bogus was built for $LINUX_TARGET without it"
    return 1
  fi
  echo "INVALID: unexpected result for hello with a library"; cat "$t/log"; return 2
}
# check_other_linux_rebuilt: rebuilds iyi-compile-native from the tree as it is now and holds it to step 2e.
check_other_linux_rebuilt() {
  local t="$work/mut-other"
  rm -rf "$t"
  mkdir -p "$t"
  "$iyi" build -o "$(native_path "$t/compile_native$EXE")" "$REPO_NATIVE/$TOOL_SRC" >"$t/build.log" 2>&1 || { echo "INVALID: the mutant tool did not build"; cat "$t/build.log"; return 2; }
  check_other_linux "$t/compile_native$EXE"
}
# check_linux_pthread_user: rebuilds iyi-compile-native and builds step 2d2's imported IR with it: 0 when the
# executable links libc and prints as the hosted build, 1 when it is static (its own pthread_create the subset's).
check_linux_pthread_user() {
  local t="$work/mut-pthread" d="$work/pthread_user"
  [ -f "$d/p.ir" ] && [ -x "$d/hosted" ] || { echo "INVALID: step 2d2 left no imported IR"; return 2; }
  rm -rf "$t"
  mkdir -p "$t"
  "$iyi" build -o "$(native_path "$t/compile_native$EXE")" "$REPO_NATIVE/$TOOL_SRC" >"$t/build.log" 2>&1 || { echo "INVALID: the mutant tool did not build"; cat "$t/build.log"; return 2; }
  "$t/compile_native$EXE" "$(native_path "$d/p.ir")" -o "$(native_path "$t/exe")" --target "$LINUX_TARGET" >"$t/log" 2>&1 || { echo "INVALID: the build failed"; cat "$t/log"; return 2; }
  if ! readelf -lW "$t/exe" 2>/dev/null | grep -q INTERP; then
    echo "decisive: libc_pthread_user built from its IR is static, and prints [$(timeout 20 "$t/exe" 2>&1 | tr '\n' ' ')]"
    return 1
  fi
  [ "$("$t/exe" 2>&1)" = "$("$d/hosted" 2>&1)" ] && return 0
  echo "INVALID: libc_pthread_user links libc and prints otherwise than hosted"; return 2
}
prove_whole_mutation "any Linux module is taken for an x86_64 Linux program" src/compiler/native/driver.iyi \
  'pub def elf_program?(mod : Module) : Bool
  mod.target.architecture == "x86_64" && mod.target.linux?' 'pub def elf_program?(mod : Module) : Bool
  mod.target.linux?' -- check_other_linux_rebuilt || fail "the mutation that takes any Linux module for an x86_64 Linux program was not caught"
if [ "$runs_linux" -ne 1 ]; then
  while IFS= read -r mutation; do
    mut_limited=$((mut_limited + 1))
    host_limited "whole-program mutation: $mutation requires an x86_64 Linux link and run"
  done <<'LIMITED'
the runtime is compiled under its own target lines, not the program's
the executable's entry is main, not the start code
a library named beside an x86_64 Linux program is left off its libc link
a program's own pthread_create in its imported IR takes the C subset's
the linker's own symbols are not declared for asm templates
LIMITED
elif ! awk -v key="samples/iyi/hello.iyi@$LINUX_HOST" '$1 == key && $2 == "run-equal" { found = 1 } END { exit !found }' "$measured"; then
  fail "hello did not run equal for $LINUX_TARGET on the unmutated tree, so no x86_64 Linux mutation was run"
else
  status=0
  prove_whole_mutation "the runtime is compiled under its own target lines, not the program's" src/compiler/native/driver.iyi \
    '  return builtins_ir unless elf_program?(mod) || pe_program?(mod) # runtime-target-lines' \
    '  return builtins_ir unless pe_program?(mod) # runtime-target-lines' -- check_linux_refusal 'objects for aarch64 and x86_64 cannot link together' || status=1
  prove_whole_mutation "the executable's entry is main, not the start code" src/compiler/native/driver.iyi \
    'LinkOptions.new(identifier, "_start", [] of String)' 'LinkOptions.new(identifier, "main", [] of String)' -- check_linux_entry || status=1
  prove_whole_mutation "a library named beside an x86_64 Linux program is left off its libc link" src/compiler/native/driver.iyi \
    '    libraries.each { |library| args << "-l#{library}" }' '    nil' -- check_linux_library || status=1
  prove_whole_mutation "a program's own pthread_create in its imported IR takes the C subset's" src/compiler/native/driver.iyi \
    '        found = callee.as(Function).name if callee.is_a?(Function) && callee.as(Function).name.starts_with?("pthread_")' \
    '        found = nil' -- check_linux_pthread_user || status=1
  prove_whole_mutation "the linker's own symbols are not declared for asm templates" src/compiler/native/driver.iyi \
    '  if mod.target.architecture == "x86_64" && mod.target.linux?
    exe_link_names.each do |name|' '  if false
    exe_link_names.each do |name|' -- check_linux_refusal "*IyiTlsImage::ehdr_start:UInt64: the asm symbol __ehdr_start is not in the module's symbol table" || status=1
  [ "$status" -eq 0 ] || fail "an x86_64 Linux mutation was not caught"
fi

# x86_64 Windows: what the program build adds. windows_rebuilt CHECK rebuilds iyi-compile-native from the tree as it
# is now and holds it to CHECK, one of the checks of steps 2f to 2h, which read a refusal or the image and so
# measure on every host.
windows_rebuilt() {
  local t="$work/mut-windows"
  rm -rf "$t"
  mkdir -p "$t"
  "$iyi" build -o "$(native_path "$t/compile_native$EXE")" "$REPO_NATIVE/$TOOL_SRC" >"$t/build.log" 2>&1 || { echo "INVALID: the mutant tool did not build"; cat "$t/build.log"; return 2; }
  "$1" "$t/compile_native$EXE"
}
# check_windows_hello [bridge]: the tool, rebuilt (and with `bridge` the bridge too), builds hello's hosted IR for
# Windows into an image that runs as the hosted hello does. Returns 1 when it does not.
check_windows_hello() {
  local t="$work/mut-windows-hello" result
  rm -rf "$t"
  mkdir -p "$t/p"
  "$iyi" build -o "$(native_path "$t/compile_native$EXE")" "$REPO_NATIVE/$TOOL_SRC" >"$t/build.log" 2>&1 || { echo "INVALID: the mutant tool did not build"; cat "$t/build.log"; return 2; }
  if [ "${1:-}" = bridge ]; then
    "$iyi" build "${LLVM_BRIDGE_ARGS[@]}" -o "$(native_path "$t/iyi-ir$EXE")" "$REPO_NATIVE/$BRIDGE_SRC" >"$t/build.bridge.log" 2>&1 || { echo "INVALID: the mutant bridge did not build"; cat "$t/build.bridge.log"; return 2; }
  else
    cp "$tools/iyi-ir$EXE" "$t/iyi-ir$EXE"
  fi
  cp "$own_hello/hosted.ll" "$own_hello/h.out" "$own_hello/h.status" "$t/p/"
  result=$(own_phase_of "$t" "$t/p")
  [ "${result%%$'\t'*}" = run-equal ] && return 0
  echo "decisive: hello for $WINDOWS_TARGET reaches ${result%%$'\t'*}: ${result#*$'\t'}"
  return 1
}
status=0
prove_whole_mutation "a Windows triple the back end has no description for is taken for a target" src/compiler/tools/compile_native.iyi \
  '    windows = target == WINDOWS_TARGET || target == WINDOWS_TARGET_HOSTED' \
  '    windows = target.includes?("windows")' -- windows_rebuilt check_windows_triple || status=1
prove_whole_mutation "the Windows start code's object is not linked" src/compiler/native/driver.iyi \
  '  objects = [start.as(ObjectFile), program.as(ObjectFile), rt.as(ObjectFile)]' \
  '  objects = [program.as(ObjectFile), rt.as(ObjectFile)]' -- windows_rebuilt check_windows_main || status=1
prove_whole_mutation "a Windows executable's entry is main, not the start code" src/compiler/native/driver.iyi \
  'LinkOptions.new(identifier, "__iyi_start", [] of String)) # pe-entry-symbol' \
  'LinkOptions.new(identifier, "main", [] of String)) # pe-entry-symbol' -- windows_rebuilt check_windows_main || status=1
prove_whole_mutation "a Windows program's runtime is compiled under its own target lines, not the program's" src/compiler/native/driver.iyi \
  '  return builtins_ir unless elf_program?(mod) || pe_program?(mod) # runtime-target-lines' \
  '  return builtins_ir unless elf_program?(mod) # runtime-target-lines' -- windows_rebuilt check_windows_main || status=1
prove_whole_mutation "a library outside the floor named beside a Windows program is not refused" src/compiler/native/driver.iyi \
  '      unless pe_floor_library?(library) # pe-library-floor' \
  '      unless true # pe-library-floor' -- windows_rebuilt check_windows_library || status=1
prove_whole_mutation "an import the linker's table lists under no DLL is linked" src/compiler/native/link/pe_exe.iyi \
  '            fail("undefined symbol #{name}, referenced from object #{o}: no object defines it, and the import table (compiler/native/link/pe_imports) lists it under no DLL of the floor")' \
  '            @rk[f] = PeConst::R_BASE' -- windows_rebuilt check_windows_unlisted || status=1
[ "$status" -eq 0 ] || fail "an x86_64 Windows mutation that reads the image or the refusal was not caught"
if [ "$runs_windows" -ne 1 ]; then
  while IFS= read -r mutation; do
    mut_limited=$((mut_limited + 1))
    host_limited "whole-program mutation: $mutation requires an x86_64 Windows run"
  done <<'LIMITED'
the thread's array of thread-local blocks is read at the wrong offset of the thread environment block
a def of an MSVC module is imported with the C convention
LIMITED
elif ! awk -v key="samples/iyi/hello.iyi@$WINDOWS_HOST" '$1 == key && $2 == "run-equal" { found = 1 } END { exit !found }' "$measured"; then
  fail "hello did not run equal for $WINDOWS_TARGET on the unmutated tree, so no x86_64 Windows run mutation was run"
else
  status=0
  prove_whole_mutation "the thread's array of thread-local blocks is read at the wrong offset of the thread environment block" src/compiler/native/amd64/isel.iyi \
    '    m.imm = 88_i64' '    m.imm = 96_i64' -- check_windows_hello || status=1
  prove_whole_mutation "a def of an MSVC module is imported with the C convention" src/compiler/backend/llvm/import.iyi \
    '    return CallConv::Iyi if @ir.target.msvc? && (name.starts_with?(".2A.") || name.starts_with?(".7E.")) # msvc-def-names' \
    '    return CallConv::C if @ir.target.msvc? && (name.starts_with?(".2A.") || name.starts_with?(".7E.")) # msvc-def-names' -- check_windows_hello bridge || status=1
  [ "$status" -eq 0 ] || fail "an x86_64 Windows run mutation was not caught"
fi
echo "mutation summary: $mut_caught/$mut_checked attempted caught; $mut_limited host-limited"

[ ! -e "$NATIVE_SIGNATURE_FAILURE_FILE" ] || fail "a native executable failed signature verification"
echo
if [ "$failures" -eq 0 ]; then
  echo "== ALL NATIVE WHOLE PROGRAM CHECKS PASSED"
  exit 0
fi
echo "== SOME NATIVE WHOLE PROGRAM CHECKS FAILED ($failures)"
exit 1
