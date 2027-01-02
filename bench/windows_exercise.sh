#!/usr/bin/env bash
# Stage 10 Windows exercise driver: the collector on Windows x86_64.
#
#   bash bench/windows_exercise.sh
#
# Verifies clean cross-compilation for Windows x86_64, reads the stopped
# thread's register spill out of the object, runs the exercise on the host,
# and proves the checks can fail when the collector is broken, or a
# fiber stack back from the pool is settled with a stale StackLimit.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
# The compiler, overridable: `bin/iyi` is a POSIX shell wrapper, and on
# Windows the caller is the only one who knows where the real binary is.
IYI="${IYI:-$REPO/bin/iyi}"
# The search path is a list, and the byte between its entries is the
# platform's: `;` where a drive letter already owns the colon.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT) PSEP=';' ;;
  *) PSEP=':' ;;
esac
WORK="$(mktemp -d)"
# A native compiler cannot resolve this shell's own path mapping: a search
# path built from the shell's `pwd` finds no prelude at all, and a scratch
# directory named `/tmp/tmp.X` is silently ignored on the search path, so
# the patched copy is never read and the proof that a check can fail
# quietly stops proving it.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    REPO="$(cygpath -m "$REPO")"
    WORK="$(cygpath -m "$WORK")"
    ;;
esac
trap 'rm -rf "$WORK"' EXIT

# The disassembler for the cross-compiled object: GNU objdump reads COFF
# x86-64 on a Linux host, llvm-objdump anywhere LLVM is.
DISASM=""
for tool in objdump llvm-objdump; do
  if command -v "$tool" > /dev/null 2>&1; then DISASM="$tool"; break; fi
done

# Whether a Windows object's `IyiThread.stop_here` stores rdi and rsi into
# the stopped thread's spill: Windows x64 preserves both across a call, so
# a value held there across a stop deferred to the allocator's exit is a
# root only if the spill has it. The destination is pinned to rcx, the
# first slot after rbx and rbp.
stop_here_spills() {
  local body
  body="$("$DISASM" -d "$1" | awk '/<[^>]*stop_here[^>]*>:$/{f=1; next} f && /^$/{exit} f' | tr -d ' \t')"
  [ -n "$body" ] && grep -q '%rdi,0x10(%rcx)' <<< "$body" && grep -q '%rsi,0x18(%rcx)' <<< "$body"
}

status=0

echo "== Stage 10: Windows x86_64 Collector Verification =="

# 1. Host Native Run
echo
echo "== Host Run (Native) =="
if "$IYI" run "$REPO/bench/windows_exercise.iyi" > "$WORK/host.out" 2>&1; then
  echo "  host run succeeded"
else
  echo "  host run failed"
  cat "$WORK/host.out"
  status=1
fi

for check in "allocation:" "strings:" "stack:" "globals:" "registers:" "survival:" "sweep:" "reuse:" "fibers:" "windows exercise: every check passed"; do
  if grep -q "$check" "$WORK/host.out"; then
    echo "  verified: $check"
  else
    echo "  MISSING: $check"
    status=1
  fi
done

# 2. Windows x86_64 Cross-Compilation Verification
echo
echo "== Windows x86_64 Cross-Compilation Verification =="
if "$IYI" build --cross-compile --target x86_64-windows-msvc "$REPO/bench/windows_exercise.iyi" -o "$WORK/windows_exercise.obj" > "$WORK/win_build.log" 2>&1; then
  echo "  cross-compilation to x86_64-windows-msvc succeeded"
  echo "  object file size: $(wc -c < "$WORK/windows_exercise.obj" | tr -d ' ') bytes"
else
  echo "  cross-compilation to x86_64-windows-msvc failed"
  cat "$WORK/win_build.log"
  status=1
fi

# 2, continued. A thread stopped where the allocator defers it spills Windows'
# callee-saved set, rsi and rdi included, and a copy of the runtime whose
# spill leaves rsi out is refused by the same check.
echo
echo "== A stopped thread spills Windows' callee-saved registers =="
if [ -z "$DISASM" ]; then
  echo "  no objdump or llvm-objdump here to read the object with"
  status=1
elif [ ! -f "$WORK/windows_exercise.obj" ]; then
  echo "  no object to read: the cross-compilation above failed"
  status=1
elif stop_here_spills "$WORK/windows_exercise.obj"; then
  echo "  stop_here stores rdi and rsi into the spill"
  mkdir -p "$WORK/norsi/iyi"
  cp -R "$REPO/src/iyi/." "$WORK/norsi/iyi/"
  awk '{ if ($0 ~ /^ +movq %rsi, 24\(\$0\)$/ && !done) { done = 1; next } print }' \
    "$REPO/src/iyi/thread.iyi" > "$WORK/norsi/iyi/thread.iyi"
  if cmp -s "$WORK/norsi/iyi/thread.iyi" "$REPO/src/iyi/thread.iyi"; then
    echo "  the proof's awk found no rsi store to remove"
    status=1
  elif ! IYI_PATH="$WORK/norsi${PSEP}$REPO/src" "$IYI" build --cross-compile --target x86_64-windows-msvc \
       "$REPO/bench/windows_exercise.iyi" -o "$WORK/norsi/program.obj" > "$WORK/norsi/build.log" 2>&1; then
    echo "  the copy without the rsi store did not build"
    sed -n '1,12p' "$WORK/norsi/build.log"
    status=1
  elif stop_here_spills "$WORK/norsi/program.obj"; then
    echo "  a stop_here without the rsi store still passed, so the check does not test it"
    status=1
  else
    echo "  failure proof: a stop_here that leaves rsi out is refused"
  fi
else
  echo "  stop_here does not store both rdi and rsi into the spill"
  status=1
fi

# 2a. What the program was told: an argument and an environment variable
# that the active code page has no letters for. The C runtime's `argv` and
# `environ` are the ANSI ones — measured, `ünïcode-çğış` arrived as
# `ünïcode-çgis` and `日本` as `??` — so `Program.args` reads
# `GetCommandLineW` and splits it itself, and the variable is read from
# Windows' own block. Only on Windows: everywhere else the bytes are the
# bytes and there is nothing to lose.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    echo
    echo "== A non-ASCII argument and variable survive =="
    cat > "$WORK/told.iyi" <<'EOF'
module told

n = 0
while n < Program.args.size
  a = Program.args[n]
  puts "arg " + n.to_s + ": " + a + " " + a.bytesize.to_s
  n = n + 1
end
v = Program.env("IYI_TOLD")
puts "env: " + (v ? v : "(none)") + " " + (v ? v.bytesize.to_s : "0")
EOF
    if ! "$IYI" build -o "$WORK/told.exe" "$WORK/told.iyi" > "$WORK/told.log" 2>&1; then
      echo "  the argument probe did not build"
      tail -5 "$WORK/told.log"
      status=1
    else
      # The value travels as UTF-8 from this shell; `printf` keeps the
      # bytes, and a `.bat` would not — cmd reads its own file in the OEM
      # code page and would mangle the literal before the program ran.
      told="$(printf 'de\xc4\x9fer-\xe6\x97\xa5\xe6\x9c\xac')"
      arg="$(printf '\xc3\xbcn\xc3\xafcode-\xc3\xa7\xc4\x9f\xc4\xb1\xc5\x9f')"
      IYI_TOLD="$told" "$WORK/told.exe" "$arg" > "$WORK/told.out" 2>&1 || true
      if grep -q "arg 0: $arg 18" "$WORK/told.out"; then
        echo "  the argument arrived whole, 18 bytes"
      else
        echo "  the argument did not arrive whole:"
        sed -n '1,3p' "$WORK/told.out"
        status=1
      fi
      if grep -q "env: $told 13" "$WORK/told.out"; then
        echo "  the variable arrived whole, 13 bytes"
      else
        echo "  the variable did not arrive whole:"
        grep "^env:" "$WORK/told.out" || true
        status=1
      fi
      # And the splitting, on command lines no shell writes, handed over
      # as they are by Python: a line that starts with a space has an
      # empty program name, as the C runtime reads it, and `first` was
      # taken for the name and lost; after an even run of backslashes the
      # doubled quote inside quotes is a quote, and it was dropped.
      PY=""
      for candidate in python3 python; do
        if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import sys' >/dev/null 2>&1; then
          PY="$candidate"
          break
        fi
      done
      if [ -z "$PY" ]; then
        echo "  the raw command lines: skipped, no python to hand them over"
      else
        raw() {
          "$PY" -c 'import subprocess, sys; sys.stdout.write(subprocess.run(sys.argv[2], executable=sys.argv[1], capture_output=True, text=True, encoding="utf-8").stdout)' "$(cygpath -w "$WORK/told.exe")" "$1" | tr -d '\r' | grep '^arg' | tr '\n' '|'
        }
        spaced="$(raw ' first second')"
        doubled="$(raw 'told "a\\""b" c')"
        if [ "$spaced" = "arg 0: first 5|arg 1: second 6|" ] && [ "$doubled" = 'arg 0: a\"b 4|arg 1: c 1|' ]; then
          echo "  a leading space and a doubled quote after backslashes split as the C runtime splits them"
        else
          echo "  the raw command lines split otherwise: [$spaced] [$doubled]"
          status=1
        fi
        # A program started without standard streams - detached, as a
        # service or a GUI program starts one - writes into nothing and
        # goes on: its first `puts` panicked "write failed" and ended it.
        cat > "$WORK/detached.iyi" <<'EOF'
module detached

import std/file::{File}

puts "into nothing"
STDERR.puts "and nothing"
File.write(Program.args[0], "went on\n")
EOF
        if ! "$IYI" build -o "$WORK/detached.exe" "$WORK/detached.iyi" > "$WORK/detached.log" 2>&1; then
          echo "  the detached probe did not build"; tail -5 "$WORK/detached.log"; status=1
        else
          code="$("$PY" -c 'import subprocess, sys; print(subprocess.run([sys.argv[1], sys.argv[2]], creationflags=subprocess.DETACHED_PROCESS).returncode)' "$(cygpath -w "$WORK/detached.exe")" "$(cygpath -w "$WORK/detached.txt")")"
          if [ "$code" = "0" ] && [ "$(tr -d '\r' < "$WORK/detached.txt" 2>/dev/null)" = "went on" ]; then
            echo "  a program started detached writes into nothing and goes on"
          else
            echo "  a program started detached exited $code, and wrote '$(cat "$WORK/detached.txt" 2>/dev/null)'"
            status=1
          fi
        fi
      fi
    fi

    # 2a'. What a parked task costs. Windows charges committed memory to the
    # commit limit whether it is touched or not, and every task's 256 KiB
    # stack was committed whole: ten thousand parked tasks held 2,627 MB,
    # and at forty thousand the commit ran out and each new task panicked.
    # A stack is committed from the top as the fiber reaches it now, as a
    # thread's is. Ten thousand tasks, measured from outside by PowerShell,
    # must stay under 1,200 MB; the committed-whole stacks were over twice
    # that.
    echo
    echo "== Ten thousand parked tasks =="
    cat > "$WORK/parked.iyi" <<'EOF'
module parked

group do |g|
  10000.times do
    g.spawn do
      sleep(2500)
      0
    end
  end
end
puts "parked and done"
EOF
    if ! "$IYI" build -o "$WORK/parked.exe" "$WORK/parked.iyi" > "$WORK/parked.log" 2>&1; then
      echo "  the parked-task probe did not build"
      tail -5 "$WORK/parked.log"
      status=1
    else
      peak="$(powershell -NoProfile -Command "\$p = Start-Process -FilePath '$(cygpath -w "$WORK/parked.exe")' -PassThru -NoNewWindow -RedirectStandardOutput '$(cygpath -w "$WORK/parked.out")'; \$max = 0; while (-not \$p.HasExited) { try { \$p.Refresh(); if (\$p.PrivateMemorySize64 -gt \$max) { \$max = \$p.PrivateMemorySize64 } } catch {}; Start-Sleep -Milliseconds 100 }; [int](\$max / 1MB)" | tr -d '\r')"
      if [ -n "$peak" ] && [ "$peak" -lt 1200 ] && grep -q "parked and done" "$WORK/parked.out"; then
        echo "  ten thousand parked tasks committed ${peak} MB"
      else
        echo "  ten thousand parked tasks committed ${peak:-?} MB, over the 1,200 MB bar, or did not finish:"
        sed -n '1,3p' "$WORK/parked.out"
        status=1
      fi
    fi

    # 2a'+. What an arena's tables cost, and what bounds the mark. An
    # arena is one thread's and one class's, and it committed its tables
    # whole when it was mapped: four bytes for every chunk 16 MiB could
    # hold, 4 MiB for the 16-byte class, charged from the arena's first
    # object. Sixteen threads with 36 MB live held 510 MB of arena commit,
    # 364 MB of it tables (iyilang/iyi#390). The tables are committed with
    # the slabs now (`IyiHeap.commit_tables`), and the mark and the write
    # barrier refuse a word past them (`OFF_TABLE_END`).
    #
    # One program for both halves. Thirty-two tasks on sixteen threads
    # allocate in many classes, keep words that land in every arena past
    # its bump region - in a buffer the mark scans and in their frames -
    # and hand them to the write barrier, while another thread collects a
    # hundred times. Then it counts, by `VirtualQuery`, what stands
    # committed ahead of each arena's grid: 14 to 15 KB an arena, on
    # sixteen cores and pinned to four alike, where the whole tables read
    # 598 to 684 KB. The bar is 64 KB an arena. Private bytes would not do
    # for a bar: they follow the cores the tasks ran on, and master on
    # four cores read under this change on sixteen.
    #
    # Three copies of the prelude have to fail it: tables committed whole
    # again, over the bar; the mark's bound taken out, and the write
    # barrier's, a memory fault each (ten runs of ten, each).
    echo
    echo "== An arena's tables are committed with its slabs, and the mark stops at them =="
    cat > "$WORK/tables.iyi" <<'EOF'
@[Unsafe("reads the collector's arenas through raw pointers and VirtualQuery, and hands the mark words that are no object's")]
module tables
import std/gc::{GC}

CAP = 4096

# Words into every arena that no chunk stands behind: at and past its
# bump region's end, a megabyte on, the mapping's last word, its middle,
# its header. Under the heap's lock, so the list holds still.
def stray(buf : Pointer(UInt64)) : Int32
  n = 0
  IyiHeap.lock
  arena = IyiHeap.first_arena
  while arena != 0_u64 && n + 10 <= CAP
    stop = IyiHeap.read64(arena + IyiHeap::OFF_BUMP_END)
    chunk = IyiHeap.arena_chunk(arena)
    top = arena + IyiHeap::MAP
    buf[n] = stop
    buf[n + 1] = stop + 8_u64
    buf[n + 2] = stop + chunk
    buf[n + 3] = stop + 65536_u64
    buf[n + 4] = stop + 1048576_u64
    buf[n + 5] = top - 8_u64
    buf[n + 6] = top - chunk
    buf[n + 7] = arena + IyiHeap::MAP // 2_u64
    buf[n + 8] = arena + 8_u64
    buf[n + 9] = IyiHeap.arena_first(arena) - 8_u64
    i = 0
    while i < 10
      buf[n + i] = top - 8_u64 if buf[n + i] >= top
      i += 1
    end
    n += 10
    arena = IyiHeap.arena_next(arena)
  end
  IyiHeap.unlock
  n
end

# A task that allocates in many classes, keeps the stray words in a
# buffer the mark scans word by word and in its own frame, and hands
# them to the write barrier, while another thread collects.
def worker(task : Int64) : Int64
  buf = GC.malloc(CAP * 8).as(Pointer(UInt64))
  kept = [] of String
  seen = 0_i64
  i = 0_i64
  while i < 60000_i64
    text = "x" * (((i &+ task) % 900_i64).to_i32 + 1)
    kept << text if i % 16_i64 == 0_i64
    if i % 1000_i64 == 0_i64
      n = stray(buf)
      a = buf[0]
      b = buf[n - 6]
      IyiMark.barrier(buf.address, n.to_u64)
      seen = seen &+ n.to_i64 &+ ((a ^ b) & 0_u64).to_i64
    end
    i = i &+ 1_i64
  end
  seen &* 0_i64 &+ kept.size.to_i64
end

# Committed bytes in [low, high), by VirtualQuery.
def committed(info : Pointer(UInt64), low : UInt64, high : UInt64) : UInt64
  total = 0_u64
  address = low
  while address < high
    LibC.VirtualQuery(Pointer(Void).new(address), info.as(Void*), 48_u64)
    stop = info[0] + info[3]
    stop = high if stop > high
    total = total + (stop - address) if info[4] & 0xFFFFFFFF_u64 == 0x1000_u64
    address = stop
  end
  total
end

IyiWorkers.count = 16
total = 0_i64
collects = 0_i64
group do |g|
  handles = [] of IyiTask(Int64)
  32.times { |t| handles << g.spawn(unit: :new) { worker(t.to_i64) } }
  collector = g.spawn(unit: :new) do
    c = 0_i64
    while c < 100_i64
      GC.collect
      c = c &+ 1_i64
    end
    c
  end
  handles.each do |handle|
    got = handle.value
    total = total &+ got if got.is_a?(Int64)
  end
  got = collector.value
  collects = got if got.is_a?(Int64)
end
raise "stray words: #{total} strings kept, not 120000" unless total == 120000_i64
puts "stray words: the mark and the barrier refused them through #{collects} collections"

# What stands committed ahead of each arena's grid: its header page and
# its tables. A count of bytes per arena, whatever the machine's cores.
info = Pointer(UInt64).malloc(6_u64)
arenas = 0_u64
ahead = 0_u64
IyiHeap.lock
arena = IyiHeap.first_arena
while arena != 0_u64
  arenas = arenas + 1_u64
  ahead = ahead + committed(info, arena, IyiHeap.arena_first(arena))
  arena = IyiHeap.arena_next(arena)
end
IyiHeap.unlock
each = ahead // arenas // 1024_u64
raise "tables: #{arenas} arenas hold #{ahead // 1048576_u64} MB of header and tables, #{each} KB each, over the 64 KB bar" if each >= 64_u64
puts "tables: #{arenas} arenas hold #{each} KB of header and tables each"
puts "tables and done"
EOF
    # prelude_broken PROBE LABEL DIR WANTED AWK: the probe against a copy of
    # the prelude the awk script changed has to fail, with WANTED in what it
    # says.
    prelude_broken() {
      local probe="$1"; shift
      mkdir -p "$WORK/$2/iyi"
      cp -R "$REPO/src/iyi/." "$WORK/$2/iyi/"
      awk "$4" "$REPO/src/iyi/prelude.iyi" > "$WORK/$2/iyi/prelude.iyi"
      if cmp -s "$REPO/src/iyi/prelude.iyi" "$WORK/$2/iyi/prelude.iyi"; then
        echo "  $1: the patch changed nothing"
        status=1
      elif ! IYI_PATH="$WORK/$2${PSEP}$REPO/src" "$IYI" build --release -o "$WORK/$2/$probe.exe" "$WORK/$probe.iyi" > "$WORK/$2/build.log" 2>&1; then
        echo "  $1: the patched prelude did not build"
        sed -n '1,12p' "$WORK/$2/build.log"
        status=1
      elif "$WORK/$2/$probe.exe" > "$WORK/$2/out" 2>&1; then
        echo "  $1: the probe still passed, so it does not test this"
        status=1
      elif ! grep -q "$3" "$WORK/$2/out"; then
        echo "  $1: the probe failed some other way:"
        sed -n '1,4p' "$WORK/$2/out"
        status=1
      else
        echo "  failure proof: $1"
      fi
    }
    BOUND='return if \(word &- first\) >= IyiHeap.read64\(arena &\+ IyiHeap::OFF_TABLE_END\)'
    if ! "$IYI" build --release -o "$WORK/tables.exe" "$WORK/tables.iyi" > "$WORK/tables.log" 2>&1; then
      echo "  the arena-table probe did not build"
      tail -5 "$WORK/tables.log"
      status=1
    elif ! "$WORK/tables.exe" > "$WORK/tables.out" 2>&1 || ! grep -q "tables and done" "$WORK/tables.out"; then
      echo "  the arena-table probe failed:"
      sed -n '1,4p' "$WORK/tables.out"
      status=1
    else
      sed -n 's/^\(stray words\|tables\): /  &/p' "$WORK/tables.out" | tr -d '\r'
      prelude_broken tables "tables committed whole are over the bar" tables-whole "over the 64 KB bar" \
        '{ if ($0 ~ /^ +high = to\.unsafe_div\(chunk\)$/) sub(/to\.unsafe_div\(chunk\)/, "(MAP - HEAD).unsafe_div(chunk)"); print }'
      prelude_broken tables "a write barrier without its bound reads past the tables" tables-nobarrier "memory fault" \
        "{ if (\$0 ~ /$BOUND/ && ++seen == 1) sub(/return if .*/, \"return if word < first\"); print }"
      prelude_broken tables "a mark without its bound reads past the tables" tables-noshade "memory fault" \
        "{ if (\$0 ~ /$BOUND/ && ++seen == 2) sub(/return if .*/, \"return if word < first\"); print }"
    fi

    # 2a'-. Two threads map an arena at once. Windows has no aligned
    # reservation: `map_aligned` reserves twice the size, frees it and
    # reserves the middle, and two threads a step apart took each other's
    # freed range turn by turn until both gave up after 64 tries, "out of
    # memory" with gigabytes free. The copy makes that order: after each of
    # the three calls a thread waits for the other's next one, 20 ms at most.
    # Under the runtime lock the other cannot be there and both get an arena.
    echo
    echo "== Two threads that map an arena at once both get one =="
    cat > "$WORK/turns.iyi" <<'EOF'
@[Unsafe("the page of steps is written before a thread starts")]
module turns

steps = __iyi_mmap(4096_u64).address
IyiHeap.steps = steps
first = IyiThread.start do
  IyiHeap.map_aligned
  nil
end
second = IyiThread.start do
  while IyiHeap.read64(steps + 64_u64) == 0_u64
  end
  IyiHeap.map_aligned
  nil
end
first.join
second.join
puts "both have an arena"
EOF
    STEPS='
/^      @\[Effect\(:collector\)\]; def self\.map_aligned : UInt64$/ {
  inside = 1; n_def++
  print "      @[UnsafeReach(\"a page of steps, given before a thread starts\")]"
  print "      @@steps : UInt64 = 0_u64"
  print ""
  print "      def self.steps=(page : UInt64) : Nil"
  print "        @@steps = page"
  print "      end"
  print ""
  print "      # Counts this thread'"'"'s call and waits for another thread'"'"'s call of the kind that would hurt it: 0 a"
  print "      # reservation, 1 its freeing, 2 a try for the middle."
  print "      def self.step(mine : UInt64, other : UInt64) : Nil"
  print "        return if @@steps == 0_u64"
  print "        word = Pointer(Atomic(UInt64)).new(@@steps + other * 64_u64)"
  print "        before = word.value.get"
  print "        Pointer(Atomic(UInt64)).new(@@steps + mine * 64_u64).value.add(1_u64)"
  print "        began = __iyi_monotonic_ns"
  print "        while word.value.get == before && __iyi_monotonic_ns - began < 20000000_i64"
  print "        end"
  print "      end"
  print ""
}
inside && /^          lock$/ { n_lock++; if (unlocked) next }
inside && /^                unlock$/ { n_unlock++; if (unlocked) next }
inside && /^              base = \(raw \+ MAP - 1_u64\)/ && !n_free { print "              step(0_u64, 2_u64)" }
{ print }
inside && /^              LibC\.VirtualFree\(Pointer\(Void\)\.new\(raw\)/ { n_free++; print "              step(1_u64, 0_u64)" }
inside && /^              IyiRoots\.out_of_memory\("an arena", MAP\)/ { n_try++; print "              step(2_u64, 1_u64)" }
inside && /^      end$/ { inside = 0 }
END { if (n_def != 1 || n_lock != 1 || n_unlock != 1 || n_free != 1 || n_try != 1) { print "turns: matched " n_def+0 n_lock+0 n_unlock+0 n_free+0 n_try+0 ", not one each" > "/dev/stderr"; exit 3 } }
'
    # turns_copy DIR UNLOCKED: the probe on a prelude with the steps, and without the lock when UNLOCKED is 1.
    turns_copy() {
      mkdir -p "$WORK/$1/iyi"
      cp -R "$REPO/src/iyi/." "$WORK/$1/iyi/"
      awk -v unlocked="$2" "$STEPS" "$REPO/src/iyi/prelude.iyi" > "$WORK/$1/iyi/prelude.iyi" || { status=1; return 1; }
      IYI_PATH="$WORK/$1${PSEP}$REPO/src" "$IYI" build -o "$WORK/$1/turns.exe" "$WORK/turns.iyi" > "$WORK/$1/build.log" 2>&1 && return 0
      echo "  the probe on the copy $1 did not build"
      sed -n '1,12p' "$WORK/$1/build.log"
      status=1
      return 1
    }
    if turns_copy turns 0; then
      if "$WORK/turns/turns.exe" > "$WORK/turns/out" 2>&1 && grep -q "both have an arena" "$WORK/turns/out"; then
        echo "  two threads in the worst order both have an arena"
      else
        echo "  two threads in the worst order:"
        sed -n '1,4p' "$WORK/turns/out"
        status=1
      fi
    fi
    if turns_copy turns-unlocked 1; then
      if "$WORK/turns-unlocked/turns.exe" > "$WORK/turns-unlocked/out" 2>&1; then
        echo "  without the lock the probe still passed, so it does not test this"
        status=1
      elif ! grep -q "iyi: out of memory (an arena of 16777216 bytes, error 487)" "$WORK/turns-unlocked/out"; then
        echo "  without the lock the probe failed some other way:"
        sed -n '1,4p' "$WORK/turns-unlocked/out"
        status=1
      else
        echo "  failure proof: without the lock the two take each other's range 64 times running"
      fi
    fi

    # 2a'++. A page the sweep handed back is not charged. Windows charges a
    # page for being committed, and a cold run was decommitted and committed
    # again in one call, so an arena was charged for the most it ever held
    # until it was empty (iyilang/iyi#390). A cold run is left decommitted
    # now (`IyiHeap.release_cold`), but for the pages the chunk below it
    # reaches into, and taking it up again commits it (`IyiHeap.take_run`).
    #
    # One program: three classes whose chunks do not divide a page, sixteen
    # megabytes each with a survivor every 128 KB, dropped, collected and
    # trimmed three times over, the pages of one round handed out in the
    # next, and every survivor read back. Then it counts, by `VirtualQuery`,
    # how much of the cold pages is still charged. And it takes a run up as
    # a sweep in flight would have it cut, under a chunk that reaches past
    # the cut, and asks for that chunk's tail.
    #
    # Four copies of the prelude have to fail it: the run committed again
    # whole, over the bar; the pages the chunk below reaches into left out,
    # and a run taken up without a commit, a memory fault each; and the
    # commit stopped at the run's end, the tail missing.
    echo
    echo "== A page handed back is not charged, and comes back committed =="
    cat > "$WORK/cold.iyi" <<'EOF'
@[Unsafe("reads the collector's arenas through raw pointers and VirtualQuery, and takes a cold run as a sweep in flight would leave it")]
module cold
import std/gc::{GC}

PAGE = IyiHeap::PAGE

# Committed bytes in [low, high), by VirtualQuery.
def committed(info : Pointer(UInt64), low : UInt64, high : UInt64) : UInt64
  total = 0_u64
  address = low
  while address < high
    LibC.VirtualQuery(Pointer(Void).new(address), info.as(Void*), 48_u64)
    stop = info[0] + info[3]
    stop = high if stop > high
    total = total + (stop - address) if info[4] & 0xFFFFFFFF_u64 == 0x1000_u64
    address = stop
  end
  total
end

def write(block : Pointer(UInt64), words : Int32) : Nil
  i = 0
  while i < words
    block[i] = block.address ^ i.to_u64
    i += 1
  end
end

def whole(block : Pointer(UInt64), words : Int32, where : String) : Nil
  i = 0
  while i < words
    raise "cold: #{where}: word #{i} of a #{words * 8}-byte block does not read as written" if block[i] != block.address ^ i.to_u64
    i += 1
  end
end

# `count` blocks written end to end, one in `every` kept.
def fill(count : Int32, words : Int32, every : Int32, kept : Array(Pointer(UInt64))) : Nil
  i = 0
  while i < count
    block = GC.malloc(words * 8).as(Pointer(UInt64))
    write(block, words)
    kept << block if i % every == 0
    i += 1
  end
end

def rest : Nil
  3.times { IyiMark.collect; IyiMark.sweep }
  raise "cold: the idle trim was refused" unless IyiMark.trim_idle
end

# A run taken while a sweep is on the word above it ends at that word, and
# its last chunk's tail is on a page that stays cold: that page has to be
# committed with it. The run goes back as it was found.
def cut(info : Pointer(UInt64), words : Int32) : Bool
  arena = IyiHeap.class_first(IyiHeap.class_index((words * 8).to_u64))
  while arena != 0_u64
    word = 64_u64
    while word < 4032_u64
      bound = arena + (word - 1_u64) * PAGE
      if IyiHeap.page_cold?(arena, bound - PAGE) && IyiHeap.page_cold?(arena, bound) && IyiHeap.page_cold?(arena, bound + PAGE)
        sweeping = IyiHeap.read64(arena + IyiHeap::OFF_SWEEPING)
        cursor = IyiHeap.read64(arena + IyiHeap::OFF_SWEEP_CURSOR)
        IyiHeap.write64(arena + IyiHeap::OFF_SWEEPING, IyiMark.epoch)
        IyiHeap.write64(arena + IyiHeap::OFF_SWEEP_CURSOR, arena + word * PAGE)
        low = 0_u64
        high = 1_u64
        tail = 0_u64
        # The runs below the word, the lowest first, until the one it cuts.
        while high != 0_u64 && tail == 0_u64
          run = IyiHeap.take_run(arena, false, 0_u64)
          low = run[0]
          high = run[1]
          first = IyiHeap.arena_first(arena)
          chunk = IyiHeap.arena_chunk(arena)
          ends = high == 0_u64 ? 0_u64 : first + (high - first + chunk - 1_u64) // chunk * chunk
          tail = ends - high if high != 0_u64 && ends > high && IyiHeap.page_cold?(arena, high)
          if tail != 0_u64 && committed(info, high, high + tail) != tail
            raise "cold: a run cut at a sweep's word was taken without its last chunk's tail"
          end
        end
        IyiHeap.write64(arena + IyiHeap::OFF_SWEEPING, sweeping)
        IyiHeap.write64(arena + IyiHeap::OFF_SWEEP_CURSOR, cursor)
        return true if tail != 0_u64
      end
      word += 64_u64
    end
    arena = IyiHeap.class_next(arena)
  end
  false
end

IyiMark.auto = false
info = Pointer(UInt64).malloc(6_u64)
# A chunk of 48 bytes, one of 1,280 and one longer than a page: none a
# divisor of a page, so runs begin under a chunk from the page before.
SIZES = [6, 150, 875]
kept = [[] of Pointer(UInt64), [] of Pointer(UInt64), [] of Pointer(UInt64)]
round = 0
while round < 3
  # Sixteen megabytes a class, a survivor every 128 KB, so no arena is
  # empty; the next round is handed the pages this one gives back.
  SIZES.each_with_index { |words, i| fill(16777216 // (words * 8), words, 131072 // (words * 8), kept[i]) }
  SIZES.each_with_index { |words, i| kept[i].each { |block| whole(block, words, "round #{round}, before the trim") } }
  rest
  SIZES.each_with_index { |words, i| kept[i].each { |block| whole(block, words, "round #{round}, after the trim") } }
  round += 1
end

pages = 0_u64
charged = 0_u64
IyiHeap.lock
arena = IyiHeap.first_arena
while arena != 0_u64
  page = arena
  while page < arena + IyiHeap::MAP
    if IyiHeap.page_idle?(arena, page) && IyiHeap.page_cold?(arena, page)
      pages += 1_u64
      charged += committed(info, page, page + PAGE)
    end
    page += PAGE
  end
  arena = IyiHeap.arena_next(arena)
end
IyiHeap.unlock
raise "cold: #{pages} cold pages, too few to say anything" if pages < 4096_u64
part = charged * 100_u64 // (pages * PAGE)
raise "cold: #{part}% of #{pages} cold pages are still charged, over the 25% bar" if part >= 25_u64
puts "cold: #{pages} pages handed back, #{part}% of them still charged"
raise "cold: no run was cut under a chunk, so the cut was never at stake" unless cut(info, SIZES[2])
puts "cold and done"
EOF
    if ! "$IYI" build --release -o "$WORK/cold.exe" "$WORK/cold.iyi" > "$WORK/cold.log" 2>&1; then
      echo "  the cold-page probe did not build"
      tail -5 "$WORK/cold.log"
      status=1
    elif ! "$WORK/cold.exe" > "$WORK/cold.out" 2>&1 || ! grep -q "cold and done" "$WORK/cold.out"; then
      echo "  the cold-page probe failed:"
      sed -n '1,4p' "$WORK/cold.out"
      status=1
    else
      sed -n 's/^cold: /  &/p' "$WORK/cold.out" | tr -d '\r'
      prelude_broken cold "a run committed again whole is still charged" cold-whole "over the 25% bar" \
        '{ sub(/commit\(low, stop < low \+ length \? stop : low \+ length\) if stop > low/, "commit(low, low + length)"); print }'
      prelude_broken cold "a run without the pages the chunk below reaches into" cold-reach "memory fault" \
        '!/commit\(low, stop < low \+ length \? stop : low \+ length\) if stop > low/'
      prelude_broken cold "a run taken up without a commit" cold-taken "memory fault" \
        '!/commit\(low, chunk_end\(arena, high\)\) unless warm/'
      prelude_broken cold "a run committed to its end and not its last chunk's" cold-tail "without its last chunk's tail" \
        '{ sub(/commit\(low, chunk_end\(arena, high\)\) unless warm/, "commit(low, high) unless warm"); print }'
    fi

    # 2a''. A program past its job's memory limit ends. A failed arena
    # commit was retried whatever its error, and the reservation before it
    # still succeeds once the commit charge is spent: under a 300 MB job
    # limit, a program filling arenas spun at 100% CPU and never ended. It
    # says "iyi: out of memory" and exits 1 now; only ERROR_INVALID_ADDRESS,
    # another thread taking the freed range first, is retried. Python makes
    # the job and starts the program suspended in it, so nothing is
    # allocated before the limit holds, and kills it after 60 seconds.
    echo
    echo "== A program past its job's memory limit ends =="
    JOBPY=""
    for candidate in python3 python; do
      if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import sys' >/dev/null 2>&1; then
        JOBPY="$candidate"
        break
      fi
    done
    cat > "$WORK/job.py" <<'PY'
import ctypes, subprocess, sys
from ctypes import wintypes
k32 = ctypes.WinDLL("kernel32", use_last_error=True)
ntdll = ctypes.WinDLL("ntdll")
k32.CreateJobObjectW.restype = wintypes.HANDLE
k32.AssignProcessToJobObject.argtypes = [wintypes.HANDLE, wintypes.HANDLE]
ntdll.NtResumeProcess.argtypes = [wintypes.HANDLE]
class BASIC(ctypes.Structure):
    _fields_ = [("user", ctypes.c_int64), ("job_user", ctypes.c_int64), ("flags", wintypes.DWORD),
                ("ws_min", ctypes.c_size_t), ("ws_max", ctypes.c_size_t), ("processes", wintypes.DWORD),
                ("affinity", ctypes.c_size_t), ("priority", wintypes.DWORD), ("scheduling", wintypes.DWORD)]
class EXTENDED(ctypes.Structure):
    _fields_ = [("basic", BASIC), ("io", ctypes.c_uint64 * 6), ("process_memory", ctypes.c_size_t),
                ("job_memory", ctypes.c_size_t), ("peak_process", ctypes.c_size_t), ("peak_job", ctypes.c_size_t)]
job = k32.CreateJobObjectW(None, None)
info = EXTENDED()
# JOB_OBJECT_LIMIT_PROCESS_MEMORY | JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
info.basic.flags = 0x100 | 0x2000
info.process_memory = int(sys.argv[1]) << 20
k32.SetInformationJobObject(job, 9, ctypes.byref(info), ctypes.sizeof(info))
child = subprocess.Popen(sys.argv[2:], stdout=subprocess.PIPE, stderr=subprocess.PIPE, creationflags=0x4)
k32.AssignProcessToJobObject(job, int(child._handle))
ntdll.NtResumeProcess(int(child._handle))
try:
    out, err = child.communicate(timeout=60)
    print(f"exit {child.returncode}")
except subprocess.TimeoutExpired:
    child.kill()
    out, err = child.communicate()
    print("TIMEOUT")
print("stdout: " + out.decode("utf-8", "replace").replace("\r", "").replace("\n", "|"))
print("stderr: " + err.decode("utf-8", "replace").replace("\r", "").replace("\n", "|"))
PY
    cat > "$WORK/filler.iyi" <<'EOF'
module filler

puts "filling"
keep = [] of Array(Int32)
while true
  keep << Array(Int32).new(64) { |k| k }
end
EOF
    if [ -z "$JOBPY" ]; then
      echo "  no python to make a job with, so the limit is unmeasured"
    elif ! "$IYI" build -o "$WORK/filler.exe" "$WORK/filler.iyi" > "$WORK/filler.log" 2>&1; then
      echo "  the filling probe did not build"
      tail -5 "$WORK/filler.log"
      status=1
    else
      "$JOBPY" "$WORK/job.py" 300 "$(cygpath -w "$WORK/filler.exe")" > "$WORK/filler.out" 2>&1 || true
      if grep -qx "exit 1" "$WORK/filler.out" && grep -q "iyi: out of memory" "$WORK/filler.out"; then
        echo "  filling arenas past a 300 MB job limit exits 1 with 'iyi: out of memory'"
      else
        echo "  filling arenas past a 300 MB job limit did not end with 'iyi: out of memory':"
        sed -n '1,3p' "$WORK/filler.out"
        status=1
      fi
    fi

    # 2a'''. A small program fits a small job. An arena was committed whole,
    # 16 MiB of charge from its first object, one per size class per
    # thread: eight threads keeping thirty strings each, one per class,
    # committed 995 MB with a few kilobytes live, and under a 200 MB job
    # limit died "iyi: out of memory". An arena is committed as it is
    # carved now, its tables and a slab at a time; the program finishes
    # under the same limit.
    echo
    echo "== A small program fits a 200 MB job =="
    cat > "$WORK/classes.iyi" <<'EOF'
module classes

threads = [] of IyiThread
8.times do
  threads << IyiThread.start do
    keep = [] of String
    30.times { |i| keep << "x" * (8 + i * 24) }
    nil
  end
end
threads.each(&.join)
puts "eight threads, thirty classes each"
EOF
    if [ -z "$JOBPY" ]; then
      echo "  no python to make a job with, so the limit is unmeasured"
    elif ! "$IYI" build -o "$WORK/classes.exe" "$WORK/classes.iyi" > "$WORK/classes.log" 2>&1; then
      echo "  the size-class probe did not build"
      tail -5 "$WORK/classes.log"
      status=1
    else
      "$JOBPY" "$WORK/job.py" 200 "$(cygpath -w "$WORK/classes.exe")" > "$WORK/classes.out" 2>&1 || true
      if grep -qx "exit 0" "$WORK/classes.out" && grep -q "eight threads, thirty classes each" "$WORK/classes.out"; then
        echo "  eight threads in thirty size classes each finish under a 200 MB job limit"
      else
        echo "  eight threads in thirty size classes each did not finish under a 200 MB job limit:"
        sed -n '1,3p' "$WORK/classes.out"
        status=1
      fi
    fi

    # 2b. What a short sleep costs. Windows rounds a millisecond timeout
    # up to the system timer tick, so the poller's own wait woke 15.6 ms
    # after a `sleep 1` and a hundred of them took 1,577 ms; with the
    # deadline on a high-resolution waitable timer the same hundred take
    # 156 ms. The bar is 800 ms — far under the tick-rounded floor and
    # five times over the measurement, so a loaded runner still passes.
    # It can only fail short: another process on the machine may have
    # raised the global timer resolution, and then even a poller without
    # the timer would come in under the bar.
    echo
    echo "== A hundred one-millisecond sleeps =="
    cat > "$WORK/naps.iyi" <<'EOF'
module naps

start = __iyi_monotonic_ns
100.times { sleep(1) }
puts "took " + ((__iyi_monotonic_ns - start) // 1000000_i64).to_s + " ms"
EOF
    if ! "$IYI" build -o "$WORK/naps.exe" "$WORK/naps.iyi" > "$WORK/naps.log" 2>&1; then
      echo "  the sleep probe did not build"
      tail -5 "$WORK/naps.log"
      status=1
    else
      "$WORK/naps.exe" > "$WORK/naps.out" 2>&1 || true
      took="$(sed -n 's/^took \([0-9]*\) ms$/\1/p' "$WORK/naps.out")"
      if [ -n "$took" ] && [ "$took" -lt 800 ]; then
        echo "  a hundred one-millisecond sleeps took ${took} ms"
      else
        echo "  a hundred one-millisecond sleeps did not come in under 800 ms:"
        sed -n '1,3p' "$WORK/naps.out"
        status=1
      fi
    fi

    # 2c. The other half of that wait: a completion arriving while the
    # deadline is armed. The poller waits on the port *and* the timer,
    # because a high-resolution timer takes no completion routine to
    # wake an alertable port wait with. A fiber parks on a read with no
    # data, another writes fifty milliseconds later, and a third holds a
    # one-second deadline open. Measured: 52 ms with the port in the
    # wait, 150 with it taken out — the read then waits for whichever
    # deadline comes next, which is the shape of the bug this would be.
    echo
    echo "== A completion under an armed deadline =="
    cat > "$WORK/late.iyi" <<'EOF'
module late

import std/socket::{IyiSocket}

server = IyiSocket.listen(0)
port = server.local_port

group do |g|
  g.spawn do
    sleep(1000)
  end

  g.spawn do
    conn = server.accept.or_panic
    start = __iyi_monotonic_ns
    conn.read(1024).or_panic
    puts "read after " + ((__iyi_monotonic_ns - start) // 1000000_i64).to_s + " ms"
    conn.close
  end

  g.spawn do
    client = IyiSocket.connect("127.0.0.1", port).or_panic
    sleep(50)
    client.write("late\n")
    sleep(100)
    client.close
  end
end

server.close
EOF
    if ! "$IYI" build -o "$WORK/late.exe" "$WORK/late.iyi" > "$WORK/late.log" 2>&1; then
      echo "  the completion probe did not build"
      tail -5 "$WORK/late.log"
      status=1
    else
      "$WORK/late.exe" > "$WORK/late.out" 2>&1 || true
      after="$(sed -n 's/^read after \([0-9]*\) ms$/\1/p' "$WORK/late.out")"
      if [ -n "$after" ] && [ "$after" -lt 100 ]; then
        echo "  the read came back after ${after} ms, not at the next deadline"
      else
        echo "  the read did not come back before the next deadline:"
        sed -n '1,3p' "$WORK/late.out"
        status=1
      fi
    fi

    # 2d. The two variables a Windows shell does not set. `PWD` is a
    # POSIX shell's bookkeeping — cmd and PowerShell keep none — and
    # `expand` read it for the base of a relative path, so measured from
    # cmd every such call panicked with "no base given and PWD is not
    # set". `TEMP` and `TMP` are usually there, and when they are not
    # the last resort was the literal `C:\Windows\Temp`, which a
    # standard user may not write to. Both answers come from the
    # platform now: the process's own directory, and `GetTempPathW`.
    echo
    echo "== Without the variables a POSIX shell sets =="
    cat > "$WORK/bare.iyi" <<'EOF'
module bare

import std/dir::{Dir}
import std/file::{File}
import std/path::{Path}

puts "expanded " + Path["relative.txt"].expand.to_s
scratch = Dir.tempdir + "\\iyi_windows_exercise_scratch"
written = File.write(scratch, "scratch")
if written.is_a?(Error)
  puts "tempdir refused " + scratch + ": " + written.message
else
  puts "wrote under " + Dir.tempdir
  File.delete(scratch)
end
EOF
    if ! "$IYI" build -o "$WORK/bare.exe" "$WORK/bare.iyi" > "$WORK/bare.log" 2>&1; then
      echo "  the bare-environment probe did not build"
      tail -5 "$WORK/bare.log"
      status=1
    else
      ( cd "$WORK" && env -u PWD -u TMPDIR -u TEMP -u TMP "$WORK/bare.exe" ) \
        > "$WORK/bare.out" 2>&1 || true
      if grep -q "^expanded .*relative.txt$" "$WORK/bare.out" &&
         grep -q "^wrote under " "$WORK/bare.out"; then
        sed -n 's/^/  /p' "$WORK/bare.out"
      else
        echo "  a program without PWD, TEMP and TMP did not get platform answers:"
        sed -n '1,4p' "$WORK/bare.out"
        status=1
      fi
    fi

    # 2e. What an ended `iyi run` leaves behind. On POSIX the runner
    # traps SIGTERM and passes it on; Windows delivers nothing to trap
    # and TerminateProcess runs no code in the runner at all. Measured
    # before the job object: ending the runner left the program alive
    # and its port LISTENING, and the next build of the same program
    # failed to link, because the orphan holds its own exe open. The
    # runner puts the program in a job with
    # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE now, so the kernel ends it.
    #
    # MSYS2's `kill -9` cannot be used here: its runtime walks process
    # trees (exit_process_tree) and signals descendants itself, which
    # made the job object check vacuous, and in CI runs 40598101650
    # (exit 2304 = SIGKILL * 256) and 40283017680 (exit 3840 =
    # SIGTERM * 256) terminated the step's top-level shell. The gate
    # targets the runner's native Windows PID directly with taskkill
    # without /T, ending only the runner. A failure proof starts the
    # same program under cmd.exe and ends cmd.exe alone to prove that
    # without a job object the port remains listening.
    echo
    echo "== A killed runner takes its program with it =="
    cat > "$WORK/holds.iyi" <<'EOF'
module holds

import std/socket::{IyiSocket}

server = IyiSocket.listen(0)
puts "listening on " + server.local_port.to_s
slept = 0
while slept < 600
  sleep(100)
  slept = slept + 1
end
server.close
EOF
    "$IYI" run "$WORK/holds.iyi" > "$WORK/holds.out" 2>&1 &
    runner=$!
    held=""
    for _ in $(seq 1 90); do
      held="$(sed -n 's/^listening on \([0-9]*\)$/\1/p' "$WORK/holds.out")"
      [ -n "$held" ] && break
      sleep 1
    done
    if [ -z "$held" ]; then
      echo "  the program never came up under the runner"
      sed -n '1,5p' "$WORK/holds.out"
      status=1
    else
      runner_winpid="$(cat "/proc/$runner/winpid" 2>/dev/null || true)"
      runner_image="$(cat "/proc/$runner/exename" 2>/dev/null || true)"
      [ -z "$runner_image" ] && runner_image="$(readlink "/proc/$runner/exe" 2>/dev/null || true)"
      runner_image_lower="$(echo "$runner_image" | tr '[:upper:]' '[:lower:]')"
      if [ -z "$runner_winpid" ]; then
        echo "  could not read Windows PID for runner from /proc/$runner/winpid"
        status=1
      elif ! case "$runner_image_lower" in *[/\\]iyi | *[/\\]iyi.exe | iyi | iyi.exe) true ;; *) false ;; esac; then
        echo "  the runner process was not iyi.exe: $runner_image"
        status=1
      else
        # Taskkill on the runner's native PID without /T ends only iyi.exe.
        # The child process ends if and only if the kernel closes the job.
        taskkill //F //PID "$runner_winpid" >/dev/null 2>&1 || true
        wait "$runner" 2>/dev/null || true
        sleep 3
        if netstat -ano | grep "LISTENING" | grep -q ":$held "; then
          echo "  the program outlived its runner and still holds port $held"
          status=1
        else
          echo "  the runner's own process (iyi.exe) was ended and port $held came back"
        fi
      fi
    fi

    # Failure proof: a parent without a job object leaves its program
    # behind when ended alone. Building holds.exe and starting it under
    # cmd.exe proves the positive test cannot pass by accident.
    if ! "$IYI" build -o "$WORK/holds.exe" "$WORK/holds.iyi" > "$WORK/holds_build.log" 2>&1; then
      echo "  failure proof: the holds probe did not build"
      tail -5 "$WORK/holds_build.log"
      status=1
    else
      cmd //c "$(cygpath -w "$WORK/holds.exe")" > "$WORK/bare.out" 2>&1 &
      parent=$!
      bare_port=""
      for _ in $(seq 1 90); do
        bare_port="$(sed -n 's/^listening on \([0-9]*\)$/\1/p' "$WORK/bare.out")"
        [ -n "$bare_port" ] && break
        sleep 1
      done
      if [ -z "$bare_port" ]; then
        echo "  failure proof: the program never came up under cmd.exe"
        sed -n '1,5p' "$WORK/bare.out"
        status=1
      else
        parent_winpid="$(cat "/proc/$parent/winpid" 2>/dev/null || true)"
        parent_image="$(cat "/proc/$parent/exename" 2>/dev/null || true)"
        [ -z "$parent_image" ] && parent_image="$(readlink "/proc/$parent/exe" 2>/dev/null || true)"
        parent_image_lower="$(echo "$parent_image" | tr '[:upper:]' '[:lower:]')"
        if [ -z "$parent_winpid" ]; then
          echo "  failure proof: could not read Windows PID for parent from /proc/$parent/winpid"
          status=1
        elif ! case "$parent_image_lower" in *[/\\]cmd | *[/\\]cmd.exe | cmd | cmd.exe) true ;; *) false ;; esac; then
          echo "  failure proof: the parent process was not cmd.exe: $parent_image"
          status=1
        else
          taskkill //F //PID "$parent_winpid" >/dev/null 2>&1 || true
          wait "$parent" 2>/dev/null || true
          sleep 3
          if ! netstat -ano | grep "LISTENING" | grep -q ":$bare_port "; then
            echo "  failure proof: program port $bare_port did not stay open after parent cmd.exe ended"
            status=1
          else
            echo "  failure proof: a parent with no job, ended the same way, leaves its program on port $bare_port"
            orphan_pid="$(netstat -ano | grep "LISTENING" | grep ":$bare_port " | awk '{print $NF}' | tr -d '\r' | sort -u | head -n 1)"
            if [ -n "$orphan_pid" ] && [ "$orphan_pid" -gt 0 ] 2>/dev/null; then
              orphan_name="$(powershell -NoProfile -Command "(Get-Process -Id $orphan_pid -ErrorAction SilentlyContinue).ProcessName" 2>/dev/null | tr -d '\r' || true)"
              if [ -z "$orphan_name" ]; then
                orphan_name="$(tasklist //FI "PID eq $orphan_pid" //FO CSV //NH 2>/dev/null | tr -d '\r' | cut -d',' -f1 | tr -d '"' || true)"
              fi
              orphan_lower="$(echo "$orphan_name" | tr '[:upper:]' '[:lower:]')"
              case "$orphan_lower" in
                holds | holds.exe | *[/\\]holds | *[/\\]holds.exe)
                  taskkill //F //PID "$orphan_pid" >/dev/null 2>&1 || true
                  sleep 3
                  if netstat -ano | grep "LISTENING" | grep -q ":$bare_port "; then
                    echo "  failure proof: orphan process $orphan_pid on port $bare_port did not exit"
                    status=1
                  fi
                  ;;
                *)
                  echo "  failure proof: orphan process $orphan_pid is not holds.exe: $orphan_name"
                  status=1
                  ;;
              esac
            else
              echo "  failure proof: could not determine orphan PID listening on port $bare_port"
              status=1
            fi
          fi
        fi
      fi
    fi

    # 2f. A DOS device that is not there does not exist. Windows answers
    # the attributes of every DOS device name with 0x20, whether the
    # device is there or not, and `File.exists?` said true for `COM9` and
    # `LPT7` on a machine with neither, where Python's `os.path.exists`
    # says False. Such a name is opened now: an absent device is not
    # found, and `NUL`, which opens, exists. No gate machine has a ninth
    # serial port or a seventh printer port.
    echo
    echo "== A DOS device that is not there does not exist =="
    printf 'module devices\n\nputs "COM9 " + File.exists?("COM9").to_s\nputs "LPT7 " + File.exists?("LPT7").to_s\nputs "NUL " + File.exists?("NUL").to_s\n' > "$WORK/devices.iyi"
    if ! "$IYI" build -o "$WORK/devices.exe" "$WORK/devices.iyi" > "$WORK/devices.log" 2>&1; then
      echo "  the device probe did not build"
      tail -5 "$WORK/devices.log"
      status=1
    else
      "$WORK/devices.exe" > "$WORK/devices.out" 2>&1 || true
      if [ "$(tr -d '\r' < "$WORK/devices.out" | tr '\n' '|')" = "COM9 false|LPT7 false|NUL true|" ]; then
        echo "  COM9 and LPT7 do not exist, NUL does"
      else
        echo "  the device names answered otherwise:"
        sed -n '1,4p' "$WORK/devices.out"
        status=1
      fi
    fi

    # 2g. Where the runtime's fatal sentences go: standard error, as a
    # panic's do. They were `__iyi_write(1, ...)`, and are
    # `__iyi_write(2, ...)` now: `prog > out` past a memory limit left "iyi:
    # out of memory" in `out` among the program's own lines, and standard
    # error empty. Both ways a program runs out under the 300 MB job of
    # 2a'': a mapping larger than the limit, and arenas filled to it.
    echo
    echo "== The runtime's fatal sentences go to standard error =="
    printf 'module bigmap\n\nputs "mapping"\nbig = Array(UInt8).new(400_000_000, 1_u8)\nputs big.size\n' > "$WORK/bigmap.iyi"
    if [ -z "$JOBPY" ]; then
      echo "  no python to make a job with, so the streams are unmeasured"
    elif ! "$IYI" build -o "$WORK/bigmap.exe" "$WORK/bigmap.iyi" > "$WORK/bigmap.log" 2>&1; then
      echo "  the mapping probe did not build"
      tail -5 "$WORK/bigmap.log"
      status=1
    else
      for probe in bigmap filler; do
        "$JOBPY" "$WORK/job.py" 300 "$(cygpath -w "$WORK/$probe.exe")" > "$WORK/$probe.streams" 2>&1 || true
        # And which call it was, for how much, with Windows' own number: 1455 is the commit limit.
        said='a commit of [0-9]+'
        [ "$probe" = bigmap ] && said='a mapping of 4[0-9]{8}'
        if grep -qx "exit 1" "$WORK/$probe.streams" && grep -Eqx "stderr: iyi: out of memory \($said bytes, error 1455\)\|" "$WORK/$probe.streams" &&
           ! grep -q "^stdout: .*out of memory" "$WORK/$probe.streams"; then
          echo "  $probe: $(sed -n 's/^stderr: \(.*\)|$/\1/p' "$WORK/$probe.streams") on standard error, and none of it on standard output"
        else
          echo "  $probe: the sentence is not on standard error alone:"
          sed -n '1,3p' "$WORK/$probe.streams"
          status=1
        fi
      done
      # words_broken LABEL DIR LINE: the mapping probe against a copy of the prelude without LINE still ends with status 1 and
      # the first words, and no longer says what was refused, so the match above holds the size and the number.
      words_broken() {
        mkdir -p "$WORK/$2/iyi"
        cp -R "$REPO/src/iyi/." "$WORK/$2/iyi/"
        awk -v line="$3" '$0 == line { found++; next } { print } END { exit found != 1 }' "$REPO/src/iyi/prelude.iyi" > "$WORK/$2/iyi/prelude.iyi" || {
          echo "  $1: the line to take out is not there once"; status=1; return; }
        if ! IYI_PATH="$WORK/$2${PSEP}$REPO/src" "$IYI" build -o "$WORK/$2/bigmap.exe" "$WORK/bigmap.iyi" > "$WORK/$2/build.log" 2>&1; then
          echo "  $1: the patched prelude did not build"
          sed -n '1,12p' "$WORK/$2/build.log"
          status=1; return
        fi
        "$JOBPY" "$WORK/job.py" 300 "$(cygpath -w "$WORK/$2/bigmap.exe")" > "$WORK/$2/streams" 2>&1 || true
        if grep -qx "exit 1" "$WORK/$2/streams" && grep -q "^stderr: iyi: out of memory (a mapping of " "$WORK/$2/streams" &&
           ! grep -Eq "a mapping of 4[0-9]{8} bytes, error 1455\)" "$WORK/$2/streams"; then
          echo "  failure proof: $1"
        else
          echo "  $1: not told from the whole sentence:"
          sed -n '1,3p' "$WORK/$2/streams"
          status=1
        fi
      }
      words_broken "the sentence leaves out the bytes asked for" words-size '          put = put_number(put, size)'
      words_broken "the sentence leaves out Windows' error number" words-error '          put = put_number(put, error.to_i64.to_u64)'
    fi

    # 2h. A stopped thread whose context Windows refuses for a moment.
    # `GetThreadContext` failed on a live, suspended thread with
    # ERROR_GEN_FAILURE and answered within ten more tries (issue #397, a
    # program drawing with Direct2D on Windows 11). The refusal was taken
    # for a stack pointer of 0, and the collector died of a memory fault.
    # Nothing known makes Windows refuse on demand, so a copy of the runtime
    # refuses each stop 103 times: past the 100 tries that yield, into the
    # ones that wait. A copy that answers the refusal with 0 again must die,
    # and one refused for good, its thousand waits cut to ten, must say so.
    echo
    echo "== A stopped thread's refused context is asked again =="
    cat > "$WORK/refused.iyi" <<'EOF'
module refused

class Held
  @@phase = Atomic(UInt64).new(0_u64)

  def self.phase : UInt64
    @@phase.get
  end

  def self.phase_at(value : UInt64) : Nil
    @@phase.set(value)
  end
end

class Node
  getter value : Int64
  getter rest : Node?

  def initialize(@value : Int64, @rest : Node?)
  end
end

def list(value : Int64) : Node?
  head = nil.as(Node?)
  1000.times { head = Node.new(value, head) }
  head
end

# The list only this thread's stack names, summed after the collections.
def hold : Nil
  head = list(7_i64)
  Held.phase_at(1_u64)
  while Held.phase == 1_u64
    sleep(1)
  end
  sum = 0_i64
  while head.is_a?(Node)
    sum = sum + head.value
    head = head.rest
  end
  puts "the list sums to #{sum}"
end

thread = IyiThread.start { hold }
while Held.phase != 1_u64
  sleep(1)
end
3.times do
  IyiMark.collect
  list(9_i64)
end
puts "refused #{IyiRoots.refused_most} times"
Held.phase_at(2_u64)
thread.join
EOF
    for refusal in again:103 zero:103 forever:1000000; do
      mode="${refusal%:*}"
      mkdir -p "$WORK/refused-$mode/iyi"
      cp -R "$REPO/src/iyi/." "$WORK/refused-$mode/iyi/"
      if ! awk -v mode="$mode" -v refusals="${refusal#*:}" '
        /def self\.capture_thread_registers\(/ {
          print "        @@refused = 0_u64"
          print "        @@refused_most = 0_u64"
          print "        def self.refused_most : UInt64"
          print "          @@refused_most"
          print "        end"
          print "        def self.refusing_context(thread : Void*, context : Void*) : Int32"
          print "          if @@refused < " refusals "_u64"
          print "            @@refused = @@refused + 1_u64"
          print "            @@refused_most = @@refused if @@refused > @@refused_most"
          print "            return 0_i32"
          print "          end"
          print "          @@refused = 0_u64"
          print "          LibC.GetThreadContext(thread, context)"
          print "        end"
        }
        /^          while LibC\.GetThreadContext\(thread_handle, ctx_ptr\) == 0$/ {
          sub(/LibC\.GetThreadContext/, "refusing_context"); print; asked++
          if (mode == "zero") print "            return 0_u64"
          next
        }
        /^            elsif tries == 1100 / { if (mode == "forever") sub(/1100/, "110"); bound++ }
        { print }
        END { if (asked != 1 || bound != 1) exit 3 }' \
        "$REPO/src/iyi/prelude.iyi" > "$WORK/refused-$mode/iyi/prelude.iyi"; then
        echo "  $mode: the lines this step patches are not in capture_thread_registers any more"
        status=1
        continue
      fi
      if ! IYI_PATH="$WORK/refused-$mode${PSEP}$REPO/src" "$IYI" build -o "$WORK/refused-$mode.exe" \
           "$WORK/refused.iyi" > "$WORK/refused-$mode.log" 2>&1; then
        echo "  $mode: the refusing runtime did not build"
        tail -5 "$WORK/refused-$mode.log"
        status=1
        continue
      fi
      code=0
      timeout 60 "$WORK/refused-$mode.exe" > "$WORK/refused-$mode.out" 2>&1 || code=$?
      said="$(tr -d '\r' < "$WORK/refused-$mode.out" | tr '\n' '|')"
      case "$mode:$code:$said" in
        "again:0:refused 103 times|the list sums to 7000|")
          echo "  refused 103 times a stop, and the thread's list outlived three collections" ;;
        "zero:1:iyi: the program died of a memory fault."*)
          echo "  failure proof: a refusal answered with a stack pointer of 0 dies of a memory fault" ;;
        "forever:1:iyi: a stopped thread's registers could not be read|")
          echo "  refused for good, the program says so and exits 1" ;;
        *)
          echo "  $mode: exit $code, and it said: ${said:0:200}"
          status=1 ;;
      esac
    done
    ;;
esac

# 2b. Standard input in a build with no collector of iyi's own, `-Dgc_none`
# or `-Dgc_boehm`. Windows reads a pipe or a console on a thread of its own
# (`IyiStdinReader`), whose page came from the owned collector's
# `__iyi_mmap`, so on 0.20.0 such a program did not build: "undefined method
# '__iyi_mmap' for IyiStdinReader.class". Cross-compiled, so every host
# holds it, and run with a line piped in where the host is Windows; a copy
# whose reader asks `__iyi_mmap` again is refused the same way.
echo
echo "== Standard input with no collector of iyi's own =="
printf 'module stdin_line\n\nline = STDIN.gets(chomp: true)\nputs "read #{line}"\n' > "$WORK/stdin_line.iyi"
for gc in gc_none gc_boehm; do
  if "$IYI" build "-D$gc" --cross-compile --target x86_64-windows-msvc "$WORK/stdin_line.iyi" \
       -o "$WORK/stdin-$gc.obj" > "$WORK/stdin-$gc.log" 2>&1; then
    echo "  -D$gc: a program reading standard input cross-compiles"
  else
    echo "  -D$gc: a program reading standard input did not cross-compile:"
    grep -m1 'Error' "$WORK/stdin-$gc.log" || tail -3 "$WORK/stdin-$gc.log"
    status=1
  fi
done
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    if ! "$IYI" build -Dgc_none "$WORK/stdin_line.iyi" -o "$WORK/stdin-none.exe" > "$WORK/stdin-none.log" 2>&1; then
      echo "  -Dgc_none: the program did not build:"; tail -3 "$WORK/stdin-none.log"; status=1
    elif [ "$(printf 'a line\n' | "$WORK/stdin-none.exe" 2>&1)" = "read a line" ]; then
      echo "  -Dgc_none: a line piped in is read through the reader thread"
    else
      echo "  -Dgc_none: a line piped in was not read: $(printf 'a line\n' | "$WORK/stdin-none.exe" 2>&1 | head -3)"; status=1
    fi ;;
esac
mkdir -p "$WORK/stdinmmap/iyi"
cp -R "$REPO/src/iyi/." "$WORK/stdinmmap/iyi/"
if ! awk '/^          page = LibC\.VirtualAlloc\(nil, PAGE, 0x3000_i32, 4_i32\)\.address$/ { print "          page = __iyi_mmap(PAGE).address"; found = 1; next }
     { print } END { if (!found) exit 3 }' "$REPO/src/iyi/concurrency.iyi" > "$WORK/stdinmmap/iyi/concurrency.iyi"; then
  echo "  the reader's page this proof puts back is not in concurrency.iyi any more"; status=1
elif IYI_PATH="$WORK/stdinmmap${PSEP}$REPO/src" "$IYI" build -Dgc_none --cross-compile --target x86_64-windows-msvc \
       "$WORK/stdin_line.iyi" -o "$WORK/stdinmmap.obj" > "$WORK/stdinmmap.log" 2>&1; then
  echo "  a reader whose page is __iyi_mmap's still cross-compiled, so the check proves nothing"; status=1
elif grep -q "undefined method '__iyi_mmap' for IyiStdinReader.class" "$WORK/stdinmmap.log"; then
  echo "  a reader whose page is __iyi_mmap's is refused: \"undefined method '__iyi_mmap' for IyiStdinReader.class\""
else
  echo "  a reader whose page is __iyi_mmap's failed some other way:"; grep -m1 'Error' "$WORK/stdinmmap.log" || tail -3 "$WORK/stdinmmap.log"; status=1
fi

# 3. Proving Checks Can Fail (Patched copy trick)
echo
echo "== Proving Checks Can Fail =="

# $5, when given, is the runtime file the script patches; the prelude
# otherwise.
prove_fails_host() {
  local label="$1"
  local dir="$2"
  local phrase="$3"
  local script="$4"
  local file="${5:-prelude.iyi}"

  mkdir -p "$WORK/$dir/iyi"
  cp -R "$REPO/src/iyi/." "$WORK/$dir/iyi/"
  awk "$script" "$REPO/src/iyi/$file" > "$WORK/$dir/iyi/$file"
  if cmp -s "$REPO/src/iyi/$file" "$WORK/$dir/iyi/$file"; then
    echo "  $label: the patch changed nothing"
    status=1
    return
  fi
  if ! IYI_PATH="$WORK/$dir${PSEP}$REPO/src" "$IYI" build \
       -o "$WORK/$dir/program" "$REPO/bench/windows_exercise.iyi" \
       >"$WORK/$dir/build.log" 2>&1; then
    echo "  $label: the patched prelude did not build"
    sed -n '1,12p' "$WORK/$dir/build.log"
    status=1
    return
  fi
  set +e
  "$WORK/$dir/program" >"$WORK/$dir/out" 2>&1
  local exit_code=$?
  set -e
  if [ "$exit_code" -eq 0 ]; then
    echo "  $label: the exercise still passed, so it does not test this"
    status=1
    return
  fi
  if grep -q "$phrase" "$WORK/$dir/out"; then
    printf '  %s: exits %s at "%s"\n' "$label" "$exit_code" \
      "$(grep -m1 "$phrase" "$WORK/$dir/out" | sed 's/^iyi: panic: //')"
    return
  fi
  # A break can also be too severe to narrate. Since the prelude allocates its
  # own IO buffers from this heap, a sweep that reclaims globals or hands out
  # live chunks corrupts the machinery `puts` needs, and the program dies
  # before any check can report. That is the break being caught, not missed,
  # so it counts only under conditions that cannot be satisfied by a working
  # collector: the process failed, and it never reached the line that says it passed.
  if [ "$exit_code" -ne 0 ] && ! grep -q "windows exercise: every check passed" "$WORK/$dir/out"; then
    printf '  %s: dies (exit %s) before it can report, and never passes\n' \
      "$label" "$exit_code"
    return
  fi
  echo "  $label: failed, but not at the expected check"
  sed -n '$p' "$WORK/$dir/out"
  status=1
}

# Failure test 1: Break sweep reclamation
prove_fails_host "sweep failure check" nosweep "sweep: nothing reclaimed" \
  '{ if ($0 ~ /def self\.swept/) { print; print "  0_u64"; getline; next } print }'

# Failure test 2: Break global root preservation
prove_fails_host "global root check" noglobals "survival: global root" \
  '{ if ($0 ~ /each_global_root\(visit\)/) { print "  # removed"; next } print }'

# Failure test 3: Break register spill
prove_fails_host "register spill check" nospill "registers: hidden value not found in register spill" \
  '{ if ($0 ~ /def self\.spill_registers/) { print; print "  return"; getline; next } print }'

# Failure test 4: a stack back from the pool settled with a fresh stack's
# StackLimit, as every one was. Only Windows has the TEB word and the
# `__chkstk` that writes under it, so elsewhere the patch changes nothing
# the exercise can see.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    prove_fails_host "a pooled stack's StackLimit" stalelimit "fibers: a stack back from the pool lost" \
      '{ sub(/Pointer\(UInt64\)\.new\(saved \+ 8_u64\)\.value = Pointer\(UInt64\)\.new\(top - 16_u64\)\.value/, "Pointer(UInt64).new(saved + 8_u64).value = top - INITIAL_COMMIT"); print }' \
      concurrency.iyi ;;
  *) echo "  a pooled stack's StackLimit: Windows' TEB and its __chkstk, proved there" ;;
esac

echo
if [ "$status" -eq 0 ]; then
  echo "Windows collector verification: all checks passed and checks proven to fail."
else
  echo "Windows collector verification: failures detected."
fi
exit "$status"
