#!/usr/bin/env bash
# heap22's compiler side (S3), driven: bench/heap_codegen.iyi built with
# partitions, the verifier and the chaos scheduler, plain and optimised,
# every check passing and the verifier silent; the pin notes in the
# build's output; then one broken copy of the compiler per mechanism, each
# turned off by `IYI_SPAWN_BROKEN` at build time, and each caught twice:
# by the verifier, and by the check of its mechanism.
#
#   bash bench/heap_codegen.sh
#
# Needs `make` first. `FLAGS` replaces the build flags (default
# `-Dheap_partitions -Dheap_verify -Diyi_chaos`); `FLAGS=` runs the
# flag-off control alone, every check passing and no copy built. Every run
# has a fixed chaos seed (`SEED`, default 1) and `IYI_HEAP_STRESS=1`, as
# bench/heap_verify.sh's do. Exits non-zero if any step fails.
#
# A copy is caught when every one of `RUNS` (default 2) runs with
# `HEAP22_PRINT_ONLY=1` - the program's failed checks print their `FAIL:`
# line and the run goes on - exits 86 with the same `iyi: heap_verify:`
# report: its partition, what the slot named, the holder's and the
# target's type, size and field, with addresses masked; the count of
# checks run before it (which bench/heap_verify.sh's comparison leaves
# out too), which the pool's threads move by one or two run to run, and
# the holder's own holders, which a search of what is still live finds
# or not, are masked and left out; when that report is the verifier's
# check the copy names, its local collection's (`local`) or its unit's
# death's (`death`) - the plain `classvar-publish` copy once fell through
# its local collection to the death's, a backstop whose word changed run
# to run (#223); and when the run without it stops at its check's
# `FAIL:` line, read before any collection. A copy whose loss no
# verifier sees is listed apart (`OWN_ONLY`), with why, and caught by its
# `FAIL:` line alone.
# Every copy is caught built `--release` as well: what a check keeps live
# across a park is the optimiser's to keep or drop, and optimised copies
# once went unseen (`holes`) or named another word run to run
# (`new-shared`).
#
# Each copy's report is pinned to one check's sentence (`sentence`, and the word
# caught_both gives each copy): `c1` and `new-shared` at their unit's death,
# every other copy at its partition's local collection. `collect_here` in
# heap_codegen.iyi is a macro since cc7ba9a88, so each copy's local collection
# scrubs in the caller's frame; the words, and why c1 and born_shared read at
# their deaths, are in heap_codegen.iyi's header. A difference between two runs
# prints both runs' report lines.
#
# `new-shared` alone takes either check (`death|local`), and its runs need not
# agree. Its own report is the new unit's waiter, held by that unit's fiber at
# the unit's death. Some runs report the new unit's object instead, in the
# partition of the unit that made it: at the maker's death or at a local
# collection of the maker's, held from the shared heap by the new unit's fiber
# or by its worker's scheduler state. Each is the copy, caught, and one such
# run beside a usual one made the row read "missed": on GitHub's 3-core
# macos-15 (iyilang/iyi job 141511022801, the local collection's); on Darwin
# arm64, 18 cores, 9517075d4, seed 1, they were 8 runs of 4,000 plain (3 the
# local collection's) and 10 of 2,500 `--release`. A run that differs from the
# first is named in the row, and both reports are printed above the table.
# Every other copy keeps one check and one word: a `local` copy reported at
# its unit's death is #223's fall-through, and still a miss.

set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
IYI="${IYI:-$REPO/bin/iyi}"
WORK="$(mktemp -d)"
FLAGS="${FLAGS--Dheap_partitions -Dheap_verify -Diyi_chaos}"
case "$FLAGS" in
  *heap_partitions*) . "$REPO/bench/lib/removed.sh"; not_asked "a heap in partitions" -Dheap_partitions && exit 0 ;;
esac
SEED="${SEED:-1}"
RUNS="${RUNS:-2}"
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    REPO="$(cygpath -m "$REPO")"
    WORK="$(cygpath -m "$WORK")"
    ;;
esac
trap 'rm -rf "$WORK"' EXIT

# The copies whose loss the verifier cannot see, and why: none. A
# function, not an associative array, for macOS's bash 3.2.
own_only() { # copy
  case "$1" in
    *) echo "" ;;
  esac
}

status=0

build() { # name compiler-env extra-flags
  local name="$1" compiler_env="$2" extra="$3"
  # shellcheck disable=SC2086
  env "$compiler_env" "$IYI" build $FLAGS $extra -o "$WORK/$name" "$REPO/bench/heap_codegen.iyi" \
    >"$WORK/$name.build.log" 2>&1
}

verified() { # program tag print-only args...
  local program="$1" tag="$2" print="$3"
  shift 3
  env IYI_CHAOS="$SEED" IYI_HEAP_STRESS=1 ${print:+HEAP22_PRINT_ONLY=1} \
    timeout 300 "$WORK/$program" "$@" >"$WORK/$tag.out" 2>"$WORK/$tag.err"
  echo $? >"$WORK/$tag.code"
}

run_case() { # label name extra-flags
  local label="$1" name="$2" extra="$3"
  if ! build "$name" IYI_SPAWN_BROKEN= "$extra"; then
    echo "$label: build failed"
    sed -n '1,12p' "$WORK/$name.build.log"
    status=1
    return
  fi
  verified "$name" "$name" ""
  local code
  code="$(cat "$WORK/$name.code")"
  sed 's/^/  /' "$WORK/$name.out"
  if [ "$code" -ne 0 ] || grep -q "^iyi: heap_verify: " "$WORK/$name.err"; then
    echo "$label: exit $code"
    sed -n '1,8p' "$WORK/$name.err" | sed 's/^/  /'
    status=1
  fi
}

echo "== the compiler's mechanisms, plain ($FLAGS, IYI_CHAOS=$SEED IYI_HEAP_STRESS=1)"
run_case "plain" plain ""
echo "== the compiler's mechanisms, optimised"
run_case "release" release "--release"

case "$FLAGS" in
  *heap_partitions*) ;;
  *)
    if grep -qE "runs in the shared heap|to the shared heap for good" "$WORK/plain.build.log"; then
      echo "flag-off: a pin note was printed without partitions"
      status=1
    fi
    echo
    [ "$status" -eq 0 ] && echo "heap_codegen: the flag-off control holds."
    exit "$status"
    ;;
esac

echo
echo "== the pin notes"
# The spawn reaching `Pool` is pinned, and says so; the one reaching only
# `LentPool` is not.
pins="$(grep -c "this spawn runs in the shared heap because it captures \`pool\`" "$WORK/plain.build.log")"
lent="$(grep -c "captures \`lent\`" "$WORK/plain.build.log")"
if [ "$pins" -ge 1 ] && [ "$lent" -eq 0 ]; then
  echo "  the spawn capturing \`pool\` is noted pinned; the one capturing \`lent\` is not"
else
  echo "  pin notes: $pins for \`pool\` (want 1+), $lent for \`lent\` (want 0)"
  sed -n '1,20p' "$WORK/plain.build.log"
  status=1
fi
# The blocks handed to the router's `@[Share]` defs: each call is noted,
# and so is each `SharedProc.of` that wraps them; the spawns that call the
# `SharedProc`s are not pinned themselves (the `SharedProc` pins them at
# the call). The `spawn(in: u)` block pins its unit, and says so.
noted() { # text
  grep -qF "$1" "$WORK/plain.build.log"
}
for want in \
  "\`Router.direct\` keeps this block for other units, and the crossing that runs it runs in the shared heap because it captures \`pool\`" \
  "\`Router.through\` keeps this block for other units, and the crossing that runs it runs in the shared heap because it names \`ROUTED_POOL\`" \
  "SharedProc.of runs its block in the shared heap because it runs the block at heap_codegen.iyi:" \
  "SharedProc.of runs its block in the shared heap because it reaches \`ROUTED_POOL\` through \`the block at heap_codegen.iyi:" \
  "this spawn pins the unit it runs in, \`u\`, to the shared heap for good, because it captures \`pool\`"; do
  if noted "$want"; then
    echo "  noted: $(echo "$want" | cut -c1-110)"
  else
    echo "  missing pin note: $want"
    status=1
  fi
done
spawns="$(grep -c "this spawn runs in the shared heap because" "$WORK/plain.build.log")"
if [ "$spawns" -ne 1 ]; then
  echo "  $spawns spawns noted pinned, want 1 (pin's): the router's callers must be pinned by their SharedProc, not by the compiler"
  grep "this spawn runs in the shared heap because" "$WORK/plain.build.log" | sed 's/^/    /'
  status=1
fi

TABLE="$WORK/table.md"
: >"$TABLE"

# The sentence of the verifier's check named `local` or `death`.
sentence() { # check
  case "$1" in
    local) echo "a slot names a LOCAL chunk its local mark left unmarked, about to be freed" ;;
    death) echo "at its unit's death, a slot names one of its LOCAL chunks, about to be freed" ;;
  esac
}

# The copy's verifier runs: each exits 86 with a report at the check
# *word* names, the same in every run once addresses and the count of
# checks are masked and the holder's own holders (`held by`, found by a
# search of whatever is still live) left out. Two checks joined by `|`
# take a run at either, and the runs of such a copy need not agree: a run
# whose report is not the first run's is named in the row, and both are
# kept, whole, in `$program.other` for the log. Prints the first run's
# report, its first line and what it found, or nothing when a run missed.
verifier_caught() { # program check word
  local program="$1" check="$2" word="$3" k=1 first="" others="" report line code one known
  local span='/^iyi: heap_verify: partition [0-9]*, /,/^iyi: heap_verify: aborting/p'
  : >"$WORK/$program.other"
  while [ "$k" -le "$RUNS" ]; do
    verified "$program" "$program.v$k" 1 "$check"
    code="$(cat "$WORK/$program.v$k.code")"
    report="$(sed -n "$span" "$WORK/$program.v$k.err" |
      sed -E '/^    held by /d; /^    field \+[0-9]+$/d; s/0x[0-9a-f]{6,}/0x…/g; s/, check [0-9]+$/, check …/')"
    if [ "$code" != 86 ] || [ -z "$report" ]; then
      echo "run $k: exit $code, $( [ -n "$report" ] && echo "report" || echo "no report")" >"$WORK/$program.missed"
      return
    fi
    line="$(echo "$report" | sed -n 2p | sed 's/^ *//')"
    known=""
    for one in ${word//|/ }; do
      [ "$line" = "$(sentence "$one")" ] && known="$one"
    done
    if [ -z "$known" ]; then
      echo "run $k reported another check: $line, not the ${word//|/ or the } check's" >"$WORK/$program.missed"
      return
    fi
    if [ -z "$first" ]; then
      first="$report"
    elif [ "$report" != "$first" ]; then
      if [ "$known" = "$word" ]; then
        echo "run $k reported another word: $(echo "$report" | sed -n '2,5p' | tr -s ' ' | tr '\n' ' ')(run 1: $(echo "$first" | sed -n '2,5p' | tr -s ' ' | tr '\n' ' '))" >"$WORK/$program.missed"
        return
      fi
      [ -n "$others" ] || {
        echo "run 1:"
        sed -n "$span" "$WORK/$program.v1.err"
      } >>"$WORK/$program.other"
      {
        echo "run $k:"
        sed -n "$span" "$WORK/$program.v$k.err"
      } >>"$WORK/$program.other"
      others="$others${others:+, }$k"
    fi
    k=$((k + 1))
  done
  line="$(echo "$first" | sed -n 1p)"
  echo "$line -$(echo "$first" | sed -n 2p | tr -s ' ')${others:+ (another report in run $others, above the table)}"
}

prove_caught() { # label copy check word [release]
  local label="$1" copy="$2" check="$3" word="$4" extra="" program="broken-$2"
  if [ "${5:-}" = release ]; then
    extra="--release"
    program="broken-$copy-release"
  fi
  if ! build "$program" "IYI_SPAWN_BROKEN=$copy" "$extra"; then
    echo "  $label: the build did not finish"
    sed -n '1,12p' "$WORK/$program.build.log"
    printf '| %s (`%s`) | **the build did not finish** | |\n' "$label" "$copy" >>"$TABLE"
    status=1
    return
  fi
  # The program's own check, read before any collection.
  verified "$program" "$program.own" "" "$check"
  local code own
  code="$(cat "$WORK/$program.own.code")"
  own="$(grep -m1 "^FAIL: " "$WORK/$program.own.out" | sed 's/^FAIL: //')"
  if [ "$code" -eq 0 ] || [ -z "$own" ]; then
    echo "  $label: the check '$check' did not fail (exit $code)"
    own="**missed** (exit $code)"
    status=1
  fi
  local verifier reason
  verifier="$(verifier_caught "$program" "$check" "$word")"
  if [ -s "$WORK/$program.other" ]; then
    echo "  $label: the verifier's reports differ between runs:"
    sed 's/^/    /' "$WORK/$program.other"
  fi
  reason="$(own_only "$copy")"
  if [ -n "$reason" ]; then
    if [ -n "$verifier" ]; then
      echo "  $label: listed as own check only, but the verifier caught it: drop it from own_only"
      status=1
    fi
    verifier="own check only: $reason"
  elif [ -z "$verifier" ]; then
    echo "  $label: the verifier missed it ($(cat "$WORK/$program.missed"))"
    sed -n '1,6p' "$WORK/$program.v1.out" | sed 's/^/    /'
    verifier="**missed** ($(cat "$WORK/$program.missed"))"
    status=1
  fi
  printf '| %s (`%s`) | %s | %s |\n' "$label" "$copy" "$verifier" "$own" >>"$TABLE"
}

# Each copy built plain, then `--release`, each caught at the verifier's
# check *word* names (`sentence`): c1's and born_shared's words are read
# at their units' deaths, as heap_codegen.iyi says why; every other
# check's at its unit's `collect_here`. born_shared's copy alone takes
# either check, and reports that differ run to run (the header says why).
caught_both() { # label copy check word
  prove_caught "$1" "$2" "$3" "$4"
  prove_caught "$1, built \`--release\`" "$2" "$3" "$4" release
}

echo
echo "== each mechanism turned off in the compiler, caught"
caught_both "C1 typed crossing context" c1 c1 death
caught_both "class-variable store publish" classvar-publish classvar local
caught_both "trusted types born shared" new-shared born_shared "death|local"
caught_both "pin (forced off)" pin pin local
caught_both "pin through a @[Share] def's block (SharedProc.of binds no block)" handed handed local
caught_both "pin through a block handed to a helper (not followed)" forwarded handed local
caught_both "pin of a spawn(in: u) task (pinned: not passed)" pin-in pin_in local
caught_both "union holes written as zero" holes holes local

echo
echo "Seed $SEED (IYI_CHAOS), IYI_HEAP_STRESS=1, $RUNS verifier runs each with HEAP22_PRINT_ONLY=1."
echo
echo "| copy | caught by the verifier (exit 86) | the program's own check (FAIL, before any collection) |"
echo "|---|---|---|"
cat "$TABLE"

echo
[ "$status" -eq 0 ] && echo "heap_codegen: every mechanism holds, and every copy is caught."
exit "$status"
