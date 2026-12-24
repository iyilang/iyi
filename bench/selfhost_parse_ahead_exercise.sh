#!/usr/bin/env bash
# The files a program names are parsed on several threads before the loader reads them, a long one in pieces
# (compiler/parse_ahead). The tree a file gets so must be the one a whole parse makes, or there must be none.
#
# 1. The driver (bench/selfhost_parse_ahead_exercise.iyi) builds.
# 2. The prelude and the standard library: every tree is a whole parse's, node by node with its place, at 2 and 8 threads,
#    and all but the few files that ask for what only the loader's own parse knows have one.
# 3. Long files written for the cuts: one that a cut would open inside a text, one with blocks named in every piece, one
#    whose later pieces read a local of the first, one refused in the middle, one with a byte that is no character.
# 4. Mutation proofs.
#
#   bench/selfhost_parse_ahead_exercise.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
REPO=$(pwd)
. bench/lib/host.sh || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then
  echo "a functional Python interpreter is required" >&2
  exit 1
fi
if [ "$HOST_OS" = darwin ]; then
  export PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:"$PATH"
  export LIBRARY_PATH=${LIBRARY_PATH:-/opt/homebrew/opt/bdw-gc/lib}
fi
export IYI_PATH="$(native_path "$REPO/src")"
unset IYI_COMPILER_THREADS IYI_WORKERS
WORK=$(mktemp -d "${TMPDIR:-/tmp}/parse-ahead.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
failed=0
fail() { echo "FAIL: $*"; failed=1; }
. bench/lib/bounded_run.sh
. bench/lib/mutation.sh

DRV="$WORK/ahead$EXE"
build_driver() {
  ./bin/iyi build -o "$(native_path "$1")" "$(native_path bench/selfhost_parse_ahead_exercise.iyi)" >"$1.log" 2>&1
}

# read_ahead DRV THREADS FILE...: the driver's output in $WORK/run.out; the status is 0 when it exited 0.
read_ahead() {
  local drv=$1 threads=$2
  shift 2
  IYI_COMPILER_THREADS=$threads bounded_run 120 "$drv" "$WORK/run" "$@"
  case $? in
    0) [ "$(cat "$WORK/run.status")" = 0 ] || { tail -3 "$WORK/run.err"; return 1; } ;;
    1) echo "the driver did not end in 120 s"; return 1 ;;
    *) echo "the driver could not be run"; exit 2 ;;
  esac
}

echo "== 1. build the driver"
if ! build_driver "$DRV"; then
  cat "$DRV.log"
  echo "SOME PARSE AHEAD CHECKS FAILED"
  exit 1
fi

echo "== 2. the prelude and the standard library"
# Left to the loader: a text that writes a place, two whose later half reads a local of the first, and one that names a
# parameter after a keyword past its first piece.
library_check() {
  local threads left
  for threads in 2 8; do
    read_ahead "$1" "$threads" src/iyi/*.iyi src/std/*.iyi || return 1
    grep '^differs' "$WORK/run.out" && return 1
    left=$(tr -d '\r' <"$WORK/run.out" | sed -n 's/^left //p' | tr '\n' ' ')
    [ "$left" = "src/std/eiy.iyi src/std/float.iyi src/std/int.iyi src/std/io.iyi " ] ||
      { echo "at $threads threads the loader is left: $left"; return 1; }
    grep -q '^read ' "$WORK/run.out" || return 1
  done
}
library_check "$DRV" || fail "the standard library"

echo "== 3. files written for the cuts"
"$PY" - "$(native_path "$WORK")" <<'PY'
import sys

work = sys.argv[1]
# 24 KB of defs, more than the shortest piece; each names two blocks' own parameters.
def run(name, count=300):
    return ''.join(f'def {name}{k}(list : Array(Int32)) : Array(String)\n  list.map(&.succ).map(&.to_s)\nend\n\n' for k in range(count))

texts = {
    'blocks': run('a') + run('b') + run('c'),
    # A cut falls on `def inner`, a line of the text, and what follows it reads as statements too.
    'text': run('a', 150) + 'TEXT = <<-DONE\n' + 'a line of the text\n' * 600 + 'end\n\ndef inner\nend\n\nDONE\n\n' + run('b'),
    'local': 'found = 1\n\n' + run('a') + 'puts found -1\n\n' + run('b'),
    'refused': run('a') + 'def broken(\nend\n\n' + run('b'),
    'late': run('a') + 'class Span\n  def initialize(@end : Int32)\n  end\nend\n\n' + run('b'),
}
for name, text in texts.items():
    with open(f'{work}/{name}.iyi', 'w', newline='\n') as out:
        out.write(text)
with open(f'{work}/byte.iyi', 'wb') as out:
    out.write(run('a').encode() + b'# \xff\n\n' + run('b').encode())
PY
[ $? -eq 0 ] || { echo "the files could not be written"; exit 1; }
cuts_check() {
  local drv=$1 name threads left
  local files=()
  for name in blocks text local late refused byte; do files+=("$(native_path "$WORK/$name.iyi")"); done
  for threads in 2 8; do
    read_ahead "$drv" "$threads" "${files[@]}" || return 1
    grep '^differs' "$WORK/run.out" && return 1
    left=$(tr -d '\r' <"$WORK/run.out" | sed -n 's/^left .*[\/\\]\([a-z]*\)\.iyi$/\1/p' | tr '\n' ' ')
    [ "$left" = "text local late refused byte " ] || { echo "at $threads threads the loader is left: $left"; return 1; }
  done
}
cuts_check "$DRV" || fail "the cuts"
# One worker reads on after the pieces that end in a refusal.
refused_check() {
  local files=() k
  for k in 1 2 3 4; do
    cp "$WORK/refused.iyi" "$WORK/refused$k.iyi"
    files+=("$(native_path "$WORK/refused$k.iyi")")
  done
  read_ahead "$1" 2 "${files[@]}" "$(native_path "$WORK/blocks.iyi")" || return 1
  [ "$(grep -c '^left' "$WORK/run.out")" = 4 ] || { cat "$WORK/run.out"; return 1; }
}
refused_check "$DRV" || fail "a refused piece"

echo "== 4. mutation proofs"
MUTANT="$WORK/mutant$EXE"
mutant_check() {
  build_driver "$MUTANT" || { cat "$MUTANT.log"; echo "the mutant does not build"; return 2; }
  "$@"
}
proof() { prove_mutation "$@" || failed=1; }
AHEAD=src/compiler/parse_ahead.iyi
PARSER=src/compiler/syntax/parser.iyi
proof "two pieces are joined that do not meet" "$PARSER" \
  '      return nil unless parsers[i - 1].piece_after == parsers[i].piece_first' '      nil' -- mutant_check cuts_check "$MUTANT"
proof "the blocks' own names count from one in every piece" "$PARSER" \
  '    other.number_temp_vars(@temp_arg_count)' '    other.number_temp_vars(0)' -- mutant_check cuts_check "$MUTANT"
proof "a piece reads a name without the local before it" "$PARSER" \
  '      @var_scopes.last.each { |name| leave_apart("a local") if @source.byte_index(name, stop) }' '      nil' -- mutant_check cuts_check "$MUTANT"
proof "a parameter's own name counts from one in a later piece" "$PARSER" \
  $'        external_name = param_name unless external_name\n        leave_apart("a parameter\'s own name") if @piece_start > 0\n        param_name = temp_arg_name\n      end\n      ivar' \
  $'        external_name = param_name unless external_name\n        param_name = temp_arg_name\n      end\n      ivar' -- mutant_check cuts_check "$MUTANT"
proof "a piece's lines count from the file's first" "$PARSER" \
  $'    @pos = start\n    @line_number = line' '    @pos = start' -- mutant_check cuts_check "$MUTANT"
proof "a text with a byte that is no character is parsed ahead" "$AHEAD" \
  '    return nil unless well_formed?' '    nil' -- mutant_check cuts_check "$MUTANT"
proof "a refused piece ends its worker" "$AHEAD" \
  $'    group do |g|\n      task = g.spawn { piece.parse }\n      task.value\n    end' '    piece.parse' -- mutant_check refused_check "$MUTANT"

if [ "$failed" -ne 0 ]; then
  echo "SOME PARSE AHEAD CHECKS FAILED"
  exit 1
fi
echo "ALL PARSE AHEAD CHECKS PASSED"
