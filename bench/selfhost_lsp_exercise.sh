#!/usr/bin/env bash
# Fails when the port's language server answers an editor another way than the hosted compiler's does.
#
# bench/selfhost_lsp_compare.py starts `iyi lsp` of both on a copy of bench/fixtures/lsp and asks both the same: every
# request at every name of every file, then the sessions there, which type as a person does and ask between. Diagnostics,
# ranges, texts and edits are compared whole; what is not the same is a line of bench/selfhost_lsp.floor. The files of
# samples/iyi are asked what needs no compile. A second round, of one file and the sessions, has the workspace under a name with
# a space and letters past ASCII, its lines ended in CR LF and every URI written as VS Code writes one. Linux, macOS and
# Windows run it all.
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
if ! "$REPO/bin/iyi" build -o "$WORK/stage1$EXE" "$(native_path "$ENTRY")" >"$WORK/build.log" 2>&1; then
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
echo "== 6. Mutation proofs"
# asks ARGUMENT...: that part of the comparison under a stage one built from the source as it stands; 1 when it differs.
mutant() {
  if ! "$REPO/bin/iyi" build -o "$WORK/mutant$EXE" "$(native_path "$ENTRY")" >"$WORK/mutant.log" 2>&1; then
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
prove_mutation "a requirement and its answers are renamed apart" "$LSP/graph.iyi" \
  $'    link_trait_methods\n    @collecting = true' \
  '    @collecting = true' \
  -- asks --only geo/shape.iyi --request rename --no-sessions || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a name is letters of ASCII" "$LSP/text.iyi" \
  '    Lexer.ident_part?(char)' \
  "    char.alphanumeric? || char == '_'" \
  -- asks --only letters.iyi --request hover --no-sessions || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a def that fills a default in is renamed at its keyword" "$LSP/graph.iyi" \
  '    return node if node.name_location || place.nil?' \
  '    return node if place.nil? || true' \
  -- renames_right || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "references stop at the files that import" "$LSP/programs.iyi" \
  '        if imports[index].any? { |path| reached.includes?(path) }' \
  '        if false' \
  -- asks --only geo/shape.iyi --request references --no-sessions || status=1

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
