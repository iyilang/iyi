#!/usr/bin/env bash
# The compiler written in iyi, out of the thing people download: `bin/iyi-native` beside `bin/iyi`.
#
#     bash bench/tarball_native.sh /tmp/unpacked
#
# With no path variable set, away from a checkout and with nothing on PATH, it says the version `iyi` says, builds, runs,
# checks and tests a program as `iyi` does, and refuses by name what only `iyi` does. Then bench/tarball_std.sh imports
# every std module with it.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${1:-$REPO/.build/iyi-package}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
status=0
fail() { echo "  FAIL: $*"; status=1; }

if [ ! -x "$ROOT/bin/iyi-native" ]; then
  echo "bench/tarball_native.sh: no compiler at $ROOT/bin/iyi-native"
  exit 1
fi

cat >"$WORK/app.iyi" <<'E'
module app

import std/json::{JSON}

puts JSON.parse(%({"a": [1, 2]}))["a"].size
puts Program.args.join("|")
E
cat >"$WORK/app_test.iyi" <<'E'
module app_test

raise "no" unless [1, 2].sum == 3
E
printf 'puts "a".sise\n' >"$WORK/wrong.iyi"

# asked NAME ARGS...: what both compilers print and end with.
asked() {
  local name="$1" one
  shift
  for one in iyi iyi-native; do
    (cd "$WORK" && env -u IYI_PATH -u CRYSTAL_PATH -u IYI_OPTS -u CRYSTAL_OPTS IYI_CACHE_DIR="$WORK/cache-$one" \
      "$ROOT/bin/$one" "$@" >"$WORK/$one.out" 2>&1; echo "status $?" >>"$WORK/$one.out")
    sed -i.bak "s/[0-9.]*s)/Ns)/; s/[0-9.]*s$/Ns/" "$WORK/$one.out"
  done
  if cmp -s "$WORK/iyi.out" "$WORK/iyi-native.out"; then
    echo "  $name: the same"
  else
    fail "$name"
    diff "$WORK/iyi.out" "$WORK/iyi-native.out" | head -10
  fi
}

echo "== iyi-native answers as iyi does"
asked "version" version
asked "run" run app.iyi one two
asked "run --release" run --release app.iyi one
asked "check of a wrong program" check wrong.iyi
asked "test" test app_test.iyi
asked "doc" doc Int32

echo
echo "== it needs no program beside it"
got="$(cd "$WORK" && env -i HOME="$WORK" IYI_CACHE_DIR="$WORK/cache" PATH=/nonexistent "$ROOT/bin/iyi-native" run app.iyi x 2>&1)"
if [ "$got" = "2
x" ]; then
  echo "  a program built and run with nothing on PATH"
else
  fail "with nothing on PATH: $got"
fi
if [ "$(uname -s)" = Linux ] && command -v ldd >/dev/null 2>&1; then
  if ldd "$ROOT/bin/iyi-native" 2>&1 | grep -qE 'not a dynamic|statically linked'; then
    echo "  it is one static file"
  else
    fail "it asks for shared libraries: $(ldd "$ROOT/bin/iyi-native" 2>&1 | head -3)"
  fi
fi

echo
echo "== what only iyi does, it refuses by name"
printf 'puts 1\n' >"$WORK/other.cr"
for refused in "build other.cr" "build --emit llvm-ir app.iyi"; do
  # shellcheck disable=SC2086
  if said="$(cd "$WORK" && env -u IYI_PATH IYI_CACHE_DIR="$WORK/cache" "$ROOT/bin/iyi-native" $refused 2>&1)"; then
    fail "iyi-native $refused ended with 0"
  elif ! grep -Fq 'needs the hosted compiler' <<<"$said"; then
    fail "iyi-native $refused: $said"
  else
    echo "  $refused: $said"
  fi
done

echo
TARBALL_IYI=iyi-native bash "$REPO/bench/tarball_std.sh" "$ROOT" || status=1

echo
[ "$status" -eq 0 ] && echo "iyi-native works out of the package" || echo "iyi-native does not work out of the package"
exit "$status"
