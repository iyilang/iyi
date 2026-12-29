#!/usr/bin/env bash
# Runs one self-host gate as N lanes at once, each lane in a checkout of its own, and prints the gate's verdict.
#
#   bash scripts/gate_lanes.sh [-n N] [--keep] bench/selfhost_compile_exercise.sh [-- args of the gate]
#
# A gate that proves mutations (bench/lib/mutation.sh) edits a source in place, builds with it and puts it back, one
# proof after another. The proofs do not depend on each other: MUTATION_LANE=K/N (mutation.sh) deals every proof to one of
# N lanes by its label alone, as MUTATION_PART deals them to parts, and the lanes together make each proof once. Each lane
# is a git worktree of this checkout's commit with this checkout's uncommitted changes applied (a lane's mutated source is
# never this checkout's) and its built compiler copied in, a compiler cache and a temporary directory of its own, and
# the gate script runs in it unchanged. What is not a proof (the baselines, the fixture sections, the clean builds) each
# lane makes for itself: a lane is the gate with fewer proofs.
#
# The verdict is the gate's own: the exit status of every lane is 0, and the lanes' lines of verdict (caught, FAIL,
# decisive, slow) are printed under the lane that made them, then a summary. A gate that never asks mutation_leaves (no
# proof of its own) runs whole in every lane, and the summary says so: running it in lanes proves nothing more and costs N times.
#
# N defaults to GATE_LANES, else 3. The lanes' memory is the gate's largest process times N: bench/selfhost_gates.memory
# has the row, and ~/.cache/heavy.sh or the CI job's own limit holds the total, so pick N to fit it.
#
# GATE_LANES_ROOT (default: the temporary directory) holds the lanes' checkouts; GATE_LANES_LOGS the logs (default: inside
# it, removed with it unless --keep). The compiler each lane builds with is this checkout's .build (and IYI_COMPILER when set).
set -u

lanes="${GATE_LANES:-3}"
keep=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    -n) lanes="${2:-}"; shift 2 ;;
    --keep) keep=1; shift ;;
    -*) echo "scripts/gate_lanes.sh: unknown option $1" >&2; exit 2 ;;
    *) break ;;
  esac
done
case "$lanes" in "" | *[!0-9]*) echo "scripts/gate_lanes.sh: -n wants a whole number, 1 or more" >&2; exit 2 ;; esac
lanes=$((10#$lanes))
[ "$lanes" -ge 1 ] || { echo "scripts/gate_lanes.sh: -n wants a whole number, 1 or more" >&2; exit 2; }
[ "$#" -ge 1 ] || { echo "usage: scripts/gate_lanes.sh [-n N] [--keep] GATE [-- args]" >&2; exit 2; }
gate="$1"
shift
[ "${1:-}" != "--" ] || shift

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
case "$gate" in
  /*) rel="${gate#"$REPO"/}" ;;
  *) rel="$gate" ;;
esac
[ -f "$REPO/$rel" ] || { echo "scripts/gate_lanes.sh: no gate $gate in $REPO" >&2; exit 2; }

parent="${GATE_LANES_ROOT:-${TMPDIR:-/tmp}}"
ROOT="$(mktemp -d "${parent%/}/gate-lanes.XXXXXX")" || exit 1
ROOT="$(cd "$ROOT" && pwd -P)"
logs="${GATE_LANES_LOGS:-$ROOT/logs}"
mkdir -p "$logs"
started=$SECONDS
pids=()

lanes_gone() {
  local k
  for k in $(seq 1 "$lanes"); do
    [ -d "$ROOT/$k/repo" ] && git -C "$REPO" worktree remove --force "$ROOT/$k/repo" > /dev/null 2>&1
  done
  git -C "$REPO" worktree prune > /dev/null 2>&1
  if [ "$keep" -eq 0 ]; then rm -rf "$ROOT"; else echo "lanes kept under $ROOT"; fi
}
interrupted() {
  local pid
  for pid in "${pids[@]+"${pids[@]}"}"; do kill -TERM "$pid" 2> /dev/null; done
  wait 2> /dev/null
  lanes_gone
  exit 130
}
trap interrupted INT TERM

patch="$ROOT/changes.patch"
git -C "$REPO" diff --binary HEAD > "$patch" 2> /dev/null
untracked="$(git -C "$REPO" ls-files --others --exclude-standard)"

echo "lanes: $rel in $lanes lanes under $ROOT"
for k in $(seq 1 "$lanes"); do
  mkdir -p "$ROOT/$k"
  git -C "$REPO" worktree add --quiet --detach "$ROOT/$k/repo" HEAD || { echo "FAIL: lane $k: no worktree of this commit"; lanes_gone; exit 1; }
  if [ -s "$patch" ]; then
    git -C "$ROOT/$k/repo" apply --whitespace=nowarn "$patch" || { echo "FAIL: lane $k: this checkout's changes did not apply"; lanes_gone; exit 1; }
  fi
  if [ -n "$untracked" ]; then
    printf '%s\n' "$untracked" | while IFS= read -r f; do
      mkdir -p "$ROOT/$k/repo/$(dirname "$f")" && cp -p "$REPO/$f" "$ROOT/$k/repo/$f"
    done
  fi
  # make finds a copied compiler as fresh as the sources it was built from: the lane's files take this checkout's newest time.
  newest="$(cd "$REPO" && git ls-files -z | xargs -0 ls -t 2> /dev/null | head -n 1)"
  if [ -n "$newest" ]; then
    (cd "$ROOT/$k/repo" && git ls-files -z | xargs -0 touch -h -c -r "$REPO/$newest") > /dev/null 2>&1
  fi
  if [ -d "$REPO/.build" ]; then
    cp -Rp "$REPO/.build" "$ROOT/$k/repo/.build" || { echo "FAIL: lane $k: the built compiler could not be copied"; lanes_gone; exit 1; }
  fi
  (cd "$ROOT/$k/repo" && sh scripts/crystal-upstream.sh > /dev/null) || { echo "FAIL: lane $k: crystal-upstream"; lanes_gone; exit 1; }
  mkdir -p "$ROOT/$k/tmp" "$ROOT/$k/cache"
done

for k in $(seq 1 "$lanes"); do
  (
    cd "$ROOT/$k/repo" || exit 1
    export MUTATION_LANE="$k/$lanes" TMPDIR="$ROOT/$k/tmp" IYI_CACHE_DIR="$ROOT/$k/cache" CRYSTAL_CACHE_DIR="$ROOT/$k/cache"
    exec bash "$rel" "$@"
  ) > "$logs/lane-$k.log" 2>&1 &
  pids+=($!)
done

status=0
rcs=()
for pid in "${pids[@]}"; do
  rc=0
  wait "$pid" || rc=$?
  rcs+=("$rc")
  [ "$rc" -eq 0 ] || status=1
done

caught=0
failed=0
left=0
for k in $(seq 1 "$lanes"); do
  log="$logs/lane-$k.log"
  c=$(grep -c '^    caught: ' "$log")
  f=$(grep -c '^    FAIL: ' "$log")
  l=$(grep -c "^    lane $k/$lanes leaves: " "$log")
  caught=$((caught + c))
  failed=$((failed + f))
  left=$((left + l))
  echo "== lane $k/$lanes: rc=${rcs[$((k - 1))]}, $c caught, $f FAIL, $l left to other lanes"
  grep -E '^    (caught|FAIL|NOT RUN|slow):|^PATCH CHANGED NOTHING|^      decisive: |ERROR|INVALID' "$log" | sed 's/^/  /'
  if [ "${rcs[$((k - 1))]}" -ne 0 ]; then
    echo "  -- the end of lane $k's log:"
    tail -n 25 "$log" | sed 's/^/  | /'
  fi
done
echo "== lanes: $caught proofs caught, $failed failed, in $((SECONDS - started)) s wall, $lanes lanes"
if [ "$caught" -eq 0 ] && [ "$failed" -eq 0 ] && [ "$left" -eq 0 ]; then
  echo "NOTE: the gate asked mutation_leaves nothing, so each lane made the whole gate; lanes prove nothing more for it"
fi
if [ "$status" -eq 0 ]; then echo "GATE LANES PASSED: $rel"; else echo "GATE LANES FAILED: $rel"; fi
lanes_gone
exit "$status"
