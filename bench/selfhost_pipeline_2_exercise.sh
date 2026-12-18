#!/usr/bin/env bash
# Part 2 of 2 of the typed-pipeline gate: bench/lib/selfhost_pipeline.sh with the mutation proofs that part 2 of 2
# holds (bench/lib/mutation.sh deals each proof to a part by its label). The other part is
# bench/selfhost_pipeline_1_exercise.sh. Both build the tool and compare every fixture, so each is a whole gate on its
# own fixtures; between them they make every proof once. Why it is two: the header of bench/lib/selfhost_pipeline.sh.
#
#   bash bench/selfhost_pipeline_2_exercise.sh
REPO="$(cd "$(dirname "$0")/.." && pwd)"
MUTATION_PART=2/2 exec bash "$REPO/bench/lib/selfhost_pipeline.sh" "$@"
