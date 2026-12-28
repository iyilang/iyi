#!/usr/bin/env bash
# The gates of the heap, the roots, the trigger and the tasks, with programs the self-hosted compiler builds --release
# (bench/lib/selfhost_runtime.sh says how); selfhost_runtime_1_exercise.sh has the mark's and the threads'.
#
#   bash bench/selfhost_runtime_2_exercise.sh
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/selfhost_runtime.sh"
runtime_setup
runtime_gate runtime_exercise
runtime_gate concurrency_exercise
runtime_gate reuse_integrity
runtime_gate root_exercise
runtime_gate arena_exercise
runtime_gate sweep_exercise
runtime_gate collect_trigger

echo "== a broken copy of the compiler"
prove_mutation "an object's reference is told at another place" "$REPO/src/compiler/lower/gc_table.iyi" \
  '  offsets.each { |offset| words << offset }' '  offsets.each { |offset| words << 0_i64 }' \
  -- program_fails mark_exercise "iyi: panic: typed child: 0x[0-9a-f]+ should be black" || status=1
runtime_verdict
