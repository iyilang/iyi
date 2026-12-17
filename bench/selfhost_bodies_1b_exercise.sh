#!/usr/bin/env bash
# Part 2 of 2 of the body-typing gate's first half: bench/lib/selfhost_bodies_1.sh with the mutation proofs that part
# 2 of 2 holds (bench/lib/mutation.sh deals each proof to a part by its label). The other is
# bench/selfhost_bodies_1a_exercise.sh. Both check every fixture against its floor, so each is a whole gate on
# its fixtures; between them they make every proof once.
#
#   bash bench/selfhost_bodies_1b_exercise.sh
REPO="$(cd "$(dirname "$0")/.." && pwd)"
MUTATION_PART=2/2 exec bash "$REPO/bench/lib/selfhost_bodies_1.sh" "$@"
