#!/usr/bin/env bash
# Compare two parser or parser-exercise executables over the self-host corpus.
set -u

if [ "$#" -ne 2 ]; then
  echo "usage: $0 HOSTED_EXECUTABLE CANDIDATE_EXECUTABLE" >&2
  exit 2
fi
root="$(cd "$(dirname "$0")/../.." && pwd)" || exit 2
. "$root/bench/lib/host.sh" || exit 2
require_test_host || exit 2
if [ -z "$PY" ]; then
  echo 'a functional Python interpreter is required for timed corpus comparisons' >&2
  exit 2
fi
case "$1" in
  [A-Za-z]:[\\/]*) hosted="$(cygpath -u "$1")" || exit 2 ;;
  /*) hosted="$1" ;;
  *) hosted="$PWD/$1" ;;
esac
case "$2" in
  [A-Za-z]:[\\/]*) candidate="$(cygpath -u "$2")" || exit 2 ;;
  /*) candidate="$2" ;;
  *) candidate="$PWD/$2" ;;
esac
if [ ! -x "$hosted" ] || [ ! -x "$candidate" ]; then
  echo "both arguments must be executable files" >&2
  exit 2
fi
hosted_native="$(native_path "$hosted")" || exit 2
candidate_native="$(native_path "$candidate")" || exit 2
work="$(mktemp -d "${TMPDIR:-/tmp}/parse_corpus_diff.XXXXXX")" || exit 2
trap 'rm -rf "$work"' EXIT
cd "$root" || exit 2
agree=0
differ=0
run_timed() {
  "$PY" - "$@" <<'PY'
import subprocess, sys
try:
    result = subprocess.run(sys.argv[1:], stdin=subprocess.DEVNULL, timeout=30)
except subprocess.TimeoutExpired:
    sys.exit(142)
except OSError as error:
    print(error, file=sys.stderr)
    sys.exit(127)
sys.exit(result.returncode if result.returncode >= 0 else 128 - result.returncode)
PY
}
# An uncaught raise ends a macOS executable with its message, its `at` line and one line per stack frame:
# `<n>  <executable>  0x<address> <symbol> + <offset>`. The executable's name, the addresses and the offsets belong
# to the build and the frame count to its inlining, so two builds of one parser never write the same frames (the
# message and the `at` line, which carry what the parser said, are compared as written). Linux writes no frames.
without_frames() {
  grep -v -E '^[0-9]+ +[^ ]+ +0x[0-9a-fA-F]+ ' "$1"
  return 0
}
compare() {
  local label="$1" hs cs
  shift
  run_timed "$hosted_native" "$@" >"$work/hosted.out" 2>"$work/hosted.err"
  hs=$?
  run_timed "$candidate_native" "$@" >"$work/candidate.out" 2>"$work/candidate.err"
  cs=$?
  without_frames "$work/hosted.err" >"$work/hosted.msg"
  without_frames "$work/candidate.err" >"$work/candidate.msg"
  if [ "$hs" -ne 142 ] && [ "$cs" -ne 142 ] && [ "$hs" -eq "$cs" ] && cmp -s "$work/hosted.out" "$work/candidate.out" && cmp -s "$work/hosted.msg" "$work/candidate.msg"; then
    printf 'agree %s\n' "$label"
    agree=$((agree + 1))
  else
    printf 'differ %s (status %s/%s; stdout ' "$label" "$hs" "$cs"
    if cmp -s "$work/hosted.out" "$work/candidate.out"; then printf 'equal'; else printf 'different'; fi
    printf '; stderr '
    if cmp -s "$work/hosted.msg" "$work/candidate.msg"; then printf 'equal'; else printf 'different'; fi
    printf ')\n'
    differ=$((differ + 1))
    if [ -n "${PARSE_CORPUS_DIFF_DIR:-}" ]; then
      local evidence="$PARSE_CORPUS_DIFF_DIR/case-$differ"
      mkdir -p "$evidence"
      printf '%s\n' "$label" >"$evidence/input.txt"
      printf '%s\n' "$hs" >"$evidence/hosted.status"
      printf '%s\n' "$cs" >"$evidence/candidate.status"
      cp "$work/hosted.out" "$work/hosted.err" "$work/candidate.out" "$work/candidate.err" "$evidence/"
    fi
  fi
}
compare '<no argument>'
while IFS= read -r -d '' file; do
  compare "$file" "$(native_path "$root/$file")"
done < <(find src samples/iyi bench/fixtures -type f -name '*.iyi' -print0)
printf 'summary: %s agree, %s differ\n' "$agree" "$differ"
[ "$differ" -eq 0 ]
