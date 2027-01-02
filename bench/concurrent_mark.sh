#!/usr/bin/env bash
# Drives bench/concurrent_mark.iyi: the mark beside the program, GC_DESIGN.md
# Stage 9, and the write barrier it stands on.
#
#     bash bench/concurrent_mark.sh
#
# Every failure proof runs its broken copy once and requires exit 1 and the
# whole named failure sentence (numeric observations may vary). Explicit
# fixture-premise, build, watchdog and Windows boost-query failures exit 76
# with their own sentences. Other unexpected process failures retain their
# status. A forced copy waits on a word the program sets; code not compiled
# on this platform is named, not silently passed.
# In the order they run:
#   - the program, release: rounds that move a payload into a black holder
#     under a running mark, the pauses of a concurrent collection against the
#     stop-the-world mark, a large block outgrown under a mark, a small live
#     set finished in its stop, a stray barrier, the share beside busy threads,
#     the wakes, and on Windows the priority boost counted over the process's
#     threads;
#   - the machine alone, and the first collections beside threads computing on
#     every core, reported as measurements;
#   - buffers grown by realloc beside a mark, ten runs;
#   - small chunks freed in bursts across the pauses, ten runs, on every shape;
#   - chunks the last mark kept, freed beside the sweep, ten runs, and the
#     armed look that holds the sweep at one kept chunk until the program frees it;
#   - failure proofs: an unlocked free inside a sweep's look; a barrier that
#     shades nothing; a barrier run after its mark ended; a block outgrown
#     under a held mark; a sweep that never frees an outgrown large block, caught
#     when all eight stay mapped under a mark (partial retention is conservative
#     and is not judged); and a small live set given the thousand-object bound;
#   - marks beside twenty-four connections on twelve workers, with every helper
#     and with one;
#   - failure proofs: the remainder round's count stored over assists; helper 0
#     waiting past the next mark; a helper that takes the next mark's finish; a
#     mark whose helpers are never woken, and a long mark that is not said; a
#     collection let go after the release; the
#     stopped, bounded and verb collections let go late; a free outside the
#     allocator's bracket; an idle pool whose workers wait for task arrival,
#     and a queued-work turn that starts no worker; a first collection waiting
#     for every helper to park;
#   - on Windows only: the boost checked structurally, with a failed-query
#     control (wake timings are displayed only for the shipped build); the
#     helper cap beside a busy program; the pool's waiting
#     workers counted as the program's; a busy pool's running workers counted
#     free. Those proofs exist only where their code is compiled (thread.iyi's
#     start_helper and prelude.iyi's start_concurrent under win32), and the
#     gate names that platform arm instead of passing silently.
#
# Deadlines. A deadline is a watchdog, not part of a verdict: product checks
# are decided by the forced predicates and their exact sentences. A deadline
# that never fires only leaves a later hang at its site unnamed; the run then
# ends at its outer timeout or shows as a hang. It cannot flip a verdict.
#
# Routed through a setup helper and counted by the structural check. Every
# marked deadline in the two repo fixtures leaves through setup_fail, and every
# status-76 exit sits inside a setup helper: setup_fail, plus the Windows
# ThreadBoost.setup_failure in concurrent_mark.iyi, matched by name prefix. Two
# mutants must fail the check:
#   concurrent_mark.iyi: the idle pool's arrival deadline (two sentences) and
#     launch wait, and the busy pool's two exits.
#   release_trigger.iyi: the ready, counted and churn waits, and the round's
#     premise that none of its collections went beside the program.
#
# Forced by their own control in the Darwin gate (exit 76 at the sentence):
# the release-trigger ready, counted and churn waits, the round's premise that
# none of its collections went beside the program (the concurrent non-target
# control), the busy pool exits and their premises, and the watchdog phases for
# chain readback, copy acknowledgement, producers stopped, bracket setup and
# bracket stop.
#
# NOT routed and NOT individually forced. Each exits 76 with the sentence
# shown when its deadline expires, by source reading; no forced copy in the
# Darwin gate reaches that sentence:
#   share, idle pool and busy pool acquisitions (`await_mark`'s ten-second
#     watchdog): "FAIL: share: no mark ran beside the busy threads within ten
#     seconds", and the idle and busy pool sentences. The premise controls force
#     the same sentences after a mark was found, so the watchdog's own return is
#     checked by source reading.
#   freed (generated): "FAIL: freed: the previous collection did not finish within five seconds";
#     "FAIL: freed: no sweep looked at a chunk the last mark kept within five seconds"
#   freed, sweep look (overlay sweep_slice): "freed: the sweep held a chunk the last
#     mark kept for five seconds, and no free came"
#   crowded (generated watcher): "FAIL: crowded setup: the triggering collection did
#     not return while its helpers were held"
#   crowded (overlay): "FAIL: crowded: the helper was held past ten seconds";
#     "FAIL: crowded: the readiness wait was held past ten seconds";
#     "FAIL: crowded setup: the post-release readiness wait was held past ten seconds"
#   forced (generated): "FAIL: <name>: producers did not become ready within sixty seconds";
#     "FAIL: <name>: the copy acknowledged nothing within sixty seconds, after ..."
#   forced_watch phase, producers ready (overlay, every watchdog family):
#     "FAIL: <name>: producers did not become ready before the fixture deadline"
#   unbracketed (generated collector): "FAIL: freed: the armed free never reached its link";
#     watchdog phase "FAIL: freed: the armed free did not request its collection before the fixture deadline"
#   moves (overlay helper hold): "FAIL: moves: the helper was held past ten seconds"
#   large (overlay closer hold): "FAIL: large: the closer was held past ten seconds"
#   watchdog race and verdict (overlay): "FAIL: watchdog: the race control did not publish
#     completion"; "FAIL: watchdog: the wrong-verdict control did not reach arbitration";
#     and three forced_wait_race_word sentences (sample the pending phase, observe a lost
#     claim, claim the readback phase)
#   stored assist (overlay): "FAIL: stored: no assist entered the forced remainder within
#     ten seconds"; "FAIL: stored: the assist was held past ten seconds"
#   late (overlay): "FAIL: late: the next concurrent mark did not start within ten seconds"
#   taker (overlay): "FAIL: taker: no mark beside the program followed within ten seconds";
#     "FAIL: taker: the held helper did not choose within ten seconds"
#   released (overlay): "FAIL: released: the release probe was not answered within ten seconds"
#   let-go (overlay): "FAIL: let-go: the resumed thread did not answer the release probe
#     within ten seconds"; "FAIL: let-go: no resumed slice reached the ceiling within ten
#     seconds of the probe"
#   bracket drop (overlay): "FAIL: freed: the stop did not reach the held free"
#   idle start and turn (overlay, concurrency.iyi): "FAIL: idle pool: a worker start was
#     held past ten seconds"; "FAIL: idle pool: the first worker was held past ten seconds"
# The stored fixture-setup sentence, "FAIL: stored: fixture setup did not finish
# before the fixture deadline", is forced on Linux only, by the libc watchdog
# launch trip. On Darwin and Windows it is not forced.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
# the wrapper in bin is a posix shell script, so a caller that already has a
# compiler of its own names it through the environment.
IYI="${IYI:-$REPO/bin/iyi}"
. "$REPO/bench/lib/removed.sh"
WORK="$(mktemp -d)" || { echo "FAIL: gate setup: cannot create the work directory"; exit 76; }

# A native compiler cannot resolve this shell's own path mapping: a search
# path built from the shell's `pwd` finds no prelude at all, and a scratch
# directory named `/tmp/tmp.X` is silently ignored on that path, so the
# patched copy is never read and the proof that a check can fail quietly
# stops proving it.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    REPO="$(cygpath -m "$REPO")"
    WORK="$(cygpath -m "$WORK")"
    ;;
esac

# The search path is a list, and the byte between its entries is the
# platform's: `;` where a drive letter already owns the colon.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT) PSEP=';' ;;
  *) PSEP=':' ;;
esac

cd "$WORK" || { echo "FAIL: gate setup: cannot enter the work directory"; exit 76; }

step() { echo "== $1"; }

# An observed setup failure remains 76 through the shell; a failed assertion
# remains 1 and an unexpected timeout or signal retains its own status.
fail_for_status() {
  case "$1" in
    0 | 1) exit 1 ;;
    *) cat "$2"; exit "$1" ;;
  esac
}

fail_control() {
  if [ "$1" -eq 0 ]; then
    echo "FAIL: gate setup: required control evidence is missing ($2)"
    cat "$2"
    exit 76
  fi
  fail_for_status "$1" "$2"
}

fail_build() {
  echo "FAIL: gate setup: fixture build failed ($1)"
  cat "$1"
  exit 76
}

require_bounded_round() {
  if [ ! -f "$1" ]; then
    echo "FAIL: bounded setup: the trigger output is missing"
    return 76
  fi
  if grep -q '^one core:' "$1"; then
    echo "FAIL: bounded setup: this host has one core; the bounded round needs a helper beside a second thread"
    return 76
  fi
  return 0
}

require_idle_pool() {
  if ! grep -q '^idle pool: with' "$1"; then
    echo "FAIL: idle pool setup: the benchmark did not report its idle-pool step"
    return 76
  fi
  return 0
}

step "the mark beside the program, release build"
if ! "$IYI" build --release "$REPO/bench/concurrent_mark.iyi" -o marks > build.log 2>&1; then
  fail_build build.log
fi
timeout -k 5 300 ./marks > answers.txt 2>&1
code=$?
if [ "$code" -ne 0 ]; then
  cat answers.txt; fail_for_status "$code" answers.txt
fi
grep -q 'every property held' answers.txt || { echo "FAIL: gate setup: the benchmark did not report its success sentence"; cat answers.txt; exit 76; }

# Exercise the real shell entry point with copy-only benchmark and compiler
# failures. Every invocation stops at the first build or benchmark.
step "control: the gate preserves benchmark statuses and names build failures"
cat > setup-status-compiler <<'SH'
#!/usr/bin/env bash
if [ "${GATE_TEST_BUILD:-0}" = 1 ]; then
  echo "copy-only compiler failure"
  exit 1
fi
out=""
while [ "$#" -gt 0 ]; do
  if [ "$1" = "-o" ]; then out="$2"; shift 2; else shift; fi
done
[ -n "$out" ] || exit 2
cat > "$out" <<'PROGRAM'
#!/usr/bin/env bash
echo "gate status control: benchmark exited $GATE_TEST_STATUS"
exit "$GATE_TEST_STATUS"
PROGRAM
chmod +x "$out"
SH
chmod +x setup-status-compiler
for expected_status in 76 1 124; do
  GATE_TEST_STATUS="$expected_status" IYI="$WORK/setup-status-compiler" bash "$REPO/bench/concurrent_mark.sh" > "setup-status-$expected_status.txt" 2>&1
  code=$?
  expected="gate status control: benchmark exited $expected_status"
  if [ "$code" -ne "$expected_status" ] || ! grep -Fxq "$expected" "setup-status-$expected_status.txt"; then
    echo "the gate did not preserve benchmark exit $expected_status (exit $code):"; cat "setup-status-$expected_status.txt"; fail_for_status "$code" "setup-status-$expected_status.txt"
  fi
  printf '  exits %s at "%s"\n' "$expected_status" "$expected"
done
GATE_TEST_BUILD=1 IYI="$WORK/setup-status-compiler" bash "$REPO/bench/concurrent_mark.sh" > setup-build.txt 2>&1
code=$?
if [ "$code" -ne 76 ] || ! grep -Fxq "FAIL: gate setup: fixture build failed (build.log)" setup-build.txt; then
  echo "the gate did not name the compiler setup failure (exit $code):"; cat setup-build.txt; fail_for_status "$code" setup-build.txt
fi
printf '  exits 76 at "%s"\n' "FAIL: gate setup: fixture build failed (build.log)"
: > empty-control.txt
( fail_control 0 empty-control.txt ) > empty-control-result.txt 2>&1
code=$?
if [ "$code" -ne 76 ] || ! grep -Fxq "FAIL: gate setup: required control evidence is missing (empty-control.txt)" empty-control-result.txt; then
  echo "the gate did not classify missing control evidence as setup (exit $code):"; cat empty-control-result.txt; fail_for_status "$code" empty-control-result.txt
fi
printf '  exits 76 at "%s"\n' "FAIL: gate setup: required control evidence is missing (empty-control.txt)"

step "the pauses, stopped and beside the program ($(getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo "$NUMBER_OF_PROCESSORS") cores here)"
grep -E '^(stray|small|moves|pause|large|wake|share):' answers.txt | sed 's/^/  /'

# What the machine takes away on its own: a thread per core that reads the
# clock and does nothing else - no allocation, so no collection - for a
# second, and the longest gap any of them saw between two reads. A stop
# that meets such a gap lasts it, and nothing in the runtime shortens it:
# on a twelve-core Windows VM this read 23 to 64 ms, where the longest
# second stops measured 13 to 45.
step "the machine alone: a thread per core reading the clock, no collector"
cat > machine.iyi <<'IYI'
@[Unsafe("each thread writes its longest clock gap into its own word of a native-mapped page, so no allocation or collector touches the measurement")]
class Gaps
  @@page : UInt64 = 0_u64

  def self.setup(length : UInt64) : Nil
    page = 0_u64
    failed = false
    {% if flag?(:win32) %}
      page = LibC.VirtualAlloc(nil, length, 0x3000_i32, 4_i32).address
      failed = page == 0_u64
    {% elsif flag?(:darwin) %}
      page = LibC.mmap(Pointer(Void).new(0_u64), length, 3, 0x1002, -1, 0_i64).address
      failed = page == 0xFFFFFFFFFFFFFFFF_u64
    {% else %}
      mapped = __iyi_conc_syscall6(IYI_SYS_MMAP, 0_i64, length.to_i64, 3_i64, 34_i64, -1_i64, 0_i64)
      failed = mapped < 0_i64 && mapped >= -4095_i64
      page = mapped.unsafe_to_u64
    {% end %}
    if failed
      message = "FAIL: machine setup: the gap page could not be mapped\n"
      __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)
      __iyi_exit(76)
    end
    @@page = page
  end

  def self.slot(i : Int32) : Pointer(UInt64)
    Pointer(UInt64).new(@@page + i.to_u64 * 64_u64)
  end
end

def watch(index : Int32, deadline : UInt64) : Nil
  longest = 0_u64
  last = IyiMark.now_ns
  while last < deadline
    now = IyiMark.now_ns
    longest = now - last if now - last > longest
    last = now
  end
  Gaps.slot(index).value = longest
end

Gaps.setup(Program.args.size == 1 && Program.args[0] == "unmappable" ? 0x4000000000000000_u64 : 4096_u64)
count = IyiThread.core_count.to_i32
deadline = IyiMark.now_ns + 1000000000_u64
threads = [] of IyiThread
# Each thread's index is its block call's own: a captured local `k = i`
# reassigned by a `while` was one cell every thread read, and a late reader
# could see the next index (SPEC.md III.4.4 refuses it now).
(count - 1).times do |j|
  threads << IyiThread.start do
    watch(j + 1, deadline)
    nil
  end
end
watch(0, deadline)
threads.each { |t| t.join }
worst = 0_u64
i = 0
while i < count
  worst = Gaps.slot(i).value if Gaps.slot(i).value > worst
  i = i + 1
end
puts "machine: #{count} threads reading the clock for a second, the longest gap any saw #{(worst // 1000_u64).to_i64} us"
IYI
if ! "$IYI" build --release machine.iyi -o machine > build-machine.log 2>&1; then
  fail_build build-machine.log
fi
timeout -k 5 60 ./machine > machine.txt 2>&1
code=$?
if [ "$code" -ne 0 ]; then cat machine.txt; fail_for_status "$code" machine.txt; fi
if ! grep -q '^machine:' machine.txt; then echo "FAIL: machine setup: the measurement did not report its result"; cat machine.txt; exit 76; fi
grep '^machine:' machine.txt | sed 's/^/  /'
step "control: an unmappable machine-measurement page is a setup failure"
timeout -k 5 60 ./machine unmappable > machine-unmappable.txt 2>&1
code=$?
if [ "$code" -ne 76 ] || ! grep -Fxq "FAIL: machine setup: the gap page could not be mapped" machine-unmappable.txt; then
  echo "the machine page failure was not named as setup (exit $code):"; cat machine-unmappable.txt; fail_for_status "$code" machine-unmappable.txt
fi
printf '  exits 76 at "%s"\n' "FAIL: machine setup: the gap page could not be mapped"

# Report the first collection beside busy threads with and without helpers.
# The forced helper-hold proof below decides the wait defect; timings are
# measurements, not a pass/fail bound.
cat > crowded.iyi <<'IYI'
module crowded

class Flag
  getter stop : Atomic(Int64)
  getter collection_returned : Atomic(Int64)

  def initialize
    @stop = Atomic(Int64).new(0_i64)
    @collection_returned = Atomic(Int64).new(0_i64)
  end
end

def spin(flag : Flag) : Nil
  x = 0_i64
  while flag.stop.get == 0_i64
    x = x &+ 1
  end
end

{% if flag?(:ready_force) %}
IyiMark.auto = false
{% end %}
IyiMark.workers = 0_u64 if Program.args.size > 0 && Program.args[0] == "alone"
flag = Flag.new
spinners = [] of IyiThread
(IyiThread.core_count.to_i * 2).times { spinners << IyiThread.start { spin(flag) } }
# Under -Dready_force the copy holds each helper until this program releases
# it, and it releases them only once a collection has returned: a watcher
# waits for that, and fails by name if none returns in ten seconds.
{% if flag?(:ready_force) %}
watcher = IyiThread.start do
  deadline = IyiMark.now_ns + 10000000000_u64
  while flag.collection_returned.get == 0_i64 && IyiMark.now_ns < deadline
    IyiThread.yield_cpu
  end
  if flag.collection_returned.get == 0_i64
    print "FAIL: crowded setup: the triggering collection did not return while its helpers were held\n"
    __iyi_exit(76)
  end
  IyiMark.release_ready
  nil
end
{% end %}
{% if flag?(:ready_force) %}
before = IyiMark.collections
IyiMark.auto = true
{% end %}
started = IyiMark.now_ns
sum = 0_i64
300000.times do |i|
  a = Array(Int32).new(4, i)
  {% if flag?(:ready_force) %}
    # Only the allocating caller publishes this, after the triggering
    # allocation has returned, not while its collector still holds the lock.
    if IyiMark.collections > before && flag.collection_returned.get == 0_i64
      flag.collection_returned.set(1_i64)
    end
  {% end %}
  sum = sum + a[0].to_i64
end
took = IyiMark.now_ns - started
flag.stop.set(1_i64)
spinners.each { |thread| thread.join }
{% if flag?(:ready_force) %}
watcher.join
{% end %}
puts "crowded: #{took // 1000000_u64} ms, #{IyiMark.collections} collections, beside #{spinners.size} threads, #{sum}"
IYI
if ! "$IYI" build --release crowded.iyi -o crowded > build-crowded.log 2>&1; then
  fail_build build-crowded.log
fi
crowded_once() {
  timeout -k 5 120 "./$1" "$2" > crowded.txt 2>&1
  code=$?
  if [ "$code" -ne 0 ]; then cat crowded.txt; fail_for_status "$code" crowded.txt; fi
  ms="$(tr -d '\r' < crowded.txt | sed -n 's/^crowded: \([0-9]*\) ms, [1-9][0-9]* collections, .*$/\1/p')"
  beside="$(tr -d '\r' < crowded.txt | sed -n 's/^.* beside \([0-9]*\) threads.*$/\1/p')"
  [ -n "$ms" ] || { echo "FAIL: crowded setup: no collection or no answer"; cat crowded.txt; exit 76; }
}
step "the first collections beside threads computing on every core"
crowded_once crowded alone
alone="$ms"
crowded_once crowded helped
echo "  beside $beside threads computing: $ms ms with helpers, $alone ms with none"

# A buffer of references grown by `realloc` frees its old copy, and a mark
# beside the program may have that copy grayed and queued: it blackened the
# freed chunk, the sweep relinked it black, and the chunk's next object was
# born black outside any mark - never scanned by the next, which swept what
# only it held. Without the sweep's whitening, 13 runs of this in 20 lost
# leaves or died of a memory fault. Ten runs, each its own chance.
step "buffers grown by realloc beside the mark keep what they hold, ten runs"
cat > realloced.iyi <<'IYI'
@[Unsafe("the program grows buffers of objects with Pointer#malloc and realloc while the mark runs, the memory the collector must keep")]
module realloced

class Leaf
  getter v : Int64
  getter s : String

  def initialize(@v : Int64)
    @s = "L#{@v}"
  end
end

class Held
  getter buf : Pointer(Leaf)
  getter n : Int32
  getter base : Int64

  def initialize(@buf : Pointer(Leaf), @n : Int32, @base : Int64)
  end
end

seed = 12345_i64
keep = [] of Held
lost = 0
300.times do |round|
  seed = (seed * 1103515245 + 12345) % 2147483647
  n = 1 + (seed % 3000).to_i32
  cap = 1
  buf = Pointer(Leaf).malloc(1_u64)
  base = round.to_i64 * 10000
  i = 0
  while i < n
    if i >= cap
      cap = cap * 2
      buf = buf.realloc(cap.to_u64)
    end
    buf[i] = Leaf.new(base + i.to_i64)
    i += 1
  end
  keep << Held.new(buf, n, base)
  keep.shift if keep.size > 12
  keep.each do |h|
    h.n.times do |j|
      leaf = h.buf[j]
      lost += 1 if leaf.v != h.base + j.to_i64 || leaf.s != "L#{h.base + j.to_i64}"
    end
  end
end
puts "lost #{lost}"
exit(lost == 0 ? 0 : 1)
IYI
if ! "$IYI" build realloced.iyi -o realloced > build-realloced.log 2>&1; then
  fail_build build-realloced.log
fi
for run in 1 2 3 4 5 6 7 8 9 10; do
  timeout -k 5 120 ./realloced > realloced.txt 2>&1
  code=$?
  if [ "$code" -ne 0 ] || ! grep -qx "lost 0" realloced.txt; then
    echo "  run $run of 10 lost what a realloc'd buffer held:"; tail -3 realloced.txt; fail_control "$code" realloced.txt
  fi
done
echo "  ten runs of three hundred realloc'd buffers, every leaf intact"

# A chunk `free` hands back goes on this thread's own list, and a pause
# drops every list: the sweep after it relinks the dropped chunks as dead.
# A thread stopped inside `free`, between the chunk's entry and its list -
# a suspend lands anywhere - put the chunk back after the pause, linked to
# the list it had read, while the sweep linked the same chunks into its
# batches. Handed out twice, one held a batch head's tagged word where its
# index goes, and the stamp wrote through it: this program faulted or lost
# a chunk in 25 runs of 30 here, and step 4's faulted in 3 of 1,600, each
# fault looked at on that store. A pause among the frees waits 2 ms for
# the helpers' sweep before the list is allocated from, which is what made
# it near certain.
step "small chunks freed in bursts across the pauses keep what was kept, ten runs"
cat > freed.iyi <<'IYI'
@[Unsafe("the program allocates raw chunks with Pointer#malloc and frees them with GC.free across the collector's pauses, then reads them back to see none was reused")]
module freed

import std/gc::{GC}

class Node
  getter link : Node?

  def initialize(@link : Node?)
  end
end

# Frees the aged chunks, the one at `first` before the rest (when it is 0 or
# more), and returns how many of their words the program left wrong.
def free_aged(aged : Pointer(Pointer(UInt64)), generation : UInt64, first : Int32) : Int32
  lost = 0
  if first >= 0
    chunk = aged[first]
    tag = generation.unsafe_shl(8_u64) | first.to_u64
    lost += 1 if chunk[0] != tag || chunk[255] != tag ^ 0x5A5A_u64
    GC.free(chunk.as(Void*))
  end
  j = 64
  while j > 0
    j -= 1
    next if j == first
    chunk = aged[j]
    tag = generation.unsafe_shl(8_u64) | j.to_u64
    lost += 1 if chunk[0] != tag || chunk[255] != tag ^ 0x5A5A_u64
    GC.free(chunk.as(Void*))
  end
  lost
end

# Past the stop's bound, so every mark goes beside the program and a
# helper's stop ends it, wherever this thread stands.
{% if flag?(:freed_force) %}
  IyiMark.auto = false
{% end %}
chain = nil.as(Node?)
i = 0
while i < 20000
  chain = Node.new(chain)
  i += 1
end
ring = Pointer(Pointer(UInt64)).malloc(4096_u64)
burst = Pointer(Pointer(UInt64)).malloc(64_u64)
# Chunks a mark kept, freed beside the lazy sweep of their arena: 2 KB
# each, a class nothing else here allocates, all in one arena.
aged = Pointer(Pointer(UInt64)).malloc(64_u64)
generation = 1_u64
j = 0
while j < 64
  chunk = Pointer(UInt64).malloc(256_u64)
  chunk[0] = generation.unsafe_shl(8_u64) | j.to_u64
  chunk[255] = chunk[0] ^ 0x5A5A_u64
  aged[j] = chunk
  j += 1
end
lost = 0
round = 0
{% if flag?(:freed_force) %}
  # Clear old debt before arming the look. Disable automatic collections while
  # setting up, then trigger exactly one lazy collection without allocating.
  # A sweep helper, never this thread, must publish the armed look.
  # Probe 44681170296: control and mutant matched 20 of 20 on each CI shape.
  forced_limit = IyiMark.now_ns + 5000000000_u64
  while IyiMark.freed_collecting?
    if IyiMark.now_ns >= forced_limit
      print "FAIL: freed: the previous collection did not finish within five seconds\n"
      __iyi_exit(76)
    end
    IyiThread.spin_pause
  end
  forced_arena = IyiHeap.arena_of(aged[0].address)
  IyiMark.collect
  IyiHeap.arm_look(forced_arena)
  forced_limit = IyiMark.now_ns + 5000000000_u64
  IyiHeap.allocated_word.value.set(IyiMark.budget)
  IyiMark.collect_if_due
  while IyiHeap.forced_look == 0_u64 && IyiMark.now_ns < forced_limit
    IyiThread.spin_pause
  end
  if IyiHeap.forced_look == 0_u64
    print "FAIL: freed: no sweep looked at a chunk the last mark kept within five seconds\n"
    __iyi_exit(76)
  end
  look = IyiHeap.forced_look
  first = -1
  j = 0
  while j < 64
    first = j if IyiHeap.head_of(forced_arena, aged[j].address) == look
    j += 1
  end
  if first < 0
    print "FAIL: freed: the sweep looked at a chunk the last mark kept that is not one of the aged ones\n"
    __iyi_exit(76)
  end
  lost += free_aged(aged, generation, first)
  IyiMark.auto = true
  generation = generation &+ 1_u64
  j = 0
  while j < 64
    chunk = Pointer(UInt64).malloc(256_u64)
    chunk[0] = generation.unsafe_shl(8_u64) | j.to_u64
    chunk[255] = chunk[0] ^ 0x5A5A_u64
    aged[j] = chunk
    j += 1
  end
{% end %}
while round < 200000
  j = 0
  while j < 64
    burst[j] = Pointer(UInt64).malloc(2_u64)
    j += 1
  end
  epoch = IyiMark.epoch
  j = 0
  while j < 64
    GC.free(burst[j].as(Void*))
    j += 1
  end
  if IyiMark.epoch != epoch
    # The pause just past dropped every list, and the helpers sweep: 2 ms
    # before the list is allocated from. In it the aged chunks - the mark
    # that just ended kept them - are checked and freed, all at once, as
    # soon as a slice of their arena is seen in flight or 5 ms have gone.
    until_ns = IyiMark.now_ns + 2000000_u64
    watch_ns = IyiMark.now_ns + 5000000_u64
    arena = IyiHeap.arena_of(aged[0].address)
    while IyiMark.now_ns < watch_ns && IyiHeap.read64(arena + IyiHeap::OFF_SWEEPING) != IyiMark.epoch
    end
    lost += free_aged(aged, generation, -1)
    while IyiMark.now_ns < until_ns
    end
    generation = generation &+ 1_u64
    j = 0
    while j < 64
      chunk = Pointer(UInt64).malloc(256_u64)
      chunk[0] = generation.unsafe_shl(8_u64) | j.to_u64
      chunk[255] = chunk[0] ^ 0x5A5A_u64
      aged[j] = chunk
      j += 1
    end
  end
  slot = round % 4096
  if round >= 4096
    old = ring[slot]
    lost += 1 if old[0] != (round - 4096).to_u64 || old[1] != (round - 4096).to_u64 &+ 7_u64
  end
  kept = Pointer(UInt64).malloc(2_u64)
  kept[0] = round.to_u64
  kept[1] = round.to_u64 &+ 7_u64
  ring[slot] = kept
  round += 1
end
count = 0
node = chain
while node
  count += 1
  node = node.link
end
puts "lost #{lost + 20000 - count}"
exit(lost == 0 && count == 20000 ? 0 : 1)
IYI
if ! "$IYI" build freed.iyi -o freed > build-freed.log 2>&1; then
  fail_build build-freed.log
fi
# Every shape runs the bursts, darwin included: the macOS 15 runner this gate
# runs on (six cores) ended each of ten runs in 1 to 4 s with every kept chunk
# intact (probe/rl-concmark, 2026-11-19, job 135912015082 and 135912015440).
for run in 1 2 3 4 5 6 7 8 9 10; do
  timeout -k 5 120 ./freed > freed.txt 2>&1
  code=$?
  if [ "$code" -ne 0 ] || ! grep -qx "lost 0" freed.txt; then
    echo "  run $run of 10 lost a chunk kept beside chunks freed (exit $code):"; tail -3 freed.txt; fail_control "$code" freed.txt
  fi
done
echo "  ten runs of 200,000 bursts of frees, every kept chunk intact"

# A sweep may read a kept chunk while that chunk is being freed. The armed
# copy publishes that exact look and holds it until the free announces itself
# or changes the entry. The unarmed runs exercise the same copy without a
# clock-decided widening window.
step "chunks the last mark kept, freed beside the sweep, ten runs"
mkdir -p widened/iyi
cp "$REPO"/src/iyi/*.iyi widened/iyi/
# Armed by the program
# (`IyiHeap.arm_look`, on the aged chunks' arena), the first such look publishes
# its chunk and holds it by words until the program's free of that chunk
# announces itself on the slice's claim (`note_free_waiting`, at the top of
# free_unswept), or the entry changes. Five seconds without either is named.
# The park in free_unswept's wait under the bracket (prelude L4380-4389) is not
# forced here; the gate does not prove it.
awk 'function forced() {
    print "      # Copy only (concurrent_mark freed proof): the first kept chunk a sweep looks at in the armed arena is published"
    print "      # here, and the look holds until its free says it is waiting, or the entry of that chunk changes."
    print "      @[UnsafeReach(\"copy-only: the look words, set and read through their addresses\")]"
    print "      @@forced_on : UInt64 = 0_u64"
    print "      @[UnsafeReach(\"copy-only: the look words, set and read through their addresses\")]"
    print "      @@forced_arena : UInt64 = 0_u64"
    print "      @[UnsafeReach(\"copy-only: the look words, set and read through their addresses\")]"
    print "      @@forced_look : UInt64 = 0_u64"
    print "      @[UnsafeReach(\"copy-only: the look words, set and read through their addresses\")]"
    print "      @@forced_waiting : UInt64 = 0_u64"
    print ""
    print "      def self.arm_look(arena : UInt64) : Nil"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@forced_arena).address).value.set(arena)"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@forced_on).address).value.set(1_u64)"
    print "      end"
    print ""
    print "      def self.look_on_helper? : Bool"
    print "        @@cache == 0_u64"
    print "      end"
    print ""
    print "      def self.look_armed_in?(arena : UInt64) : Bool"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@forced_on).address).value.get != 0_u64 && Pointer(Atomic(UInt64)).new(pointerof(@@forced_arena).address).value.get == arena"
    print "      end"
    print ""
    print "      def self.forced_look : UInt64"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@forced_look).address).value.get"
    print "      end"
    print ""
    print "      def self.publish_look(chunk : UInt64) : Nil"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@forced_look).address).value.set(chunk)"
    print "      end"
    print ""
    print "      def self.forced_waiting : UInt64"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@forced_waiting).address).value.get"
    print "      end"
    print ""
    print "      def self.note_free_waiting(head : UInt64) : Nil"
    print "        if Pointer(Atomic(UInt64)).new(pointerof(@@forced_on).address).value.get != 0_u64"
    print "          Pointer(Atomic(UInt64)).new(pointerof(@@forced_waiting).address).value.set(head)"
    print "        end"
    print "      end"
    print ""
  }
  /^      (@\[Effect\([a-z_:]+\)\]; )?def self\.free\(pointer : Void\*\) : Nil$/ { forced(); declared++ }
  /^      (@\[Effect\([a-z_:]+\)\]; )?def self\.helper_main\(seen : UInt64\) : Nil$/ {
    print "      def self.freed_collecting? : Bool"
    print "        @@collecting"
    print "      end"
    print ""
    mark_declared++
  }
  /^      def self\.free_unswept\(arena : UInt64, head : UInt64, slot : UInt64, table : Pointer\(UInt64\), index : Int32\) : Nil$/ { print; print "        note_free_waiting(head)"; noted++; next }
  /^      def self\.sweep_slice\(arena : UInt64, span : UInt64\) : UInt64$/ { in_sweep = 1; sweep_methods++ }
  in_sweep && /^          word = IyiHeap\.read8\(byte\)$/ { print
    print "          if chunk >= 1024_u64 && word & IyiHeap::EPOCH_FLAG != epoch && word & IyiHeap::FREE_FLAG == 0 && IyiHeap.read8(mark) != WHITE"
    print "            if IyiHeap.look_armed_in?(arena) && IyiHeap.forced_look == 0_u64"
    print "              unless IyiHeap.look_on_helper?"
    print "                message = \"freed: the armed look ran on an allocating thread, not a helper\\n\""
    print "                __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "                __iyi_exit(76)"
    print "              end"
    print "              IyiHeap.publish_look(cursor)"
    print "              look_limit = IyiMark.now_ns &+ 5000000000_u64"
    print "              while IyiHeap.read8(byte) == word && IyiHeap.forced_waiting != cursor && IyiMark.now_ns < look_limit"
    print "                spin_pause"
    print "              end"
    print "              if IyiHeap.read8(byte) == word && IyiHeap.forced_waiting != cursor"
    print "                __iyi_write(2, \"freed: the sweep held a chunk the last mark kept for five seconds, and no free came\\n\".to_unsafe.as(Void*), 84_u64)"
    print "                __iyi_exit(76)"
    print "              end"
    print "              if IyiHeap.read8(byte) != word"
    print "                __iyi_write(2, \"freed: a chunk the last mark kept was freed while the sweep looked at it\\n\".to_unsafe.as(Void*), 73_u64)"
    print "                __iyi_exit(1)"
    print "              end"
    print "            end"
    print "          end"
    found++; next }
  in_sweep && /^      end$/ { in_sweep = 0 }
  { print } END { if (declared != 1 || mark_declared != 1 || noted != 1 || sweep_methods != 1 || found != 1 || in_sweep) exit 3 }' "$REPO/src/iyi/prelude.iyi" > widened/iyi/prelude.iyi || { echo "the sweep's look or the free this step arms is missing or ambiguous"; exit 76; }
if ! IYI_PATH="$WORK/widened${PSEP}$REPO/src" "$IYI" build freed.iyi -o freed-widened > build-widened.log 2>&1; then
  fail_build build-widened.log
fi
for run in 1 2 3 4 5 6 7 8 9 10; do
  timeout -k 5 120 ./freed-widened > widened.txt 2>&1
  code=$?
  if [ "$code" -ne 0 ] || ! grep -qx "lost 0" widened.txt; then
    echo "  run $run of 10 beside the widened sweep lost a chunk or saw a free land (exit $code):"; tail -3 widened.txt; fail_control "$code" widened.txt
  fi
done
echo "  ten runs, no free inside the sweep's look at a kept chunk, every chunk intact"

step "failure proof: the armed look held for the program's free of its chunk, with that free made by the locked path"
if ! IYI_PATH="$WORK/widened${PSEP}$REPO/src" "$IYI" build freed.iyi -Dfreed_force -o freed-armed > build-armed.log 2>&1; then
  fail_build build-armed.log
fi
timeout -k 5 120 ./freed-armed > armed.txt 2>&1
code=$?
if [ "$code" -ne 0 ] || ! grep -qx "lost 0" armed.txt; then
  echo "the hook alone, armed, did not keep every chunk (exit $code):"; tail -3 armed.txt; fail_control "$code" armed.txt
fi
echo "  the hook alone, armed, exits 0: $(grep -m1 '^lost' armed.txt)"
step "control: a sweep look outside the aged set is a setup failure"
awk '$0 == "  look = IyiHeap.forced_look" { in_selection = 1; starts++ }
  in_selection && $0 == "  if first < 0" { print "  first = -1"; found++ }
  in_selection && $0 == "  lost += free_aged(aged, generation, first)" { in_selection = 0; ends++ }
  { print } END { if (starts != 1 || ends != 1 || found != 1 || in_selection) exit 3 }' freed.iyi > freed-premise.iyi || { echo "the aged-set premise is missing or ambiguous"; exit 76; }
if ! IYI_PATH="$WORK/widened${PSEP}$REPO/src" "$IYI" build freed-premise.iyi -Dfreed_force -o freed-premise > build-freed-premise.log 2>&1; then
  fail_build build-freed-premise.log
fi
timeout -k 5 120 ./freed-premise > freed-premise.txt 2>&1
code=$?
if [ "$code" -ne 76 ] || ! grep -Fxq "FAIL: freed: the sweep looked at a chunk the last mark kept that is not one of the aged ones" freed-premise.txt; then
  echo "the aged-set premise was not reported as setup failure (exit $code):"; tail -3 freed-premise.txt; fail_for_status "$code" freed-premise.txt
fi
printf '  exits 76 at "%s"\n' "FAIL: freed: the sweep looked at a chunk the last mark kept that is not one of the aged ones"

step "failure proof: a chunk the sweep has not reached, freed with no lock, is freed inside the sweep's look"
mkdir -p unlocked/iyi
cp "$REPO"/src/iyi/*.iyi unlocked/iyi/
awk '/^      (@\[Effect\([a-z_:]+\)\]; )?def self\.free\(pointer : Void\*\) : Nil$/ { in_free = 1; methods++ }
  in_free && /^            free_unswept\(arena, head, slot, table, index\)$/ { print "            list_freed(arena, head, slot, table, index)"; found++; next }
  in_free && /^      end$/ { in_free = 0 }
  { print } END { if (methods != 1 || found != 1 || in_free) exit 3 }' \
  widened/iyi/prelude.iyi > unlocked/iyi/prelude.iyi || { echo "the free this proof puts back is not in the prelude any more"; exit 76; }
if ! IYI_PATH="$WORK/unlocked${PSEP}$REPO/src" "$IYI" build freed.iyi -Dfreed_force -o freed-unlocked > build-unlocked.log 2>&1; then
  fail_build build-unlocked.log
fi
timeout -k 5 120 ./freed-unlocked > unlocked.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || ! grep -Fxq "freed: a chunk the last mark kept was freed while the sweep looked at it" unlocked.txt; then
  echo "the free with no lock was not seen inside the sweep's look (exit $code):"; tail -3 unlocked.txt; fail_for_status "$code" unlocked.txt
fi
printf '  exits 1 at "%s"\n' "freed: a chunk the last mark kept was freed while the sweep looked at it"

# Copy only: each helper that takes a mark permit waits in its drain until the
# program releases the move, so the payload the program moves is still white.
# The hook changes no runtime decision; with it the move is forced, and the
# proofs below no longer depend on whether the marker reached the tail first.
hold_moves() {
  awk 'function forced() {
      print "      # Copy only (concurrent_mark moves proof): helpers wait in drain until the program releases its move."
      print "      @[UnsafeReach(\"copy-only: the move hold word, set and read through its address\")]"
      print "      @@forced_move : UInt64 = 0_u64"
      print ""
      print "      def self.hold_move : Nil"
      print "        Pointer(Atomic(UInt64)).new(pointerof(@@forced_move).address).value.set(1_u64)"
      print "      end"
      print ""
      print "      def self.release_move : Nil"
      print "        Pointer(Atomic(UInt64)).new(pointerof(@@forced_move).address).value.set(0_u64)"
      print "      end"
      print ""
      print "      def self.forced_move_hold? : Bool"
      print "        Pointer(Atomic(UInt64)).new(pointerof(@@forced_move).address).value.get != 0_u64"
      print "      end"
      print ""
    }
    /^      (@\[Effect\([a-z_:]+\)\]; )?def self\.helper_main\(seen : UInt64\) : Nil$/ { forced(); declared++; in_helper = 1 }
    in_helper && /^            IyiHeap\.write64\(w \+ W_BLACK, drain\(w\)\)$/ {
      print "            move_limit = IyiMark.now_ns &+ 10000000000_u64"
      print "            while forced_move_hold?"
      print "              if IyiMark.now_ns >= move_limit"
      print "                message = \"FAIL: moves: the helper was held past ten seconds\\n\""
      print "                __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
      print "                __iyi_exit(76)"
      print "              end"
      print "              IyiThread.park_if_requested"
      print "              spin_pause"
      print "            end"
      print; held++; next
    }
    in_helper && /^      end$/ { in_helper = 0 }
    { print } END { if (declared != 1 || held != 1 || in_helper) exit 3 }' "$1" > "$2" || { echo "the helper's drain this proof holds is missing or ambiguous"; exit 76; }
}

step "the moves beside the program, forced: every round's payload white at its move"
mkdir -p moves-held/iyi
cp "$REPO"/src/iyi/*.iyi moves-held/iyi/
hold_moves "$REPO/src/iyi/prelude.iyi" moves-held/iyi/prelude.iyi
if ! IYI_PATH="$WORK/moves-held${PSEP}$REPO/src" "$IYI" build --release -Dmove_force "$REPO/bench/concurrent_mark.iyi" -o moves-held-run > build-moves-held.log 2>&1; then
  fail_build build-moves-held.log
fi
timeout -k 5 300 ./moves-held-run > moves-held.txt 2>&1
code=$?
if [ "$code" -ne 0 ] || ! grep -q '^moves: 24 of 24 rounds moved a payload' moves-held.txt; then
  echo "the forced moves did not hold (exit $code):"; tail -3 moves-held.txt; fail_control "$code" moves-held.txt
fi
echo "  the hook alone, exits 0: $(grep -m1 '^moves:' moves-held.txt | cut -c1-80)"

step "failure proof: a barrier that shades nothing loses the moved payload"
mkdir -p patched/iyi
cp "$REPO"/src/iyi/*.iyi patched/iyi/
awk '/^      def self\.barrier_word\(word : UInt64\) : Nil$/ { in_barrier_word = 1; methods++ }
  in_barrier_word && /^        return unless Pointer\(Atomic\(UInt8\)\)\.new\(mark\)\.value\.compare_and_set\(WHITE\.unsafe_to_u8, GRAY\.unsafe_to_u8\)\[1\]$/ { print "        return # the barrier shades nothing"; found++; next }
  in_barrier_word && /^      end$/ { in_barrier_word = 0 }
  { print } END { if (methods != 1 || found != 1 || in_barrier_word) exit 3 }' "$REPO/src/iyi/prelude.iyi" > patched/iyi/prelude.iyi.shade || { echo "the barrier shading anchor is missing or ambiguous"; exit 76; }
hold_moves patched/iyi/prelude.iyi.shade patched/iyi/prelude.iyi
if ! IYI_PATH="$WORK/patched${PSEP}$REPO/src" "$IYI" build --release -Dmove_force "$REPO/bench/concurrent_mark.iyi" -o nobarrier > build-nobarrier.log 2>&1; then
  fail_build build-nobarrier.log
fi
timeout -k 5 300 ./nobarrier > nobarrier.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || ! grep -Eq "^FAIL: round [0-9]+: (the payload moved into a black holder under the mark was freed: the barrier lost it|the payload's seed is -?[0-9]+ rather than -?[0-9]+: its chunk was reused, the barrier lost it)$" nobarrier.txt; then
  echo "the payload check did not fire (exit $code):"; tail -3 nobarrier.txt; fail_for_status "$code" nobarrier.txt
fi
printf '  exits 1 at "%s"\n' "$(grep -m1 'the barrier lost it' nobarrier.txt)"

mkdir -p stray/iyi
cp "$REPO"/src/iyi/*.iyi stray/iyi/
make_stray_copy() {
  awk '$0 ~ /^      (@\[Effect\([a-z_:]+\)\]; )?def self\.barrier\(address : UInt64, words : UInt64\) : Nil$/ { in_barrier = 1; methods++ }
    in_barrier && $0 == "        return if LibIyiGCTable.__iyi_marking == 0_u8" { guards++; next }
    in_barrier && $0 == "      end" { in_barrier = 0 }
    { print } END { if (methods != 1 || guards != 1 || in_barrier) exit 3 }' "$1" > "$2" || {
      echo "FAIL: gate setup: the stray barrier method or guard is missing or ambiguous"
      return 76
    }
}
step "controls: the stray-barrier splice rejects missing and duplicate guards"
printf '%s\n' '      def self.barrier(address : UInt64, words : UInt64) : Nil' '      end' > stray-missing.iyi
printf '%s\n' '      def self.barrier(address : UInt64, words : UInt64) : Nil' \
  '        return if LibIyiGCTable.__iyi_marking == 0_u8' \
  '        return if LibIyiGCTable.__iyi_marking == 0_u8' '      end' > stray-duplicate.iyi
for shape in missing duplicate; do
  make_stray_copy "stray-$shape.iyi" "stray-$shape.out" > "stray-$shape.txt" 2>&1
  code=$?
  if [ "$code" -ne 76 ] || ! grep -Fxq "FAIL: gate setup: the stray barrier method or guard is missing or ambiguous" "stray-$shape.txt"; then
    echo "the stray splice accepted $shape guards (exit $code):"; cat "stray-$shape.txt"; fail_for_status "$code" "stray-$shape.txt"
  fi
  printf '  exits 76 at "%s"\n' "FAIL: gate setup: the stray barrier method or guard is missing or ambiguous"
done
step "failure proof: a barrier that shades after its mark ended loses what the holder held"
make_stray_copy "$REPO/src/iyi/prelude.iyi" stray/iyi/prelude.iyi.stray || exit "$?"
hold_moves stray/iyi/prelude.iyi.stray stray/iyi/prelude.iyi
if ! IYI_PATH="$WORK/stray${PSEP}$REPO/src" "$IYI" build --release -Dmove_force "$REPO/bench/concurrent_mark.iyi" -o straybarrier > build-stray.log 2>&1; then
  fail_build build-stray.log
fi
timeout -k 5 300 ./straybarrier > stray.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || ! grep -Fxq "FAIL: stray: a barrier run after its mark had ended left the holder gray, and the next mark swept the payload it held" stray.txt; then
  echo "the stray barrier check did not fire (exit $code):"; tail -3 stray.txt; fail_for_status "$code" stray.txt
fi
printf '  exits 1 at "%s"\n' "$(grep -m1 'stray: a barrier run after' stray.txt)"

step "control: a held mark keeps the outgrown block mapped"
mkdir -p held/iyi
cp "$REPO"/src/iyi/*.iyi held/iyi/
# The closer of a concurrent mark is the only thing that finishes one (the
# `finish_concurrent` call in helper_main). The hook holds it while the
# program says so, so the mark is still running when the program's realloc
# frees the old block. The copy's only change is the hold: with the guard
# in place the block stays mapped, and the held rounds say so. The original
# finish call is emitted by the unconditional print below. Do not print it
# in the hook too: two finishes corrupt the next mark.
awk 'function forced() {
    print "      # Copy only (concurrent_mark: the unmapped proof): the closer waits while a proof holds its mark open."
    print "      @[UnsafeReach(\"copy-only: the closer hold word, set and read through its address\")]"
    print "      @@forced_hold : UInt64 = 0_u64"
    print ""
    print "      def self.hold_mark : Nil"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@forced_hold).address).value.set(1_u64)"
    print "      end"
    print ""
    print "      def self.release_mark : Nil"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@forced_hold).address).value.set(0_u64)"
    print "      end"
    print ""
    print "      def self.forced_hold? : Bool"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@forced_hold).address).value.get != 0_u64"
    print "      end"
    print ""
  }
  /^      (@\[Effect\([a-z_:]+\)\]; )?def self\.helper_main\(seen : UInt64\) : Nil$/ { forced(); declared++; in_helper = 1 }
  in_helper && /^              seen = finish_concurrent$/ {
    print "              hold_limit = IyiMark.now_ns &+ 10000000000_u64"
    print "              while IyiMark.forced_hold?"
    print "                if IyiMark.now_ns >= hold_limit"
    print "                  message = \"FAIL: large: the closer was held past ten seconds\\n\""
    print "                  __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "                  __iyi_exit(76)"
    print "                end"
    print "                spin_pause"
    print "              end"
    hooked++ }
  in_helper && /^      end$/ { in_helper = 0 }
  { print } END { if (declared != 1 || hooked != 1 || in_helper) exit 3 }' "$REPO/src/iyi/prelude.iyi" > held/iyi/prelude.iyi || { echo "the closer's finish or helper_main is missing or ambiguous"; exit 76; }
if ! IYI_PATH="$WORK/held${PSEP}$REPO/src" "$IYI" build --release -Dunmapped_force "$REPO/bench/concurrent_mark.iyi" -o held-run > build-held.log 2>&1; then
  fail_build build-held.log
fi
timeout -k 5 300 ./held-run > held.txt 2>&1
code=$?
if [ "$code" -ne 0 ] || ! grep -q "^large: 8 of 8 blocks outgrown under a running mark stayed mapped beside the helpers, and [0-8] were freed after$" held.txt; then
  echo "the held rounds did not keep the block mapped (exit $code):"; tail -3 held.txt; fail_control "$code" held.txt
fi
echo "  the hook alone, exits 0: $(grep -m1 '^large: 8 of 8' held.txt)"
# Separate copies keep the move and large-block holds independent. Each
# invocation forces one named premise false and requires its exact sentence.
step "controls: benchmark premises fail as setup, not as mutant catches"
awk '/^  def busy_until_stopped : Nil$/ { in_busy = 1; busy_methods++ }
  in_busy && /^  end$/ { in_busy = 0; in_main = 1; expect_index = 1; print; next }
  in_main && expect_index && /^[[:space:]]*$/ { print; next }
  in_main && expect_index && $0 != "  index = 0" { bad_index++ }
  in_main && $0 == "  index = 0" {
    indexes++
    if (expect_index) { print "  premise = Program.args.size > 0 ? Program.args[0] : \"\""; init++; expect_index = 0 }
  }
  in_main && $0 == "  small_live = IyiMark.bytes_marked" {
    print; print "  small_live = 2097153_u64 if premise == \"small-live\""; small_live++; next
  }
  in_main && $0 == "  small_beside = IyiMark.concurrent_collections - small_beside" {
    print; print "  small_collections = 0_u64 if premise == \"small-none\""; small_none++; next
  }
  in_main && $0 == "  while round < 24" {
    print "  while round < (premise == \"move-none\" ? 0 : 24)"; move_none++; next
  }
  in_main && $0 == "    marking = marking && IyiMark.marking? && IyiMark.colour(holder.object_id.to_u64) == IyiMark::BLACK && payload_white" {
    print; print "    marking = false if premise == \"move-white\""; move_white++; next
  }
  in_main && $0 == "  concurrent = IyiMark.concurrent_collections - concurrent_before" {
    print; print "  concurrent = 0_u64 if premise == \"concurrent-none\""; concurrent++; next
  }
  in_main && $0 == "  large_rounds = 8" {
    print; print "  large_rounds = 0 if premise == \"large-count\""; large_rounds++; next
  }
  in_main && $0 == "    if marking && IyiMark.marking?" {
    print "    marking = false if premise == \"large-mark\""; large_mark++
  }
  in_main && /setup_fail\("large: #\{large_under_mark\}/ {
    print "    large_under_mark = 0 if premise == \"large-count\""; large_count++
  }
  in_main && $0 == "    asked_helpers = IyiMark.beside_helpers" {
    print; print "    asked_helpers = 0_u64 if premise == \"boost-none\""; boost_none++; next
  }
  in_main && /setup_fail\("wake boost: the pool started/ {
    boost_pool += gsub(/if IyiWorkers\.started\?$/, "if IyiWorkers.started? || premise == \"boost-pool\"")
  }
  in_main && $0 == "  cores = IyiThread.core_count" {
    print; print "  cores = 2_u64 if premise == \"share-cores\" || premise == \"pool-cores\""; cores++; next
  }
  in_main && $0 == "    Busy.setup(4096_u64)" {
    print "    Busy.setup(premise == \"busy-page\" ? 0x4000000000000000_u64 : 4096_u64)"; busy_page++; next
  }
  in_main && /setup_fail\("share: no mark ran/ { print "    marked = false if premise == \"share-mark\""; share++ }
  in_main && /setup_fail\("idle pool: no mark ran/ { print "    marked = false if premise == \"idle-mark\""; idle++ }
  in_main && $0 == "      busy_waiting = IyiScheduler.waiting_threads" {
    print; print "      busy_waiting = 1_u64 if premise == \"busy-wait\""; busy_wait++; next
  }
  in_main && $0 == "      busy_arrived = Busy.arrived.value.get" {
    print; print "      busy_arrived = 0_u64 if premise == \"busy-arrival\""; busy_arrival++; next
  }
  in_main && /setup_fail\("busy pool: no mark ran/ { print "    marked = false if premise == \"busy-mark\""; busy++ }
  in_main && /setup_fail\("the share proof needs three cores/ {
    share_cores += gsub(/unless /, "unless premise == \"pool-cores\" || ")
  }
  in_main && $0 == "  puts \"concurrent mark: every property held\"" { in_main = 0; ends++ }
  { print }
  END { if (busy_methods != 1 || ends != 1 || in_main || expect_index || bad_index || init != 1 || indexes != 2 || small_live != 1 || small_none != 1 || move_none != 1 || move_white != 1 || concurrent != 1 || large_rounds != 1 || large_mark != 1 || large_count != 1 || boost_none != 1 || boost_pool != 1 || cores != 1 || busy_page != 1 || share != 1 || idle != 1 || busy != 1 || busy_wait != 1 || busy_arrival != 1 || share_cores != 1) exit 3 }' \
  "$REPO/bench/concurrent_mark.iyi" > benchmark-premises.iyi || { echo "a benchmark premise anchor is missing or ambiguous"; exit 76; }
if ! IYI_PATH="$WORK/moves-held${PSEP}$REPO/src" "$IYI" build --release -Dmove_force benchmark-premises.iyi -o move-premises-run > build-move-premises.log 2>&1; then
  fail_build build-move-premises.log
fi
if ! IYI_PATH="$WORK/held${PSEP}$REPO/src" "$IYI" build --release -Dunmapped_force benchmark-premises.iyi -o large-premises-run > build-large-premises.log 2>&1; then
  fail_build build-large-premises.log
fi
premises="small-live small-none move-white move-none concurrent-none large-mark large-count busy-page share-mark idle-mark busy-mark busy-wait busy-arrival share-cores pool-cores"
if [ "$PSEP" = ";" ]; then premises="$premises boost-pool boost-none"; fi
for premise in $premises; do
  case "$premise" in
    small-live) expected="FAIL: small: the live set is 2097153 bytes, not two thousand payloads: something else is still alive" ;;
    small-none) expected="FAIL: small: eight budgets of churn triggered no collection" ;;
    move-white) expected="FAIL: moves: the forced move did not find a white payload under a mark" ;;
    move-none) expected="FAIL: moves: no forced move ran under a mark" ;;
    concurrent-none) expected="FAIL: no collection ran beside the program across 24 rounds" ;;
    large-mark) expected="FAIL: large: the held round's mark was not running when its block was outgrown" ;;
    large-count) expected="FAIL: large: 0 of 0 held rounds reached the check, not 8" ;;
    boost-pool) expected="FAIL: wake boost: the pool started before the count, so every thread has the boost off" ;;
    boost-none) expected="FAIL: wake boost: no mark beside the program asked for helpers" ;;
    busy-page) expected="FAIL: share: the busy threads flag page could not be mapped" ;;
    share-mark) expected="FAIL: share: no mark ran beside the busy threads within ten seconds" ;;
    idle-mark) expected="FAIL: idle pool: no mark ran beside the idle pool within ten seconds" ;;
    busy-mark) expected="FAIL: busy pool: no mark ran beside the busy pool within ten seconds" ;;
    busy-wait) expected="" ;;
    busy-arrival) expected="" ;;
    share-cores) expected="FAIL: the share proof needs three cores; this host has 2" ;;
    pool-cores) expected="FAIL: the idle and busy pool proofs need three cores; this host has 2" ;;
  esac
  case "$premise" in
    large-mark | large-count) runner=large-premises-run ;;
    *) runner=move-premises-run ;;
  esac
  timeout -k 5 300 "./$runner" "$premise" > "benchmark-premise-$premise.txt" 2>&1
  code=$?
  if [ "$premise" = busy-wait ]; then
    expected="$(grep -Em1 '^FAIL: busy pool: 1 of [1-9][0-9]* pool workers were still waiting after five seconds$' "benchmark-premise-$premise.txt" || true)"
  fi
  if [ "$premise" = busy-arrival ]; then
    expected="$(grep -Em1 '^FAIL: busy pool: 0 of [1-9][0-9]* pool tasks started within five seconds$' "benchmark-premise-$premise.txt" || true)"
  fi
  if [ "$code" -ne 76 ] || [ -z "$expected" ] || ! grep -Fxq "$expected" "benchmark-premise-$premise.txt"; then
    echo "the $premise benchmark premise did not fail as setup (exit $code):"; tail -3 "benchmark-premise-$premise.txt"; fail_for_status "$code" "benchmark-premise-$premise.txt"
  fi
  printf '  exits 76 at "%s"\n' "$expected"
done
step "failure proof: a large block outgrown under a mark, the mark held open by the copy's closer, is unmapped beside the helpers"
mkdir -p unmapped/iyi
cp held/iyi/*.iyi unmapped/iyi/
awk '
  /^      (@\[Effect\([a-z_:]+\)\]; )?def self\.free\(pointer : Void\*\) : Nil$/ { in_free = 1; methods++ }
  in_free && /^            free_large\(pointer\.address - HEADER\) if LibIyiGCTable\.__iyi_marking == 0_u8 && partition_free_large\(pointer\.address - HEADER - LARGE_HEAD\)$/ { print "            free_large(pointer.address - HEADER) if partition_free_large(pointer.address - HEADER - LARGE_HEAD)"; partitioned++; next }
  in_free && /^            free_large\(pointer\.address - HEADER\) if LibIyiGCTable\.__iyi_marking == 0_u8$/ { print "            free_large(pointer.address - HEADER)"; shared++; next }
  in_free && /^      end$/ { in_free = 0 }
  { print } END { if (methods != 1 || partitioned != 1 || shared != 1 || in_free) exit 3 }' \
  held/iyi/prelude.iyi > unmapped/iyi/prelude.iyi || { echo "the shared or partitioned guard is missing or ambiguous"; exit 76; }
if ! IYI_PATH="$WORK/unmapped${PSEP}$REPO/src" "$IYI" build --release -Dunmapped_force "$REPO/bench/concurrent_mark.iyi" -o unmapped-run > build-unmapped.log 2>&1; then
  fail_build build-unmapped.log
fi
timeout -k 5 300 ./unmapped-run > unmapped.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || ! grep -Fxq "FAIL: large: a block outgrown under a mark was unmapped beside the helpers" unmapped.txt; then
  echo "the large block check did not fire (exit $code):"; tail -3 unmapped.txt; fail_for_status "$code" unmapped.txt
fi
printf '  exits 1 at "%s"\n' "$(grep -Fx 'FAIL: large: a block outgrown under a mark was unmapped beside the helpers' unmapped.txt)"

step "failure proof: a sweep that never frees an outgrown large block, caught when all eight stay mapped under a mark"
mkdir -p leak/iyi
cp held/iyi/*.iyi leak/iyi/
awk '
  /^      def self\.sweep_large : Nil$/ { in_sweep = 1; methods++ }
  in_sweep && /^            IyiHeap\.free_large\(node \+ IyiHeap::LARGE_HEAD\)$/ { deleted++; next }
  in_sweep && /^      end$/ { in_sweep = 0 }
  { print } END { if (methods != 1 || deleted != 1 || in_sweep) exit 3 }' \
  held/iyi/prelude.iyi > leak/iyi/prelude.iyi || { echo "the sweep's large free is missing or ambiguous"; exit 76; }
if ! IYI_PATH="$WORK/leak${PSEP}$REPO/src" "$IYI" build --release -Dunmapped_force "$REPO/bench/concurrent_mark.iyi" -o leak-run > build-leak.log 2>&1; then
  fail_build build-leak.log
fi
timeout -k 5 300 ./leak-run > leak.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || ! grep -Fxq "FAIL: large: 8 of 8 outgrown blocks were never freed, 8 of them outgrown under a mark" leak.txt; then
  echo "the leak check did not fire (exit $code):"; tail -3 leak.txt; fail_for_status "$code" leak.txt
fi
printf '  exits 1 at "%s"\n' "FAIL: large: 8 of 8 outgrown blocks were never freed, 8 of them outgrown under a mark"
echo "  partial retention is conservative and is not judged: healthy held runs kept 0 or 1 of the 8 (observed)"

step "failure proof: a small live set given the thousand-object bound goes beside the program"
mkdir -p thousand/iyi
cp "$REPO"/src/iyi/*.iyi thousand/iyi/
awk '/^        (@\[Effect\([a-z_:]+\)\]; )?def self\.start_concurrent : Bool$/ { in_start = 1; methods++ }
  in_start && /drain_bounded\(w, IyiStat\.get\(IyiStat::KEPT\) < STW_MARK_SMALL \? STW_MARK_SMALL : STW_MARK_BOUND\)/ { found += gsub(/drain_bounded\(w, IyiStat\.get\(IyiStat::KEPT\) < STW_MARK_SMALL \? STW_MARK_SMALL : STW_MARK_BOUND\)/, "drain_bounded(w, STW_MARK_BOUND)") }
  in_start && /^        end$/ { in_start = 0 }
  { print } END { if (methods != 1 || found != 1 || in_start) exit 3 }' \
  "$REPO/src/iyi/prelude.iyi" > thousand/iyi/prelude.iyi || { echo "the bound this proof replaces is not in the prelude any more"; exit 76; }
if ! IYI_PATH="$WORK/thousand${PSEP}$REPO/src" "$IYI" build --release "$REPO/bench/concurrent_mark.iyi" -o thousand-run > build-thousand.log 2>&1; then
  fail_build build-thousand.log
fi
timeout -k 5 300 ./thousand-run > thousand.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || ! grep -Eq "^FAIL: small: [0-9]+ of [0-9]+ collections over [0-9]+ live bytes ran beside the program$" thousand.txt; then
  echo "the small live set check did not fire (exit $code):"; tail -3 thousand.txt; fail_for_status "$code" thousand.txt
fi
printf '  exits 1 at "%s"\n' "$(grep -m1 '^FAIL: small:' thousand.txt)"

# A mark beside the program that never ended (#149): on Windows at eight
# and twelve workers, a server whose every connection was a parallel task
# parked on its socket stopped collecting, and its heap grew until the
# machine ran out. The remainder round, which runs beside the program when
# the second stop retreats, stored the count of workers marking over the
# mutators' assists counted in, and no drain saw it reach zero again.
# bench/mark_stall.iyi is that server's shape. Its watchdog fails a run
# whose collections stand still while it allocates, and the runtime fails
# one whose count goes below zero. Ten seconds with the helpers the
# runtime gives it, and ten with one: helper 0 alone, the case in which
# helper 0 waiting past the next mark leaves nobody to drain it. Linux
# never showed the stall unwidened - twenty runs of fifteen seconds at
# twelve workers on master, 1,588 second stops retreated, none stalled.
# The proofs below force their interleavings with event acknowledgements.
step "marks beside twenty-four connections on twelve workers all end, with every helper and with one"
if ! "$IYI" build --release "$REPO/bench/mark_stall.iyi" -o stall > build-stall.log 2>&1; then
  fail_build build-stall.log
fi
for helpers in every one; do
  case "$helpers" in
    every) timeout -k 5 120 ./stall workers=12 seconds=10 > "stall-$helpers.txt" 2>&1 ;;
    one) timeout -k 5 120 ./stall workers=12 seconds=10 helpers=1 > "stall-$helpers.txt" 2>&1 ;;
  esac
  code=$?
  if [ "$code" -ne 0 ] || ! grep -q "every collection finished" "stall-$helpers.txt"; then
    echo "  with $helpers helper, exit $code:"; cat "stall-$helpers.txt"; fail_control "$code" "stall-$helpers.txt"
  fi
  echo "  with $helpers helper: $(grep '^collections:' "stall-$helpers.txt")"
done

# The copied runtime acknowledges its forced event. Producers keep allocating
# until that acknowledgement, with a deadline used only to name a hang.
cat > forced.iyi <<'IYI'
module forced
{% if flag?(:watch_libc_force) %}
  @[Unsafe("one libc call selects the libc thread-creation path for this copy")]
  @[Link("c")]
  lib LibWatchC
    fun getpid : Int32
  end
  LibWatchC.getpid
{% end %}

class Node
  getter value : Int64
  property next_node : Node?
  def initialize(@value : Int64, @next_node : Node?)
  end
end

class Flag
  getter ready : Atomic(Int32)
  getter go : Atomic(Int32)
  getter stop : Atomic(Int32)
  def initialize
    @ready = Atomic(Int32).new(0)
    @go = Atomic(Int32).new(0)
    @stop = Atomic(Int32).new(0)
  end
end

name = "forced"
Program.args.each do |argument|
  parts = argument.split('=')
  if parts.size == 2 && parts[0] == "name"
    name = parts[1]
  elsif parts.size == 2 && parts[0] == "helpers"
    IyiMark.workers = parts[1].to_i.to_u64
  elsif IyiMark.forced_setup_option(parts)
    nil
  else
    print "FAIL: forced: no option #{argument}\n"
    __iyi_exit(76)
  end
end
IyiMark.auto = false
flag = Flag.new
# This watchdog is a native helper with no collector registration. It
# reads only its mapped page, so it can name a phase even if a collector
# stops every registered thread while holding the runtime lock.
IyiMark.forced_watch(IyiMark.now_ns + 100000000000_u64,
  "FAIL: #{name}: fixture setup did not finish before the fixture deadline\n",
  "FAIL: #{name}: producers did not become ready before the fixture deadline\n",
  "FAIL: #{name}: the copy did not acknowledge before the fixture deadline\n",
  "FAIL: #{name}: producers did not stop after acknowledgement before the fixture deadline\n",
  "FAIL: #{name}: chain readback did not finish before the fixture deadline\n")
chain = nil.as(Node?)
i = 0
while i < 200000
  chain = Node.new(i.to_i64, chain)
  i += 1
end
IyiMark.forced_phase(1_u64)
producers = [] of IyiThread
2.times do
  producers << IyiThread.start do
    flag.ready.add(1)
    while flag.go.get == 0
      IyiThread.park_if_requested
      IyiThread.spin_pause
    end
    kept = 0_i64
    while flag.stop.get == 0
      node = Node.new(kept, nil)
      j = 1
      while j < 64
        node = Node.new(kept &+ j.to_i64, node)
        j += 1
      end
      kept = kept &+ node.value
    end
    {% if flag?(:shutdown_force) %}
      IyiMark.forced_trip
      while true
        IyiThread.park_if_requested
        IyiThread.yield_cpu
      end
    {% end %}
    nil
  end
end
limit = IyiMark.now_ns + 60000000000_u64
while flag.ready.get != 2
  if IyiMark.now_ns >= limit
    print "FAIL: #{name}: producers did not become ready within sixty seconds\n"
    __iyi_exit(76)
  end
  IyiThread.yield_cpu
end
IyiMark.forced_phase(2_u64)
{% if flag?(:stopped_force) %}
  IyiMark.arm_stop_hold
{% end %}
IyiMark.auto = true
flag.go.set(1)
limit = IyiMark.now_ns + 60000000000_u64
while !IyiMark.forced_acked?
  if IyiMark.now_ns >= limit
    print "FAIL: #{name}: the copy acknowledged nothing within sixty seconds, after #{IyiMark.collections} collections, #{IyiMark.concurrent_collections} of them beside the program\n"
    __iyi_exit(76)
  end
  IyiThread.yield_cpu
end
{% if flag?(:stopped_force) %}
  print "FAIL: #{name}: no producer collection stopped the other threads before acknowledgement\n"
  __iyi_exit(76)
{% end %}
IyiMark.forced_phase(3_u64)
flag.stop.set(1)
producers.each { |thread| thread.join }
IyiMark.forced_phase(4_u64)
count = 0
node = chain
while node
  count += 1
  node = node.next_node
end
{% if flag?(:watch_verdict_force) %}
  IyiMark.forced_trip
  IyiMark.forced_wait_verdict_claim
  count = 0
  IyiMark.forced_note_verdict_attempt
{% end %}
{% if flag?(:watch_race_force) %}
  IyiMark.forced_trip
  IyiMark.forced_wait_race_sample
{% end %}
IyiMark.forced_phase(5_u64)
if count != 200000
  print "FAIL: #{name}: the chain held #{count} of its 200000 nodes after the acknowledgement\n"
  __iyi_exit(1)
end
{% if flag?(:watch_race_force) %}
  IyiMark.forced_wait_race_loss
  puts "watchdog: completion won after the watchdog sampled the pending phase"
{% end %}
puts "forced: #{name} acknowledged"
IYI
add_forced_ack() {
  awk '/^    class IyiMark$/ { in_mark = 1; mark_classes++ }
    in_mark && /^      (@\[Effect\([a-z_:]+\)\]; )?def self\.helper_main\(seen : UInt64\) : Nil$/ {
      print "      @[UnsafeReach(\"copy-only: forced fixture acknowledgement\")]"
      print "      @@forced_ack : UInt64 = 0_u64"
      print "      def self.forced_ack : Nil"
      print "        Pointer(Atomic(UInt64)).new(pointerof(@@forced_ack).address).value.set(1_u64)"
      print "      end"
      print "      def self.forced_acked? : Bool"
      print "        Pointer(Atomic(UInt64)).new(pointerof(@@forced_ack).address).value.get != 0_u64"
      print "      end"
      print "      @[UnsafeReach(\"copy-only: unregistered fixture watchdog page\")]"
      print "      @@forced_watch : UInt64 = 0_u64"
      print "      @[UnsafeReach(\"copy-only: stopped-world control arm\")]"
      print "      @@forced_stop_armed : UInt64 = 0_u64"
      print "      def self.forced_watch(deadline : UInt64, setup : String, ready : String, acked : String, stopped : String, readback : String) : Nil"
      print "        page = forced_map(4096_u64, 1_u64)"
      print "        IyiHeap.write64(page + 16_u64, deadline)"
      print "        forced_slot(page, 0_u64, setup)"
      print "        forced_slot(page, 1_u64, ready)"
      print "        forced_slot(page, 2_u64, acked)"
      print "        forced_slot(page, 3_u64, stopped)"
      print "        forced_slot(page, 4_u64, readback)"
      print "        @@forced_watch = page"
      print "        IyiThread.forced_start_helper(forced_watch_entry, page)"
      print "        forced_setup_checked"
      print "      end"
      print "      {% if flag?(:watch_setup_force) %}"
      print "        @[UnsafeReach(\"copy-only: watchdog setup failure selector\")]"
      print "        @@forced_fail : UInt64 = 0_u64"
      print "        @[UnsafeReach(\"copy-only: watchdog setup trip\")]"
      print "        @@forced_setup_trip : UInt64 = 0_u64"
      print "      {% end %}"
      print "      def self.forced_setup_option(parts : Array(String)) : Bool"
      print "        {% if flag?(:watch_setup_force) %}"
      print "          return false unless parts.size == 2"
      print "          if parts[0] == \"trip\" && parts[1] == \"setup\""
      print "            @@forced_setup_trip = 1_u64"
      print "            return true"
      print "          end"
      print "          return false unless parts[0] == \"fail\""
      print "          step = 0_u64"
      print "          step = 1_u64 if parts[1] == \"page\""
      print "          step = 2_u64 if parts[1] == \"stack\""
      print "          step = 3_u64 if parts[1] == \"scratch\""
      print "          step = 4_u64 if parts[1] == \"tls\""
      print "          step = 5_u64 if parts[1] == \"clone\""
      print "          step = 6_u64 if parts[1] == \"libc\""
      print "          step = 7_u64 if parts[1] == \"thread\""
      print "          step = 8_u64 if parts[1] == \"tls-image\""
      print "          return false if step == 0_u64"
      print "          @@forced_fail = step"
      print "          true"
      print "        {% else %}"
      print "          false"
      print "        {% end %}"
      print "      end"
      print "      def self.forced_injected?(step : UInt64) : Bool"
      print "        {% if flag?(:watch_setup_force) %}"
      print "          @@forced_fail == step"
      print "        {% else %}"
      print "          false"
      print "        {% end %}"
      print "      end"
      print "      # The platform map without the runtime allocator fatal exit."
      print "      def self.forced_map(length : UInt64, step : UInt64) : UInt64"
      print "        bytes = forced_injected?(step) ? 0x4000000000000000_u64 : length"
      print "        {% if flag?(:darwin) %}"
      print "          page = LibC.mmap(Pointer(Void).new(0_u64), bytes, 3, 0x1002, -1, 0_i64).address"
      print "          forced_setup_failed(step) if page == 0xFFFFFFFFFFFFFFFF_u64"
      print "          page"
      print "        {% elsif flag?(:win32) %}"
      print "          page = LibC.VirtualAlloc(nil, bytes, 0x3000_i32, 4_i32).address"
      print "          forced_setup_failed(step) if page == 0_u64"
      print "          page"
      print "        {% else %}"
      print "          result = __iyi_conc_syscall6(IYI_SYS_MMAP, 0_i64, bytes.to_i64, 3_i64, 34_i64, -1_i64, 0_i64)"
      print "          forced_setup_failed(step) if result < 0 && result >= -4095"
      print "          result.to_u64"
      print "        {% end %}"
      print "      end"
      print "      def self.forced_setup_failed(step : UInt64) : NoReturn"
      print "        message = \"FAIL: watchdog setup: the watchdog page could not be mapped\\n\""
      print "        message = \"FAIL: watchdog setup: the watchdog stack could not be mapped\\n\" if step == 2_u64"
      print "        message = \"FAIL: watchdog setup: the watchdog tid scratch page could not be mapped\\n\" if step == 3_u64"
      print "        message = \"FAIL: watchdog setup: the watchdog TLS block could not be mapped\\n\" if step == 4_u64"
      print "        message = \"FAIL: watchdog setup: clone could not start the watchdog\\n\" if step == 5_u64"
      print "        message = \"FAIL: watchdog setup: libc could not start the watchdog\\n\" if step == 6_u64"
      print "        message = \"FAIL: watchdog setup: the executable has no TLS image\\n\" if step == 8_u64"
      print "        {% if flag?(:win32) %}"
      print "          message = \"FAIL: watchdog setup: CreateThread could not start the watchdog\\n\" if step == 7_u64"
      print "        {% else %}"
      print "          message = \"FAIL: watchdog setup: pthread_create could not start the watchdog\\n\" if step == 7_u64"
      print "        {% end %}"
      print "        __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
      print "        forced_exit76"
      print "      end"
      print "      def self.forced_setup_checked : Nil"
      print "        {% if flag?(:watch_setup_force) %}"
      print "          if @@forced_fail != 0_u64"
      print "            message = \"FAIL: watchdog setup: the requested failure is not on this launch path\\n\""
      print "            __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
      print "            forced_exit76"
      print "          end"
      print "          if @@forced_setup_trip != 0_u64"
      print "            forced_trip"
      print "            while true"
      print "              IyiThread.yield_cpu"
      print "            end"
      print "          end"
      print "        {% end %}"
      print "      end"
      print "      def self.forced_slot(page : UInt64, phase : UInt64, text : String) : Nil"
      print "        if text.bytesize > 504"
      print "          message = \"FAIL: forced: a watchdog sentence does not fit its slot\\n\""
      print "          __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
      print "          __iyi_exit(76)"
      print "        end"
      print "        slot = page + 512_u64 * (phase + 1_u64)"
      print "        IyiHeap.write64(slot, text.bytesize.to_u64)"
      print "        Pointer(UInt8).new(slot + 8_u64).copy_from(text.to_unsafe, text.bytesize)"
      print "      end"
      print "      def self.forced_watch_entry : UInt64"
      print "        proc = ->(page : UInt64) { IyiMark.forced_watch_main(page) }"
      print "        Pointer(UInt64).new(pointerof(proc).address).value"
      print "      end"
      print "      def self.forced_exit76 : NoReturn"
      print "        {% if flag?(:darwin) %}"
      print "          LibC._exit(76)"
      print "        {% elsif flag?(:win32) %}"
      print "          LibC.TerminateProcess(LibC.GetCurrentProcess, 76)"
      print "          while true"
      print "          end"
      print "        {% else %}"
      print "          __iyi_exit(76)"
      print "        {% end %}"
      print "      end"
      print "      # No line, heap allocation, park, or runtime-lock acquisition."
      print "      def self.forced_watch_main(page : UInt64) : Nil"
      print "        word = Pointer(Atomic(UInt64)).new(page)"
      print "        while true"
      print "          tripped = Pointer(Atomic(UInt64)).new(page + 8_u64).value.get != 0_u64"
      print "          if tripped || now_ns >= IyiHeap.read64(page + 16_u64)"
      print "            phase = word.value.get"
      print "            return if phase >= 5_u64"
      print "            {% if flag?(:watch_race_force) %}"
      print "              if phase == 4_u64"
      print "                Pointer(Atomic(UInt64)).new(page + 24_u64).value.set(1_u64)"
      print "                limit = now_ns &+ 10000000000_u64"
      print "                while word.value.get != 5_u64"
      print "                  if now_ns >= limit"
      print "                    message = \"FAIL: watchdog: the race control did not publish completion\\n\""
      print "                    __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
      print "                    forced_exit76"
      print "                  end"
      print "                  IyiThread.yield_cpu"
      print "                end"
      print "              end"
      print "            {% end %}"
      print "            unless word.value.compare_and_set(phase, 6_u64)[1]"
      print "              {% if flag?(:watch_race_force) %}"
      print "                Pointer(Atomic(UInt64)).new(page + 32_u64).value.set(1_u64) if phase == 4_u64 && word.value.get == 5_u64"
      print "              {% end %}"
      print "              next"
      print "            end"
      print "            {% if flag?(:watch_verdict_force) %}"
      print "              if phase == 4_u64"
      print "                Pointer(Atomic(UInt64)).new(page + 40_u64).value.set(1_u64)"
      print "                limit = now_ns &+ 10000000000_u64"
      print "                while Pointer(Atomic(UInt64)).new(page + 48_u64).value.get == 0_u64"
      print "                  if now_ns >= limit"
      print "                    message = \"FAIL: watchdog: the wrong-verdict control did not reach arbitration\\n\""
      print "                    __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
      print "                    forced_exit76"
      print "                  end"
      print "                  IyiThread.yield_cpu"
      print "                end"
      print "                message = \"watchdog: timeout claimed before the wrong readback verdict\\n\""
      print "                __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
      print "              end"
      print "            {% end %}"
      print "            slot = page + 512_u64 * (phase + 1_u64)"
      print "            __iyi_write(2, Pointer(Void).new(slot + 8_u64), IyiHeap.read64(slot))"
      print "            forced_exit76"
      print "          end"
      print "          return if word.value.get >= 5_u64"
      print "          IyiThread.yield_cpu"
      print "        end"
      print "      end"
      print "      def self.forced_phase(phase : UInt64) : Nil"
      print "        word = Pointer(Atomic(UInt64)).new(@@forced_watch)"
      print "        while true"
      print "          previous = word.value.get"
      print "          return if previous == 5_u64"
      print "          if previous == 6_u64"
      print "            IyiThread.yield_cpu"
      print "            next"
      print "          end"
      print "          return if word.value.compare_and_set(previous, phase)[1]"
      print "        end"
      print "      end"
      print "      def self.forced_trip : Nil"
      print "        Pointer(Atomic(UInt64)).new(@@forced_watch + 8_u64).value.set(1_u64)"
      print "      end"
      print "      {% if flag?(:watch_race_force) || flag?(:watch_verdict_force) %}"
      print "        def self.forced_wait_race_sample : Nil"
      print "          forced_wait_race_word(24_u64, \"FAIL: watchdog: the race control did not sample the pending phase\\n\")"
      print "        end"
      print "        def self.forced_wait_race_loss : Nil"
      print "          forced_wait_race_word(32_u64, \"FAIL: watchdog: the race control did not observe a lost claim\\n\")"
      print "        end"
      print "        def self.forced_wait_verdict_claim : Nil"
      print "          forced_wait_race_word(40_u64, \"FAIL: watchdog: the timeout did not claim the readback phase\\n\")"
      print "        end"
      print "        def self.forced_note_verdict_attempt : Nil"
      print "          Pointer(Atomic(UInt64)).new(@@forced_watch + 48_u64).value.set(1_u64)"
      print "        end"
      print "        def self.forced_wait_race_word(offset : UInt64, message : String) : Nil"
      print "          limit = now_ns &+ 10000000000_u64"
      print "          while Pointer(Atomic(UInt64)).new(@@forced_watch + offset).value.get == 0_u64"
      print "            if now_ns >= limit"
      print "              __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
      print "              __iyi_exit(76)"
      print "            end"
      print "            IyiThread.yield_cpu"
      print "          end"
      print "        end"
      print "      {% end %}"
      print "      def self.arm_stop_hold : Nil"
      print "        Pointer(Atomic(UInt64)).new(pointerof(@@forced_stop_armed).address).value.set(1_u64)"
      print "      end"
      print "      def self.forced_stop_hold(others : Int64) : Nil"
      print "        page = @@forced_watch"
      print "        return if page == 0_u64 || IyiThread.current_line == 0_u64"
      print "        return unless Pointer(Atomic(UInt64)).new(page).value.get == 2_u64"
      print "        armed = Pointer(Atomic(UInt64)).new(pointerof(@@forced_stop_armed).address)"
      print "        return unless armed.value.compare_and_set(1_u64, 2_u64)[1]"
      print "        if others < 2_i64"
      print "          message = \"FAIL: stopped: the producer did not stop both other fixture threads\\n\""
      print "          __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
      print "          forced_exit76"
      print "        end"
      print "        message = \"stopped: a producer held its collection after stopping the other registered threads\\n\""
      print "        __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
      print "        forced_trip"
      print "        while true"
      print "          IyiThread.yield_cpu"
      print "        end"
      print "      end"
      print "      def self.forced_bracket_hold(others : Int64) : Nil"
      print "        page = @@forced_watch"
      print "        return if page == 0_u64 || IyiThread.current_line == 0_u64"
      print "        return unless Pointer(Atomic(UInt64)).new(page).value.get == 2_u64"
      print "        if others < 1_i64"
      print "          message = \"FAIL: freed: the bracket collector did not stop the free thread\\n\""
      print "          __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
      print "          forced_exit76"
      print "        end"
      print "        message = \"freed: the bracket collector stopped the free thread and is held\\n\""
      print "        __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
      print "        forced_trip"
      print "        while true"
      print "          IyiThread.yield_cpu"
      print "        end"
      print "      end"
      print "      def self.forced_bracket_setup_hold : Nil"
      print "        page = @@forced_watch"
      print "        return if page == 0_u64"
      print "        return unless Pointer(Atomic(UInt64)).new(page).value.get == 0_u64"
      print "        message = \"freed: the bracket setup collection is held before return\\n\""
      print "        __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
      print "        forced_trip"
      print "        while true"
      print "          IyiThread.yield_cpu"
      print "        end"
      print "      end"
      found++
    }
    /^    fun exit\(status : Int32\) : NoReturn$/ { print; print "    fun _exit(status : Int32) : NoReturn"; darwin++; next }
    in_mark && /^      def self\.collect_locked\(eager : Bool\) : Nil$/ { in_locked = 1; locked_methods++ }
    in_mark && /^        (@\[Effect\([a-z_:]+\)\]; )?def self\.start_concurrent : Bool$/ { in_start = 1; start_methods++ }
    in_mark && (in_locked || in_start) && /^          others = IyiThread\.stop_others$/ {
      print
      print "          {% if flag?(:stopped_force) %}"
      print "            forced_stop_hold(others)"
      print "          {% end %}"
      print "          {% if flag?(:bracket_stall_force) %}"
      print "            forced_bracket_hold(others)"
      print "          {% end %}"
      print "          {% if flag?(:bracket_setup_force) %}"
      print "            forced_bracket_setup_hold"
      print "          {% end %}"
      if (in_locked) locked_stops++; else start_stops++
      next
    }
    in_locked && /^      end$/ { in_locked = 0 }
    in_start && /^        end$/ { in_start = 0 }
    in_mark && /^    end$/ { in_mark = 0 }
    { print } END { if (mark_classes != 1 || found != 1 || darwin != 1 || locked_methods != 1 || start_methods != 1 || locked_stops != 1 || start_stops != 1 || in_mark || in_locked || in_start) exit 3 }' "$1/iyi/prelude.iyi" > "$1/iyi/prelude.iyi.new" || { echo "the acknowledgement, exit or stop anchor in $1 is missing or ambiguous"; exit 76; }
  mv "$1/iyi/prelude.iyi.new" "$1/iyi/prelude.iyi"
  # Derive a fallible watchdog-only twin from the real helper and TLS
  # routines. Every original fatal allocation or launch is replaced and
  # counted; a new fatal step makes this splice fail rather than drift.
  awk 'function twin(line) {
      if (line ~ /^    (@\[Effect\([a-z_:]+\)\]; )?def self\.start_helper\(entry : UInt64, argument : UInt64\) : Nil$/) { head++; return "    def self.forced_start_helper(entry : UInt64, argument : UInt64) : Nil" }
      if (line == "        stack = __iyi_mmap(IYI_THREAD_STACK).address") { stack++; return "        stack = IyiMark.forced_map(IYI_THREAD_STACK, 2_u64)" }
      if (line == "          result = start_by_libc(stack, entry, argument, pointerof(handle).address)") { libc++; return "          result = IyiMark.forced_injected?(6_u64) ? 11_i32 : start_by_libc(stack, entry, argument, pointerof(handle).address)" }
      if (line == "          raise \"pthread_create failed: #{result}\" if result != 0") { libc_failed++; return "          IyiMark.forced_setup_failed(6_u64) if result != 0" }
      if (line == "          scratch = __iyi_mmap(4096_u64).address") { scratch++; return "          scratch = IyiMark.forced_map(4096_u64, 3_u64)" }
      if (line == "          result = __iyi_thread_clone(stack + IYI_THREAD_STACK, entry, argument, scratch, IyiTlsImage.make)") { clone++; return "          result = IyiMark.forced_injected?(5_u64) ? -11_i64 : __iyi_thread_clone(stack + IYI_THREAD_STACK, entry, argument, scratch, IyiTlsImage.forced_make)" }
      if (line == "          raise \"clone failed: #{result}\" if result < 0") { clone_failed++; return "          IyiMark.forced_setup_failed(5_u64) if result < 0" }
      if (line == "        result = LibC.pthread_create(pointerof(handle), Pointer(Void).new(0_u64), Pointer(Void).new(entry), Pointer(Void).new(argument))") { pthread++; return "        result = IyiMark.forced_injected?(7_u64) ? 35_i32 : LibC.pthread_create(pointerof(handle), Pointer(Void).new(0_u64), Pointer(Void).new(entry), Pointer(Void).new(argument))" }
      if (line == "        raise \"pthread_create failed: #{result}\" if result != 0") { pthread_failed++; return "        IyiMark.forced_setup_failed(7_u64) if result != 0" }
      if (line == "        h = LibC.CreateThread(nil, 0_u64, Pointer(Void).new(entry), Pointer(Void).new(argument), 0_i32, nil)") { created++; return "        h = IyiMark.forced_injected?(7_u64) ? Pointer(Void).new(0_u64) : LibC.CreateThread(nil, 0_u64, Pointer(Void).new(entry), Pointer(Void).new(argument), 0_i32, nil)" }
      if (line == "        raise \"CreateThread failed\" if h.address == 0_u64") { created_failed++; return "        IyiMark.forced_setup_failed(7_u64) if h.address == 0_u64" }
      if (line ~ /^      (@\[Effect\([a-z_:]+\)\]; )?def self\.make : UInt64$/) { make_head++; return "      def self.forced_make : UInt64" }
      if (line == "        read_segment") { read_call++; return "        forced_read_segment" }
      if (line == "        mapping = __iyi_mmap(round_up(size + 64_u64, 4096_u64)).address") { tls++; return "        mapping = IyiMark.forced_map(round_up(size + 64_u64, 4096_u64), 4_u64)" }
      if (line ~ /^      (@\[Effect\([a-z_:]+\)\]; )?def self\.read_segment : Nil$/) { read_head++; return "      def self.forced_read_segment : Nil" }
      if (line == "        return if @@align != 0_u64") { read_inject++; return "        IyiMark.forced_setup_failed(8_u64) if IyiMark.forced_injected?(8_u64)\n        return if @@align != 0_u64" }
      if (line == "        raise \"no PT_TLS in the executable\" if @@align == 0_u64") { read_failed++; return "        IyiMark.forced_setup_failed(8_u64) if @@align == 0_u64" }
      if (line ~ /raise |__iyi_mmap\(|IyiTlsImage\.make/) fatal++
      return line
    }
    $0 == "    class IyiTlsImage" { tls_class = 1; tls_classes++ }
    $0 == "  class IyiThread" { thread_class = 1; thread_classes++ }
    tls_class && $0 ~ /^      (@\[Effect\([a-z_:]+\)\]; )?def self\.read_segment : Nil$/ { kind = 1; n = 0; reads++ }
    tls_class && $0 ~ /^      (@\[Effect\([a-z_:]+\)\]; )?def self\.make : UInt64$/ { kind = 2; n = 0; makes++ }
    thread_class && $0 ~ /^    (@\[Effect\([a-z_:]+\)\]; )?def self\.start_helper\(entry : UInt64, argument : UInt64\) : Nil$/ { kind = 3; n = 0; helpers++ }
    kind != 0 { body[++n] = $0 }
    { print }
    ((kind == 1 || kind == 2) && $0 == "      end") || (kind == 3 && $0 == "    end") {
      print ""
      for (i = 1; i <= n; i++) print twin(body[i])
      kind = 0; n = 0
    }
    tls_class && kind == 0 && $0 == "    end" { tls_class = 0 }
    thread_class && kind == 0 && $0 == "  end" { thread_class = 0 }
    END { if (tls_classes != 1 || thread_classes != 1 || reads != 1 || makes != 1 || helpers != 1 || head != 1 || stack != 1 || libc != 1 || libc_failed != 1 || scratch != 1 || clone != 1 || clone_failed != 1 || pthread != 1 || pthread_failed != 1 || created != 1 || created_failed != 1 || make_head != 1 || read_call != 1 || tls != 1 || read_head != 1 || read_inject != 1 || read_failed != 1 || fatal != 0) exit 3 }' \
    "$1/iyi/thread.iyi" > "$1/iyi/thread.iyi.new" || { echo "the watchdog helper or TLS twin in $1 is missing, ambiguous, or has an unconverted fatal step"; exit 76; }
  mv "$1/iyi/thread.iyi.new" "$1/iyi/thread.iyi"
}

# Force one retreat and hold its remainder count until an assist has counted
# itself in. The control adds helper 0; the mutant stores over that assist.
step "the remainder round counts helper 0 beside a held assist"
mkdir -p stored-held/iyi stored/iyi
cp "$REPO"/src/iyi/*.iyi stored-held/iyi/
awk 'function declarations() {
    print "      @[UnsafeReach(\"copy-only: stored proof state\")]"
    print "      @@stored_state : UInt64 = 0_u64"
    print "      @[UnsafeReach(\"copy-only: stored proof assist\")]"
    print "      @@stored_assist : UInt64 = 0_u64"
    print "      def self.stored_word : Pointer(Atomic(UInt64))"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@stored_state).address)"
    print "      end"
    print "      def self.stored_retreat?(attempts : UInt64) : Bool"
    print "        attempts == 0_u64 && stored_word.value.compare_and_set(0_u64, 1_u64)[1]"
    print "      end"
    print "      def self.stored_open : Bool"
    print "        return false unless stored_word.value.compare_and_set(1_u64, 2_u64)[1]"
    print "        limit = now_ns &+ 10000000000_u64"
    print "        assist = Pointer(Atomic(UInt64)).new(pointerof(@@stored_assist).address)"
    print "        while assist.value.get == 0_u64"
    print "          if now_ns >= limit"
    print "            message = \"FAIL: stored: no assist entered the forced remainder within ten seconds\\n\""
    print "            __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "            __iyi_exit(76)"
    print "          end"
    print "          spin_pause"
    print "        end"
    print "        message = \"stored: an assist counted itself in before helper 0 and waits for its count\\n\""
    print "        __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "        true"
    print "      end"
    print "      def self.stored_close : Nil"
    print "        stored_word.value.set(3_u64)"
    print "      end"
    print "      def self.stored_hold_assist : Nil"
    print "        return unless stored_word.value.get == 2_u64"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@stored_assist).address).value.set(1_u64)"
    print "        limit = now_ns &+ 10000000000_u64"
    print "        while stored_word.value.get == 2_u64"
    print "          if now_ns >= limit"
    print "            message = \"FAIL: stored: the assist was held past ten seconds\\n\""
    print "            __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "            __iyi_exit(76)"
    print "          end"
    print "          spin_pause"
    print "        end"
    print "      end"
    print "      def self.stored_finished : Nil"
    print "        return unless stored_word.value.compare_and_set(3_u64, 4_u64)[1]"
    print "        message = \"stored: the mark whose remainder counted the held assist finished\\n\""
    print "        __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "        forced_ack"
    print "      end"
  }
  /^      (@\[Effect\([a-z_:]+\)\]; )?def self\.assist : Nil$/ { declarations(); declared++; in_assist = 1 }
  /^        (@\[Effect\([a-z_:]+\)\]; )?def self\.finish_concurrent : UInt64$/ { in_finish = 1; finish_methods++ }
  /^        def self\.remainder_round\(w : UInt64\) : UInt64$/ { in_remainder = 1; remainder_methods++ }
  in_assist && /^        active\.value\.add\(1_u64\)$/ { print; print "        stored_hold_assist"; assist++; next }
  in_finish && /^            if attempts < FINISH_RETRIES && unfinished$/ {
    print "            if attempts < FINISH_RETRIES && (stored_retreat?(attempts) || unfinished)"
    retreat++; next
  }
  in_remainder && /^          pool_word\(POOL_ACTIVE\)\.value\.add\(1_u64\)$/ {
    print "          stored_window = stored_open"
    print
    print "          stored_close if stored_window"
    counted++; next
  }
  in_finish && /^            return generation$/ { print "            stored_finished"; finished++ }
  in_assist && /^      end$/ { in_assist = 0 }
  in_finish && /^        end$/ { in_finish = 0 }
  in_remainder && /^        end$/ { in_remainder = 0 }
  { print } END { if (declared != 1 || finish_methods != 1 || remainder_methods != 1 || assist != 1 || retreat != 1 || counted != 1 || finished != 1 || in_assist || in_finish || in_remainder) exit 3 }' \
  "$REPO/src/iyi/prelude.iyi" > stored-held/iyi/prelude.iyi || { echo "the stored proof hooks are missing or ambiguous"; exit 76; }
add_forced_ack stored-held
if ! IYI_PATH="$WORK/stored-held${PSEP}$REPO/src" "$IYI" build --release forced.iyi -o stored-held-run > build-stored-held.log 2>&1; then
  fail_build build-stored-held.log
fi
timeout -k 5 120 ./stored-held-run name=stored > stored-held.txt 2>&1
code=$?
if [ "$code" -ne 0 ] || ! grep -Fxq "forced: stored acknowledged" stored-held.txt || ! grep -Fxq "stored: the mark whose remainder counted the held assist finished" stored-held.txt || ! grep -Fxq "stored: an assist counted itself in before helper 0 and waits for its count" stored-held.txt; then
  echo "the held stored control did not complete (exit $code):"; tail -5 stored-held.txt; fail_control "$code" stored-held.txt
fi
echo "  held stored control exits 0 after the assist rendezvous"
step "control: completion wins after the watchdog samples an expired pending phase"
if ! IYI_PATH="$WORK/stored-held${PSEP}$REPO/src" "$IYI" build --release -Dwatch_race_force forced.iyi -o watch-race-run > build-watch-race.log 2>&1; then
  fail_build build-watch-race.log
fi
timeout -k 5 120 ./watch-race-run name=stored > watch-race.txt 2>&1
code=$?
if [ "$code" -ne 0 ] || ! grep -Fxq "watchdog: completion won after the watchdog sampled the pending phase" watch-race.txt || ! grep -Fxq "forced: stored acknowledged" watch-race.txt; then
  echo "the watchdog race control did not complete (exit $code):"; cat watch-race.txt; fail_control "$code" watch-race.txt
fi
if grep -Fxq "FAIL: stored: chain readback did not finish before the fixture deadline" watch-race.txt; then
  echo "the watchdog reported a false readback timeout after completion"; cat watch-race.txt; exit 1
fi
echo "  watchdog: completion won after the watchdog sampled the pending phase"
step "control: a claimed timeout owns the outcome before a wrong readback verdict"
if ! IYI_PATH="$WORK/stored-held${PSEP}$REPO/src" "$IYI" build --release -Dwatch_verdict_force forced.iyi -o watch-verdict-run > build-watch-verdict.log 2>&1; then
  fail_build build-watch-verdict.log
fi
timeout -k 5 120 ./watch-verdict-run name=stored > watch-verdict.txt 2>&1
code=$?
if [ "$code" -ne 76 ] || ! grep -Fxq "watchdog: timeout claimed before the wrong readback verdict" watch-verdict.txt || ! grep -Fxq "FAIL: stored: chain readback did not finish before the fixture deadline" watch-verdict.txt || grep -q '^FAIL: stored: the chain held ' watch-verdict.txt || grep -Fxq "forced: stored acknowledged" watch-verdict.txt; then
  echo "the claimed watchdog timeout did not own the wrong-verdict outcome (exit $code):"; cat watch-verdict.txt; fail_for_status "$code" watch-verdict.txt
fi
echo "  watchdog: timeout claimed before the wrong readback verdict"
printf '  exits 76 at "%s"\n' "FAIL: stored: chain readback did not finish before the fixture deadline"
step "control: an unknown forced-fixture option is a setup failure"
timeout -k 5 120 ./stored-held-run unknown=1 > unknown-option.txt 2>&1
code=$?
if [ "$code" -ne 76 ] || ! grep -Fxq "FAIL: forced: no option unknown=1" unknown-option.txt; then
  echo "the unknown forced-fixture option did not fail as setup (exit $code):"; tail -3 unknown-option.txt; fail_for_status "$code" unknown-option.txt
fi
printf '  exits 76 at "%s"\n' "FAIL: forced: no option unknown=1"
step "controls: watchdog page and native launch failures are setup failures"
if ! IYI_PATH="$WORK/stored-held${PSEP}$REPO/src" "$IYI" build --release -Dwatch_setup_force forced.iyi -o watch-setup-run > build-watch-setup.log 2>&1; then
  fail_build build-watch-setup.log
fi
case "$(uname -s)" in
  Linux) watch_steps="page stack scratch tls-image tls clone" ;;
  Darwin) watch_steps="page thread"; watch_thread=pthread_create ;;
  MINGW* | MSYS* | CYGWIN* | Windows_NT) watch_steps="page thread"; watch_thread=CreateThread ;;
  *) echo "FAIL: watchdog setup: this platform has no named launch path"; exit 76 ;;
esac
for watch_step in $watch_steps; do
  case "$watch_step" in
    page) want="FAIL: watchdog setup: the watchdog page could not be mapped" ;;
    stack) want="FAIL: watchdog setup: the watchdog stack could not be mapped" ;;
    scratch) want="FAIL: watchdog setup: the watchdog tid scratch page could not be mapped" ;;
    tls-image) want="FAIL: watchdog setup: the executable has no TLS image" ;;
    tls) want="FAIL: watchdog setup: the watchdog TLS block could not be mapped" ;;
    clone) want="FAIL: watchdog setup: clone could not start the watchdog" ;;
    thread) want="FAIL: watchdog setup: $watch_thread could not start the watchdog" ;;
  esac
  timeout -k 5 120 ./watch-setup-run name=stored "fail=$watch_step" > "watch-setup-$watch_step.txt" 2>&1
  code=$?
  if [ "$code" -ne 76 ] || ! grep -Fxq "$want" "watch-setup-$watch_step.txt" || [ "$(grep -c '^FAIL: ' "watch-setup-$watch_step.txt")" -ne 1 ] || grep -q '^iyi: ' "watch-setup-$watch_step.txt"; then
    echo "the watchdog $watch_step failure was not named as setup (exit $code):"; cat "watch-setup-$watch_step.txt"; fail_for_status "$code" "watch-setup-$watch_step.txt"
  fi
  printf '  exits 76 at "%s"\n' "$want"
done
if [ "$(uname -s)" = Linux ]; then
  if ! IYI_PATH="$WORK/stored-held${PSEP}$REPO/src" "$IYI" build --release -Dwatch_setup_force -Dwatch_libc_force forced.iyi -o watch-libc-run > build-watch-libc.log 2>&1; then
    fail_build build-watch-libc.log
  fi
  timeout -k 5 120 ./watch-libc-run name=stored fail=libc > watch-libc.txt 2>&1
  code=$?
  if [ "$code" -ne 76 ] || ! grep -Fxq "FAIL: watchdog setup: libc could not start the watchdog" watch-libc.txt || [ "$(grep -c '^FAIL: ' watch-libc.txt)" -ne 1 ] || grep -q '^iyi: ' watch-libc.txt; then
    echo "the libc watchdog launch failure was not named as setup (exit $code):"; cat watch-libc.txt; fail_for_status "$code" watch-libc.txt
  fi
  printf '  exits 76 at "%s"\n' "FAIL: watchdog setup: libc could not start the watchdog"
  timeout -k 5 120 ./watch-libc-run name=stored trip=setup > watch-libc-trip.txt 2>&1
  code=$?
  if [ "$code" -ne 76 ] || ! grep -Fxq "FAIL: stored: fixture setup did not finish before the fixture deadline" watch-libc-trip.txt || [ "$(grep -c '^FAIL: ' watch-libc-trip.txt)" -ne 1 ]; then
    echo "the libc watchdog did not report its setup phase (exit $code):"; cat watch-libc-trip.txt; fail_for_status "$code" watch-libc-trip.txt
  fi
  printf '  exits 76 at "%s"\n' "FAIL: stored: fixture setup did not finish before the fixture deadline"
else
  echo "platform: watchdog stack, scratch, TLS image, TLS block, clone and libc checks run on Linux"
fi
step "control: a producer held after acknowledgement is a setup failure"
if ! IYI_PATH="$WORK/stored-held${PSEP}$REPO/src" "$IYI" build --release -Dshutdown_force forced.iyi -o shutdown-held-run > build-shutdown-held.log 2>&1; then
  fail_build build-shutdown-held.log
fi
timeout -k 5 120 ./shutdown-held-run name=stored > shutdown-held.txt 2>&1
code=$?
if [ "$code" -ne 76 ] || ! grep -Fxq "stored: the mark whose remainder counted the held assist finished" shutdown-held.txt || ! grep -Fxq "FAIL: stored: producers did not stop after acknowledgement before the fixture deadline" shutdown-held.txt || grep -Fxq "forced: stored acknowledged" shutdown-held.txt; then
  echo "the held producer was not reported as a shutdown failure (exit $code):"; tail -5 shutdown-held.txt; fail_for_status "$code" shutdown-held.txt
fi
printf '  exits 76 at "%s"\n' "FAIL: stored: producers did not stop after acknowledgement before the fixture deadline"
step "control: a producer held after stopping the other threads is named by its phase"
if ! IYI_PATH="$WORK/stored-held${PSEP}$REPO/src" "$IYI" build --release -Dstopped_force forced.iyi -o stopped-held-run > build-stopped-held.log 2>&1; then
  fail_build build-stopped-held.log
fi
timeout -k 5 120 ./stopped-held-run name=stored > stopped-held.txt 2>&1
code=$?
if [ "$code" -ne 76 ] || ! grep -Fxq "stopped: a producer held its collection after stopping the other registered threads" stopped-held.txt || ! grep -Fxq "FAIL: stored: the copy did not acknowledge before the fixture deadline" stopped-held.txt || grep -Fxq "forced: stored acknowledged" stopped-held.txt; then
  echo "the stopped-world collection was not named by its phase (exit $code):"; tail -5 stopped-held.txt; fail_for_status "$code" stopped-held.txt
fi
echo "  stopped: a producer held its collection after stopping the other registered threads"
printf '  exits 76 at "%s"\n' "FAIL: stored: the copy did not acknowledge before the fixture deadline"
step "failure proof: storing over the counted assist loses the worker count"
cp stored-held/iyi/*.iyi stored/iyi/
awk '/^        def self\.remainder_round\(w : UInt64\) : UInt64$/ { in_remainder = 1; methods++ }
  in_remainder && /^          pool_word\(POOL_ACTIVE\)\.value\.add\(1_u64\)$/ {
    print "          pool_word(POOL_ACTIVE).value.set(1_u64)"; found++; next
  }
  in_remainder && /^        end$/ { in_remainder = 0 }
  { print } END { if (methods != 1 || found != 1 || in_remainder) exit 3 }' stored-held/iyi/prelude.iyi > stored/iyi/prelude.iyi || { echo "the remainder count is missing or ambiguous"; exit 76; }
if ! IYI_PATH="$WORK/stored${PSEP}$REPO/src" "$IYI" build --release forced.iyi -o stored-run > build-stored.log 2>&1; then
  fail_build build-stored.log
fi
timeout -k 5 120 ./stored-run name=stored > stored.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || grep -Fxq "forced: stored acknowledged" stored.txt || ! grep -Fxq "stored: an assist counted itself in before helper 0 and waits for its count" stored.txt || ! grep -Eq "^iyi: the collector's count of workers marking went below zero: POOL_ACTIVE [0-9]+, POOL_HEAD [0-9]+, generation [0-9]+, permits left [0-9]+ and taken [0-9]+, helpers done [0-9]+[.] A mark that does not end is a bug in iyi's runtime, ours to fix: https://github[.]com/iyilang/iyi/issues$" stored.txt; then
  echo "the stored count was not caught after the rendezvous (exit $code):"; tail -5 stored.txt; fail_for_status "$code" stored.txt
fi
printf '  exits 1 at "%s"\n' "$(grep -m1 'went below zero' stored.txt)"

# Hold helper 0 after its first finish until a later concurrent mark opens.
# The control keeps the early generation read; the mutant moves only that
# read past the hold and is caught by the actual unclaimed-permit state.
step "helper 0 retains its generation across a forced next mark"
mkdir -p late-held/iyi late/iyi
cp "$REPO"/src/iyi/*.iyi late-held/iyi/
awk 'function forced() {
    print "      @[UnsafeReach(\"copy-only: one late generation hold\")]"
    print "      @@late_once : UInt64 = 0_u64"
    print "      @[UnsafeReach(\"copy-only: late check passed\")]"
    print "      @@late_checked : UInt64 = 0_u64"
    print "      def self.late_hold(old : UInt64) : Bool"
    print "        return false unless Pointer(Atomic(UInt64)).new(pointerof(@@late_once).address).value.compare_and_set(0_u64, 1_u64)[1]"
    print "        if @@helpers != 1_u64"
    print "          message = \"FAIL: late: the forced generation proof requires one helper\\n\""
    print "          __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "          __iyi_exit(76)"
    print "        end"
    print "        limit = now_ns &+ 10000000000_u64"
    print "        while pool_word(POOL_GENERATION).value.get == old || LibIyiGCTable.__iyi_marking == 0_u8 || pool_word(POOL_FINISH).value.get == 0_u64"
    print "          if now_ns >= limit"
    print "            message = \"FAIL: late: the next concurrent mark did not start within ten seconds\\n\""
    print "            __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "            __iyi_exit(76)"
    print "          end"
    print "          spin_pause"
    print "        end"
    print "        true"
    print "      end"
    print "      def self.late_check(generation : UInt64) : Nil"
    print "        permits = pool_word(POOL_MARK_PERMITS).value.get"
    print "        unless LibIyiGCTable.__iyi_marking != 0_u8 && pool_word(POOL_FINISH).value.get != 0_u64 && permits == 1_u64"
    print "          message = \"FAIL: late: the next mark did not retain one unclaimed permit\\n\""
    print "          __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "          __iyi_exit(76)"
    print "        end"
    print "        if generation == pool_word(POOL_GENERATION).value.get && LibIyiGCTable.__iyi_marking != 0_u8 && pool_word(POOL_FINISH).value.get != 0_u64 && permits == 1_u64"
    print "          message = \"FAIL: late: helper 0 would wait past the turn of a mark whose permit nobody has taken\\n\""
    print "          __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "          __iyi_exit(1)"
    print "        end"
    print "        message = \"late: helper 0 retained its earlier generation through the next mark\\n\""
    print "        __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@late_checked).address).value.set(1_u64)"
    print "      end"
    print "      def self.late_finished : Nil"
    print "        return unless Pointer(Atomic(UInt64)).new(pointerof(@@late_checked).address).value.compare_and_set(1_u64, 2_u64)[1]"
    print "        message = \"late: helper 0 finished the next mark\\n\""
    print "        __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "        forced_ack"
    print "      end"
  }
  /^      (@\[Effect\([a-z_:]+\)\]; )?def self\.helper_main\(seen : UInt64\) : Nil$/ { forced(); declared++ }
  /^        (@\[Effect\([a-z_:]+\)\]; )?def self\.finish_concurrent : UInt64$/ { in_finish = 1; methods++ }
  in_finish && /^            generation = pool_word\(POOL_GENERATION\)\.value\.get$/ {
    print "            late_baseline = pool_word(POOL_GENERATION).value.get"
    baseline++
  }
  in_finish && /^            return generation$/ {
    print "            late_forced = late_hold(late_baseline)"
    print "            late_check(generation) if late_forced"
    print "            late_finished unless late_forced"
    hook++
  }
  in_finish && /^        end$/ { in_finish = 0 }
  { print } END { if (declared != 1 || methods != 1 || baseline != 1 || hook != 1 || in_finish) exit 3 }' \
  "$REPO/src/iyi/prelude.iyi" > late-held/iyi/prelude.iyi || { echo "the late generation hook is missing or ambiguous"; exit 76; }
add_forced_ack late-held
if ! IYI_PATH="$WORK/late-held${PSEP}$REPO/src" "$IYI" build --release forced.iyi -o late-held-run > build-late-held.log 2>&1; then
  fail_build build-late-held.log
fi
timeout -k 5 120 ./late-held-run name=late helpers=1 > late-held.txt 2>&1
code=$?
if [ "$code" -ne 0 ] || ! grep -Fxq "forced: late acknowledged" late-held.txt || ! grep -Fxq "late: helper 0 finished the next mark" late-held.txt || ! grep -Fxq "late: helper 0 retained its earlier generation through the next mark" late-held.txt; then
  echo "the held late control did not complete (exit $code):"; tail -5 late-held.txt; fail_control "$code" late-held.txt
fi
echo "  held late control exits 0 after the next mark"
step "failure proof: helper 0 reads the next mark generation too late"
cp late-held/iyi/*.iyi late/iyi/
awk '/^        (@\[Effect\([a-z_:]+\)\]; )?def self\.finish_concurrent : UInt64$/ { in_finish = 1; methods++ }
  in_finish && /^            generation = pool_word\(POOL_GENERATION\)\.value\.get$/ { early++; next }
  in_finish && /^            late_check\(generation\) if late_forced$/ {
    print "            generation = pool_word(POOL_GENERATION).value.get"
    moved++
  }
  in_finish && /^        end$/ { in_finish = 0 }
  { print } END { if (methods != 1 || early != 1 || moved != 1 || in_finish) exit 3 }' late-held/iyi/prelude.iyi > late/iyi/prelude.iyi || { echo "the late generation read is missing or ambiguous"; exit 76; }
if ! IYI_PATH="$WORK/late${PSEP}$REPO/src" "$IYI" build --release forced.iyi -o late-run > build-late.log 2>&1; then
  fail_build build-late.log
fi
timeout -k 5 120 ./late-run name=late helpers=1 > late.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || grep -Fxq "forced: late acknowledged" late.txt || ! grep -Fxq "FAIL: late: helper 0 would wait past the turn of a mark whose permit nobody has taken" late.txt; then
  echo "the late generation was not caught (exit $code):"; tail -5 late.txt; fail_for_status "$code" late.txt
fi
printf '  exits 1 at "%s"\n' "FAIL: late: helper 0 would wait past the turn of a mark whose permit nobody has taken"

# The first taker of a round reads whether the round asks a finish. A round
# that asks none - a stopped mark, a second stop's remainder - waits only for
# that helper's count, so a helper off its core past its count can come back
# inside the next mark. The copy holds it there until the next mark has raised
# its flag, and holds that mark before its permits are open until the helper
# has made its choice. The control's helper read the flag before its count and
# parks. The mutant's reads it after, takes a finish that is not its own, and
# stops the program while the mark's helpers drain.
cat > taker.iyi <<'IYI'
module taker

class Node
  getter left : Node?
  getter right : Node?

  def initialize(@left : Node?, @right : Node?)
  end
end

def tree(depth : Int32) : Node
  depth == 0 ? Node.new(nil, nil) : Node.new(tree(depth - 1), tree(depth - 1))
end

def count(node : Node?) : Int32
  node ? 1 + count(node.left) + count(node.right) : 0
end

if IyiMark.default_helpers < 2_u64
  puts "taker: this machine gives the mark fewer than two helpers"
  exit(0)
end
live = tree(18)
round = 0
while round < 20
  IyiMark.collect
  before = IyiMark.collections
  while IyiMark.collections == before
    tree(12)
  end
  round = round + 1
end
puts count(live) == 524287 ? "taker: twenty rounds, the tree whole" : "FAIL: taker: the tree lost nodes"
IYI
step "a helper held past its count leaves the next mark's finish alone"
mkdir -p taker-held/iyi taker-late/iyi
cp "$REPO"/src/iyi/*.iyi taker-held/iyi/
awk 'function hold(what, until) {
    print "              limit = now_ns &+ 10000000000_u64"
    print "              while " until
    print "                if now_ns >= limit"
    print "                  message = \"FAIL: taker: " what " within ten seconds\\n\""
    print "                  __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "                  __iyi_exit(76)"
    print "                end"
    print "                spin_pause"
    print "              end"
  }
  /^      POOL_MARK_PERMITS = 832_u64$/ { print; print "      POOL_TAKER = 2048_u64"; word++; next }
  /^      (@\[Effect\([a-z_:]+\)\]; )?def self\.helper_main\(seen : UInt64\) : Nil$/ { in_main = 1; methods++ }
  in_main && /^            finishes = slot == 0_u64 && pool_word\(POOL_FINISH\)\.value\.get != 0_u64$/ {
    print
    print "            held = slot == 0_u64 && !finishes && pool_word(POOL_TAKER).value.compare_and_set(0_u64, 1_u64)[1]"
    early++; next
  }
  in_main && /^            pool_word\(POOL_HELPERS_DONE\)\.value\.add\(1_u64\)$/ {
    print
    print "            if held"
    hold("no mark beside the program followed", "pool_word(POOL_FINISH).value.get == 0_u64")
    print "              pool_word(POOL_TAKER).value.set(2_u64)"
    print "            end"
    counted++; next
  }
  in_main && /^              takers = close_mark_permits$/ { print; print "              pool_word(POOL_TAKER).value.set(3_u64) if held"; closed++; next }
  in_main && /^          if take_sweep_permit$/ { print "          pool_word(POOL_TAKER).value.compare_and_set(2_u64, 3_u64)"; passed++ }
  in_main && /^      end$/ { in_main = 0 }
  /^        (@\[Effect\([a-z_:]+\)\]; )?def self\.start_concurrent : Bool$/ { in_start = 1; starts++ }
  in_start && /^          pool_word\(POOL_FINISH\)\.value\.set\(1_u64\)$/ {
    print
    print "            if pool_word(POOL_TAKER).value.get != 0_u64"
    hold("the held helper did not choose", "pool_word(POOL_TAKER).value.get < 3_u64")
    print "              pool_word(POOL_TAKER).value.set(0_u64)"
    print "              message = \"taker: a helper held past its count chose inside the next mark\\n\""
    print "              __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "            end"
    raised++; next
  }
  in_start && /^        end$/ { in_start = 0 }
  { print } END { if (word != 1 || methods != 1 || early != 1 || counted != 1 || closed != 1 || passed != 1 || starts != 1 || raised != 1 || in_main || in_start) exit 3 }' \
  "$REPO/src/iyi/prelude.iyi" > taker-held/iyi/prelude.iyi || { echo "the taker hooks are missing or ambiguous"; exit 76; }
if ! IYI_PATH="$WORK/taker-held${PSEP}$REPO/src" "$IYI" build --release taker.iyi -o taker-held-run > build-taker-held.log 2>&1; then
  fail_build build-taker-held.log
fi
timeout -k 5 120 ./taker-held-run > taker-held.txt 2>&1
code=$?
if [ "$code" -eq 0 ] && grep -Fxq "taker: this machine gives the mark fewer than two helpers" taker-held.txt; then
  echo "  platform: $(cat taker-held.txt); the pair needs two"
else
  if [ "$code" -ne 0 ] || ! grep -Fxq "taker: a helper held past its count chose inside the next mark" taker-held.txt || ! grep -Fxq "taker: twenty rounds, the tree whole" taker-held.txt; then
    echo "the held taker control did not complete (exit $code):"; tail -5 taker-held.txt; fail_control "$code" taker-held.txt
  fi
  echo "  $(grep -Fxc "taker: a helper held past its count chose inside the next mark" taker-held.txt) held helpers, every mark finished by its own"
  step "failure proof: a helper that reads the finish flag after its count takes the next mark's"
  cp taker-held/iyi/*.iyi taker-late/iyi/
  awk '/^              pool_word\(POOL_TAKER\)\.value\.set\(2_u64\)$/ { late = 1 }
    { print }
    late && /^            end$/ { print "            finishes = slot == 0_u64 && pool_word(POOL_FINISH).value.get != 0_u64"; late = 0; moved++ }
    END { if (moved != 1) exit 3 }' taker-held/iyi/prelude.iyi > taker-late/iyi/prelude.iyi || { echo "the finish flag's read is missing or ambiguous"; exit 76; }
  if ! IYI_PATH="$WORK/taker-late${PSEP}$REPO/src" "$IYI" build --release taker.iyi -o taker-late-run > build-taker-late.log 2>&1; then
    fail_build build-taker-late.log
  fi
  timeout -k 5 120 ./taker-late-run > taker-late.txt 2>&1
  code=$?
  if [ "$code" -ne 1 ] || ! grep -q "^iyi: a round of the mark began with a worker counted in or work in its pool: " taker-late.txt; then
    echo "the late read of the finish flag was not caught (exit $code):"; tail -5 taker-late.txt; fail_for_status "$code" taker-late.txt
  fi
  printf '  exits 1 at "%s"\n' "$(grep -m1 "^iyi: a round of the mark began" taker-late.txt | cut -c1-110)"
fi

# The overdue report is for a mark that does nothing, not for a long one. Both
# copies look every 500 ms. One slows the drain, a chain of 200,000 nodes
# marked by one worker for some two seconds, and says nothing. The other never
# turns the generation, so no helper wakes, and is said.
cat > overdue.iyi <<'IYI'
module overdue

class Node
  getter next_node : Node?

  def initialize(@next_node : Node?)
  end
end

chain = nil.as(Node?)
200000.times { chain = Node.new(chain) }
before = IyiMark.collections
while IyiMark.collections < before + 2
  Node.new(nil)
end
count = 0
node = chain
while node
  count = count + 1
  node = node.next_node
end
puts count == 200000 ? "overdue: the chain whole" : "FAIL: overdue: the chain lost nodes"
IYI
overdue_copy() {
  mkdir -p "overdue-$1/iyi"
  cp "$REPO"/src/iyi/*.iyi "overdue-$1/iyi/"
  awk -v copy="$1" '/^      MARK_OVERDUE_NS = 10000000000_u64$/ { sub(/10000000000/, "500000000"); looks++ }
    copy == "slow" && /^              black = black \+ 1_u64$/ {
      print
      print "              if black & 63_u64 == 0_u64"
      print "                slow_until = now_ns &+ 640000_u64"
      print "                while now_ns < slow_until"
      print "                  spin_pause"
      print "                end"
      print "              end"
      changed++; next
    }
    copy == "stuck" && /^          open_mark_permits\(helpers\)$/ { print; armed = 1; next }
    armed && /^          pool_word\(POOL_GENERATION\)\.value\.add\(1_u64\)$/ { armed = 0; changed++; next }
    { armed = 0; print } END { if (looks != 1 || changed != 1) exit 3 }' \
    "$REPO/src/iyi/prelude.iyi" > "overdue-$1/iyi/prelude.iyi" || { echo "the overdue hooks are missing or ambiguous ($1)"; exit 76; }
  if ! IYI_PATH="$WORK/overdue-$1${PSEP}$REPO/src" "$IYI" build --release overdue.iyi -o "overdue-$1-run" > "build-overdue-$1.log" 2>&1; then
    fail_build "build-overdue-$1.log"
  fi
}
step "a long mark that goes on is not said"
overdue_copy slow
timeout -k 5 120 ./overdue-slow-run > overdue-slow.txt 2>&1
code=$?
if [ "$code" -ne 0 ] || ! grep -Fxq "overdue: the chain whole" overdue-slow.txt; then
  echo "the slowed mark did not complete (exit $code):"; tail -5 overdue-slow.txt; fail_control "$code" overdue-slow.txt
fi
if grep -q "^iyi: the collector's mark has run" overdue-slow.txt; then
  echo "FAIL: overdue: a mark that goes on was said to be stuck"; cat overdue-slow.txt; exit 1
fi
echo "  nothing said"
step "failure proof: a mark whose helpers are never woken is said"
overdue_copy stuck
timeout -k 5 10 ./overdue-stuck-run > overdue-stuck.txt 2>&1
code=$?
if [ "$code" -ne 124 ] || ! grep -q "^iyi: the collector's mark has run [0-9]* ms and has done nothing since the last look at it: " overdue-stuck.txt; then
  echo "the stuck mark was not said (exit $code):"; tail -5 overdue-stuck.txt; fail_for_status "$code" overdue-stuck.txt
fi
printf '  says "%s"\n' "$(grep -m1 "^iyi: the collector's mark has run" overdue-stuck.txt | cut -c1-110)"

# The historical bug let the collection flag fall after threads were released.
# The copy holds the collector after its release until the first slice
# past the budget answers the probe. The control clears the flag before the
# release and the probe answers "let go". The mutant clears the flag only after
# the hold, and the probe fails on that state.
step "failure proof: a collection let go after its threads are released leaves their allocation untriggered"
mkdir -p released-held/iyi released/iyi
cp "$REPO"/src/iyi/*.iyi released-held/iyi/
awk 'function declarations() {
    print "      # Copy only (concurrent_mark released proof): the first slice past the budget after the release answers one probe."
    print "      @[UnsafeReach(\"copy-only: release probe words\")]"
    print "      @@probe_once : UInt64 = 0_u64"
    print "      @[UnsafeReach(\"copy-only: release probe words\")]"
    print "      @@probe_state : UInt64 = 0_u64"
    print ""
    print "      def self.arm_release_probe : Bool"
    print "        return false unless Pointer(Atomic(UInt64)).new(pointerof(@@probe_once).address).value.compare_and_set(0_u64, 1_u64)[1]"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@probe_state).address).value.set(1_u64)"
    print "        true"
    print "      end"
    print ""
    print "      def self.release_probe(total : UInt64) : Nil"
    print "        return unless Pointer(Atomic(UInt64)).new(pointerof(@@probe_state).address).value.get == 1_u64 && total >= budget"
    print "        up = @@collecting"
    print "        return unless Pointer(Atomic(UInt64)).new(pointerof(@@probe_state).address).value.compare_and_set(1_u64, 2_u64)[1]"
    print "        if up"
    print "          message = \"FAIL: released: the first slice past the budget after the release found the collection still up\\n\""
    print "          __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "          __iyi_exit(1)"
    print "        end"
    print "        message = \"released: the first slice past the budget after the release found the collection let go\\n\""
    print "        __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@probe_state).address).value.set(3_u64)"
    print "      end"
    print ""
    print "      def self.hold_release_probe : Nil"
    print "        limit = now_ns &+ 10000000000_u64"
    print "        while Pointer(Atomic(UInt64)).new(pointerof(@@probe_state).address).value.get != 3_u64"
    print "          if now_ns >= limit"
    print "            message = \"FAIL: released: the release probe was not answered within ten seconds\\n\""
    print "            __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "            __iyi_exit(76)"
    print "          end"
    print "          spin_pause"
    print "        end"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@probe_state).address).value.set(0_u64)"
    print "        forced_ack"
    print "      end"
    print ""
  }
  /^      def self\.pressure\(size : UInt64\) : Nil$/ { declarations(); print; declared++; in_pressure = 1; next }
  in_pressure && /^        total = IyiHeap\.allocated_word\.value\.add\(size\) \+ size$/ { print; print "        release_probe(total)"; probed++; next }
  in_pressure && /^      end$/ { in_pressure = 0 }
  /^        (@\[Effect\([a-z_:]+\)\]; )?def self\.finish_concurrent : UInt64$/ { in_finish = 1; finish_methods++ }
  in_finish && prev_lg && $0 == "            IyiThread.resume_others(others)" { print "            released_forced = arm_release_probe"; print; prev_lg = 0; armed++; next }
  in_finish && $0 == "            return generation" { print "            hold_release_probe if released_forced"; print; returned++; prev_lg = 0; next }
  in_finish && /^        end$/ { in_finish = 0 }
  { prev_lg = in_finish && ($0 == "            let_go_holders"); print }
  END { if (declared != 1 || finish_methods != 1 || probed != 1 || armed != 1 || returned != 1 || in_pressure || in_finish) exit 3 }' \
  "$REPO/src/iyi/prelude.iyi" > released-held/iyi/prelude.iyi || { echo "the release order or pressure is missing or ambiguous"; exit 76; }
add_forced_ack released-held
cp released-held/iyi/*.iyi released/iyi/
awk '/^        (@\[Effect\([a-z_:]+\)\]; )?def self\.finish_concurrent : UInt64$/ { in_finish = 1; methods++ }
  in_finish && pend {
    if ($0 == "            let_go_holders") { print; pend = 0; dropped++; next }
    print "            @@collecting = false"; pend = 0
  }
  in_finish && $0 == "            @@collecting = false" { pend = 1; next }
  in_finish && $0 == "            hold_release_probe if released_forced" { print; print "            @@collecting = false"; added++; next }
  in_finish && /^        end$/ { in_finish = 0 }
  { print } END { if (methods != 1 || dropped != 1 || added != 1 || pend || in_finish) exit 3 }' released-held/iyi/prelude.iyi > released/iyi/prelude.iyi || { echo "the flag this proof moves is missing or ambiguous"; exit 76; }
if ! IYI_PATH="$WORK/released-held${PSEP}$REPO/src" "$IYI" build --release forced.iyi -o released-held-run > build-released-held.log 2>&1; then
  fail_build build-released-held.log
fi
timeout -k 5 120 ./released-held-run name=released > released-held.txt 2>&1
code=$?
if [ "$code" -ne 0 ] || ! grep -Fxq "forced: released acknowledged" released-held.txt || ! grep -Fxq "released: the first slice past the budget after the release found the collection let go" released-held.txt; then
  echo "the held release control did not complete (exit $code):"; tail -5 released-held.txt; fail_control "$code" released-held.txt
fi
echo "  held release control exits 0 after the probe answers let go"
if ! IYI_PATH="$WORK/released${PSEP}$REPO/src" "$IYI" build --release forced.iyi -o released-run > build-released.log 2>&1; then
  fail_build build-released.log
fi
timeout -k 5 120 ./released-run name=released > released.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || grep -Fxq "forced: released acknowledged" released.txt || ! grep -Fxq "FAIL: released: the first slice past the budget after the release found the collection still up" released.txt; then
  echo "the untriggered allocation was not caught (exit $code):"; tail -5 released.txt; fail_for_status "$code" released.txt
fi
printf '  exits 1 at "%s"\n' "FAIL: released: the first slice past the budget after the release found the collection still up"

# The same window where a program's own thread finishes the collection:
# the trigger's whose mark ends inside its first stop (`finish_stopped`),
# and the stopped ones, the trigger's with no helper and `IyiMark.collect`
# (`collect_locked`). Before the flag moved there, the window between their
# release and its fall lasted 1.6 to 24.2 ms at its longest in a run here,
# and one counted 166,789,120 bytes against a budget of 4,194,304
# (GC_DESIGN.md Stage 9). bench/release_trigger.iyi runs one collection
# of each and then a second thread's slices past the budget, which must
# trigger the next; three runs.
step "every collection a program's thread finishes is let go before its threads are released"
if ! "$IYI" build --release "$REPO/bench/release_trigger.iyi" -o trigger > build-trigger.log 2>&1; then
  fail_build build-trigger.log
fi
for run in 1 2 3; do
  timeout -k 5 60 ./trigger > "trigger-$run.txt" 2>&1
  code=$?
  if [ "$code" -ne 0 ] || ! grep -q "every collection was let go" "trigger-$run.txt"; then
    echo "  run $run:"; cat "trigger-$run.txt"; fail_control "$code" "trigger-$run.txt"
  fi
done
grep -E '^(bounded|stopped|verb|one core):' trigger-1.txt | sed 's/^/  /'
# Each copy forces one release-trigger predicate to stay pending past a
# deadline that has already expired, one predicate per copy, and requires
# that branch's own sentence and status 76. The counted copy joins its second
# thread before the churn loop starts, so only that thread can exit; the other
# copies replace the second thread with one that only sets `ready`.
release_wait_control() {
  mode=$1 expected=$2
  awk -v mode="$mode" '
    /^  def round\(name : String, path : String\) : Bool$/ { in_round = 1; methods++ }
    in_round && $0 == "    second = IyiThread.start do" {
      print; starts++; in_second = 1
      if (mode != "counted") { print "      ready.set(1_u64)"; print "      nil"; skipping = 1 }
      next
    }
    skipping { if ($0 == "    end") { skipping = 0; in_second = 0; ends++; print }; next }
    in_second && $0 == "    end" { in_second = 0; ends++; print; next }
    in_second && mode == "counted" && $0 == "      counted_deadline = IyiMark.now_ns + 10000000000_u64" { print "      counted_deadline = 0_u64"; deadlines++; next }
    in_second && mode == "counted" && $0 == "      while IyiMark.collections == before" { print "      while IyiMark.collections == before || counted_deadline == 0_u64"; waits++; next }
    in_round && mode == "counted" && $0 == "    if path == \"verb\"" { print "    second.join"; joins++; print; next }
    in_round && mode == "ready" && $0 == "    ready_deadline = IyiMark.now_ns + 10000000000_u64" { print "    ready_deadline = 0_u64"; deadlines++; next }
    in_round && mode == "ready" && $0 == "    while ready.get == 0_u64" { print "    while ready.get == 0_u64 || ready_deadline == 0_u64"; waits++; next }
    in_round && mode == "churn" && $0 == "      churn_deadline = IyiMark.now_ns + 10000000000_u64" { print "      churn_deadline = 0_u64"; deadlines++; next }
    in_round && mode == "churn" && $0 == "      while IyiMark.collections == before" { print "      while IyiMark.collections == before || churn_deadline == 0_u64"; waits++; next }
    in_round && /^  end$/ { in_round = 0 }
    { print }
    END {
      ok = methods == 1 && starts == 1 && ends == 1 && deadlines == 1 && waits == 1 && !in_round && !in_second && !skipping
      if (mode == "counted") ok = ok && joins == 1
      if (!ok) exit 3
    }' "$REPO/bench/release_trigger.iyi" > "release-wait-$mode.iyi" || {
      echo "FAIL: gate setup: the release-trigger $mode wait is missing or ambiguous"; exit 76
    }
  if ! "$IYI" build --release "release-wait-$mode.iyi" -o "release-wait-$mode-run" > "build-release-wait-$mode.log" 2>&1; then
    fail_build "build-release-wait-$mode.log"
  fi
  timeout -k 5 60 "./release-wait-$mode-run" > "release-wait-$mode.txt" 2>&1
  code=$?
  if [ "$code" -ne 76 ] || ! grep -Fxq "$expected" "release-wait-$mode.txt"; then
    echo "the release-trigger $mode wait was not named as setup (exit $code):"; cat "release-wait-$mode.txt"; fail_for_status "$code" "release-wait-$mode.txt"
  fi
  printf '  exits 76 at "%s"\n' "$expected"
}
step "control: a release-trigger thread that is not ready is a setup failure"
release_wait_control ready "FAIL: bounded: the second thread did not become ready within ten seconds"
step "control: a release-trigger thread that sees no counted collection is a setup failure"
release_wait_control counted "FAIL: bounded: the second thread did not see the counted collection within ten seconds"
step "control: a release-trigger churn that triggers no collection is a setup failure"
release_wait_control churn "FAIL: bounded: churn did not trigger the round's collection within ten seconds"
# A deadline in the two fixtures is marked `# gate-deadline`, and each one must
# leave through `setup_fail(` within five lines. Every status-76 exit a fixture
# may contain sits inside a setup helper: a def whose name starts with setup_fail
# (setup_fail, and the Windows setup_failure in concurrent_mark.iyi), so no bare
# exit can hide.
# Each count is printed; a miss is a setup failure with its own sentence.
deadline_routing() {
  awk -v file="$(basename "$1")" '
    /^ *def (self\.)?setup_fail/ { match($0, /^ */); ind = sprintf("%" RLENGTH "s", ""); in_helper = 1; next }
    in_helper && $0 == ind "end" { in_helper = 0 }
    /__iyi_exit\(76\)/ { exits++; if (in_helper) helper++ }
    /# gate-deadline/ { sites++; pending = 5; next }
    pending > 0 { if ($0 ~ /setup_fail\(/) { routed++; pending = 0 } else pending-- }
    END {
      if (sites == 0 || routed != sites || exits != helper) {
        printf "FAIL: gate setup: %s: %d of %d deadlines leave through setup_fail, and %d status-76 exit(s) sit outside the setup helpers (defs named setup_fail*)\n", file, routed + 0, sites + 0, exits - helper
        exit 1
      }
      printf "%s: %d of %d deadlines leave through setup_fail; every status-76 exit sits inside a setup helper (defs named setup_fail*)\n", file, routed, sites
    }' "$1"
}
step "gate: every marked deadline in the two fixtures leaves through setup_fail"
for fixture in concurrent_mark release_trigger; do
  if ! out=$(deadline_routing "$REPO/bench/$fixture.iyi" 2>&1); then
    echo "$out"
    exit 76
  fi
  echo "  $out"
done
step "control: a fixture deadline that exits directly, or leaves unrouted, is a setup failure"
mkdir -p mutant-direct mutant-unrouted
awk '{ print } /^ *if IyiMark\.now_ns >= churn_deadline$/ { print "          __iyi_exit(76)" }' "$REPO/bench/release_trigger.iyi" > mutant-direct/release_trigger.iyi
awk '/setup_fail\("#\{name\}: churn/ { print "        nil"; next } { print }' "$REPO/bench/release_trigger.iyi" > mutant-unrouted/release_trigger.iyi
for mutant in direct unrouted; do
  case "$mutant" in
    direct) expected="FAIL: gate setup: release_trigger.iyi: 3 of 3 deadlines leave through setup_fail, and 1 status-76 exit(s) sit outside the setup helpers (defs named setup_fail*)" ;;
    unrouted) expected="FAIL: gate setup: release_trigger.iyi: 2 of 3 deadlines leave through setup_fail, and 0 status-76 exit(s) sit outside the setup helpers (defs named setup_fail*)" ;;
  esac
  out=$(deadline_routing "mutant-$mutant/release_trigger.iyi" 2>&1)
  code=$?
  if [ "$code" -ne 1 ] || [ "$out" != "$expected" ]; then
    echo "the $mutant deadline mutant was not rejected (exit $code):"; echo "$out"; exit 76
  fi
  printf '  exits 76 at "%s"\n' "$expected"
done

# At the release of each stopped-collection path, hold its collector until a
# resumed thread crosses the next budget. The broken copies additionally hold
# until that thread reaches the ceiling; the normal copies release on the first
# crossing. Time is only a named setup failure, never a release condition.
step "control: a missing bounded-round prerequisite is a setup failure"
printf '%s\n' 'one core: forced prerequisite' > bounded-premise.txt
require_bounded_round bounded-premise.txt > bounded-premise-result.txt 2>&1
code=$?
if [ "$code" -ne 76 ] || ! grep -Fxq "FAIL: bounded setup: this host has one core; the bounded round needs a helper beside a second thread" bounded-premise-result.txt; then
  echo "the bounded prerequisite did not fail as setup (exit $code):"; cat bounded-premise-result.txt; fail_for_status "$code" bounded-premise-result.txt
fi
printf '  exits 76 at "%s"\n' "FAIL: bounded setup: this host has one core; the bounded round needs a helper beside a second thread"
require_bounded_round trigger-1.txt || exit "$?"
step "the stopped collectors let go before a resumed thread crosses the budget"
mkdir -p letgo-held/iyi
cp "$REPO"/src/iyi/*.iyi letgo-held/iyi/
awk 'function declarations() {
    print "      @[UnsafeReach(\"copy-only: let-go proof state\")]"
    print "      @@go_state : UInt64 = 0_u64"
    print "      @[UnsafeReach(\"copy-only: let-go proof sites\")]"
    print "      @@go_seen : UInt64 = 0_u64"
    print "      @[UnsafeReach(\"copy-only: let-go proof flag\")]"
    print "      @@go_up : UInt64 = 0_u64"
    print "      @[UnsafeReach(\"copy-only: let-go proof hold count\")]"
    print "      @@go_holds : UInt64 = 0_u64"
    print "      def self.go_arm(site : UInt64) : Bool"
    print "        seen = Pointer(Atomic(UInt64)).new(pointerof(@@go_seen).address)"
    print "        bit = 1_u64.unsafe_shl(site)"
    print "        return false if seen.value.get & bit != 0_u64"
    print "        seen.value.set(seen.value.get | bit)"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@go_up).address).value.set(0_u64)"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@go_holds).address).value.set(IyiStat.get(IyiStat::HOLDS))"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@go_state).address).value.set(1_u64)"
    print "        true"
    print "      end"
    print "      def self.go_probe(total : UInt64) : Nil"
    print "        state = Pointer(Atomic(UInt64)).new(pointerof(@@go_state).address)"
    print "        return unless state.value.get == 1_u64 && total >= budget"
    print "        up = @@collecting"
    print "        return unless state.value.compare_and_set(1_u64, 2_u64)[1]"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@go_up).address).value.set(up ? 1_u64 : 0_u64)"
    print "        message = up ? \"let-go: a resumed slice crossed the budget while collecting was up\\n\" : \"let-go: a resumed slice crossed the budget after collection was let go\\n\""
    print "        __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "        state.value.set(3_u64)"
    print "      end"
    print "      def self.go_hold : Nil"
    print "        state = Pointer(Atomic(UInt64)).new(pointerof(@@go_state).address)"
    print "        limit = now_ns &+ 10000000000_u64"
    print "        while state.value.get != 3_u64"
    print "          if now_ns >= limit"
    print "            message = \"FAIL: let-go: the resumed thread did not answer the release probe within ten seconds\\n\""
    print "            __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "            __iyi_exit(76)"
    print "          end"
    print "          spin_pause"
    print "        end"
    print "        limit = now_ns &+ 10000000000_u64"
    print "        while Pointer(Atomic(UInt64)).new(pointerof(@@go_up).address).value.get != 0_u64 && IyiStat.get(IyiStat::HOLDS) <= Pointer(Atomic(UInt64)).new(pointerof(@@go_holds).address).value.get"
    print "          if now_ns >= limit"
    print "            message = \"FAIL: let-go: no resumed slice reached the ceiling within ten seconds of the probe\\n\""
    print "            __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "            __iyi_exit(76)"
    print "          end"
    print "          spin_pause"
    print "        end"
    print "        state.value.set(0_u64)"
    print "      end"
  }
  /^      def self\.pressure\(size : UInt64\) : Nil$/ { declarations(); print; declared++; in_pressure = 1; next }
  in_pressure && /^        total = IyiHeap\.allocated_word\.value\.add\(size\) \+ size$/ { print; print "        go_probe(total)"; probed++; next }
  in_pressure && /^      end$/ { in_pressure = 0 }
  /^      def self\.collect_locked\(eager : Bool\) : Nil$/ { scope = 1; locked_methods++ }
  /^        def self\.finish_stopped\(started : UInt64, others : Int64\) : Nil$/ { scope = 2; stopped_methods++ }
  scope == 1 && /^      end$/ { scope = 0 }
  scope == 2 && /^        end$/ { scope = 0 }
  scope == 1 && /^          IyiThread\.resume_others\(others\)$/ {
    print "          go_locked = go_arm(eager ? 2_u64 : 1_u64)"
    print
    print "          go_hold if go_locked"
    locked++; next
  }
  scope == 2 && /^          IyiThread\.resume_others\(others\)$/ {
    print "          go_stopped = go_arm(3_u64)"
    print
    print "          go_hold if go_stopped"
    stopped++; next
  }
  { print } END { if (declared != 1 || locked_methods != 1 || stopped_methods != 1 || probed != 1 || locked != 1 || stopped != 1 || in_pressure || scope) exit 3 }' \
  "$REPO/src/iyi/prelude.iyi" > letgo-held/iyi/prelude.iyi || { echo "the let-go proof anchors are missing or ambiguous"; exit 76; }
if ! IYI_PATH="$WORK/letgo-held${PSEP}$REPO/src" "$IYI" build --release "$REPO/bench/release_trigger.iyi" -o letgo-held-run > build-letgo-held.log 2>&1; then
  fail_build build-letgo-held.log
fi
timeout -k 5 120 ./letgo-held-run > letgo-held.txt 2>&1
code=$?
if [ "$code" -ne 0 ] || ! grep -Fxq "release trigger: every collection was let go before its threads were released" letgo-held.txt || [ "$(grep -Fxc "let-go: a resumed slice crossed the budget after collection was let go" letgo-held.txt)" -ne 3 ]; then
  echo "the held let-go control did not complete (exit $code):"; tail -10 letgo-held.txt; fail_control "$code" letgo-held.txt
fi
echo "  held let-go control exits 0 for all three collection paths"
require_non_target_rounds() {
  local file="$1" round
  shift
  for round in bounded stopped verb; do
    case " $* " in *" $round "*) continue ;; esac
    if grep -Eq "^FAIL: $round:" "$file"; then
      echo "FAIL: let-go setup: the $round non-target round emitted a failure"
      return 76
    fi
    if ! grep -Eq "^$round: after collection [0-9]+, three budgets of [0-9]+ bytes in slices on a second thread triggered [1-9][0-9]* more$" "$file"; then
      echo "FAIL: let-go setup: the $round non-target round did not report its full success sentence"
      return 76
    fi
  done
  return 0
}
step "controls: missing non-target let-go rounds are setup failures"
: > letgo-missing-round.txt
for shape in locked bounded; do
  case "$shape" in
    locked) expected="FAIL: let-go setup: the bounded non-target round did not report its full success sentence"
      require_non_target_rounds letgo-missing-round.txt stopped verb > "letgo-missing-$shape.txt" 2>&1 ;;
    bounded) expected="FAIL: let-go setup: the stopped non-target round did not report its full success sentence"
      require_non_target_rounds letgo-missing-round.txt bounded > "letgo-missing-$shape.txt" 2>&1 ;;
  esac
  code=$?
  if [ "$code" -ne 76 ] || ! grep -Fxq "$expected" "letgo-missing-$shape.txt"; then
    echo "the $shape non-target guard did not fail as setup (exit $code):"; cat "letgo-missing-$shape.txt"; fail_for_status "$code" "letgo-missing-$shape.txt"
  fi
  printf '  exits 76 at "%s"\n' "$expected"
done
printf '%s\n' "bounded: after collection 1, three budgets of 1 bytes in slices on a second thread triggered 1 more" "FAIL: bounded: forced non-target failure" > letgo-conflicting-round.txt
require_non_target_rounds letgo-conflicting-round.txt stopped verb > letgo-conflicting-result.txt 2>&1
code=$?
expected="FAIL: let-go setup: the bounded non-target round emitted a failure"
if [ "$code" -ne 76 ] || ! grep -Fxq "$expected" letgo-conflicting-result.txt; then
  echo "the conflicting non-target round was not rejected (exit $code):"; cat letgo-conflicting-result.txt; fail_for_status "$code" letgo-conflicting-result.txt
fi
printf '  exits 76 at "%s"\n' "$expected"
let_go_late() {
  name=$1 indent=$2
  shift 2
  mkdir -p "$name/iyi"
  cp letgo-held/iyi/*.iyi "$name/iyi/"
  awk -v n="$indent" 'BEGIN { while (length(pad) < n) pad = pad " " }
    /^      def self\.collect_locked\(eager : Bool\) : Nil$/ { in_locked = 1; locked_methods++ }
    /^        def self\.finish_stopped\(started : UInt64, others : Int64\) : Nil$/ { in_stopped = 1; stopped_methods++ }
    ((n == 8 && in_locked) || (n == 10 && in_stopped)) && $0 == (pad "@@collecting = false") { removed++; next }
    n == 8 && in_locked && $0 == "          go_hold if go_locked" { print; print "          @@collecting = false"; inserted++; next }
    n == 10 && in_stopped && $0 == "          go_hold if go_stopped" { print; print "          @@collecting = false"; inserted++; next }
    in_locked && /^      end$/ { in_locked = 0 }
    in_stopped && /^        end$/ { in_stopped = 0 }
    { print } END { if (locked_methods != 1 || stopped_methods != 1 || removed != 1 || inserted != 1 || in_locked || in_stopped) exit 3 }' \
    letgo-held/iyi/prelude.iyi > "$name/iyi/prelude.iyi" || { echo "the let-go order for $name is missing or ambiguous"; exit 76; }
  if ! IYI_PATH="$WORK/$name${PSEP}$REPO/src" "$IYI" build --release "$REPO/bench/release_trigger.iyi" -o "$name-run" > "build-$name.log" 2>&1; then
    fail_build "build-$name.log"
  fi
  timeout -k 5 120 "./$name-run" > "$name.txt" 2>&1
  code=$?
  if [ "$code" -ne 1 ]; then
    echo "the untriggered slices were not caught (exit $code):"; cat "$name.txt"; fail_for_status "$code" "$name.txt"
  fi
  require_non_target_rounds "$name.txt" "$@" || { code=$?; cat "$name.txt"; exit "$code"; }
  for round in "$@"; do
    if [ "$(grep -Ec "^FAIL: $round: after collection [0-9]+ was counted, [1-9][0-9]* of a thread's slices were held at the ceiling of a collection that was not theirs, which had not been let go$" "$name.txt")" -ne 1 ]; then
      echo "the $round round did not fail at its complete sentence:"; cat "$name.txt"; exit 1
    fi
    printf '  exits 1 at "%s"\n' "$(grep -m1 "^FAIL: $round:" "$name.txt")"
  done
}
step "failure proof: a stopped collection let go after its threads are released leaves their slices untriggered"
let_go_late locked-late 8 stopped verb
step "failure proof: a collection that ends in its first stop let go after its threads are released leaves their slices untriggered"
let_go_late bounded-late 10 bounded
step "control: a concurrent non-target let-go round is a setup failure"
awk '/^  def round\(name : String, path : String\) : Bool$/ { in_round = 1; declared++ }
  in_round && $0 == "    went = IyiMark.concurrent_collections - beside" {
    print; print "    went = 1_u64 if name == \"bounded\""; found++; next
  }
  in_round && /^  end$/ { in_round = 0 }
  { print } END { if (declared != 1 || found != 1 || in_round) exit 3 }' \
  "$REPO/bench/release_trigger.iyi" > release-premise.iyi || { echo "the let-go wrong-path premise anchor is missing or ambiguous"; exit 76; }
if ! IYI_PATH="$WORK/locked-late${PSEP}$REPO/src" "$IYI" build --release release-premise.iyi -o release-premise-run > build-release-premise.log 2>&1; then
  fail_build build-release-premise.log
fi
timeout -k 5 120 ./release-premise-run > release-premise.txt 2>&1
code=$?
expected="FAIL: bounded: 1 of the round's collections went beside the program, so the round tried no collection that ends in its stop"
if [ "$code" -ne 76 ] || ! grep -Fxq "$expected" release-premise.txt; then
  echo "the concurrent non-target round was not named as setup (exit $code):"; cat release-premise.txt; fail_for_status "$code" release-premise.txt
fi
printf '  exits 76 at "%s"\n' "$expected"

# Both copies hold the same free between reading and linking its cache head.
# A second thread requests collection there. The bracketed free observes the
# deferred stop request and leaves the bracket; the unbracketed free is
# stopped there and resumes after collection dropped its stale head.
step "control: a bracketed free does not put a dropped list back"
mkdir -p bracketed/iyi
cp "$REPO"/src/iyi/*.iyi bracketed/iyi/
cat > unbracketed.iyi <<'IYI'
@[Unsafe("frees raw 16-byte chunks with GC.free and allocates them with Pointer#malloc, reading the words it wrote into each to see whether two live chunks share one")]
module unbracketed

import std/gc::{GC}
IyiMark.auto = false
{% if flag?(:unbracketed_force) %}
  # Start before the setup collection, while phase zero names preparation.
  IyiMark.forced_watch(IyiMark.now_ns + 100000000000_u64,
    "FAIL: freed: the bracket setup collection did not finish before the fixture deadline\n",
    "FAIL: freed: the armed free did not request its collection before the fixture deadline\n",
    "FAIL: freed: the bracket collector did not finish after its stop was requested\n",
    "FAIL: freed: the bracket collector did not finish after its stop was requested\n",
    "FAIL: freed: the bracket collector did not finish after its stop was requested\n")
{% end %}

live = Pointer(Pointer(UInt64)).malloc(64_u64)
i = 0
while i < 64
  chunk = Pointer(UInt64).malloc(2_u64)
  chunk[0] = (i + 1).to_u64
  chunk[1] = (i + 1).to_u64 &+ 7_u64
  live[i] = chunk
  i += 1
end
# One collection, so every chunk above is kept and carries the current parity:
# a free of one of them takes the path with no lock.
IyiMark.collect
# The second thread waits until the free reaches the shared hook.
{% if flag?(:unbracketed_force) %}
  IyiMark.forced_phase(1_u64)
  collector = IyiThread.start do
    limit = IyiMark.now_ns + 10000000000_u64
    while !IyiHeap.drop_requested? && IyiMark.now_ns < limit
      IyiThread.spin_pause
    end
    unless IyiHeap.drop_requested?
      print "FAIL: freed: the armed free never reached its link\n"
      __iyi_exit(76)
    end
    IyiMark.forced_phase(2_u64)
    IyiMark.collect
    IyiHeap.finish_drop
    nil
  end
{% end %}
# The first free puts a chunk on this thread's cache list.
GC.free(live[0].as(Void*))
{% if flag?(:unbracketed_force) %}
  arena = IyiHeap.arena_of(live[1].address)
  head = IyiHeap.head_of(arena, live[1].address)
  slot = IyiHeap.chunk_index(arena, head)
  if IyiHeap.read8(arena + IyiHeap::META + slot * IyiHeap::META_ENTRY) & IyiHeap::EPOCH_FLAG != IyiMark.epoch_flag
    print "FAIL: freed: the armed chunk would take the locked free path\n"
    __iyi_exit(76)
  end
  IyiHeap.arm_drop
{% end %}
GC.free(live[1].as(Void*))
{% if flag?(:unbracketed_force) %}
  IyiMark.forced_phase(3_u64)
  collector.join
  IyiMark.forced_phase(4_u64)
  if IyiHeap.drop_done != 1_u64
    print "FAIL: freed: the armed collection did not complete exactly once\n"
    __iyi_exit(76)
  end
  IyiMark.forced_phase(5_u64)
{% end %}
got = Pointer(Pointer(UInt64)).malloc(64_u64)
k = 0
while k < 64
  fresh = Pointer(UInt64).malloc(2_u64)
  m = 0
  while m < k
    if got[m].address == fresh.address
      print "freed: a free outside the allocator's bracket put a dropped list back\n"
      __iyi_exit(1)
    end
    m += 1
  end
  i = 2
  while i < 64
    if live[i].address == fresh.address
      print "freed: a free outside the allocator's bracket put a dropped list back\n"
      __iyi_exit(1)
    end
    i += 1
  end
  got[k] = fresh
  got[k][0] = 1000_u64 + k.to_u64
  k += 1
end
bad = 0
k = 0
while k < 64
  bad += 1 if got[k][0] != 1000_u64 + k.to_u64
  m = 0
  while m < k
    bad += 1 if got[m].address == got[k].address
    m += 1
  end
  k += 1
end
i = 2
while i < 64
  bad += 1 if live[i][0] != (i + 1).to_u64 || live[i][1] != (i + 1).to_u64 &+ 7_u64
  i += 1
end
if bad > 0
  print "freed: a free outside the allocator's bracket put a dropped list back\n"
  __iyi_exit(1)
end
puts "unbracketed: 64 chunks handed out, none shared, the 62 kept ones whole"
IYI
awk 'function forced() {
    print "      @[UnsafeReach(\"copy-only: bracket proof rendezvous words\")]"
    print "      @@drop_armed : UInt64 = 0_u64"
    print "      @[UnsafeReach(\"copy-only: bracket proof rendezvous words\")]"
    print "      @@drop_requested : UInt64 = 0_u64"
    print "      @[UnsafeReach(\"copy-only: bracket proof rendezvous words\")]"
    print "      @@drop_done : UInt64 = 0_u64"
    print "      def self.arm_drop : Nil"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@drop_armed).address).value.set(1_u64)"
    print "      end"
    print "      def self.drop_requested? : Bool"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@drop_requested).address).value.get != 0_u64"
    print "      end"
    print "      def self.drop_done : UInt64"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@drop_done).address).value.get"
    print "      end"
    print "      def self.finish_drop : Nil"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@drop_done).address).value.set(1_u64)"
    print "      end"
    print "      def self.hold_drop(table : Pointer(UInt64)) : Nil"
    print "        armed = Pointer(Atomic(UInt64)).new(pointerof(@@drop_armed).address).value"
    print "        return if armed.get == 0_u64"
    print "        armed.set(0_u64)"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@drop_requested).address).value.set(1_u64)"
    print "        limit = IyiMark.now_ns &+ 10000000000_u64"
    print "        while drop_done == 0_u64 && read64(table.address + CACHE_REQUEST) == 0_u64"
    print "          if IyiMark.now_ns >= limit"
    print "            message = \"FAIL: freed: the stop did not reach the held free\\n\""
    print "            __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "            __iyi_exit(76)"
    print "          end"
    print "          IyiMark.spin_pause"
    print "        end"
    print "      end"
  }
  /^      (@\[Effect\([a-z_:]+\)\]; )?def self\.free\(pointer : Void\*\) : Nil$/ { forced(); declared++ }
  /^      def self\.list_freed\(arena : UInt64, head : UInt64, slot : UInt64, table : Pointer\(UInt64\), index : Int32\) : Nil$/ { in_list = 1; list_methods++ }
  in_list && /^        write64\(head \+ OFF_LINK, table\[index\]\)$/ {
    print "        stale = table[index]"
    print "        IyiHeap.hold_drop(table)"
    print "        write64(head + OFF_LINK, stale)"
    linked++; next
  }
  in_list && /^      end$/ { in_list = 0 }
  { print } END { if (declared != 1 || list_methods != 1 || linked != 1 || in_list) exit 3 }' "$REPO/src/iyi/prelude.iyi" > bracketed/iyi/prelude.iyi || { echo "the list link or free this proof changes is missing or ambiguous"; exit 76; }
add_forced_ack bracketed
if ! IYI_PATH="$WORK/bracketed${PSEP}$REPO/src" "$IYI" build unbracketed.iyi -Dunbracketed_force -o bracketed-run > build-bracketed.log 2>&1; then
  fail_build build-bracketed.log
fi
timeout -k 5 120 ./bracketed-run > bracketed.txt 2>&1
code=$?
if [ "$code" -ne 0 ] || ! grep -Fxq 'unbracketed: 64 chunks handed out, none shared, the 62 kept ones whole' bracketed.txt; then
  echo "the bracketed control did not pass (exit $code):"; tail -3 bracketed.txt; fail_control "$code" bracketed.txt
fi
echo "  the bracketed control exits 0: $(grep -Fx 'unbracketed: 64 chunks handed out, none shared, the 62 kept ones whole' bracketed.txt)"
step "control: the bracket watchdog names a stalled setup collection"
if ! IYI_PATH="$WORK/bracketed${PSEP}$REPO/src" "$IYI" build -Dunbracketed_force -Dbracket_setup_force unbracketed.iyi -o bracket-setup-run > build-bracket-setup.log 2>&1; then
  fail_build build-bracket-setup.log
fi
timeout -k 5 120 ./bracket-setup-run > bracket-setup.txt 2>&1
code=$?
if [ "$code" -ne 76 ] || ! grep -Fxq "freed: the bracket setup collection is held before return" bracket-setup.txt || ! grep -Fxq "FAIL: freed: the bracket setup collection did not finish before the fixture deadline" bracket-setup.txt || grep -Fxq "unbracketed: 64 chunks handed out, none shared, the 62 kept ones whole" bracket-setup.txt; then
  echo "the stalled bracket setup collection was not named (exit $code):"; cat bracket-setup.txt; fail_for_status "$code" bracket-setup.txt
fi
echo "  freed: the bracket setup collection is held before return"
printf '  exits 76 at "%s"\n' "FAIL: freed: the bracket setup collection did not finish before the fixture deadline"
step "control: the bracket watchdog names a stalled collector after the stop request"
if ! IYI_PATH="$WORK/bracketed${PSEP}$REPO/src" "$IYI" build -Dunbracketed_force -Dbracket_stall_force unbracketed.iyi -o bracket-stall-run > build-bracket-stall.log 2>&1; then
  fail_build build-bracket-stall.log
fi
timeout -k 5 120 ./bracket-stall-run > bracket-stall.txt 2>&1
code=$?
if [ "$code" -ne 76 ] || ! grep -Fxq "freed: the bracket collector stopped the free thread and is held" bracket-stall.txt || ! grep -Fxq "FAIL: freed: the bracket collector did not finish after its stop was requested" bracket-stall.txt || grep -Fxq "unbracketed: 64 chunks handed out, none shared, the 62 kept ones whole" bracket-stall.txt; then
  echo "the stalled bracket collector was not named (exit $code):"; cat bracket-stall.txt; fail_for_status "$code" bracket-stall.txt
fi
echo "  freed: the bracket collector stopped the free thread and is held"
printf '  exits 76 at "%s"\n' "FAIL: freed: the bracket collector did not finish after its stop was requested"
step "controls: the bracket proof rejects a locked path and a missing acknowledgement"
awk '$0 == "IyiMark.auto = false" { in_main = 1; starts++
    print; print "premise = Program.args.size > 0 ? Program.args[0] : \"\""; option++; next
  }
  in_main && $0 == "  if IyiHeap.read8(arena + IyiHeap::META + slot * IyiHeap::META_ENTRY) & IyiHeap::EPOCH_FLAG != IyiMark.epoch_flag" {
    print $0 " || premise == \"locked\""; locked++; next
  }
  in_main && $0 == "  if IyiHeap.drop_done != 1_u64" {
    print $0 " || premise == \"ack\""; ack++; next
  }
  in_main && $0 == "puts \"unbracketed: 64 chunks handed out, none shared, the 62 kept ones whole\"" { in_main = 0; ends++ }
  { print } END { if (starts != 1 || ends != 1 || option != 1 || locked != 1 || ack != 1 || in_main) exit 3 }' unbracketed.iyi > bracket-premise.iyi || { echo "the bracket premise anchors are missing or ambiguous"; exit 76; }
if ! IYI_PATH="$WORK/bracketed${PSEP}$REPO/src" "$IYI" build bracket-premise.iyi -Dunbracketed_force -o bracket-premise > build-bracket-premise.log 2>&1; then
  fail_build build-bracket-premise.log
fi
for premise in locked ack; do
  case "$premise" in
    locked) expected="FAIL: freed: the armed chunk would take the locked free path" ;;
    ack) expected="FAIL: freed: the armed collection did not complete exactly once" ;;
  esac
  timeout -k 5 120 ./bracket-premise "$premise" > "bracket-premise-$premise.txt" 2>&1
  code=$?
  if [ "$code" -ne 76 ] || ! grep -Fxq "$expected" "bracket-premise-$premise.txt"; then
    echo "the $premise bracket premise was not reported as setup failure (exit $code):"; tail -3 "bracket-premise-$premise.txt"; fail_for_status "$code" "bracket-premise-$premise.txt"
  fi
  printf '  exits 76 at "%s"\n' "$expected"
done
step "failure proof: a free outside the allocator's bracket puts a dropped list back"
mkdir -p unbracketed/iyi
cp bracketed/iyi/*.iyi unbracketed/iyi/
awk '/^      (@\[Effect\([a-z_:]+\)\]; )?def self\.free\(pointer : Void\*\) : Nil$/ { in_free = 1; methods++ }
  in_free && /^          write64\(table\.address &\+ CACHE_INSIDE, read64\(table\.address &\+ CACHE_INSIDE\) &\+ 1_u64\)$/ { entered++; next }
  in_free && prev ~ /^          end$/ && /^          leave\(table\)$/ { left++; prev = $0; next }
  in_free && /^      end$/ { in_free = 0 }
  { prev = $0; print } END { if (methods != 1 || entered != 1 || left != 1 || in_free) exit 3 }' bracketed/iyi/prelude.iyi > unbracketed/iyi/prelude.iyi.new || { echo "the bracket this proof removes from free is missing or ambiguous"; exit 76; }
mv unbracketed/iyi/prelude.iyi.new unbracketed/iyi/prelude.iyi
if ! IYI_PATH="$WORK/unbracketed${PSEP}$REPO/src" "$IYI" build unbracketed.iyi -Dunbracketed_force -o unbracketed-run > build-unbracketed.log 2>&1; then
  fail_build build-unbracketed.log
fi
timeout -k 5 120 ./unbracketed-run > unbracketed.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || ! grep -Fxq "freed: a free outside the allocator's bracket put a dropped list back" unbracketed.txt; then
  echo "the dropped list was not put back (exit $code):"; tail -3 unbracketed.txt; fail_for_status "$code" unbracketed.txt
fi
printf '  exits 1 at "%s"\n' "freed: a free outside the allocator's bracket put a dropped list back"

# Hold each worker after the first until every task has arrived. The healthy
# program releases the workers while waiting for the launched count; the
# arrived-only mutant waits only for task arrival and releases after the group.
step "control: a missing idle-pool prerequisite is a setup failure"
: > idle-premise.txt
require_idle_pool idle-premise.txt > idle-premise-result.txt 2>&1
code=$?
if [ "$code" -ne 76 ] || ! grep -Fxq "FAIL: idle pool setup: the benchmark did not report its idle-pool step" idle-premise-result.txt; then
  echo "the idle-pool prerequisite did not fail as setup (exit $code):"; cat idle-premise-result.txt; fail_for_status "$code" idle-premise-result.txt
fi
printf '  exits 76 at "%s"\n' "FAIL: idle pool setup: the benchmark did not report its idle-pool step"
require_idle_pool answers.txt || exit "$?"
step "the idle pool fills when workers wait for task arrival"
mkdir -p latestart/iyi
cp "$REPO"/src/iyi/*.iyi latestart/iyi/
awk '/^  (@\[Effect\([^)]*\)\]; )?def self\.work : Nil$/ {
    print "  @[UnsafeReach(\"copy-only: idle start rendezvous\")]"
    print "  @@idle_starts : Int64 = 0_i64"
    print "  @[UnsafeReach(\"copy-only: idle start rendezvous\")]"
    print "  @@idle_release : Int64 = 0_i64"
    print "  def self.release_starts : Nil"
    print "    word(pointerof(@@idle_release)).value.set(1_i64)"
    print "  end"
    print "  def self.hold_start : Nil"
    print "    return if word(pointerof(@@idle_starts)).value.add(1_i64) == 0_i64"
    print "    limit = IyiMark.now_ns &+ 10000000000_u64"
    print "    while word(pointerof(@@idle_release)).value.get == 0_i64"
    print "      if IyiMark.now_ns >= limit"
    print "        message = \"FAIL: idle pool: a worker start was held past ten seconds\\n\""
    print "        __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "        __iyi_exit(76)"
    print "      end"
    print "      IyiThread.park_if_requested"
    print "      IyiThread.spin_pause"
    print "    end"
    print "    message = \"idle pool: a worker start waited until task arrival\\n\""
    print "    __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "  end"
    print
    found++
    if (getline <= 0 || $0 != "    {% if !flag?(:gc_none) && !flag?(:gc_boehm) %}") exit 3
    print; print "      hold_start"; inserted++; next
  }
  { print } END { if (found != 1 || inserted != 1) exit 3 }' \
  "$REPO/src/iyi/concurrency.iyi" > latestart/iyi/concurrency.iyi || { echo "the worker start is missing or ambiguous"; exit 76; }
if ! IYI_PATH="$WORK/latestart${PSEP}$REPO/src" "$IYI" build --release -Didle_force "$REPO/bench/concurrent_mark.iyi" -o latestart-run > build-latestart.log 2>&1; then
  fail_build build-latestart.log
fi
timeout -k 5 300 ./latestart-run > latestart.txt 2>&1
code=$?
if [ "$code" -ne 0 ] || ! grep -q "^idle pool: with" latestart.txt || ! grep -Fxq "idle pool: a worker start waited until task arrival" latestart.txt; then
  echo "the idle pool step did not hold on the late-start runtime (exit $code):"; tail -3 latestart.txt; fail_control "$code" latestart.txt
fi
echo "  $(grep -m1 '^idle pool: with' latestart.txt)"

step "failure proof: an idle pool step whose tasks wait only for each other is caught on that runtime"
awk '/^  def busy_until_stopped : Nil$/ { in_busy = 1; methods++ }
  in_busy && /^  end$/ { in_busy = 0; in_main = 1 }
  in_main && $0 == "            break unless arrived < cores || IyiWorkers.launched < cores.to_i32" {
    print "            break unless arrived < cores"; changed++; next }
  in_main && $0 == "  puts \"concurrent mark: every property held\"" { in_main = 0; ends++ }
  { print } END { if (methods != 1 || ends != 1 || changed != 1 || in_main) exit 3 }' \
  "$REPO/bench/concurrent_mark.iyi" > arrived_only.iyi || { echo "the idle wait is missing or ambiguous"; exit 76; }
if ! IYI_PATH="$WORK/latestart${PSEP}$REPO/src" "$IYI" build --release -Didle_force arrived_only.iyi -o arrived-only > build-arrived.log 2>&1; then
  fail_build build-arrived.log
fi
timeout -k 5 300 ./arrived-only > arrived.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || ! grep -Eq "^FAIL: idle pool: [12] of [0-9]+ workers waiting, and every worker the pool launched is one of them$" arrived.txt; then
  echo "the idle pool check did not fire (exit $code):"; tail -3 arrived.txt; fail_for_status "$code" arrived.txt
fi
printf '  exits 1 at "%s"\n' "$(grep -m1 '^FAIL: idle pool:' arrived.txt)"

# The pool's workers start one at a time, each called for by the one
# before it when its find leaves a task waiting (`IyiWorkers.stop_spinning`),
# and that call can be lost: a task half through its give-up at a back-edge
# - off its worker, not yet in the preempted queue - is not seen waiting,
# so a find that took the last task seen called nobody, and the tasks then
# took turns on the workers with none started. On the project's Mac (macOS
# 26.6, Apple M2 Pro, 10 cores) beside two other CI jobs the idle pool step
# read "9 of 10 workers waiting" so (job 134651603579), and in 1 of 150
# release runs beside 20 busy loops. A task that takes its turn while one
# waits and none is idle now starts the next worker
# (`IyiWorkers.turn_wanted?`). The copies below queue every task while the
# first worker is held, then observe a turn with no idle worker, no start in
# flight, and no start owed. Only the turn's start differs in the mutant.
turn_called="idle pool: a turn with queued work and no idle or spinning worker called for the next worker"
turn_lost="FAIL: idle pool: a turn with queued work and no idle or spinning worker called for no worker"
step "a turn with queued work calls for the next worker"
mkdir -p turn-held/iyi unstarted/iyi
cp "$REPO"/src/iyi/*.iyi turn-held/iyi/
awk -v called="$turn_called" -v lost="$turn_lost" 'function held() {
    print "  @[UnsafeReach(\"copy-only: turn proof words\")]"
    print "  @@first_held : Int64 = 0_i64"
    print "  @[UnsafeReach(\"copy-only: turn proof words\")]"
    print "  @@first_release : Int64 = 0_i64"
    print "  @[UnsafeReach(\"copy-only: turn proof words\")]"
    print "  @@turn_once : Int64 = 0_i64"
    print "  @[UnsafeReach(\"copy-only: turn proof words\")]"
    print "  @@turn_launched : Int64 = 0_i64"
    print "  @[UnsafeReach(\"copy-only: turn proof words\")]"
    print "  @@turn_owes : Int64 = 0_i64"
    print "  def self.release_first : Nil"
    print "    word(pointerof(@@first_release)).value.set(1_i64)"
    print "  end"
    print "  def self.hold_first : Nil"
    print "    return unless word(pointerof(@@first_held)).value.add(1_i64) == 0_i64"
    print "    limit = IyiMark.now_ns &+ 10000000000_u64"
    print "    while word(pointerof(@@first_release)).value.get == 0_i64"
    print "      if IyiMark.now_ns >= limit"
    print "        message = \"FAIL: idle pool: the first worker was held past ten seconds\\n\""
    print "        __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "        __iyi_exit(76)"
    print "      end"
    print "      IyiThread.park_if_requested"
    print "      IyiThread.spin_pause"
    print "    end"
    print "  end"
    print "  def self.turn_arm : Bool"
    print "    return false unless word(pointerof(@@launched)).value.get == 1_i64 && word(pointerof(@@idle)).value.get == 0_i64 && word(pointerof(@@spinning)).value.get == 0_i64 && word(pointerof(@@owed)).value.get == 0_i64"
    print "    return false unless word(pointerof(@@turn_once)).value.compare_and_set(0_i64, 1_i64)[1]"
    print "    word(pointerof(@@turn_launched)).value.set(word(pointerof(@@launched)).value.get)"
    print "    word(pointerof(@@turn_owes)).value.set(owes.to_i64)"
    print "    true"
    print "  end"
    print "  def self.turn_verdict : Nil"
    print "    if word(pointerof(@@launched)).value.get > word(pointerof(@@turn_launched)).value.get || owes.to_i64 > word(pointerof(@@turn_owes)).value.get"
    print "      message = \"" called "\\n\""
    print "      __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "      return"
    print "    end"
    print "    message = \"" lost "\\n\""
    print "    __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "    __iyi_exit(1)"
    print "  end"
  }
  /^  def self\.stop_spinning\(st : IyiSchedulerState, found : Bool\) : Nil$/ { in_stop = 1; stop_methods++ }
  /^  private def self\.turn_wanted\?\(st : IyiSchedulerState, fiber : IyiFiber\) : Bool$/ { in_turn = 1; turn_methods++ }
  in_stop && $0 == "    wake_one if found && work_waiting?" { uncalled++; prev = $0; next }
  /^  (@\[Effect\([a-z_:]+\)\]; )?def self\.work : Nil$/ {
    held(); declared++; print
    if (getline <= 0 || $0 != "    {% if !flag?(:gc_none) && !flag?(:gc_boehm) %}") exit 3
    print; print "      hold_first"; inserted++; prev = $0; next
  }
  in_turn && prev == "    return false unless work_waiting?" && $0 == "    wake_one" { print "    turn_armed = turn_arm"; print; print "    turn_verdict if turn_armed"; hooked++; prev = $0; next }
  in_stop && /^  end$/ { in_stop = 0 }
  in_turn && /^  end$/ { in_turn = 0 }
  { prev = $0; print } END { if (stop_methods != 1 || turn_methods != 1 || uncalled != 1 || declared != 1 || inserted != 1 || hooked != 1 || in_stop || in_turn) exit 3 }' \
  "$REPO/src/iyi/concurrency.iyi" > turn-held/iyi/concurrency.iyi || { echo "a turn proof anchor is missing or ambiguous"; exit 76; }
if ! IYI_PATH="$WORK/turn-held${PSEP}$REPO/src" "$IYI" build --release -Dunstarted_force "$REPO/bench/concurrent_mark.iyi" -o turn-held-run > build-turn-held.log 2>&1; then
  fail_build build-turn-held.log
fi
timeout -k 5 300 ./turn-held-run > turn-held.txt 2>&1
code=$?
if [ "$code" -ne 0 ] || ! grep -q "^idle pool: with" turn-held.txt || [ "$(grep -Fxc "$turn_called" turn-held.txt)" -ne 1 ]; then
  echo "the held turn control did not call for the next worker and fill the pool (exit $code):"; tail -5 turn-held.txt; fail_control "$code" turn-held.txt
fi
echo "  $turn_called"
step "failure proof: a turn with queued work calls for no worker"
cp turn-held/iyi/*.iyi unstarted/iyi/
awk '/^  private def self\.turn_wanted\?\(st : IyiSchedulerState, fiber : IyiFiber\) : Bool$/ { in_turn = 1; methods++ }
  in_turn && prev == "    turn_armed = turn_arm" && $0 == "    wake_one" { removed++; prev = $0; next }
  in_turn && /^  end$/ { in_turn = 0 }
  { prev = $0; print } END { if (methods != 1 || removed != 1 || in_turn) exit 3 }' turn-held/iyi/concurrency.iyi > unstarted/iyi/concurrency.iyi || { echo "the turn start is missing or ambiguous"; exit 76; }
if ! IYI_PATH="$WORK/unstarted${PSEP}$REPO/src" "$IYI" build --release -Dunstarted_force "$REPO/bench/concurrent_mark.iyi" -o unstarted-run > build-unstarted.log 2>&1; then
  fail_build build-unstarted.log
fi
timeout -k 5 300 ./unstarted-run > unstarted.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || ! grep -Fxq "$turn_lost" unstarted.txt; then
  echo "the turn that called for no worker was not caught (exit $code):"; tail -5 unstarted.txt; fail_for_status "$code" unstarted.txt
fi
printf '  exits 1 at "%s"\n' "$turn_lost"

# The first collection's wait for every helper to reach its park, put back.
# The helper is held before it counts itself ready. The same hook runs in
# both copies and reports if it observes the first collection waiting for
# that count before the program has released the helper. The broken copy
# publishes that state from inside its restored wait; no timer is a verdict.
mkdir -p held-helpers/iyi
cp "$REPO"/src/iyi/*.iyi held-helpers/iyi/
make_crowded_copy() {
  awk 'function forced() {
    print "      # Copy only (concurrent_mark: the first-collection proof): a helper waits here until the program releases it."
    print "      @[UnsafeReach(\"copy-only: the release word, set and read through its address\")]"
    print "      @@forced_ready : UInt64 = 0_u64"
    print "      @[UnsafeReach(\"copy-only: the first collection is waiting for helper readiness\")]"
    print "      @@forced_waiting : UInt64 = 0_u64"
    print ""
    print "      def self.release_ready : Nil"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@forced_ready).address).value.set(1_u64)"
    print "      end"
    print ""
    print "      def self.forced_ready? : Bool"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@forced_ready).address).value.get != 0_u64"
    print "      end"
    print "      def self.note_ready_wait : Nil"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@forced_waiting).address).value.set(1_u64)"
    print "      end"
    print ""
    print "      def self.ready_waiting? : Bool"
    print "        Pointer(Atomic(UInt64)).new(pointerof(@@forced_waiting).address).value.get != 0_u64"
    print "      end"
    print ""
    print ""
  }
  /^      (@\[Effect\([a-z_:]+\)\]; )?def self\.helper_main\(seen : UInt64\) : Nil$/ { forced(); declared++; in_helper = 1; previous = $0; print; next }
  in_helper && /^        w = worker$/ {
    candidates++
    if (previous ~ /^      (@\[Effect\([a-z_:]+\)\]; )?def self\.helper_main\(seen : UInt64\) : Nil$/) adjacent++
    print
    print "        ready_limit = IyiMark.now_ns &+ 10000000000_u64"
    print "        while !IyiMark.forced_ready?"
    print "          if IyiMark.ready_waiting?"
    print "            __iyi_write(2, \"FAIL: crowded: the first collection waited for a held helper\\n\".to_unsafe.as(Void*), 61_u64)"
    print "            __iyi_exit(1)"
    print "          end"
    print "          if IyiMark.now_ns >= ready_limit"
    print "            message = \"FAIL: crowded: the helper was held past ten seconds\\n\""
    print "            __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "            __iyi_exit(76)"
    print "          end"
    print "          IyiThread.park_if_requested"
    print "          spin_pause"
    print "        end"
    print "        pool_word(512_u64).value.add(1_u64)"
    hooked++; previous = $0; next
  }
  in_helper && /^      end$/ { in_helper = 0 }
  { previous = $0; print } END { if (declared != 1 || candidates != 1 || adjacent != 1 || hooked != 1 || in_helper) exit 3 }' "$1" > "$2" || {
    echo "FAIL: gate setup: the crowded helper method or entry is missing or ambiguous"
    return 76
  }
}
step "controls: the crowded splice rejects missing and duplicate helper entries"
printf '%s\n' '      def self.helper_main(seen : UInt64) : Nil' '      end' '        w = worker' > crowded-missing.iyi
printf '%s\n' '      def self.helper_main(seen : UInt64) : Nil' '        w = worker' '        w = worker' '      end' > crowded-duplicate.iyi
for shape in missing duplicate; do
  make_crowded_copy "crowded-$shape.iyi" "crowded-$shape.out" > "crowded-$shape.txt" 2>&1
  code=$?
  if [ "$code" -ne 76 ] || ! grep -Fxq "FAIL: gate setup: the crowded helper method or entry is missing or ambiguous" "crowded-$shape.txt"; then
    echo "the crowded splice accepted $shape entries (exit $code):"; cat "crowded-$shape.txt"; fail_for_status "$code" "crowded-$shape.txt"
  fi
  printf '  exits 76 at "%s"\n' "FAIL: gate setup: the crowded helper method or entry is missing or ambiguous"
done
step "control: the first collection returns while helpers are held"
make_crowded_copy "$REPO/src/iyi/prelude.iyi" held-helpers/iyi/prelude.iyi || exit "$?"
if ! IYI_PATH="$WORK/held-helpers${PSEP}$REPO/src" "$IYI" build --release -Dready_force crowded.iyi -o crowded-held > build-held-helpers.log 2>&1; then
  fail_build build-held-helpers.log
fi
timeout -k 5 120 ./crowded-held > crowded-held.txt 2>&1
code=$?
if [ "$code" -ne 0 ] || ! grep -q '^crowded: ' crowded-held.txt; then
  echo "the hook alone, helpers held until a collection returns, did not pass (exit $code):"; tail -3 crowded-held.txt; fail_control "$code" crowded-held.txt
fi
echo "  the hook alone, exits 0: $(grep -m1 '^crowded: ' crowded-held.txt)"
step "failure proof: a first collection that waits for every helper to reach its park is caught"
mkdir -p ready/iyi
cp held-helpers/iyi/*.iyi ready/iyi/
awk '/^      def self\.start_helpers\(count : UInt64\) : Nil$/ { inside = 1; methods++ }
  inside && /^          @@helpers = @@helpers \+ 1_u64$/ { made++; previous = $0; print; next }
  inside && previous == "          @@helpers = @@helpers + 1_u64" && /^        end$/ { print; print "        ready_limit = IyiMark.now_ns &+ 10000000000_u64"; print "        while pool_word(512_u64).value.get < @@helpers"; print "          IyiMark.note_ready_wait"; print "          if IyiMark.now_ns >= ready_limit"; print "            message = \"FAIL: crowded: the readiness wait was held past ten seconds\\n\""; print "            __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"; print "            __iyi_exit(76)"; print "          end"; print "          spin_pause"; print "        end"; waited++; previous = $0; next }
  inside && /^      end$/ { inside = 0 }
  { previous = $0; print } END { if (methods != 1 || made != 1 || waited != 1 || inside) exit 3 }' held-helpers/iyi/prelude.iyi > ready/iyi/prelude.iyi || { echo "the helpers' start this proof changes is missing or ambiguous"; exit 76; }
if ! IYI_PATH="$WORK/ready${PSEP}$REPO/src" "$IYI" build --release -Dready_force crowded.iyi -o crowded-ready > build-ready.log 2>&1; then
  fail_build build-ready.log
fi
timeout -k 5 120 ./crowded-ready > crowded-ready.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || ! grep -Fxq 'FAIL: crowded: the first collection waited for a held helper' crowded-ready.txt; then
  echo "the first collection's wait was not caught (exit $code):"; tail -3 crowded-ready.txt; fail_for_status "$code" crowded-ready.txt
fi
printf '  exits 1 at "%s"\n' 'FAIL: crowded: the first collection waited for a held helper'
# This copy waits after the collector has resumed the watcher but before it
# returns to the allocating caller. The watcher must not release a helper
# merely because the collection count changed inside the collector.
step "failure proof: a readiness wait after the watcher resumes is caught"
mkdir -p ready-after-release/iyi
cp held-helpers/iyi/*.iyi ready-after-release/iyi/
awk '/^        def self\.finish_stopped\(started : UInt64, others : Int64\) : Nil$/ { inside = 1; methods++ }
  inside && /^          IyiThread\.resume_others\(others\)$/ {
    print
    print "          ready_limit = IyiMark.now_ns &+ 10000000000_u64"
    print "          while pool_word(512_u64).value.get < @@helpers"
    print "            IyiMark.note_ready_wait"
    print "            if IyiMark.now_ns >= ready_limit"
    print "              message = \"FAIL: crowded setup: the post-release readiness wait was held past ten seconds\\n\""
    print "              __iyi_write(2, message.to_unsafe.as(Void*), message.bytesize.to_u64)"
    print "              __iyi_exit(76)"
    print "            end"
    print "            spin_pause"
    print "          end"
    inserted++; next
  }
  inside && /^        end$/ { inside = 0 }
  { print } END { if (methods != 1 || inserted != 1 || inside) exit 3 }' held-helpers/iyi/prelude.iyi > ready-after-release/iyi/prelude.iyi || { echo "the post-release readiness anchor is missing or ambiguous"; exit 76; }
if ! IYI_PATH="$WORK/ready-after-release${PSEP}$REPO/src" "$IYI" build --release -Dready_force crowded.iyi -o crowded-ready-after-release > build-ready-after-release.log 2>&1; then
  fail_build build-ready-after-release.log
fi
timeout -k 5 120 ./crowded-ready-after-release > crowded-ready-after-release.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || ! grep -Fxq 'FAIL: crowded: the first collection waited for a held helper' crowded-ready-after-release.txt; then
  echo "the post-release readiness wait was not caught (exit $code):"; tail -3 crowded-ready-after-release.txt; fail_for_status "$code" crowded-ready-after-release.txt
fi
printf '  exits 1 at "%s"\n' 'FAIL: crowded: the first collection waited for a held helper'
# The index of the layouts and the clearing of chunks, compared with the slow way as the program runs (bench/lib/mark_checked.py). A
# broken one of these keeps or frees the wrong object long after, so the checks in the copy name it where it happens.
PY=""
for candidate in python3 python; do
  if "$candidate" -c 'import sys; sys.exit(0 if sys.version_info[0] == 3 else 1)' >/dev/null 2>&1; then PY="$candidate"; break; fi
done
checked_run() {
  local name="$1" flags="$2" expected="$3" code wanted=1
  [ "$name" = intact ] && wanted=0
  mkdir -p "checked-$name/iyi"
  cp "$REPO"/src/iyi/*.iyi "checked-$name/iyi/"
  "$PY" "$REPO/bench/lib/mark_checked.py" "$REPO/src/iyi/prelude.iyi" "$name" "checked-$name/iyi/prelude.iyi" || exit 76
  if ! IYI_PATH="$WORK/checked-$name${PSEP}$REPO/src" "$IYI" build $flags "$REPO/bench/concurrent_mark_checked.iyi" -o "checked-$name/run" > "build-checked-$name.log" 2>&1; then
    fail_build "build-checked-$name.log"
  fi
  timeout -k 5 300 "./checked-$name/run" > "checked-$name.txt" 2>&1
  code=$?
  if [ "$code" -ne "$wanted" ] || ! grep -Fxq "$expected" "checked-$name.txt"; then
    echo "the checked prelude ($name $flags) did not end with \"$expected\" (exit $code):"; tail -3 "checked-$name.txt"; fail_for_status "$code" "checked-$name.txt"
  fi
  printf '  %s %s: exits %s at "%s"\n' "$name" "$flags" "$code" "$expected"
}
step "the index of the layouts and the clearing of chunks, checked as the program runs"
checked_run intact "" "checked: every list and block read back whole"
if ! not_asked "the ids of blocks that cross partitions" -Dheap_partitions; then
  checked_run intact -Dheap_partitions "checked: every list and block read back whole"
  step "failure proofs: the ids of blocks that cross partitions, in the index and not searched for"
  checked_run far-ids-indexed -Dheap_partitions "CHECK: the index of the layouts is larger than 64 MB"
  checked_run far-ids-dropped -Dheap_partitions "CHECK: the index and the search give two layouts for one type"
fi
step "failure proofs: a place in the index one off, a block's fourth word not cleared, and a carved page's worth linked past its end or numbered wrongly"
checked_run index-one-off "" "CHECK: the index and the search give two layouts for one type"
checked_run fourth-word-kept "" "CHECK: a cleared block has old bytes in it"
checked_run last-link-kept "" "CHECK: a carved list leaves its page's worth"
checked_run carved-place-off "" "CHECK: a carved chunk has another's place"

# Four proofs and the failed-query control follow. They exist only where the
# wake boost in thread.iyi and the helper cap and thread counts in prelude.iyi
# are compiled, so off Windows this exit names them rather than passing silently.
if [ "$PSEP" = ":" ]; then
  echo "platform: the wake boost, helper cap, and thread-count proofs and the failed-query control run only on Windows"
  echo "workdir $WORK"
  echo "concurrent mark: every step that exists on this platform held"
  exit 0
fi

step "failure proof: helpers created with Windows priority boost enabled are detected"
mkdir -p boosted/iyi
cp "$REPO"/src/iyi/*.iyi boosted/iyi/
awk '/^    (@\[Effect\([a-z_:]+\)\]; )?def self\.start_helper\(entry : UInt64, argument : UInt64\) : Nil$/ { inside = 1; methods++ }
  inside && /^        LibC\.SetThreadPriorityBoost\(h, 1_i32\)$/ { print "        # the helpers keep the boost"; found++; next }
  inside && /^    end$/ { inside = 0 }
  { print } END { if (methods != 1 || found != 1 || inside) exit 3 }' \
  "$REPO/src/iyi/thread.iyi" > boosted/iyi/thread.iyi || { echo "the helper boost call is missing or ambiguous"; exit 76; }
if ! IYI_PATH="$WORK/boosted${PSEP}$REPO/src" "$IYI" build --release "$REPO/bench/concurrent_mark.iyi" -o boosted-run > build-boosted.log 2>&1; then
  fail_build build-boosted.log
fi
# The shipped build also reports wake timing while pinned beside a spinner.
# Timing is informational: the boosted copy exits at the structural boost
# check before it reaches the wake measurements.
cat > spin.iyi <<'IYI'
module spin

import std/file::{File}

File.touch("spin-ready")
deadline = IyiMark.now_ns + 300000000000_u64
x = 0_i64
while !File.file?("spin-stop") && IyiMark.now_ns < deadline
  i = 0_i64
  while i < 1000000_i64
    x = x &+ i
    i = i + 1_i64
  end
end
puts "spun #{x}"
IYI
if ! "$IYI" build --release spin.iyi -o spin > build-spin.log 2>&1; then
  fail_build build-spin.log
fi
# `./$1` held to two processors beside the spinner, its output in `$2`.
pinned_run() {
  rm -f spin-ready spin-stop
  MSYS_NO_PATHCONV=1 cmd /c start "" /b /affinity 3 spin.exe > spin.txt 2>&1
  for wait in $(seq 1 100); do [ -f spin-ready ] && break; sleep 0.1; done
  [ -f spin-ready ] || { echo "FAIL: wake setup: the spinner did not start"; exit 76; }
  MSYS_NO_PATHCONV=1 timeout -k 5 300 cmd /c start "" /b /wait /affinity 3 "$1.exe" pinned > "$2" 2>&1
  pinned_status=$?
  touch spin-stop
  sleep 1
  return "$pinned_status"
}
pinned_run marks pinned.txt
code=$?
if [ "$code" -ne 0 ] || ! grep -Fxq "concurrent mark: every property held" pinned.txt || ! grep -q "^wake: the program's thread woke the helpers" pinned.txt; then
  echo "the shipped build, held to two processors beside a spinner failed (exit $code):"; tail -3 pinned.txt; fail_control "$code" pinned.txt
fi
echo "  the shipped build, held to two processors beside a spinner: $(grep -m1 '^wake: the program' pinned.txt)"
# The decider is the structural check: a copy that drops the boost leaves the
# runtime's threads with it on, and the program fails by name on its one run,
# which the wake's timing cannot change. The pinned effect copy is never built:
# the structural check fails before the wake is reached, so it would only
# repeat the same run.
timeout -k 5 300 ./boosted-run > boosted.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || ! grep -Eq '^FAIL: wake boost: [0-9]+ threads of this process have the priority boost off, the mark asked for [0-9]+ helpers$' boosted.txt; then
  echo "the boost check did not fire (exit $code):"; tail -3 boosted.txt; fail_for_status "$code" boosted.txt
fi
printf '  exits 1 at "%s"\n' "$(grep -m1 '^FAIL: wake boost' boosted.txt)"

# A copy in which the OS query fails must be rejected as setup failure, not
# miscounted as a boosted thread and accepted as the mutant's catch.
step "control: an unreadable Windows priority boost is a setup failure"
awk '/^      def self\.count_boost_off : UInt64$/ { inside = 1; methods++ }
  inside && $0 == "            queried = LibBoost.GetThreadPriorityBoost(thread, pointerof(disabled))" {
    print "            queried = 0_i32"; changed++; next
  }
  inside && /^      end$/ { inside = 0 }
  { print } END { if (methods != 1 || changed != 1 || inside) exit 3 }' "$REPO/bench/concurrent_mark.iyi" > boost-query-failed.iyi || { echo "the boost query anchor is missing or ambiguous"; exit 76; }
if ! "$IYI" build --release boost-query-failed.iyi -o boost-query-failed > build-boost-query-failed.log 2>&1; then
  fail_build build-boost-query-failed.log
fi
timeout -k 5 300 ./boost-query-failed > boost-query-failed.txt 2>&1
code=$?
if [ "$code" -ne 76 ] || ! grep -Fxq "FAIL: wake boost setup: cannot query a process thread's priority boost" boost-query-failed.txt || grep -q '^FAIL: wake boost: ' boost-query-failed.txt; then
  echo "the failed boost query was not reported as setup failure (exit $code):"; tail -3 boost-query-failed.txt; fail_for_status "$code" boost-query-failed.txt
fi
printf '  exits 76 at "%s"\n' "FAIL: wake boost setup: cannot query a process thread's priority boost"

step "failure proof: a mark beside a busy program that asks for every helper is caught"
mkdir -p greedy/iyi
cp "$REPO"/src/iyi/*.iyi greedy/iyi/
awk '/^        (@\[Effect\([a-z_:]+\)\]; )?def self\.start_concurrent : Bool$/ { inside = 1; methods++ }
  inside && /^            helpers = free if helpers > free$/ { found++; next }
  inside && /^        end$/ { inside = 0 }
  { print } END { if (methods != 1 || found != 1 || inside) exit 3 }' \
  "$REPO/src/iyi/prelude.iyi" > greedy/iyi/prelude.iyi || { echo "the cap this proof removes is not in the prelude any more"; exit 76; }
if ! IYI_PATH="$WORK/greedy${PSEP}$REPO/src" "$IYI" build --release "$REPO/bench/concurrent_mark.iyi" -o greedy-run > build-greedy.log 2>&1; then
  fail_build build-greedy.log
fi
timeout -k 5 300 ./greedy-run > greedy.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || ! grep -Eq "^FAIL: share: with [0-9]+ threads of the program's on [0-9]+ cores, the mark beside them asked for [0-9]+ helpers rather than 1$" greedy.txt; then
  echo "the share check did not fire (exit $code):"; tail -3 greedy.txt; fail_for_status "$code" greedy.txt
fi
printf '  exits 1 at "%s"\n' "$(grep -m1 '^FAIL: share:' greedy.txt)"

# The pool's waiting workers counted as threads of the program's again,
# as they were: the idle pool's mark asks for one helper, and the idle
# pool check exits 1.
step "failure proof: a mark beside an idle pool that counts its waiting workers is caught"
mkdir -p counted/iyi
cp "$REPO"/src/iyi/*.iyi counted/iyi/
awk '/^        (@\[Effect\([a-z_:]+\)\]; )?def self\.start_concurrent : Bool$/ { inside = 1; methods++ }
  inside && /^            threads = threads > waiting \? threads - waiting : 1_u64$/ { found++; next }
  inside && /^        end$/ { inside = 0 }
  { print } END { if (methods != 1 || found != 1 || inside) exit 3 }' \
  "$REPO/src/iyi/prelude.iyi" > counted/iyi/prelude.iyi || { echo "the line this proof removes is not in the prelude any more"; exit 76; }
if ! IYI_PATH="$WORK/counted${PSEP}$REPO/src" "$IYI" build --release "$REPO/bench/concurrent_mark.iyi" -o counted-run > build-counted.log 2>&1; then
  fail_build build-counted.log
fi
timeout -k 5 300 ./counted-run > counted.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || ! grep -Eq "^FAIL: idle pool: with [0-9]+ threads of the program's on [0-9]+ cores, [0-9]+ of them pool workers waiting, the mark beside them asked for [0-9]+ helper$" counted.txt; then
  echo "the idle pool check did not fire (exit $code):"; tail -3 counted.txt; fail_for_status "$code" counted.txt
fi
printf '  exits 1 at "%s"\n' "$(grep -m1 '^FAIL: idle pool:' counted.txt)"

# Every worker of a started pool counted free, running or not: the busy
# pool's mark asks for every helper, and the busy pool check exits 1.
step "failure proof: a mark beside a busy pool that counts its running workers free is caught"
mkdir -p pooled/iyi
cp "$REPO"/src/iyi/*.iyi pooled/iyi/
awk '/^        (@\[Effect\([a-z_:]+\)\]; )?def self\.start_concurrent : Bool$/ { inside = 1; methods++ }
  inside && /^            waiting = IyiScheduler\.waiting_threads$/ { found += gsub(/IyiScheduler\.waiting_threads/, "IyiWorkers.started? ? IyiWorkers.count.to_u64 : IyiScheduler.waiting_threads") }
  inside && /^        end$/ { inside = 0 }
  { print } END { if (methods != 1 || found != 1 || inside) exit 3 }' \
  "$REPO/src/iyi/prelude.iyi" > pooled/iyi/prelude.iyi || { echo "the line this proof changes is not in the prelude any more"; exit 76; }
if ! IYI_PATH="$WORK/pooled${PSEP}$REPO/src" "$IYI" build --release "$REPO/bench/concurrent_mark.iyi" -o pooled-run > build-pooled.log 2>&1; then
  fail_build build-pooled.log
fi
timeout -k 5 300 ./pooled-run > pooled.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || ! grep -Eq "^FAIL: busy pool: with [0-9]+ pool workers running on [0-9]+ cores, 0 waiting, the mark beside them asked for [0-9]+ helpers rather than 1$" pooled.txt; then
  echo "the busy pool check did not fire (exit $code):"; tail -3 pooled.txt; fail_for_status "$code" pooled.txt
fi
printf '  exits 1 at "%s"\n' "$(grep -m1 '^FAIL: busy pool:' pooled.txt)"

# The rule itself, over core counts this machine may not have: how many
# helpers a mark beside one program thread starts with, on Windows and off it.
step "the helpers a mark beside one program thread starts with, by cores and platform"
if ! IYI_PATH="$REPO/src" "$IYI" build --release "$REPO/bench/fixtures/first_helpers.iyi" -o first-run > build-first.log 2>&1; then
  fail_build build-first.log
fi
timeout -k 5 60 ./first-run > first.txt 2>&1
code=$?
if [ "$code" -ne 0 ] || ! grep -Fxq "first helpers: held" first.txt; then
  echo "the first helpers check failed (exit $code):"; tail -3 first.txt; fail_for_status "$code" first.txt
fi

step "failure proof: Windows left on the other systems' rule is caught"
mkdir -p first/iyi
cp "$REPO"/src/iyi/*.iyi first/iyi/
awk '/^        return 8_u64 if windows$/ { found++; next } { print } END { if (found != 1) exit 3 }' \
  "$REPO/src/iyi/prelude.iyi" > first/iyi/prelude.iyi || { echo "the line this proof removes is not in the prelude any more"; exit 76; }
if ! IYI_PATH="$WORK/first${PSEP}$REPO/src" "$IYI" build --release "$REPO/bench/fixtures/first_helpers.iyi" -o first-mutant > build-first-mutant.log 2>&1; then
  fail_build build-first-mutant.log
fi
timeout -k 5 60 ./first-mutant > first-mutant.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || ! grep -Fxq "FAIL: first helpers: 8 cores, windows true: 7 rather than 8" first-mutant.txt; then
  echo "the first helpers check did not fire (exit $code):"; tail -3 first-mutant.txt; fail_for_status "$code" first-mutant.txt
fi
printf '  exits 1 at "%s"\n' "$(grep -m1 '^FAIL: first helpers:' first-mutant.txt)"

echo "workdir $WORK"
echo "concurrent mark: every step held"
exit 0
