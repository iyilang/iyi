#!/usr/bin/env bash
# Part 2 of 5 of the typed-pipeline gate: bench/lib/selfhost_pipeline.sh with the mutation proofs that part 2 of 5
# holds (bench/lib/mutation.sh deals each proof to a part by its label), and without section 6's refusal table, which
# bench/selfhost_pipeline_table_exercise.sh makes. The other parts are bench/selfhost_pipeline_1_exercise.sh to _5_. Each
# builds the tool and compares every fixture, so each is a whole gate on its own fixtures; between them they make every
# proof once. Why it is 6 gates: the header of bench/lib/selfhost_pipeline.sh.
#
#   bash bench/selfhost_pipeline_2_exercise.sh
REPO="$(cd "$(dirname "$0")/.." && pwd)"
PIPELINE_TABLE=skip MUTATION_PART=2/5 exec bash "$REPO/bench/lib/selfhost_pipeline.sh" "$@"
