#!/usr/bin/env bash
# The refusal table of the typed-pipeline gate (section 6 of bench/lib/selfhost_pipeline.sh): the tool is built from
# source and builds each root once more with --keep-going, and its counts are held to src/compiler/PIPELINE.md and to
# bench/selfhost_pipeline_table.floor. The three parts that hold the mutation proofs, bench/selfhost_pipeline_1_exercise.sh,
# _2_ and _3_, leave this section out (PIPELINE_TABLE=skip), so it is made once between the four. Why: the header of
# bench/lib/selfhost_pipeline.sh.
#
#   bash bench/selfhost_pipeline_table_exercise.sh
REPO="$(cd "$(dirname "$0")/.." && pwd)"
PIPELINE_TABLE=only exec bash "$REPO/bench/lib/selfhost_pipeline.sh" "$@"
