#!/usr/bin/env bash
# The second half of the compile gate's mutation proofs: bench/selfhost_compile_exercise.sh, whose header says why it is two
# gates, with the proofs bench/lib/mutation.sh deals to part 2 of 2 by their labels. It builds the tool and compares every
# fixture as the first half does.
#
#   bash bench/selfhost_compile_2_exercise.sh
REPO="$(cd "$(dirname "$0")/.." && pwd)"
MUTATION_PART=2/2 exec bash "$REPO/bench/selfhost_compile_exercise.sh" "$@"
