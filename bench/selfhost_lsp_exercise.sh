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
if ! "$REPO/bin/iyi" build -o "$WORK/stage1$EXE" "$(native_path "$ENTRY")" >"$WORK/build.log" 2>&1; then
  echo "  FAILED: stage one did not build"
  cat "$WORK/build.log"
  exit 1
fi
install_iyi "$WORK/instH" "$REPO/.build/iyi$EXE" && install_iyi "$WORK/instP" "$WORK/stage1$EXE" || exit 1


"$WORK/instP/bin/iyi$EXE" build -o "$WORK/own$EXE" "$(native_path "$ENTRY")" || exit 1
install_iyi "$WORK/instS" "$WORK/own$EXE"
sysctl hw.ncpu hw.memsize; uptime
unset IYI_PATH
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do "$PY" "$REPO/bench/lsp_workspace.py" "$WORK/instS/bin/iyi" rest; done
uptime
exit 1
