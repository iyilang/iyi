#!/usr/bin/env bash
# The phases that take a module's functions on several threads (compiler/foundation/parallel): the native phase
# (native/driver compile_ahead) and the IR verifier, and both at once beside the lowering (native/driver NativeStream).
# What they write must not depend on the number of threads.
#
# 1. The driver (bench/native_parallel_exercise.iyi) builds.
# 2. run_parallel runs every step once, gives no two threads one worker number, and keeps a step's panic a value; so does
#    feed_parallel with the pieces it is given one after another, which only the feed holds while collections run.
# 3. How many threads a phase takes: one for a small phase, at most eight by itself, and what IYI_COMPILER_THREADS names.
# 4. A module of 243 functions for x86_64 Linux, aarch64 darwin and x86_64 Windows: the object is the same bytes at 1, 2,
#    8 and 24 threads, and 30 times in a row at 8; and the same again when the threads compile the functions while the
#    module is made, one of them declared until functions that take its address are compiled, and `memcpy` likewise.
# 5. The first refusal in the module's order is the one told, and the verifier lists its errors in that order, at any
#    number of threads.
# 6. No thread writes to an object the module, the symbol table or the target's description reaches. A class variable the
#    threads reach is the compiler's to refuse (proved in 8): with 2, that nothing is shared and written.
# 7. A collection at any moment of a phase takes nothing of it: phases whose every step collects, with more threads than the
#    pool has workers, so most start after the first ones' collections; and the collection a compile that optimizes makes on
#    one of its threads, on a stack of the 256 KiB a program has that asks for no more. The driver of these is a --release build, as the compiler is: a debug
#    build keeps in its frames what an optimized one has forgotten.
#    How many collections there are is counted, not timed: a step runs the one that is due whichever thread takes it, and the
#    next none; and the budget a collection left comes down where a def is taken up.
# 8. Mutation proofs.
#
#   bench/native_parallel_exercise.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
REPO=$(pwd)
. bench/lib/host.sh || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then
  echo "a functional Python interpreter is required" >&2
  exit 1
fi
if [ "$HOST_OS" = darwin ]; then
  export PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:"$PATH"
  export LIBRARY_PATH=${LIBRARY_PATH:-/opt/homebrew/opt/bdw-gc/lib}
fi
export IYI_PATH="$(native_path "$REPO/src")"
unset IYI_COMPILER_THREADS IYI_WORKERS
WORK=$(mktemp -d "${TMPDIR:-/tmp}/native-parallel.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
failed=0
fail() { echo "FAIL: $*"; failed=1; }
. bench/lib/bounded_run.sh
. bench/lib/mutation.sh

DRV="$WORK/parallel$EXE"
build_driver() {
  local out=$1
  shift
  ./bin/iyi build "$@" -o "$(native_path "$out")" "$(native_path bench/native_parallel_exercise.iyi)" >"$out.log" 2>&1
}

# run_driver DRV THREADS ARG...: the driver with IYI_COMPILER_THREADS=THREADS (unset for 0), at most 120 seconds. Its
# output is in $WORK/run.out and $WORK/run.err; the status is 0 when it exited 0, and 1 for anything else it did.
run_driver() {
  local drv=$1 threads=$2
  shift 2
  if [ "$threads" -eq 0 ]; then
    bounded_run 120 "$drv" "$WORK/run" "$@"
  else
    IYI_COMPILER_THREADS=$threads bounded_run 120 "$drv" "$WORK/run" "$@"
  fi
  case $? in
    0) [ "$(cat "$WORK/run.status")" = 0 ] ;;
    1) echo "the driver did not end in 120 s: $*"; return 1 ;;
    *) echo "the driver could not be run: $*"; exit 2 ;;
  esac
}

echo "== 1. build the driver"
if ! build_driver "$DRV"; then
  cat "$DRV.log"
  echo "SOME NATIVE PARALLEL CHECKS FAILED"
  exit 1
fi

# Functions of many sizes, each with a struct type of its own, a call of the one before it and, every sixth, a jump table.
"$PY" - "$(native_path "$WORK")" <<'PY'
import sys

def module(triple, layout, bad=(), refused=(), count=240):
    out = ['; iyi-ir 1', 'module "parallel"', f'target triple = "{triple}"', f'target datalayout = "{layout}"',
           '@table = internal global [4 x i64] zeroinitializer, align 8',
           '@one = internal global i64 1, align 8', '@two = internal global i64 2, align 8']
    for k in range(count):
        out.append(f'%S{k} = type {{ i8, i{8 << (k % 4)}, [{k % 5 + 1} x i32], double, ptr }}')
    for k in range(count):
        out += ['', f'define internal i64 @f{k}(i64 %n, ptr %p) {{', 'entry:',
                f'  %s = alloca %S{k}, align 8',
                f'  %a = getelementptr %S{k}, ptr %s, i64 0, i32 2, i64 {k % 5}',
                f'  store i32 {k}, ptr %a, align 4',
                f'  %d = getelementptr %S{k}, ptr %s, i64 0, i32 3',
                '  store double 0x3FF0000000000000, ptr %d, align 8',
                f'  %v = load %S{k}, ptr %s, align 8',
                f'  %i = extractvalue %S{k} %v, 3',
                '  %x0 = fptosi double %i to i64']
        last = 'x0'
        for j in range(1 + (k * 37) % 60):
            op = ('add', 'xor', 'mul', 'sub')[j % 4]
            out.append(f'  %x{j + 1} = {op} i64 %{last}, {"%n" if j % 3 else str(1000 + j * k)}')
            last = f'x{j + 1}'
        # One or the other: a function that took the address of @late too early is compiled again whatever else it did.
        out.append('  store ptr @late, ptr %p, align 8' if k % 2 else
                   '  intrinsic llvm.memcpy.p0.p0.i64(ptr %p, ptr @table, i64 100, i1 false)')
        if k:
            out.append(f'  %c = call i64 (i64, ptr) @f{k - 1}(i64 %{last}, ptr @table)')
            last = 'c'
        if k in refused:
            out.append('  store i64 add (i64 ptrtoint (ptr @one to i64), i64 ptrtoint (ptr @two to i64)), ptr %p, align 8')
        if k % 6 == 0:
            cases = ', '.join(f'i64 {j}, label %case{j}' for j in range(8))
            out.append(f'  switch i64 %{last}, label %done [ {cases} ]')
            for j in range(8):
                out += [f'case{j}:', f'  ret i64 {j * k}']
            out.append('done:')
        out += ['  ret i32 0' if k in bad else f'  ret i64 %{last}', '}']
    out += ['', 'define void @late() {', 'entry:', '  ret void', '}',
            '', 'define ptr @memcpy(ptr %to, ptr %from, i64 %n) {', 'entry:', '  ret ptr %to', '}']
    out += ['', 'define i32 @main() {', 'entry:', f'  %r = call i64 (i64, ptr) @f{count - 1}(i64 3, ptr @table)',
            '  %t = trunc i64 %r to i32', '  ret i32 %t', '}', '']
    return '\n'.join(out)

work = sys.argv[1]
targets = {
    'linux': ('x86_64-unknown-linux-gnu', 'e-m:e-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128'),
    'darwin': ('aarch64-apple-darwin', 'e-m:o-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-n32:64-S128-Fn32'),
    'windows': ('x86_64-pc-windows-msvc', 'e-m:w-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128'),
}
texts = {name: module(*target) for name, target in targets.items()}
# The largest function that breaks a rule is not the first one: the threads take the functions largest first.
texts['bad'] = module(*targets['linux'], bad=(200, 7, 90, 40))
texts['refused'] = module(*targets['linux'], refused=(6, 100, 34))
for name, text in texts.items():
    with open(f'{work}/{name}.ir', 'w', newline='\n') as out:
        out.write(text)
PY
[ $? -eq 0 ] || { echo "the modules could not be written"; exit 1; }

echo "== 2. every step once, a worker number a thread, a panic a value"
steps_check() {
  local threads
  for threads in 2 4 8; do
    run_driver "$1" 0 steps 5000 "$threads" || { cat "$WORK/run.err" | tail -3; return 1; }
  done
}
steps_check "$DRV" || fail "the steps of a phase"
feed_check() {
  local threads
  for threads in 1 2 8 24; do
    run_driver "$1" 0 feed 12 "$threads" || { tail -3 "$WORK/run.err"; return 1; }
  done
}
feed_check "$DRV" || fail "the pieces of a feed"

echo "== 3. the threads a phase takes"
threads_check() {
  local drv=$1 said
  # steps, weight, share: the weight pays for less than one thread, for two, for more than eight; more shares than steps.
  said=$(for size in "300 100 4000" "300 7999 4000" "3 900000 4000"; do
    "$drv" threads $size
    IYI_COMPILER_THREADS=24 "$drv" threads $size
    IYI_COMPILER_THREADS=1 "$drv" threads $size
    IYI_WORKERS=1 "$drv" threads $size
  done | tr '\r\n' '  ' | tr -s ' ')
  # The third size takes three threads, or fewer on a host with fewer processors.
  case "$said" in
    "1 24 1 1 1 24 1 1 "[123]" 3 1 1 ") ;;
    *) echo "threads: $said"; return 1 ;;
  esac
  said=$(IYI_WORKERS=64 "$drv" threads 5000 90000000 4000 | tr -d '\r')
  [ "$said" = 8 ] || { echo "a large phase on 64 processors takes $said threads, not 8"; return 1; }
  said=$(for workers in 1 2 4 64; do IYI_WORKERS=$workers "$drv" feedthreads; done
    for asked in 1 2 24; do IYI_COMPILER_THREADS=$asked "$drv" feedthreads; done)
  said=$(echo "$said" | tr '\r\n' '  ' | tr -s ' ')
  [ "$said" = "0 1 3 8 0 2 24 " ] || { echo "a feed takes $said threads"; return 1; }
}
threads_check "$DRV" || fail "the number of threads"

echo "== 4. one object at any number of threads"
object_check() {
  local drv=$1 repeats=$2 name threads
  for name in linux darwin windows; do
    run_driver "$DRV" 1 object "$(native_path "$WORK/$name.ir")" "$(native_path "$WORK/$name.one")" 1 ||
      { cat "$WORK/run.err"; echo "$name: one thread compiled nothing"; exit 2; }
    for threads in 2 8 24; do
      run_driver "$drv" "$threads" object "$(native_path "$WORK/$name.ir")" "$(native_path "$WORK/$name.many")" "$repeats" ||
        { cat "$WORK/run.err" | tail -3; echo "$name: failed at $threads threads"; return 1; }
      cmp -s "$WORK/$name.one" "$WORK/$name.many" || { echo "$name: the object at $threads threads is not the one of 1"; return 1; }
    done
  done
}
object_check "$DRV" 1 || fail "the object depends on the threads"
run_driver "$DRV" 8 object "$(native_path "$WORK/linux.ir")" "$(native_path "$WORK/linux.many")" 30 ||
  { cat "$WORK/run.err"; fail "30 builds at 8 threads"; }

streamed_check() {
  local drv=$1 repeats=$2 name threads
  for name in linux darwin windows; do
    for threads in 2 8 24; do
      run_driver "$drv" "$threads" streamed "$(native_path "$WORK/$name.ir")" "$(native_path "$WORK/$name.many")" "$repeats" ||
        { tail -3 "$WORK/run.err"; echo "$name: a stream of $threads threads"; return 1; }
      cmp -s "$WORK/$name.one" "$WORK/$name.many" || { echo "$name: the object is not the one of 1 thread"; return 1; }
    done
  done
}
streamed_check "$DRV" 3 || fail "the object depends on when its functions were compiled"

echo "== 5. refusals and errors in the module's order"
order_check() {
  local drv=$1 threads
  for threads in 1 2 8; do
    run_driver "$drv" "$threads" object "$(native_path "$WORK/refused.ir")" "$(native_path "$WORK/refused.o")" 1 && return 1
    grep -q '^native_parallel: f6: a constant expression adds two symbols' "$WORK/run.err" ||
      { echo "$threads threads: $(cat "$WORK/run.err")"; return 1; }
    run_driver "$drv" "$threads" verify "$(native_path "$WORK/bad.ir")" || { cat "$WORK/run.err"; return 1; }
    [ "$(sed -n 's/.*(in @\(f[0-9]*\)).*/\1/p' "$WORK/run.out" | tr '\n' ' ')" = "f7 f40 f90 f200 " ] ||
      { echo "$threads threads: $(cat "$WORK/run.out")"; return 1; }
  done
}
order_check "$DRV" || fail "the order of what is told"

echo "== 6. the threads write to nothing they share"
unwritten_check() {
  local name
  for name in linux darwin windows; do
    run_driver "$1" 4 unwritten "$(native_path "$WORK/$name.ir")" || { cat "$WORK/run.err"; return 1; }
    run_driver "$1" 4 unwritten-stream "$(native_path "$WORK/$name.ir")" || { cat "$WORK/run.err"; return 1; }
  done
}
unwritten_check "$DRV" || fail "a shared object was written"

echo "== 7. a collection takes nothing a phase uses"
RELEASE_DRV="$WORK/parallel-release$EXE"
late_check() {
  local workers
  for workers in 2 4; do
    IYI_WORKERS=$workers run_driver "$1" 0 late 100 24 || { tail -3 "$WORK/run.err"; return 1; }
  done
}
paced_check() {
  local drv=$1 threads
  for threads in 2 8 24; do
    run_driver "$drv" "$threads" paced "$(native_path "$WORK/linux.ir")" "$(native_path "$WORK/linux.many")" 3 ||
      { tail -3 "$WORK/run.err"; echo "a paced compile failed at $threads threads"; return 1; }
    cmp -s "$WORK/linux.one" "$WORK/linux.many" || { echo "the paced object at $threads threads is not the one of 1"; return 1; }
  done
}
due_check() {
  run_driver "$1" 2 due "$(native_path "$WORK/linux.ir")" || { tail -3 "$WORK/run.err"; return 1; }
  grep -Fxq "due ok: 1 0 1" "$WORK/run.out" || { echo "decisive: the collections of two steps on the second thread: $(cat "$WORK/run.out")"; return 1; }
}
settled_check() {
  local ceiling growth budget expected
  run_driver "$1" 1 settled || { tail -3 "$WORK/run.err"; return 1; }
  ceiling="$(awk '/^settled ceiling: [0-9]+$/ {print $3}' "$WORK/run.out")"
  case "$ceiling" in ''|*[!0-9]*) echo "invalid ceiling: $ceiling"; return 1 ;; esac
  [ "$ceiling" -ge 4294967296 ] && [ "$ceiling" -le 8589934592 ] || { echo "invalid ceiling: $ceiling"; return 1; }
  growth=$(( (ceiling - 1500000000) * 100 / 4500000000 ))
  [ "$growth" -ge 50 ] || growth=50
  [ "$growth" -le 200 ] || growth=200
  budget=$((15000000 * growth))
  expected="settled ok: $growth $budget, 200 3000000000, 200 1000000000"
  grep -Fxq "$expected" "$WORK/run.out" || { echo "decisive: the growth and the budget read '$(cat "$WORK/run.out")', not '$expected'"; return 1; }
}
due_check "$DRV" || fail "a collection that is due"
settled_check "$DRV" || fail "the budget a collection left"
if build_driver "$RELEASE_DRV" --release; then
  late_check "$RELEASE_DRV" || fail "a thread that starts after a collection"
  feed_check "$RELEASE_DRV" || fail "the pieces of a feed, --release"
  streamed_check "$RELEASE_DRV" 10 || fail "a stream, --release"
  paced_check "$RELEASE_DRV" || fail "a collection on a thread of the phase"
else
  cat "$RELEASE_DRV.log"
  fail "the --release driver"
fi

echo "== 8. mutation proofs"
MUTANT="$WORK/mutant$EXE"
mutant_check() {
  build_driver "$MUTANT" || { cat "$MUTANT.log"; echo "the mutant does not build"; return 2; }
  "$@"
}
release_mutant_check() {
  build_driver "$MUTANT" --release || { cat "$MUTANT.log"; echo "the mutant does not build"; return 2; }
  "$@"
}
proof() { prove_mutation "$@" || failed=1; }
PARALLEL=src/compiler/foundation/parallel.iyi
DRIVER=src/compiler/native/driver.iyi
proof "a function's code is kept under the place in the threads' order, not the module's" "$DRIVER" \
  '      @encoded[at] = encode_mir(made)' '      @encoded[step] = encode_mir(made)' -- mutant_check object_check "$MUTANT" 1
proof "a function's MIR is kept under the place in the threads' order, not the module's" "$DRIVER" \
  '    @mfs[at] = made # function-slot' '    @mfs[step] = made' -- mutant_check object_check "$MUTANT" 1
proof "a function with jump tables is encoded before the tables have symbols" "$DRIVER" \
  'if made.is_a?(MFunction) && made.jump_tables.empty? # tables-need-symbols' 'if made.is_a?(MFunction)' -- mutant_check object_check "$MUTANT" 1
proof "the threads share the module's own layout and keep in it what they find" "$DRIVER" \
  '{ @mod.layout.fresh } # a-layout-a-thread' '{ @mod.layout }' -- mutant_check unwritten_check "$MUTANT"
# The compiler refuses a program whose threads reach a class variable that is not safe to share, so no gate looks for one.
class_variable_refused() {
  build_driver "$MUTANT" && return 0
  grep -q 'reaches `@@met : Array(Int32)` (not Share) through' "$MUTANT.log" && return 1
  cat "$MUTANT.log"
  return 2
}
proof "the threads keep what they met in a class variable" "$DRIVER" \
  $'  def run(step : Int32, worker : Int32) : Nil\n    # A collection' \
  $'  @@met = [] of Int32\n\n  def run(step : Int32, worker : Int32) : Nil\n    @@met << step\n    # A collection' -- class_variable_refused
proof "the next step is read and written in two moves" "$PARALLEL" \
  '    @next.add(1)' $'    step = @next.get\n    @next.set(step + 1)\n    step' -- mutant_check steps_check "$MUTANT"
proof "the last step is left out" "$PARALLEL" \
  'while (step = job.take) < job.count' 'while (step = job.take) < job.count - 1' -- mutant_check steps_check "$MUTANT"
proof "every thread has one worker number" "$PARALLEL" \
  '{ drain(job, worker) }' '{ drain(job, 0) }' -- mutant_check steps_check "$MUTANT"
proof "the threads are given the job's address as a number, which the collector does not follow" "$PARALLEL" \
  $'    job = ParallelJob.new(work, count)\n    tasks = [] of IyiTask(Nil)\n    group do |g|\n      threads.times do |worker|\n        tasks << g.spawn(unit: :new) { drain(job, worker) }' \
  $'    cell = Pointer(ParallelJob).malloc(1_u64)\n    cell.value = ParallelJob.new(work, count)\n    address = cell.address\n    tasks = [] of IyiTask(Nil)\n    group do |g|\n      threads.times do |worker|\n        tasks << g.spawn(unit: :new) { drain(Pointer(ParallelJob).new(address).value, worker) }' \
  -- release_mutant_check late_check "$MUTANT"
# On Windows the runtime itself stops at the stack's committed end (IyiRoots.clear_dead_stack), so there is nothing to catch.
if [ "$HOST_OS" = windows ]; then
  echo "host-limited: the proof that a collecting thread clears no more than its stack holds; the Windows runtime bounds it"
else
  proof "a thread that collects clears more than its stack holds" src/compiler/collector_growth.iyi \
    '      clear_dead_stack unless task # a-fiber-stack-is-short' '      clear_dead_stack' -- release_mutant_check paced_check "$MUTANT"
fi
proof "the collection that is due waits for the first thread" "$DRIVER" \
  '    if @pacing.compare_and_set(0, 1)[1]' '    if worker == 0 && @pacing.compare_and_set(0, 1)[1]' -- mutant_check due_check "$MUTANT"
proof "the threads of a stream over a whole module do not collect" "$DRIVER" \
  '      @stream.pace
' '' -- mutant_check due_check "$MUTANT"
proof "no thread paces after the first step" "$DRIVER" \
  '      pace_collector(task: true)' '      nil' -- mutant_check due_check "$MUTANT"
proof "the budget stands where the phase has set the growth" src/compiler/collector_growth.iyi \
  '    IyiMark.growth = growth if growth < IyiMark.growth' '    return if growth >= IyiMark.growth
    IyiMark.growth = growth' -- mutant_check settled_check "$MUTANT"
proof "the budget of a compile that does not optimize stays a small live set's" src/compiler/collector_growth.iyi \
  '(CollectorGrowth.optimizing? ? CollectorGrowth::SMALL_LIVE : CollectorGrowth::LARGE_LIVE)' '(CollectorGrowth.optimizing? ? CollectorGrowth::SMALL_LIVE : 18446744073709551615_u64)' -- mutant_check settled_check "$MUTANT"
proof "a worker's panic ends the caller" "$PARALLEL" \
  '      tasks.each { |task| task.value }' '      nil' -- mutant_check steps_check "$MUTANT"
proof "a small phase takes the threads of a large one" "$PARALLEL" \
  '    threads = paid.to_i32 if paid < threads' '    threads = paid.to_i32 if paid < 1' -- mutant_check threads_check "$MUTANT"
proof "a large phase takes every processor" "$PARALLEL" \
  '    threads = PARALLEL_MAX_THREADS if threads > PARALLEL_MAX_THREADS' '    threads = 64 if threads > 64' -- mutant_check threads_check "$MUTANT"
# The stream: what a thread read of the module before it was whole.
proof "a function that takes an address as another image's is compiled while the module may yet define it" "$DRIVER" \
  'if symbols.meet(fn) && !@whole # defined-since' 'if symbols.meet(fn) && @worker < 0' -- mutant_check streamed_check "$MUTANT" 1
proof "the module's own memcpy is taken for the native helper" "$DRIVER" \
  'defined.nil? || defined.declaration? ? "__iyi_native_" + name : name' 'true ? "__iyi_native_" + name : name' -- mutant_check streamed_check "$MUTANT" 1
proof "the threads ask the module, which is being made, whether it defines memcpy" "$DRIVER" \
  '    memory_routines.each { |name| add(undecided_routine(name)) }' '    nil' -- mutant_check streamed_check "$MUTANT" 1
proof "the symbols of one thread are read with the numbers of another" "$DRIVER" \
  '    numbers = @numbers[piece.worker]' '    numbers = @numbers[(piece.worker + 1) % @numbers.size]' -- mutant_check streamed_check "$MUTANT" 1
proof "a function's code is found under the next one's name" "$DRIVER" \
  '{ |fn, at| @found[fn] = {piece, at} }' '{ |fn, at| @found[fn] = {piece, (at + 1) % piece.functions.size} }' -- mutant_check streamed_check "$MUTANT" 1
proof "the threads of a stream keep what they find of a type in the module's layout" src/compiler/ir/module.iyi \
  'Module.new(@name, @target, @layout.fresh, @types.aside)' 'Module.new(@name, @target, @layout, @types.aside)' -- mutant_check unwritten_check "$MUTANT"
proof "the feed is closed before its last piece is sent" "$PARALLEL" \
  $'    made = yield\n    feed.pieces.close' $'    feed.pieces.close\n    made = yield' -- mutant_check feed_check "$MUTANT"
proof "every thread of a feed has one worker number" "$PARALLEL" \
  '{ consume(feed, worker) }' '{ consume(feed, 0) }' -- mutant_check feed_check "$MUTANT"
proof "a feed on every processor" "$PARALLEL" \
  '    threads > PARALLEL_MAX_THREADS ? PARALLEL_MAX_THREADS : threads' '    threads' -- mutant_check threads_check "$MUTANT"
proof "the verifier lists a function's errors in another's place" src/compiler/ir/verifier.iyi \
  'if found = ahead ? ahead.errors[at] : ' 'if found = ahead ? ahead.errors[functions.size - 1 - at] : ' -- mutant_check order_check "$MUTANT"

if [ "$failed" -ne 0 ]; then
  echo "SOME NATIVE PARALLEL CHECKS FAILED"
  exit 1
fi
echo "ALL NATIVE PARALLEL CHECKS PASSED"
