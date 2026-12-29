#!/usr/bin/env bash
# The self-hosted compiler builds a program and the program runs: the first thing the Windows self-host job asks, in
# minutes, before shards of two hours. Every `iyi build` of the port once ended with "flock: LockFileEx failed
# (error 5)" there (the build record's lock file was opened to be appended to alone, which Windows does not lock), and
# only the gates that build through the command showed it, an hour and a half in. So it is `build` and `run` as a
# person types them, with the build record on: a first build, the same build again, a changed program and a run.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=lib/host.sh
. "$REPO/bench/lib/host.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
DIR="$(native_path "$WORK")"
ROOT="$(native_path "$REPO")"
export IYI_CACHE_DIR="$DIR/cache"
IYI="${IYI:-$REPO/.build/iyi$EXE}"
STAGE1="$WORK/iyi-stage1$EXE"

fail() {
  echo "FAIL: $1"
  shift
  for log in "$@"; do sed 's/^/  | /' "$log"; done
  exit 1
}

# expect <what> <line> <command...>: the command succeeds and prints exactly the line.
expect() {
  local what="$1" line="$2"
  shift 2
  "$@" > "$WORK/out" 2> "$WORK/err" || fail "$what: exit $?" "$WORK/out" "$WORK/err"
  [ "$(tr -d '\r' < "$WORK/out")" = "$line" ] || fail "$what: expected \"$line\"" "$WORK/out" "$WORK/err"
  echo "  $what"
}

"$IYI" build -o "$DIR/iyi-stage1$EXE" "$ROOT/src/compiler/stage1.iyi" > "$WORK/out" 2>&1 ||
  fail "the hosted compiler does not build the port" "$WORK/out"
export IYI_PATH="$ROOT/src"
printf 'puts "one"\n' > "$WORK/smoke.iyi"
expect "the port builds a program" "" "$STAGE1" build -o "$DIR/smoke$EXE" "$DIR/smoke.iyi"
expect "the program runs" "one" "$WORK/smoke$EXE"
expect "the same build again reads its record" "$DIR/smoke$EXE is up to date" "$STAGE1" build -o "$DIR/smoke$EXE" "$DIR/smoke.iyi"
printf 'puts "two, longer"\n' > "$WORK/smoke.iyi"
expect "a changed program is built again" "" "$STAGE1" build -o "$DIR/smoke$EXE" "$DIR/smoke.iyi"
expect "the changed program runs" "two, longer" "$WORK/smoke$EXE"
expect "the port runs a program" "two, longer" "$STAGE1" run "$DIR/smoke.iyi"
echo "self-host smoke: passed"
