#!/usr/bin/env bash
export MUTATION_MATCH="$(cat "$(dirname "$0")/selfhost_compile_2.match")" # THROWAWAY
# The second third of the compile gate's mutation proofs: bench/selfhost_compile_exercise.sh, whose header says why it is three
# gates, with the proofs bench/lib/mutation.sh deals to part 2 of 3 by their labels. It builds the tool and compares every
# fixture as the first part does.
#
#   bash bench/selfhost_compile_2_exercise.sh
REPO="$(cd "$(dirname "$0")/.." && pwd)"
MUTATION_PART=1/1 exec bash "$REPO/bench/selfhost_compile_exercise.sh" "$@"
