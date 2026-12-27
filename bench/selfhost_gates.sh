#!/usr/bin/env bash
# Runs every self-host and native compiler component gate and prints one verdict
# line per gate. Several gates mutate sources and rebuild the compiler, so two
# gates never run in one checkout at a time. One after another in this checkout
# is the default. SELFHOST_LANES=N runs a run's gates N at a time: lane 1 in
# this checkout and every other lane in a checkout of its own, a git worktree
# of the same commit with this one's built compiler copied in, and with its
# own compiler cache, where the daemon's socket lives. The worktree's sources
# take the time of this checkout's newest source, so make finds the copy as
# fresh there as it is here. The gates are dealt to the lanes as they are to
# the shards, heaviest first into the lightest lane.
# A gate uses one core: on a Mac selfhost_semantic_types_exercise took 271 s of
# wall time and 252 s of CPU, and selfhost_lower_closure_exercise 380 s and
# 402 s.
# With lanes, the gates of one moment fit SELFHOST_LANE_MEMORY_MB by
# bench/selfhost_gates.memory, each gate's largest process: a gate that would
# not fit beside its shard's largest goes to lane 1 with it.
#
#   bash bench/selfhost_gates.sh               # every gate, in one run
#   bash bench/selfhost_gates.sh --shard 2/4   # the second of four shards
#   bash bench/selfhost_gates.sh --list        # the deal into fifteen shards; runs none
#   bash bench/selfhost_gates.sh --list 3      # the deal into three
#   SELFHOST_LANES=2 bash bench/selfhost_gates.sh --shard 2/15   # two gates at a time
#   SELFHOST_LANES=2 bash bench/selfhost_gates.sh --list        # and each shard's lanes
#
# The other lanes' worktrees go under SELFHOST_LANE_ROOT (default: the temporary
# directory) and are removed when the lanes end. SELFHOST_LANE_MEMORY_MB is the
# limit (12500 unless set, 0 for none). SELFHOST_GATE_PEAKS=1 prints each gate's
# largest process as the run ends, which is how bench/selfhost_gates.memory's
# rows are measured.
#
# CI runs one job per shard on each host, so no job holds every gate. The deal is
# by weight, heaviest first, with ties settled by name and shard number, after the
# few gates that need nearly all the memory: each gate goes to the shard whose
# longest lane is the shortest with the gate in it, where the lanes are what two
# gates at a time take within DEFAULT_LANE_MEMORY.
# By total weight alone one Windows shard of eight held six gates that cannot run
# beside a large one, 100 minutes one after another while its other lane was done
# in 8 (run 46396609552 of jwaldrip/iyi). Spreading those gates first and the rest
# by total weight did not see a lane either: once bench/selfhost_gates.memory had
# the peaks of 2026-12-23, when most gates build a 4.4 GB tool, it put
# native_selfcompile_exercise in one lane with 100 minutes of other gates.
# The weights are in bench/selfhost_gates.weights, with where each number came from.
# A weight is the gate's largest share of any host's shard limit, in Linux seconds:
# one deal serves three hosts, and a gate's cost differs by host.
# A gate with no weight is dealt at DEFAULT_WEIGHT and printed as unweighted, so a
# run measures it. A weight for a gate that does not exist is ignored.
#
# Each gate's full output goes to a log under $SELFHOST_GATE_LOGS (default: a fresh
# temporary directory), is printed after the gate ends, and is retained by CI.
# Exit status is 0 only when every gate it runs exits 0, or fails on a host that
# bench/selfhost_gates.known lists it for (an exact list: a listed gate that passes
# fails the run until its row is removed).
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
WEIGHTS="$REPO/bench/selfhost_gates.weights"
MEMORY="$REPO/bench/selfhost_gates.memory"
DEFAULT_SHARDS=15
DEFAULT_WEIGHT=300
RUNNER_STARTED=$SECONDS

mode=all
shard=0
shards=0
if [ "$#" -gt 0 ]; then
  case "$1" in
    --shard)
      if [ "$#" -ne 2 ]; then
        echo "bench/selfhost_gates.sh: --shard takes one K/N, such as --shard 2/4" >&2
        exit 2
      fi
      case "$2" in
        */*) shard="${2%%/*}"; shards="${2#*/}" ;;
        *) echo "bench/selfhost_gates.sh: --shard $2: want K/N, such as 2/4" >&2; exit 2 ;;
      esac
      case "$shard" in "" | *[!0-9]*) echo "bench/selfhost_gates.sh: --shard $2: K is not a number" >&2; exit 2 ;; esac
      case "$shards" in "" | *[!0-9]*) echo "bench/selfhost_gates.sh: --shard $2: N is not a number" >&2; exit 2 ;; esac
      if [ "$shards" -lt 1 ] || [ "$shard" -lt 1 ] || [ "$shard" -gt "$shards" ]; then
        echo "bench/selfhost_gates.sh: --shard $2: shard $shard is not in 1 to $shards" >&2
        exit 2
      fi
      mode=shard ;;
    --list)
      if [ "$#" -gt 2 ]; then
        echo "bench/selfhost_gates.sh: --list takes at most one number, the shard count N" >&2
        exit 2
      fi
      shards="${2:-$DEFAULT_SHARDS}"
      case "$shards" in "" | *[!0-9]*) echo "bench/selfhost_gates.sh: --list $shards: N is not a number" >&2; exit 2 ;; esac
      if [ "$shards" -lt 1 ]; then
        echo "bench/selfhost_gates.sh: --list $shards: N is at least 1" >&2
        exit 2
      fi
      mode=list ;;
    *)
      echo "bench/selfhost_gates.sh: unknown argument '$1' (usage: bash bench/selfhost_gates.sh [--shard K/N | --list [N]])" >&2
      exit 2 ;;
  esac
fi

LANES="${SELFHOST_LANES:-1}"
case "$LANES" in
  "" | *[!0-9]*) echo "bench/selfhost_gates.sh: SELFHOST_LANES=$LANES: want a whole number, 1 or more" >&2; exit 2 ;;
esac
LANES=$((10#$LANES))
if [ "$LANES" -lt 1 ]; then
  echo "bench/selfhost_gates.sh: SELFHOST_LANES=$LANES: want a whole number, 1 or more" >&2
  exit 2
fi
# What the gates of one moment may hold together, in MB by
# bench/selfhost_gates.memory. 0 is no limit. The shards are dealt by the
# default whatever SELFHOST_LANE_MEMORY_MB says, so that every step of a job
# and every host sees one deal.
DEFAULT_LANE_MEMORY=12500
# The gates at a time the shards are dealt for: what the Linux and Windows jobs run. A fixed number, as the limit above is,
# so that a job with other lanes (darwin has one) sees the same deal.
DEAL_LANES=2
LANE_MEMORY="${SELFHOST_LANE_MEMORY_MB:-$DEFAULT_LANE_MEMORY}"
case "$LANE_MEMORY" in
  "" | *[!0-9]*) echo "bench/selfhost_gates.sh: SELFHOST_LANE_MEMORY_MB=$LANE_MEMORY: want a whole number of MB, or 0 for no limit" >&2; exit 2 ;;
esac
LANE_MEMORY=$((10#$LANE_MEMORY))

gates=()
for gate in "$REPO"/bench/selfhost_*_exercise.sh; do
  [ -f "$gate" ] && gates+=("$gate")
done
for gate in "$REPO"/bench/native_*_exercise.sh; do
  [ -f "$gate" ] && gates+=("$gate")
done
# THROWAWAY: this run deals only the gates landing 2 changed and no runner has seen.
only=" native_code_cache native_parallel native_ir native_alloc_check native_release_diff native_opt native_opt_pipeline native_first_light native_stack_root native_regalloc native_isel_fold native_mir_clean native_encode native_flow native_amd64_codegen native_x86_64 native_link selfhost_parse_ahead selfhost_tools selfhost_stage_one selfhost_error_text selfhost_semantic selfhost_lower_core_1 selfhost_bodies_1a selfhost_bodies_1b selfhost_bodies_2 selfhost_bodies_3a selfhost_bodies_3b selfhost_bodies_4 selfhost_compile selfhost_compile_2 selfhost_compile_3 selfhost_pipeline_1 selfhost_pipeline_2 selfhost_pipeline_3 selfhost_pipeline_4 selfhost_pipeline_5 selfhost_pipeline_6 "
kept=(); for gate in "${gates[@]}"; do case "$only" in *" $(basename "$gate" _exercise.sh) "*) kept+=("$gate") ;; esac; done; gates=("${kept[@]}")
if [ "${#gates[@]}" -eq 0 ]; then
  echo "== 0. no compiler component gates found"
  echo "SOME SELFHOST GATES FAILED"
  exit 1
fi

# place(list, count, lanes, limit), in awk: lays the gates list[1..count] over the lanes of one shard, sets lane[gate] and
# load[lane], and returns the seconds of the longest lane. The one rule the shards and the lanes are both dealt by. A gate
# goes to lane 1 when the largest gate of these and one of its own size in every other lane are over the limit together
# (0: no limit). So whichever gates meet, what the lanes hold at one moment is within that. Those gates are placed first,
# and then every other gate goes to the lightest lane so far, lane 1 with what it must hold counted.
PLACE='
  function place(list, count, lanes, limit,    i, k, g, best, most) {
    split("", load); most = 0
    for (i = 1; i <= count; i++) if (peak[list[i]] > most) most = peak[list[i]]
    for (i = 1; i <= count; i++) {
      g = list[i]
      lane[g] = limit != 0 && most + (lanes - 1) * peak[g] > limit
      if (lane[g]) load[1] += sec[g]
    }
    most = load[1] + 0
    for (i = 1; i <= count; i++) if (!lane[list[i]]) {
      g = list[i]; best = 1
      for (k = 2; k <= lanes; k++) if (load[k] < load[best]) best = k
      lane[g] = best; load[best] += sec[g]
      if (load[best] > most) most = load[best]
    }
    return most
  }'

# "SHARD WEIGHT NAME [unweighted]" for every gate, in the order they are dealt:
# the gates that take more than two thirds of DEFAULT_LANE_MEMORY first, then
# the rest, each heaviest first and by name on a tie. The first ones leave the
# other lane next to nothing, so they are spread while the shards are empty: dealt
# by weight alone they all went to the one shard that already ran one lane.
# Each gate goes to the shard whose longest lane is the shortest with the gate
# in it, by the lanes DEAL_LANES gates at a time would take there (place,
# above), then to the one with the least weight, then to the first. A gate with
# no memory row is taken at the largest row there is. With no memory file any
# two gates may meet.
deal() {
  local table memory
  table="$(awk '$1 ~ /^(selfhost|native)_/ && $2 ~ /^[0-9]+$/ { printf "%s %s ", $1, $2 }' "$WEIGHTS")"
  memory=""
  [ -f "$MEMORY" ] && memory="$(awk '$1 ~ /^(selfhost|native)_/ && $2 ~ /^[0-9]+$/ { printf "%s %s ", $1, $2 }' "$MEMORY")"
  for gate in "${gates[@]}"; do
    basename "$gate" .sh
  done | awk -v table="$table" -v memory="$memory" -v dflt="$DEFAULT_WEIGHT" -v limit="$DEFAULT_LANE_MEMORY" '
    BEGIN {
      n = split(table, t, " "); for (i = 1; i < n; i += 2) w[t[i]] = t[i + 1]
      n = split(memory, t, " "); for (i = 1; i < n; i += 2) { mb[t[i]] = t[i + 1] + 0; if (mb[t[i]] > largest) largest = mb[t[i]] }
    }
    {
      peak = (($1 in mb) ? mb[$1] : largest) + 0
      print (3 * peak > 2 * limit ? 1 : 2), (($1 in w) ? w[$1] : dflt), $1, peak, (($1 in w) ? "" : "unweighted")
    }' |
    LC_ALL=C sort -k1,1n -k2,2nr -k3,3 |
    awk -v n="$shards" -v limit="$DEFAULT_LANE_MEMORY" -v lanes="$DEAL_LANES" "$PLACE"'
      {
        sec[NR] = $2 + 0; peak[NR] = $4 + 0
        best = 0
        for (j = 1; j <= n; j++) {
          split("", trial)
          for (i = 1; i <= held[j]; i++) trial[i] = holds[j, i]
          trial[held[j] + 1] = NR
          long = place(trial, held[j] + 1, lanes, limit)
          if (!best || long < shortest || (long == shortest && total[j] < total[best])) { best = j; shortest = long }
        }
        holds[best, ++held[best]] = NR; total[best] += sec[NR]
        print best, $2, $3 ($5 != "" ? " " $5 : "")
      }'
}

# "LANE MB NAME [unmeasured]" for each gate of the lines it is given ("SHARD
# WEIGHT NAME", heaviest first): its lane (place, above, by SELFHOST_LANE_MEMORY_MB),
# and its largest process by bench/selfhost_gates.memory, where a gate with no
# row is taken at the largest row there is.
lanes_deal() { # lanes_deal <lanes> [<limit in MB>]
  local table
  table=""
  [ -f "$MEMORY" ] && table="$(awk '$1 ~ /^(selfhost|native)_/ && $2 ~ /^[0-9]+$/ { printf "%s %s ", $1, $2 }' "$MEMORY")"
  awk -v n="$1" -v table="$table" -v budget="${2:-$LANE_MEMORY}" "$PLACE"'
    BEGIN { m = split(table, t, " "); for (i = 1; i < m; i += 2) { mb[t[i]] = t[i + 1] + 0; if (mb[t[i]] > most) most = mb[t[i]] } }
    NF >= 3 {
      r++; sec[r] = $2 + 0; gate[r] = $3; list[r] = r
      if ($3 in mb) { peak[r] = mb[$3]; note[r] = "" } else { peak[r] = most + 0; note[r] = " unmeasured" }
    }
    END {
      place(list, r, n, budget)
      for (i = 1; i <= r; i++) printf "%d %d %s%s\n", lane[i], peak[i], gate[i], note[i]
    }'
}

# What a lane deal can hold at one moment, "A + B = T" in MB: the largest
# gate of each lane.
lanes_at_once() { # lanes_at_once <lanes>, the lane deal on stdin
  awk -v n="$1" '{ if ($2 + 0 > top[$1] + 0) top[$1] = $2 + 0 }
    END { for (k = 1; k <= n; k++) { sum += top[k]; text = text (k > 1 ? " + " : "") (top[k] + 0) } print text " = " (sum + 0) }'
}

dealt=""
if [ "$mode" != all ]; then
  [ -f "$WEIGHTS" ] || { echo "FAIL: the weights file $WEIGHTS is missing"; exit 1; }
  dealt="$(deal)"
  # A deal that does not hold every gate once is refused before anything runs: a
  # gate dropped from every shard would pass by never running.
  dealt_lines=$(printf '%s\n' "$dealt" | awk -v n="$shards" 'NF >= 3 && $1 >= 1 && $1 <= n' | wc -l | tr -d ' ')
  dealt_names=$(printf '%s\n' "$dealt" | awk 'NF >= 3 { print $3 }' | LC_ALL=C sort -u | wc -l | tr -d ' ')
  if [ "$dealt_lines" -ne "${#gates[@]}" ] || [ "$dealt_names" -ne "${#gates[@]}" ]; then
    echo "FAIL: the deal holds $dealt_lines lines and $dealt_names gates, not each of the ${#gates[@]} once"
    exit 1
  fi
fi

if [ "$mode" = list ]; then
  echo "# the self-host gates dealt into $shards shards by $(basename "$WEIGHTS") (SHARD WEIGHT NAME; a weight is the gate's largest share of a host's limit, in Linux seconds)"
  printf '%s\n' "$dealt" | LC_ALL=C sort -s -k1,1n
  k=1
  while [ "$k" -le "$shards" ]; do
    held="$(printf '%s\n' "$dealt" | awk -v k="$k" 'NF >= 3 && $1 == k')"
    # Its "SHARD WEIGHT NAME" lines, then the same names as "LANE MB NAME": the weights are read first, then added up by lane.
    longest="$(printf '%s\n%s\n' "$held" "$(printf '%s\n' "$held" | lanes_deal "$DEAL_LANES" "$DEFAULT_LANE_MEMORY")" |
      awk '$1 ~ /^[0-9]+$/ && NF >= 3 { if ($3 in w) { l[$1] += w[$3]; if (l[$1] > most) most = l[$1] } else w[$3] = $2 } END { print most + 0 }')"
    printf '%s\n' "$held" | awk -v k="$k" -v n="$shards" -v all="${#gates[@]}" -v lanes="$DEAL_LANES" -v most="$longest" '
      NF >= 3 { c++; s += $2 }
      END { printf "# shard %d of %d: %d of %d gates, %d s by the weights, %d s in the longest of %d lanes\n", k, n, c, all, s, most, lanes }'
    k=$((k + 1))
  done
  if [ "$LANES" -gt 1 ]; then
    [ -f "$MEMORY" ] || { echo "FAIL: the memory file $MEMORY is missing"; exit 1; }
    limit="$LANE_MEMORY MB"
    [ "$LANE_MEMORY" -eq 0 ] && limit="no limit"
    echo "# each shard's lanes with SELFHOST_LANES=$LANES and $limit for the gates of one moment (SHARD/LANE MB NAME; MB by $(basename "$MEMORY"))"
    k=1
    while [ "$k" -le "$shards" ]; do
      listed="$(printf '%s\n' "$dealt" | awk -v k="$k" 'NF >= 3 && $1 == k' | lanes_deal "$LANES")"
      if [ -n "$listed" ]; then
        printf '%s\n' "$listed" | awk -v k="$k" '{ printf "%d/%s\n", k, $0 }'
        echo "# shard $k of $shards: at one moment at most $(printf '%s\n' "$listed" | lanes_at_once "$LANES") MB"
      fi
      k=$((k + 1))
    done
  fi
  exit 0
fi

LOGDIR="${SELFHOST_GATE_LOGS:-$(mktemp -d)}"
mkdir -p "$LOGDIR"
cd "$REPO"
. "$REPO/bench/lib/host.sh" || exit 1
. "$REPO/bench/lib/limits.sh" || exit 1
require_test_host || exit 1
head="$(git rev-parse HEAD)" || exit 1
identity="$LOGDIR/run-${head}-${HOST_ID}-${GITHUB_RUN_ATTEMPT:-local}.txt"
{
  printf 'checked-out-head=%s\nhost=%s\n' "$head" "$HOST_ID"
  if [ -n "${SELFHOST_SOURCE_SHA:-}" ]; then
    printf 'source-head=%s\n' "$SELFHOST_SOURCE_SHA"
  fi
  printf 'run-id=%s\nrun-attempt=%s\n' "${GITHUB_RUN_ID:-local}" "${GITHUB_RUN_ATTEMPT:-local}"
} > "$identity" || exit 1
cat "$identity"
if [ "${GITHUB_ACTIONS:-}" = true ] && [ "$head" != "${GITHUB_SHA:-}" ]; then
  echo "checked-out HEAD differs from the workflow revision" >&2
  exit 1
fi


total=${#gates[@]}
mine=""
if [ "$mode" = shard ]; then
  mine=" $(printf '%s\n' "$dealt" | awk -v k="$shard" '$1 == k { printf "%s ", $3 }')"
  size=$(printf '%s\n' "$dealt" | awk -v k="$shard" '$1 == k' | wc -l | tr -d ' ')
  echo "== 1. Running shard $shard of $shards: $size of $total selfhost gates in order (logs: $LOGDIR)"
  for gate in "${gates[@]}"; do
    name="$(basename "$gate" .sh)"
    case "$mine" in *" $name "*) echo "gate: $name.sh" ;; esac
  done
  unweighted="$(printf '%s\n' "$dealt" | awk -v k="$shard" '$1 == k && $4 == "unweighted" { printf "%s ", $3 }')"
  [ -n "$unweighted" ] && echo "unweighted (dealt at $DEFAULT_WEIGHT s until a run measures them): $unweighted"
else
  echo "== 1. Running ${#gates[@]} selfhost gates in order (logs: $LOGDIR)"
  printf 'gate: %s\n' "${gates[@]##*/}"
fi

# Gates known to fail on a host: "<host> <gate> <the gap>" rows, an exact list. A listed gate that fails on its host is
# reported with its gap and does not fail the run; a listed gate that exits 0 does (remove its row then).
KNOWN="$REPO/bench/selfhost_gates.known"
known_gap() { # known_gap <gate> -> prints the gap listed for this host, or nothing
  [ -f "$KNOWN" ] || return 0
  awk -v host="$HOST_ID" -v gate="$1" '$0 !~ /^#/ && $1 == host && $2 == gate { $1 = ""; $2 = ""; sub(/^  /, ""); print; exit }' "$KNOWN"
}

status=0
failed=()
known=()
ran=0
if [ -f "$KNOWN" ]; then
  # A row's script is spelled apart from `bench/`: scripts/ci_plan.py reads a variable after `bench/` as any name there,
  # and with it this check made every bench script a file the driver runs, so a pull request that changed any of them
  # selected the self-host jobs (bench/ci_plan_exercise.py holds the plan to that).
  for name in $(awk -v host="$HOST_ID" '$0 !~ /^#/ && $1 == host { print $2 }' "$KNOWN"); do
    script="$name.sh"
    if [ ! -f "$REPO/bench/$script" ]; then
      printf 'STALE ROW: bench/selfhost_gates.known lists %s for %s, and there is no bench/%s\n' "$name" "$HOST_ID" "$script"
      status=1
    fi
  done
fi

# The gates this run holds, in the order it runs them one at a time.
names=()
for gate in "${gates[@]}"; do
  name="$(basename "$gate" .sh)"
  if [ "$mode" = shard ]; then
    case "$mine" in *" $name "*) ;; *) continue ;; esac
  fi
  names+=("$name")
done
ran=${#names[@]}
[ "$LANES" -gt "$ran" ] && [ "$ran" -gt 0 ] && LANES=$ran

# The run's verdicts and lock, removed however the run ends: a lanes refusal
# below exits before the end and left this directory in the temporary one.
# A subshell, a lane included, does not run the trap.
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT
: > "$STATE/verdicts"

# measured <command...>, in run_gate: the command, and with
# SELFHOST_GATE_PEAKS=1 its largest process recorded as it ends, the largest
# resident size among its children (bench/lib/host.sh's python reads it: KB
# on Linux, bytes on darwin). bench/selfhost_gates.memory holds what that
# measured. Where python has no resource module, as on Windows, the command
# runs unmeasured and the run says so.
PEAKS=0
if [ "${SELFHOST_GATE_PEAKS:-}" = 1 ] && [ -n "${PY:-}" ] && "$PY" -c 'import resource' > /dev/null 2>&1; then PEAKS=1; fi
measured() {
  if [ "$PEAKS" != 1 ]; then
    "$@"
    return
  fi
  "$PY" -c 'import resource, subprocess, sys
rc = subprocess.call(sys.argv[3:])
peak = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
peak //= 1024 * 1024 if sys.platform == "darwin" else 1024
open(sys.argv[1], "a").write("%s %d\n" % (sys.argv[2], peak))
sys.exit(rc)' "$STATE/peaks" "$name" "$@"
}

# gate_limit <name>: the seconds a gate may take. SELFHOST_GATE_LIMIT says it when it is set (see below). Otherwise three
# times the gate's weight (bench/selfhost_gates.weights: the largest share of any host's limit, in Linux seconds, so a gate takes
# less than its weight on every host), at least 3600, and no more than what is left of the job when SELFHOST_JOB_SECONDS
# (the seconds the job has when this runner starts) is set, less five minutes to kill the gate and print its log: a job that
# ends at its own limit loses every log, so a gate must end, by its own limit or this one, before the job does.
gate_limit() {
  local weight limit left
  # A number is every gate's limit; `name=seconds,name=seconds` is those gates', the others keeping their own.
  case "${SELFHOST_GATE_LIMIT:-}" in
    "") ;;
    *=*)
      limit="$(printf '%s' "$SELFHOST_GATE_LIMIT" | tr ',' '\n' | awk -F= -v n="$1" '$1 == n && $2 ~ /^[0-9]+$/ { print $2; exit }')"
      if [ -n "$limit" ]; then printf '%s\n' "$limit"; return; fi ;;
    *)
      printf '%s\n' "$SELFHOST_GATE_LIMIT"
      return ;;
  esac
  weight="$(awk -v n="$1" '$1 == n && $2 ~ /^[0-9]+$/ { print $2; exit }' "$WEIGHTS")"
  limit=$((3 * ${weight:-$DEFAULT_WEIGHT}))
  [ "$limit" -ge 3600 ] || limit=3600
  if [ -n "${SELFHOST_JOB_SECONDS:-}" ]; then
    left=$((SELFHOST_JOB_SECONDS - (SECONDS - RUNNER_STARTED) - 300))
    [ "$left" -ge 600 ] || left=600
    [ "$limit" -le "$left" ] || limit=$left
  fi
  printf '%s\n' "$limit"
}

# run_gate <checkout> <gate>: one gate in the checkout it is given. Its verdict
# line and its log are printed when it ends, and "<gate> <exit status>" is
# recorded. With lanes, mkdir is the lock that keeps one gate's lines together.
run_gate() {
  local tree="$1" name="$2" script gate log rc started elapsed limited limit
  # The script, named apart from `bench/` for scripts/ci_plan.py, as the known
  # list's check above. Its path in the checkout is kept in `gate`, the
  # variable the two globs at the top bind: bench/gates_reachable.py takes a
  # line that runs `$gate` for running every gate they find, and without it
  # read this driver as running none.
  script="$name.sh"
  gate="$tree/bench/$script"
  log="$LOGDIR/$name.log"
  started=$SECONDS
  # The gate runs under a limit (gate_limit, above): past it the gate's whole process tree is killed, the processes it was
  # running are listed, and the gate fails with status 124 and the log it wrote. Its output is in its log, which is printed
  # when it ends, so a gate silent for GATE_HEARTBEAT seconds (default 300) says where it is, here, as it runs
  # (bench/lib/limits.sh).
  limit="$(gate_limit "$name")"
  measured bash "$gate" > "$log" 2>&1 < /dev/null &
  rc=0
  _gl_wait "$!" "$limit" "$name" "gate" "$log" || rc=$?
  if [ "$_GL_TIMED_OUT" -eq 1 ]; then
    printf 'FAIL: gate %s did not end within %s s: killed, with its process tree\n' "$name" "$limit" >> "$log"
  fi
  elapsed=$((SECONDS - started))
  limited="$(grep -c '^host-limited:' "$log" || true)"
  if [ "$LANES" -gt 1 ]; then
    until mkdir "$STATE/printing" 2>/dev/null; do sleep 1; done
  fi
  printf '%-44s exit=%s host-limited=%s seconds=%s\n' "$name" "$rc" "$limited" "$elapsed"
  [ -n "${CI:-}" ] && printf '::group::%s (%s)\n' "$name" "$HOST_ID"
  cat "$log"
  [ -n "${CI:-}" ] && echo '::endgroup::'
  if [ -n "$(known_gap "$name")" ] && [ "$rc" -eq 0 ]; then
    echo "REMOVE THE ROW: $name is listed for $HOST_ID in bench/selfhost_gates.known and now exits 0"
  fi
  printf '%s %s\n' "$name" "$rc" >> "$STATE/verdicts"
  [ "$LANES" -gt 1 ] && rmdir "$STATE/printing"
  return 0
}

# SELFHOST_MEMORY_LOG=<seconds>: the memory available and the largest processes, printed as they are read, whatever the
# number of lanes: a runner that dies of memory leaves no log but the lines it had already sent.
memory_line() {
  local now top
  now="$(awk '/^MemAvailable:/ { a = $2 } /^MemFree:/ { f = $2 } /^SwapFree:/ { s = $2 }
    END { printf "available %d MB, swap free %d MB", (a != "" ? a : f) / 1024, s / 1024 }' /proc/meminfo)"
  top="$(ps -A -o rss= -o comm= 2> /dev/null | sort -rn | awk 'NR <= 4 { printf "%s%s %d MB", (NR > 1 ? ", " : ""), $2, $1 / 1024 }')"
  echo "memory: $(date -u +%T) $now; largest: ${top:-not known (no ps here)}"
}
memory_log_pid=""
case "${SELFHOST_MEMORY_LOG:-}" in
  "" | 0 | *[!0-9]*) ;;
  *)
    if [ -r /proc/meminfo ]; then
      # $$ is this runner's pid in the subshell too: the lines end with it, however it ends.
      (while kill -0 "$$" 2> /dev/null; do memory_line; sleep "$SELFHOST_MEMORY_LOG"; done) &
      memory_log_pid=$!
    fi ;;
esac

if [ "$ran" -gt 0 ] && [ "$LANES" -eq 1 ]; then
  for name in "${names[@]}"; do
    run_gate "$REPO" "$name"
  done
elif [ "$ran" -gt 0 ]; then
  [ -f "$WEIGHTS" ] || { echo "FAIL: the weights file $WEIGHTS is missing"; exit 1; }
  [ -f "$MEMORY" ] || { echo "FAIL: the memory file $MEMORY is missing"; exit 1; }
  weighted="$dealt"
  [ "$mode" = all ] && weighted="$(shards=1; deal)"
  lanes_dealt="$(printf '%s\n' "$weighted" | awk -v k="$shard" -v mode="$mode" 'NF >= 3 && (mode == "all" || $1 == k)' | lanes_deal "$LANES")"
  # The other lanes are git worktrees of this commit, so this checkout must be
  # at its commit: a change that is not committed would run in lane 1 alone.
  # git checks the tree out the way it did here. Copying it file by file fails
  # on Windows, where a symlink cannot be made before the file it names.
  if ! git -C "$REPO" diff --quiet HEAD --; then
    echo "FAIL: lanes: this checkout differs from its commit, and the other lanes are checked out from the commit."
    echo "  Commit the change, or run with SELFHOST_LANES=1."
    exit 1
  fi
  # They go under $SELFHOST_LANE_ROOT (default: the temporary directory), named
  # by the path with every symlink resolved. A gate compares what the compiler
  # prints for a file against the path it expects, and the compiler resolves
  # symlinks: under darwin's /var/folders, which is a symlink into /private,
  # selfhost_command_exercise failed in a second checkout on that difference.
  lane_parent="${SELFHOST_LANE_ROOT:-${TMPDIR:-/tmp}}"
  mkdir -p "$lane_parent" || { echo "FAIL: lanes: $lane_parent could not be made"; exit 1; }
  LANE_ROOT="$(mktemp -d "${lane_parent%/}/selfhost-lanes.XXXXXX")" || { echo "FAIL: lanes: no directory under $lane_parent"; exit 1; }
  LANE_ROOT="$(cd "$LANE_ROOT" && pwd -P)"
  echo "lanes: $LANES gates at a time, lane 1 in this checkout and the others in worktrees of its commit under $LANE_ROOT"
  # git gives a worktree's files the time it writes them, which is later than
  # the files built in this checkout. make in a lane then took the copied
  # compiler for stale and rebuilt it for the first gate there that runs make:
  # in run 46396609552 of jwaldrip/iyi selfhost_prelude_exercise paid that, 110
  # s where it takes 30 and a 7.8 GB process where its largest is 2.8, beside a
  # 7.1 GB gate. So a lane's sources take the time of this checkout's newest
  # source, and make decides in the lane what it would decide here, a stale
  # build included.
  newest=""
  while IFS= read -r -d '' file; do
    [ -f "$REPO/$file" ] && [ ! -L "$REPO/$file" ] || continue
    if [ -z "$newest" ] || [ "$REPO/$file" -nt "$REPO/$newest" ]; then newest="$file"; fi
  done < <(git -C "$REPO" ls-files -z)
  # lanes_gone: the other lanes' worktrees and their directory, removed, when
  # the lanes end and when one cannot be set up.
  lanes_gone() {
    local lane=2
    while [ "$lane" -le "$LANES" ]; do
      git -C "$REPO" worktree remove --force "$LANE_ROOT/$lane/repo" > /dev/null 2>&1
      lane=$((lane + 1))
    done
    git -C "$REPO" worktree prune > /dev/null 2>&1
    rm -rf "$LANE_ROOT" 2> /dev/null || true
  }
  k=2
  while [ "$k" -le "$LANES" ]; do
    mkdir "$LANE_ROOT/$k" && git -C "$REPO" worktree add --quiet --detach "$LANE_ROOT/$k/repo" HEAD || {
      echo "FAIL: lane $k: no worktree of this commit could be made at $LANE_ROOT/$k/repo"
      lanes_gone
      exit 1
    }
    if [ -n "$newest" ]; then
      (cd "$LANE_ROOT/$k/repo" && git ls-files -z | xargs -0 touch -h -c -r "$REPO/$newest") > /dev/null 2>&1
      if [ "$LANE_ROOT/$k/repo/$newest" -nt "$REPO/$newest" ]; then
        echo "FAIL: lane $k: its sources could not be given this checkout's time, so make would rebuild the compiler there"
        lanes_gone
        exit 1
      fi
    fi
    if [ -d "$REPO/.build" ]; then
      cp -Rp "$REPO/.build" "$LANE_ROOT/$k/repo/.build" || {
        echo "FAIL: lane $k: the built compiler could not be copied to $LANE_ROOT/$k/repo/.build"
        lanes_gone
        exit 1
      }
    fi
    (cd "$LANE_ROOT/$k/repo" && sh scripts/crystal-upstream.sh >/dev/null) || {
      echo "FAIL: lane $k: crystal-upstream files could not be put in place"
      lanes_gone
      exit 1
    }
    k=$((k + 1))
  done
  k=1
  while [ "$k" -le "$LANES" ]; do
    echo "lane $k: $(printf '%s\n' "$lanes_dealt" | awk -v k="$k" '$1 == k { printf "%s ", $3 }')"
    k=$((k + 1))
  done
  allowed="of $LANE_MEMORY allowed"
  [ "$LANE_MEMORY" -eq 0 ] && allowed="with no limit set"
  echo "lanes: at one moment at most $(printf '%s\n' "$lanes_dealt" | lanes_at_once "$LANES") MB by bench/selfhost_gates.memory, $allowed"
  unmeasured="$(printf '%s\n' "$lanes_dealt" | awk '$4 == "unmeasured" { printf "%s ", $3 }')"
  [ -n "$unmeasured" ] && echo "unmeasured (taken at the largest row of bench/selfhost_gates.memory until a run with SELFHOST_GATE_PEAKS=1 measures them): $unmeasured"
  # The least memory the host had available while the lanes ran, read every
  # five seconds where /proc/meminfo is (Linux, and Git's bash on Windows).
  memory_pid=""
  if [ -r /proc/meminfo ]; then
    (
      least=""
      while :; do
        now="$(awk '/^MemAvailable:/ { a = $2 } /^MemFree:/ { f = $2 } /^MemTotal:/ { t = $2 } END { print (a != "" ? a : f), t }' /proc/meminfo)"
        free="${now%% *}"
        if [ -n "$free" ] && { [ -z "$least" ] || [ "$free" -lt "$least" ]; }; then
          least=$free
          echo "$now" > "$STATE/least-memory"
        fi
        sleep 5
      done
    ) 2> /dev/null &
    memory_pid=$!
  fi
  lane_pids=""
  k=1
  while [ "$k" -le "$LANES" ]; do
    lane_names="$(printf '%s\n' "$lanes_dealt" | awk -v k="$k" '$1 == k { printf "%s ", $3 }')"
    if [ "$k" -eq 1 ]; then tree="$REPO"; else tree="$LANE_ROOT/$k/repo"; fi
    (
      cd "$tree" || exit 1
      if [ "$k" -gt 1 ]; then
        IYI_CACHE_DIR="$(native_path "$LANE_ROOT/$k/cache")"
        export IYI_CACHE_DIR
      fi
      for name in $lane_names; do
        run_gate "$tree" "$name"
      done
    ) &
    lane_pids="$lane_pids $!"
    k=$((k + 1))
  done
  for pid in $lane_pids; do
    wait "$pid"
  done
  if [ -n "$memory_pid" ]; then
    kill "$memory_pid" 2> /dev/null
    wait "$memory_pid" 2> /dev/null
    [ -s "$STATE/least-memory" ] && echo "lanes: the least memory available while they ran was $(awk 'NR == 1 { printf "%d MB of %d MB", $1 / 1024, $2 / 1024 }' "$STATE/least-memory")"
  fi
  lanes_gone
fi

if [ -n "$memory_log_pid" ]; then
  kill "$memory_log_pid" 2> /dev/null
  wait "$memory_log_pid" 2> /dev/null
fi

# A gate with no recorded verdict did not run: its lane ended before it.
if [ "$ran" -gt 0 ]; then
  for name in "${names[@]}"; do
    rc="$(awk -v g="$name" '$1 == g { print $2; exit }' "$STATE/verdicts")"
    gap="$(known_gap "$name")"
    if [ -z "$rc" ]; then
      status=1
      failed+=("$name (no verdict: its lane ended before it ran)")
    elif [ -n "$gap" ] && [ "$rc" -ne 0 ]; then
      known+=("$name: $gap")
    elif [ -n "$gap" ]; then
      status=1
      failed+=("$name (listed as known, now passes)")
    elif [ "$rc" -ne 0 ]; then
      status=1
      failed+=("$name")
    fi
  done
fi
if [ -s "$STATE/peaks" ]; then
  echo "peaks: each gate's largest process, in MB (the rows of bench/selfhost_gates.memory are these)"
  LC_ALL=C sort -k2,2nr -k1,1 "$STATE/peaks" | sed 's/^/  /'
elif [ "${SELFHOST_GATE_PEAKS:-}" = 1 ] && [ "$PEAKS" != 1 ]; then
  echo "peaks: not measured: SELFHOST_GATE_PEAKS=1 needs a python with the resource module, which this host does not have"
fi

if [ "$mode" = shard ] && [ "$ran" -eq 0 ]; then
  if [ "$total" -ge "$shards" ]; then
    echo "FAIL: shard $shard of $shards ran no gate of the $total"
    status=1
  else
    echo "  (none in this shard)"
  fi
fi

echo
echo "== 2. Verdicts"
passed_count=$(( ran - ${#failed[@]} - ${#known[@]} ))
echo "  $passed_count/$ran gates passed"
if [ "${#known[@]}" -gt 0 ]; then
  for line in "${known[@]}"; do
    echo "  known on $HOST_ID (bench/selfhost_gates.known): $line"
  done
fi
if [ "${#failed[@]}" -gt 0 ]; then
  for name in "${failed[@]}"; do
    echo "  failed: $name"
  done
fi

echo
suffix=""
[ "$mode" = shard ] && suffix=" (shard $shard of $shards)"
if [ "$status" -eq 0 ]; then
  echo "== ALL SELFHOST GATES PASSED$suffix"
else
  echo "== SOME SELFHOST GATES FAILED$suffix"
fi
exit "$status"
