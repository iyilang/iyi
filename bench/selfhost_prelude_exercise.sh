#!/usr/bin/env bash
# Proves that the self-host compiler (iyi-compile-native, the typed pipeline) compiles the real prelude files
# (src/iyi/*.iyi), measures the compilation phase reached by each file (parse, declarations, bodies, lower, verify,
# native, link), enforces a committed floor per file to prevent regressions, and proves the gate can fail under guarded
# mutation.
#
# Each file is probed as the root of its own require closure, with no prelude, as the shipped compiler compiles it
# with --prelude=empty: `iyi-compile-native <file> --probe-phase --target <host's own target>`. prelude.iyi's row is
# therefore the whole prelude, the same probe selfhost_prelude_whole_exercise.sh measures, and shares its floor. A
# file that needs a type another prelude file provides cannot be probed alone; its floor is for the alone probe and
# its reason is printed.
#
# The Oracle column is the shipped compiler's verdict on the same file as root (--prelude=empty): link (full build
# passes), semantic (--no-codegen passes), or refused. Below each row that misses its floor, the gate prints the first
# failure in the probe's own log and the component that owns it. A file both compilers refuse is checked against the
# shipped compiler's refusal (section 2b).
#
#   bash bench/selfhost_prelude_exercise.sh
#
set -u
status=0
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
REPO_NATIVE="$(native_path "$REPO")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
IYI="$REPO/bin/iyi"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
WORK_NATIVE="$(native_path "$WORK")" || exit 1
TOOL="$WORK/compile_native$EXE"

. "$REPO/bench/lib/mutation.sh"

# The native back end links for the host's own target, so a probe reaches link on every host.
case "$HOST_ID" in
  darwin-arm64) PORT_TARGET=aarch64-apple-darwin ;;
  linux-x86_64) PORT_TARGET=x86_64-unknown-linux-gnu ;;
  windows-x86_64) PORT_TARGET=x86_64-pc-windows-msvc ;;
  *) echo "FAIL: the native back end has no target for $HOST_ID"; exit 1 ;;
esac

echo "== 1. Building the self-host compiler"
cd "$REPO" || exit 1
if ! "$IYI" build -o "$WORK_NATIVE/compile_native$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/tool.build.log" 2>&1 || [ ! -x "$TOOL" ]; then
  cat "$WORK/tool.build.log"
  echo "  ERROR: iyi-compile-native was not built" >&2
  exit 1
fi
echo "  built iyi-compile-native, probing for $PORT_TARGET"

echo
echo "== 2. Measuring prelude compilation phases against committed floor"

# Committed floor per prelude file, for the alone probe: each file is the root of its own require closure.
# 0 = none, 1 = parse, 2 = declarations, 3 = bodies, 4 = lower, 5 = verify, 6 = native, 7 = link
#
# Set on the typed pipeline when the codegen pipeline was retired. range.iyi and thread.iyi stood at link under the
# codegen pipeline, which built them although the shipped compiler refuses both alone; their refusal is compared with
# the shipped compiler's in section 2b.
file_floor() {
  case "$1" in
    "array.iyi")          echo "declarations" ;;
    "atomic.iyi")         echo "link" ;;
    "chaos.iyi")          echo "parse" ;;
    "chaos_points.iyi")   echo "link" ;;
    "concurrency.iyi")    echo "parse" ;;
    "enum.iyi")           echo "link" ;;
    "file.iyi")           echo "declarations" ;;
    "float.iyi")          echo "declarations" ;;
    "hash.iyi")           echo "link" ;;
    "heap_partition.iyi") echo "declarations" ;;
    "heap_verify.iyi")    echo "declarations" ;;
    "io.iyi")             echo "declarations" ;;
    "macros.iyi")         echo "link" ;;
    "number.iyi")         echo "link" ;;
    "object.iyi")         echo "link" ;;
    "prelude.iyi")        echo "link" ;;
    "primitives.iyi")     echo "declarations" ;;
    "range.iyi")          echo "declarations" ;;
    "set.iyi")            echo "link" ;;
    "string.iyi")         echo "declarations" ;;
    "testing.iyi")        echo "declarations" ;;
    "thread.iyi")         echo "parse" ;;
    *)                    echo "none" ;;
  esac
}

# Why a floor is for the alone probe, printed beside the row.
file_reason() {
  case "$1" in
    "array.iyi")          echo "__iyi_index_fail interpolates, which string.iyi provides; the shipped compiler refuses it alone too (section 2b)" ;;
    "primitives.iyi")     echo "Reference#==(other : Reference) is typed without a call and no variable holds a Reference, 0.22.0's rule" ;;
    "concurrency.iyi")    echo "needs Atomic, which atomic.iyi provides and prelude.iyi requires before this file; the shipped compiler refuses it alone too. Its phase in place is measured by selfhost_prelude_whole_exercise.sh" ;;
    "thread.iyi")         echo "needs Atomic, which atomic.iyi provides; the shipped compiler refuses it alone too (section 2b)" ;;
    "chaos.iyi")          echo "declares @@candidates of IyiFiber, which concurrency.iyi defines; the shipped compiler refuses it alone too" ;;
    "file.iyi")           echo "needs IyiIO, which io.iyi provides; the shipped compiler refuses it alone too" ;;
    "float.iyi"|"heap_verify.iyi"|"io.iyi") echo "String#to_unsafe is defined in string.iyi, which this alone probe does not load; the shipped compiler refuses it alone too" ;;
    "string.iyi")         echo "Pointer(UInt8)#[] is defined in primitives.iyi, which this alone probe does not load; the shipped compiler refuses it alone too" ;;
    "testing.iyi")        echo "String#+ is defined in string.iyi, which this alone probe does not load; the shipped compiler refuses it alone too" ;;
    "heap_partition.iyi") echo "the class variable @@collecting has no type the alone probe can infer; the shipped compiler refuses it alone too" ;;
    "range.iyi")          echo "main code in Range(B, E)'s body does not find B (getter is the prelude's macro, which this alone probe does not load); the shipped compiler refuses the same line with the same message (section 2b)" ;;
    *)                    echo "" ;;
  esac
}

phase_rank() {
  case "$1" in
    none)         echo 0 ;;
    parse)        echo 1 ;;
    declarations) echo 2 ;;
    bodies)       echo 3 ;;
    lower)        echo 4 ;;
    verify)       echo 5 ;;
    native)       echo 6 ;;
    link)         echo 7 ;;
    *)            echo -1 ;;
  esac
}

# The message of the port's refusal in a probe's stderr: the tool's last line names the phase; a refusal made outside
# a phase task (an undefined constant in a declaration) is an Error line.
port_message() {
  local line
  line=$(grep '^iyi-compile-native: ' "$1" | tail -n 1)
  if [ -n "$line" ]; then
    line="${line#iyi-compile-native: }"
    printf '%s\n' "${line#*: }"
    return
  fi
  line=$(grep -m1 '^Error: ' "$1" || true)
  printf '%s\n' "${line#Error: }"
}

probe_one_file() {
  local target="$1" base rc=0
  base="$(basename "$target")"
  local log="$WORK/probe_${base}.log"
  (cd "$WORK" && "$TOOL" "$(native_path "$target")" -o "$WORK_NATIVE/prelude_${base}$EXE" --probe-phase --target "$PORT_TARGET" > "$log" 2> "$log.err") || rc=$?
  printf '%s\n' "$rc" > "$log.status"
  if [ "$rc" -ne 0 ] && { [ "$rc" -ne 1 ] || [ -z "$(port_message "$log.err")" ]; }; then
    echo "  INVALID: prelude probe failed with no refusal by name (exit $rc): $target" >&2
    cat "$log" "$log.err" >&2
    return 2
  fi
  awk '/^\[phase\] [a-z]+: pass/ { r = $2; sub(":", "", r) } END { print (r == "" ? "none" : r) }' "$log"
}

# The shipped compiler's verdict on the same file as root.
oracle_phase() {
  local target="$1" base no_codegen=0 full=0
  base="$(basename "$target" .iyi)"
  "$IYI" build --prelude=empty --no-codegen -o "$WORK_NATIVE/oracle_ns_$base$EXE" "$(native_path "$target")" > "$WORK/oracle_ns_$base.log" 2>&1 || no_codegen=$?
  "$IYI" build --prelude=empty -o "$WORK_NATIVE/oracle_full_$base$EXE" "$(native_path "$target")" > "$WORK/oracle_full_$base.log" 2>&1 || full=$?
  if [ "$no_codegen" -ge 126 ] || [ "$full" -ge 126 ]; then
    echo "  INVALID: hosted compiler crashed or could not be started for $target" >&2
    cat "$WORK/oracle_ns_$base.log" "$WORK/oracle_full_$base.log" >&2
    return 2
  fi
  if [ "$full" -eq 0 ]; then
    echo "link"
  elif [ "$no_codegen" -eq 0 ]; then
    echo "semantic"
  else
    echo "refused"
  fi
}

# The first failure in a probe's log, and the component that owns that phase.
probe_cause() {
  local log="$1" line
  line="$(grep -m1 -E '^[a-z]+: fail:' "$log" || true)"
  [ -n "$line" ] || line="$(grep -m1 -E '^(Error|iyi-compile-native):' "$log.err" || true)"
  case "$line" in
    parse:*)        echo "$line (owner: lexer or parser; smallest input needed)" ;;
    declarations:*) echo "$line (owner: the declarations pass, compiler.iyi typed_declare and semantic/top_level)" ;;
    bodies:*)       echo "$line (owner: the body typer, semantic/main_visitor)" ;;
    lower:*|verify:*) echo "$line (owner: the typed lowering, compiler/lower)" ;;
    native:*|link:*) echo "$line (owner: the native back end and linker, compiler/native)" ;;
    *)              echo "$line (owner: see the probe log)" ;;
  esac
}

printf "  %-18s %-6s %-12s %-12s %-9s %s\n" "File" "Lines" "Floor" "Measured" "Oracle" "Status"
printf "  %-18s %-6s %-12s %-12s %-9s %s\n" "----------------" "-----" "------------" "------------" "---------" "------"

matched=0
total=0
regressions=0
causes=""

for file_path in "$REPO"/src/iyi/*.iyi; do
  [ -f "$file_path" ] || continue
  total=$((total + 1))
  base="$(basename "$file_path")"
  lines="$(wc -l < "$file_path" | tr -d ' ')"
  floor="$(file_floor "$base")"
  floor_rank="$(phase_rank "$floor")"
  measured="$(probe_one_file "$file_path")" || { measured=none; status=1; }
  measured_rank="$(phase_rank "$measured")"
  oracle="$(oracle_phase "$file_path")" || { oracle=invalid; status=1; }

  if [ "$measured_rank" -lt "$floor_rank" ]; then
    printf "  %-18s %-6s %-12s %-12s %-9s %s\n" "$base" "$lines" "$floor" "$measured" "$oracle" "REGRESSION"
    regressions=$((regressions + 1))
    status=1
    causes="${causes}  $base: $(probe_cause "$WORK/probe_${base}.log")
"
  elif [ "$measured_rank" -gt "$floor_rank" ]; then
    printf "  %-18s %-6s %-12s %-12s %-9s %s\n" "$base" "$lines" "$floor" "$measured" "$oracle" "IMPROVED"
    matched=$((matched + 1))
  else
    printf "  %-18s %-6s %-12s %-12s %-9s %s\n" "$base" "$lines" "$floor" "$measured" "$oracle" "matched"
    matched=$((matched + 1))
  fi
  reason="$(file_reason "$base")"
  if [ -n "$reason" ]; then
    echo "    note $base: $reason"
  fi
done

if [ -n "$causes" ]; then
  echo "  Rows below their floor, with the first failure in the probe's log:"
  printf "%s" "$causes"
fi
echo "  Phase summary: $matched/$total prelude files match or exceed committed floor ($regressions regressions)"

echo
echo "== 2b. Files both compilers refuse alone: the port's refusal against the shipped compiler's"
# shared_refusal FILE PORT_MESSAGE HOSTED_MESSAGE LINE: both compilers refuse FILE alone, each with its message, and the
# shipped compiler at LINE. The port's message is the shipped compiler's where they agree. The shipped compiler names
# the file with the host's separator (src\iyi\range.iyi on Windows), so its log is read with / for \.
shared_refusal() {
  local base="$1" port_expected="$2" hosted_expected="$3" line="$4" hosted_log port_got hosted_got
  hosted_log="$WORK/oracle_ns_${base%.iyi}.log"
  port_got="$(port_message "$WORK/probe_${base}.log.err")"
  hosted_got="$(grep -m1 '^Error: ' "$hosted_log" || true)"
  hosted_got="${hosted_got#Error: }"
  if [ "$(cat "$WORK/probe_${base}.log.status")" = 1 ] && [ "$port_got" = "$port_expected" ] &&
     [ "$hosted_got" = "$hosted_expected" ] && tr '\\' '/' < "$hosted_log" | grep -q "src/iyi/$base:$line:"; then
    echo "  $base: the port refuses it ($port_got); the shipped compiler refuses it at line $line ($hosted_got)"
  else
    echo "  FAIL: $base: the port said '$port_got' (expected '$port_expected'), the shipped compiler '$hosted_got' (expected '$hosted_expected' at line $line)"
    status=1
  fi
}
# thread.iyi's refusal is inside the expansion of the top-level `{% if %}` at line 74: hosted names that line (and the
# expanded line, which differs per target); the port names the expanded line only.
shared_refusal thread.iyi "undefined constant Atomic" "undefined constant Atomic" 74
shared_refusal range.iyi "undefined constant B" "undefined constant B" 9
shared_refusal array.iyi "undefined method 'interpolation' for String.class" "undefined method 'interpolation' for String.class" 940
if ! grep -q "src/iyi/range.iyi:9:" "$WORK/probe_range.iyi.log"; then
  echo "  FAIL: range.iyi: the port's refusal is not at line 9, where the shipped compiler refuses it"
  status=1
fi

echo
echo "== 3. Guarded mutation proofs: verifying the gate goes red when a file regresses"

mutations_caught=0
mutations_run=0

# A lower phase is a caught mutation only if the mutated input was refused
# for the exact injected syntax/type error. A compiler crash is not evidence.
check_at_or_above_floor() {
  local target="$1" floor="$2" replacement="$3" measured base log rc expected
  measured="$(probe_one_file "$target")" || return 2
  [ "$(phase_rank "$measured")" -lt "$(phase_rank "$floor")" ] || return 0
  base="$(basename "$target")"
  log="$WORK/probe_${base}.log"
  rc="$(cat "$log.status")"
  case "$replacement" in
    *UndefinedType12345*) expected='undefined constant UndefinedType12345' ;;
    *UndefinedType9876*) expected='undefined constant UndefinedType9876' ;;
    'require %%%') expected="expected string literal for require, not %" ;;
    *) expected="expecting token 'CONST', not '%'" ;;
  esac
  case "$replacement" in
    *UndefinedType*)
      if [ "$rc" -ne 1 ] || [ "$(port_message "$log.err")" != "$expected" ]; then
        echo "  INVALID: expected injected type refusal in $target" >&2
        cat "$log" "$log.err" >&2
        return 2
      fi
      ;;
    *)
      # The probe names a syntax error as a parse failure: require the exact parser error at the mutated source.
      if [ "$rc" -ne 1 ] ||
         ! grep -F "parse: fail: Syntax error in $(native_path "$target"):" "$log" | grep -Fq "$expected"; then
        echo "  INVALID: expected injected syntax refusal in $target" >&2
        cat "$log" "$log.err" >&2
        return 2
      fi
      ;;
  esac
  echo "decisive: $target reached $measured, below $floor, at the injected error"
  return 1
}

# $1 label, $2 prelude file, $3 literal text to patch, $4 its replacement, $5 committed floor.
run_proof() {
  local target="$REPO/src/iyi/$2" baseline
  mutations_run=$((mutations_run + 1))
  baseline="$(probe_one_file "$target")" || { status=1; return; }
  if [ "$(phase_rank "$baseline")" -lt "$(phase_rank "$5")" ]; then
    echo "  INVALID: baseline $target reached $baseline, below $5" >&2
    status=1
    return
  fi
  if prove_mutation "$1" "$target" "$3" "$4" -- check_at_or_above_floor "$target" "$5" "$4"; then
    mutations_caught=$((mutations_caught + 1))
  else
    status=1
  fi
}

run_proof "syntax corruption in set regresses below link floor" "set.iyi" 'class Set' 'class %%%' "link"

run_proof "declaration corruption in set regresses below link floor" "set.iyi" '@entries : Hash(T, Bool)' '@entries : UndefinedType12345' "link"

run_proof "syntax corruption in hash regresses below link floor" "hash.iyi" 'class Hash' 'class %%%' "link"

run_proof "syntax corruption in range regresses below declarations floor" "range.iyi" 'struct Range' 'struct %%%' "declarations"

run_proof "syntax corruption in enum regresses below link floor" "enum.iyi" 'struct Enum' 'struct %%%' "link"

run_proof "syntax corruption in primitives regresses below declarations floor" "primitives.iyi" 'struct Symbol' 'struct %%%' "declarations"

run_proof "syntax corruption in atomic regresses below link floor" "atomic.iyi" 'struct Atomic' 'struct %%%' "link"

run_proof "syntax corruption in prelude regresses below link floor" "prelude.iyi" 'require "./primitives"' 'require %%%' "link"

run_proof "declaration corruption in prelude regresses below link floor" "prelude.iyi" '@proc : Proc(Nil)' '@proc : UndefinedType9876' "link"

run_proof "syntax corruption in concurrency regresses below parse floor" "concurrency.iyi" 'class IyiFiber' 'class %%%' "parse"

run_proof "syntax corruption in float regresses below declarations floor" "float.iyi" 'struct Float64' 'struct %%%' "declarations"

run_proof "syntax corruption in array regresses below declarations floor" "array.iyi" 'class Array' 'class %%%' "declarations"

run_proof "syntax corruption in file regresses below declarations floor" "file.iyi" 'class File' 'class %%%' "declarations"

run_proof "syntax corruption in string regresses below declarations floor" "string.iyi" 'class String' 'class %%%' "declarations"

run_proof "syntax corruption in number regresses below link floor" "number.iyi" 'struct Int32' 'struct %%%' "link"

run_proof "syntax corruption in object regresses below link floor" "object.iyi" 'class Object' 'class %%%' "link"

run_proof "syntax corruption in io regresses below declarations floor" "io.iyi" 'class IyiIO' 'class %%%' "declarations"

# The port refuses range.iyi alone with the shipped compiler's message (section 2b) because main code in a generic
# type's body does not find the type's own parameters (main_visitor.iyi, unbound_type_parameter?): `getter begin : B`
# is refused at B before the undefined getter call. Without that the port refuses the call.
range_refusal_at_hosted() {
  local log="$WORK/range_mut.log"
  if ! "$IYI" build -o "$WORK_NATIVE/compile_native_mut$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/range_mut.build.log" 2>&1; then
    echo "  INVALID MUTANT: the self-host compiler did not build" >&2
    cat "$WORK/range_mut.build.log" >&2
    return 2
  fi
  (cd "$WORK" && "$WORK/compile_native_mut$EXE" "$(native_path "$REPO/src/iyi/range.iyi")" -o "$WORK_NATIVE/range_mut$EXE" --probe-phase --target "$PORT_TARGET" > "$log" 2> "$log.err")
  [ "$(port_message "$log.err")" = "undefined constant B" ] && return 0
  echo "decisive: the port refuses range.iyi with '$(port_message "$log.err")', not the shipped compiler's 'undefined constant B'"
  return 1
}
mutations_run=$((mutations_run + 1))
if prove_mutation "main code in a generic type's body finds the type's own parameters" "$REPO/src/compiler/semantic/main_visitor.iyi" \
     '      unbound_in(node, generic.as(GenericClassType).type_vars, outer)' '      unbound_in(node, [] of String, outer)' -- range_refusal_at_hosted; then
  mutations_caught=$((mutations_caught + 1))
else
  status=1
fi
echo "  Mutation summary: $mutations_caught/$mutations_run regressions caught"
if [ "$mutations_caught" -ne "$mutations_run" ]; then status=1; fi

echo
if [ "$status" -eq 0 ]; then
  echo "ALL SELFHOST PRELUDE CHECKS PASSED!"
else
  echo "SOME SELFHOST PRELUDE CHECKS FAILED"
  exit 1
fi
