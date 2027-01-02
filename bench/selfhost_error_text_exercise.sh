#!/usr/bin/env bash
# Proves a wrong program is told the same by the self-hosted compiler as by the hosted one, byte for byte.
#
#   bash bench/selfhost_error_text_exercise.sh
#
# 1. The compile tool, built from this tree, and the hosted compiler are given every program of
#    bench/fixtures/error_text, plainly and with --error-trace: the whole text (the frames shown, each place and its
#    line, the caret under it, the sentence, its hints and what follows) is equal, and both refuse. The programs named
#    accept_* are ones a rule must not catch: both compilers build them.
#    Where hosted's text sends the reader to what 0.23.0 removed, it is read as the port words it (bench/lib/selfhost_gone.py).
#    TRACE_OPEN names the programs whose --error-trace the port does not tell as hosted yet: they lack the frames of a
#    `getter` with a missing type or have one more, of the call whose block parameter names a private type or whose block
#    assigns a value of the wrong type (private_block_output, ivar_loop_mismatch), the calls around a cast that is judged
#    once the program is typed or lowered (cast_in_closure, cast_in_block), or name the calls that lead to the value
#    of a generic class's variable, which hosted leaves out (lost_pass_field), or lack the call that is wrong below a method that calls itself
#    (lost_pass_once, lost_pass_words), or the calls that reach a `case` that misses a member, in a def with its types written
#    (lost_pass_case, lost_pass_case_below). One that became equal fails the gate until it
#    leaves the list.
#    bench/fixtures/error_text_own holds the programs whose rule the port says in other words than hosted, each with its text.
# 2. Each kind of rule and of text, taken out of the port, is caught by section 1's check.
#
# A program is given by its name, from the fixtures' own directory, so the text carries no path of this machine. The number
# of a macro's expansion (macro_94001234567890) is an address in hosted and is read as macro_N on both sides.
#
# Environment: ERROR_TEXT_JOBS (default 4).
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
REPO_NATIVE="$(native_path "$REPO")" || exit 1
IYI="${IYI_COMPILER:-$REPO/bin/iyi}"
# Python starts the compiler itself on Windows, where bin/iyi, a shell script, is no program.
[ ! -x "$REPO/.build/iyi.exe" ] || IYI="${IYI_COMPILER:-$REPO_NATIVE/.build/iyi.exe}"
WORK="$(mktemp -d)"
WORK_NATIVE="$(native_path "$WORK")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
trap 'rm -rf "$WORK"' EXIT
. "$REPO/bench/lib/mutation.sh"
exec 9>&1
status=0
JOBS="${ERROR_TEXT_JOBS:-4}"
FIXTURES="$REPO/bench/fixtures/error_text"
OWN="$REPO/bench/fixtures/error_text_own"
TRACE_OPEN=" field_type_near expansion_getter private_block_output ivar_loop_mismatch cast_in_block cast_in_closure lost_pass_field lost_pass_once lost_pass_words lost_pass_case lost_pass_case_below "
SEMANTIC="$REPO/src/compiler/semantic"

case "$HOST_ID" in
  darwin-arm64) PORT_TARGET=aarch64-apple-darwin ;;
  linux-x86_64) PORT_TARGET=x86_64-unknown-linux-gnu ;;
  windows-x86_64) PORT_TARGET=x86_64-pc-windows-msvc ;;
  *) echo "FAIL: the native back end has no target for $HOST_ID"; exit 1 ;;
esac

# texts DIR COMMAND...: what COMMAND writes of each fixture, plainly and with --error-trace, in DIR/<name>.<mode>, with
# its status on the last line. FILE and OUT in COMMAND stand for the program and a file it may write.
texts() {
  local dir="$1"
  shift
  mkdir -p "$dir"
  (cd "$FIXTURES" && "$PY" - "$dir" "$JOBS" "$@" <<'PY'
import glob, os, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
out, jobs, command = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
programs = sorted(glob.glob("*.iyi"))
only = os.environ.get("ONLY", "").split()
if only:
    programs = [p for p in programs if p[:-4] in only]

def one(job):
    name, mode = job
    kept = os.path.join(out, "%s.%s" % (name[:-4], mode))
    argv = [name if a == "FILE" else kept + ".built" if a == "OUT" else a for a in command]
    if mode == "trace":
        argv.append("--error-trace")
    try:
        ran = subprocess.run(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300)
        text, rc = ran.stdout.replace(b"\r\n", b"\n"), ran.returncode
    except subprocess.TimeoutExpired:
        text, rc = b"no answer in 300 s", 124
    text = re.sub(rb"macro_\d+", b"macro_N", text).rstrip(b"\n")
    with open(kept, "wb") as f:
        f.write(text + b"\nstatus %d\n" % rc)

with ThreadPoolExecutor(jobs) as pool:
    list(pool.map(one, [(p, m) for p in programs for m in ("plain", "trace")]))
PY
  )
}

# build_tool NAME: the compile tool of the tree as it is now; 2 when it does not build.
build_tool() {
  "$IYI" build -o "$WORK_NATIVE/$1$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/$1.build.log" 2>&1 || {
    echo "INVALID: the tool did not build"
    cat "$WORK/$1.build.log"
    return 2
  }
}

# told_the_same NAME: builds the tool and holds what it says of every fixture against what hosted said. 1 with a
# `decisive:` line for each text that differs.
told_the_same() {
  local name="$1" differ=0 program mode
  build_tool "$name" || return 2
  texts "$WORK/$name.texts" "$WORK_NATIVE/$name$EXE" FILE -o OUT --prelude --hosted-errors --no-color --emit ir \
    --target "$PORT_TARGET" || return 2
  for program in "$FIXTURES"/*.iyi; do
    program="$(basename "$program" .iyi)"
    [ -z "${ONLY:-}" ] || [ "${ONLY#* $program }" != "$ONLY" ] || continue
    for mode in plain trace; do
      if [ "$mode" = trace ] && [ "${TRACE_OPEN#* $program }" != "$TRACE_OPEN" ]; then
        cmp -s "$WORK/hosted/$program.$mode" "$WORK/$name.texts/$program.$mode" || continue
        echo "decisive: $program (trace) is told as hosted tells it now: take it off TRACE_OPEN"
        differ=$((differ + 1))
        continue
      fi
      cmp -s "$WORK/hosted/$program.$mode" "$WORK/$name.texts/$program.$mode" && continue
      [ "$differ" -ge 4 ] || {
        echo "decisive: $program ($mode) is told otherwise than hosted tells it (< hosted, > port)"
        diff "$WORK/hosted/$program.$mode" "$WORK/$name.texts/$program.$mode" | head -12
      }
      differ=$((differ + 1))
    done
  done
  rm -rf "$WORK/$name.texts"
  [ "$name" = tool ] || rm -f "$WORK/$name$EXE"
  [ "$differ" -eq 0 ] || { echo "decisive: $differ texts differ"; return 1; }
}

# told_only NAME PROGRAM...: as told_the_same, of these programs alone.
told_only() {
  local name="$1"
  shift
  ONLY=" $* " told_the_same "$name"
}

echo "== 1. The port tells every program of bench/fixtures/error_text as hosted does"
texts "$WORK/hosted" "$IYI" build --no-codegen --no-color FILE || exit 1
# Over a pipe: a few hundred files are past the command line Windows gives a program.
printf '%s\0' "$WORK_NATIVE"/hosted/* | xargs -0 "$PY" "$REPO_NATIVE/bench/lib/selfhost_gone.py" || exit 1
asked=0
for text in "$WORK"/hosted/*.plain; do
  program="$(basename "$text" .plain)"
  asked=$((asked + 1))
  case "$program" in
    accept_*) want="status 0" ;;
    *) want="status 1" ;;
  esac
  [ "$(tail -n 1 "$text")" = "$want" ] || {
    echo "  FAIL: hosted does not answer $program with '$want'"
    cat "$text"
    status=1
  }
done
if told_the_same tool; then
  echo "  $asked programs, plainly and with --error-trace: every text is hosted's, but the traces of$TRACE_OPEN(open)"
else
  echo "  FAIL: the port tells a program otherwise"
  status=1
fi
# own_text TOOL NAME: what the tool says of the programs whose text is the port's own.
own_text() {
  FIXTURES="$OWN" texts "$WORK/$2.own" "$1" FILE -o OUT --prelude --hosted-errors --no-color --emit ir --target "$PORT_TARGET" || return 2
  local program differ=0
  for program in "$OWN"/*.iyi; do
    program="$(basename "$program" .iyi)"
    [ -z "${ONLY:-}" ] || [ "${ONLY#* $program }" != "$ONLY" ] || continue
    cmp -s "$OWN/$program.txt" "$WORK/$2.own/$program.plain" && continue
    echo "decisive: $program is told otherwise than $program.txt says (< written, > port)"
    diff "$OWN/$program.txt" "$WORK/$2.own/$program.plain" | head -12
    differ=$((differ + 1))
  done
  rm -rf "$WORK/$2.own"
  [ "$differ" -eq 0 ]
}
# told_own NAME [PROGRAM...]: builds the tool and holds what it says of these programs, or of all, against their texts.
told_own() {
  local name="$1"
  build_tool "$name" || return 2
  shift
  ONLY="${*:+ $* }" own_text "$WORK_NATIVE/$name$EXE" "$name"
}
echo "== 1b. Where the port says a rule in its own words, the words are these"
if own_text "$WORK_NATIVE/tool$EXE" tool; then
  echo "  $(ls "$OWN"/*.iyi | wc -l | tr -d ' ') programs"
else
  echo "  FAIL: a rule is told otherwise"
  status=1
fi
# A broken copy is caught by a text that differs: with one that differs already the proofs would prove nothing.
if [ "$status" -ne 0 ]; then
  echo "SOME SELFHOST ERROR TEXT CHECKS FAILED (no broken copy was tried)"
  exit 1
fi

echo
echo "== 2. A rule or a text taken out of the port is caught"
prove_mutation "a method the prelude does not have sends the reader to a switch that is gone" "$SEMANTIC/error_report.iyi" \
  '`iyi doc #{bare_name(owner)}` lists what it has."' \
  '`iyi doc #{bare_name(owner)}` lists what it has; `iyi build --crystal` takes it."' \
  -- told_only gone_prelude nil_new || status=1
prove_mutation "a require of a module of the standard library offers a switch that is gone" "$SEMANTIC/top_level.iyi" \
  'reached with `import std/#{name}` (SPEC.md R-1)")' \
  'reached with `import std/#{name}` (SPEC.md R-1). `--crystal` takes it")' \
  -- told_only gone_std require_std || status=1
prove_mutation "a require of a library offers a README section that is not there" "$SEMANTIC/top_level.iyi" \
  'The standard library has no module of that name: `iyi guide std` lists what it and the prelude have' \
  'README.md says what is in the prelude' \
  -- told_only gone_library require_library || status=1
prove_mutation "a block of a constant answers another type and nobody asks" "$SEMANTIC/main_visitor.iyi" \
  '    note_output(blk, block_type)' \
  '    nil' \
  -- told_own block_answer constant_block_answer || status=1
prove_mutation "a block of a constructor in a constant answers another type and nobody asks" "$SEMANTIC/main_visitor.iyi" \
  '              note_output(blk, block_type.as(Type))' \
  '              nil' \
  -- told_own block_filled constant_def_block || status=1
prove_mutation "a block of a def a constant calls is looked for by itself" "$SEMANTIC/main_visitor.iyi" \
  '    if writer = @current_def || @literal_enclosing
      key =' \
  '    if (writer = @current_def || @literal_enclosing) && false
      key =' \
  -- told_own block_of_def constant_def_block || status=1
prove_mutation "a class is given two copies of one overload, the farther one on top" "$SEMANTIC/main_visitor.iyi" \
  '    return nil if near.nil?
    far =' \
  '    return nil
    far =' \
  -- told_own overload_union class_overload_union || status=1
prove_mutation "a class writes an overload again without asking for its name, and nobody says it" "$SEMANTIC/main_visitor.iyi" \
  'near = written if subtype.same_def_signature?(written, far)' \
  'near = written if written.macro_def && subtype.same_def_signature?(written, far)' \
  -- told_own overload_plain class_overload_plain || status=1
prove_mutation "a method refused in a pass that is thrown away is taken by the next as if it were right" "$SEMANTIC/main_visitor.iyi" \
  '!told && (said = instance.failed) && !standing?(said)' \
  '!told && (said = instance.failed) && instance.untold && !standing?(said)' \
  -- told_only lost_pass lost_pass_answer lost_pass_block lost_pass_missing || status=1
prove_mutation "a constant refused in a pass that is thrown away keeps its type" "$SEMANTIC/main_visitor.iyi" \
  '(c.typing || !lost_value?(c.object_id)) && ' \
  '' \
  -- told_only lost_constant lost_pass_constant || status=1
prove_mutation "a generic class's values refused in a pass that is thrown away are asked no more" "$SEMANTIC/main_visitor.iyi" \
  ' && !lost_value?(type.object_id)' \
  '' \
  -- told_only lost_field lost_pass_field || status=1
prove_mutation "what a case misses is told in a pass that is thrown away, and not again" "$SEMANTIC/main_visitor.iyi" \
  '    return if met.nil? || standing?(met.said)' \
  '    return if true || met.nil? || standing?(met.said)' \
  -- told_only lost_case lost_pass_case || status=1
prove_mutation "what the method below misses goes with the pass that reached the one above" "$SEMANTIC/main_visitor.iyi" \
  '      ledger.callees[definition.object_id] = reached
    end
    ledger.inert' \
  '      nil
    end
    ledger.inert' \
  -- told_only lost_case_below lost_pass_case_below || status=1
prove_mutation "a method refused in each pass of a recursion is told in the last words too" "$SEMANTIC/main_visitor.iyi" \
  ' && !told_before?(k)' \
  '' \
  -- told_only told_before lost_pass_words || status=1
prove_mutation "a refusal an earlier method was told of is told again" "$SEMANTIC/main_visitor.iyi" \
  '      return true if collect.told?(origin)
' \
  '' \
  -- told_only told_once lost_pass_once lost_pass_before || status=1
prove_mutation "a cast of a local a block assigns is told as a fault of the compiler" "$REPO/src/compiler/lower/lower.iyi" \
  '(message = low.analysed.impossible_cast_message(node, false))' \
  '(message = nil)' \
  -- told_the_same cast_in_block || status=1
prove_mutation "a constant a method its value calls reads names no way out" "$SEMANTIC/main_visitor.iyi" \
  '`def name : Type`" unless @speculation.recursive_frames.empty?' \
  '`def name : Type`" if false' \
  -- told_own constant_way constant_through_method || status=1
prove_mutation "a stop of the compiler's own names no place" "$REPO/src/compiler/compiler.iyi" \
  '        if own_fault?(message) && @config.tell_errors && (statement = lower_context[0].statement)' \
  '        if false && (statement = lower_context[0].statement)' \
  -- told_own fault_place own_fault || status=1
prove_mutation "a stop of the compiler's own is told in its own words" "$REPO/src/compiler/compiler.iyi" \
  '    message.starts_with?("BUG: ") || message.starts_with?("lower: ") || message.starts_with?("the IR verifier refused ")' \
  '    false' \
  -- told_own fault_words own_fault || status=1
prove_mutation "a caret is one dash short" "$REPO/src/compiler/foundation/error_text.iyi" \
  'paint(size > 0 ? "^#{rest * (size - 1)}" : "^", "32;1")' \
  'paint(size > 1 ? "^#{rest * (size - 2)}" : "^", "32;1")' \
  -- told_the_same caret || status=1
prove_mutation "a caret counts the bytes of an indent" "$REPO/src/compiler/foundation/error_text.iyi" \
  '    column = place.column_number - (line.size - kept.size)' \
  '    column = place.column_number - (line.bytesize - kept.bytesize)' \
  -- told_the_same letters_indent || status=1
prove_mutation "a long call is cut in the middle of a character" "$SEMANTIC/unsafe_check.iyi" \
  '#{ErrorText.first_chars(text, 45)}...' \
  '#{text[0, 45]}...' \
  -- told_the_same letters_cut || status=1
prove_mutation "a one-character string is shown as a byte" "$SEMANTIC/error_report.iyi" \
  '.value.chars[0].inspect' \
  '.value[0].inspect' \
  -- told_the_same letters_one_char || status=1
prove_mutation "the nearest type is looked for in lower-case ASCII" "$SEMANTIC/error_report.iyi" \
  'Levenshtein.find(Unicode.downcase(name), near)' \
  'Levenshtein.find(name.downcase, near)' \
  -- told_the_same letters_near_type || status=1
prove_mutation "a token put back after a look ahead has lost its macro" "$REPO/src/compiler/syntax/token.iyi" \
  '    @macro_text = other.macro_text' \
  '    @macro_text = 0' \
  -- told_the_same expansion_colon || status=1
prove_mutation "a full trace tells a call with what its def is given" "$SEMANTIC/error_report.iyi" \
  '    given = site.as(Call).args if site.is_a?(Call)' \
  '    given = site.as(Call).args if false' \
  -- told_the_same named_arguments_return || status=1
prove_mutation "the call that fills a default in stands nowhere" "$SEMANTIC/default_arguments.iyi" \
  'call_args).at(rec_def.location)' \
  'call_args)' \
  -- told_the_same filled_default || status=1
prove_mutation "a warning without a place is dropped" "$REPO/src/compiler/foundation/port_warnings.iyi" \
  '    return if @@silent' \
  '    return if @@silent || location.nil?' \
  -- told_the_same accept_placeless_warnings || status=1
prove_mutation "the warnings of a file that does not parse are dropped" "$REPO/src/compiler/compiler.iyi" \
  '      @loader.tell_unfinished' \
  '' \
  -- told_the_same warned_before_syntax || status=1
prove_mutation "a message's last line end opens a line" "$REPO/src/compiler/foundation/error_text.iyi" \
  '    lines = ErrorText.split_lines(message)' \
  "    lines = message.split('\\n')" \
  -- told_the_same message_line_end || status=1
prove_mutation "a def is told under the name its named arguments give it" "$SEMANTIC/main_visitor.iyi" \
  "    if expanded = definition.name.index(':')" \
  "    if false && (expanded = definition.name.index(':'))" \
  -- told_the_same named_arguments_return || status=1
prove_mutation "a struct's generic class is told with its parameters" "$SEMANTIC/top_level.iyi" \
  '(aliased ? aliased.value : node.superclass.is_a?(Generic) ? node.superclass : sc_cls).to_s' \
  'sc_cls.to_s' \
  -- told_the_same struct_under_class_instance || status=1
prove_mutation "a macro site that writes nothing is expanded again" "$SEMANTIC/inline_macros.iyi" \
  '        out << Nop.new.at(n) if keep_empty' \
  '        out << n if keep_empty' \
  -- told_the_same accept_macro_output || status=1
prove_mutation "a stray break is taken" "$SEMANTIC/main_visitor.iyi" \
  '      return refuse(node, "invalid break")' \
  '      return false' \
  -- told_the_same break || status=1
prove_mutation "an exported def need not say its types" "$SEMANTIC/top_level.iyi" \
  '    if @current_type.iyi_unit && node.visibility == Visibility::Public' \
  '    if false && @current_type.iyi_unit' \
  -- told_the_same exported || status=1
prove_mutation "a type parameter's bound is not checked" "$SEMANTIC/main_visitor.iyi" \
  '    check_bounds(call_node || site || target_def, rec_type, target_def) if target_def.free_var_bounds' \
  '    check_bounds(call_node || site || target_def, rec_type, target_def) if false && target_def.free_var_bounds' \
  -- told_the_same bound || status=1
prove_mutation "a struct that holds itself is not looked for" "$REPO/src/compiler/lower/program.iyi" \
  '  RecursiveStructChecker.new(typed.prog).run' \
  '  RecursiveStructChecker.new(typed.prog)' \
  -- told_the_same recursive || status=1
prove_mutation "an answer's trace is not told" "$SEMANTIC/error_report.iyi" \
  '      return OwnerTrace.new(@visitor, hint.as(AnswerHint).answered, @root).of_answer(hint.as(AnswerHint).definition)' \
  '      return nil' \
  -- told_the_same trace || status=1
prove_mutation "a module's def is told as an instance's" "$SEMANTIC/main_visitor.iyi" \
  '      return format_method_display_name(owner.metaclass, name) if owner && owner.iyi_unit' \
  '      return format_method_display_name(owner, name) if owner && owner.iyi_unit' \
  -- told_the_same unit || status=1
prove_mutation "a missing name is told at each call of its def" "$SEMANTIC/main_visitor.iyi" \
  '      if (collect = @probe_collect) && collect.live && collect.told_name?(type)' \
  '      if (collect = @probe_collect) && collect.live && false' \
  -- told_the_same told || status=1
prove_mutation "what an impl assigns is its module's variable" "$SEMANTIC/instance_vars.iyi" \
  $'  def visit(node : ImplDef) : Bool\n    false' \
  $'  def visit(node : ImplDef) : Bool\n    true' \
  -- told_the_same impl || status=1
prove_mutation "a written generic takes any number of arguments" "$SEMANTIC/top_level.iyi" \
  '    return nil if wanted == written.type_vars.size' \
  '    return nil if wanted >= 0' \
  -- told_the_same arguments || status=1
prove_mutation "a module no import reaches is named" "$SEMANTIC/top_level.iyi" \
  '    if walled && !@total_mode && !@private_paths_unresolved && (message' \
  '    if false && walled && !@total_mode && !@private_paths_unresolved && (message' \
  -- told_the_same wall || status=1
prove_mutation "a missing module names no near one" "$REPO/src/compiler/loader.iyi" \
  '    similar.nil? ? "" : "\nDid you mean `#{similar}`?"' \
  '    ""' \
  -- told_the_same near || status=1
prove_mutation "a yield in a block is told at the call that types it" "$SEMANTIC/main_visitor.iyi" \
  '    while frame && !same_written_def?(frame.definition)' \
  '    while false && frame && !same_written_def?(frame.definition)' \
  -- told_the_same yield_in_block || status=1
prove_mutation "a restriction's associated type is looked up outside its def" "$SEMANTIC/main_visitor.iyi" \
  '      result = trait_def ? lookup_def_return(node, receiver, definition) : lookup_under(node, receiver)' \
  '      result = lookup_under(node, receiver)' \
  -- told_the_same assoc_argument || status=1
prove_mutation "a macro's raise in a def is told at the macro's call" "$SEMANTIC/error_report.iyi" \
  '      sites << met.site
      call = met.outer' \
  '      call = met.outer' \
  -- told_the_same macro_raise_def || status=1
prove_mutation "a macro's raise of an argument is told at the macro's call alone" "$REPO/src/compiler/macros/interpreter.iyi" \
  '          ErrorSites.macro_raised(receiver, said, true) if ErrorTelling.on?' \
  '          ErrorSites.macro_raised(receiver, said) if ErrorTelling.on?' \
  -- told_the_same macro_raise_node || status=1
prove_mutation "a range's end that fails is told at the walk" "$REPO/src/compiler/macros/interpreter.iyi" \
  'fail_at(call, failure.message, placed: false)' \
  'fail_at(call, failure.message)' \
  -- told_the_same range_end_refused || status=1
prove_mutation "a macro method's error is told in the macro alone" "$REPO/src/compiler/macros/interpreter.iyi" \
  '          ErrorSites.at(read, message, MacroTextHint.new(node), size)' \
  '          ErrorSites.at(node, message, MacroTextHint.new(node), size)' \
  -- told_the_same macro_method || status=1
prove_mutation "a type parameter nothing introduces is any missing name" "$SEMANTIC/match.iyi" \
  '    message = ArgRestriction.unbound_name(written, message) if written' \
  '    nil' \
  -- told_the_same forall_wanted || status=1
prove_mutation "an error in a module is not told inside its import" "$REPO/src/compiler/compiler.iyi" \
  '    i = loading.size - 1
    while i >= 0
      frames = frames.map do |frame|' \
  '    i = -1
    while i >= 0
      frames = frames.map do |frame|' \
  -- told_the_same import_impl || status=1
prove_mutation "a macro's arguments are not counted" "$SEMANTIC/main_visitor.iyi" \
  '    return nil if macros.nil? || macros.empty?' \
  '    return nil' \
  -- told_the_same macro_count || status=1
prove_mutation "a union's alternatives after the one that takes the argument are not read" "$SEMANTIC/match.iyi" \
  '          taken[index] = whole' \
  '          return RestrictResult.matched(piece) unless whole' \
  -- told_the_same missing_alternative || status=1
prove_mutation "a name nothing has is read where no argument asks for it" "$SEMANTIC/match.iyi" \
  '          next unless CallMatch.evaluates_restriction?(ts, scope, owner || scope, alternative, member)' \
  '' \
  -- told_the_same accept_unread_name || status=1
prove_mutation "a default's restriction with a missing name is no error" "$SEMANTIC/main_visitor.iyi" \
  '        refuse(node, ArgRestriction.unbound_name(restriction, failure))' \
  '        return val_type' \
  -- told_the_same missing_default || status=1
prove_mutation "a class variable's value of the wrong type is told at its declaration" "$SEMANTIC/main_visitor.iyi" \
  '    ErrorSites.at(value, "class variable' \
  '    ErrorSites.at(declared || value, "class variable' \
  -- told_the_same class_var_type || status=1
prove_mutation "the parser warns about nothing" "$REPO/src/compiler/syntax/lexer.iyi" \
  '      told.each { |warning| PortWarnings.add(warning[0], 0, warning[1]) }' \
  '      nil' \
  -- told_the_same accept_colon_warnings || status=1
prove_mutation "a splat target takes any one value" "$SEMANTIC/main_visitor.iyi" \
  '    if node.values.size == 1 && (node.targets.any? { |target| target.is_a?(Splat) }' \
  '    if false && (node.targets.any? { |target| target.is_a?(Splat) }' \
  -- told_own splat_target || status=1
prove_mutation "an empty typed splat is refused without its rule" "$SEMANTIC/call_error.iyi" \
  '    return "" if splat.nil? || given != splat || required(d) != splat + 1' \
  '    return "" if splat.nil? || given == splat' \
  -- told_own typed_splat || status=1
prove_mutation "a parent for its children reads as the same type twice" "$SEMANTIC/main_visitor.iyi" \
  'may be of another" if expected_types_str == actual_type_str' \
  'may be of another" if false' \
  -- told_own parent_for_children || status=1
prove_mutation "a closure's late read is no reason for what is made of it" "$SEMANTIC/error_report.iyi" \
  '      return read if fits' \
  '      nil' \
  -- told_own late_tuple late_block_answer || status=1
prove_mutation "a closure's late read is not followed into a block's parameter" "$SEMANTIC/error_report.iyi" \
  '          elements(list, into)' \
  '          into << node' \
  -- told_own late_through_block late_through_list || status=1
prove_mutation "a claim refused for a field's sake does not name the copy" "$SEMANTIC/reach_proof.iyi" \
  'and #{why}. #{own_copy(claim, write)}#{PROOFS}' \
  'and #{why}. #{PROOFS}' \
  -- told_own claim_kept_in_field claim_kept_by_initialize || status=1
prove_mutation "no claim on module state is proven" "$SEMANTIC/spawn_notes.iyi" \
  '    ReachProof.run(visitor, root, analysis)' \
  '    nil' \
  -- told_only claim_thread_write claim_thread_write || status=1
prove_mutation "a thread the program starts is no parallel task" "$SEMANTIC/reach_proof.iyi" \
  '      return true if owner.instance_type.to_s == "IyiThread"' \
  '      return false if owner.instance_type.to_s == "IyiThread"' \
  -- told_only claim_thread_write claim_thread_write || status=1
prove_mutation "a lock guards nothing" "$SEMANTIC/reach_proof.iyi" \
  '      return const ? ReachLock.new(const.object_id, const.name) : nil' \
  '      return nil' \
  -- told_only accept_claim_locked accept_claim_locked || status=1
prove_mutation "the other blocks that reach module state are not counted" "$SEMANTIC/spawn_notes.iyi" \
  '      known.blocks.add(place.to_s)' \
  '      nil' \
  -- told_only reach_gathered reach_gathered || status=1
prove_mutation "any module may pin a unit" "$SEMANTIC/unsafe_check.iyi" \
  '(named = node.named_args) && named.any? { |argument| argument.name == "pinned" }' \
  'false && (named = node.named_args) && named.any? { |argument| argument.name == "pinned" }' \
  -- told_only pinned_unmarked pinned_unmarked || status=1
prove_mutation "a type that holds itself is asked in any order" "$SEMANTIC/unsafe_check.iyi" \
  '        @pointer_pending[id] = low' \
  '        @pointer[id] = false' \
  -- told_only unsafe_looped_alias unsafe_looped_alias || status=1
prove_mutation "an import in a type's body is the file's" "$SEMANTIC/top_level.iyi" \
  $'    return nil if type.is_a?(SemanticProgram) || type.iyi_unit\n    tables' \
  $'    return nil if type.is_a?(ModuleType)\n    tables' \
  -- told_only import_in_body_def import_in_body_def || status=1
prove_mutation "a hook's text has no name" "$SEMANTIC/inline_macros.iyi" \
  'MacroTexts.add(hook ? hook.name : "macro_#{site.object_id}"' \
  'MacroTexts.add("macro_#{site.object_id}"' \
  -- told_only hook_inherited hook_inherited || status=1
prove_mutation "a class body's class variables are nobody's" "$SEMANTIC/spawn_placement.iyi" \
  '    @share.body = @visitor.body_scopes[node]?' \
  '    nil' \
  -- told_only spawn_multi_assign_class spawn_multi_assign_class || status=1
prove_mutation "a target of a multiple assignment stands at the first" "$SEMANTIC/literal_expander.iyi" \
  $'    written.at(inner)\n' \
  $'' \
  -- told_only spawn_multi_assign spawn_multi_assign || status=1
prove_mutation "a value handed to other threads is told at its call" "$SEMANTIC/spawn_placement.iyi" \
  '        @share.witness = value' \
  '        @share.witness = call' \
  -- told_only share_crossing_place share_crossing_place || status=1
prove_mutation "a spawn's old spelling does not say where its group comes from" "$SEMANTIC/error_report.iyi" \
  '      if receiver = hint.call.obj' \
  '      if false && (receiver = hint.call.obj)' \
  -- told_only spawn_parallel_retired spawn_parallel_retired || status=1
prove_mutation "a spawn's old spelling is an unknown name" "$SEMANTIC/main_visitor.iyi" \
  '    if retired = retired_spawn(call_node, name, owner)' \
  '    if false && (retired = retired_spawn(call_node, name, owner))' \
  -- told_only spawn_parallel_retired spawn_parallel_retired || status=1
prove_mutation "a handler in a def nobody calls is refused" "$REPO/src/compiler/compiler.iyi" \
  '    resolved.each { |mod_info| refuse_exception_handlers(mod_info.ast) } unless prelude' \
  '    resolved.each { |mod_info| refuse_exception_handlers(mod_info.ast) }' \
  -- told_only accept_uncalled_rescue accept_uncalled_rescue || status=1
prove_mutation "a type's body reads an instance variable" "$SEMANTIC/main_visitor.iyi" \
  '    if @scope.nil? && (@jump_block.nil? || @current_type.is_a?(SemanticProgram))' \
  '    if false' \
  -- told_only ivar_in_type_body ivar_in_type_body || status=1
prove_mutation "a variable's value reads an instance variable" "$SEMANTIC/main_visitor.iyi" \
  '    if target_scope.is_a?(MetaclassType)
      return refuse(node, "@instance_vars are not yet' \
  '    if target_scope.is_a?(MetaclassType) && (cd = body_def) && !cd.receiver.nil?
      return refuse(node, "@instance_vars are not yet' \
  -- told_only ivar_in_value ivar_in_value || status=1
prove_mutation "a class writes its parent's type parameter" "$SEMANTIC/top_level.iyi" \
  '      refuse_parent_parameter(node, base, owner)' \
  '      nil' \
  -- told_only parent_parameter parent_parameter_include parent_parameter_super || status=1
prove_mutation "a block's output is told as the type it is" "$SEMANTIC/main_visitor.iyi" \
  '    output.is_a?(Path) || output.is_a?(Self) ? @program.remove_alias(type).to_s : output.to_s' \
  '    type.to_s' \
  -- told_only block_output block_output_written block_output_alias || status=1
prove_mutation "a union an argument before it bound to one of its members is no overload's" "$SEMANTIC/main_visitor.iyi" \
  '            if met && (!r.is_a?(Path) || !told_before.empty?) && (defining = @program.written_owner(d))' \
  '            if met && !r.is_a?(Path) && (defining = @program.written_owner(d))' \
  -- told_only free_name_union free_name_union || status=1
prove_mutation "a class's own variable is told as its name" "$SEMANTIC/main_visitor.iyi" \
  '        variables = FreeBindings.merged_free(variables, generic.type_vars)' \
  '        nil' \
  -- told_only free_name_class free_name_class || status=1
prove_mutation "a super no parent overload accepts is told by the defs the parent inherits too" "$SEMANTIC/main_visitor.iyi" \
  '    if among && !among.empty?' \
  '    if false && among' \
  -- told_only super super_own_overloads || status=1
prove_mutation "a splatted argument is marked by its place among the types" "$SEMANTIC/main_visitor.iyi" \
  '      return (@written_args[call_node.object_id]? || args)[' \
  '      return args[' \
  -- told_only splat_argument splat_argument_place splat_argument_inside || status=1
prove_mutation "a parameter like the name a call gives is not named" "$SEMANTIC/call_error.iyi" \
  '      near = defs.size == 1 ?' \
  '      near = false ?' \
  -- told_only named_argument_near named_argument_near || status=1
prove_mutation "a number a parameter takes by a cast is where the call fails" "$SEMANTIC/main_visitor.iyi" \
  '          if LiteralCast.of(nodes[i], arg_t, exp_t, r).type' \
  '          if false' \
  -- told_only cast_argument cast_argument || status=1
prove_mutation "the argument types no overload takes are not listed" "$SEMANTIC/main_visitor.iyi" \
  '    return "" if missing.empty?' \
  '    return ""' \
  -- told_only missing_overloads missing_overloads missing_overloads_pairs || status=1
prove_mutation "a new with named arguments is not told as one" "$SEMANTIC/main_visitor.iyi" \
  ' || target_def.name.starts_with?("new:"))' \
  ')' \
  -- told_only generic_new_named generic_new_named || status=1
prove_mutation "a restriction with an underscore is told as a type" "$SEMANTIC/main_visitor.iyi" \
  '    return true if writes_underscore?(restriction)' \
  '    nil' \
  -- told_only underscore_restriction underscore_restriction || status=1
prove_mutation "a proc takes an abstract root" "$SEMANTIC/main_visitor.iyi" \
  '    type = type.as(VirtualType).base_type if type.is_a?(VirtualType)
    return true if type.is_a?(UnresolvedType)' \
  '    return true if type.is_a?(UnresolvedType)' \
  -- told_only proc_root proc_root_argument proc_root_result || status=1
prove_mutation "a class method of a generic class is told without its variables" "$SEMANTIC/main_visitor.iyi" \
  '"#{shown_name(owner.as(MetaclassType).instance_type)}.#{definition.name}"' \
  '"#{owner.as(MetaclassType).instance_type.full_name}.#{definition.name}"' \
  -- told_only answers_generic answers_generic || status=1
prove_mutation "a variable declared again keeps the type written first" "$SEMANTIC/instance_vars.iyi" \
  ' && first.object_id == og.owner.object_id && held.type != arg_type' \
  ' && false' \
  -- told_only accept_ivar_again accept_ivar_again || status=1
prove_mutation "a union inside a type keeps a plus in what an initialize is told" "$SEMANTIC/instance_vars.iyi" \
  '  shown = TypeRenderer.message_name(type)' \
  '  shown = type.to_s' \
  -- told_only initialize_union initialize_union || status=1
prove_mutation "an ensure in a def is told where its body starts" "$REPO/src/compiler/syntax/ast.iyi" \
  '    ex.ensure_location = @ensure_location' \
  '' \
  -- told_only ensure_suffix ensure_suffix || status=1
prove_mutation "a parameter that is a variable no one types is told at the end of its def" "$SEMANTIC/main_visitor.iyi" \
  'untyped_variable(ivar_node, "instance variable", ivar_node.name, mod_type)' \
  'untyped_variable(node, "instance variable", ivar_node.name, mod_type)' \
  -- told_only ivar_parameter ivar_parameter_place || status=1
prove_mutation "a recursive alias is told as what it stands for" "$SEMANTIC/main_visitor.iyi" \
  '(named_class ? class_type : exp_t)' \
  '(named_class ? class_type : @program.remove_alias(exp_t))' \
  -- told_only expected_alias expected_alias || status=1
prove_mutation "Class is told as the class of Object" "$SEMANTIC/main_visitor.iyi" \
  '(named_class ? class_type : exp_t)' \
  'exp_t' \
  -- told_only expected_class expected_class || status=1
prove_mutation "a value a type's body assigns is read before its variable is known" "$SEMANTIC/main_visitor.iyi" \
  '      refuse_unguessed_ivar(node, owner)
      collect_initializer(' \
  '      collect_initializer(' \
  -- told_only ivar_value_missing ivar_value_missing || status=1
prove_mutation "a variable like the one a type's body assigns is named" "$SEMANTIC/error_report.iyi" \
  '      near = variable.near ? similar_variable(variable) : nil' \
  '      near = similar_variable(variable)' \
  -- told_only ivar_value_near ivar_value_near || status=1
prove_mutation "a derive's macro fails where the derive stands" "$SEMANTIC/top_level.iyi" \
  '        refuse_port(failure.message) if failure.skipped' \
  '        refuse_port(failure.message)' \
  -- told_only derive_macro_method derive_macro_method || status=1
prove_mutation "the frame around a derive's macro is the derive" "$SEMANTIC/top_level.iyi" \
  '        ErrorSites.reading = call' \
  '        nil' \
  -- told_only derive_macro_method derive_macro_method || status=1
prove_mutation "Nil has a new" "$SEMANTIC/new.iyi" \
  '"NamedTuple", "Nil", "Bool"' \
  '"NamedTuple", "Bool"' \
  -- told_only nil_new nil_new || status=1
prove_mutation "a call an index's operator assignment stands for has no name to underline" "$SEMANTIC/error_sites.iyi" \
  '      return 0 if call.args_in_brackets && !call.iyi_synthetic' \
  '      return 0 if call.name.starts_with?("[]") && !call.iyi_synthetic' \
  -- told_only index_assignment_call index_assignment_call || status=1
prove_mutation "an arrow with a _ in it is told as a type" "$SEMANTIC/main_visitor.iyi" \
  '      return true if (output = node.as(ProcNotation).output) && writes_underscore?(output)' \
  '      return false' \
  -- told_only expected_arrow expected_arrow || status=1
prove_mutation "an argument a written arrow takes a part of is not told" "$SEMANTIC/main_visitor.iyi" \
  '            if kept.nil? || (arg_t.is_a?(UnionType) && kept.flow_name != arg_t.flow_name)' \
  '            if kept.nil?' \
  -- told_only expected_arrow_partly expected_arrow_partly || status=1
prove_mutation "a pass over a statement list drops what a branch nothing enters refused" "$SEMANTIC/main_visitor.iyi" \
  '      if @speculation.depth == @loop_speculation + @settle_depth' \
  '      if @speculation.depth == @loop_speculation' \
  -- told_the_same dead_branch_settled || status=1
prove_mutation "a def is typed with an output its captured block failed to give" "$SEMANTIC/main_visitor.iyi" \
  '                return nil if block_type.nil? && @speculation.depth > 0 && @refusals.size > captured_refusals
' \
  '' \
  -- told_the_same block_closured_type || status=1
prove_mutation "a def is typed with an output its block failed to give" "$SEMANTIC/main_visitor.iyi" \
  '      return false if @speculation.depth > 0 && @refusals.size > refused
' \
  '' \
  -- told_the_same block_closured_type_yield || status=1
prove_mutation "a def's answer is refused in the branch that called it" "$SEMANTIC/main_visitor.iyi" \
  '        @dead_depth = 0
        enter_frame(own_frame)' \
  '        enter_frame(own_frame)' \
  -- told_the_same dead_call_mismatch || status=1
prove_mutation "a name the program's file imports is no name in a file that does not reach it" "$SEMANTIC/top_level.iyi" \
  '    t = headerless_import?(first_name) || walled || moved_package_item(first_name, path) if t.nil?' \
  '    t = walled || moved_package_item(first_name, path) if t.nil?' \
  -- told_the_same unreached_name || status=1
prove_mutation "a name two imports export is refused at no place of its own" "$SEMANTIC/top_level.iyi" \
  '            raise(ErrorSites.at(path, message, nil, name.size))' \
  '            raise(message)' \
  -- told_the_same ambiguous_name || status=1
prove_mutation "the not-reopening check reads a name two imports export at no path of its own" "$SEMANTIC/top_level.iyi" \
  '    @named_path = path
    defer @named_path = outer
    i = 0' \
  '    defer @named_path = outer
    i = 0' \
  -- told_the_same ambiguous_reopen || status=1
prove_mutation "a class that hides a library's of its name is not told" "$SEMANTIC/error_report.iyi" \
  '    return nil unless shadow.as(ModuleType).all_instance_vars.empty?' \
  '    return nil' \
  -- told_only shadowing_class shadowing_class || status=1
prove_mutation "what follows from a name that is nothing is told as its own error" "$REPO/src/compiler/compiler.iyi" \
  'write_frames(frames.size > 1 ? ErrorFrame.own_errors(frames) : frames)' \
  'write_frames(frames)' \
  -- told_the_same unresolved_return || status=1

echo
if [ "$status" -eq 0 ]; then
  echo "SELFHOST ERROR TEXT CHECKS PASSED"
else
  echo "SOME SELFHOST ERROR TEXT CHECKS FAILED"
fi
exit "$status"
