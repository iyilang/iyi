#!/usr/bin/env bash
# The compiler written in iyi, out of the thing people download: beside the hosted one, as `iyi-native` where that is `iyi`, or as
# `iyi` where that is `iyi-hosted`.
#
#     bash bench/tarball_native.sh /tmp/unpacked
#
# With no path variable set and away from a checkout, it says the version the other says, builds, runs, checks and tests a
# program as that does, and hands over what only that does. With nothing on PATH and nothing beside it, it still builds and runs
# a program, and names what it would have handed over. Then bench/tarball_std.sh imports every std module with it.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${1:-$REPO/.build/iyi-package}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
status=0
fail() { echo "  FAIL: $*"; status=1; }

if [ -x "$ROOT/bin/iyi-hosted" ]; then
  NATIVE=iyi HOSTED=iyi-hosted
else
  NATIVE=iyi-native HOSTED=iyi
fi
if [ ! -x "$ROOT/bin/$NATIVE" ] || [ ! -x "$ROOT/bin/$HOSTED" ]; then
  echo "bench/tarball_native.sh: no two compilers in $ROOT/bin"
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
  for one in "$HOSTED" "$NATIVE"; do
    (cd "$WORK" && env -u IYI_PATH -u CRYSTAL_PATH -u IYI_OPTS -u CRYSTAL_OPTS IYI_CACHE_DIR="$WORK/cache-$one" \
      "$ROOT/bin/$one" "$@" >"$WORK/$one.out" 2>&1; echo "status $?" >>"$WORK/$one.out")
    # Each has a cache of its own, and Apple's linker has words about objects built on a newer macOS.
    sed -i.bak "s/[0-9.]*s)/Ns)/; s/[0-9.]*s$/Ns/; s/cache-$one/cache/g; s/-[0-9]*\.tmp/.tmp/g; /^ld: warning: .* was built for newer/d" "$WORK/$one.out"
  done
  if cmp -s "$WORK/$HOSTED.out" "$WORK/$NATIVE.out"; then
    echo "  $name: the same"
  else
    fail "$name"
    diff "$WORK/$HOSTED.out" "$WORK/$NATIVE.out" | head -10
  fi
}

echo "== $NATIVE answers as $HOSTED does"
asked "version" version
asked "run" run app.iyi -- one two
asked "run --release" run --release app.iyi -- one
asked "check of a wrong program" check wrong.iyi
asked "test" test app_test.iyi
asked "doc" doc Int32

printf 'puts 1\n' >"$WORK/other.cr"
asked "run of a Crystal source" run other.cr
asked "migrate of no tree" migrate nodir

echo
echo "== it needs no program beside it"
mkdir -p "$WORK/alone/bin" && cp "$ROOT/bin/$NATIVE" "$WORK/alone/bin/iyi" && ln -s "$ROOT/share" "$WORK/alone/share"
alone() { (cd "$WORK" && env -i HOME="$WORK" IYI_CACHE_DIR="$WORK/cache" PATH=/nonexistent "$WORK/alone/bin/iyi" "$@" 2>&1); }
got="$(alone run app.iyi -- x)"
if [ "$got" = "2
x" ]; then
  echo "  a program built and run with nothing on PATH"
else
  fail "with nothing on PATH: $got"
fi
if got="$(alone run other.cr)" || ! grep -Fq "iyi-hosted, the one built on Crystal, does" <<<"$got"; then
  fail "a Crystal source, with no hosted compiler: $got"
else
  echo "  $got"
fi

echo
echo "== the build daemon"
# Where that is `iyi` the archive has no server for it: said in one sentence, and a socket in the environment changes no build.
if [ "$NATIVE" = iyi ]; then
  [ ! -e "$ROOT/bin/iyi-daemon" ] || fail "the archive carries iyi-daemon"
  for asked in "daemon" "daemon build app.iyi"; do
    # shellcheck disable=SC2086
    if got="$(cd "$WORK" && "$ROOT/bin/iyi" $asked 2>&1)" || ! grep -Fq "this install has no iyi-daemon" <<<"$got" || [ "$(wc -l <<<"$got")" -ne 1 ]; then
      fail "iyi $asked: $got"
    fi
  done
  for program in "app.iyi" "--no-codegen --crystal other.cr"; do
    # shellcheck disable=SC2086
    if ! got="$(cd "$WORK" && env -u IYI_PATH -u CRYSTAL_PATH IYI_DAEMON_SOCKET="$WORK/old.sock" IYI_CACHE_DIR="$WORK/cache-s" "$ROOT/bin/iyi" build -o socket.out $program 2>&1)" || [ -n "$got" ]; then
      fail "a build with IYI_DAEMON_SOCKET set: $got"
    fi
  done
  [ "$status" -eq 0 ] && echo "  none here, and none needed"
elif [ -x "$ROOT/bin/iyi-daemon" ]; then
  echo "  beside iyi"
else
  fail "the archive carries no iyi-daemon"
fi

echo
TARBALL_IYI="$NATIVE" bash "$REPO/bench/tarball_std.sh" "$ROOT" || status=1

echo
[ "$status" -eq 0 ] && echo "$NATIVE works out of the package" || echo "$NATIVE does not work out of the package"
exit "$status"
