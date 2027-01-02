#!/usr/bin/env bash
# Exercises the self-hosting compiler foundation, token model, and pure-iyi lexer.
#
#   bash bench/selfhost_lexer_exercise.sh
#
# Verifies:
# 1. Plain compilation and execution of selfhost lexer exercise
# 2. --release compilation and execution
# 3. Normalized token stream parity against the hosted frontend across syntax fixtures
# 4. Malformed-input and boundary rejection handling
# 5. Guarded mutation proofs verifying that test checks catch injected token/lexer defects
#
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh"
require_test_host
IYI="$REPO/bench/lib/hosted"
HOSTED_COMPILER="$REPO/bench/lib/hosted"
. "$REPO/bench/lib/mutation.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
REPO_NATIVE="$(native_path "$REPO")"
WORK_NATIVE="$(native_path "$WORK")"
export IYI_PATH="$REPO_NATIVE/src"
cd "$REPO"

status=0
diverged=0

echo "== 1. Building and running selfhost lexer exercise (plain mode)"
"$IYI" build -o "$WORK_NATIVE/exercise-plain$EXE" "$REPO_NATIVE/bench/selfhost_lexer_exercise.iyi"
"$WORK/exercise-plain$EXE" > "$WORK/plain.out" 2>&1
cat "$WORK/plain.out"

echo
echo "== Checking reported verification counts in plain mode"
for phrase in \
  "testing all 67 keywords... ok (67 keywords verified)" \
  "testing all 58 operators... ok (58 operators verified)" \
  "testing assignment operators... ok (17 assignment operators verified)" \
  "testing unary operators... ok (6 unary operators verified)" \
  "testing number literals (bases, suffixes, floats, signs)... ok (numbers verified)" \
  "testing char and string literals... ok (chars and strings verified)" \
  "testing percent literals (%q, %w, %i, %x, %r)... ok (percent literals verified)" \
  "testing symbol literals... ok (symbols verified)" \
  "testing iyi-specific lexical features (end!, pub, trait, impl, forall, module)... ok (iyi syntax verified)" \
  "testing location tracking (line, column)... ok (locations verified)" \
  "testing boundary conditions (empty, comments only, whitespace only)... ok (boundaries verified)" \
  "testing real syntax fixtures tokenization... ok (1335 tokens across fixtures)" \
  "testing macro tokens and modes... ok (macro tokens verified)" \
  "ALL SELFHOST LEXER CHECKS PASSED SUCCESSFULLY!"; do
  if ! grep -qF "$phrase" "$WORK/plain.out"; then
    echo "  MISSING REPORT: '$phrase'"
    status=1
  else
    echo "  verified report: '$phrase'"
  fi
done

echo
echo "== 2. Building and running selfhost lexer exercise (--release mode)"
"$IYI" build --release -o "$WORK_NATIVE/exercise-release$EXE" "$REPO_NATIVE/bench/selfhost_lexer_exercise.iyi"
"$WORK/exercise-release$EXE" > "$WORK/release.out" 2>&1
cat "$WORK/release.out"

if ! grep -qF "ALL SELFHOST LEXER CHECKS PASSED SUCCESSFULLY!" "$WORK/release.out"; then
  echo "  ERROR: release mode run failed to pass all checks"
  status=1
else
  echo "  release mode verification passed"
fi

echo
echo "== 3. Golden normalized token stream comparison vs hosted frontend"
cat <<'HOSTED_GOLDEN_SCRIPT' > "$WORK/dump_hosted_tokens.cr"
require "compiler/iyi/syntax"

def tok_normalized(t : Iyi::Token) : String
  case t.type
  when .ident?
    if t.keyword?
      kw = t.value.as(Iyi::Keyword)
      "IDENT Keyword::#{kw.to_s.upcase}"
    else
      "IDENT #{escape_s(t.value.to_s)}"
    end
  when .number?
    "NUMBER #{escape_s(t.value.to_s)} #{t.number_kind.to_s}"
  when .const?
    "CONST #{escape_s(t.value.to_s)}"
  when .instance_var?
    "INSTANCE_VAR #{escape_s(t.value.to_s)}"
  when .class_var?
    "CLASS_VAR #{escape_s(t.value.to_s)}"
  when .char?
    "CHAR #{escape_s(t.value.to_s)}"
  when .string?
    "STRING #{escape_s(t.value.to_s)}"
  when .symbol?
    "SYMBOL #{escape_s(t.value.to_s)}"
  when .comment?
    "COMMENT #{escape_s(t.value.to_s)}"
  when .global?
    "GLOBAL #{escape_s(t.value.to_s)}"
  when .global_match_data_index?
    "GLOBAL_MATCH_DATA_INDEX #{escape_s(t.value.to_s)}"
  when .space?
    "SPACE nil"
  when .newline?
    "NEWLINE nil"
  when .eof?
    "EOF nil"
  when .delimiter_start?
    "DELIMITER_START nil"
  when .delimiter_end?
    "DELIMITER_END nil"
  when .string_array_start?
    "STRING_ARRAY_START nil"
  when .string_array_end?
    "STRING_ARRAY_END nil"
  when .symbol_array_start?
    "SYMBOL_ARRAY_START nil"
  when .interpolation_start?
    "INTERPOLATION_START nil"
  when .magic_dir?, .magic_file?, .magic_line?, .magic_end_line?
    "#{t.type.to_s} nil"
  when .underscore?
    "_ nil"
  else
    if t.type.operator?
      "#{t.type.to_s} nil"
    else
      "#{t.type.to_s} #{escape_s(t.value.to_s)}"
    end
  end
end

def escape_s(s : String) : String
  res = "\""
  i = 0
  while i < s.bytesize
    case s.byte_at(i).chr
    when '\n' then res = res + "\\n"
    when '\r' then res = res + "\\r"
    when '\t' then res = res + "\\t"
    when '\\' then res = res + "\\\\"
    when '"'  then res = res + "\\\""
    else res = res + s.byte_at(i).chr.to_s
    end
    i = i + 1
  end
  res + "\""
end

def consume_string_tokens(lexer, state, tokens)
  while true
    tok = lexer.next_string_token(state)
    tokens << tok_normalized(tok)
    state = tok.delimiter_state
    if tok.type.delimiter_end? || tok.type.string_array_end? || tok.type.eof?
      break
    elsif tok.type.interpolation_start?
      curly = 1
      while curly > 0
        sub_tok = lexer.next_token
        tokens << tok_normalized(sub_tok)
        break if sub_tok.type.eof?
        if sub_tok.type.delimiter_start? || sub_tok.type.string_array_start? || sub_tok.type.symbol_array_start?
          consume_string_tokens(lexer, sub_tok.delimiter_state, tokens)
        elsif sub_tok.type.op_lcurly?
          curly += 1
        elsif sub_tok.type.op_rcurly?
          curly -= 1
        end
      end
    end
  end
end

def tokenize_stream(source, filename)
  lexer = Iyi::Lexer.new(source)
  lexer.filename = filename
  tokens = [] of String

  in_path = false
  while true
    if in_path
      lexer.wants_regex = false
      lexer.slash_is_regex = false
    end

    tok = lexer.next_token
    tokens << tok_normalized(tok)
    break if tok.type.eof?

    if tok.keyword?(:module) || tok.keyword?(:import) || tok.keyword?(:using)
      in_path = true
    elsif tok.type.newline? || tok.type.op_semicolon?
      in_path = false
    end

    if tok.type.delimiter_start? || tok.type.string_array_start? || tok.type.symbol_array_start?
      consume_string_tokens(lexer, tok.delimiter_state, tokens)
    end
  end
  tokens
end

for_fixture = ARGV[0]
source = File.read(for_fixture)
tokens = tokenize_stream(source, for_fixture)
puts tokens.join("\n")
HOSTED_GOLDEN_SCRIPT

CRYSTAL_PATH="$REPO_NATIVE/src" "$HOSTED_COMPILER" build -o "$WORK_NATIVE/dump_hosted$EXE" "$WORK_NATIVE/dump_hosted_tokens.cr"

fixture_count=0
total_matched_tokens=0

for fixture in \
  "$REPO"/samples/iyi/basics.iyi \
  "$REPO"/samples/iyi/calc.iyi \
  "$REPO"/samples/iyi/config.iyi \
  "$REPO"/samples/iyi/shapes.iyi \
  "$REPO"/samples/iyi/errors.iyi \
  "$REPO"/samples/iyi/format.iyi \
  "$REPO"/samples/iyi/formatting.iyi \
  "$REPO"/samples/iyi/generics.iyi \
  "$REPO"/samples/iyi/grid.iyi \
  "$REPO"/samples/iyi/hello.iyi \
  "$REPO"/samples/iyi/immutable.iyi \
  "$REPO"/samples/iyi/init_order.iyi \
  "$REPO"/samples/iyi/inventory.iyi \
  "$REPO"/samples/iyi/io.iyi \
  "$REPO"/samples/iyi/modules.iyi \
  "$REPO"/samples/iyi/sessions.iyi \
  "$REPO"/samples/iyi/socket.iyi \
  "$REPO"/samples/iyi/visited.iyi \
  "$REPO"/samples/iyi/webapp.iyi \
  "$REPO"/samples/iyi/workers.iyi \
  "$REPO"/samples/iyi/std_iterator.iyi \
  "$REPO"/samples/iyi/std_text.iyi \
  "$REPO"/samples/iyi/std_time.iyi \
  "$REPO"/samples/iyi/collections.iyi \
  "$REPO"/samples/iyi/derive.iyi \
  "$REPO"/samples/iyi/files.iyi \
  "$REPO"/samples/iyi/calc/ast.iyi \
  "$REPO"/samples/iyi/calc/lexer.iyi \
  "$REPO"/samples/iyi/calc/parser.iyi \
  "$REPO"/samples/iyi/kemal/dsl.iyi \
  "$REPO"/samples/iyi/kemal/router.iyi \
  "$REPO"/samples/iyi/app/formal.iyi \
  "$REPO"/samples/iyi/app/greeter.iyi \
  "$REPO"/samples/iyi/boot/config.iyi \
  "$REPO"/samples/iyi/boot/registry.iyi \
  "$REPO"/bench/fixtures/lexmode_macro_tokens.iyi \
  "$REPO"/bench/fixtures/lexmode_string_concat_and_magic.iyi \
  "$REPO"/bench/fixtures/lexmode_octal_escapes.iyi \
  "$REPO"/bench/fixtures/lexmode_number_range.iyi \
  "$REPO"/bench/fixtures/lexmode_unicode_constants.iyi; do
  name="$(basename "$fixture")"
  rel="${fixture#$REPO/}"
  fixture_native="$(native_path "$fixture")"
  "$WORK/dump_hosted$EXE" "$fixture_native" > "$WORK/golden_$name.txt"
  "$WORK/exercise-release$EXE" "$fixture_native" > "$WORK/selfhost_$name.txt"
  if diff -u "$WORK/golden_$name.txt" "$WORK/selfhost_$name.txt" > "$WORK/diff_$name.txt"; then
    count="$(wc -l < "$WORK/selfhost_$name.txt" | tr -d ' ')"
    echo "  $rel: identical ($count normalized tokens match hosted frontend)"
    total_matched_tokens=$((total_matched_tokens + count))
  else
    echo "  ERROR: mismatch in $rel"
    diverged=$((diverged + 1))
    cat "$WORK/diff_$name.txt"
    status=1
  fi
  fixture_count=$((fixture_count + 1))
done

echo "  Parity summary: $((fixture_count - diverged))/$fixture_count syntax fixtures match ($total_matched_tokens total tokens)"

echo
echo "== 3b. The place of every token, over runs of words, blanks and comments"
# lexmode_byte_runs read as code and lexmode_byte_runs_macro as a macro's body, each token with its file, line and column.
cat > "$WORK/places_hosted.cr" <<'HOSTED_PLACES'
require "compiler/iyi/syntax"

def show(token, indent = "")
  type = token.type
  text = type.ident? || type.const? || type.macro_literal? ? "#{type} #{token.value.to_s.inspect}" : "-"
  puts "#{indent}#{text} #{token.filename}:#{token.line_number}:#{token.column_number}"
end

lexer = Iyi::Lexer.new(File.read(ARGV[1]))
lexer.filename = "given.iyi"
state = Iyi::Token::MacroState.default
# The blanks after an expression are skipped, as `\}}` asks.
skip = false
while true
  token = ARGV[0] == "macro" ? lexer.next_macro_token(state, skip) : lexer.next_token
  skip = token.type.macro_expression_start?
  show(token)
  break if token.type.eof? || token.type.macro_end?
  state = token.macro_state if ARGV[0] == "macro"
  if token.type.macro_expression_start? || token.type.macro_control_start?
    until token.type.op_rcurly? || token.type.op_percent_rcurly?
      token = lexer.next_token
      show(token, "  ")
    end
    lexer.next_token if token.type.op_rcurly?
  end
end
HOSTED_PLACES
cat > "$WORK/places_port.iyi" <<'PORT_PLACES'
import compiler/syntax/token::{Token, TokenKind, MacroState}
import compiler/syntax/lexer::{Lexer}

def show(token : Token, indent : String = "") : Nil
  type = token.type
  named = type == TokenKind::IDENT || type == TokenKind::CONST || type == TokenKind::MACRO_LITERAL
  text = named ? "#{type} #{token.value.inspect}" : "-"
  puts "#{indent}#{text} #{token.filename}:#{token.line_number}:#{token.column_number}"
end

lexer = Lexer.new(File.read(Program.args[1]), "given.iyi")
state = MacroState.default
skip = false
while true
  token = Program.args[0] == "macro" ? lexer.next_macro_token(state, skip) : lexer.next_token
  skip = token.type == TokenKind::MACRO_EXPRESSION_START
  show(token)
  break if token.type == TokenKind::EOF || token.type == TokenKind::MACRO_END
  state = token.macro_state if Program.args[0] == "macro"
  if token.type == TokenKind::MACRO_EXPRESSION_START || token.type == TokenKind::MACRO_CONTROL_START
    until token.type == TokenKind::OP_RCURLY || token.type == TokenKind::OP_PERCENT_RCURLY
      token = lexer.next_token
      show(token, "  ")
    end
    lexer.next_token if token.type == TokenKind::OP_RCURLY
  end
end
PORT_PLACES
CRYSTAL_PATH="$REPO_NATIVE/src" "$HOSTED_COMPILER" build -o "$WORK_NATIVE/places_hosted$EXE" "$WORK_NATIVE/places_hosted.cr"
check_places() {
  local mode fixture
  rm -f "$WORK/places_port$EXE"
  if ! "$IYI" build -o "$WORK_NATIVE/places_port$EXE" "$WORK_NATIVE/places_port.iyi" > "$WORK/places.build.log" 2>&1; then
    echo "INVALID MUTANT: the place dump failed to build"
    cat "$WORK/places.build.log"
    [ "${_PM_ARMED:-0}" = 1 ] && return 0
    return 1
  fi
  for mode in code macro; do
    fixture="lexmode_byte_runs.fixture"
    [ "$mode" = macro ] && fixture="lexmode_byte_runs_macro.fixture"
    "$WORK/places_hosted$EXE" "$mode" "$(native_path "$REPO/bench/fixtures/$fixture")" > "$WORK/places_hosted.txt" || return 2
    "$WORK/places_port$EXE" "$mode" "$(native_path "$REPO/bench/fixtures/$fixture")" > "$WORK/places_port.txt" 2>&1
    diff "$WORK/places_hosted.txt" "$WORK/places_port.txt" || return 1
    echo "  $fixture: $(wc -l < "$WORK/places_port.txt" | tr -d ' ') tokens at hosted's places"
  done
}
check_places || status=1

echo
echo "== 4. Malformed-input and boundary rejection checks"
for bad in \
  "\"unterminated string" \
  "'unterminated char" \
  "123_xyz" \
  "1__0" \
  "0123" \
  "0b1.0" \
  "0o1.0" \
  ":\"unterminated symbol" \
  "\"\\u{123\"" \
  "\"\\u{12G4}\"" \
  "1e_2" \
  "\"hello #{ 1 + 2 \""; do
  printf '%s' "$bad" > "$WORK/invalid-lexer.iyi"
  if "$WORK/exercise-release$EXE" "$WORK_NATIVE/invalid-lexer.iyi" > "$WORK/invalid-lexer.log" 2>&1; then
    echo "  ERROR: expected failure for malformed input: $bad"
    status=1
  elif grep -qF "Syntax error" "$WORK/invalid-lexer.log"; then
    echo "  properly rejected: $bad"
  else
    echo "  ERROR: malformed input failed without a lexer syntax error: $bad"
    cat "$WORK/invalid-lexer.log"
    status=1
  fi
done

# The sentence of a refusal is hosted's: a NUL byte inside the source is refused where the lexer reaches it (it took
# it for the end of the file, so `puts 1<NUL>puts 2` built as `puts 1`), and an integer literal wider than its kind is
# refused with the type and the suffix that would take it (a number past a UInt64 was taken for an Int128, and one
# written in another base wrapped at 64 bits). Each case is a printf format for the program's bytes.
SENTENCE_CASES=(
  'nul_end:puts 1\n\000'
  'nul_mid:puts 1\000\nputs 2\n'
  'nul_comment:# a\000b\nputs 1\n'
  'nul_after_semicolon:puts 1; \000 puts 2\n'
  'nul_start:\000puts 1\n'
  'num_u64:x = 18446744073709551616\n'
  'num_neg_i64:x = -9223372036854775809\n'
  'num_neg_20:x = -18446744073709551615\n'
  'num_30_digits:x = 123456789012345678901234567890\n'
  'num_neg_30_digits:x = -123456789012345678901234567890\n'
  'num_i128:x = 170141183460469231731687303715884105728\n'
  'num_u128:x = 340282366920938463463374607431768211455\n'
  'num_past_u128:x = 340282366920938463463374607431768211456\n'
  'num_39_nines:x = 999999999999999999999999999999999999999\n'
  'num_hex_u64:x = 0x10000000000000000\n'
  'num_hex_80_bits:x = 0x100000000000000000000\n'
  'num_hex_past_u128:x = 0x100000000000000000000000000000000\n'
  'num_underscored:x = 1_8446744073709551616\n'
  'suf_i8:x = 300_i8\n'
  'suf_u8_negative:x = -1_u8\n'
  'suf_u64:x = 18446744073709551616_u64\n'
  'suf_i128:x = 340282366920938463463374607431768211456_i128\n'
  'suf_u128:x = 340282366920938463463374607431768211456_u128\n'
  'suf_hex_i32:x = 0xffffffff_i32\n'
)

# check_lexer_sentences EXE: 1 when EXE's refusal of a case words it other than hosted's, or accepts it; 2 when the
# hosted compiler gave no refusal to compare with.
check_lexer_sentences() {
  local entry name format want got
  for entry in "${SENTENCE_CASES[@]}"; do
    name="${entry%%:*}"
    format="${entry#*:}"
    printf "$format" > "$WORK/sentence-$name.iyi"
    "$IYI" build -o "$WORK_NATIVE/sentence-hosted$EXE" "$WORK_NATIVE/sentence-$name.iyi" > "$WORK/sentence-$name.hosted" 2>&1 || true
    want="$(grep -a -m1 '^Error: ' "$WORK/sentence-$name.hosted" | sed 's/^Error: //')"
    if [ -z "$want" ]; then
      echo "  sentence case $name: hosted gave no Error line"
      cat "$WORK/sentence-$name.hosted"
      return 2
    fi
    "$1" "$WORK_NATIVE/sentence-$name.iyi" > "$WORK/sentence-$name.port" 2>&1 || true
    got="$(grep -a -m1 'Syntax error in' "$WORK/sentence-$name.port" | sed 's/^.*Syntax error in .*\.iyi:[0-9]*:[0-9]*: //')"
    if [ "$got" != "$want" ]; then
      echo "  sentence case $name: hosted '$want', port '$got'"
      return 1
    fi
  done
  return 0
}

echo
echo "== 4b. Refusals the lexer words as hosted does (NUL bytes, integer literals past their kind)"
if check_lexer_sentences "$WORK/exercise-release$EXE"; then
  echo "  ${#SENTENCE_CASES[@]} refusals carry hosted's sentence"
else
  status=1
fi

echo
echo "== 5. Guarded mutation proofs (verify patch applies, exercise fails, revert passes)"

# A build or launch failure is an invalid mutant, not a caught defect.
check_exercise_must_fail() {
  rm -f "$WORK/mut-exercise$EXE"
  if ! "$IYI" build -o "$WORK_NATIVE/mut-exercise$EXE" "$REPO_NATIVE/bench/selfhost_lexer_exercise.iyi" > "$WORK/mut-build.log" 2>&1; then
    echo "INVALID MUTANT: lexer exercise failed to build"
    cat "$WORK/mut-build.log"
    return 0
  fi
  if [ ! -x "$WORK/mut-exercise$EXE" ]; then
    echo "INVALID MUTANT: lexer exercise executable is missing"
    return 0
  fi
  if "$WORK/mut-exercise$EXE" > "$WORK/mut-run.log" 2>&1; then
    return 0
  fi
  if grep -qE 'Assertion failed:|Syntax error' "$WORK/mut-run.log"; then
    return 1
  fi
  echo "INVALID MUTANT: lexer exercise failed without an assertion or syntax error"
  cat "$WORK/mut-run.log"
  return 0
}

prove_mutation "a question mark is passed over as part of a word" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  "|| b == 95_u8 || (b >= 48_u8 && b <= 57_u8)" \
  "|| b == 95_u8 || b == 63_u8 || (b >= 48_u8 && b <= 57_u8)" \
  -- check_places || status=1
prove_mutation "the bytes passed over are not counted in the column" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  "    incr_column_number(pos - first)" \
  "    incr_column_number(0)" \
  -- check_places || status=1
prove_mutation "a macro body's comment passes over a brace" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  "b != 10_u8 && b != 123_u8 && b != 92_u8" \
  "b != 10_u8 && b != 92_u8" \
  -- check_places || status=1
prove_mutation "a token after a pragma keeps the file of the one before" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  $'    @pragma_file = true\n    sync_token_place' \
  $'    @pragma_file = true' \
  -- check_places || status=1
prove_mutation "a line of a macro body starts in column 2" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  $'        incr_line_number(0)\n        whitespace = true' \
  $'        incr_line_number(1)\n        whitespace = true' \
  -- check_places || status=1
prove_mutation "a line skipped after a macro expression starts in column 2" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  $'        incr_line_number(0)\n      end\n      next_char' \
  $'        incr_line_number(1)\n      end\n      next_char' \
  -- check_places || status=1

prove_mutation "altering keyword 'pub' recognition in lexer" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  "check_ident_or_keyword(Keyword::PUB" \
  "check_ident_or_keyword(Keyword::DEF" \
  -- check_exercise_must_fail || status=1

prove_mutation "altering operator '!' recognition in lexer" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  "@token.type = TokenKind::OP_BANG" \
  "@token.type = TokenKind::OP_TILDE" \
  -- check_exercise_must_fail || status=1

prove_mutation "altering base 16 prefix handling" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  "when 'x' then base = 16" \
  "when 'x' then base = 10" \
  -- check_exercise_must_fail || status=1

prove_mutation "altering Token#keyword? in token model" \
  "$REPO/src/compiler/syntax/token.iyi" \
  "@type == TokenKind::IDENT && !@keyword.nil?" \
  "@type == TokenKind::IDENT && false" \
  -- check_exercise_must_fail || status=1

# The hex digit of an upper-case letter is computed at two sites, hex_value and
# char_to_digit. The original sed replaced both, so every occurrence is replaced.
prove_mutation_all "altering hex digit calculation in lexer" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  "ch.ord - 65 + 10" \
  "-1" \
  -- check_exercise_must_fail || status=1

prove_mutation "altering macro control start recognition in next_macro_token" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  "next_char(TokenKind::MACRO_CONTROL_START)" \
  "next_char(TokenKind::MACRO_EXPRESSION_START)" \
  -- check_exercise_must_fail || status=1

# check_octal_fixture: the mutant's tokens for the octal fixture differ from the hosted tokens (the golden). The mutant is
# built in plain mode, which runs the same tokenizer as release mode when given a file.
check_octal_fixture() {
  rm -f "$WORK/mut-exercise$EXE"
  if ! "$IYI" build -o "$WORK_NATIVE/mut-exercise$EXE" "$REPO_NATIVE/bench/selfhost_lexer_exercise.iyi" > "$WORK/mut-build.log" 2>&1 ||
     [ ! -x "$WORK/mut-exercise$EXE" ]; then
    echo "INVALID MUTANT: lexer exercise failed to build"
    cat "$WORK/mut-build.log"
    return 0
  fi
  "$WORK/mut-exercise$EXE" "$(native_path "$REPO/bench/fixtures/lexmode_octal_escapes.iyi")" > "$WORK/mut-octal.out" 2>&1 || true
  if cmp -s "$WORK/golden_lexmode_octal_escapes.iyi.txt" "$WORK/mut-octal.out"; then
    return 0
  fi
  return 1
}

prove_mutation "altering the octal escape to read two digits" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  "while count <= 3 && peek_next_char >= '0' && peek_next_char <= '7'" \
  "while count < 2 && peek_next_char >= '0' && peek_next_char <= '7'" \
  -- check_octal_fixture || status=1
# check_lexer_refusals: the mutant's refusal of a case words it other than hosted's (or accepts it). The mutant is built in
# plain mode, which runs the same tokenizer as release mode when given a file.
check_lexer_refusals() {
  local rc
  rm -f "$WORK/mut-exercise$EXE"
  if ! "$IYI" build -o "$WORK_NATIVE/mut-exercise$EXE" "$REPO_NATIVE/bench/selfhost_lexer_exercise.iyi" > "$WORK/mut-build.log" 2>&1 ||
     [ ! -x "$WORK/mut-exercise$EXE" ]; then
    echo "INVALID MUTANT: lexer exercise failed to build"
    cat "$WORK/mut-build.log"
    return 0
  fi
  if check_lexer_sentences "$WORK/mut-exercise$EXE"; then
    return 0
  else
    rc=$?
    [ "$rc" -eq 1 ] && return 1
    echo "INVALID MUTANT: the hosted oracle failed"
    return 0
  fi
}

prove_mutation "a NUL byte short of the end is taken for the end of the source" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  "    return unless current_pos < @source.bytesize" \
  "    return" \
  -- check_lexer_refusals || status=1

prove_mutation "an unsuffixed integer past a UInt64 is taken for an Int128" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  $'    elsif sz < 39\n      integer_doesnt_fit(literal, limit_type, "i128", start_pos)' \
  $'    elsif sz < 39\n      NumberKind::I128' \
  -- check_lexer_refusals || status=1

prove_mutation "a suffixed integer past its kind is taken as written" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  $'    unless fits\n      number_error("#{literal} doesn\'t fit in an #{type_name}", start_pos)' \
  $'    unless true\n      number_error("#{literal} doesn\'t fit in an #{type_name}", start_pos)' \
  -- check_lexer_refusals || status=1

check_unicode_fixture() {
  rm -f "$WORK/mut-exercise$EXE"
  if ! "$IYI" build -o "$WORK_NATIVE/mut-exercise$EXE" "$REPO_NATIVE/bench/selfhost_lexer_exercise.iyi" > "$WORK/mut-build.log" 2>&1 ||
     [ ! -x "$WORK/mut-exercise$EXE" ]; then
    echo "INVALID MUTANT: lexer exercise failed to build"
    cat "$WORK/mut-build.log"
    return 0
  fi
  "$WORK/mut-exercise$EXE" "$(native_path "$REPO/bench/fixtures/lexmode_unicode_constants.iyi")" > "$WORK/mut-unicode.out" 2>&1 || true
  if cmp -s "$WORK/golden_lexmode_unicode_constants.iyi.txt" "$WORK/mut-unicode.out"; then
    return 0
  fi
  return 1
}

prove_mutation "a capital outside ASCII starts a name, not a constant" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  "(char.ord > 0x9F && (Unicode.uppercase?(char)" \
  "(char.ord > 0x10FFFF && (Unicode.uppercase?(char)" \
  -- check_unicode_fixture || status=1
prove_mutation "a title-case letter starts a name, not a constant" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  "(Unicode.uppercase?(char) || Unicode.titlecase?(char))" \
  "Unicode.uppercase?(char)" \
  -- check_unicode_fixture || status=1

check_number_range_fixture() {
  rm -f "$WORK/mut-exercise$EXE"
  if ! "$IYI" build -o "$WORK_NATIVE/mut-exercise$EXE" "$REPO_NATIVE/bench/selfhost_lexer_exercise.iyi" > "$WORK/mut-build.log" 2>&1 ||
     [ ! -x "$WORK/mut-exercise$EXE" ]; then
    echo "INVALID MUTANT: lexer exercise failed to build"
    cat "$WORK/mut-build.log"
    return 0
  fi
  "$WORK/mut-exercise$EXE" "$(native_path "$REPO/bench/fixtures/lexmode_number_range.iyi")" > "$WORK/mut-number-range.out" 2>&1 || true
  if cmp -s "$WORK/golden_lexmode_number_range.iyi.txt" "$WORK/mut-number-range.out"; then
    return 0
  fi
  return 1
}

prove_mutation "a literal in another base is read in the wrong digits" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  "          v = digits[j] * base + carry" \
  "          v = digits[j] * 10 + carry" \
  -- check_number_range_fixture || status=1

prove_mutation "a literal in another base loses the digits past one carried" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  $'        while carry > 0\n          digits << carry % 10' \
  $'        if carry > 0\n          digits << carry % 10' \
  -- check_number_range_fixture || status=1

prove_mutation "a literal of 20 digits that fits a UInt64 is refused" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  $'      if fits_in_u64?(num_str)\n        warn_large_literal' \
  $'      if false\n        warn_large_literal' \
  -- check_number_range_fixture || status=1

echo
echo "== Rebuilding and running restored lexer exercise"
"$IYI" build --release -o "$WORK_NATIVE/exercise-restored$EXE" "$REPO_NATIVE/bench/selfhost_lexer_exercise.iyi"
"$WORK/exercise-restored$EXE" >/dev/null
echo "== Verification clean state confirmed"

echo
if [ "$status" -eq 0 ]; then
  echo "== ALL SELFHOST LEXER EXERCISE CHECKS PASSED!"
else
  echo "== SOME CHECKS FAILED!"
fi

exit $status
