#!/usr/bin/env bash
# Check copy_run ordering and nonoverlap with the self-hosted compiler.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
REPO=$PWD
. bench/lib/host.sh || exit 1
require_test_host || exit 1
. bench/lib/mutation.sh
export IYI_PATH="$(native_path "$REPO/src")"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/copy-run.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT
tool="$WORK/compile-native$EXE"
case "$HOST_ID" in
  darwin-arm64) target=aarch64-apple-darwin ;;
  linux-x86_64) target=x86_64-unknown-linux-gnu ;;
  windows-x86_64) target=x86_64-pc-windows-msvc ;;
  *) host_limited "native copy execution has no target for $HOST_ID"; exit 0 ;;
esac
if ! ./bin/iyi build -o "$(native_path "$tool")" "$(native_path "$REPO/src/compiler/tools/compile_native.iyi")" >"$WORK/tool.log" 2>&1; then
  cat "$WORK/tool.log"
  exit 2
fi
# The block copy is compiled into --release only, so both tiers are built and run; the default tier keeps the loop.
check_tier() {
  if ! "$tool" "$(native_path "$REPO/bench/fixtures/copy_run_parity.iyi")" -o "$(native_path "$WORK/copy$EXE")" --target "$target" --pipeline typed --prelude "$@" >"$WORK/build.log" 2>&1; then
    cat "$WORK/build.log"
    return 2
  fi
  if "$WORK/copy$EXE" >"$WORK/run.log" 2>&1; then
    grep -q 'copy_run parity ok' "$WORK/run.log" || return 2
    return 0
  fi
  if grep -q 'forward overlap' "$WORK/run.log"; then return 1; fi
  cat "$WORK/run.log"
  return 2
}
check_copy() {
  check_tier && check_tier --release
}
check_copy || exit $?
prove_mutation 'overlapping primitive copies retain forward order' src/iyi/prelude.iyi \
  '        separate = to < from ? from - to >= bytes : to - from >= bytes' \
  '        separate = true' -- check_copy || exit 1
