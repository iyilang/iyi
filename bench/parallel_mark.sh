#!/usr/bin/env bash
# Drives bench/parallel_mark.iyi: the parallel marker, GC_DESIGN.md Stage 7.
#
#     bash bench/parallel_mark.sh
#
# Sixteen steps, eleven of them failure proofs:
#   1. The program holds, release: a million-node tree survives five marks
#      alone and five with helpers, and the helpers blackened nodes; a
#      mark's round of permits, closed, gives none to a late helper; the
#      pool holds a handful of pieces after them; a worker's stack grew to
#      hold a 300,000-wide object marked alone; once the marks are over,
#      a second of sleep costs the process under a tenth of a core's
#      second, every helper parked; and a helper with no work spins
#      SPIN_BEFORE_PARK_NS before it parks.
#   2. The two pause means, printed: alone against with helpers.
#   3. Failure proof: the marker's donation of its stack's bottom removed
#      from a copy of the prelude; the helpers wake and find nothing, and
#      the program exits 1 saying so.
#   4. Failure proof: a batch taken is never freed; no batch is ever
#      handed out twice, and the pool check says so on any machine.
#   5. Failure proof: a stack that will not grow dies where it used to,
#      by name, on the wide object.
#   6. Failure proof: the spin before the park counted in pause hints, far
#      past the bound on any machine; the park check names its length.
#   7. Failure proof: the spin before the park never gives up, as darwin's
#      helpers spun until they parked; the idle check names the CPU.
#   8. Failure proof: a close that leaves the round's permits open; the
#      late take succeeds, and the permits check says so.
#   9. A helper a round late is counted: on a copy of the prelude where
#      every helper woken for one round waits for that round to close and
#      the next to open before it takes a permit, and the collector waits
#      after opening a mark's permits for every late helper to take one
#      and finish its drain, 200 back-to-back collections with helpers
#      end, in each of five runs.
#  10. Failure proof: that copy with the permits opened before the
#      mark's counts are reset, as every round had them; the late helpers'
#      finished drains are wiped from the takers done before the third
#      collection waits for them, so it never ends, and the bound ends it.
#  11. The helpers a mark in the stop asks for are there before the stop,
#      on a copy of the prelude that counts them on both sides of the mark.
#  12. Failure proof: that copy without the start before the stop makes
#      them inside it, and the count says so.
#  13. Failure proof: a drain that ends without adding its live counts to
#      their arenas; the arenas count short of the tree, and the count
#      check says so.
#  14. A copy whose live table has one slot, so every arena shares it,
#      counts the tree in full.
#  15. Failure proof: that copy dropping the count its slot held when
#      another arena takes it counts short.
#  16. Failure proof: that copy adding the held count to the arena taking
#      the slot keeps the total, and the arena it left counts short of the
#      tree nodes in it.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
# The gate runs whatever compiler the caller names; `bin/iyi` is a shell
# wrapper, and on Windows the caller has to point at the built exe itself.
IYI="${IYI:-$REPO/bin/iyi}"
WORK="$(mktemp -d)"
# A native compiler cannot resolve this shell's own path mapping: a search
# path built from the shell's `pwd` finds no prelude at all, and a scratch
# directory named `/tmp/tmp.X` on it is silently ignored, so the patched
# copy is never read and the proof that a check can fail quietly stops
# proving it.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    REPO="$(cygpath -m "$REPO")"
    WORK="$(cygpath -m "$WORK")"
    ;;
esac
cd "$WORK" || exit 1

# The search path is a list, and the byte between its entries is the
# platform's: `;` where a drive letter already owns the colon.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT) PSEP=';' ;;
  *) PSEP=':' ;;
esac

step() { echo "== $1"; }

case "$(uname -s)" in
  Linux | Darwin | MINGW* | MSYS* | CYGWIN* | Windows_NT) ;;
  *) echo "parallel mark: measured on Linux, darwin and Windows; nothing to measure here"; exit 0 ;;
esac

# The cores this process may run on - `nproc` reads the affinity mask, so
# `taskset -c 0` is one core here - and not the machine's count.
CORES="$(nproc 2>/dev/null || sysctl -n hw.ncpu)"
export PARALLEL_MARK_CORES="$CORES"

step "the parallel marker, release build"
if ! "$IYI" build --release "$REPO/bench/parallel_mark.iyi" -o marks > build.log 2>&1; then
  cat build.log; exit 1
fi
if ! timeout -k 5 300 ./marks > answers.txt 2>&1; then
  cat answers.txt; exit 1
fi
grep -q 'every property held' answers.txt || { cat answers.txt; exit 1; }
grep -q '^counts: .* with helpers,' answers.txt || { cat answers.txt; exit 1; }

step "the mark, alone and with helpers ($CORES cores here)"
grep -E '^(tree|counts|permits|mark|pool|stack|idle|park):' answers.txt | sed 's/^/  /'

# $1 label, $2 awk program over the prelude, $3 the phrase the failing check
# prints, $4 the exit code expected.
prove_fails() {
  local label="$1" script="$2" phrase="$3" want="$4" dir="patched-$RANDOM"
  step "failure proof: $label"
  mkdir -p "$dir/iyi"
  cp "$REPO"/src/iyi/*.iyi "$dir/iyi/"
  awk "$script" "$REPO/src/iyi/prelude.iyi" > "$dir/iyi/prelude.iyi"
  cmp -s "$dir/iyi/prelude.iyi" "$REPO/src/iyi/prelude.iyi" && { echo "the awk found nothing to change"; exit 1; }
  if ! IYI_PATH="$WORK/$dir${PSEP}$REPO/src" "$IYI" build --release "$REPO/bench/parallel_mark.iyi" -o "$dir/program" > "$dir/build.log" 2>&1; then
    cat "$dir/build.log"; exit 1
  fi
  timeout -k 5 300 "./$dir/program" > "$dir/out.txt" 2>&1
  local code=$?
  if [ "$code" -ne "$want" ] || ! grep -q "$phrase" "$dir/out.txt"; then
    echo "the check did not fire (exit $code, wanted $want at \"$phrase\"):"; tail -3 "$dir/out.txt"; exit 1
  fi
  printf '  exits %s at "%s"\n' "$code" "$(grep -m1 "$phrase" "$dir/out.txt")"
}

# On one core the helpers are never scheduled while the marker works, so
# the checks that need one - sharing, and recycling what was shared - are
# off, and there is nothing for their proofs to show.
if [ "$CORES" -gt 1 ]; then
  prove_fails "a marker that never shares its stack is refused" \
    '{ sub(/since >= DONATE_EVERY/, "false \\&\\& since >= DONATE_EVERY"); print }' "blackened nothing" 1
else
  step "failure proof: a marker that never shares its stack is refused"
  echo "  one core here: the sharing check needs a second, so it and its proof are off"
fi

# A taken batch's words never go back: every batch published is a fresh
# one, and the pool has reused none.
if [ "$CORES" -gt 1 ]; then
  prove_fails "a pool that never recycles a batch is refused" \
    '{ if ($0 ~ /^        free_batch\(batch\)$/) { print "        # removed"; next } print }' "pool:" 1
else
  step "failure proof: a pool that never recycles a batch is refused"
  echo "  one core here: no helper takes a batch, so recycling is not asked and not proved"
fi

# The stack never grows: the fatal it used to be, on the wide object.
prove_fails "a stack that will not grow dies by name" \
  '{ if ($0 ~ /^        return IyiHeap\.read64\(w \+ W_STACK\) if need <= cap$/) { print "        IyiRoots.fatal(\"iyi: a mark worker'"'"'s stack overflowed\\n\") if need > cap"; print; next } print }' "stack overflowed" 1

# A spin counted in pause hints and not by the clock, long enough on any
# machine: the check reads the spin's length and names it. A hundred
# hints for every nanosecond the clock allows, which is past the check's
# five times wherever a hint costs more than 0.05 ns. It was 200,000
# hints, 4.4 ms on a twelve-core Linux machine and 3.6 on a four-core
# Windows runner, and 113 us on the three-core M1 of CI's macos-14, a
# hint there being 0.56 ns: inside the bound, and the proof did not fire.
prove_fails "a spin before the park that ignores the clock is refused" \
  '{ sub(/spins & \(SPIN_CHECK - 1_u64\) == 0_u64 && now_ns >= deadline/, "spins >= 100_u64 * SPIN_BEFORE_PARK_NS"); print }' "park:" 1

# A helper that never parks: the spin before the park never gives up,
# which is what darwin's helpers did until they parked. The second of
# sleep after the marks is then a second of every helper's CPU, and the
# idle check names it - on every platform, since every platform's park
# begins with that spin.
if [ "$CORES" -gt 1 ]; then
  prove_fails "helpers that spin forever once the marks are over are refused" \
    '{ sub(/return seen if spins & \(SPIN_CHECK - 1_u64\) == 0_u64 && now_ns >= deadline/, "return seen if false"); print }' "idle:" 1
else
  step "failure proof: helpers that spin forever once the marks are over are refused"
  echo "  one core here: the runtime starts no helper, so there is none to spin"
fi

# The round's close leaves its permits where they were: a helper waking
# after the wait takes one, on any machine and any core count.
prove_fails "a round whose close leaves its permits open is refused" \
  '{ sub(/value - \(value & MARK_PERMITS_LEFT\)\)\[1\]/, "value)[1]"); print }' "permits:" 1

# A drain that ends and leaves its counts on its page: the explicit
# collections here flush nowhere else, so every arena reads short at the
# scavenge.
prove_fails "a drain that keeps its live counts on its page is refused" \
  '{ if ($0 ~ /^              flush_live\(w\)$/) { print "              # removed"; next } print }' "counts:" 1

# The live table has sixty-four slots, a gigabyte of arenas, so this
# program's heap asks no two arenas to share one. With one slot every
# arena shares it: the tree is counted in full, and not once the count the
# slot held is dropped as the next arena takes it.
ONE_SLOT='{ sub(/^      LIVE_SLOTS = 64_u64$/, "      LIVE_SLOTS = 1_u64") }'
step "a live table of one slot counts the tree in full"
mkdir -p one-slot/iyi
cp "$REPO"/src/iyi/*.iyi one-slot/iyi/
awk "$ONE_SLOT { print }" "$REPO/src/iyi/prelude.iyi" > one-slot/iyi/prelude.iyi
cmp -s one-slot/iyi/prelude.iyi "$REPO/src/iyi/prelude.iyi" && { echo "the live table's slot count is not where the copy changes it"; exit 1; }
if ! IYI_PATH="$WORK/one-slot${PSEP}$REPO/src" "$IYI" build --release "$REPO/bench/parallel_mark.iyi" -o one-slot/program > one-slot/build.log 2>&1; then
  cat one-slot/build.log; exit 1
fi
if ! timeout -k 5 300 ./one-slot/program > one-slot/out.txt 2>&1 || ! grep -q 'every property held' one-slot/out.txt; then
  tail -5 one-slot/out.txt; exit 1
fi
grep '^counts:' one-slot/out.txt | sed 's/^/  /'

prove_fails "a slot taken over without adding the count it held is refused" \
  "$ONE_SLOT"'{ sub(/^          add_live\(place\)$/, "          IyiHeap.write64(place \\&+ 8_u64, 0_u64)"); print }' "counts:" 1
# The same takeover, adding the held count to the arena taking the slot:
# the total is whole, and the arena it came from counts short.
prove_fails "a slot's count added to the arena taking it over is refused" \
  "$ONE_SLOT"'{ sub(/^          add_live\(place\)$/, "          IyiHeap.write64(place, arena)\n          add_live(place)"); print }' "counts:" 1

# A helper woken for one round that reaches its take only once the next
# round is open - preempted between its wake and its take - takes a
# permit a generation early, and every count it adds to has to be that
# round's by then (`open_mark_permits`). A copy of the prelude makes it
# happen every round, and in the order that breaks the counts: each
# helper, once woken, waits for that round's permits to close and the
# next round's to open, then takes one; the collector, once a mark's
# permits are open, waits for every helper to have taken one and finished
# its drain, or 10 ms. Opened after the resets, a late helper's drain
# waits for the collector counted in before it, so the collector waits
# its 10 ms and goes on; opened before them, the helpers drain an empty
# pool and count themselves done, and the reset wipes that. The copy
# waited 200 us in the helper and 50 us in the collector instead, which
# left the order to the scheduler: on a 4-vCPU runner its broken copy
# once ran all 200 collections to the end (run 42519177002, job
# 128849118545). The program collects 200 times back to back with a
# 2 MiB block live, so every mark from the third asks for two helpers.
cat > late.iyi <<'IYI'
@[Unsafe("the program keeps a 2 MiB block from Pointer#malloc live as an address, so every mark has a large object to scan")]
class Held
  @@block : UInt64 = 0_u64

  def self.block : UInt64
    @@block
  end

  def self.block=(value : UInt64) : Nil
    @@block = value
  end
end

IyiMark.auto = false
IyiMark.workers = 15_u64
Held.block = Pointer(UInt8).malloc(2097152_u64).address
round = 0
while round < 200
  IyiMark.collect
  round = round + 1
end
raise "late: the live block was lost" if Held.block == 0_u64
puts "late: 200 collections back to back, each mark with helpers a round late, and every one ended"
IYI
LATE='
  /^          seen = wait_generation\(seen\)$/ { print
    print "          until_ns = now_ns + 2000000000_u64"
    print "          while pool_word(POOL_MARK_PERMITS).value.get & MARK_PERMITS_LEFT != 0_u64 && now_ns < until_ns"
    print "            spin_pause"
    print "          end"
    print "          while pool_word(POOL_MARK_PERMITS).value.get & MARK_PERMITS_LEFT == 0_u64 && now_ns < until_ns"
    print "            spin_pause"
    print "          end"
    late = 1; next }
  /^        open_mark_permits\(helpers\)$/ {
    print "        done_before = pool_word(POOL_HELPERS_DONE).value.get"
    print
    print "        until_ns = now_ns + 10000000_u64"
    print "        while now_ns < until_ns"
    print "          taken = pool_word(POOL_MARK_PERMITS).value.get.unsafe_shr(32_u64)"
    print "          break if taken >= helpers && pool_word(POOL_HELPERS_DONE).value.get >= done_before + taken"
    print "          spin_pause"
    print "        end"
    slow = 1; next }
  { print }
  END { if (!(late && slow)) exit 3 }'
# $1 the copy's directory, $2 the prelude to make it late from.
late_copy() {
  mkdir -p "$1/iyi"
  cp "$REPO"/src/iyi/*.iyi "$1/iyi/"
  awk "$LATE" "$2" > "$1/iyi/prelude.iyi" || { echo "the helper's take or the mark's permits are not where the copy waits any more"; exit 1; }
  if ! IYI_PATH="$WORK/$1${PSEP}$REPO/src" "$IYI" build late.iyi -o "$1/late" > "$1/build.log" 2>&1; then
    cat "$1/build.log"; exit 1
  fi
}
if [ "$CORES" -gt 1 ]; then
  step "a helper a round late is counted, on a copy where every helper is late (five runs)"
  late_copy late-copy "$REPO/src/iyi/prelude.iyi"
  for run in 1 2 3 4 5; do
    timeout -k 5 120 ./late-copy/late > late.txt 2>&1
    code=$?
    if [ "$code" -ne 0 ] || ! grep -q '^late: ' late.txt; then
      echo "  run $run of 5 did not end well (exit $code):"; tail -3 late.txt; exit 1
    fi
  done
  sed 's/^/  /' late.txt

  # The order every round had: the permits opened first, then the counts
  # reset - a late taker's finished drain wiped from the takers done, or
  # its count wiped from the workers active, so the drains take it below
  # zero. Either way a wait never ends, and nothing is printed.
  step "failure proof: a mark's permits opened before its counts are reset never ends"
  awk '/^        open_mark_permits\(helpers\)$/ { moved = 1; next }
       /^        pool_word\(POOL_FINISH\)\.value\.set\(0_u64\)$/ { print "        open_mark_permits(helpers)" }
       { print }
       END { if (!moved) exit 3 }' "$REPO/src/iyi/prelude.iyi" > first-prelude.iyi ||
    { echo "the mark's permits are not where the proof moves them from"; exit 1; }
  late_copy late-first first-prelude.iyi
  timeout -k 5 30 ./late-first/late > late-first.txt 2>&1
  code=$?
  case "$(uname -s)" in
    MINGW* | MSYS* | CYGWIN* | Windows_NT) taskkill //F //IM late.exe > /dev/null 2>&1 ;;
  esac
  if { [ "$code" -ne 124 ] && [ "$code" -ne 137 ]; } || grep -q '^late: ' late-first.txt; then
    echo "the check did not fire (exit $code):"; tail -3 late-first.txt; exit 1
  fi
  echo "  still running at 30 s, ended by the bound (exit $code), its last line never printed"
else
  step "a helper a round late is counted, on a copy where every helper is late"
  echo "  one core here: a mark asks no helper, so no helper is late and nothing is proved"
fi

# A helper made inside the stop is made by a libc whose allocator a
# stopped thread may hold: the program then waits for good, which a run
# meets once in a few. So the helpers are counted instead: at the stop,
# and when the mark is over. The second collection of a program with
# 8 MiB live asks for every helper there may be, and the first had none.
cat > before.iyi <<'IYI'
@[Unsafe("the program keeps an 8 MiB block from Pointer#malloc live as an address, so its second mark asks for every helper")]
class Held
  @@block : UInt64 = 0_u64

  def self.block : UInt64
    @@block
  end

  def self.block=(value : UInt64) : Nil
    @@block = value
  end
end

IyiMark.auto = false
IyiMark.workers = 7_u64
Held.block = Pointer(UInt8).malloc(8388608_u64).address
IyiMark.collect
IyiMark.collect
raise "before: the live block was lost" if Held.block == 0_u64
raise "SETUP: before: the second mark asked for no helper" if IyiMark.mark_helpers == 0_u64
puts "before: a mark asked for #{IyiMark.mark_helpers.to_i64} helpers, and none was made inside its stop"
IYI
# $1 the copy's directory, $2 an awk program that breaks it first.
before_copy() {
  mkdir -p "$1/iyi"
  cp "$REPO"/src/iyi/*.iyi "$1/iyi/"
  awk "$2" "$REPO/src/iyi/prelude.iyi" > before-prelude.iyi || { echo "the start before the stop is not where the proof takes it from"; exit 1; }
  awk '
    /^      def self\.collect_locked\(eager : Bool\) : Nil$/ { inside = 1 }
    { print }
    inside && /^          others = IyiThread\.stop_others$/ { print "          helpers_at_stop = @@helpers"; stops++ }
    inside && /^        mark$/ {
      print "        if @@helpers != helpers_at_stop"
      print "          IyiRoots.fatal(\"before: a helper was made inside the stop\\n\")"
      print "        end"
      marks++; inside = 0 }
    END { if (stops != 1 || marks != 1) exit 3 }' before-prelude.iyi > "$1/iyi/prelude.iyi" ||
    { echo "the stop or its mark is not where the copy counts the helpers any more"; exit 1; }
  if ! IYI_PATH="$WORK/$1${PSEP}$REPO/src" "$IYI" build before.iyi -o "$1/before" > "$1/build.log" 2>&1; then
    cat "$1/build.log"; exit 1
  fi
}
if [ "$CORES" -gt 1 ]; then
  step "a mark's helpers are there before its stop"
  before_copy before-copy '{ print }'
  timeout -k 5 60 ./before-copy/before > before.txt 2>&1
  code=$?
  if [ "$code" -ne 0 ] || ! grep -q '^before: a mark asked for' before.txt; then
    echo "  the counted copy did not hold (exit $code):"; tail -3 before.txt; exit 1
  fi
  sed 's/^/  /' before.txt
  step "failure proof: helpers made inside the stop are refused"
  before_copy before-inside '/^          start_helpers\(mark_helpers\)$/ { gone++; next } { print } END { if (gone != 1) exit 3 }'
  timeout -k 5 60 ./before-inside/before > before-inside.txt 2>&1
  code=$?
  if [ "$code" -ne 1 ] || ! grep -q 'made inside the stop' before-inside.txt; then
    echo "the check did not fire (exit $code, wanted 1):"; tail -3 before-inside.txt; exit 1
  fi
  printf '  exits %s at "%s"\n' "$code" "$(grep -m1 'made inside the stop' before-inside.txt)"
else
  step "a mark's helpers are there before its stop"
  echo "  one core here: a mark asks no helper, so none is made and nothing is proved"
fi

echo "workdir $WORK"
echo "parallel mark: every step held"
exit 0
