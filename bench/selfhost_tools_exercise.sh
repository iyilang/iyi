#!/usr/bin/env bash
# Fails when the port answers a command line another way than the hosted compiler does.
#
# bench/selfhost_command_exercise.sh compares how the two read a command line; this one runs it. Every subcommand and
# flag of `iyi help`, with right and wrong uses, in a project and outside one, with standard input, the IYI_* variables
# and package requirements from a local mirror (bench/lib/selfhost_tools_cases.py), runs under both in a fresh copy of one
# fixture tree, and must print the same on both streams, end with the same status and leave the same files. What is not the
# same is a line of bench/selfhost_tools.floor, which only shrinks: the port does it another way, or refuses what 0.23.0
# removed.
#
# What it says of each thing that was removed is another table (bench/lib/selfhost_removed.py), and `test --cached`, whose
# receipts are the port's own, is asked with a test for each thing a run can be told (bench/lib/selfhost_receipts.py): a pass
# that is answered must be one a run would give.
#
# Module downloads run under both too (bench/lib/selfhost_mod_cases.py): a proxy that serves what no honest one does, sums
# that do not match and the patterns that keep a private module from the proxy. All of them are the same.
#
# Where a project is, and how its paths, lines and shells are written, is another table (bench/lib/selfhost_host_cases.py): a
# directory with spaces or letters past ASCII, past 260 characters, read-only, on another drive; CR LF; cmd, PowerShell and a
# terminal. And a build over a program that runs, or that something else holds, has cases of its own
# (bench/lib/selfhost_held_files.py). Linux, macOS and Windows run all of it; the floor names what one system has otherwise.
#
# Each mutation proof breaks one answer in the port's source, builds that stage one and asks one case of the table.
#
#   bash bench/selfhost_tools_exercise.sh
set -uo pipefail
status=0
REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$REPO" || exit 1
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then
  echo "  FAILED: a functional Python interpreter is required" >&2
  exit 1
fi
. "$REPO/bench/lib/mutation.sh"
IYI_PATH="$(native_path "$REPO/src")"
export IYI_PATH
# Short, for Windows: selfhost_tools_compare.py says how short.
WORK="${TMPDIR:-/tmp}"
WORK="$(native_path "$(mktemp -d "${WORK%/}/t.XXXXXX")")"
# A runner's TEMP is a short name (RUNNER~1): each compiler writes some paths long, and hosted keeps no receipt of a link that
# names a `~`.
[ "$HOST_OS" != windows ] || WORK="$(cygpath -ml "$WORK")"
trap 'chmod -R u+w "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
export IYI_CACHE_DIR="${IYI_CACHE_DIR:-$WORK/cache}"
ENTRY="$REPO/src/compiler/stage1.iyi"
# Hosted's objects name the SDK's system, and the linker warns of each of them where it links for an older one.
[ "$HOST_OS" = darwin ] && MACOSX_DEPLOYMENT_TARGET="$(xcrun --show-sdk-version)" && export MACOSX_DEPLOYMENT_TARGET
MUTATIONS_RUN=0

# An install as a person has it: the program in bin, the library in share.
install_iyi() {
  local dir="$1" program="$2"
  mkdir -p "$dir/bin" "$dir/share/iyi/src" || return 1
  cp "$program" "$dir/bin/iyi$EXE" || return 1
  if [ "$HOST_OS" = windows ]; then
    # Hosted starts with its DLLs beside it.
    cp "$REPO"/.build/*.dll "$dir/bin/" || return 1
    [ -d "$dir/share/iyi/src/iyi" ] || cp -r "$REPO/src/iyi" "$REPO/src/std" "$dir/share/iyi/src/"
    return
  fi
  ln -sfn "$REPO/src/iyi" "$dir/share/iyi/src/iyi" && ln -sfn "$REPO/src/std" "$dir/share/iyi/src/std"
}

compare() {
  "$PY" "$REPO/bench/selfhost_tools_compare.py" --hosted "$WORK/instH" --work "$WORK/r" -j "${SELFHOST_TOOLS_JOBS:-2}" "$@"
}

echo "== 1. Building stage one"
if ! "$REPO/bin/iyi" build -o "$WORK/stage1$EXE" "$(native_path "$ENTRY")" >"$WORK/build.log" 2>&1; then
  echo "  FAILED: stage one did not build"
  cat "$WORK/build.log"
  exit 1
fi
install_iyi "$WORK/instH" "$REPO/.build/iyi$EXE" && install_iyi "$WORK/instP" "$WORK/stage1$EXE" || exit 1

echo
echo "== 2. Every command line under both compilers"
compare --port "$WORK/instP" --floor "$REPO/bench/selfhost_tools.floor" || status=1

echo
echo "== 3. What 0.23.0 removed, and what a debugger is told"
removed() { "$PY" "$REPO/bench/lib/selfhost_removed.py" --work "$WORK" "$@"; }
removed --port "$WORK/instP" || status=1
# A build that writes the lines alone looks right until somebody asks a debugger.
debug_info() { IYI="$1/bin/iyi" "$PY" "$REPO/bench/debug_info.py" --one --port; }
debug_info "$WORK/instP" || status=1

echo
echo "== 4. Receipts of tests that passed"
receipts() { "$PY" "$REPO/bench/lib/selfhost_receipts.py" --work "$WORK" "$@"; }
receipts --port "$WORK/instP" || status=1
# What `iyi fix` writes where two integer operands need a conversion; the hosted compiler offers none. Its import, too.
integers() {
  local at="$WORK/integers" said
  rm -rf "$at" && mkdir -p "$at" && cp "$REPO/bench/fixtures/fix_integers/before.iyi" "$REPO/bench/fixtures/fix_integers/generic.iyi" "$at/" || return 1
  if ! said="$(cd "$at" && "$1/bin/iyi$EXE" fix before.iyi 2>&1)" ||
     ! diff "$REPO/bench/fixtures/fix_integers/after.iyi" "$at/before.iyi"; then
    echo "  FAILED: iyi fix of integer operands: $said"
    return 1
  fi
  if said="$(cd "$at" && "$1/bin/iyi$EXE" fix generic.iyi 2>&1)" ||
     ! cmp -s "$REPO/bench/fixtures/fix_integers/generic.iyi" "$at/generic.iyi"; then
    echo "  FAILED: iyi fix wrote into a body several types are made from: $said"
    return 1
  fi
  # Only `iyi fix` asks a compile whether a conversion is exact, so nothing else offers one.
  cp "$REPO/bench/fixtures/fix_edits/slash.iyi" "$at/slash.iyi" || return 1
  said="$(cd "$at" && "$1/bin/iyi$EXE" check -f json slash.iyi 2>&1)"
  if printf '%s' "$said" | grep -qF suggested_edit; then
    echo "  FAILED: check -f json offers a conversion nothing has borne out: $said"
    return 1
  fi
  echo "  iyi fix writes the conversion of integer operands"
}
integers "$WORK/instP" || status=1
# Where the hosted compiler writes into a place that does not hold the name, or offers none: each pair of
# bench/fixtures/fix_edits is fixed as it stands, with a byte order mark, with CR LF and with both, and is to come out
# byte for byte as the other of the pair written the same way. A column counts characters, and the letters are not ASCII.
edits() {
  local at="$WORK/edits" before name form said failed=0
  for before in "$REPO"/bench/fixtures/fix_edits/*.iyi; do
    name="$(basename "$before" .iyi)"
    for form in lf bom crlf bom-crlf; do
      rm -rf "$at" && mkdir -p "$at" || return 1
      written "$form" "$before" "$at/$name.iyi" && written "$form" "${before%.iyi}.after" "$at/want" || return 1
      said="$(cd "$at" && "$1/bin/iyi$EXE" fix "$name.iyi" 2>&1)"
      if ! cmp -s "$at/want" "$at/$name.iyi"; then
        echo "  FAILED: iyi fix of $name ($form): $said"
        failed=1
      fi
    done
  done
  [ "$failed" = 0 ] && echo "  iyi fix writes where the name is, and nowhere else"
  return "$failed"
}
# written FORM FROM TO: the text of FROM in that form.
written() {
  local mark='' cr='s/$//'
  case "$1" in bom*) mark='\357\273\277' ;; esac
  case "$1" in *crlf) cr='s/$/\r/' ;; esac
  { printf "$mark"; sed "$cr" "$2"; } >"$3"
}
edits "$WORK/instP" || status=1
# An artifact of a full build holds no machine code either, and is not one of a --no-codegen build: a dump says which it is.
dumps() {
  local at="$WORK/dumps" full bare
  rm -rf "$at" && mkdir -p "$at" || return 1
  printf 'module lib\n\npub def one : Int32\n  1\nend\n' >"$at/lib.iyi"
  printf 'import lib::{one}\n\nputs one\n' >"$at/app.iyi"
  full="$(cd "$at" && "$1/bin/iyi$EXE" build --emit-iyimod full -o "app$EXE" app.iyi 2>&1 && "$1/bin/iyi$EXE" mod dump full/lib.iyimod 2>&1)"
  bare="$(cd "$at" && "$1/bin/iyi$EXE" build --no-codegen --emit-iyimod bare app.iyi 2>&1 && "$1/bin/iyi$EXE" mod dump bare/lib.iyimod 2>&1)"
  if printf '%s' "$full" | grep -q "object code   none: the module's bodies are held" &&
     printf '%s' "$bare" | grep -q "object code   none: written by a --no-codegen build"; then
    echo "  a dump says why an artifact holds no object code"
    return 0
  fi
  echo "  FAILED: a dump of an artifact: $full / $bare"
  return 1
}
dumps "$WORK/instP" || status=1

echo
echo "== 5. Module downloads under both compilers"
downloads() {
  mkdir -p "$WORK/downloads"
  "$PY" "$REPO/bench/lib/selfhost_mod_cases.py" --hosted "$WORK/instH/bin/iyi$EXE" --work "$WORK/downloads" "$@"
}
downloads --port "$WORK/instP/bin/iyi$EXE" || status=1

echo
echo "== 6. Where a project is, and how its paths, lines and shells are written"
# A container's root writes what may not be written, and nothing read-only is asked about. Without these two capabilities it
# is refused as a person is.
PERSON=(env)
if [ "$HOST_OS" = linux ] && [ "$(id -u)" = 0 ]; then
  PERSON=(setpriv --inh-caps=-dac_override,-dac_read_search --bounding-set=-dac_override,-dac_read_search)
fi
: >"$WORK/read-only" && chmod a-w "$WORK/read-only" || exit 1
if "${PERSON[@]}" sh -c ': >"$1"' sh "$WORK/read-only" 2>/dev/null || ! "${PERSON[@]}" true; then
  echo "  FAILED: this user cannot be kept from writing a read-only file, so what a refused write says is not asked"
  status=1
fi
places() {
  "${PERSON[@]}" "$PY" "$REPO/bench/selfhost_tools_compare.py" --hosted "$WORK/instH" --work "$WORK/r" -j "${SELFHOST_TOOLS_JOBS:-2}" --table selfhost_host_cases "$@"
}
places --port "$WORK/instP" --floor "$REPO/bench/selfhost_places.floor" || status=1

echo
echo "== 7. Files that are held, and programs that run"
held() { "$PY" "$REPO/bench/lib/selfhost_held_files.py" --work "$WORK/held" "$@"; }
held --port "$WORK/instP" || status=1

echo
echo "== 8. Mutation proofs"
# asks NAME...: the cases of those names under a stage one built from the source as it stands; 1 when one differs.
asks() {
  local names=() one
  if ! "$REPO/bin/iyi" build -o "$WORK/mutant$EXE" "$(native_path "$ENTRY")" >"$WORK/mutant.log" 2>&1; then
    echo "  INVALID MUTANT: stage one did not build"
    tail -20 "$WORK/mutant.log"
    return 2
  fi
  install_iyi "$WORK/instM" "$WORK/mutant$EXE" || return 2
  for one in "$@"; do names+=(--only "$one"); done
  case "${ASKED:-lines}" in
    downloads) downloads --port "$WORK/instM/bin/iyi$EXE" "${names[@]}" ;;
    places) places --port "$WORK/instM" "${names[@]}" ;;
    held) held --port "$WORK/instM" "${names[@]}" ;;
    removed) removed --port "$WORK/instM" "${names[@]}" ;;
    debug_info) debug_info "$WORK/instM" ;;
    receipts) receipts --port "$WORK/instM" "${names[@]}" ;;
    integers) integers "$WORK/instM" ;;
    edits) edits "$WORK/instM" ;;
    dumps) dumps "$WORK/instM" ;;
    *) compare --port "$WORK/instM" "${names[@]}" ;;
  esac
}
# asks_downloads NAME...: as asks, of the module downloads.
asks_downloads() { ASKED=downloads asks "$@"; }
asks_removed() { ASKED=removed asks "$@"; }
# asks_debug_info: 1 when a program built with --debug describes no variable.
asks_debug_info() { ASKED=debug_info asks; }
asks_integers() { ASKED=integers asks; }
asks_edits() { ASKED=edits asks; }
asks_dumps() { ASKED=dumps asks; }
asks_receipts() { ASKED=receipts asks "$@"; }
asks_places() { ASKED=places asks "$@"; }
asks_held() { ASKED=held asks "$@"; }
finish() {
  echo "  $MUTATIONS_RUN mutations tried"
  echo
  if [ "$status" -eq 0 ]; then
    echo "ALL SELFHOST TOOLS CHECKS PASSED"
  else
    echo "SELFHOST TOOLS CHECKS FAILED"
  fi
  exit "$status"
}
# asks_each NAME...: as asks_receipts, and 1 only when every one of them fails: a mutation that breaks many is to be caught by each.
asks_each() {
  local said code
  said="$(asks_receipts "$@")"; code=$?
  printf '%s\n' "$said"
  [ "$code" -eq 1 ] || return "$code"
  [ "$(printf '%s\n' "$said" | grep -c '^  FAILED: ')" -eq "$#" ] && return 1
  echo "  NOT EACH: one of the $# was not caught"
  return 0
}
COMMAND="$REPO/src/compiler/command"
OUTPUTS="$REPO/src/compiler/foundation/output_files.iyi"

# What the other systems have of their own is broken there, and everything else on Linux alone.
if [ "$HOST_OS" = windows ]; then
  MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
  prove_mutation "a program that runs is not moved aside" "$OUTPUTS" \
    'parked = File.rename_new?(output, aside).nil?' 'parked = false' \
    -- asks_held "a build over a program that runs" "two builds at once" || status=1

  MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
  prove_mutation "nobody waits for a file that is held" "$OUTPUTS" \
    '  WAIT = 2000' '  WAIT = 0' \
    -- asks_held "a program held for a moment" "a program that ran is held" || status=1

  MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
  prove_mutation "a new database stays beside the old program" "$OUTPUTS" \
    '        OutputFiles.put_back(made[done], outputs[done])' '        nil' \
    -- asks_held "serve.exe held for good" || status=1

  MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
  prove_mutation "a run builds over a kept program that is held" "$COMMAND/execute.iyi" \
    'return nil unless inputs.forget && clear_kept(kept)' 'return nil unless inputs.forget' \
    -- asks_held "the program a run keeps is held" || status=1
fi
[ "$HOST_OS" = linux ] || finish

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "what a run that was killed left stays" "$OUTPUTS" \
  '      next unless name.starts_with?(prefix)' '      next' \
  -- asks_held "what a run that was killed left" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a write that is refused ends in a panic" "$REPO/src/compiler/mod/modfile.iyi" \
  '    refused = File.write?(path, text)' $'    File.write(path, text)\n    refused = nil.as(IOError?)' \
  -- asks_places "read-only: a source" "read-only: a manifest" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an import nothing covers has no place" "$REPO/src/compiler/loader.iyi" \
  'v1.2.3`#{inside}", @loading_written)' 'v1.2.3`#{inside}")' \
  -- asks "an import no requirement covers" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a stale PWD names the directory" "$REPO/src/compiler/stage1.iyi" \
  $'  settle_working_dir\n  # What ends' $'  # What ends' \
  -- asks "test --affected app/lib.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "the uses of what is deprecated are not met" "$REPO/src/compiler/lower/program.iyi" \
  '  DeprecationCheck.run(typed.prog, typed.visitor, typed.root)' '  nil' \
  -- asks "check --error-on-warnings warn.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a spawn kept in its spawner's unit is not noted" "$REPO/src/compiler/semantic/spawn_notes.iyi" \
  '      next if level == "fallback" && (asked ||' '      next if level == "fallback" && (!asked ||' \
  -- asks "check spawn.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "vet counts no call" "$COMMAND/unreachable.iyi" \
  '      @used[key] = (@used[key]? || 0) + 1' '      @used[key] = 0' \
  -- asks "vet types.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "vet does not enter a proc literal" "$COMMAND/unreachable.iyi" \
  $'    node.def.body.accept(self)\n    false' '    false' \
  -- asks "vet reach.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "vet lists the new the compiler made of an initialize" "$COMMAND/unreachable.iyi" \
  'made_new?(definition)' 'typing_new?(definition)' \
  -- asks "vet reach.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "vet lists a C struct's field setters" "$COMMAND/unreachable.iyi" \
  '    return if body.is_a?(Primitive) && body.name == "struct_or_union_set"' '    nil' \
  -- asks "vet reach.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a class is measured without its variables" "$COMMAND/hierarchy.iyi" \
  '@typer.size_of(whole ? @typer.llvm_struct_type(measured, true) : @typer.llvm_type(measured, true))' '@typer.size_of(@typer.llvm_type(measured, true))' \
  -- asks "tool hierarchy -e Animal types.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "check --affected checks every module" "$COMMAND/affected_check.iyi" \
  '    everyone = !@manifests.empty? || !@unimported.empty?' '    everyone = true' \
  -- asks "check --affected app.iyi [cwd app]" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an unknown command ends as a success" "$COMMAND/front.iyi" \
  '    CommandResult.new("help", 1, "", text + "\n", nil)' '    CommandResult.new("help", 0, "", text + "\n", nil)' \
  -- asks "nonesuch" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a memory fault names no unsafe module" "$COMMAND/execute.iyi" \
  'TestRunner.death_sentence(ended, unsafe_modules)' 'TestRunner.death_sentence(ended)' \
  -- asks "run fault.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a program ended by a signal ends as if it had exited" "$COMMAND/execute.iyi" \
  'return ended.exit_code if sentence.nil?' 'return ended.exit_code' \
  -- asks "run ends.iyi -- 0 KILL" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a run told to end leaves its program running" "$COMMAND/endings.iyi" \
  'Signal.each(Signal::TERM, Signal::HUP) { child.terminate }' 'nil' \
  -- asks "a run told to end ends its program" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a test run told to end leaves its tests running" "$COMMAND/test_runner.iyi" \
  '@running.each { |child| child.kill }' 'nil' \
  -- asks "a test run told to end ends its tests" || status=1

SUGGESTIONS="$REPO/src/compiler/foundation/suggestions.iyi"
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an error offers no edit" "$SUGGESTIONS" \
  '|| written.empty? ||' '|| !written.empty? ||' \
  -- asks "check -f json typo.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an edit is written where the name is not" "$SUGGESTIONS" \
  '    return nil unless ErrorText.chars(line, location.column_number, written.size) == written' '    nil' \
  -- asks_edits || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "every sentence that says Did you mean offers an edit" "$REPO/src/compiler/command/diagnostic.iyi" \
  '    Diagnostic.new(anchor.line, anchor.column, size, message, anchor.edit, related)' \
  '    Diagnostic.new(anchor.line, anchor.column, size, message, anchor.edit || (anchor.message.includes?("Did you mean") ? ErrorEdit.new(anchor.line, anchor.column, anchor.size, "times") : nil), related)' \
  -- asks "fix named.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "fix writes nothing" "$COMMAND/fix.iyi" \
  '      ModErrors.write(path, made[0])' '      ModErrors.write(path, text)' \
  -- asks "fix typo.iyi" || status=1

INTEGERS="$REPO/src/compiler/semantic/main_visitor.iyi"
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "fix keeps the widened type" "$INTEGERS" \
  '    answer = "#{wide}.to_#{integer_suffix(left)}"' '    answer = wide' \
  -- asks_integers || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "fix writes an integer right of a slash" "$INTEGERS" \
  '      return float_edit(start, second.size, (converted_bare?(argument, second) ? second : "(#{second})") + ".to_f", place, left, right)' \
  '      return float_edit(start, second.size, (converted_bare?(argument, second) ? second : "(#{second})") + ".to_i", place, left, right)' \
  -- asks_edits || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "fix writes a conversion no compile has borne out" "$COMMAND/fix.iyi" \
  '      if (operation = edit.proof) && !proven?(path, operation, text, made[0])' '      if (operation = edit.proof) && operation.line < 0' \
  -- asks_edits || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "fix passes by a method of the program's own" "$COMMAND/fix.iyi" \
  '    !own_methods?(typed, lefts[0], rights[0], operation)' '    true' \
  -- asks_edits || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "fix converts what a macro writes again" "$COMMAND/fix.iyi" \
  ' && !in_macro_call?(path, operation)' '' \
  -- asks_edits || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "fix converts in a module other files import" "$COMMAND/fix.iyi" \
  ' && !imported?(path)' '' \
  -- asks_edits || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "fix writes a float conversion no compile has borne out" "$INTEGERS" \
  '    proven_edit(ErrorEdit.new(start.line_number, start.column_number, size, written), place, "/", left, right)' \
  '    ErrorEdit.new(start.line_number, start.column_number, size, written)' \
  -- asks_edits || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "fix asks the program without its import about the import" "$COMMAND/fix.iyi" \
  "    added = made.count('\\n') - text.count('\\n')" "    added = 0" \
  -- asks_edits || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "check offers a conversion nothing has borne out" "$COMMAND/json_report.iyi" \
  'if edit && edit.proof.nil? && place.macro_text.nil?' 'if edit && place.macro_text.nil?' \
  -- asks_integers || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "fix converts in a main file another can import" "$COMMAND/fix.iyi" \
  '    says_pub?(EntrySource.read(path))' '    false' \
  -- asks_edits || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "fix runs an index twice" "$INTEGERS" \
  '    call.args.all? { |index| plain_value?(index) }' '    true' \
  -- asks_edits || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a signed number shifts the columns after it" "$REPO/src/compiler/syntax/parser.iyi" \
  '          self.column_number = @token.column_number + 1' '          nil' \
  -- asks_edits || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "fix writes a conversion no module gives" "$INTEGERS" \
  '    if there.empty? || back.empty?' '    if false' \
  -- asks_edits || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "fix converts the last name of an expression" "$INTEGERS" \
  '      converted = "#{converted_bare?(receiver, first) ? first : "(#{first})"}.to_#{integer_suffix(right)}"' \
  '      converted = "#{first}.to_#{integer_suffix(right)}"' \
  -- asks_integers || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "fix reads an operand from the byte of its column" "$INTEGERS" \
  '    size < 1 ? nil : ErrorText.chars(line, start.column_number, size)' '    size < 1 ? nil : line[start.column_number - 1, size]' \
  -- asks_edits || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "fix reads a byte order mark as the first column" "$INTEGERS" \
  "    text = source.lchop('\\uFEFF')" "    text = source" \
  -- asks_edits || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "fix converts an operand of a wrapping operator" "$INTEGERS" \
  '    return false unless name == "+" || name == "-" || name == "*" || name == "&" && !integer_kind(left).signed?' '    return false unless name == "+" || name == "-" || name == "*" || name == "&" && !integer_kind(left).signed? || name.starts_with?("&")' \
  -- asks_edits || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "fix converts a side the other type does not hold" "$INTEGERS" \
  '    integer_holds?(right, left)' '    true' \
  -- asks_edits || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "fix widens a side of a bit operator that changes the answer" "$INTEGERS" \
  '    return false unless name == "+" || name == "-" || name == "*" || name == "&" && !integer_kind(left).signed?' '    return false unless name == "+" || name == "-" || name == "*" || name == "&" && !integer_kind(left).signed? || name == "|" || name == "^" || name == "&"' \
  -- asks_edits || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "fix converts in a body several types are made from" "$INTEGERS" \
  '    return nil unless typed_once?' '    nil' \
  -- asks_edits || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an edit keeps the first byte of a line, not its first character" "$REPO/src/compiler/semantic/unsafe_check.iyi" \
  '#{ErrorText.first_chars(stripped, 1)}' '#{stripped[0]}' \
  -- asks "fix çay.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "the lines of a macro ran when the loader read them too" "$REPO/src/compiler/macros/engine.iyi" \
  '    MacroCoverage.expanded(call, !interp.failure.nil?, @silent)' '    MacroCoverage.expanded(call, !interp.failure.nil?, false)' \
  -- asks "how often the lines of macros ran" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a mark nothing needs is not told" "$REPO/src/compiler/semantic/unsafe_check.iyi" \
  '    warn_unneeded(root)' '    nil' \
  -- asks "check marked.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a note leaves out the line of what a block captures" "$REPO/src/compiler/semantic/spawn_notes.iyi" \
  'if at.line_number != place.line_number' 'if at.line_number < 0' \
  -- asks "check spawn_line.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a generated new has no place" "$REPO/src/compiler/semantic/unsafe_check.iyi" \
  '      @generated = target.location' '      @generated = nil' \
  -- asks "check held.iyi" "check kept.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a source of other bytes is read" "$REPO/src/compiler/loader.iyi" \
  'ModZip.malformed_at(source)' 'ModZip.malformed_at("")' \
  -- asks "check latin.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a second file is left out" "$REPO/src/compiler/loader.iyi" \
  '    @more_entries.each { |file| resolve_more(file) }' '    nil' \
  -- asks "check hello.iyi err.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a line of a macro's text is a line of the file" "$REPO/src/compiler/semantic/spawn_notes.iyi" \
  ' && place.macro_text.nil?' '' \
  -- asks "check --explain-spawn spawn_macro.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "the edit of a refused call is lost" "$REPO/src/compiler/semantic/error_report.iyi" \
  '      frame.edit = site.edit || ErrorReport.offered(site)
      if (cause' '      if (cause' \
  -- asks "fix spawn_old.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a def that reaches a spawn by another def is passed over" "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '        queue << users[at] if found.add(users[at])' '        nil' \
  -- asks "check --explain-spawn spawn_deep.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "what unsafe code a spawn reaches is not noted" "$REPO/src/compiler/semantic/spawn_notes.iyi" \
  '    reaching.each { |note| @@notes << SpawnNote.new(note.location, SpawnNotes.reaches(note.unsafe), false, true, "") }' '    nil' \
  -- asks "check --explain-spawn spawn_raw.iyi" || status=1

MODULES="$REPO/src/compiler/mod"
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a private module's pattern is read as its name" "$MODULES/proxy.iyi" \
  '        all = File.match?(parts[i], segment)' '        all = File.match?(segment, parts[i])' \
  -- asks_downloads "private *.test" "private */*/l?b" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "only ASCII letters have a case" "$MODULES/zip.iyi" \
  '      folded = Unicode.downcase(prefix)' '      folded = prefix.downcase' \
  -- asks_downloads "names that differ in case, not in ASCII" "a letter's other sign" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a refused download stays in the cache" "$MODULES/modfile.iyi" \
  '    paths.each { |path| FileUtils.rm_rf(path) }' '    nil' \
  -- asks_downloads "a symlink" "another module" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an archive's sizes are read as if they fit" "$MODULES/zip.iyi" \
  'start.to_i64 == central_start.to_i64' 'start.to_i == central_start.to_i' \
  -- asks_downloads "a directory at 2 GiB" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "doc takes a type's name for a module's" "$COMMAND/doc.iyi" \
  '    return false if first.nil? || !first.ascii_uppercase?' '    return false if first != nil' \
  -- asks "doc String" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a module typed again is looked for beside the entry" "$REPO/src/compiler/compiler.iyi" \
  '    made.given_root = old.given_root' '    nil' \
  -- asks "the surface of a module typed twice" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "what a facade hands on is not in the pack" "$COMMAND/context.iyi" \
  '        next if !edge.exported || seen.includes?(edge.module_name)' '        next if edge.exported' \
  -- asks "the surface of a module" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a new requirement breaks nothing" "$COMMAND/release.iyi" \
  'breaking = !@gone.empty? || !@asked.empty?' 'breaking = !@gone.empty?' \
  -- asks "a release that asks more of an implementer" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "get counts nothing new" "$COMMAND/impact.iyi" \
  '    @lines << "  and #{new_count} new" if new_count > 0' '    nil' \
  -- asks "what a get changes in what the project uses" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an artifact with a changed source is used" "$REPO/src/compiler/artifact/shelf.iyi" \
  'unless IyiMod.digest(File.read(source)) == summary.hashes.source' 'unless true' \
  -- asks "an artifact that is not its module" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a program's object has no runtime" "$REPO/src/compiler/native/driver.iyi" \
  '  own = objects[from, 2]' '  own = objects[from, 1]' \
  -- asks "an object brings the runtime its program calls" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an arm of a macro's condition that did not run is not told" "$REPO/src/compiler/macros/interpreter.iyi" \
  '      passed_over(ran ? mi.else : mi.then)' '      nil' \
  -- asks "how often the lines of macros ran" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a tool that found something has failed" "$COMMAND/mcp.iyi" \
  '    told(id, said, !answered?(name, said, ran.success?))' '    told(id, said, !ran.success?)' \
  -- asks "the verbs as tools over a stream" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an error met by way of another def is told there" "$REPO/src/compiler/semantic/error_report.iyi" \
  '      return refusals[i].origin if refusals[i].reason.object_id == message.object_id' '      return refusals[i] if refusals[i].reason.object_id == message.object_id' \
  -- asks "an error several defs run into" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a dropped result inside a list is not told" "$REPO/src/compiler/semantic/deprecations.iyi" \
  '      discarded(expression) if index < last # discarded-statement' '      nil' \
  -- asks "check must.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "the last call of a def that answers nil is not told" "$REPO/src/compiler/semantic/deprecations.iyi" \
  '      discarded(target.body) if answered && answered.nil_type? # nil-def-discards' '      nil' \
  -- asks "check must.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "the last value of a list counts as dropped" "$REPO/src/compiler/semantic/deprecations.iyi" \
  'discarded(expression) if index < last # discarded-statement' 'discarded(expression)' \
  -- asks "check must.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a requirement is said to be the root's" "$REPO/src/compiler/mod/resolver.iyi" \
  'queue << Edge.new(manifest.path, requirement.version, asked)' 'queue << Edge.new(root.path, nil, asked)' \
  -- asks "graph and why" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "clean removes a program that changed" "$COMMAND/build_inputs.iyi" \
  '    file_stamp(output) == unhex(parts[2]) ? output : nil                                              # cleaned-unchanged' '    output' \
  -- asks "clean removes what was built here" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "clean removes what another directory built" "$COMMAND/build_inputs.iyi" \
  ' || lines[1] != "w #{hex(Dir.current)}" # cleaned-from-here' '' \
  -- asks "clean removes what was built here" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "clean removes a program outside the directory" "$COMMAND/build_inputs.iyi" \
  $'    return nil unless File.real_path(output).starts_with?(File.join(File.real_path(Dir.current), "")) # cleaned-under-here\n' '' \
  -- asks "clean removes what was built here" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "main.iyi comes before src/main.iyi" "$COMMAND/driver.iyi" \
  '["src/main.iyi", "main.iyi"]' '["main.iyi", "src/main.iyi"]' \
  -- asks "run . [cwd proj]" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "two expansions of a macro count as one place" "$REPO/src/compiler/semantic/deprecations.iyi" \
  '"#{place}:#{place.text_index}"' '"#{place}"' \
  -- asks "each expansion of a macro is told" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a -D switch that was removed is passed over" "$COMMAND/removed.iyi" \
  'when "gc_none", "gc_boehm", "heap_partitions"' 'when "gc_none", "gc_boehm"' \
  -- asks_removed "check -Dheap_partitions a.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a source in Crystal is read as one in iyi" "$COMMAND/execute.iyi" \
  'if source = opts.filenames.find { |file| !file.ends_with?(".iyi") }' 'if source = opts.filenames.find { |file| false && !file.ends_with?(".iyi") }' \
  -- asks_removed "build a.cr" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a verb that was removed is a word nobody knows" "$COMMAND/removed.iyi" \
  'when "daemon"' 'when "daemons"' \
  -- asks_removed "daemon" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a prelude that is not there is called Crystal's" "$REPO/src/compiler/loader.iyi" \
  $'refuse_load("can\'t find file \'#{name}\'\\n\\nThe compiler builds' \
  $'refuse_load("can\'t find file \'#{name}\'\\n\\nThis is the prelude `--crystal` gives. The compiler builds' \
  -- asks "check --prelude nope hello.iyi" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "iyi deps sends to shards, which are gone" "$COMMAND/driver.iyi" \
  'deps` is not a command: ' 'deps` has been removed, use shards: ' \
  -- asks_removed "deps" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "every artifact without object code is said to be of a --no-codegen build" "$REPO/src/compiler/artifact/iyimod.iyi" \
  'kept = artifact.held_bodies ? ' 'kept = false ? ' \
  -- asks_dumps || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "--debug is taken, and writes the lines alone" "$COMMAND/analysis.iyi" \
  'config.debug_info = opts.debug == "all"' 'config.debug_info = opts.debug == "nothing"' \
  -- asks_debug_info || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "no class of effect counts" "$REPO/src/compiler/lower/run_effects.iyi" \
  'HELD = ["cwd",' 'HELD = ["clock", "timer", "entropy", "file_read", "file_stat", "file_write", "dir_list", "network", "process", "signal", "host", "runtime_timing", "cwd",' \
  -- asks_each "clock" "timer" "entropy" "file_read" "file_stat" "file_write" "dir_list" "network" "process" "signal" "host" "runtime_timing" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "code that is not iyi's does not count" "$REPO/src/compiler/lower/run_effects.iyi" \
  '    tell(low, what, node) if @@asked' '    nil' \
  -- asks_each "a C function" "an instruction" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an address does not count" "$REPO/src/compiler/lower/run_effects.iyi" \
  'primitive == "object_id") && !runtime?' 'primitive == "object_id") && false && !runtime?' \
  -- asks_receipts "an address" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an object's hash does not count" "$REPO/src/compiler/lower/run_effects.iyi" \
  'primitive == "object_id" && hashing?(low) # address-hashed' 'false # address-hashed' \
  -- asks_receipts "an object's hash" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a hash's seed does not count" "$REPO/src/compiler/lower/run_effects.iyi" \
  '(placing ? nil : @@hashes[id]?)' 'nil' \
  -- asks_receipts "a hash of a table" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a call in a proc does not count" "$REPO/src/compiler/lower/proc.iyi" \
  '  RunEffects.made(low, node.def)' '  nil' \
  -- asks_receipts "through a proc" "in a named case" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a dispatched call does not count" "$REPO/src/compiler/lower/call.iyi" \
  '    RunEffects.call(low, node, arm.definition, ret, primitive_name(arm.definition.body))' '    nil' \
  -- asks_receipts "through a dispatch" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a table's key is not asked what its hash does" "$REPO/src/compiler/lower/run_effects.iyi" \
  'if effect = walk(table, true, seen)' 'if effect = nil' \
  -- asks_receipts "in a key's hash" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "what tries a property's value counts" "$REPO/src/compiler/lower/run_effects.iyi" \
  'if target.name == "attempt" &&' 'if false &&' \
  -- asks_receipts "a property" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "the environment is no part of a receipt" "$COMMAND/receipts.iyi" \
  'BuildInputs.environment}' '""}' \
  -- asks_receipts "the environment is another" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a receipt holds whatever its files say" "$COMMAND/receipts.iyi" \
  ' unless now == was' ' if now.empty?' \
  -- asks_each "the test is edited" "an import is edited" "a file a macro read is edited" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a program a macro ran does not count" "$COMMAND/receipts.iyi" \
  $'    reason = effect ||' $'    read = read || \"\"\n    reason = effect ||' \
  -- asks_receipts "a program a macro ran" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a test that fails keeps its receipt" "$COMMAND/test_runner.iyi" \
  'receipts.keep(file, record, verdict.cases) : receipts.drop(file)' 'receipts.keep(file, record, verdict.cases) : nil' \
  -- asks_receipts "a pass is forgotten when the test fails" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a plain run takes receipts it cannot write" "$COMMAND/driver.iyi" \
  'cached = !cache.nil? && ModCache.usable?(File.join(cache, "test-receipts"))' 'cached = !cache.nil?' \
  -- asks_receipts "a plain run does without a cache it cannot write" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a second file of one module takes the first one's imports away" "$REPO/src/compiler/semantic/top_level.iyi" \
  'first_defs.object_id != import_defs.object_id' 'first_defs.object_id == import_defs.object_id' \
  -- asks "two files of a package that are one module" || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "the libs outside a module are not listed" "$COMMAND/surface.iyi" \
  'unless artifact.rooted_libs.empty?' 'if artifact.rooted_libs.empty?' \
  -- asks "the libs a module declares outside itself" || status=1

finish
