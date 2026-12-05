#!/bin/bash
# Native source gate (SPEC 2.2, slice B3). Every compile_* and cg_* fixture is built FROM SOURCE by iyi-compile-native,
# which runs the typed pipeline with the native back end, for the host's own target: no LLVM is linked and no host tool
# runs (bench/lib/tripwire.sh logs and fails ld, cc, clang, gcc, codesign, dsymutil, llvm-config and as).
#
# Reference: the hosted compiler, ./bin/iyi build, of the same program. Each native executable that builds is run, and its
# stdout and exit status must equal the hosted compiler's build.
#
# Every fixture lands in exactly one category:
#   N  run equal to the hosted compiler's build (native vs hosted)
#   G  port gap: the hosted compiler builds and runs it, and the port refuses it by name (exit 1, no executable, an
#      `iyi-compile-native:` line); named with that line in bench/native_source_gaps.<host>.ceiling (each host's native
#      linker has its own gaps), which may only fall
#   S  refused by the hosted compiler too: a shared refusal, not parity with the port
#   P  the port accepts what the hosted compiler refuses: named in bench/native_source.ceiling, which may only fall
#   H  host-limited: the port refuses it at the PE link for a C function outside the import floor
#      (compiler/native/link/pe_imports has no malloc, putchar, exit or puts), and builds its IR, which declares that
#      function: the program itself calls it, so the link and the run are left to Linux and darwin. Named with the
#      function in bench/native_source_link_limited.<host>.ceiling, which may only fall. A fixture the hosted compiler
#      refuses that the port takes to such an IR is P.
#   F  failed: the port's run differs from the hosted build, or the port fails it in any other way than a named refusal
#
# Mutations are made to the SOURCE with bench/lib/mutation.sh, and each must be caught by a check that fails on it.
# A self-check of compare_run is labelled separately: it is not a compiler mutation.

set -u

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then echo "a working Python interpreter is required" >&2; exit 1; fi
REPO_NATIVE="$(native_path "$REPO")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
IYI="$REPO/bin/iyi"
TOOL_SRC="$REPO/src/compiler/tools/compile_native.iyi"
FIXTURES="$REPO/bench/fixtures"
. "$REPO/bench/lib/tripwire.sh"
. "$REPO/bench/lib/mutation.sh"
. "$REPO/bench/lib/native_signature.sh"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-native-source.XXXXXX")" || exit 1
WORK_NATIVE="$(native_path "$WORK")" || exit 1
export NATIVE_SIGNATURE_FAILURE_FILE="$WORK/signature-failure"
trap 'rm -rf "$WORK"' EXIT

status=0

echo "== 1. build the tools from source"
mkdir -p "$WORK/bin" "$WORK/ref" "$WORK/nat"
tool="$WORK/bin/iyi-compile-native$EXE"
# The native back end builds for the host's own target, so every executable it writes runs here.
case "$HOST_ID" in
  darwin-arm64) NATIVE_TARGET=aarch64-apple-darwin ;;
  linux-x86_64) NATIVE_TARGET=x86_64-unknown-linux-gnu ;;
  windows-x86_64) NATIVE_TARGET=x86_64-pc-windows-msvc ;;
  *) echo "FAIL: the native back end has no target for $HOST_ID"; exit 1 ;;
esac
# build_failed LABEL LOG: the log is under $WORK, which is removed on exit, so what the build said is printed here.
build_failed() {
  echo "FAIL: $1 does not build; the build said:"
  grep -v '^ld: warning' "$2" | tail -n 25 | sed 's/^/    /'
  exit 1
}
# A self-check (sections 5 and 6) names the tool it runs: the one this run built, or a stand-in for the port.
if [ -n "${NATIVE_SOURCE_TOOL:-}" ]; then
  tool="$NATIVE_SOURCE_TOOL"
elif ! "$IYI" build -o "$WORK_NATIVE/bin/iyi-compile-native$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" >"$WORK/build.tool.log" 2>&1; then
  build_failed "iyi-compile-native" "$WORK/build.tool.log"
else
  echo "   built iyi-compile-native (native backend) from $TOOL_SRC"
fi

echo "== 2. the native tool links libSystem alone and carries no LLVM symbol"
if [ "$HOST_OS" = darwin ]; then
  tool_libs=$(otool -L "$tool" | awk 'NR > 1 { print $1 }')
  if [ "$tool_libs" = "/usr/lib/libSystem.B.dylib" ]; then
    echo "   only /usr/lib/libSystem.B.dylib"
  else
    echo "FAIL: the native tool links: $tool_libs"
    status=1
  fi
else
  host_limited "native source: the libSystem dependency assertion requires macOS otool"
fi
nm_tool="${NM:-nm}"
if [ "$HOST_OS" = windows ] && [ -z "${NM:-}" ]; then
  nm_tool=$(command -v llvm-nm 2>/dev/null || true)
  if [ -z "$nm_tool" ]; then
    for llvm_root in "${LLVM_PATH:-}" "${ProgramFiles:+$ProgramFiles/LLVM}" "/c/Program Files/LLVM"; do
      [ -n "$llvm_root" ] || continue
      case "$llvm_root" in [A-Za-z]:[\\/]*) llvm_root=$(cygpath -u "$llvm_root") || continue ;; esac
      if [ -x "$llvm_root/bin/llvm-nm.exe" ]; then nm_tool="$llvm_root/bin/llvm-nm.exe"; break; fi
    done
  fi
  if [ -z "$nm_tool" ]; then echo "FAIL: llvm-nm is required to inspect the Windows driver" >&2; exit 1; fi
fi
if ! "$nm_tool" "$(native_path "$tool")" >"$WORK/tool.symbols" 2>"$WORK/tool.nm.err"; then
  cat "$WORK/tool.nm.err"
  echo "FAIL: cannot inspect native tool symbols with $nm_tool"
  status=1
fi
llvm_syms=$(awk '/_?LLVM[A-Za-z]|LibLLVM|Compiler::Llvm/ { n++ } END { print n + 0 }' "$WORK/tool.symbols")
if [ "$llvm_syms" = "0" ]; then
  echo "   no LLVM C-API or Compiler::Llvm symbol in the native tool"
else
  echo "FAIL: the native tool carries $llvm_syms LLVM C-API or Compiler::Llvm symbols"
  status=1
fi

# Prints a numeric status only for a normal exit; a signal or timeout is distinct.
run_fixture() {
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

# compare_run REF EXE LABEL NAME: runs both executables. Requires identical stdout and exit status, and for the built
# executable a valid signature and libSystem alone. Prints one line naming what was compared. Returns 0 only on a match.
compare_run() {
  local ref="$1" exe="$2" label="$3" name="$4" ref_rc exe_rc problems libs
  ref_rc="$(run_fixture "$WORK/ref-run.out" "$WORK/ref-run.err" "$(native_path "$ref")")"
  if [ "$HOST_OS" = darwin ]; then native_signature_ok "${5:-$exe}" || return 1; fi
  if [ "$HOST_OS" = windows ] && { [ "$exe" = "$WORK/selfcheck_status" ] || [ "$exe" = "$WORK/selfcheck_stdout" ]; }; then
    exe_rc="$(run_fixture "$WORK/exe-run.out" "$WORK/exe-run.err" bash "$(native_path "$exe")")"
  else
    exe_rc="$(run_fixture "$WORK/exe-run.out" "$WORK/exe-run.err" "$(native_path "$exe")")"
  fi
  case "$ref_rc:$exe_rc" in
    *[!0-9:]*|:*|*:) echo "FAIL: $name: abnormal termination (hosted $ref_rc, $label $exe_rc)"; cat "$WORK/ref-run.err" "$WORK/exe-run.err"; return 1 ;;
  esac
  if ! cmp -s "$WORK/ref-run.out" "$WORK/exe-run.out" || [ "$ref_rc" != "$exe_rc" ]; then
    echo "FAIL: $name: $label run diverged from the hosted build (exit $exe_rc vs hosted $ref_rc)"
    return 1
  fi
  problems=""
  if [ "$HOST_OS" = darwin ]; then
    native_signature_ok "${5:-$exe}" || problems="$problems codesign;"
    libs=$(otool -L "$exe" | awk 'NR > 1 { print $1 }')
    if [ "$libs" != "/usr/lib/libSystem.B.dylib" ]; then problems="$problems libs=$libs;"; fi
  fi
  if [ -n "$problems" ]; then
    echo "FAIL: $name: $label executable:$problems"
    return 1
  fi
  echo "   $label run equal to hosted: $name (exit $exe_rc)"
  return 0
}

# check_ceiling MEASURED CEILING LABEL: a fixture the run finds that the ceiling does not name fails the gate. A name the
# ceiling lists that the run no longer finds may fall, so it is printed for removal by hand. Names are the first word of each line.
check_ceiling() {
  local measured="$1" ceiling="$2" label="$3" new ceiling_n measured_n
  if [ ! -f "$ceiling" ]; then echo "FAIL: $label: no ceiling at $ceiling"; return 1; fi
  new=$(awk 'NR == FNR { if (NF && $1 !~ /^#/) listed[$1] = 1; next } NF && !($1 in listed) { print "   NEW " $0 }' "$ceiling" "$measured")
  ceiling_n=$(awk '!/^#/ && NF' "$ceiling" | awk 'END { print NR }')
  measured_n=$(awk 'NF' "$measured" | awk 'END { print NR }')
  echo "  $label: $measured_n measured, $ceiling_n in $(basename "$ceiling")"
  if [ -n "$new" ]; then
    echo "$new"
    echo "  FAIL: $label: a fixture the ceiling does not name (above); the ceiling may only fall"
    return 1
  fi
  awk 'NR == FNR { if (NF) seen[$1] = 1; next } !/^#/ && NF && !($1 in seen) { print "   ratchet: " $1 " no longer occurs; remove it from " FILENAME }' "$measured" "$ceiling"
  return 0
}

echo "== 3. every fixture: the hosted reference, then the native column for $NATIVE_TARGET"
tripwire_setup "$WORK/tripwire" "$WORK/tripwire.log" || { echo "FAIL: tripwire setup"; exit 1; }
FIX="${NATIVE_SOURCE_FIXTURES:-$FIXTURES}"
# POSIX shims do not intercept a native Windows launch, so the tripwire watches darwin and Linux builds.
tripwire_path=$TRIPWIRE_PATH:
if [ "$HOST_OS" = windows ]; then tripwire_path=; fi
path_sep=:
if [ "$HOST_OS" = windows ]; then path_sep=';'; fi
total=0
marked_refs=0
n_equal=0
g_gaps=0
s_shared=0
p_accepts=0
h_limited=0
f_failed=0
: >"$WORK/p_measured.txt"
: >"$WORK/g_measured.txt"
: >"$WORK/u_measured.txt"
: >"$WORK/h_measured.txt"
# The hosted reference of a fixture the hosted source checker refuses for a C fun is built from a copy of EVERY fixture
# with the same @[Unsafe] header, so each sibling module the fixture imports is marked too, and so is every file of each
# directory a compile_* or cg_* fixture requires or imports from (`require "./<dir>/..."`, `import <dir>/...`, written
# anywhere in it, a `{% if %}` branch too). Only the header is added, and not to a file whose first statement is already
# its @[Unsafe] mark.
mark_fixture() {
  local rel=${1#"$FIX"/}
  if awk '!/^#/ && NF { found = 1; exit !/^@\[Unsafe\(/ } END { if (!found) exit 1 }' "$1"; then
    cp "$1" "$WORK/marked/$rel"
  else
    { printf '@[Unsafe("fixture declares C functions for the runtime test")]\n'; cat "$1"; } >"$WORK/marked/$rel"
  fi
}
mkdir -p "$WORK/marked"
for g in "$FIX"/*.iyi; do mark_fixture "$g"; done
for d in $(sed -n -e 's|^[[:space:]]*require "\./\([A-Za-z0-9_]*\)/.*|\1|p' -e 's|^[[:space:]]*import \([A-Za-z0-9_]*\)/.*|\1|p' \
  "$FIX"/compile_*.iyi "$FIX"/cg_*.iyi | sort -u); do
  [ -d "$FIX/$d" ] || continue
  mkdir -p "$WORK/marked/$d"
  for g in "$FIX/$d"/*.iyi; do mark_fixture "$g"; done
done
cp -R "$FIX/compile_search_roots" "$WORK/marked/" 2>/dev/null || true
# The first refusal line of a build's log, with the checkout and the scratch copies written as <repo> and <marked>.
# The tool is given native paths, so on Windows it prints the checkout as C:/... or C:\...: separators are written as /
# and both the POSIX and the native form of each path is replaced (paths are read from the environment, so awk does
# not take a backslash as an escape).
hosted_error() {
  awk '/^(Error|iyi-compile-native:)/ { print; exit }' "$1" |
    HE_REPO="$REPO" HE_REPO_NATIVE="$REPO_NATIVE" HE_WORK="$WORK/marked" HE_WORK_NATIVE="$WORK_NATIVE/marked" awk '
    function sub_all(s, from, to,    i, out) {
      gsub(/\\/, "/", from)
      out = ""
      while (from != "" && (i = index(s, from)) > 0) { out = out substr(s, 1, i - 1) to; s = substr(s, i + length(from)) }
      return out s
    }
    { line = $0; gsub(/\\/, "/", line)
      line = sub_all(line, ENVIRON["HE_WORK_NATIVE"], "<marked>"); line = sub_all(line, ENVIRON["HE_WORK"], "<marked>")
      line = sub_all(line, ENVIRON["HE_REPO_NATIVE"], "<repo>"); print sub_all(line, ENVIRON["HE_REPO"], "<repo>") }'
}
# floor_limited NAME FIXTURE: the port refused NAME (exit 1, no executable) at the PE link for a C function that the
# import floor (compiler/native/link/pe_imports) lists under no DLL. The fixture is built to IR instead, and when that
# IR is written and declares the function, the program itself calls it: prints the function's name. Returns 1 for any
# other refusal, and when the IR is not written or does not declare the function.
floor_limited() {
  local n="$1" f="$2" line sym
  [ "$nat_rc" = 1 ] && [ ! -e "$nexe" ] || return 1
  line=$(hosted_error "$WORK/nat/$n.log")
  line=${line%$'\r'}
  case "$line" in
    "iyi-compile-native: link: undefined symbol "*", referenced from object 1: no object defines it, and the import table (compiler/native/link/pe_imports) lists it under no DLL of the floor") ;;
    *) return 1 ;;
  esac
  sym=${line#iyi-compile-native: link: undefined symbol }
  sym=${sym%%,*}
  rm -f "$WORK/nat/$n.ll"
  "$tool" "$(native_path "$f")" -o "$(native_path "$WORK/nat/$n.ll")" --target "$NATIVE_TARGET" --emit ir >"$WORK/nat/$n.ir.log" 2>&1 || return 1
  grep -Eq "^declare .*@$sym\(" "$WORK/nat/$n.ll" 2>/dev/null || return 1
  printf '%s\n' "$sym"
}
for f in "$FIX"/compile_*.iyi "$FIX"/cg_*.iyi; do
  [ -f "$f" ] || continue
  n=$(basename "$f" .iyi)
  total=$((total + 1))
  ref="$WORK/ref/$n$EXE"
  nexe="$WORK/nat/$n$EXE"
  ref_how="as written"
  # A fixture that defines fun main replaces the runtime's start, so the owned collector's heap and its
  # statistics page are never set up and its first allocation faults. Its hosted reference takes
  # -Dgc_none, whose bump allocator needs no start.
  ref_gc=
  grep -q '^fun main' "$f" && ref_gc=-Dgc_none
  # A fixture with a <name>_mark companion has no marked reference: an @[Unsafe] header above its requires ends the
  # entry's header block at line 1, so hosted runs the imported module before the required files. The companion is that
  # marked program, written as a fixture of its own (compile_require_order_mark, compile_require_late_mark).
  if "$IYI" build $ref_gc -o "$(native_path "$ref")" "$(native_path "$f")" >"$WORK/ref/$n.log" 2>&1; then
    ref_ok=1
  elif [ ! -f "$FIX/${n}_mark.iyi" ] && IYI_PATH="$REPO_NATIVE/src$path_sep$(native_path "$FIX")" "$IYI" build $ref_gc -o "$(native_path "$ref")" "$WORK_NATIVE/marked/$n.iyi" >"$WORK/ref/$n.marked.log" 2>&1; then
    ref_ok=1
    ref_how="copy with @[Unsafe] header"
    marked_refs=$((marked_refs + 1))
    echo "$n" >>"$WORK/u_measured.txt"
    echo "   U the hosted reference needs the @[Unsafe] header: $n"
  else
    ref_ok=0
  fi
  rm -f "$nexe"
  PATH="$tripwire_path$PATH" "$tool" "$(native_path "$f")" -o "$(native_path "$nexe")" --target "$NATIVE_TARGET" >"$WORK/nat/$n.log" 2>&1
  nat_rc=$?
  if [ "$nat_rc" = 0 ]; then nat_ok=1; else nat_ok=0; fi

  if [ "$ref_ok" = 0 ]; then
    # The hosted compiler refuses this even with the header. A fixture the port or the native back end accepts is
    # P, named in bench/native_source.ceiling. A fixture that nothing accepts is S, a shared refusal.
    # The hosted compiler's first refusal. Its @[Unsafe] banner is not the program's refusal, so the marked copy's is used
    # then, when a marked copy was built.
    err=$(hosted_error "$WORK/ref/$n.log")
    case "$err" in *"does not check"*) [ -f "$WORK/ref/$n.marked.log" ] && err=$(hosted_error "$WORK/ref/$n.marked.log") ;; esac
    if [ "$nat_ok" = 1 ]; then
      p_accepts=$((p_accepts + 1))
      echo "$n $err" >>"$WORK/p_measured.txt"
      echo "   P port accepts what the hosted compiler refuses: $n: $err"
    elif sym=$(floor_limited "$n" "$f"); then
      p_accepts=$((p_accepts + 1))
      echo "$n $err" >>"$WORK/p_measured.txt"
      echo "   P port accepts what the hosted compiler refuses, to its IR: $n: $err"
      host_limited "$n: its link needs $sym, a C function the PE import floor (compiler/native/link/pe_imports) does not list; the port built its IR, which declares $sym"
    else
      s_shared=$((s_shared + 1))
      echo "   S refused by the hosted compiler and the port: $n: $err"
    fi
    continue
  fi

  # The hosted compiler builds this program (with the header where it needs one) and runs it.
  if [ "$nat_ok" = 1 ]; then
    if compare_run "$ref" "$nexe" "native" "$n"; then
      n_equal=$((n_equal + 1))
    else
      f_failed=$((f_failed + 1))
      echo "FAIL: $n: native run differs from the hosted build ($ref_how)"
    fi
  elif sym=$(floor_limited "$n" "$f"); then
    h_limited=$((h_limited + 1))
    echo "$n $sym" >>"$WORK/h_measured.txt"
    host_limited "$n: its link needs $sym, a C function the PE import floor (compiler/native/link/pe_imports) does not list; the port built its IR, which declares $sym, and the run is compared on Linux and darwin"
  else
    gap_err=$(hosted_error "$WORK/nat/$n.log")
    # A gap is a refusal by name: exit 1, no executable, and the tool's own error line. A crash, a signal, a partly
    # written executable or an unnamed failure is F.
    case "$gap_err" in iyi-compile-native:*) gap_named=1 ;; *) gap_named=0 ;; esac
    if [ "$nat_rc" = 1 ] && [ ! -e "$nexe" ] && [ "$gap_named" = 1 ]; then
      g_gaps=$((g_gaps + 1))
      echo "$n $gap_err" >>"$WORK/g_measured.txt"
      echo "   G port gap (hosted builds and runs it; the port refuses): $n: $gap_err"
    else
      f_failed=$((f_failed + 1))
      echo "FAIL: $n: the port fails it without a named refusal (exit $nat_rc; executable $([ -e "$nexe" ] && echo written || echo absent)); its log ends:"
      tail -n 5 "$WORK/nat/$n.log" | sed 's/^/    /'
    fi
  fi
done

if [ "$HOST_OS" = windows ]; then
  host_limited "native source tripwire: POSIX shims do not intercept native Windows launches"
elif tripwire_fired "$WORK/tripwire.log"; then
  echo "FAIL: a host tool started during a native build:"
  awk '{ print }' "$WORK/tripwire.log"
  status=1
fi
if [ "$f_failed" -ne 0 ]; then status=1; fi
echo "  Native source summary: $n_equal of $total run equal to the hosted compiler's build (native vs hosted); $g_gaps port gaps; $s_shared refused by the hosted compiler too; $p_accepts port accepts what the hosted compiler refuses (P); $h_limited host-limited by the PE import floor (H); $f_failed failed; $marked_refs need the @[Unsafe] header in the hosted reference (U)"

echo "== 3b. ceilings: a count may only fall (G: port gaps; P: the port accepts what the hosted compiler refuses; U: the hosted reference needs the @[Unsafe] header; H: host-limited by the PE import floor)"
G_CEILING="$REPO/bench/native_source_gaps.$HOST_ID.ceiling"
check_ceiling "$WORK/g_measured.txt" "$G_CEILING" "G" || status=1
# A listed gap must still be refused with the line the G ceiling gives (paths compared with / as the separator).
g_changed=$(awk 'NR == FNR { if (NF && $1 !~ /^#/) { gsub(/\\/, "/"); want[$1] = $0 }; next }
  { line = $0; gsub(/\\/, "/", line) } ($1 in want) && want[$1] != line { print "   CHANGED " $0 "\n     (ceiling: " want[$1] ")" }' \
  "$G_CEILING" "$WORK/g_measured.txt")
if [ -n "$g_changed" ]; then
  echo "$g_changed"
  echo "  FAIL: G: a listed gap is refused with another line than the ceiling's (above)"
  status=1
fi
check_ceiling "$WORK/p_measured.txt" "$REPO/bench/native_source.ceiling" "P" || status=1
check_ceiling "$WORK/u_measured.txt" "$REPO/bench/native_source_unsafe.ceiling" "U" || status=1
# H rows are named with the C function their link needs. Only a PE link refuses one, so only a Windows host has an H
# ceiling; on another host the ceiling is empty, and an H row there is new.
H_CEILING="$REPO/bench/native_source_link_limited.$HOST_ID.ceiling"
if [ ! -f "$H_CEILING" ]; then
  H_CEILING="$WORK/$(basename "$H_CEILING")"
  echo "# $HOST_ID links no fixture through the PE import floor" >"$H_CEILING"
fi
check_ceiling "$WORK/h_measured.txt" "$H_CEILING" "H" || status=1
h_changed=$(awk 'NR == FNR { if (NF && $1 !~ /^#/) want[$1] = $0; next } ($1 in want) && want[$1] != $0 { print "   CHANGED " $0 " (ceiling: " want[$1] ")" }' \
  "$H_CEILING" "$WORK/h_measured.txt")
if [ -n "$h_changed" ]; then
  echo "$h_changed"
  echo "  FAIL: H: a listed fixture's link needs another C function than the ceiling's (above)"
  status=1
fi
if [ -n "${NATIVE_SOURCE_NO_SELFCHECK:-}" ]; then exit "$status"; fi

echo "== 4. source mutations: each must be caught by a check that fails on the mutated source"
mut_run=0
mut_caught=0
mut_limited=0
ref_arith="$WORK/ref/compile_arith$EXE"
ref_arith_rc="$(run_fixture "$WORK/ref-arith.out" "$WORK/ref-arith.err" "$(native_path "$ref_arith")")"
if [ "$ref_arith_rc" = 26 ] && compare_run "$ref_arith" "$WORK/nat/compile_arith$EXE" "native" "compile_arith" >/dev/null; then
  : >"$WORK/ref-arith.ok"
else
  echo "FAIL: subtraction mutation baseline did not match the hosted exit 26 (exit $ref_arith_rc)"
  cat "$WORK/ref-arith.err"
  status=1
fi

# (a) the native backend hands linking to cc: a real build must trip the wire.
check_cc_in_native_build() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-a-tool$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" >"$WORK/mut-a.build.log" 2>&1; then
    cat "$WORK/mut-a.build.log"
    return 2
  fi
  : >"$WORK/tripwire.log"
  if ! PATH="$TRIPWIRE_PATH:$PATH" "$WORK/mut-a-tool$EXE" "$REPO_NATIVE/bench/fixtures/compile_arith.iyi" -o "$WORK_NATIVE/mut-a-exe" --target "$NATIVE_TARGET" >"$WORK/mut-a.run.log" 2>&1; then
    cat "$WORK/mut-a.run.log"
    return 2
  fi
  if tripwire_fired "$WORK/tripwire.log"; then echo "decisive: native backend invoked cc"; return 1; fi
  return 0
}
if [ "$HOST_OS" != windows ]; then
mut_run=$((mut_run + 1))
if prove_mutation "backend hands linking to cc" \
  "$REPO/src/compiler/backend/native.iyi" \
  "module compiler/backend/native" \
  "@[Unsafe(\"mutation: calls the host C compiler\")]
module compiler/backend/native

lib LibC
  fun system(cmd : UInt8*) : Int32
end

LibC.system(\"cc -v >/dev/null 2>&1\")" \
  -- check_cc_in_native_build; then
  mut_caught=$((mut_caught + 1))
else
  status=1
fi
else
  mut_limited=$((mut_limited + 1))
  host_limited "native source: the cc tripwire mutation needs POSIX shell command lookup; native Windows uses cmd.exe"
fi

# (b) the subtraction operands swapped where the typed lowering emits wrapping integer subtraction. Both subtractions in
# compile_arith go through that site: ops(5, 3) becomes (8) &* (3 &- 5) = -16 and main returns -16 &- 42 = -58, so the
# exit status moves from 26 to 198 (-58 as an unsigned byte): the status must change, and to exactly that.
check_subtraction_output() {
  local rc
  local result="$WORK/mut-b-exe$EXE"
  [ -f "$WORK/ref-arith.ok" ] || { echo "INVALID: subtraction baseline did not pass"; return 2; }
  if ! "$IYI" build -o "$WORK_NATIVE/mut-b-tool$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" >"$WORK/mut-b.build.log" 2>&1; then
    cat "$WORK/mut-b.build.log"; return 2
  fi
  if ! "$WORK/mut-b-tool$EXE" "$REPO_NATIVE/bench/fixtures/compile_arith.iyi" -o "$(native_path "$result")" --target "$NATIVE_TARGET" >"$WORK/mut-b.run.log" 2>&1; then
    cat "$WORK/mut-b.run.log"; return 2
  fi
  if [ "$HOST_OS" = darwin ]; then native_signature_ok "$result" || return 2; fi
  rc="$(run_fixture "$WORK/mut-b.out" "$WORK/mut-b.err" "$(native_path "$result")")"
  # A Windows process exits with all 32 bits of main's result, so -58 arrives whole and not as its low byte.
  if [ "$HOST_OS" = windows ] && [ "$rc" = "invalid-exit:4294967238" ]; then rc=198; fi
  case "$rc" in
    ''|*[!0-9]*) echo "INVALID: subtraction mutant terminated with $rc"; cat "$WORK/mut-b.err"; return 2 ;;
  esac
  if [ -s "$WORK/mut-b.err" ]; then
    echo "INVALID: subtraction mutant wrote to stderr"; cat "$WORK/mut-b.err"; return 2
  fi
  if cmp -s "$WORK/mut-b.out" "$WORK/ref-arith.out" && [ "$rc" = "$ref_arith_rc" ]; then return 0; fi
  if [ "$ref_arith_rc" = 26 ] && [ "$rc" = 198 ] && cmp -s "$WORK/mut-b.out" "$WORK/ref-arith.out"; then
    echo "decisive: subtraction exits 198 instead of 26"
    return 1
  fi
  echo "unexpected subtraction mutation result: exit $rc"
  return 2
}
mut_run=$((mut_run + 1))
if prove_mutation "the typed lowering swaps subtraction operands" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  "    return low.builder.sub(p1, p2)" \
  "    return low.builder.sub(p2, p1)" \
  -- check_subtraction_output; then
  mut_caught=$((mut_caught + 1))
else
  status=1
fi

# (c) the native linker writes no code signature: codesign must reject the executable it builds.
check_unsigned_executable() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-c-tool$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" >"$WORK/mut-c.build.log" 2>&1; then cat "$WORK/mut-c.build.log"; return 2; fi
  if ! "$WORK/mut-c-tool$EXE" "$REPO_NATIVE/bench/fixtures/compile_arith.iyi" -o "$WORK_NATIVE/mut-c-exe" >"$WORK/mut-c.run.log" 2>&1; then cat "$WORK/mut-c.run.log"; return 2; fi
  if codesign -v --strict "$WORK/mut-c-exe" >/dev/null 2>&1; then return 0; fi
  return 1
}
if [ "$HOST_ID" = darwin-arm64 ]; then
mut_run=$((mut_run + 1))
if prove_mutation "native linker drops the code signature" \
  "$REPO/src/compiler/native/link/macho_exe.iyi" \
  "image[(sig_off + i.to_i64).to_i32] = sig[i]" \
  "image[(sig_off + i.to_i64).to_i32] = 0_u8" \
  -- check_unsigned_executable; then
  mut_caught=$((mut_caught + 1))
else
  status=1
fi
else
  mut_limited=$((mut_limited + 1))
  host_limited "native source: unsigned executable mutation requires macOS codesign and Mach-O linking"
fi

# (d) a patch that changes nothing is refused by name, with exit 3, and does not count.
( prove_mutation "a patch that changes nothing" \
    "$REPO/src/compiler/tools/compile_native.iyi" \
    "CompileNative.run" "CompileNative.run" -- true ) >"$WORK/noop.log" 2>&1
noop_rc=$?
if [ "$noop_rc" = 3 ]; then
  echo "    refused: a patch that changes nothing (exit 3)"
else
  status=1
  echo "FAIL: a patch that changes nothing was not refused (exit $noop_rc)"
fi

# Self-check of compare_run, not a compiler mutation: a native exit status off by one and extra stdout must diverge.
echo "  self-check of compare_run (not a compiler mutation):"
sample_exe="$WORK/nat/compile_arith$EXE"
if ! compare_run "$ref_arith" "$sample_exe" "self-check baseline" "compile_arith" >/dev/null; then
  echo "FAIL: compare_run self-check baseline did not run equal"
  status=1
fi
"$sample_exe" >"$WORK/selfcheck_sample.out" 2>"$WORK/selfcheck_sample.err"
sample_rc=$?
printf '#!/bin/sh\n"%s"\nrc=$?\nexit $((rc + 1))\n' "$sample_exe" >"$WORK/selfcheck_status"
chmod +x "$WORK/selfcheck_status"
bash "$WORK/selfcheck_status" >"$WORK/selfcheck_status.out" 2>"$WORK/selfcheck_status.err"
wrapper_rc=$?
if [ "$wrapper_rc" -ne "$((sample_rc + 1))" ] || ! cmp -s "$WORK/selfcheck_status.out" "$WORK/selfcheck_sample.out"; then
  status=1
  echo "FAIL: exit self-check wrapper did not produce the intended difference"
elif compare_run "$ref_arith" "$WORK/selfcheck_status" "self-check" "exit off by one" "$sample_exe" >/dev/null 2>&1; then
  status=1
  echo "FAIL: compare_run accepted an exit status off by one"
else
  echo "   compare_run diverges on an exit status off by one"
fi
printf '#!/bin/sh\n"%s"\nrc=$?\necho extra-line\nexit $rc\n' "$sample_exe" >"$WORK/selfcheck_stdout"
chmod +x "$WORK/selfcheck_stdout"
{ cat "$WORK/selfcheck_sample.out"; printf 'extra-line\n'; } >"$WORK/selfcheck_expected.out"
bash "$WORK/selfcheck_stdout" >"$WORK/selfcheck_actual.out" 2>"$WORK/selfcheck_stdout.err"
wrapper_rc=$?
if [ "$wrapper_rc" -ne "$sample_rc" ] || ! cmp -s "$WORK/selfcheck_expected.out" "$WORK/selfcheck_actual.out"; then
  status=1
  echo "FAIL: stdout self-check wrapper did not produce the intended difference"
elif compare_run "$ref_arith" "$WORK/selfcheck_stdout" "self-check" "extra stdout" "$sample_exe" >/dev/null 2>&1; then
  status=1
  echo "FAIL: compare_run accepted extra stdout"
else
  echo "   compare_run diverges on extra stdout"
fi

echo "  Mutation summary: $mut_caught/$mut_run attempted caught; $mut_limited host-limited; no-op patch checked separately"
if [ "$mut_caught" -ne "$mut_run" ]; then status=1; fi

if [ -z "${NATIVE_SOURCE_NO_SELFCHECK:-}" ]; then
  echo "== 5. ceiling self-check: a fixture the hosted compiler refuses and the port accepts, not in the ceiling, fails the gate"
  mkdir -p "$WORK/mutfix"
  cp "$FIXTURES/cg_strings.iyi" "$WORK/mutfix/cg_mutant_unlisted.iyi"
  if NATIVE_SOURCE_FIXTURES="$WORK/mutfix" NATIVE_SOURCE_TOOL="$tool" NATIVE_SOURCE_NO_SELFCHECK=1 bash "$0" >"$WORK/selfcheck.log" 2>&1; then
    echo "  FAIL: the gate exited 0 with an unlisted fixture"
    status=1
  elif awk '/NEW cg_mutant_unlisted/ { found = 1 } END { exit !found }' "$WORK/selfcheck.log"; then
    echo "  caught: the ceiling refused the unlisted fixture cg_mutant_unlisted"
  else
    echo "  FAIL: the gate failed, but not on the unlisted fixture"
    status=1
  fi

  echo "== 6. gap self-check: a gap the port stops refusing by name fails the gate, and so does a gap the ceiling does not name"
  # A tool that exits 1 with no iyi-compile-native: line stands in for a port that loses a gap's named refusal.
  mkdir -p "$WORK/gapfix"
  cp "$FIXTURES/cg_closures.iyi" "$WORK/gapfix/cg_closures.iyi"
  printf '#!/bin/sh\necho "segmentation fault" >&2\nexit 1\n' >"$WORK/gap-tool"
  chmod +x "$WORK/gap-tool"
  if NATIVE_SOURCE_FIXTURES="$WORK/gapfix" NATIVE_SOURCE_TOOL="$WORK/gap-tool" NATIVE_SOURCE_NO_SELFCHECK=1 bash "$0" >"$WORK/gapcheck.log" 2>&1; then
    echo "  FAIL: the gate exited 0 with a gap refused without its name"
    status=1
  elif awk '/FAIL: cg_closures: the port fails it without a named refusal/ { found = 1 } END { exit !found }' "$WORK/gapcheck.log"; then
    echo "  caught: cg_closures failed without a named refusal is F"
  else
    echo "  FAIL: the gate failed, but not on the unnamed gap"
    status=1
  fi
  # The same gap under a name the ceiling does not list: the port newly refuses a fixture. cg_call_on_call needs no
  # @[Unsafe] header, so the copy is new to the G ceiling alone.
  rm "$WORK/gapfix/cg_closures.iyi"
  cp "$FIXTURES/cg_call_on_call.iyi" "$WORK/gapfix/cg_mutant_gap.iyi"
  if NATIVE_SOURCE_FIXTURES="$WORK/gapfix" NATIVE_SOURCE_TOOL="$tool" NATIVE_SOURCE_NO_SELFCHECK=1 bash "$0" >"$WORK/gapcheck2.log" 2>&1; then
    echo "  FAIL: the gate exited 0 with a gap the ceiling does not name"
    status=1
  elif awk '/NEW cg_mutant_gap iyi-compile-native:/ { found = 1 } END { exit !found }' "$WORK/gapcheck2.log"; then
    echo "  caught: the gap ceiling refused the unlisted gap cg_mutant_gap"
  else
    echo "  FAIL: the gate failed, but not on the unlisted gap"
    status=1
  fi
  # A listed gap refused by name, but with another line than the ceiling's.
  rm "$WORK/gapfix/cg_mutant_gap.iyi"
  cp "$FIXTURES/cg_call_on_call.iyi" "$WORK/gapfix/cg_call_on_call.iyi"
  printf '#!/bin/sh\necho "iyi-compile-native: bodies: BUG: node has no type" >&2\nexit 1\n' >"$WORK/gap-tool2"
  chmod +x "$WORK/gap-tool2"
  if NATIVE_SOURCE_FIXTURES="$WORK/gapfix" NATIVE_SOURCE_TOOL="$WORK/gap-tool2" NATIVE_SOURCE_NO_SELFCHECK=1 bash "$0" >"$WORK/gapcheck3.log" 2>&1; then
    echo "  FAIL: the gate exited 0 with a gap refused by another line"
    status=1
  elif awk '/CHANGED cg_call_on_call iyi-compile-native: bodies: BUG/ { found = 1 } END { exit !found }' "$WORK/gapcheck3.log"; then
    echo "  caught: cg_call_on_call refused with another line than the ceiling's"
  else
    echo "  FAIL: the gate failed, but not on the changed refusal line"
    status=1
  fi

  echo "== 7. link floor self-check: a fixture host-limited by the PE import floor that the H ceiling does not name fails the gate, and a PE link refusal is H only when the IR declares the C function"
  # The stand-in refuses every link for putchar, as the PE linker does, and writes an IR that declares putchar, or for
  # a fixture named *_other only abort. Both copies are cg_call_on_call, which the hosted compiler builds as written.
  mkdir -p "$WORK/floorfix"
  cp "$FIXTURES/cg_call_on_call.iyi" "$WORK/floorfix/cg_mutant_floor.iyi"
  cp "$FIXTURES/cg_call_on_call.iyi" "$WORK/floorfix/cg_mutant_floor_other.iyi"
  cat >"$WORK/floor-tool" <<'SH'
#!/bin/sh
src=$1 out= emit=
while [ $# -gt 0 ]; do case "$1" in -o) out=$2; shift ;; --emit) emit=1 ;; esac; shift; done
case "$src" in *_other.iyi) decl=abort ;; *) decl=putchar ;; esac
if [ -n "$emit" ]; then printf 'declare external i32 @%s(i32)\n' "$decl" >"$out"; exit 0; fi
echo "iyi-compile-native: link: undefined symbol putchar, referenced from object 1: no object defines it, and the import table (compiler/native/link/pe_imports) lists it under no DLL of the floor" >&2
exit 1
SH
  chmod +x "$WORK/floor-tool"
  if NATIVE_SOURCE_FIXTURES="$WORK/floorfix" NATIVE_SOURCE_TOOL="$WORK/floor-tool" NATIVE_SOURCE_NO_SELFCHECK=1 bash "$0" >"$WORK/floorcheck.log" 2>&1; then
    echo "  FAIL: the gate exited 0 with an unlisted host-limited fixture"
    status=1
  else
    if awk '/NEW cg_mutant_floor putchar$/ { found = 1 } END { exit !found }' "$WORK/floorcheck.log"; then
      echo "  caught: the H ceiling refused the unlisted host-limited fixture cg_mutant_floor"
    else
      echo "  FAIL: the unlisted host-limited fixture cg_mutant_floor was not refused by the H ceiling"
      status=1
    fi
    if awk '/NEW cg_mutant_floor_other iyi-compile-native: link: undefined symbol putchar,/ { found = 1 } END { exit !found }' "$WORK/floorcheck.log"; then
      echo "  caught: cg_mutant_floor_other, whose IR does not declare putchar, is a gap the G ceiling does not name"
    else
      echo "  FAIL: cg_mutant_floor_other, whose IR does not declare putchar, was not counted as a gap"
      status=1
    fi
  fi
fi

if [ -e "$NATIVE_SIGNATURE_FAILURE_FILE" ]; then status=1; fi
echo
if [ "$status" -eq 0 ]; then
  echo "ALL NATIVE SOURCE CHECKS PASSED!"
else
  echo "SOME NATIVE SOURCE CHECKS FAILED"
  exit 1
fi
