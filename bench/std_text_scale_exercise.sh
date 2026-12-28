#!/usr/bin/env bash
# The library's text building is linear. Runs bench/std_text_scale_exercise.iyi - eight
# megabytes through join, reverse, tr, gsub, delete, squeeze, Regex#replace,
# each_line, String.build, Enumerable#join, String.join, CSV.build,
# HTTP.decode_chunked, center and a near-miss search, each checked - plain
# and optimised, and holds the work of one megabyte to twenty-four times that of
# an eighth of one: linear it is eight times, and quadratic sixty-four. Work is
# instructions on macOS and CPU time elsewhere (bench/lib/work.py); it was a
# clock of twenty seconds, which a faster machine's broken copy fits in.
# Proves the count catches a builder that grows by a fixed step rather than
# doubling: every method above then copies what it has written on each
# write, which is the `result = result + piece` shape they all had; and that
# it catches a join, a CSV build or a search that goes back to its quadratic
# shape on its own.
#
#     bash bench/std_text_scale_exercise.sh
#
# Needs `make` and python3 first. Exits non-zero if any step fails.

set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
IYI="${IYI:-$REPO/bin/iyi}"
WORK="$(mktemp -d)"
PSEP=":"
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    REPO="$(cygpath -m "$REPO")"
    WORK="$(cygpath -m "$WORK")"
    PSEP=";"
    ;;
esac
trap 'rm -rf "$WORK"' EXIT

PY=""
for candidate in python3 python; do
  if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import sys' >/dev/null 2>&1; then
    PY="$candidate"
    break
  fi
done
[ -n "$PY" ] || { echo "text scale gate: FAILED: python3 counts the work, and none runs here"; exit 1; }
. "$REPO/bench/lib/work_bound.sh"

status=0
DONE="each checked"

# linear <program>: 0 when the work of 1 MB is at most 24 times that of 128 KB, 1 when it is more, 2 when a run fails.
linear() {
  local cost
  cost="$(work_cost 3 "$1" 128)" || return 2
  work_bounded 24 "$cost" "$1.scaled" "$1" 1024 || return $?
  [ "$(cat "$1.scaled.status")" = 0 ] && grep -q "$DONE" "$1.scaled.out" || return 2
}

run_case() {
  local label="$1" name="$2"
  shift 2
  if ! "$IYI" build "$@" -o "$WORK/$name" "$REPO/bench/std_text_scale_exercise.iyi" >"$WORK/$name.build" 2>&1; then
    echo "  FAIL: $label: build failed"
    sed -n '1,12p' "$WORK/$name.build"
    status=1
    return
  fi
  timeout 600 "$WORK/$name" >"$WORK/$name.out" 2>&1
  local code=$?
  if [ "$code" -ne 0 ] || ! grep -q "$DONE" "$WORK/$name.out"; then
    echo "  FAIL: $label exited $code:"
    tail -3 "$WORK/$name.out" | sed 's/^/    /'
    status=1
    return
  fi
  linear "$WORK/$name"
  case $? in
    0) echo "  ok   $label, 1 MB for $WORK_TIMES times the work of 128 KB; $(cat "$WORK/$name.out")" ;;
    1) echo "  FAIL: $label: 1 MB cost $WORK_TIMES times the work of 128 KB, past 24"; status=1 ;;
    *) echo "  FAIL: $label: its work could not be told: $(tail -c 300 "$WORK/$name.scaled.err")"; status=1 ;;
  esac
}

echo "== eight megabytes, plain and optimised"
run_case "default" plain
run_case "release" optimised --release

echo
# proves_slow <label> <dir> <std|iyi> <file under src/std or src/iyi> <sed script>: the exercise over a copy of the
# library changed by the script costs more than linear work.
proves_slow() {
  local label="$1" dir="$2" tree="$3" file="$4" script="$5"
  mkdir -p "$WORK/$dir/$tree"
  cp -R "$REPO/src/$tree/." "$WORK/$dir/$tree/"
  sed -e "$script" "$REPO/src/$tree/$file" > "$WORK/$dir/$tree/$file"
  if cmp -s "$REPO/src/$tree/$file" "$WORK/$dir/$tree/$file"; then
    echo "  FAIL: $label: the patch changed nothing"
    status=1
    return
  fi
  if ! IYI_PATH="$WORK/$dir${PSEP}$REPO/src" "$IYI" build --release \
       -o "$WORK/$dir/program" "$REPO/bench/std_text_scale_exercise.iyi" >"$WORK/$dir/build" 2>&1; then
    echo "  FAIL: $label: the patched library did not build"
    sed -n '1,12p' "$WORK/$dir/build"
    status=1
    return
  fi
  linear "$WORK/$dir/program"
  case $? in
    1) echo "  caught: $label: 1 MB cost more than 24 times the work of 128 KB" ;;
    0) echo "  FAIL: $label: 1 MB cost $WORK_TIMES times the work of 128 KB, so the count proves nothing"; status=1 ;;
    *) echo "  FAIL: $label: the copy did not run: $(tail -c 300 "$WORK/$dir/program.scaled.err")"; status=1 ;;
  esac
}

echo "== the count catches a builder that does not double"
proves_slow "a builder that grows by a fixed step" stepped iyi "string.iyi" \
  's/^      capacity = capacity \* 2$/      capacity = capacity + 16/'

echo
echo "== the count catches a library builder that copies what it has"
# The builder doubles, and a method that asks it for everything written so
# far on each piece copies that text anyway: `Enumerable#join` taking
# `io.to_s` per element is the `result = result + piece` it had, on the
# builder's own terms.
proves_slow "Enumerable#join copying per element" copying_join std "enumerable.iyi" \
  's/^        io << e.to_s$/        io << io.to_s[0, 0] + e.to_s/'
proves_slow "CSV.build copying per field" copying_csv std "csv.iyi" \
  's/^          io << escape(fields\[c\])$/          io << io.to_s[0, 0] + escape(fields[c])/'
# And a search that never leaves the naive loop, however much it compares.
proves_slow "a search that stays naive" naive_search iyi "string.iyi" \
  's/^      break if spent > 4 \* (i - offset) + 64$/      spent = 0/'
proves_slow "an rindex that stays naive" naive_rindex std "text.iyi" \
  's/^      break if spent > 4 \* (start - i) + 64$/      spent = 0/'
proves_slow "a literal pattern compared from each position" naive_literal std "regex.iyi" \
  's/^    text.byte_index(literal, from)$/    i = from\n    while i + literal.bytesize <= text.bytesize\n      return i if text[i, literal.bytesize] == literal\n      i = i + 1\n    end\n    nil/'

echo
if [ "$status" -eq 0 ]; then
  echo "text scale gate: every step held"
else
  echo "text scale gate: FAILED"
fi
exit "$status"
