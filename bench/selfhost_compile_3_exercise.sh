#!/usr/bin/env bash
export MUTATION_SKIP=1 # THROWAWAY
# The last third of the compile gate's mutation proofs: bench/selfhost_compile_exercise.sh, whose header says why it is three
# gates, with the proofs bench/lib/mutation.sh deals to part 3 of 3 by their labels. It builds the tool and compares every
# fixture as the first part does.
#
#   bash bench/selfhost_compile_3_exercise.sh
REPO="$(cd "$(dirname "$0")/.." && pwd)"
MUTATION_PART=3/3 exec bash "$REPO/bench/selfhost_compile_exercise.sh" "$@"
