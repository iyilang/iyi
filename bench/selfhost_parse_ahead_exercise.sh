#!/usr/bin/env bash
# The files a program names are parsed on several threads before the loader reads them, a long one in pieces
# (compiler/parse_ahead). The tree a file gets so must be the one a whole parse makes, or there must be none.
#
# 1. The driver (bench/selfhost_parse_ahead_exercise.iyi) builds.
# 2. The prelude and the standard library: every tree is a whole parse's, node by node with its place, at 2 and 8 threads,
#    and all but the few files that ask for what only the loader's own parse knows have one.
# 3. Long files written for the cuts: one that a cut would open inside a text, one with blocks named in every piece, one
#    whose later pieces read a local of the first, one refused in the middle, one with a byte that is no character. The same
#    in a long type, whose members are cut into runs.
# 4. The same texts as an inline macro writes them, each place with its site and the line it was written on, at the margin
#    and two further in.
# 5. Other words in the comments, where the parser says it has comments, leave the tree and the file's code (SourceCode, what
#    an up-to-date check goes by) as they were; anything else that changes is other code.
# 6. Mutation proofs.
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
# Left to the loader: two texts that write a place (array.iyi's `__iyi_index_fail` takes its caller's `__LINE__`), two
# whose later half reads a local of the first, and one that names a parameter after a keyword past its first piece.
library_check() {
  local threads left
  for threads in 2 8; do
    read_ahead "$1" "$threads" src/iyi/*.iyi src/std/*.iyi || return 1
    grep '^differs' "$WORK/run.out" && return 1
    left=$(tr -d '\r' <"$WORK/run.out" | sed -n 's/^left //p' | tr '\n' ' ')
    [ "$left" = "src/iyi/array.iyi src/std/eiy.iyi src/std/float.iyi src/std/int.iyi src/std/io.iyi " ] ||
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

def inside(text):
    return ''.join('  ' + line if line.strip() else line for line in text.splitlines(True))

texts = {
    'blocks': run('a') + run('b') + run('c'),
    # A cut falls on `def inner`, a line of the text, and what follows it reads as statements too.
    'text': run('a', 150) + 'TEXT = <<-DONE\n' + 'a line of the text\n' * 600 + 'end\n\ndef inner\nend\n\nDONE\n\n' + run('b'),
    'local': 'found = 1\n\n' + run('a') + 'puts found -1\n\n' + run('b'),
    'refused': run('a') + 'def broken(\nend\n\n' + run('b'),
    'members': run('a', 20) + 'class Long(T)\n  @held : T\n\n' + inside(run('b', 1500)) + 'end\n\nstruct Short\nend\n\npub struct Longer\n' + inside(run('c', 1500)) + 'end\n\n' + run('d', 20),
    # The lines of a text in a type look like members, and a run ends among them.
    'membertext': 'class Long\n' + inside(run('a', 500) + 'TEXT = <<-DONE\n' + 'a line of the text\n\n' * 1000 + 'def inner\nend\n\n' * 1500 + 'DONE\n\n' + run('b', 500)) + 'end\n',
    'memberlocal': 'class Long\n' + inside('found = 1\n\n' + run('a', 1000) + 'COUNT = found -1\n\n' + run('b', 1000)) + 'end\n',
    'late': run('a') + 'class Span\n  def initialize(@end : Int32)\n  end\nend\n\n' + run('b'),
}
for name, text in texts.items():
    with open(f'{work}/{name}.iyi', 'w', newline='\n') as out:
        out.write(text)
# A look ahead takes the slash for a division, and what follows the `#` for a comment.
with open(f'{work}/hashes.iyi', 'w', newline='\n') as out:
    out.write('''class Foo # one
  def self.x(r : Regex) : Regex
    r # two
  end
end

f([] of String, {Foo, Foo.x(/ a #b/)})
puts "a # b", '#', "c#{1 # three
}", %w(# d) # four
text = <<-DONE # five
  # six
  DONE
{% kept = 1 # seven
%}
{% if flag?(:linux) %}
  # eight
  puts 1 # nine
{% end %}
''')
with open(f'{work}/byte.iyi', 'wb') as out:
    out.write(run('a').encode() + b'# \xff\n\n' + run('b').encode())
PY
[ $? -eq 0 ] || { echo "the files could not be written"; exit 1; }
MEMBER_PIECES=9
cuts_check() {
  local drv=$1 name threads left
  local files=()
  for name in blocks members text local membertext memberlocal late refused byte; do files+=("$(native_path "$WORK/$name.iyi")"); done
  for threads in 2 8; do
    read_ahead "$drv" "$threads" "${files[@]}" || return 1
    grep '^differs' "$WORK/run.out" && return 1
    left=$(tr -d '\r' <"$WORK/run.out" | sed -n 's/^left .*[\/\\]\([a-z]*\)\.iyi$/\1/p' | tr '\n' ' ')
    [ "$left" = "text local membertext memberlocal late refused byte " ] || { echo "at $threads threads the loader is left: $left"; return 1; }
  done
  # The two long types are cut, and only they: a blocks file in 5 pieces, the members file in 3 and 4 runs of each type.
  read_ahead "$drv" 8 "$(native_path "$WORK/members.iyi")" || return 1
  grep -q "^read 1 files in $MEMBER_PIECES pieces" "$WORK/run.out" || { cat "$WORK/run.out"; return 1; }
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

echo "== 4. what an inline macro writes"
"$PY" - "$(native_path "$WORK")" src/iyi/prelude.iyi src/iyi/concurrency.iyi <<'PY'
import sys

work, *files = sys.argv[1:]
for k, name in enumerate(files):
    with open(name, encoding='utf-8', newline='') as text:
        # No file but the runtime's own may call a def `group`.
        lines = text.read().replace('def group', 'def grouped').split('\n')
    with open(f'{work}/site{k}.iyi', 'w', encoding='utf-8', newline='\n') as out:
        out.write('\n'.join('  ' + line if line else line for line in lines))
PY
[ $? -eq 0 ] || { echo "the texts could not be written"; exit 1; }
sites_check() {
  local threads left
  for threads in 2 8; do
    read_ahead "$1" "$threads" --site "$(native_path "$WORK/site0.iyi")" "$(native_path "$WORK/site1.iyi")" "$(native_path "$WORK/blocks.iyi")" \
      "$(native_path "$WORK/members.iyi")" "$(native_path "$WORK/refused.iyi")" "$(native_path "$WORK/local.iyi")" || return 1
    grep '^differs' "$WORK/run.out" && return 1
    left=$(tr -d '\r' <"$WORK/run.out" | sed -n 's/^left .*[\/\\]\([a-z0-9]*\)\.iyi$/\1/p' | tr '\n' ' ')
    [ "$left" = "refused local " ] || { echo "at $threads threads these have no tree: $left"; return 1; }
    grep -q '^read 6 sites' "$WORK/run.out" || return 1
  done
}
sites_check "$DRV" || fail "an inline macro's text"

echo "== 5. other words in the comments"
comments_check() {
  local threads
  read_ahead "$1" 1 --codes || return 1
  grep '^differs' "$WORK/run.out" && return 1
  grep -q '^asked 27 texts' "$WORK/run.out" || { cat "$WORK/run.out"; return 1; }
  for threads in 1 8; do
    read_ahead "$1" "$threads" --comments "$(native_path "$WORK/hashes.iyi")" src/iyi/*.iyi || return 1
    grep '^differs' "$WORK/run.out" && return 1
    grep -q '^read [0-9][0-9][0-9][0-9]* comments' "$WORK/run.out" || { cat "$WORK/run.out"; return 1; }
  done
}
comments_check "$DRV" || fail "a comment's words"

echo "== 6. mutation proofs"
MUTANT="$WORK/mutant$EXE"
mutant_check() {
  build_driver "$MUTANT" || { cat "$MUTANT.log"; echo "the mutant does not build"; return 2; }
  "$@"
}
proof() { prove_mutation "$@" || failed=1; }
AHEAD=src/compiler/parse_ahead.iyi
PARSER=src/compiler/syntax/parser.iyi
LEXER=src/compiler/syntax/lexer.iyi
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
proof "a piece of an expansion has the places of a file" "$AHEAD" \
  '    parser.line_extras = @extras' '    parser.line_extras = @origins.map { |_| 0 }' -- mutant_check sites_check "$MUTANT"
proof "a place in an expansion is on the line before it" "$LEXER" \
  '    extras[@line_number < extras.size ? @line_number : 0]' '    extras[@line_number < extras.size ? @line_number - 1 : 0]' -- mutant_check sites_check "$MUTANT"
proof "every expansion's places name the first one" "$AHEAD" \
  '    @extras = Lexer.extras_of(@origins, @line, @column, @number)' '    @extras = Lexer.extras_of(@origins, @line, @column, 1)' -- mutant_check sites_check "$MUTANT"
proof "a run of members is put in that does not meet what is around it" "$PARSER" \
  '      return false unless gap.first == runs[i].piece_first && gap.after == runs[i].piece_after' '      nil' -- mutant_check cuts_check "$MUTANT"
proof "the blocks' own names in a run count beside those around it" "$PARSER" \
  '      vars.concat(runs[i].temp_vars)' '      nil' -- mutant_check cuts_check "$MUTANT"
proof "a run goes after the member that follows it" "$PARSER" \
  '    gap.index = among.size' '    gap.index = among.size + 1' -- mutant_check cuts_check "$MUTANT"
proof "a run of members is read without the local before it" "$PARSER" \
  '    @var_scopes.last.each { |name| leave_apart("a local") if @source.byte_index(name, gap.start) }' '    nil' -- mutant_check cuts_check "$MUTANT"
proof "the lines after a run count from its start" "$PARSER" \
  '    @line_number = gap.line' '    nil' -- mutant_check cuts_check "$MUTANT"
proof "a piece begins at the end of what is before it" "$AHEAD" \
  'if at - start == margin && ended && !closing && depth' 'if at - start == margin && ended && depth' -- mutant_check cuts_check "$MUTANT"
proof "what a look ahead took for a comment stays one" "$LEXER" \
  '        marks.pop' '        break' -- mutant_check comments_check "$MUTANT"
proof "the comments of a run of members are not the file's" "$AHEAD" \
  $'          note_comments(read)\n' '' -- mutant_check comments_check "$MUTANT"
INPUTS=src/compiler/command/build_inputs.iyi
proof "a comment may become a place" "$INPUTS" \
  '    return false if mark + 1 < text.bytesize && text.byte_at(mark + 1) == 60_u8' '    nil' -- mutant_check comments_check "$MUTANT"
proof "a comment may hold what a macro begins with" "$INPUTS" \
  $'    return false if text[mark, stop - mark].includes?("{%")\n' '' -- mutant_check comments_check "$MUTANT"
proof "a header's word is a comment" "$INPUTS" \
  '    before == 32_u8 || before == 9_u8' '    true' -- mutant_check comments_check "$MUTANT"
proof "a NUL is a word of a comment" "$INPUTS" \
  $'      return false if text[mark, stop - mark].includes?("\\0")\n' '' -- mutant_check comments_check "$MUTANT"
proof "bytes that are no characters are words of a comment" "$INPUTS" \
  ' || !ModZip.malformed_at(text).nil?' '' -- mutant_check comments_check "$MUTANT"
proof "the code around the comments is not compared" "$INPUTS" \
  '    XXH64.hexdigest(kept.to_s) == digest' '    true' -- mutant_check comments_check "$MUTANT"
proof "what follows the code is not read" "$INPUTS" \
  $'        return false unless text.byte_at(first) == 35_u8 && comment_at?(text, row, first, stop)\n' '' -- mutant_check comments_check "$MUTANT"
proof "a NUL is a word of a comment after the code" "$INPUTS" \
  $'        return false if text[first, stop - first].includes?("\\0")\n' '' -- mutant_check comments_check "$MUTANT"
proof "a carriage return alone is a blank" "$INPUTS" \
  '(byte == 13_u8 && at + 1 < text.bytesize && text.byte_at(at + 1) == 10_u8)' 'byte == 13_u8' -- mutant_check comments_check "$MUTANT"
proof "a line may lose the end it needs" "$INPUTS" \
  '    return false if taken < code && code == text.bytesize &&' '    return false if false &&' -- mutant_check comments_check "$MUTANT"
proof "a refused piece ends its worker" "$AHEAD" \
  $'    group do |g|\n      task = g.spawn { piece.parse }\n      task.value\n    end' '    piece.parse' -- mutant_check refused_check "$MUTANT"

if [ "$failed" -ne 0 ]; then
  echo "SOME PARSE AHEAD CHECKS FAILED"
  exit 1
fi
echo "ALL PARSE AHEAD CHECKS PASSED"
