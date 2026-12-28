#!/usr/bin/env bash
# The gate of the tasks across cores, with programs the self-hosted compiler builds --release (bench/lib/selfhost_runtime.sh says
# how). The broken copies are the runtime's, which parallel_exercise.sh makes.
#
#   bash bench/selfhost_runtime_3_exercise.sh
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/selfhost_runtime.sh"
cores="$(nproc 2>/dev/null || sysctl -n hw.ncpu)"
if [ "$cores" -ge 4 ]; then
  runtime_setup
  runtime_gate parallel_exercise
  runtime_verdict
else
  echo "== bench/parallel_exercise.sh: not asked: it needs four cores, and this host has $cores"
fi
