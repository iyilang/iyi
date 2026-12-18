#!/usr/bin/env bash
# Part 1 of 2 of the body-typing gate's third part: bench/lib/selfhost_bodies_3.sh with the mutation proofs that part
# 1 of 2 holds (bench/lib/mutation.sh deals each proof to a part by its label). The other is
# bench/selfhost_bodies_3b_exercise.sh. Between them they make every proof once.
#
#   bash bench/selfhost_bodies_3a_exercise.sh
REPO="$(cd "$(dirname "$0")/.." && pwd)"
MUTATION_PART=1/2 exec bash "$REPO/bench/lib/selfhost_bodies_3.sh" "$@"
