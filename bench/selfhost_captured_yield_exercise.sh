#!/usr/bin/env bash
# Compare captured and ordinary yields through the typed native pipeline and hosted compiler.
set -eu
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh"
require_test_host
REPO_NATIVE="$(native_path "$REPO")"
export IYI_PATH="$REPO_NATIVE/src"
IYI="${IYI_COMPILER:-$REPO/bench/lib/hosted}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-captured-yield.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
WORK_NATIVE="$(native_path "$WORK")"
TOOL="${1:-$WORK/tool$EXE}"
if [ "$#" -eq 0 ]; then
  "$IYI" build -o "$WORK_NATIVE/tool$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi"
fi

# The empty hosted prelude already provides Proc#call. The typed pipeline's
# prelude-free stand-in does not, so declare the same primitive for that path.
# The fixture's `@[Unsafe("...")]` reason stays the first statement of the file,
# where the unsafe check requires a module's reason (SPEC.md III.13).
{
  awk 'NR == 1 && /^@\[Unsafe\(/' "$REPO/bench/fixtures/pipeline_captured_yield.iyi"
  printf '%s\n' 'struct Proc' '  @[Primitive(:proc_call)]' '  def call(*args : *T) : R' '  end' 'end'
  awk 'NR > 1 || !/^@\[Unsafe\(/' "$REPO/bench/fixtures/pipeline_captured_yield.iyi"
} > "$WORK/native.iyi"
if ! "$TOOL" "$WORK_NATIVE/native.iyi" -o "$WORK_NATIVE/native$EXE" --pipeline typed --probe-phase --keep-going > "$WORK/native.log" 2> "$WORK/native.err"; then
  echo 'FAIL: typed native captured yield' >&2
  awk '1' "$WORK/native.log" "$WORK/native.err" >&2
  exit 1
fi

# Capturing defs have standalone proc-parameter functions. A def that only
# names its block is still inlined and must not be counted as a function.
if ! awk -F '\t' '
  $1 == "reached" { seen[$2] = 1 }
  END { exit !(seen["forwarded"] && seen["invoke"] && seen["nested"] && seen["nested_argument"] &&
               seen["no_arguments"] && seen["two_arguments"] && seen["nil_forward"] && seen["nil_target"] && !seen["once"]) }
' "$WORK/native$EXE.refusals"; then
  echo 'FAIL: lowering table misclassified captured or ordinary yields' >&2
  exit 1
fi

if [ "$HOST_ID" != darwin-arm64 ]; then
  host_limited 'captured yield links for arm64 macOS; execution parity requires macOS arm64'
  exit 0
fi
if ! "$IYI" build --prelude empty -o "$WORK_NATIVE/hosted$EXE" "$REPO_NATIVE/bench/fixtures/pipeline_captured_yield.iyi" > "$WORK/hosted-build.log" 2>&1; then
  echo 'FAIL: hosted captured yield build' >&2
  awk '1' "$WORK/hosted-build.log" >&2
  exit 1
fi
if ! "$WORK/native$EXE" > "$WORK/native.out" 2> "$WORK/native-run.err"; then
  echo 'FAIL: native captured yield assertions' >&2
  awk '1' "$WORK/native.out" "$WORK/native-run.err" >&2
  exit 1
fi
if ! "$WORK/hosted$EXE" > "$WORK/hosted.out" 2> "$WORK/hosted-run.err"; then
  echo 'FAIL: hosted captured yield assertions' >&2
  awk '1' "$WORK/hosted.out" "$WORK/hosted-run.err" >&2
  exit 1
fi
cmp -s "$WORK/native.out" "$WORK/hosted.out" && cmp -s "$WORK/native-run.err" "$WORK/hosted-run.err" || {
  echo 'FAIL: native and hosted output differs' >&2
  exit 1
}
echo 'captured and ordinary yields: native and hosted exit 0 with matching output'

# Exercise the real forwarding path in Dir.glob with two scratch files.
mkdir -p "$WORK/inputs"
: > "$WORK/inputs/entry-a"
: > "$WORK/inputs/entry-b"
if ! "$TOOL" "$REPO_NATIVE/bench/fixtures/pipeline_captured_glob.iyi" -o "$WORK_NATIVE/glob-native$EXE" --pipeline typed --prelude --probe-phase --keep-going > "$WORK/glob-build.log" 2> "$WORK/glob-build.err"; then
  echo 'FAIL: typed native Dir.glob build' >&2
  awk '1' "$WORK/glob-build.log" "$WORK/glob-build.err" >&2
  exit 1
fi
if ! "$IYI" build -o "$WORK_NATIVE/glob-hosted$EXE" "$REPO_NATIVE/bench/fixtures/pipeline_captured_glob.iyi" > "$WORK/glob-hosted-build.log" 2>&1; then
  echo 'FAIL: hosted Dir.glob build' >&2
  awk '1' "$WORK/glob-hosted-build.log" >&2
  exit 1
fi
pattern="$WORK_NATIVE/inputs/entry-*"
if ! "$WORK/glob-native$EXE" "$pattern" > "$WORK/glob-native.out" 2> "$WORK/glob-native.err"; then
  echo 'FAIL: native Dir.glob run' >&2
  awk '1' "$WORK/glob-native.err" >&2
  exit 1
fi
if ! "$WORK/glob-hosted$EXE" "$pattern" > "$WORK/glob-hosted.out" 2> "$WORK/glob-hosted.err"; then
  echo 'FAIL: hosted Dir.glob run' >&2
  awk '1' "$WORK/glob-hosted.err" >&2
  exit 1
fi
if ! cmp -s "$WORK/glob-native.out" "$WORK/glob-hosted.out" || ! cmp -s "$WORK/glob-native.err" "$WORK/glob-hosted.err" ||
   ! awk '/\/entry-a$/ { a++ } /\/entry-b$/ { b++ } NR == 3 && $0 == "2" { count++ } NR == 4 && $0 == "/" { root++ } NR == 5 && $0 == "1" { root_count++ } END { exit !(NR == 5 && a == 1 && b == 1 && count == 1 && root == 1 && root_count == 1) }' "$WORK/glob-native.out"; then
  echo 'FAIL: Dir.glob did not match the entries and root path' >&2
  exit 1
fi
echo 'Dir.glob: native and hosted matched both entries and the root path'
