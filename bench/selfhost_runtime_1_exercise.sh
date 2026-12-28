#!/usr/bin/env bash
# The gates of the mark beside the program and of the threads, with programs the self-hosted compiler builds --release
# (bench/lib/selfhost_runtime.sh says how); selfhost_runtime_2_exercise.sh has the heap's and the tasks', _3 the tasks across cores.
#
#   bash bench/selfhost_runtime_1_exercise.sh
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/selfhost_runtime.sh"
runtime_setup
runtime_gate concurrent_mark
runtime_gate parallel_mark
runtime_gate mark_exercise
if [ "$HOST_OS" = windows ]; then # in two halves, as CI runs it there
  runtime_gate thread_exercise but-again
  runtime_gate thread_exercise again
else
  runtime_gate thread_exercise
fi

echo "== a broken copy of the compiler"
# The moves are forced under a held mark, as concurrent_mark.sh forces them, by its own change to the runtime.
eval "$(sed -n '/^hold_moves() {$/,/^}$/p' "$REPO/bench/concurrent_mark.sh")"
mkdir -p "$WORK/held/iyi" && cp "$REPO"/src/iyi/*.iyi "$WORK/held/iyi/" || exit 1
hold_moves "$REPO/src/iyi/prelude.iyi" "$WORK/held/iyi/prelude.iyi"
RUNTIME="$WORK/held" prove_mutation "a reference is stored without its barrier" "$REPO/src/compiler/lower/cast.iyi" \
  'value) if low.module.target.architecture == "wasm32"' 'value) if low.module.target.architecture != "wasm32"' \
  -- program_fails concurrent_mark "FAIL: round [0-9]+: .*the barrier lost it" -Dmove_force || status=1
runtime_verdict
