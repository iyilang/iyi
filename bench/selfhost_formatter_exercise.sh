#!/usr/bin/env bash
# Hold the self-hosted `tool format` to the hosted one: the same text, messages and exit codes.
#
# The standalone iyi-format program is the self-hosted compiler's own command (src/compiler/command/format.iyi) without
# the compiler around it. bench/selfhost_formatter_compare.py runs both over every source of the checkout, over sources
# with their layout disturbed, and over the command line; the broken copies below show that a fixture sees each rule.
#
#   bash bench/selfhost_formatter_exercise.sh
set -u
status=0
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then
  echo "  FAILED: Python is required for the comparisons" >&2
  exit 1
fi
IYI="$REPO/bin/iyi"
. "$REPO/bench/lib/mutation.sh" || exit 1
FMT="$REPO/src/compiler/tools/formatter.iyi"
COMMAND_SRC="$REPO/src/compiler/command/format.iyi"
PARSER_SRC="$REPO/src/compiler/syntax/parser.iyi"
LEXER_SRC="$REPO/src/compiler/syntax/lexer.iyi"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
REPO_NATIVE="$(native_path "$REPO")" || exit 1
WORK_NATIVE="$(native_path "$WORK")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
cd "$REPO" || exit 1
# The mutation helper retains only a log tail; what a proof detected goes to the gate's own output.
exec 3>&1
HOSTED="$(native_path "$REPO/.build/iyi$EXE")"
COMPARE="$(native_path "$REPO/bench/selfhost_formatter_compare.py")"

build_format() {
  "$IYI" build -o "$WORK_NATIVE/$1$EXE" "$REPO_NATIVE/src/compiler/tools/format.iyi" > "$WORK/$1.log" 2>&1 && [ -x "$WORK/$1$EXE" ]
}

echo "== 1. Building iyi-format"
if ! build_format iyi-format; then
  cat "$WORK/iyi-format.log"
  echo "FAILED: could not build src/compiler/tools/format.iyi"
  exit 1
fi

echo "== 2. Every source of the checkout"
"$PY" "$COMPARE" tree "$REPO_NATIVE" "$HOSTED" "$WORK_NATIVE/iyi-format$EXE" "$WORK_NATIVE/tree" || status=1

echo "== 3. Sources with their layout disturbed, formatted twice"
"$PY" "$COMPARE" mangle "$REPO_NATIVE" "$HOSTED" "$WORK_NATIVE/iyi-format$EXE" "$WORK_NATIVE/mangle" || status=1

echo "== 4. The command line"
"$PY" "$COMPARE" cli "$HOSTED" "$WORK_NATIVE/iyi-format$EXE" "$WORK_NATIVE/cli" || status=1

echo "== 5. Mutation proofs: each broken copy must be seen by the fixture it names"
MUTATIONS_RUN=0
# Whether *$2*, built from the sources as they stand, formats the fixture as hosted does: 1 when it does not, 2 when the
# question could not be asked.
check_fixture() {
  local rel="$1" program="$2" rc=0 named=input.iyi
  # A `.cr` file has other words than an iyi one.
  [ "${rel##*.}" != cr ] || named=input.cr
  cp "$REPO/$rel" "$WORK/input" || return 2
  "$IYI" tool format --stdin-filename "$named" - < "$WORK/input" > "$WORK/hosted.out" 2> "$WORK/hosted.err"
  [ $? -le 1 ] || return 2
  "$WORK/$program$EXE" --stdin-filename "$named" - < "$WORK/input" > "$WORK/port.out" 2> "$WORK/port.err" || rc=$?
  case "$rc" in
    0) ;;
    126 | 127 | 137 | 143) echo "INVALID MUTANT: could not run on $rel (exit $rc)" >&3; return 2 ;;
    *) if ! cmp -s "$WORK/hosted.err" "$WORK/port.err"; then
         echo "  DETECTED: $rel: $(head -1 "$WORK/port.err")" >&3
         return 1
       fi ;;
  esac
  cmp -s "$WORK/hosted.out" "$WORK/port.out" && return 0
  echo "  DETECTED: $rel: $(diff "$WORK/hosted.out" "$WORK/port.out" | sed -n 2p)" >&3
  return 1
}
# The mutation helper takes any failure for a detection, so an invalid mutant answers 0.
check_mutant() {
  local rc=0
  if ! build_format mutant; then
    echo "INVALID MUTANT: iyi-format failed to build: $(head -5 "$WORK/mutant.log")" >&3
    return 0
  fi
  if [ "$1" = cli ]; then
    "$PY" "$COMPARE" cli "$HOSTED" "$WORK_NATIVE/mutant$EXE" "$WORK_NATIVE/cli" > "$WORK/cli.log" || rc=$?
    [ "$rc" -eq 1 ] && echo "  DETECTED: $(head -1 "$WORK/cli.log")" >&3
  else
    check_fixture "$1" mutant || rc=$?
  fi
  [ "$rc" -eq 2 ] && return 0
  return "$rc"
}
# proof_in FILE FIXTURE LABEL OLD NEW
proof_in() {
  prove_mutation "$3" "$1" "$4" "$5" -- check_mutant "$2" || status=1
  MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
}
proof() {
  proof_in "$FMT" "bench/fixtures/formatter_$1" "$2" "$3" "$4"
}

proof blocks.fixture 'a def'\''s stored parameters are written again in its body' \
  '    body = remove_to_skip node, to_skip' \
  '    body = node.body'
proof branch_comment.iyi 'an empty branch'\''s comment is not indented' \
  '    skip_space_or_newline(@indent + 2, last: true)
    jump_semicolon' \
  '    skip_space_or_newline(last: true)
    jump_semicolon'
proof branch_comment.iyi 'a condition'\''s comment indents the lines under it from the if' \
  '    skip_space(@indent + 2)
    skip_semicolon
    format_nested node.then' \
  '    skip_space
    skip_semicolon
    format_nested node.then'
proof branch_comment.iyi 'a comment after else indents the lines under it from the if' \
  '      skip_space(@indent + 2)
      skip_semicolon
      format_nested node.else' \
  '      skip_space
      skip_semicolon
      format_nested node.else'
proof trailing_comments.fixture 'the file'\''s last comments lose the blank line before them' \
  '    write_line
    skip_space_or_newline last: true' \
  '    write_line
    skip_space_or_newline'
proof tuple_type.iyi 'a tuple type is written as a generic' \
  '    if first_name == "Tuple" && @token.value != "Tuple"' \
  '    if false'
proof tuple_type.iyi 'a named tuple type is written as a generic' \
  '    if first_name == "NamedTuple" && @token.value != "NamedTuple"' \
  '    if false'
proof macro_if_branches.fixture 'a macro branch is kept as written' \
  '    if !inside_macro? && (value = macro_literal_contents(node)) && value.includes?("\n")' \
  '    if false && (value = macro_literal_contents(node))'
proof macro_if_branches.fixture 'a macro unless keeps its branches as the parser turned them' \
  '      node.then, node.else = node.else, node.then' \
  '      nil'
proof macro_if_nested.iyi 'an expression in macro text is not told from code' \
  '      if inside_macro?
        check TokenKind::MACRO_EXPRESSION_START' \
  '      if false
        check TokenKind::MACRO_EXPRESSION_START'
proof macro_expression.iyi 'every macro expression gets a space after its braces' \
  '      if has_space || !node.output' \
  '      if true'
proof ivar_and_semicolons.iyi 'two statements on a line lose the semicolon' \
  '            write "; " unless' \
  '            write " " unless'
proof proc_literal.iyi 'a proc literal'\''s body stands against its brace' \
  '        write " "
        accept a_def.body' \
  '        accept a_def.body'
proof assign_if.iyi 'an assigned if is indented from its line' \
  '      indent(@column, value)
    else' \
  '      accept value
    else'
proof enum_body.fixture 'enum members'\'' values are not aligned' \
  '    when Arg
      true' \
  '    when Arg
      false'
proof enum_body.fixture 'assigned numbers are not aligned at their right' \
  '    align_infos(lines, @assign_infos)' \
  '    nil'
proof blocks.fixture 'a hash'\''s arrows are not aligned' \
  '    align_infos(lines, @hash_infos)' \
  '    nil'
proof blocks.fixture 'a hash with two entries on a line is aligned' \
  '    forget_hash_infos(node)' \
  '    nil'
proof text.fixture 'a one-line when is not aligned' \
  '    align_infos(lines, @when_infos)' \
  '    nil'
proof inline_alignment.fixture 'comments on successive lines keep their own columns' \
  '    align_comments(lines)' \
  '    nil'
proof text.fixture 'a wide character is one cell' \
  '      cells += display_width(char)' \
  '      cells += 1'
proof text.fixture 'a doc comment'\''s code is kept as written' \
  '    format_doc_comments(lines)' \
  '    nil'
proof text.fixture 'a fence of another language is read as iyi' \
  '            needs_format = language.empty? || (iyi && language == "iyi")' \
  '            needs_format = true'
proof text.fixture 'the shebang line is a comment' \
  '    text = "#" + text[2, text.bytesize - 2] if @shebang' \
  '    nil'
proof text.fixture 'a comment gets no space after its mark' \
  '          value = "# " + after_comment_value' \
  '          nil'
proof text.fixture 'a line break in a string is stripped' \
  '      @no_rstrip_lines.add(line)
      line += 1' \
  '      line += 1'
proof text.fixture 'a heredoc keeps its lines when its opener moves' \
  '    fix_heredocs(lines)' \
  '    nil'
proof blocks.fixture 'a * b loses the spaces around its operator' \
  '      needs_space = @token.type.space? || !(' \
  '      needs_space = !('
proof require.fixture 'a require is not written' \
  '    accept StringLiteral.new(node.string)' \
  '    nil'
proof macro_def.fixture 'a macro of literal text is kept as written' \
  '    unless macro_literal_source && format_macro_literal_only(macro_literal_source, macro_node_line)' \
  '    unless false'
proof macros.fixture 'a macro whose text is not code is refused' \
  '    return false if Formatter.parse?(Parser.new(source, @filename)).is_a?(SyntaxException)
    value = subformat(source, macro_node_line)
    return false if value.is_a?(SyntaxException)' \
  '    value = subformat(source, macro_node_line)
    @lexer.refuse(value.to_s) if value.is_a?(SyntaxException)'
proof macros.fixture 'the blank lines under a macro'\''s header are dropped' \
  '    if @token.type.macro_literal? && newlines_only?(@token.raw) &&' \
  '    if false && newlines_only?(@token.raw) &&'
proof macro_def.fixture 'a nested macro marker is written unescaped' \
  '    formatter.subformat_nesting = @subformat_nesting + 1' \
  '    formatter.subformat_nesting = 0'
proof macro_backslash.fixture 'a backslash in nested macro text keeps one level' \
  '      raw = raw.gsub("\\", "\\" * (@subformat_nesting + 1))' \
  '      nil'
proof macro_def.fixture 'macro text is parsed without the variables in scope' \
  '    parser = Parser.new(source, @filename, nil, vars)' \
  '    parser = Parser.new(source, @filename)'
proof macro_def.fixture 'a -1 after a variable is one number' \
  '          @lexer.current_pos = @token.start + 1' \
  '          nil'
proof macro_def.fixture 'a def'\''s variables outlive it' \
  '    @vars.pop' \
  '    nil'
proof macro_def.fixture 'a parameter is no variable' \
  '      @vars.last.add(node.name)' \
  '      nil'
proof macro_refuse_if.fixture 'an error in a macro branch names the branch'\''s line' \
  'value.line_number + macro_node_line' \
  'value.line_number'
proof macros.fixture 'a verbatim block is not written' \
  '    inside_macro { no_indent node.exp }
    @macro_state.control_nest -= 1' \
  '    inside_macro { no_indent node.exp }'
proof macros.fixture 'a fresh variable'\''s braces are dropped' \
  '    if exps = node.exps' \
  '    if false && (exps = node.exps)'
proof macros.fixture 'a struct'\''s macro text is read as top-level code' \
  '@inside_struct_or_union > 0 ? ParseMode::LibStructOrUnion :' \
  'false ? ParseMode::LibStructOrUnion :'
proof lib_macro.fixture 'a lib'\''s macro text is read as top-level code' \
  '@inside_lib > 0 ? ParseMode::Lib :' \
  'false ? ParseMode::Lib :'
proof lib_macro.fixture 'a lib'\''s macro text is written as outside it' \
  '    formatter.inside_lib = @inside_lib' \
  '    nil'
proof lib_macro.fixture 'a fun'\''s variadic ... is dropped' \
  'node.varargs, nil, false' \
  'false, nil, false'
proof lib_macro.fixture 'T* is written as a generic' \
  '    if node.suffix.asterisk?' \
  '    if false'
proof macros.fixture 'fields that share a type stand on lines of their own' \
  '      @exp_needs_indent = false
      write ", "' \
  '      write ", "'
proof multi_assign.fixture 'a multiple assignment'\''s values are joined after a line break' \
  '    write_token " ", TokenKind::OP_EQ
    skip_space
    if @token.type.newline?' \
  '    write_token " ", TokenKind::OP_EQ
    skip_space
    if false'
proof multi_assign.fixture 'T[N] is written as a generic' \
  '    if node.suffix.bracket?' \
  '    if false'
proof call_args_newline.fixture 'arguments on lines of their own are joined' \
  '    skip_space(consume_newline: false)
    if @token.type.newline?
      if do_consume_newlines' \
  '    skip_space(consume_newline: false)
    if false
      if do_consume_newlines'
proof call_args_newline.fixture 'the last argument on its own line loses its comma' \
  '        if @token.type.newline? && has_newlines' \
  '        if false && has_newlines'
proof binop_wrap.fixture 'a wrapped condition is indented past it' \
  '@inside_cond == 0 ? @indent + 2 : @indent' \
  '@indent + 2'
proof binop_wrap.fixture 'a wrapped value is not under its start' \
  '      inside_call_or_assign do
        accept value
      end' \
  '      accept value'
proof binop_wrap.fixture 'a block in an assigned call keeps the value'\''s column' \
  '    @inside_call_or_assign = 0

    comma_before_comment' \
  '    comma_before_comment'
proof control_values.fixture 'several values after return are written as a tuple' \
  '      if exp.is_a?(TupleLiteral) && opening_curly_brace_count < leading_tuple_depth(exp)' \
  '      if exp.is_a?(TupleLiteral) && false'
proof control_values.fixture 'the second { after return is not counted' \
  '        count += 1
      when 32_u8' \
  '        nil
      when 32_u8'
proof control_values.fixture 'a def that yields gets no &' \
  '      if node.yields && node.args.empty?' \
  '      if false && node.args.empty?'
proof control_values.fixture '{ before { or % opens a macro' \
  '        write " "
        write_space_at_end = true
      end

      if next_needs_indent' \
  '        write_space_at_end = true
      end

      if next_needs_indent'
proof control_values.fixture 'a def'\''s parameters on their lines are joined' \
  '    if @token.type.newline?
      @indent = old_indent + 2' \
  '    if false
      @indent = old_indent + 2'
proof backslash_assign.fixture 'a backslash line break is joined' \
  '      if @token.passed_backslash_newline
        if write_comma' \
  '      if false
        if write_comma'
proof backslash_assign.fixture 'a backslash'\''s indent outlives its line' \
  '      @passed_backslash_newline = false
      @indent -= 2' \
  '      @passed_backslash_newline = false'
proof args_comments.fixture 'a comment after the last comma takes the comma' \
  '        found_comment = true if skip_space(column + 2, write_comma: true)' \
  '        found_comment = true if skip_space(column + 2)'
proof args_comments.fixture 'a comment after || leaves its operand on the line' \
  '    if found_comment || @token.type.newline?
      if @inside_call_or_assign == 0
        next_indent = @inside_cond' \
  '    if @token.type.newline?
      if @inside_call_or_assign == 0
        next_indent = @inside_cond'
proof heredoc_lines.fixture 'a heredoc'\''s body is not written' \
  '      if !@heredocs.empty? && !@consuming_heredocs' \
  '      if false'
proof heredoc_lines.fixture 'two heredocs opened on a line are written in reverse' \
  '    @heredocs = @heredocs.reversed' \
  '    nil'
proof string_continuation.fixture 'a string'\''s continuation is not followed' \
  '    if space_slash_newline?' \
  '    if false'
proof string_continuation.fixture 'a literal after a comment is taken into the string' \
  '      continued = !found_comment && ' \
  '      continued = '
proof when_values.fixture 'a when'\''s values on their lines are joined' \
  '          if found_comment || @token.type.newline?
            write_line unless found_comment
            skip_space_or_newline
            next_needs_indent = true' \
  '          if false
            write_line unless found_comment
            skip_space_or_newline
            next_needs_indent = true'
proof literal_lines.fixture 'a literal'\''s elements on their lines are joined' \
  '    if found_comment || @token.type.newline?
      # add one level' \
  '    if false
      # add one level'
proof asm.fixture 'an asm'\''s sections are written at the margin' \
  '            write_indent(colon_column)' \
  '            nil'
proof asm.fixture 'a %w literal'\''s words are joined' \
  '        elsif index != 0
          write " "' \
  '        elsif false
          write " "'
proof blocks.fixture 'a nested block parameter is not read' \
  '    when .op_lparen?
      write_token TokenKind::OP_LPAREN' \
  '    when .eof?
      write_token TokenKind::OP_LPAREN'
proof blocks.fixture 'a splat block parameter loses its star' \
  '    if @token.type.op_star?
      write_token TokenKind::OP_STAR' \
  '    if false
      write_token TokenKind::OP_STAR'
proof blocks.fixture 'a suffix rescue is written as a block' \
  '      if node.suffix
' \
  '      if false
'
proof blocks.fixture 'a rescue'\''s types are joined by nothing' \
  '                write " | "' \
  '                nil'
proof blocks.fixture 'a select'\''s when on one line is broken' \
  '          write sep
' \
  '          write_line
'
# The parser and the lexer hand the formatter what it writes.
proof_in "$PARSER_SRC" bench/fixtures/formatter_control_values.fixture 'the parser does not say that a def yields' \
  '    node.yields = @definition_yields' '    nil'
proof_in "$PARSER_SRC" bench/fixtures/formatter_blocks.fixture 'a suffix rescue is not marked as one' \
  'ExceptionHandler.new(body, rescues, suffix: true)' 'ExceptionHandler.new(body, rescues)'
proof_in "$PARSER_SRC" bench/fixtures/formatter_macros.fixture "a lib constant has no place" \
  '      Assign.new(ident, value).at(location)' '      Assign.new(ident, value)'
proof_in "$PARSER_SRC" bench/fixtures/formatter_lib_macro.fixture 'the parser does not mark T* as written' \
  '[type] of ASTNode, nil, Generic::Suffix::Asterisk)' '[type] of ASTNode)'
proof_in "$PARSER_SRC" bench/fixtures/formatter_blocks.fixture "a declaration's colon after a line continuation is refused" \
  '    if @token.type == TokenKind::OP_COLON && @no_type_declaration == 0 && (call_args.nil?' '    if false && (call_args.nil?'
proof_in "$LEXER_SRC" bench/fixtures/formatter_text.fixture 'a continued string loses its backslash' \
  '            next_string_token(delimiter_state)
          when '"'\\0'" '            return next_string_token(delimiter_state)
          when '"'\\0'"
proof_in "$LEXER_SRC" bench/fixtures/formatter_control_values.fixture 'a line break token takes the blank lines after it' \
  'return if @count_whitespace || @heredocs_waiting > 0' 'return if @heredocs_waiting > 0'
proof_in "$LEXER_SRC" bench/fixtures/formatter_using_name.cr 'using is a word of a Crystal file' \
  "if char_sequence?('i', 'n', 'g') && @iyi" "if char_sequence?('i', 'n', 'g')"
# The command around the formatter.
proof_in "$COMMAND_SRC" cli 'the walk does not leave lib alone' \
  '        return if excludes.any? { |base| under?(key, base) }' '        nil'
proof_in "$COMMAND_SRC" cli '--check rewrites the file' '    if @check' '    if false'
proof_in "$FMT" cli 'a CRLF file comes back with bare line breaks' \
  'result) if newline && newline > 0 &&' 'result) if newline && newline > 1_000_000_000 &&'
proof_in "$FMT" cli "a CRLF file's literals take its line breaks" \
  '        turned << '"'\\r'"' if endings[index]' '        turned << '"'\\r'"
proof_in "$FMT" cli 'a byte order mark is dropped' \
  '+ result if source.starts_with?("\uFEFF")' '+ result if false'
echo "  $MUTATIONS_RUN mutation proofs run"

echo
if [ "$status" -eq 0 ]; then
  echo "== ALL SELFHOST FORMATTER CHECKS PASSED"
else
  echo "== SELFHOST FORMATTER CHECKS FAILED"
fi
exit $status
