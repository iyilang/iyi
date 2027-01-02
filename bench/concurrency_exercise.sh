#!/usr/bin/env bash
# Drives bench/concurrency_exercise.iyi: the concurrency runtime's gate
# (SPEC.md III.4, built in III.4.8's order).
#
#     bash bench/concurrency_exercise.sh
#
# Five steps, and the last three are failure proofs, because a gate that
# cannot fail is not a gate:
#
#   1. The exercise holds every asserted property, plain and --release —
#      the release arm is not decoration: the context switch is naked asm,
#      and the optimiser is the thing that corrupted it until @[NoInline]
#      said not to. And a fiber reading stdin parks, and is cancelled
#      there (bench/stdin_park.iyi, fed by a pipe), which a read made the
#      blocking call it was is refused for.
#   2. The binary keeps the dependency floor (III.9): on Linux the runtime
#      is raw syscalls and must add zero undefined symbols; on darwin the
#      floor is libSystem and nothing else, held as the exact symbol list;
#      on Windows it is kernel32 and the C runtime's DLLs, read off the
#      import table with dumpbin.
#   3. A deadlocked program — every fiber blocked, nothing to wake one —
#      exits 1 with the deadlock named, rather than hanging; and one found
#      in a task's park is named once, with every cleanup run. A join
#      beside a thread waking from its sleeps is not named one
#      (bench/woken_busy.iyi), and on Windows a copy of the runtime that
#      marks the woken thread busy only after a hold is caught naming it.
#   4. A group whose spelling would compile sequentially still interleaves:
#      step 1's first property, called out because III.4.8 refused the
#      sequential imitation by name; this step proves the check *can* fail
#      by asserting the exercise's own assert is reachable (a wrong
#      expected order exits 1).
#   5. On Windows, the switch's xmm6-xmm15 restore taken out of a copy of
#      the runtime fails the exercise's doubles check by name, in the
#      --release build that keeps doubles in those registers; and a copy
#      whose stop keeps the volatile registers of a thread stopped inside
#      a system call fails 16f's retention check by name.
#   6. The stacks tasks give back (bench/stack_pool.iyi), plain and
#      --release on 1, 2, 8 and 24 workers: never two fibers on one, the
#      stacks mapped bounded by the tasks alive at once, and the guard page
#      still under one that went round. Copies that keep every stack on the
#      worker it was given back on, never look at the process's, leave a
#      stack on that list, give one back while its task stands on it, or
#      map one with no guard page each fail.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
# the wrapper in bin is a posix shell script, so a caller that already has a
# compiler of its own names it through the environment.
IYI="${IYI:-$REPO/bin/iyi}"
. "$REPO/bench/lib/removed.sh"
WORK="$(mktemp -d)"

# A native compiler cannot resolve this shell's own path mapping: a search
# path built from the shell's `pwd` finds no prelude at all, and a program
# built into a scratch directory named `/tmp/tmp.X` is named by a path it
# cannot read.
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

. "$REPO/bench/floor_base.sh"

cd "$WORK" || exit 1

step() { echo "== $1"; }

# One sentence is asked again: that a channel left a 64 MB text kept (16e). On
# x86-64 Linux a worker starts with its parent's frame register, and in a
# self-hosted build that names the text by chance: 8 of 191 runs, 0 of 382 of
# the hosted compiler's. Of five more runs one alone may say it too.
exercised() { # exercised <binary> <log>
  timeout 60 "$1" > "$2" 2>&1 && return 0
  local kept='FAIL: channel: .*64 MB .* left [0-9]+ MiB kept' again=0 turn
  [ "$(uname -s) $(uname -m)" = "Linux x86_64" ] && grep -Eq "$kept" "$2" || return 1
  echo "asked five times more, for a register can name the text by chance: $(grep -Em1 "$kept" "$2")"
  for turn in 1 2 3 4 5; do
    timeout 60 "$1" > "$2.again" 2>&1 && { cat "$2.again" >> "$2"; continue; }
    grep -Eq "$kept" "$2.again" && [ "$again" -eq 0 ] || { mv "$2.again" "$2"; return 1; }
    again=1
  done
  echo "  $((5 - again)) of 5 held every property"
}

# ── 1. The exercise, twice ────────────────────────────────────────────────
step "exercise, plain build"
if ! "$IYI" build "$REPO/bench/concurrency_exercise.iyi" -o exercise > build.log 2>&1; then
  echo "build failed:"
  tail -5 build.log
  exit 1
fi
if ! exercised ./exercise answers.txt; then
  echo "exercise failed:"
  cat answers.txt
  exit 1
fi
grep -q 'every property held' answers.txt || { cat answers.txt; exit 1; }
# A panic on a task's stack is printed and the program goes on, so the
# scheduler's own complaint is looked for here (step 16a's select race).
if grep -q 'a done fiber was scheduled' answers.txt; then
  echo "the exercise scheduled a finished fiber:"
  grep -m3 'a done fiber' answers.txt
  exit 1
fi

step "exercise, release build"
if ! "$IYI" build --release "$REPO/bench/concurrency_exercise.iyi" -o exercise-release > build-release.log 2>&1; then
  echo "release build failed:"
  tail -5 build-release.log
  exit 1
fi
if ! exercised ./exercise-release answers-release.txt; then
  echo "release exercise failed:"
  cat answers-release.txt
  exit 1
fi
grep -q 'every property held' answers-release.txt || { cat answers-release.txt; exit 1; }
if grep -q 'a done fiber was scheduled' answers-release.txt; then
  echo "the release exercise scheduled a finished fiber:"
  grep -m3 'a done fiber' answers-release.txt
  exit 1
fi

# ── 1b. A fiber reading stdin parks, and is cancelled there ───────────────
# bench/stdin_park.iyi, fed by a pipe that answers a second after the
# program has started and again two seconds later. On Windows the read is a
# thread's of its own (`IyiStdinReader`); here, it was the program's
# thread's, and the proof below puts that back.
step "a fiber reading stdin parks, and is cancelled there"
if ! "$IYI" build "$REPO/bench/stdin_park.iyi" -o stdin_park > build-stdin.log 2>&1; then
  echo "stdin exercise failed to build:"
  tail -5 build-stdin.log
  exit 1
fi
feed() { # the lines, once the program has said it runs
  local tries=0
  while [ ! -e "$1" ] && [ "$tries" -lt 600 ]; do sleep 0.05; tries=$((tries + 1)); done
  sleep 1; echo first; sleep 2; echo second; sleep 2; echo third
}
rm -f stdin.ready
feed stdin.ready | STDIN_PARK_READY=stdin.ready timeout -k 5 60 ./stdin_park > stdin.txt 2>&1
if ! grep -q 'every property held' stdin.txt; then
  echo "stdin exercise failed:"
  cat stdin.txt
  exit 1
fi
sed 's/^/  /' stdin.txt | grep -v 'every property held'

step "failure proof: a stdin read that holds the thread is refused"
mkdir -p blocking/iyi
cp "$REPO"/src/iyi/*.iyi blocking/iyi/
sed 's/^        outcome = iyi_read(0, buffer, count)$/        outcome = __iyi_read(0, buffer, count)/' \
  "$REPO/src/iyi/io.iyi" > blocking/iyi/io.iyi
if [ "$(diff "$REPO/src/iyi/io.iyi" blocking/iyi/io.iyi | grep -c '^>')" -lt 1 ]; then
  echo "the sed found no stdin read to make blocking"
  exit 1
fi
if ! IYI_PATH="$WORK/blocking${PSEP}$REPO/src" "$IYI" build "$REPO/bench/stdin_park.iyi" -o stdin_blocking > build-blocking.log 2>&1; then
  echo "the blocking copy failed to build:"
  tail -5 build-blocking.log
  exit 1
fi
rm -f blocking.ready
feed blocking.ready | STDIN_PARK_READY=blocking.ready timeout -k 5 60 ./stdin_blocking > stdin-blocking.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || ! grep -q 'held the thread' stdin-blocking.txt; then
  echo "a stdin read that holds the thread was not refused (exit $code):"
  cat stdin-blocking.txt
  exit 1
fi
printf '  exits 1 at "%s"\n' "$(grep -m1 'held the thread' stdin-blocking.txt | sed 's/^FAIL: //')"

# ── 2. The dependency floor ───────────────────────────────────────────────
# On Linux the five allowed names are the C runtime template's, not the
# prelude's — bench/dependency_floor.sh spells out why — and the runtime is
# raw syscalls, so it may add nothing beyond them. On darwin every call is
# a libSystem symbol by design (III.9: raw syscalls are not a stable ABI
# there), so the floor is the exact list below plus libSystem as the one
# linked library; a new name is a dependency being taken on and belongs in
# this list in the commit that causes it.
step "dependency floor: the runtime stays on the platform's own doorway"
# A floor counted with a reader that is not installed is not a floor at all:
# `nm -u` in a shell with no `nm` prints nothing, the count comes out zero,
# and that reads as the floor holding. The reader is resolved first, and an
# absent one is named rather than counted.
NM=""
command -v nm >/dev/null 2>&1 && NM=nm
unmeasured=0
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    # A PE leaves nothing undefined: what the runtime asks of Windows is the
    # DLLs the exercise imports, read with the toolchain's own `dumpbin`
    # (bench/floor_base.sh). The runtime's doorway is kernel32 and the C
    # runtime's DLLs; a socket or entropy DLL here would be a module the
    # exercise does not import taking one on.
    DUMPBIN="$(find_dumpbin || true)"
    if [ -z "$DUMPBIN" ]; then
      echo "no dumpbin here, so the import floor is not measured"
      unmeasured=$((unmeasured + 1))
    else
      dlls="$(pe_dlls exercise.exe)"
      if [ -z "$dlls" ]; then
        echo "dumpbin read no import table out of the exercise, so the floor was not measured"
        exit 1
      fi
      extra="$(extra_dlls "$FLOOR_DLLS_RUNTIME" "$dlls")"
      if [ -n "$extra" ]; then
        echo "the runtime moved the Windows floor: the exercise imports $(echo $extra)"
        exit 1
      fi
      echo "  imports: $(echo $dlls)"
    fi
    NM=""
    ;;
esac
if [ -z "$NM" ]; then
  case "$(uname -s)" in
    MINGW* | MSYS* | CYGWIN* | Windows_NT) ;;
    *)
      echo "no nm here, so the symbol floor is not measured"
      unmeasured=$((unmeasured + 1))
      ;;
  esac
else
  case "$(uname -s)" in
    Darwin)
      # `_fstat64` is the runtime's read asking whether standard input is a
      # regular file, which kqueue never says has reached its end.
      # `_environ` and `_close` are the pool's, as bench/parallel_exercise.sh
      # lists them: the exercise's spawns whose blocks capture only `Share`
      # values run on the pool (SPEC.md III.4.15), and its start reads
      # `IYI_WORKERS` from the environment.
      allowed='___error|__tlv_bootstrap|_backtrace|_dladdr|_dprintf|_pipe|_pthread_create|_pthread_kill|_pthread_sigmask|_sigaction|_sigaltstack|_sysctlbyname|_thread_switch|__dyld_get_image_header|__dyld_get_image_vmaddr_slide|_clock_gettime_nsec_np|_close|_environ|_exit|_fstat64|_kevent|_kqueue|_malloc|_memset|_mmap|_mprotect|_munmap|_os_sync_wait_on_address|_os_sync_wake_by_address_all|_pthread_get_stackaddr_np|_pthread_self|_read|_realloc|_write'
      added="$("$NM" -u exercise | sed -e 's/^ *//' | awk '{ print $NF }' |
        grep -E -cv "^($allowed)\$")"
      extra_libs="$(otool -L exercise | sed -n '2,$p' | awk '{ print $1 }' |
        grep -cv 'libSystem')"
      if [ "$added" -ne 0 ] || [ "$extra_libs" -ne 0 ]; then
        echo "the runtime moved the darwin floor:"
        "$NM" -u exercise
        otool -L exercise
        exit 1
      fi
      ;;
    *)
      # `environ`: the pool's start reading `IYI_WORKERS` (above). Said out
      # here: inside the `$( )` below, this comment made macOS's bash 3.2
      # refuse the whole script with a syntax error 150 lines further on.
      added="$("$NM" -u exercise |
        sed -e 's/^ *[wU] *//' -e 's/@.*$//' |
        grep -v -E '^(_ITM_deregisterTMCloneTable|_ITM_registerTMCloneTable|__cxa_finalize|__gmon_start__|__libc_start_main|environ|__environ)$' |
        grep -cv '^\s*$')"
      if [ "$added" -ne 0 ]; then
        echo "the runtime put $added undefined symbols back on the link line:"
        "$NM" -u exercise
        exit 1
      fi
      ;;
  esac
fi

# ── 3. Failure proof: a deadlock dies loudly ──────────────────────────────
step "failure proof: deadlock is a diagnosis, not a hang"
cat > deadlock.iyi <<'IYI'
channel = Channel(Int32).new(1)
value = channel.receive
puts value.is_a?(Int32)
IYI
if ! "$IYI" build deadlock.iyi -o deadlock > build-deadlock.log 2>&1; then
  echo "deadlock probe failed to build:"
  tail -5 build-deadlock.log
  exit 1
fi
timeout 10 ./deadlock > deadlock.txt 2>&1
status=$?
if [ "$status" -ne 1 ]; then
  echo "a deadlocked program exited $status rather than 1 (124 is a hang):"
  cat deadlock.txt
  exit 1
fi
grep -q 'deadlock' deadlock.txt || { echo "died without naming the deadlock:"; cat deadlock.txt; exit 1; }

# ── 3a. A deadlock found in a task's park is named once ───────────────────
# The deadlock was raised on the stack of whichever fiber's park found it,
# mostly a task's, and that task went through its boundary a second time:
# a worker that panicked, or finished without sending, while its owner
# waited on the channel printed the deadlock 182 times and then "stack
# overflow"; two tasks waiting on each other ended the process without
# the owner's cleanups. It is the root fiber's panic now, on its own stack.
step "a deadlock found in a task's park is named once, and every cleanup runs"
cat > taskdeadlock.iyi <<'IYI'
module taskdeadlock

def compute(n : Int32) : Int32
  [1, 2, 3][n]
end

# The owner waits on a channel (`panicked`, `finished`) or on the
# worker's value (`value`) when the deadlock is found.
def waits(how : String) : Nil
  defer STDERR.puts("cleanup: owner")
  result = Channel(Int32).new
  group do |g|
    worker = g.spawn do
      defer STDERR.puts("cleanup: worker")
      result.send(compute(7)) if how == "panicked"
      result.receive if how == "value"
      0
    end
    if how == "value"
      worker.value
    else
      result.receive
    end
  end
end

# Two tasks wait on each other while the owner waits in the group's join.
def crossed : Nil
  defer STDERR.puts("cleanup: owner")
  a = Channel(Int32).new
  b = Channel(Int32).new
  group do |g|
    g.spawn do
      defer STDERR.puts("cleanup: task a")
      a.receive
      b.send(1)
      0
    end
    g.spawn do
      defer STDERR.puts("cleanup: task b")
      b.receive
      a.send(1)
      0
    end
  end
end

if Program.args[0] == "crossed"
  crossed
else
  waits(Program.args[0])
end
IYI
if ! "$IYI" build taskdeadlock.iyi -o taskdeadlock > build-taskdeadlock.log 2>&1; then
  echo "task deadlock probe failed to build:"
  tail -5 build-taskdeadlock.log
  exit 1
fi
for shape in panicked finished value crossed; do
  timeout 30 ./taskdeadlock "$shape" > "taskdeadlock-$shape.txt" 2>&1
  code=$?
  want=2; [ "$shape" = crossed ] && want=3
  # The panic lines alone: darwin's backtrace names frames such as
  # `IyiScheduler::deadlock`, and counting every line that says the word
  # read seven reports where the program made one.
  reports=$(grep -c 'panic: .*deadlock' "taskdeadlock-$shape.txt")
  cleanups=$(grep -c '^cleanup: ' "taskdeadlock-$shape.txt")
  if [ "$code" -ne 1 ] || [ "$reports" -ne 1 ] || [ "$cleanups" -ne "$want" ] ||
     grep -q 'stack overflow' "taskdeadlock-$shape.txt"; then
    echo "a deadlock beside a $shape task exited $code, named $reports times, with $cleanups of $want cleanups run:"
    sort "taskdeadlock-$shape.txt" | uniq -c | head -8
    exit 1
  fi
  echo "  $shape: named once, exit 1, all $want cleanups run"
done

# ── 3b. An owner that exits or panics does not wait out its tasks ─────────
# `exit` ends the process and its tasks with it, and a panicking owner
# stops what it started: both ran the group's join as a cleanup, and it
# waited for a sibling's minute-long sleep - a minute each, and forever
# beside a parked accept loop.
step "an owner that exits or panics does not wait out a sleeping task"
cat > ending.iyi <<'IYI'
module ending

group do |g|
  g.spawn do
    sleep(60000)
    0
  end
  sleep(50)
  exit(4) if Program.args[0] == "exit"
  raise "the owner panicked"
end
IYI
if ! "$IYI" build ending.iyi -o ending > build-ending.log 2>&1; then
  echo "ending probe failed to build:"
  tail -5 build-ending.log
  exit 1
fi
for how in exit panic; do
  started=$(date +%s)
  timeout 30 ./ending "$how" > "ending-$how.txt" 2>&1
  code=$?
  took=$(( $(date +%s) - started ))
  want=4; [ "$how" = panic ] && want=1
  if [ "$code" -ne "$want" ] || [ "$took" -gt 10 ]; then
    echo "an owner that ends by $how took ${took}s and exited $code (124 is the harness's timeout):"
    cat "ending-$how.txt"
    exit 1
  fi
done

# While the exiting task's cleanup waits, the other tasks run on, and a loop
# round a group in one of them went on to its next turn with the tasks of the
# last still there: they read the variable the loop had written since, nil
# for a String, and the program crashed instead of ending with its status.
# A group a cleanup opens is a scope like any other.
step "an exit whose cleanup waits ends no other task's group"
cat > beside.iyi <<'IYI'
module beside

def quit : Nil
  defer save
  exit(3)
end

def save : Nil
  names = ["x", "y"]
  while name = names.shift?
    group do |g|
      g.spawn { sleep(40); puts name }
      nil
    end
  end
end

rows = ["one", "two"]
while row = rows.shift?
  group do |g|
    g.spawn { quit }
    g.spawn { sleep(20); puts row }
    sleep(5)
    nil
  end
end
puts "after the loop"
sleep(1000)
IYI
if ! "$IYI" build beside.iyi -o beside > build-beside.log 2>&1; then
  echo "beside probe failed to build:"
  tail -5 build-beside.log
  exit 1
fi
for workers in "" 1; do
  timeout 30 env ${workers:+IYI_WORKERS=$workers} ./beside > beside.txt 2>&1
  code=$?
  if [ "$code" -ne 3 ] || [ "$(tr '\n' ' ' < beside.txt)" != "one x y " ]; then
    echo "an exit beside a loop round a group ended with $code (124 is the harness's timeout):"
    cat beside.txt
    exit 1
  fi
done

step "an exit whose cleanup wants a lock its group's owner holds still ends"
cat > lock_round.iyi <<'IYI'
module lock_round

import std/mutex::{Mutex}

LOCK = Mutex.new { 0 }

def quit : Nil
  defer LOCK.lock { |n| puts "cleanup" }
  exit(5)
end

LOCK.lock do |n|
  group do |g|
    g.spawn { quit }
    g.spawn { sleep(60000) }
    sleep(5)
    nil
  end
  nil
end
puts "after the lock"
sleep(60000)
IYI
if ! "$IYI" build lock_round.iyi -o lock_round > build-lock-round.log 2>&1; then
  echo "lock_round probe failed to build:"
  tail -5 build-lock-round.log
  exit 1
fi
timeout 30 ./lock_round > lock_round.txt 2>&1
code=$?
if [ "$code" -ne 5 ] || [ "$(cat lock_round.txt)" != cleanup ]; then
  echo "an exit that waits for its owner's lock ended with $code (124 is the harness's timeout):"
  cat lock_round.txt
  exit 1
fi

# The owner that got to its group's end first was parked there, and the
# cleanup waited for its lock as long as any other task slept. It is woken to
# let go, and so is the owner round it whose lock its own cleanup wants.
step "nor does it wait for an owner that is parked at the end of that group"
cat > lock_parked.iyi <<'IYI'
module lock_parked

import std/mutex::{Mutex}

LOCK  = Mutex.new { 0 }
OUTER = Mutex.new { 0 }

def quit : Nil
  defer LOCK.lock { |n| puts "cleanup" }
  sleep(10)
  exit(5)
end

def inner : Nil
  defer puts "inner"
  LOCK.lock do |n|
    defer OUTER.lock { |m| m + 1 }
    group do |g|
      g.spawn { quit }
      nil
    end
    nil
  end
end

group do |o|
  o.spawn { sleep(60000) }
  OUTER.lock do |n|
    group do |g|
      g.spawn { inner }
      nil
    end
    nil
  end
  nil
end
puts "after the lock"
IYI
# With nothing else to run, a deadlock was named instead.
grep -v 'sleep(60000)' lock_parked.iyi > lock_alone.iyi
for program in lock_parked lock_alone; do
  if ! "$IYI" build $program.iyi -o $program > build-$program.log 2>&1; then
    echo "$program probe failed to build:"
    tail -5 build-$program.log
    exit 1
  fi
  for workers in "" 1; do
    timeout 30 env ${workers:+IYI_WORKERS=$workers} ./$program > $program.txt 2>&1
    code=$?
    if [ "$code" -ne 5 ] || ! grep -qx cleanup $program.txt || grep -q "after\|panic" $program.txt; then
      echo "$program: an exit whose cleanup wants a parked owner's lock ended with $code (124 is the harness's timeout):"
      cat $program.txt
      exit 1
    fi
  done
done

# A lock held at the end of any other group is let go of as well: its tasks
# may sleep for a minute, and before a join asked its own group it ended at
# once. `$parked`: the holder is there before the `exit`, or comes after it.
step "nor for a holder at the end of another group, whose own code does not go on"
cat > lock_beside.iyi <<'IYI'
module lock_beside

import std/mutex::{Mutex}

LOCK = Mutex.new { 0 }

def say(s : String) : Nil
  puts s
end

def quit(status : Int32, after : Int32 = 10) : Nil
  defer LOCK.lock { |n| say "cleanup" }
  sleep(after)
  exit(status)
end

def holder : Nil
  LOCK.lock do |n|
    group do |h|
      h.spawn { sleep(60000) }
      sleep(100)
      nil
    end
    nil
  end
end
group do |g|
  g.spawn { holder }
  g.spawn { quit(5, 30) }
  nil
end
say "after"
IYI
cat > lock_nested.iyi <<'IYI'
module lock_nested

import std/mutex::{Mutex}

LOCK = Mutex.new { 0 }

def say(s : String) : Nil
  puts s
end

def quit(status : Int32, after : Int32 = 10) : Nil
  defer LOCK.lock { |n| say "cleanup" }
  sleep(after)
  exit(status)
end

LOCK.lock do |n|
  group do |g|
    g.spawn { quit(5, 10) }
    group do |h|
      h.spawn { sleep(60000) }
      sleep(100)
      nil
    end
    nil
  end
  nil
end
say "after"
IYI
for program in lock_beside lock_nested; do
  sed 's/sleep(100)/sleep(1)/' $program.iyi > ${program}_parked.iyi
  for parked in "" _parked; do
    if ! "$IYI" build $program$parked.iyi -o $program$parked > build-$program$parked.log 2>&1; then
      echo "$program$parked probe failed to build:"
      tail -5 build-$program$parked.log
      exit 1
    fi
    for workers in "" 1; do
      timeout 30 env ${workers:+IYI_WORKERS=$workers} ./$program$parked > $program.txt 2>&1
      code=$?
      if [ "$code" -ne 5 ] || [ "$(cat $program.txt)" != cleanup ]; then
        echo "$program$parked: an exit whose cleanup wants a lock held at a group's end ended with $code (124 is the harness's timeout):"
        cat $program.txt
        exit 1
      fi
    done
  done
done

# The cleanup itself panics: at its boundary the task counted itself out of
# the group, and the owner, which had let go of its lock for the cleanup, went
# on in its lock block beside the lock's next holder.
step "a panic in the cleanup of an exit ends the process, with status 1"
cat > exit_panics.iyi <<'IYI'
module exit_panics

import std/mutex::{Mutex}

LOCK = Mutex.new { 0 }

def say(s : String) : Nil
  puts s
end
def boom : Nil
  sleep(60)
  raise "in the cleanup"
end

def bad : Int32
  defer boom
  sleep(10)
  exit(5)
  1
end

def owner : Nil
  LOCK.lock do |n|
    group do |g|
      t = g.spawn { bad }
      g.spawn { v = t.value; say "read #{v.is_a?(Panicked)}"; nil }
      sleep(20)
      nil
    end
    say "owner goes on in its lock block"
    sleep(20)
    nil
  end
  say "owner out of its lock block"
end

group do |o|
  o.spawn { owner }
  o.spawn { sleep(40); LOCK.lock { |n| say "second in"; sleep(300); say "second out" } }
  o.spawn { sleep(150); LOCK.lock { |n| say "third in"; sleep(10); say "third out" } }
  nil
end
say "after"
IYI
if ! "$IYI" build exit_panics.iyi -o exit_panics > build-exit-panics.log 2>&1; then
  echo "exit_panics probe failed to build:"
  tail -5 build-exit-panics.log
  exit 1
fi
for workers in "" 1; do
  timeout 30 env ${workers:+IYI_WORKERS=$workers} ./exit_panics > exit_panics.txt 2>&1
  code=$?
  if [ "$code" -ne 1 ] || ! grep -q "panic: in the cleanup" exit_panics.txt || grep -q "goes on\|after" exit_panics.txt; then
    echo "a panic in the cleanup of an exit ended with $code (124 is the harness's timeout):"
    cat exit_panics.txt
    exit 1
  fi
done

# ── 3c. `sleep(0)` yields ─────────────────────────────────────────────────
# The runtime's one way for a task to let another run without waiting on
# anything: it returned at once, and a task polling a flag with it spun
# fifty million times while the task that would set the flag never ran.
step "sleep(0) lets a runnable task run"
cat > yielding.iyi <<'IYI'
module yielding

flag = false
spins = 0
group do |g|
  g.spawn do
    while !flag
      spins = spins + 1
      sleep(0)
      if spins > 1000000
        puts "sleep(0) never let the setter run: #{spins} spins"
        exit(2)
      end
    end
    puts "saw the flag after #{spins} spins"
    0
  end
  g.spawn do
    flag = true
    0
  end
  0
end
IYI
if ! "$IYI" build yielding.iyi -o yielding > build-yielding.log 2>&1; then
  echo "yielding probe failed to build:"
  tail -5 build-yielding.log
  exit 1
fi
timeout 60 ./yielding > yielding.txt 2>&1
code=$?
if [ "$code" -ne 0 ] || ! grep -q '^saw the flag after 1 spins' yielding.txt; then
  echo "a task yielding with sleep(0) exited $code:"
  cat yielding.txt
  exit 1
fi

# ── 3d. A `!` in a task's body is refused as itself ───────────────────────
# A task's block runs as a proc, so there is no method frame for its `!` to
# return from. The refusal said "can't return from captured block, use
# next", about a `return` nobody wrote; it names `!` and the way out now.
step "a \`!\` in a task's body is refused with its own sentence"
cat > bang_task.iyi <<'IYI'
module bang_task

struct Missing
  def initialize
  end
end

impl Error for Missing
  def message : String
    "missing"
  end
end

def lookup(k : String) : Int32 | Missing
  k.size > 1 ? k.size : Missing.new
end

group do |g|
  t = g.spawn { lookup("ab")! }
end
IYI
if "$IYI" build bang_task.iyi -o bang_task > build-bang.log 2>&1; then
  echo "a \`!\` in a task's body compiled"
  exit 1
fi
if ! grep -q "can't propagate out of a block that runs as a proc" build-bang.log; then
  echo "a \`!\` in a task's body was refused, but not as itself:"
  tail -8 build-bang.log
  exit 1
fi

# ── 3e. An `end!` on a block that answers its own expression says so ──────
# A group answers its block's last expression unless the block ends in a
# spawn. The typed expansion used to append the tuple after any such
# expression and throw it away (`puts "spawned"` after two spawns answered
# {1, 2}); the general form answers Nil there, and the `!` with nothing to
# propagate names the group's rule instead of only the type.
step "an \`end!\` on a group that answers its own expression is refused as itself"
cat > bang_tail.iyi <<'IYI'
module bang_tail

def pair : Tuple(Int32, Int32) | Cancelled | Panicked
  group do |g|
    x = g.spawn { 1 }
    y = g.spawn { 2 }
    puts "spawned"
  end!
end

puts pair
IYI
if "$IYI" build bang_tail.iyi -o bang_tail > build-bang-tail.log 2>&1; then
  echo "an \`end!\` on a group whose block ends in its own expression compiled"
  exit 1
fi
if ! grep -q "this group answers its block's last expression" build-bang-tail.log; then
  echo "an \`end!\` on a group whose block ends in its own expression was refused, but not as itself:"
  tail -8 build-bang-tail.log
  exit 1
fi

# ── 3f. A task spawned on a group whose block has ended is a panic ────────
# A handle can be kept past its block (`saved = g`), and a task spawned on
# it there had no scope left to join it: the program printed "leak
# returning", exited 0, and the task never ran. III.4.1 says a task cannot
# outlive the scope that started it, so the spawn is the bug, said there.
step "a task spawned on a group whose block has ended is refused at run time"
cat > late_spawn.iyi <<'IYI'
module late_spawn

saved = nil.as(IyiGroup?)
group do |g|
  saved = g
  g.spawn { 0 }
end
if late = saved
  late.spawn do
    puts "the late task ran"
    0
  end
end
puts "the late spawn returned"
IYI
if ! "$IYI" build late_spawn.iyi -o late_spawn > build-late-spawn.log 2>&1; then
  echo "late spawn probe failed to build:"
  tail -5 build-late-spawn.log
  exit 1
fi
timeout 30 ./late_spawn > late_spawn.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || ! grep -q 'panic: a task spawned on a group whose block has ended' late_spawn.txt ||
   grep -q '^the late' late_spawn.txt; then
  echo "a task spawned on an ended group exited $code:"
  cat late_spawn.txt
  exit 1
fi

# ── 3g. The join names the first failure, not the last spawned ───────────
# Two tasks that panic: both are printed where they happen, first then
# second, and the join owes one re-raise for the pair. It walked its
# children newest first and named "a task panicked: second", where III.4.3
# says the first failing task is the one that leaves the group.
step "a group's join re-raises the first task that panicked"
# The two tasks spawn(unit: :same): plain spawns of these blocks are eligible
# (SPEC.md III.4.15) and run at once on two workers, where either may
# panic first; macOS 26.6 (Apple M2 Pro, 10 cores, the user's machine)
# joined with "second" named. In their unit, "first" runs first.
cat > two_panics.iyi <<'IYI'
module two_panics

def bomb(m : String) : Int32
  raise m
end

group do |g|
  g.spawn(unit: :same) { bomb("first") }
  g.spawn(unit: :same) { bomb("second") }
end
IYI
if ! "$IYI" build two_panics.iyi -o two_panics > build-two-panics.log 2>&1; then
  echo "two panics probe failed to build:"
  tail -5 build-two-panics.log
  exit 1
fi
timeout 30 ./two_panics > two_panics.txt 2>&1
code=$?
if [ "$code" -ne 1 ] || ! grep -q 'panic: a task panicked: first' two_panics.txt ||
   grep -q 'a task panicked: second' two_panics.txt; then
  echo "two panicking tasks joined with exit $code and not the first named:"
  cat two_panics.txt
  exit 1
fi

# ── 3h. A thread its wait let go is busy before it takes anything ────────
# bench/woken_busy.iyi: a join parks beside a thread waking from its
# sleeps, which must not be named a deadlock. On Windows a deadlock's walk
# reads an idle thread's lists, and a thread marked busy only once its
# woken sleeper was in its own run queue read as idle and quiet: the main
# thread of bench/release_trigger.iyi named a deadlock in its join in 9
# runs of 200 there, and in 15 of 200 at 4 processors' affinity.
step "a join beside a thread waking from its sleeps is not named a deadlock"
if ! "$IYI" build --release "$REPO/bench/woken_busy.iyi" -o woken_busy > build-woken-busy.log 2>&1; then
  echo "woken_busy failed to build:"; tail -5 build-woken-busy.log; exit 1
fi
if ! timeout -k 5 60 ./woken_busy > woken_busy.txt 2>&1 || ! grep -q '^woken busy: ' woken_busy.txt; then
  echo "a join beside a thread waking from its sleeps failed:"; cat woken_busy.txt; exit 1
fi
sed 's/^/  /' woken_busy.txt

# Copies whose idle wait holds a thread 200 ms once its wait has let it
# go and it has taken what the wait was for, so each round's join lands
# inside the hold: one marked busy before it takes anything, as the
# runtime is, which must still pass; and one marked busy only after the
# hold, which must name a deadlock, its `-Ddeadlock_dump` snapshot showing
# the woken thread idle with its sleeper in its own run queue. Windows
# only: elsewhere a deadlock's walk reads only what a thread said when it
# went idle, and this thread went idle with a sleeper.
woken_copy() { # woken_copy <dir> <awk program>
  mkdir -p "$1/iyi"
  cp -R "$REPO/src/iyi/." "$1/iyi/"
  if ! awk "$2" "$REPO/src/iyi/concurrency.iyi" > "$1/iyi/concurrency.iyi"; then
    echo "the lines the $1 copy changes are not where they were; update the proof"; exit 1
  fi
  if ! IYI_PATH="$WORK/$1${PSEP}$REPO/src" "$IYI" build -Ddeadlock_dump "$REPO/bench/woken_busy.iyi" \
       -o "$1-run" > "build-$1.log" 2>&1; then
    echo "the $1 copy did not build:"; tail -5 "build-$1.log"; exit 1
  fi
  timeout -k 5 120 "./$1-run" > "$1.txt" 2>&1
}
HOLD='print "    held = __iyi_monotonic_ns + 200000000_i64"; print "    while __iyi_monotonic_ns < held"; print "    end"'
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    step "a thread held 200 ms after its wake, marked busy before, is not named a deadlock"
    woken_copy held "\$0 == \"    wait_for_events(true)\" { print; $HOLD; found = found + 1; next }
      { print } END { if (found != 1) exit 3 }"
    code=$?
    if [ "$code" -ne 0 ] || ! grep -q '^woken busy: ' held.txt; then
      echo "a thread held after its wake and marked busy before it was named deadlocked (exit $code):"; cat held.txt; exit 1
    fi
    echo "  $(cat held.txt)"

    step "failure proof: a thread held 200 ms after its wake, marked busy after, is named a deadlock"
    woken_copy late "\$0 == \"        end_idle(st)\" { dropped = dropped + 1; next }
      \$0 == \"    wait_for_events(true)\" { print; $HOLD; print \"    end_idle(st)\"; held = held + 1; next }
      \$0 == \"      wait_for_events(true)\" { print; print \"      end_idle(st)\"; worker = worker + 1; next }
      { print } END { if (dropped != 1 || held != 1 || worker != 1) exit 3 }"
    code=$?
    if [ "$code" -ne 1 ] || ! grep -q 'panic: deadlock: every fiber is blocked' late.txt ||
       ! grep -q "idle 1, quiet 0, mail 0, io 0, no sleeper, run queue's head 1," late.txt; then
      echo "a thread marked busy only after its hold was not named deadlocked with its sleeper in its run queue (exit $code):"; cat late.txt; exit 1
    fi
    echo "  exits 1 at \"$(grep -m1 'panic: deadlock' late.txt)\""
    echo "  the woken thread as the walk read it:$(grep -m1 "run queue's head 1," late.txt | sed 's/^ *thread [0-9]*://')"
    ;;
  *)
    step "failure proof: a thread marked busy after its wake's hold is named a deadlock: not here, because a deadlock's walk reads an idle thread's lists on Windows only"
    ;;
esac

# ── 4. Failure proof: the interleaving assert is reachable ────────────────
step "failure proof: a wrong order is refused"
sed 's/== "bababa"/== "aaabbb"/' "$REPO/bench/concurrency_exercise.iyi" > misordered.iyi
if ! "$IYI" build misordered.iyi -o misordered > build-misordered.log 2>&1; then
  echo "misordered probe failed to build:"
  tail -5 build-misordered.log
  exit 1
fi
timeout 60 ./misordered > misordered.txt 2>&1
if [ $? -ne 1 ] || ! grep -q 'FAIL: interleaving' misordered.txt; then
  echo "the interleaving assert cannot fail, so it checks nothing:"
  cat misordered.txt
  exit 1
fi

# ── 5. Failure proof: the switch keeps xmm6-xmm15, on Windows ────────────
# Only Windows x64 keeps vector registers across a call among the
# platforms this runs on - the SysV convention keeps none, and aarch64's
# d8-d15 are a different arm of the switch - so only there is there a
# restore to take out. The frame keeps its size, so a fresh fiber still
# starts; the registers simply come back as whatever the other fiber left.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    step "failure proof: a switch that drops xmm6-xmm15 is caught"
    mkdir -p dropped/iyi
    cp -R "$REPO/src/iyi/." dropped/iyi/
    awk '/^         movups [0-9]+\(%rsp\), %xmm[0-9]+$/ { found = found + 1; next } { print }
         END { if (found != 10) exit 3 }' \
      "$REPO/src/iyi/concurrency.iyi" > dropped/iyi/concurrency.iyi
    if [ $? -ne 0 ]; then
      echo "the ten restores this proof removes are not in the switch any more; update the proof"
      exit 1
    fi
    if ! IYI_PATH="$WORK/dropped;$REPO/src" "$IYI" build --release "$REPO/bench/concurrency_exercise.iyi" \
         -o dropped-exercise > build-dropped.log 2>&1; then
      echo "the patched runtime did not build:"
      tail -5 build-dropped.log
      exit 1
    fi
    timeout 60 ./dropped-exercise > dropped.txt 2>&1
    if [ $? -ne 1 ] || ! grep -q 'FAIL: switch' dropped.txt; then
      echo "a switch without its xmm restores passed the doubles check, so it checks nothing:"
      tail -5 dropped.txt
      exit 1
    fi
    echo "  caught: $(grep -m1 'FAIL: switch' dropped.txt)"
    ;;
  *)
    step "failure proof: a switch that drops xmm6-xmm15 is caught: not here, because this platform's calling convention keeps no xmm register across a call"
    ;;
esac

# ── 5b. Failure proof: a thread stopped in a system call, on Windows ─────
# A stop reads every other thread's registers with GetThreadContext, and
# for a thread inside a system call the volatile ones - rax, rcx, rdx and
# r8 to r11 - are not the thread's: the kernel did not save them when it
# was entered, and the context hands back whatever its trap frame last
# held. `capture_thread_registers` (prelude.iyi) asks with
# CONTEXT_EXCEPTION_REQUEST and drops them when the answer says the
# thread is in a system service. The copy keeps them. It was first seen
# by chance: an idle worker stopped in NtWaitForMultipleObjects kept 16e's
# rendezvous string through a stale r8 (tssh: 5 runs of 5 at af4b87c91),
# which the partitioned heap's v2 no longer provokes (0 of 19). The
# exercise's 16f now sets it up on purpose: a thread takes a page fault
# with every volatile register naming a 64 MB string, then calls
# NtWaitForSingleObject with r9 and r11 still naming it, and the main
# thread collects once the thread's own context, read first, shows the
# string in a volatile register; 16f runs ahead of 16e's checks, which
# the copy can fail first by chance. Its first setup cleared them all
# before a WaitForSingleObject, and GitHub's Windows Server 2025 runners
# passed the copy (2 runs of 2) where tssh caught it in 60 of 60. Only
# Windows answers a context that way.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    step "failure proof: a stop that keeps a system call's volatile registers is caught"
    if not_asked "a heap in partitions" -Dheap_partitions; then :; else
    mkdir -p volatile/iyi
    cp -R "$REPO/src/iyi/." volatile/iyi/
    awk '{ if ($0 == "          in_call = flags & 0x80000000_u64 != 0_u64 && flags & 0x10000000_u64 != 0_u64") { print "          in_call = false"; found = found + 1; next } print }
         END { if (found != 1) exit 3 }' \
      "$REPO/src/iyi/prelude.iyi" > volatile/iyi/prelude.iyi
    if [ $? -ne 0 ]; then
      echo "the test this proof takes out is not in capture_thread_registers any more; update the proof"
      exit 1
    fi
    if ! IYI_PATH="$WORK/volatile;$REPO/src" "$IYI" build -Dheap_partitions "$REPO/bench/concurrency_exercise.iyi" \
         -o volatile-exercise > build-volatile.log 2>&1; then
      echo "the patched runtime did not build:"
      tail -5 build-volatile.log
      exit 1
    fi
    timeout 120 ./volatile-exercise > volatile.txt 2>&1
    if [ $? -ne 1 ] || ! grep -Eq 'FAIL: (a thread stopped in a system call kept|channel: 64 MB received through a rendezvous left)' volatile.txt; then
      echo "a stop that keeps a system call's volatile registers passed the exercise's checks, so they check nothing:"
      grep -m1 '^a thread stopped in a system call' volatile.txt
      tail -5 volatile.txt
      exit 1
    fi
    echo "  caught: $(grep -m1 'FAIL: ' volatile.txt)"
    fi
    ;;
  *)
    step "failure proof: a stop that keeps a system call's volatile registers is caught: not here, because only Windows answers a thread's context with registers the kernel did not save"
    ;;
esac

# ── 6. Failure proof: a stack mapped at spawn is caught ─────────────────
step "failure proof: a stack mapped when a task is spawned is caught"
mkdir -p eager/iyi
cp -R "$REPO/src/iyi/." eager/iyi/
# The stack made at spawn again: a fiber that has one is not given another
# at its first switch, so this alone puts every spawn back on a mapping.
awk '/^    IyiScheduler.register\(fiber\)$/ { print "    fiber.prepare_stack"; found = found + 1 }
     { print }
     END { if (found != 1) exit 3 }' \
  "$REPO/src/iyi/concurrency.iyi" > eager/iyi/concurrency.iyi
if [ $? -ne 0 ]; then
  echo "the line this proof adds to is not where it was; update the proof"
  exit 1
fi
if ! IYI_PATH="$WORK/eager${PSEP}$REPO/src" "$IYI" build "$REPO/bench/concurrency_exercise.iyi" \
     -o eager-exercise > build-eager.log 2>&1; then
  echo "the patched runtime did not build:"
  tail -5 build-eager.log
  exit 1
fi
timeout 120 ./eager-exercise > eager.txt 2>&1
if [ $? -ne 1 ] || ! grep -q 'FAIL: burst' eager.txt; then
  echo "stacks mapped at spawn passed the burst check, so it checks nothing:"
  tail -5 eager.txt
  exit 1
fi
echo "  caught: $(grep -m1 'FAIL: burst' eager.txt)"

# ── 6b. The stacks tasks give back ───────────────────────────────────────
pool_run() { # pool_run <binary> <log> [argument]: its exit code, at $IYI_WORKERS
  timeout -k 5 120 "./$1" ${3:+"$3"} > "$2" 2>&1
}
for mode in "" --release; do
  step "the stacks tasks give back${mode:+, release build}"
  if ! "$IYI" build $mode "$REPO/bench/stack_pool.iyi" -o "stack_pool$mode" > build-pool.log 2>&1; then
    echo "stack_pool failed to build:"; tail -5 build-pool.log; exit 1
  fi
  for workers in 1 2 8 24; do
    IYI_WORKERS=$workers pool_run "stack_pool$mode" pool.txt; code=$?
    if [ "$code" -ne 0 ] || ! grep -q "every check held on $workers workers" pool.txt; then
      echo "the stack checks failed on $workers workers (exit $code):"; grep -v 'as it was meant to\|stack_pool.iyi' pool.txt | tail -5; exit 1
    fi
    echo "  $workers: $(grep -m1 '^waves:' pool.txt)"
    IYI_WORKERS=$workers pool_run "stack_pool$mode" over.txt overflow; code=$?
    if [ "$code" -ne 1 ] || ! grep -q '^iyi: panic: stack overflow: ' over.txt || grep -q FAIL over.txt; then
      echo "a task past the end of a stack that went round, on $workers workers, exited $code:"; tail -5 over.txt; exit 1
    fi
  done
done

pool_copy() { # pool_copy <dir> <awk program>: stack_pool.iyi on that copy of the runtime
  mkdir -p "$1/iyi"
  cp -R "$REPO/src/iyi/." "$1/iyi/"
  if ! awk "$2" "$REPO/src/iyi/concurrency.iyi" > "$1/iyi/concurrency.iyi"; then
    echo "the lines the $1 copy changes are not where they were; update the proof"; exit 1
  fi
  if ! IYI_PATH="$WORK/$1${PSEP}$REPO/src" "$IYI" build "$REPO/bench/stack_pool.iyi" -o "$1-run" > "build-$1.log" 2>&1; then
    echo "the $1 copy did not build:"; tail -5 "build-$1.log"; exit 1
  fi
}
pool_proof() { # pool_proof <label> <dir> <awk program> <phrase, "" when it may die before it prints one> [argument]
  step "failure proof: $1 is caught"
  pool_copy "$2" "$3"
  # A copy that runs over another task's stack may die of it on another worker before it prints its phrase: two of 60 runs
  # with no guard page did on a loaded Mac, two in a row once in 40. Any of five runs may say it.
  for try in 1 2 3 4 5; do
    IYI_WORKERS=8 pool_run "$2-run" "$2.txt" "${5:-}"; code=$?
    { [ "$code" -ne 0 ] && [ -n "$4" ] && ! grep -Eq "$4" "$2.txt"; } || break
  done
  if [ "$code" -eq 0 ] || grep -q 'every check held' "$2.txt" || { [ -n "$4" ] && ! grep -Eq "$4" "$2.txt"; }; then
    echo "$1 passed the stack checks, so they check nothing (exit $code):"; tail -5 "$2.txt"; exit 1
  fi
  echo "  caught, exit $code${4:+: $(grep -Em1 "$4" "$2.txt")}"
}
pool_proof "a worker that keeps every stack given back on it" hoard \
  '/^  STACKS_KEPT = 16$/ { print "  STACKS_KEPT = 1000000"; found = 1; next } { print } END { if (!found) exit 3 }' \
  '^FAIL: handed over: a second thread got 0 '
pool_proof "a worker that maps a stack without looking at the process's" blind \
  '/^    return 0_u64 if Pointer\(Atomic\(UInt64\)\)\.new\(pointerof\(@@spare_stacks\)/ { print "    return 0_u64 if base == 0"; found = 1; next } { print } END { if (!found) exit 3 }' \
  '^FAIL: handed over: a second thread got 0 '
pool_proof "a stack handed out and left on the process's list" twice \
  '/^    @@spare_stacks = Pointer\(UInt64\)\.new\(base \+ .* if base != 0$/ { found = 1; next } { print } END { if (!found) exit 3 }' \
  '^FAIL: shared: a stack was handed out while a fiber had it'

# A task's stack given back by the task itself, still standing on it. The
# gap to its last switch is held open 1 ms, in a copy that keeps the rule
# too, which must pass: the hold alone breaks nothing.
HOLD_DEAD='print "    @@held = __iyi_monotonic_ns + 1000000_i64"; print "    while __iyi_monotonic_ns < @@held"; print "    end"'
HOLD_WORD='/^  STACKS_KEPT = 16$/ { print "  @@held = 0_i64"; word = 1 }'
step "a task held 1 ms at its end, its stack its own, passes"
pool_copy lasting "$HOLD_WORD /^    state.dying = fiber\$/ { $HOLD_DEAD; found = 1 } { print } END { if (!found || !word) exit 3 }"
if ! IYI_WORKERS=8 pool_run lasting-run lasting.txt; then
  echo "a task held at its end failed the stack checks:"; tail -5 lasting.txt; exit 1
fi
pool_proof "a stack given back by the task that stands on it" early \
  "$HOLD_WORD /^    state.dying = fiber\$/ { print \"    fiber.release_stack\"; $HOLD_DEAD; found = 1 } { print } END { if (!found || !word) exit 3 }" ""

# Without its guard page a stack ends where the next one's top is: a task
# goes on into it and comes back. On Windows the guard page is what the
# kernel grows the stack by, so there a task's first deep call dies, and
# with no stack to run the handler on, without a word.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    pool_proof "a stack mapped with no guard page" unguarded \
      '/VirtualProtect\(.*, PAGE, 0x104_i32, / { sub(/0x104_i32/, "4_i32"); found = 1 } { print } END { if (!found) exit 3 }' ""
    ;;
  *)
    pool_proof "a stack mapped with no guard page" unguarded \
      '/^      LibC\.mprotect\(Pointer\(Void\)\.new\(base\), PAGE, 0\)$/ || /^      __iyi_conc_syscall3\(IYI_SYS_MPROTECT, base\.to_i64, PAGE\.to_i64, 0_i64\)$/ { found = found + 1; next } { print } END { if (found != 2) exit 3 }' \
      '^FAIL: overflow: a task went 64 KiB past its stack and came back' overflow
    ;;
esac

# ── 7. Failure proofs: a walked sleep queue, and one out of order ────────
sleep_proof() { # sleep_proof <label> <dir> <awk program> <phrase>
  step "failure proof: $1 is caught"
  mkdir -p "$2/iyi"
  cp -R "$REPO/src/iyi/." "$2/iyi/"
  awk "$3" "$REPO/src/iyi/concurrency.iyi" > "$2/iyi/concurrency.iyi"
  if [ $? -ne 0 ]; then
    echo "the line this proof changes is not where it was; update the proof"
    exit 1
  fi
  if ! IYI_PATH="$WORK/$2${PSEP}$REPO/src" "$IYI" build "$REPO/bench/concurrency_exercise.iyi" \
       -o "$2-exercise" > "build-$2.log" 2>&1; then
    echo "the patched runtime did not build:"
    tail -5 "build-$2.log"
    exit 1
  fi
  timeout 300 "./$2-exercise" > "$2.txt" 2>&1
  if [ $? -ne 1 ] || ! grep -q "$4" "$2.txt"; then
    echo "$1 passed the sleep check, so it checks nothing:"
    tail -5 "$2.txt"
    exit 1
  fi
  echo "  caught: $(grep -m1 "$4" "$2.txt")"
}
sleep_proof "a sleep queue walked on every insertion" walked \
  '/^    fiber.sleep_seq = st.sleep_seq$/ { print; print "    walk = st.sleep_head"; print "    walk = walk.sleep_child if walk.is_a?(IyiFiber)"; print "    while walk.is_a?(IyiFiber)"; print "      IyiStat.bump(IyiStat::SLEEP_STEPS, 1_u64)"; print "      walk = walk.next_sleep"; print "    end"; found = 1; next }
   { print } END { if (!found) exit 3 }' \
  'FAIL: sleep: 32000 sleepers took'
sleep_proof "a sleep queue that puts the latest first" latest \
  '/^    a.deadline < b.deadline \|\| \(a.deadline == b.deadline && a.sleep_seq < b.sleep_seq\)$/ { print "    a.deadline > b.deadline || (a.deadline == b.deadline && a.sleep_seq < b.sleep_seq)"; found = 1; next }
   { print } END { if (!found) exit 3 }' \
  'FAIL: sleep: a sleeper woke before'

# ── 7b. Failure proofs: a node taken from the heap for every park, and a
#      send node handed out while its sender has yet to read it ───────────
sleep_proof "a receive node allocated for every park" fresh_waiter \
  '/^    if waiter.is_a\?\(IyiWaiter\) && !waiter.linked$/ { print "    if waiter.is_a?(IyiWaiter) && false"; found = 1; next }
   { print } END { if (!found) exit 3 }' \
  'FAIL: ring:'
sleep_proof "a send node allocated for every park" fresh_sender \
  '/^    if node.is_a\?\(IyiSendNode\(T\)\) && node.read && !node.linked$/ { print "    if node.is_a?(IyiSendNode(T)) && false"; found = 1; next }
   { print } END { if (!found) exit 3 }' \
  'FAIL: ring:'
sleep_proof "a send node handed out before its sender read it" unread_sender \
  '/^    if node.is_a\?\(IyiSendNode\(T\)\) && node.read && !node.linked$/ { print "    if node.is_a?(IyiSendNode(T)) && !node.linked"; found = 1; next }
   { print } END { if (!found) exit 3 }' \
  'FAIL: receipt:'

# ── 8. Failure proof: an io list walked for every event ─────────────────
case "$(uname -s)" in
  Linux)
    sleep_proof "an io waiter found by walking every waiter" walked_io \
      '/^    index < slots.size \? slots\[index\] : nil$/ { print "    found_waiter = nil"; print "    walk = st.io_head"; print "    while walk.is_a?(IyiFiber)"; print "      found_waiter = walk if walk.wait_fd == fd && walk.wait_dir == direction"; print "      walk = walk.next_io"; print "    end"; print "    found_waiter"; found = 1; next }
       { print } END { if (!found) exit 3 }' \
      'FAIL: io: 5000 round trips'
    ;;
  *)
    step "failure proof: an io waiter found by walking every waiter: not here, because the check runs on Linux's poller only"
    ;;
esac

echo "workdir $WORK"
# A summary may not claim more than was measured, so a step whose reader was
# missing is named here rather than folded into the pass.
if [ "$unmeasured" -gt 0 ]; then
  echo "concurrency gate: every step held, with $unmeasured not measured here"
else
  echo "concurrency gate: every step held"
fi
exit 0
