#!/usr/bin/env bash
# The compiler out of the thing people download, with nothing else on the machine.
#
#     bash bench/tarball_alone.sh /tmp/unpacked
#
# With an empty environment, a PATH that names no directory and away from a checkout, it builds, runs, tests, checks and
# formats a program. The archive holds no other compiler, and nothing the release before 0.23.0 had beside this one. Then it
# compiles its own source out of this checkout, with every C compiler, linker, LLVM and Crystal on PATH refusing to run, and
# what it writes is itself, byte for byte. Then bench/tarball_std.sh imports every std module with it.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
ROOT="$(cd "${1:-$REPO/.build/iyi-package}" && pwd -P)" || exit 1
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
status=0
fail() { echo "  FAIL: $*"; status=1; }

cat >"$WORK/app.iyi" <<'E'
module app

import std/json::{JSON}

puts JSON.parse(%({"a": [1, 2]}))["a"].size
puts Program.args.join("|")
E
cat >"$WORK/app_test.iyi" <<'E'
module app_test

test "sums" do
  assert_eq 3, [1, 2].sum, "sum"
end
E
printf 'puts "a".sise\n' >"$WORK/wrong.iyi"
printf 'puts   1\n' >"$WORK/loose.iyi"
printf 'puts 1\n' >"$WORK/other.cr"

NAMED=/nonexistent
alone() { (cd "$WORK" && env -i HOME="$WORK" IYI_CACHE_DIR="$WORK/cache" PATH="$NAMED" "$ROOT/bin/iyi" "$@" 2>&1); }

# holds NAME STATUS TEXT ARGS...: iyi ARGS ends with STATUS and says TEXT.
holds() {
  local name="$1" want="$2" text="$3" got rc=0
  shift 3
  got="$(alone "$@")" || rc=$?
  if [ "$rc" = "$want" ] && grep -Fq -- "$text" <<<"$got"; then
    echo "  $name"
  else
    fail "$name: iyi $* ended $rc and said: $got"
  fi
}

echo "== with nothing on PATH"
holds "says its version" 0 "iyi $(cat "$REPO/src/IYI_VERSION")" version
holds "runs a program" 0 "x|y" run app.iyi -- x y
holds "runs it optimised" 0 "x" run --release app.iyi -- x
holds "builds one" 0 "" build -o app app.iyi
[ "$(cd "$WORK" && ./app z)" = "2
z" ] || fail "the program it built printed: $(cd "$WORK" && ./app z 2>&1)"
# `iyi perf` is an extension, found on PATH as any `iyi-NAME` is: the archive's bin/ alone here.
NAMED="$ROOT/bin"
holds "measures what a program allocates" 0 "allocations" perf app.iyi --save perf.json
holds "compares it with that" 0 "allocations" perf app.iyi --compare perf.json
NAMED=/nonexistent
holds "tests" 0 "1 passed" test app_test.iyi
holds "checks" 1 "undefined method 'sise'" check wrong.iyi
holds "formats" 0 "" fmt loose.iyi
[ "$(cat "$WORK/loose.iyi")" = "puts 1" ] || fail "fmt wrote: $(cat "$WORK/loose.iyi")"
for page in errors skill; do
  if [ "$(alone guide "$page")" = "$(cat "$REPO/src/compiler/command/guide/$page.md")" ]; then
    echo "  has the guide's page $page"
  else
    fail "iyi guide $page does not print the page"
  fi
done
holds "looks at itself" 0 "Native build: OK" doctor
holds "refuses a Crystal source" 1 "other.cr is no .iyi file" run other.cr

echo
echo "== what the archive holds"
held="$(cd "$ROOT/bin" && ls)"
[ "$held" = "iyi
iyi-fetch
iyi-perf" ] || fail "bin holds: $held"
[ ! -e "$ROOT/lib" ] || fail "a lib/ is there"
[ ! -e "$ROOT/share/iyi/crystal" ] || fail "Crystal's library is there"
extra="$(find "$ROOT" -name '*.cr' | head -3)"
[ -z "$extra" ] || fail "Crystal sources are there: $extra"
for licence in LICENSE NOTICE.md GO_LICENSE; do
  [ -s "$ROOT/share/licenses/iyi/$licence" ] || fail "share/licenses/iyi/$licence is not there"
done
sh "$REPO/scripts/package-closed.sh" "$ROOT" || status=1

echo
echo "== it builds itself"
. "$REPO/bench/lib/tripwire.sh" || exit 1
TRIPWIRE_TOOLS="$TRIPWIRE_TOOLS crystal shards g++ c++ clang++ ld.lld ld.gold ld.bfd ld.mold lld ar opt llc"
tripwire_setup "$WORK/deny" "$WORK/asked" || exit 1
if ! PATH="$TRIPWIRE_PATH:$PATH" sh "$REPO/scripts/stage.sh" "$ROOT/bin/iyi" "$WORK/again/iyi" src/compiler/stage1.iyi >"$WORK/again.log" 2>&1; then
  fail "it does not build its source: $(tail -5 "$WORK/again.log")"
elif tripwire_fired "$WORK/asked"; then
  fail "it asked for $(sort "$WORK/asked" | uniq -c)"
elif cmp "$ROOT/bin/iyi" "$WORK/again/iyi"; then
  echo "  the same byte for byte, and no C compiler, linker, LLVM or Crystal was asked for"
else
  fail "what it builds from its source is not itself"
fi

echo
bash "$REPO/bench/tarball_std.sh" "$ROOT" || status=1

echo
[ "$status" -eq 0 ] && echo "iyi works out of the package, alone" || echo "iyi does not work out of the package, alone"
exit "$status"
