#!/usr/bin/env bash
# Fails when the port's language server answers an editor another way than the hosted compiler's does.
#
# bench/selfhost_lsp_compare.py starts `iyi lsp` of both on a copy of bench/fixtures/lsp and asks both the same: every
# request at every name of every file, then the sessions there, which type as a person does and ask between. Diagnostics,
# ranges, texts and edits are compared whole; what is not the same is a line of bench/selfhost_lsp.floor. The files of
# samples/iyi are asked what needs no compile. A second round, of one file and the sessions, has the workspace under a name with
# a space and letters past ASCII, its lines ended in CR LF and every URI written as VS Code writes one. Linux, macOS and
# Windows run it all.
# samples/iyi are asked what needs no compile. bench/lsp_workspace.py asks the port alone what a comparison has no hosted
# answer for: the calls hosted misses, and what is answered while the workspace is read.
#
# Each mutation proof breaks one answer in the port's source, builds that stage one and asks for that answer.
#
#   bash bench/selfhost_lsp_exercise.sh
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
WORK="$(native_path "$(mktemp -d)")"
trap 'rm -rf "$WORK"' EXIT
export IYI_CACHE_DIR="${IYI_CACHE_DIR:-$WORK/cache}"
ENTRY="$REPO/src/compiler/stage1.iyi"
MUTATIONS_RUN=0

# An install as a person has it: the program in bin, the library in share.
install_iyi() {
  local dir="$1" program="$2"
  mkdir -p "$dir/bin" "$dir/share/iyi/src" || return 1
  cp "$program" "$dir/bin/iyi$EXE" || return 1
  if [ "$HOST_OS" = windows ]; then
    cp "$REPO"/.build/*.dll "$dir/bin/" || return 1
    [ -d "$dir/share/iyi/src/iyi" ] || cp -r "$REPO/src/iyi" "$REPO/src/std" "$dir/share/iyi/src/"
    return
  fi
  ln -sfn "$REPO/src/iyi" "$dir/share/iyi/src/iyi" && ln -sfn "$REPO/src/std" "$dir/share/iyi/src/std"
}

# The library is each install's own.
compare() (
  unset IYI_PATH
  "$PY" "$REPO/bench/selfhost_lsp_compare.py" --hosted "$WORK/instH" "$@"
)

echo "== 1. Building stage one"
if ! "$REPO/bench/lib/hosted" build -o "$WORK/stage1$EXE" "$(native_path "$ENTRY")" >"$WORK/build.log" 2>&1; then
  echo "  FAILED: stage one did not build"
  cat "$WORK/build.log"
  exit 1
fi
install_iyi "$WORK/instH" "$REPO/.build/iyi$EXE" && install_iyi "$WORK/instP" "$WORK/stage1$EXE" || exit 1

echo
echo "== 2. Every request at every name, and the sessions"
compare --port "$WORK/instP" || status=1
echo "  and in a workspace of another name, with CR LF and VS Code's URIs"
compare --port "$WORK/instP" --code --crlf --root "my ws_ş" --only app.iyi || status=1

echo
echo "== 3. What is answered off a file's text"
compare --port "$WORK/instP" --texts "$REPO"/samples/iyi/*.iyi || status=1

echo
echo "== 4. A workspace whose dependency is an artifact with no source"
artifacts() {
  IYI="$1" IYI_COMPILER_THREADS=1 IYI_CACHE_DIR="$WORK/artifacts-cache" "$PY" "$REPO/bench/lsp_artifacts.py" >"$WORK/artifacts.log" 2>&1
}
if artifacts "$WORK/instP/bin/iyi$EXE"; then
  echo "  the editor answers from it as from the source"
else
  echo "  FAILED: the editor does not answer from an artifact"
  cat "$WORK/artifacts.log"
  status=1
fi

echo
echo "== 5. Every place a rename writes to"
renames() {
  "$PY" "$REPO/bench/lsp_rename.py" "$1"
}
renames "$WORK/instP" || status=1

echo
echo "== 6. The questions that need every file of a workspace"
workspace() {
  "$PY" "$REPO/bench/lsp_workspace.py" "$@"
}
(unset IYI_PATH; workspace "$WORK/instP/bin/iyi" everywhere held stale renames) || status=1
# How much a quiet server gives back is asked of the compiler as it ships, built by itself: on Windows the build of the one written
# in Crystal keeps 100 of 140 MB, its own 40 to 72.
own_build() { # own_build PROGRAM INSTALL
  if ! "$WORK/instP/bin/iyi$EXE" build -o "$1" "$(native_path "$ENTRY")" >"$1.log" 2>&1; then
    tail -20 "$1.log"
    return 1
  fi
  install_iyi "$2" "$1"
}
if own_build "$WORK/own$EXE" "$WORK/instS"; then
  (unset IYI_PATH; workspace "$WORK/instS/bin/iyi" rest) || status=1
else
  echo "  FAILED: stage one did not build itself"
  status=1
fi

echo
echo "== 7. Mutation proofs"
# asks ARGUMENT...: that part of the comparison under a stage one built from the source as it stands; 1 when it differs.
mutant() {
  if ! "$REPO/bench/lib/hosted" build -o "$WORK/mutant$EXE" "$(native_path "$ENTRY")" >"$WORK/mutant.log" 2>&1; then
    echo "  INVALID MUTANT: stage one did not build"
    tail -20 "$WORK/mutant.log"
    return 2
  fi
  install_iyi "$WORK/instM" "$WORK/mutant$EXE" || return 2
}

asks() {
  mutant || return 2
  compare --port "$WORK/instM" "$@"
}
answers_from_artifacts() {
  mutant || return 2
  artifacts "$WORK/instM/bin/iyi$EXE"
}
renames_right() {
  mutant || return 2
  renames "$WORK/instM"
}
# rests: the check `rest` of a stage one the good one builds from the source as it stands.
rests() (
  own_build "$WORK/own-mutant$EXE" "$WORK/instM" || { echo "  INVALID MUTANT: stage one did not build"; exit 2; }
  unset IYI_PATH
  workspace "$WORK/instM/bin/iyi" rest
)
# works CHECK...: those of bench/lsp_workspace.py.
works() (
  mutant || exit 2
  unset IYI_PATH
  workspace "$WORK/instM/bin/iyi" "$@"
)
LSP="$REPO/src/compiler/lsp"

finish() {
  echo "  $MUTATIONS_RUN mutations tried"
  echo
  if [ "$status" -eq 0 ]; then
    echo "ALL SELFHOST LSP CHECKS PASSED"
  else
    echo "SELFHOST LSP CHECKS FAILED"
  fi
  exit "$status"
}
# What Windows alone has is broken there, and everything else on Linux alone.
if [ "$HOST_OS" = windows ]; then
  MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
  prove_mutation "what a file imports is looked up by the editor's name for the file" "$LSP/completion.iyi" \
    ' || typed.prog.file_imports[Workspace.posix(at.path)]?' '' \
    -- asks --only app.iyi --request completion --request signatureHelp --no-sessions || status=1
fi
[ "$HOST_OS" = linux ] || finish

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an edit is not read" "$LSP/server.iyi" \
  '      document.text = text' \
  '      document.text = document.text' \
  -- asks --no-sweep || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a verdict stands when a file it read has changed" "$LSP/programs.iyi" \
  '      return known if known.text == text && current?(known.stamps)' \
  '      return known if known.text == text' \
  -- asks --no-sweep || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a buffer that does not type-check answers nothing" "$LSP/programs.iyi" \
  '    return nil if good.nil?' \
  '    return nil' \
  -- asks --no-sweep || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a character past the first plane is one unit" "$LSP/text.iyi" \
  '      units += width == 4 ? 2 : 1' \
  '      units += 1' \
  -- asks --only app.iyi --request completion --no-sessions || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a requirement and its answers are renamed apart" "$LSP/index.iyi" \
  '        next if !asked.add(requirement) || !family && @overridden.includes?(requirement)' \
  '        next' \
  -- asks --only geo/shape.iyi --request rename --no-sessions || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a name is letters of ASCII" "$LSP/text.iyi" \
  '    Lexer.ident_part?(char)' \
  "    char.alphanumeric? || char == '_'" \
  -- asks --only letters.iyi --request hover --no-sessions || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a def the compiler makes for a call with named arguments is another one" "$LSP/index.iyi" \
  '    colon ? definition.name[0, colon] : definition.name' \
  '    definition.name' \
  -- renames_right || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an import of another root's module of the same name is one of this def" "$LSP/index.iyi" \
  '@defs[number].name == one.name && (@defs[number].file == one.from && ' \
  '@defs[number].name == one.name && (one.from >= 0 && ' \
  -- works everywhere || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a def is renamed without those that override it" "$LSP/index.iyi" \
  '      note_overriding(type, holder)' \
  '      holder.defs' \
  -- works renames || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a rename leaves the call a macro writes" "$LSP/index.iyi" \
  '      reached.each { |target| note_written(target, named) }' \
  '      reached.size' \
  -- works renames || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "what a case is typed as has no calls" "$LSP/graph.iyi" \
  '    written = @typed.visitor.expansions[node]?' \
  '    written = nil.as(ASTNode?)' \
  -- works everywhere || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a call on a generic is typed over the instances there are when it is met" "$REPO/src/compiler/lower/survey.iyi" \
  '  wanting = met.numbers.concat(met.late).uniq.sorted' \
  '  wanting = met.numbers' \
  -- works everywhere || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "one file that is wrong takes the others with it" "$LSP/survey.iyi" \
  '    compiler.config.survey = true' \
  '    compiler.config.survey = false' \
  -- works everywhere || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a def nobody calls is not read in a file nobody imports" "$REPO/src/compiler/compiler.iyi" \
  '(Loader.clean_path(file)))) } if typed.prog.surveyed' \
  '(Loader.clean_path(file)))) } if user_files.empty?' \
  -- works everywhere || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a cancelled question leaves the processes that answer it" "$LSP/wide.iyi" \
  '        children.each { |child| child.kill }' \
  '        children.size' \
  -- works held || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an index stands when a file it was read from has changed" "$LSP/wide.iyi" \
  ' && searched?(word) && @parts.all? { |part| @programs.current?(part.stamps) }' \
  ' && searched?(word)' \
  -- works stale || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a quiet client's programs stay" "$LSP/programs.iyi" \
  '    drop(true)' \
  '    release' \
  -- rests || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a def the language calls by its name is given another" "$LSP/edits.iyi" \
  ' if CALLED_BY_LANGUAGE.includes?(name)' \
  ' if name.empty?' \
  -- works renames || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a module's own code is passed by" "$REPO/src/compiler/command/cursor.iyi" \
  '      root.expressions.each { |node| node.accept(self) }' \
  '      root.accept(self)' \
  -- asks --only app.iyi --request hover --no-sessions || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an if has no end" "$REPO/src/compiler/syntax/parser.iyi" \
  '    If.new(cond, a_then, a_else).at(location).at_end(end_location)' \
  '    If.new(cond, a_then, a_else).at(location)' \
  -- asks --only app.iyi --request selectionRange --no-sessions || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an import's names are completed as code" "$LSP/completion.iyi" \
  '    if module_path = Completion.selecting(before)' \
  '    if module_path = nil.as(String?)' \
  -- asks --no-sweep || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "the project's own artifacts are not read" "$REPO/src/compiler/command/analysis.iyi" \
  '    adopt_workspace(opts)' \
  '    nil' \
  -- answers_from_artifacts || status=1

finish
