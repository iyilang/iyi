#!/usr/bin/env bash
# Checked nbody reads share one load. Restore the former split read as a negative control.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
REPO=$(pwd -P)
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
[ -n "$PY" ] || { echo 'FAIL: Python is required' >&2; exit 1; }
WORK=$(mktemp -d "${TMPDIR:-/tmp}/array-index-opt.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT
IYI=${IYI:-"$REPO/bin/iyi"}
COMPILER="$WORK/compile-native$EXE"
export IYI_PATH="$(native_path "$REPO/src")"
if ! "$IYI" build -o "$(native_path "$COMPILER")" "$(native_path "$REPO/src/compiler/tools/compile_native.iyi")" >"$WORK/build.log" 2>&1; then
  echo 'FAIL: cannot build native compiler' >&2
  cat "$WORK/build.log" >&2
  exit 1
fi
mkdir -p "$WORK/old/iyi"
cp -R "$REPO/src/iyi/." "$WORK/old/iyi/"
"$PY" - "$(native_path "$WORK/old/iyi/array.iyi")" <<'PY' || exit 1
import pathlib, sys
p = pathlib.Path(sys.argv[1])
s = p.read_text()
new = '''  def [](index : Int32) : T
    at = index < 0 ? @size &+ index : index
    outside = at.to_i64.unsafe_to_u64 >= @size.to_i64.unsafe_to_u64
    raise "index #{index} out of range for #{@size} elements" if outside
    @buffer.array_at(at)
  end'''
old = '''  def [](index : Int32) : T
    return @buffer.array_at(index) if index.to_i64.unsafe_to_u64 < @size.to_i64.unsafe_to_u64
    at = index < 0 ? @size &+ index : index
    raise "index #{index} out of range for #{@size} elements" if at < 0 || at >= @size
    @buffer.array_at(at)
  end'''
if s.count(new) != 1:
    raise SystemExit('FAIL: checked read mutation did not match exactly once')
p.write_text(s.replace(new, old, 1))
PY
separator=:
[ "$HOST_OS" != windows ] || separator=';'
for version in current old; do
  path="$(native_path "$REPO/src")"
  [ "$version" = current ] || path="$(native_path "$WORK/old")$separator$path"
  if ! IYI_PATH="$path" "$COMPILER" "$(native_path "$REPO/bench/fixtures/native_speed/workloads/nbody.iyi")" -o "$(native_path "$WORK/$version.ir")" --prelude --release --emit ir >"$WORK/$version.log" 2>&1; then
    echo "FAIL: $version nbody IR did not build" >&2
    cat "$WORK/$version.log" >&2
    exit 1
  fi
done
"$PY" - "$(native_path "$WORK/current.ir")" "$(native_path "$WORK/old.ir")" <<'PY'
import pathlib, re, sys

def loads(path):
    text = pathlib.Path(path).read_text()
    functions = re.findall(r'^define[^\n]*\*advance<Array\(Float64\)[^\n]*\{\n(.*?)^}', text, re.M | re.S)
    if len(functions) != 1:
        raise SystemExit(f'FAIL: expected one nbody advance function, found {len(functions)}')
    return len(re.findall(r'\bload double\b', functions[0]))

current, old = map(loads, sys.argv[1:])
if not 0 < current <= 24 or old <= 24:
    raise SystemExit(f'FAIL: expected at most 24 loads and more with the old split path; got {current} and {old}')
print(f'array index: {current} nbody loads; old split path: {old}')
PY
