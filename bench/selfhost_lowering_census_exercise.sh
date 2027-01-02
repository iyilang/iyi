#!/usr/bin/env bash
# Exercise strict and census-only lowering of a reached worker pool. Preemption checks are ported, so a reached
# pool is no longer a refusal: outside the iyi prelude (preempt_pool) it checks nothing, and under it (preempt_group,
# a pooled spawn whose loop checks) it lowers, links and runs to the hosted answer. Both modes must agree: each
# reaches the link, and the census records no refusal site.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
REPO_NATIVE="$(native_path "$REPO")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
WORK="$(mktemp -d)"
WORK_NATIVE="$(native_path "$WORK")" || exit 1
trap 'rm -rf "$WORK"' EXIT
"$REPO/bench/lib/hosted" build -o "$WORK_NATIVE/stage1$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" >"$WORK/build.log" 2>&1 || { cat "$WORK/build.log"; exit 1; }
if [ "$HOST_OS" = darwin ]; then
  codesign -v --strict "$WORK/stage1$EXE" || exit 1
else
  host_limited 'lowering census: Darwin codesign verification of the hosted-built driver requires macOS'
fi
for name in preempt_pool preempt_group; do
  prelude=()
  [ "$name" = preempt_group ] && prelude=(--prelude)
  fixture="$REPO_NATIVE/bench/fixtures/$name.iyi"
  "$WORK/stage1$EXE" "$fixture" -o "$WORK_NATIVE/$name.strict" --pipeline typed ${prelude[@]+"${prelude[@]}"} --probe-phase >"$WORK/$name.strict.log" 2>&1 ||
    { echo "FAIL: $name: strict lowering failed"; cat "$WORK/$name.strict.log"; exit 1; }
  grep -Fxq 'reached: link' "$WORK/$name.strict.log" || { echo "FAIL: $name: strict lowering did not reach the link"; cat "$WORK/$name.strict.log"; exit 1; }
  [ -e "$WORK/$name.strict" ] || { echo "FAIL: $name: no executable"; exit 1; }
  "$WORK/stage1$EXE" "$fixture" -o "$WORK_NATIVE/$name.census" --pipeline typed ${prelude[@]+"${prelude[@]}"} --probe-phase --keep-going >"$WORK/$name.census.log" 2>&1 ||
    { echo "FAIL: $name: the census failed"; cat "$WORK/$name.census.log"; exit 1; }
  grep -Eq "^table: $name defs-lowered-clean=[1-9][0-9]* defs-probed=[1-9][0-9]* lowering-refusal-sites=0\$" "$WORK/$name.census.log" ||
    { echo "FAIL: $name: the census records a refusal"; cat "$WORK/$name.census.log"; exit 1; }
  if grep -Fq 'lower: fail:' "$WORK/$name.census.log"; then echo "FAIL: $name: the census refused"; exit 1; fi
done
# The strict driver's default target is aarch64-apple-darwin; the pooled group runs where that is the host.
if [ "$HOST_ID" = darwin-arm64 ]; then
  # Stock macOS has no `timeout`; use it where coreutils gives one.
  limit=()
  command -v timeout > /dev/null 2>&1 && limit=(timeout 30)
  out="$(${limit[@]+"${limit[@]}"} "$WORK/preempt_group.strict")" || { echo "FAIL: preempt_group exited $?"; exit 1; }
  [ "$out" = 45 ] || { echo "FAIL: preempt_group printed '$out', hosted prints 45"; exit 1; }
else
  host_limited 'lowering census: running the pooled group needs a darwin arm64 host'
fi
echo 'PASS: a reached pool lowers and links, strict and census alike, and the census records no site'
