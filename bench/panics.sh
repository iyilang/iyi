#!/usr/bin/env bash
# Panics — SPEC.md III.1.4, made literal. Each step is one sentence the
# section now states in the present tense: a panic prints at the site of
# the bug - the message, then the program's file and line - and unwinds
# by registry, pending defers run innermost-first, a
# panicking task dies at its boundary while its group cancels the
# siblings, the boundary re-raises in the owner exactly once, a panic
# with no boundary above it exits 1 after its defers ran, `exit` ends
# with the status it is given after the calling task's defers, and
# `.or_panic` is a real panic. The no-panic path rides the same registry and is
# asserted unchanged, and on it a cleanup is the scope's own code: it reads
# a struct method's `self` live, keeps a variable's narrowing (the panic
# walk's `iyi_defer` proc reads it live too), and cannot leave its `defer`.
set -euo pipefail

IYI=${IYI:-./bin/iyi}
if [ "$(uname -s)" = Darwin ]; then
  export MACOSX_DEPLOYMENT_TARGET=${MACOSX_DEPLOYMENT_TARGET:-$(xcrun --show-sdk-version 2>/dev/null || echo 27.0)}
fi
work=$(mktemp -d /tmp/iyi-panics.XXXXXX)
trap 'rm -rf "$work"' EXIT

fail() { echo "panics FAIL: $1"; exit 1; }
step() { echo "panics ok   $1"; }

# The site a panic prints is the file the compiler was handed, in the
# platform's own form: `/tmp/iyi-panics.XXXX/task.iyi` here and
# `C:\Users\…\Temp\iyi-panics.XXXX\task.iyi` on Windows, where this
# directory is under `%TEMP%` and every separator is a backslash. So the
# assertion normalises the output's separators and names the work
# directory by its own unique tail rather than by the path bash spells it
# with — still a check that the site is *this* run's file and line.
site() { # file:line -> fails unless the output named it
  printf '%s' "$out" | tr '\\' '/' | grep -q "at .*$(basename "$work")/$1" ||
    fail "$2: $out"
}

run() { # file -> captures stdout+stderr, tolerates nonzero exit
  set +e
  out=$("$IYI" run "$1" 2>&1)
  code=$?
  set -e
}

# ── 1. a task panics: its defer runs, the boundary re-raises, the
#      sibling is cancelled, the process exits 1 in order ──────────────
cat > "$work/task.iyi" <<'EOF'
module task

pub def work : Int32
  defer puts "task defer ran"
  raise "boom" if true
  1
end

pub def run_all : Int32
  defer puts "outer defer ran"
  group do |g|
    g.spawn { work }
    g.spawn {
      s = sleep(5000)
      puts "sibling woke" if s.is_a?(Nil)
      2
    }
  end
  puts "after group"
  0
end

puts run_all
EOF
run "$work/task.iyi"
[ "$code" = 1 ] || fail "task panic exit was $code, wanted 1"
echo "$out" | grep -q "^iyi: panic: boom" || fail "task panic missing message: $out"
site "task.iyi:5" "task panic missing site"
echo "$out" | grep -q "task defer ran" || fail "task defer did not run: $out"
echo "$out" | grep -q "iyi: panic: a task panicked: boom" || fail "boundary re-raise missing: $out"
echo "$out" | grep -q "outer defer ran" || fail "outer defer did not run: $out"
step "a panicking task dies at its boundary, defers ran, sibling cancelled"

# ── 2. a panic with no boundary above it: main's defers run LIFO, then
#      exit 1 — cleanup that yesterday's panic skipped entirely ────────
cat > "$work/main.iyi" <<'EOF'
module main

pub def go : Int32
  defer puts "first defer"
  defer puts "second defer"
  raise "on main" if true
  0
end

puts go
EOF
run "$work/main.iyi"
[ "$code" = 1 ] || fail "main panic exit was $code, wanted 1"
echo "$out" | grep -q "^iyi: panic: on main" || fail "main panic missing message: $out"
site "main.iyi:6" "main panic missing site"
echo "$out" | grep -q "second defer" || fail "second defer did not run: $out"
echo "$out" | grep -q "first defer" || fail "first defer did not run: $out"
step "an unbounded panic exits 1 after its defers, innermost first"

# ── 2b. `exit` is the other ending: the status the program chose, after
#      the cleanups the calling task deferred, innermost first, and
#      nothing after it runs - not the rest of the function, not the line
#      that called it. No panic is printed, because nothing went wrong ──
cat > "$work/leave.iyi" <<'EOF'
module leave

pub def go : Int32
  defer puts "first defer"
  defer puts "second defer"
  puts "before exit"
  exit 3 if true
  puts "after exit"
  0
end

puts go
puts "caller went on"
EOF
run "$work/leave.iyi"
[ "$code" = 3 ] || fail "exit 3 exited $code: $out"
[ "$out" = "$(printf 'before exit\nsecond defer\nfirst defer')" ] || fail "exit did not end after its task's defers, innermost first: $out"
step "exit ends with its status after the task's defers, innermost first"

# ── 2c. `exit` from a task ends the process: that task's cleanups run,
#      the group's sibling does not get to print, and a plain `exit` is 0 ─
cat > "$work/leave_task.iyi" <<'EOF'
module leave_task

pub def run_all : Int32
  group do |g|
    g.spawn {
      defer puts "task defer"
      exit
      1
    }
    g.spawn {
      sleep(2000)
      puts "sibling finished"
      2
    }
  end
  puts "after group"
  0
end

puts run_all
EOF
run "$work/leave_task.iyi"
[ "$code" = 0 ] || fail "a bare exit from a task exited $code: $out"
[ "$out" = "task defer" ] || fail "exit from a task: wanted only its own defer, got: $out"
step "exit from a task ends the process, after that task's defers"

# ── 2d. what a stream set to `sync = false` still holds is written as the
#      program ends: at its last line, at `exit` and at a panic's exit
#      (`__iyi_flush_std`). Nothing wrote it, and standard output came
#      back empty all three ways while standard error's line arrived ────
cat > "$work/unsynced.iyi" <<'EOF'
module unsynced

STDOUT.sync = false
print "buffered-a "
puts "buffered-b"
STDERR.puts "unbuffered"
case Program.args[0]?
when "exit"
  exit 0
when "raise"
  raise "boom"
end
EOF
"$IYI" build -o "$work/unsynced" "$work/unsynced.iyi" > "$work/unsynced.build" 2>&1 ||
  fail "the unsynced program did not build: $(cat "$work/unsynced.build")"
for ending in end exit raise; do
  set +e
  said=$("$work/unsynced" "$ending" 2>/dev/null)
  set -e
  [ "$said" = "buffered-a buffered-b" ] || fail "at its $ending, standard output held '$said', not the buffered line"
done
step "a stream set to sync = false is written at the end, at exit and at a panic"

# ── 3. `.or_panic` is a real panic now: through the task boundary,
#      carrying the error's message ────────────────────────────────────
cat > "$work/orp.iyi" <<'EOF'
module orp

pub struct Boom
end

impl Error for Boom
  def message : String
    "or_panic fired"
  end
end

pub def risky(n : Int32) : Int32 | Boom
  return Boom.new if n > 0
  n
end

group do |g|
  g.spawn { risky(1).or_panic }
end
puts "unreached"
EOF
run "$work/orp.iyi"
[ "$code" = 1 ] || fail "or_panic exit was $code, wanted 1"
echo "$out" | grep -q "iyi: panic: or_panic fired" || fail "or_panic message missing:
$out"
echo "$out" | grep -q "a task panicked: or_panic fired" || fail "or_panic boundary missing:
$out"
! echo "$out" | grep -q "unreached" || fail "or_panic fell through"
step ".or_panic is a real panic, caught at the boundary"

# ── 4. reading a panicked task's value *catches* the panic: it arrives
#      as the `Panicked` error value, the group continues, the program
#      exits 0 — III.1.4's "catchable at task boundaries", literal ────
cat > "$work/value.iyi" <<'EOF'
module tval

pub def blows : Int32
  raise "task blew" if true
  1
end

caught = ""
group do |g|
  t = g.spawn { blows }
  v = t.value
  caught = v.is_a?(Panicked) ? "caught: " + v.message : "missed"
end
puts caught
puts "life goes on"
EOF
run "$work/value.iyi"
[ "$code" = 0 ] || fail "value exit was $code, wanted 0 (the panic was read):
$out"
echo "$out" | grep -q "caught: task blew" || fail "the panic did not arrive as a value:
$out"
echo "$out" | grep -q "life goes on" || fail "the program did not continue:
$out"
! echo "$out" | grep -q "a task panicked" || fail "an observed panic was re-raised anyway:
$out"
step "a read panic is a value; the process outlives the bug"

# ── 5. the panic crosses two boundaries: inner group's owner is a task
#      of the outer group, and each boundary adds its own report ───────
cat > "$work/nested.iyi" <<'EOF'
module nested

pub def inner_work : Int32
  raise "deep" if true
  1
end

pub def middle : Int32
  group do |g|
    g.spawn { inner_work }
  end
  0
end

group do |g|
  g.spawn { middle }
end
puts "unreached"
EOF
run "$work/nested.iyi"
[ "$code" = 1 ] || fail "nested exit was $code, wanted 1"
echo "$out" | grep -q "a task panicked: a task panicked: deep" || fail "nested chain missing:
$out"
step "a panic climbs group by group, each boundary named"

# ── 6. the no-panic path is untouched: defers run LIFO on a normal
#      exit and on a return, and the program answers what it always did ─
cat > "$work/normal.iyi" <<'EOF'
module normal

pub def with_cleanup(early : Bool) : Int32
  defer puts "close a"
  defer puts "close b"
  return 1 if early
  puts "body ran"
  2
end

puts with_cleanup(false)
puts with_cleanup(true)
EOF
run "$work/normal.iyi"
[ "$code" = 0 ] || fail "normal exit was $code, wanted 0"
expected=$(printf 'body ran\nclose b\nclose a\n2\nclose b\nclose a\n1')
[ "$out" = "$expected" ] || fail "normal-path output was:
$out"
step "the no-panic path is unchanged: LIFO on fall-through and on return"

# ── 6b. on an ordinary exit the cleanup is the scope's own code: in a
#      struct method it reads and writes the live struct, and a variable
#      it names still narrows. Run only as a proc, it read a copy of
#      `self` made at entry (`defer saw 0`), its write was lost (3, not
#      100), and a later `x = x.size` stopped compiling. The panic walk's
#      copy, the proc the compiler marks `iyi_defer`, still reads the
#      variable as it is when the task dies ──────────────────────────────
cat > "$work/live.iyi" <<'EOF'
module live

struct Counter
  getter n : Int32

  def initialize
    @n = 0
  end

  def run : Int32
    @n = 1
    defer puts "defer saw #{@n}"
    @n = 2
    @n
  end

  def close : Nil
    defer @n = 100
    @n = 3
  end
end

def grow(v : Int32 | String, fail : Bool) : Int32
  x = v
  defer puts "x was #{x}"
  if x.is_a?(String)
    x = x.size
  end
  raise "grew" if fail
  x + 1
end

# One cleanup per iteration, run as each iteration ends, so it reads the
# counter after that iteration's increment.
def rounds : Nil
  k = 0
  while k < 2
    defer puts "round #{k}"
    k += 1
  end
end

c = Counter.new
puts c.run
c.close
puts c.n
puts grow("hello", false)
puts grow(4, false)
rounds
group do |g|
  t = g.spawn { grow("hello", true) }
  puts(t.value.is_a?(Panicked) ? "panicked" : "did not panic")
end
EOF
set +e
out=$("$IYI" run "$work/live.iyi" 2>"$work/live.err")
code=$?
set -e
[ "$code" = 0 ] || fail "live-struct exit was $code, wanted 0: $out $(cat "$work/live.err")"
expected=$(printf 'defer saw 2\n2\n100\nx was 5\n6\nx was 4\n5\nround 1\nround 2\nx was 5\npanicked')
[ "$out" = "$expected" ] || fail "a defer did not see the live scope:
$out"
step "a defer sees the live struct and keeps its narrowing; the panic walk reads it live"

# ── 6c. a cleanup cannot leave its `defer`: inside the proc a `return`
#      ended the cleanup and nothing said so (`defer return 7` answered 1)
cat > "$work/leave_defer.iyi" <<'EOF'
module leave_defer

def answer : Int32
  defer return 7
  1
end

puts answer
EOF
run "$work/leave_defer.iyi"
[ "$code" != 0 ] || fail "\`defer return 7\` compiled and answered: $out"
echo "$out" | grep -q "\`return\` can't leave a \`defer\`" || fail "\`defer return\` was refused, but not as leaving the defer: $out"
step "a return out of a defer is refused as leaving it"

# ── 6d. a `defer` a macro writes covers the rest of the scope the macro
#      stands in, as the same line written there does. Lowered with the
#      expansion alone, it had nothing after it and ran at once, before
#      the code it guards ("if cleanup" before "if body") ─────────────────
cat > "$work/macro_defer.iyi" <<'EOF'
module macro_defer

macro cleanup(msg)
  defer puts {{msg}}
end

def written_by_if : Nil
  {% if true %}
    defer puts "if cleanup"
  {% end %}
  puts "if body"
end

def written_by_for : Nil
  {% for n in [1, 2] %}
    defer puts "for cleanup {{n}}"
  {% end %}
  puts "for body"
end

def written_by_call(early : Bool) : Int32
  defer puts "written cleanup"
  cleanup "call cleanup"
  return 3 if early
  puts "call body"
  4
end

def dies : Int32
  cleanup "panic-path cleanup"
  raise "after the macro's defer" if true
  0
end

written_by_if
written_by_for
puts written_by_call(true)
puts written_by_call(false)
group do |g|
  t = g.spawn { dies }
  puts(t.value.is_a?(Panicked) ? "panicked" : "did not panic")
end
EOF
set +e
out=$("$IYI" run "$work/macro_defer.iyi" 2>"$work/macro_defer.err")
code=$?
set -e
[ "$code" = 0 ] || fail "macro-defer exit was $code, wanted 0: $out $(cat "$work/macro_defer.err")"
expected=$(printf 'if body\nif cleanup\nfor body\nfor cleanup 2\nfor cleanup 1\ncall cleanup\nwritten cleanup\n3\ncall body\ncall cleanup\nwritten cleanup\n4\npanic-path cleanup\npanicked')
[ "$out" = "$expected" ] || fail "a macro's defer did not cover the rest of its scope:
$out"
step "a defer a macro writes covers the rest of the scope it stands in"

# ── 6e. inside a cleanup `is_a?` narrows as it does in an `ensure`, for a
#      variable assigned after the `defer` too, and the panic walk's run
#      of the cleanup reads what was assigned last. It was refused
#      ("expected argument #1 to 'String#+' to be String, not Int32"), and
#      the scope's own read between the two assignments lost its
#      narrowing to the cleanup's ──────────────────────────────────────────
cat > "$work/narrow_defer.iyi" <<'EOF'
module narrow_defer

def later(flag : Bool, fail : Bool) : Int32
  y = flag ? "s" : 1
  defer puts(y.is_a?(Int32) ? y + 1 : y.bytesize)
  y = 5
  raise "later" if fail
  0
end

def kept : Nil
  y = 1
  defer puts y
  puts y + 1
  y = "s"
end

puts later(true, false)
kept
group do |g|
  t = g.spawn { later(true, true) }
  puts(t.value.is_a?(Panicked) ? "panicked" : "did not panic")
end
EOF
set +e
out=$("$IYI" run "$work/narrow_defer.iyi" 2>"$work/narrow_defer.err")
code=$?
set -e
[ "$code" = 0 ] || fail "narrowing-defer exit was $code, wanted 0: $out $(cat "$work/narrow_defer.err")"
expected=$(printf '6\n0\n2\ns\n6\npanicked')
[ "$out" = "$expected" ] || fail "a cleanup did not narrow as an ensure does:
$out"
step "is_a? narrows inside a cleanup, on the ordinary exit and on the panic walk"

# ── 6f. a `yield` in a cleanup is refused as itself: the panic walk runs
#      the cleanup as a proc, and the refusal was about a proc literal
#      nobody wrote ──────────────────────────────────────────────────────
cat > "$work/yield_defer.iyi" <<'EOF'
module yield_defer

def around(&) : Nil
  defer yield
  puts "body"
end

around { puts "cleanup" }
EOF
run "$work/yield_defer.iyi"
[ "$code" != 0 ] || fail "\`defer yield\` compiled: $out"
echo "$out" | grep -q "\`yield\` can't run in a \`defer\`" || fail "\`defer yield\` was refused, but not as a defer: $out"
step "a yield in a defer is refused as a defer"

# ── 7. an arithmetic overflow is a panic like any other: the trap
#      routes through the registry, so a task's overflow dies at the
#      task boundary instead of taking the process bare-handed ────────
cat > "$work/overflow.iyi" <<'EOF'
module overflow

pub def blows : Int32
  n = 2147483647
  n + 1
end

group do |g|
  g.spawn { blows }
end
puts "unreached"
EOF
run "$work/overflow.iyi"
[ "$code" = 1 ] || fail "overflow exit was $code, wanted 1"
echo "$out" | grep -q "iyi: panic: arithmetic overflow" || fail "overflow message missing:
$out"
echo "$out" | grep -q "a task panicked: arithmetic overflow" || fail "overflow boundary missing:
$out"
! echo "$out" | grep -q "unreached" || fail "overflow fell through"
step "an overflow in a task dies at the task boundary"

# ── 8. the panic a panic cannot print: the reader is gone, so the write
#      that says so fails too. It used to print through the program's
#      own output stream, whose failed write raised, which printed,
#      which failed - until the stack ended and `prog | head` died of
#      "invalid memory access". The panic goes to the descriptor now,
#      and to descriptor 2, which is also why `prog > file` no longer
#      finds a panic inside the file. ─────────────────────────────────
cat > "$work/pipe.iyi" <<'EOF'
module pipe

n = 0
while n < 200000
  puts "line"
  n = n + 1
end
EOF
"$IYI" build "$work/pipe.iyi" -o "$work/pipe" >/dev/null 2>&1 || fail "pipe fixture did not build"
# SIGPIPE ignored is how every parent that matters runs a child: the
# editor's `▶ run`, a Crystal or Go parent, systemd. With the signal
# doing the killing there is no panic to print at all (exit 141).
set +e
trap "" PIPE
"$work/pipe" 2>"$work/pipe.err" | head -c 20 > "$work/pipe.out"
status=${PIPESTATUS[0]}
trap - PIPE
set -e
said=$(head -c 400 "$work/pipe.err")
[ "$status" != 139 ] || fail "a closed reader still segfaults the writer"
[ "$status" = 1 ] || fail "closed-reader exit was $status, wanted 1"
echo "$said" | grep -q "iyi: panic: write failed" || fail "closed-reader panic said:
$said"
set +e
data=$(trap "" PIPE; "$work/pipe" 2>/dev/null | head -c 20)
set -e
case "$data" in
  line*) ;;
  *) fail "the program's own output carried the panic: $data" ;;
esac
step "a panic with nowhere to print says so once, on the error stream"

# ── 9. the site is printed when it is the program's, and not when it is
#      the library's: a `raise` in the program names its line; a panic
#      the prelude raises names none, and neither does one `std` raises.
#      `each_slice(0)` printed `at .../src/std/enumerable.iyi:442`, which
#      is the library's line and not where the bug is - the prelude's
#      rule, applied to the other half of the library ──────────────────
cat > "$work/site.iyi" <<'EOF'
module site

import std/enumerable::{Enumerable}
import std/list::{List}

three = List(Int32).new([1, 2, 3])
puts three.each_slice(0).size
EOF
run "$work/site.iyi"
[ "$code" = 1 ] || fail "std panic exit was $code, wanted 1"
echo "$out" | grep -q "^iyi: panic: slice size must be positive" || fail "std panic missing message: $out"
# Either separator: a Windows build names the file `...\src\std/x.iyi`,
# and a pattern with `/` alone let a library line through there unseen.
echo "$out" | grep -qE 'at.*src[/\\]std' && fail "a std panic named a library line: $out"
cat > "$work/index.iyi" <<'EOF'
module index

pub def go : Int32
  a = [1, 2, 3]
  i = 5
  puts a[i]
  0
end

puts go
EOF
run "$work/index.iyi"
[ "$code" = 1 ] || fail "prelude panic exit was $code, wanted 1"
echo "$out" | grep -q "^iyi: panic: index 5 out of range for 3 elements" || fail "prelude panic missing message: $out"
echo "$out" | grep -qE 'at.*src[/\\]iyi' && fail "a prelude panic named a library line: $out"
# On Darwin, the panic raises a backtrace through libSystem's backtrace and
# points at the program rather than the library. Windows captures its
# callers too (`RtlCaptureStackBackTrace`) but prints none without a
# resolver, which is the next step's subject; on the Linux raw-syscall
# runtime capture is not built yet.
if [ "$(uname -s)" = Darwin ]; then
  echo "$out" | grep -qE "index\.iyi|Index::go" \
    || fail "library panic named no frame in the program: $out"
fi
step "a panic the library raises names no library line, prelude or std"

# ── 9b. and the program's own line inside a macro written in place: a
#      `{% if %}` is expanded where it stands, and a `raise` inside one
#      named the `{% if` line - where the expansion was put, not where the
#      `raise` is. `__LINE__` is what `raise` reads, and it reads the
#      line the text was written on now. ───────────────────────────────
cat > "$work/inplace.iyi" <<'EOF'
module inplace

def boom(x : Int32) : Nil
  {% if 1 == 2 %}
    puts "never"
  {% else %}
    y = x + 1
    raise "boom #{y}"
  {% end %}
end

boom(1)
EOF
run "$work/inplace.iyi"
[ "$code" = 1 ] || fail "the in-place panic exit was $code, wanted 1"
echo "$out" | grep -q "at .*inplace\.iyi:8$" || fail "a raise inside {% if %} did not name its own line, 8: $out"
step "a raise inside a macro written in place names its own line"

# ── 9a. a program that imports `std/debug` gets its callers named: the
#      resolver reads the program's own debug information — DWARF beside a
#      Mach-O, the CodeView PDB the linker wrote beside a PE, the ELF's
#      own `.symtab` and `.debug_line` after the module's own walk of
#      `.eh_frame` — and a frame is a function and a source line rather
#      than an address. This is the whole of what `std/debug` is for, and
#      it was never gated. ────────
case "$(uname -s)-$(uname -m)" in
  Darwin-* | MINGW* | MSYS* | CYGWIN* | Windows_NT-* | Linux-x86_64 | Linux-aarch64)
    cat > "$work/named.iyi" <<'EOF'
module named

import std/debug

def inner(n : Int32) : Int32
  raise "named frames" if n == 2
  inner(n + 1)
end

puts inner(0)
EOF
    run "$work/named.iyi"
    [ "$code" = 1 ] || fail "the named-frames panic exited $code, wanted 1"
    echo "$out" | grep -q "^iyi: panic: named frames" || fail "no panic line: $out"
    # Each platform names a frame in the form its debug information holds:
    # darwin's Mach-O symbol is the mangled `*Named^Named::inner<Int32>:Int32`
    # and Windows' PDB procedure record is the display name `inner`, so the
    # pattern asks for the function's own name followed by the file and a
    # line and does not pin either spelling.
    echo "$out" | grep -qE "inner[^ ]* at .*named\.iyi:[0-9]" ||
      fail "no frame named the program's own function and line:
$out"
    # More than one frame of the same recursion, so the walk is a walk and
    # not one resolved address repeated by accident.
    frames="$(echo "$out" | grep -cE "inner[^ ]* at .*named\.iyi:")"
    [ "$frames" -ge 2 ] || fail "the trace named $frames frames of the recursion, wanted at least 2:
$out"
    # And the first frame is the function that raised, at the raise's own
    # line. Windows skipped two frames where only `raise` is above it, and
    # dropped this one: the trace began at the caller, line 7.
    case "$(uname -s)" in
      MINGW* | MSYS* | CYGWIN* | Windows_NT)
        echo "$out" | grep -qE "^0 +inner at .*named\.iyi:6$" ||
          fail "the trace does not start at the function that raised, named.iyi:6:
$out"
        ;;
      Linux)
        echo "$out" | grep -qE "^0 +[^ ]*inner[^ ]* at .*named\.iyi:6:" ||
          fail "the trace does not start at the function that raised, named.iyi:6:
$out"
        ;;
    esac
    step "a panic names its callers where the program imported a resolver"
    ;;
  *)
    step "a panic names its callers where the program imported a resolver: not measured here, because backtrace capture is not built on this runtime"
    ;;
esac

# ── 10. the stack running out is a panic the program prints itself: on
#      the main stack, on a fiber's (its guard page), on a thread's (its
#      own alternate signal stack) - and a fault that is not the stack's
#      edge is left to the signal, so a memory fault stays a memory fault.
#      This was "Segmentation fault" from the shell and exit 139 ───────
for where in main fiber thread; do
  # Every stack here, on every platform. Windows used to name only the
  # main one: a fiber's overflow arrived with no room for the handler to
  # print from, because a vectored handler runs on the stack that faulted
  # and Windows has no `sigaltstack`. A fiber stack now ends in a
  # committed PAGE_GUARD page with 16 KB of committed slack under it
  # (`IyiFiber#map_stack`), which is the room, and the fault arrives as
  # STATUS_STACK_OVERFLOW rather than a guard-page violation because the
  # switch has told the TEB that this is the thread's stack.
  case "$where" in
    main)   body='puts down(0)' ;;
    fiber)  body='group do |g|
  g.spawn { down(0) }
end' ;;
    thread) body='t = IyiThread.start { down(0); nil }
t.join' ;;
  esac
  printf 'module deep_%s\n\ndef down(n : Int32) : Int32\n  down(n + 1) + 1\nend\n\n%s\n' "$where" "$body" > "$work/deep_$where.iyi"
  run "$work/deep_$where.iyi"
  [ "$code" = 1 ] || fail "stack overflow on the $where stack exited $code, wanted 1 (139 is the signal, unhandled)"
  [ "$out" = "iyi: panic: stack overflow: the stack ran out, which is infinite or very deep recursion" ] ||
    fail "stack overflow on the $where stack said:
$out"
done
# The same overflow, eight more times from one binary. On Windows the
# handler used to end with `ExitProcess`, which runs every DLL's detach
# on the thread that faulted — the stack that had just run out — and a
# second overflow past a guard page already consumed is an access
# violation, which the same handler then named a memory fault under the
# stack-overflow sentence. Whether the 16 KB guarantee covered the
# detaches depended on where the first fault landed, so one run in three
# showed it and two did not. Repeated runs make a flake a failure.
# And on a fiber's stack and a thread's the same way. A thread's needed
# a guarantee of its own: `SetThreadStackGuarantee` is per thread, and
# with it set on the main thread alone a thread's handler came in with
# 6.7 to 9.5 KB committed under it, which on the Windows runners was now
# and then not enough, and the overflow was called a memory fault. Every
# `IyiThread` sets its own now (14.8 to 17.8 KB measured).
for where in main fiber thread; do
  set +e
  "$IYI" build -o "$work/deep_${where}_bin" "$work/deep_$where.iyi" > /dev/null 2>&1
  set -e
  for again in 1 2 3 4 5 6 7 8; do
    set +e
    out=$("$work/deep_${where}_bin" 2>&1)
    code=$?
    set -e
    [ "$code" = 1 ] || fail "stack overflow on the $where stack, run $again, exited $code, wanted 1"
    [ "$out" = "iyi: panic: stack overflow: the stack ran out, which is infinite or very deep recursion" ] ||
      fail "stack overflow on the $where stack, run $again, said more than the sentence:
$out"
  done
done
# A frame larger than the guard page, on a fiber's stack, with writable
# memory under the guard: the overrun is the same sentence, never a quiet
# write into whatever lies below (issue #130). A frame is carved with one
# `sub`, and this one is written first at its low end, 64 KiB below the
# frame above it - over a 4 KiB guard page in one step. Without stack
# probes on Linux it landed in the memory under the stack, and the
# program finished as if nothing had happened: this check printed "the
# dive came back" there. The compiler now has every frame touch its pages
# top down (`iyi_probe_stack`), and Windows' `__chkstk` always did, so
# the guard is the first page past the end anything touches.
#
# The writable memory comes from no free address space under a stack:
# a floor mapped by address under the runtime's own stack was refused in
# ten runs of ten on the Windows and darwin runners, where something else
# is always mapped there. On Linux and darwin the program makes the stack
# itself - one mapping of 128 KiB of floor, the guard page and 256 KiB of
# stack, the guard `mprotect`ed as `IyiFiber#map_stack` does (16 KiB of
# it on darwin arm64, whose pages are that size) - and hands it to the
# scheduler's pool, so the task it spawns next runs on it; the task
# checks that it did. The pool is the giving thread's, so the task is
# `spawn(unit: :same)`: a plain spawn, parallel by default, ran on a worker,
# on a stack of that worker's, on Linux and on macos-15. On Windows a
# fiber stack carries its own writable
# memory under the guard: the 16 KB of committed slack at
# the bottom of the reservation, the fault handler's room
# (`IyiFiber#map_stack`), which the kernel's growth never reaches. So
# there the task walks down in frames under a page, which grow the stack
# through the guard page as any thread's grows, until one 64 KiB frame
# from where it stands would end in the middle of that room, and then
# takes that frame. `__chkstk` probes it from StackLimit down, the guard
# page is the first page touched past the committed stack, and the
# kernel answers STATUS_STACK_OVERFLOW; a frame that skipped the probes
# would have written only committed memory and come back.
cat > "$work/overrun.iyi" <<'EOF'
@[Unsafe("the program writes the low byte of a 64 KiB uninitialized frame through pointerof, and maps its own fiber stack, to run past the guard page")]
module overrun

# 64 KiB of frame, written first at its lowest byte, the one farthest
# from the frame above.
def plunge(n : Int32) : Int32
  room = uninitialized StaticArray(UInt8, 65536)
  low = pointerof(room).as(Pointer(UInt8))
  low.value = 1_u8
  return 1 if n == 0
  plunge(n - 1) + low.value.to_i32
end

{% if flag?(:win32) %}
  # Down in frames under a page, each touched, until a 64 KiB frame from
  # here would end at *target*; then that frame.
  def descend(target : UInt64) : Int32
    pad = uninitialized StaticArray(UInt8, 512)
    here = pointerof(pad).as(Pointer(UInt8))
    here.value = 1_u8
    return plunge(0) if here.address - 65536_u64 <= target
    descend(target) + here.value.to_i32
  end
{% else %}
  # A fiber stack of the runtime's shape with 128 KiB of writable floor
  # under its guard page, all one mapping: its base, as the pool holds it.
  def floored_stack : UInt64
    floor = 131072_u64
    size = floor + IyiFiber::STACK_BYTES
    base = 0_u64
    {% if flag?(:darwin) %}
      region = LibC.mmap(Pointer(Void).new(0_u64), size, 3, 4098, -1, 0_i64).address
      raise "the floored stack's mmap failed" if region &+ 1_u64 == 0_u64
      base = region + floor
      raise "the floored stack's guard failed" if LibC.mprotect(Pointer(Void).new(base), IyiFiber::PAGE, 0) != 0
    {% else %}
      mapped = __iyi_conc_syscall6(IYI_SYS_MMAP, 0_i64, size.to_i64, 3_i64, 34_i64, -1_i64, 0_i64)
      raise "the floored stack's mmap failed" if mapped < 0 && mapped >= -4095
      base = mapped.to_u64 + floor
      raise "the floored stack's guard failed" if __iyi_conc_syscall3(IYI_SYS_MPROTECT, base.to_i64, IyiFiber::PAGE.to_i64, 0_i64) != 0
    {% end %}
    base
  end
{% end %}

{% if flag?(:win32) %}
  group do |g|
    g.spawn do
      base = IyiScheduler.current_stack_top - IyiFiber::STACK_BYTES
      # The middle of the committed room: the uncommitted wall page is at
      # `base`, and the room is GUARD_SLACK and a page above it.
      room = base + IyiFiber::PAGE + (IyiFiber::GUARD_SLACK + IyiFiber::PAGE) // 2_u64
      puts "the dive came back: #{descend(room)}"
    end
  end
{% else %}
  base = floored_stack
  IyiScheduler.give_stack(base)
  group do |g|
    g.spawn(unit: :same) do
      if IyiScheduler.current_stack_top != base + IyiFiber::STACK_BYTES
        puts "the task ran on a stack other than the floored one"
      else
        # Five such frames are about 64 KiB past a 256 KiB stack: inside
        # the floor.
        puts "the dive came back: #{plunge(4)}"
      end
    end
  end
{% end %}
EOF
"$IYI" build -o "$work/overrun_bin" "$work/overrun.iyi" > "$work/overrun.log" 2>&1 ||
  fail "the overrun program did not build: $(cat "$work/overrun.log")"
set +e
out=$("$work/overrun_bin" 2>&1)
code=$?
set -e
[ "$code" = 1 ] || fail "a frame larger than the guard page exited $code, wanted 1: $out"
[ "$out" = "iyi: panic: stack overflow: the stack ran out, which is infinite or very deep recursion" ] ||
  fail "a frame larger than the guard page said:
$out"
step "a frame larger than the guard page is a stack overflow, not a write under the stack"
# The repeats catch a thread's missing guarantee only now and then: the
# room it leaves was enough on this machine's CPUs and not always on the
# runners'. What the guarantee is can be asked, though - a call with 0
# changes nothing and hands back the current size - so a thread asks, and
# a runtime with the thread's own call taken out is the proof that the
# asking sees the difference.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    cat > "$work/guarantee.iyi" <<'EOF'
@[Unsafe("a thread asks Windows for its stack guarantee by calling SetThreadStackGuarantee with a pointerof its answer")]
module guarantee

t = IyiThread.start do
  size = 0_i32
  LibC.SetThreadStackGuarantee(pointerof(size))
  puts "thread guarantee #{size}"
  nil
end
t.join
EOF
    "$IYI" build -o "$work/guarantee" "$work/guarantee.iyi" > "$work/guarantee.log" 2>&1 || fail "the guarantee probe did not build: $(cat "$work/guarantee.log")"
    out=$("$work/guarantee" 2>&1) || fail "the guarantee probe exited $?: $out"
    [ "$out" = "thread guarantee 16384" ] || fail "a thread's own stack guarantee: $out, wanted 16384"
    mkdir -p "$work/unguaranteed/iyi"
    cp src/iyi/*.iyi "$work/unguaranteed/iyi/"
    awk '/^        LibC.SetThreadStackGuarantee\(pointerof\(guarantee\)\)$/ { found = 1; next } { print } END { if (!found) exit 3 }' \
      src/iyi/thread.iyi > "$work/unguaranteed/iyi/thread.iyi" ||
      fail "the thread's guarantee this proof removes is not in thread.iyi any more"
    IYI_PATH="$(cygpath -m "$work/unguaranteed");$(cygpath -m "$PWD/src")" \
      "$IYI" build -o "$work/unguaranteed.exe" "$work/guarantee.iyi" > "$work/guarantee.log" 2>&1 ||
      fail "the unguaranteed probe did not build: $(cat "$work/guarantee.log")"
    out=$("$work/unguaranteed.exe" 2>&1)
    [ "$out" != "thread guarantee 16384" ] || fail "the guarantee check passed with the thread's own call taken out"
    step "a thread sets its own stack guarantee, and the check sees it gone ($out without it)"
    ;;
esac
cat > "$work/wild.iyi" <<'EOF'
@[Unsafe("the program reads through a pointer to address 16 on purpose, the fault the guard must not call the stack's")]
module wild

p = Pointer(Int32).new(16_u64)
puts p.value
EOF
set +e
"$IYI" build -o "$work/wild" "$work/wild.iyi" > /dev/null 2>&1
"$work/wild" > "$work/wild.out" 2>&1
code=$?
set -e
# What a fault that is *not* the stack's looks like, per platform. On POSIX
# the guard declines it and the signal kills the process: 139 is SIGSEGV,
# unhandled. On Windows there is no signal — the runtime's own vectored
# handler names the fault and exits 1 — so the assertion there is the
# sentence rather than the code. Either way the check is the same one: a
# wild pointer must not be reported as the stack running out.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    [ "$code" = 1 ] || fail "a wild pointer exited $code, wanted 1: the Windows fault handler did not name it"
    grep -q "died of a memory fault" "$work/wild.out" ||
      fail "a wild pointer was not named a memory fault: $(cat "$work/wild.out")"
    ;;
  *)
    [ "$code" = 139 ] || fail "a wild pointer exited $code, wanted the signal (139): the guard claimed a fault that is not the stack's"
    ;;
esac
grep -q "stack overflow" "$work/wild.out" && fail "a wild pointer was called a stack overflow"
step "the stack running out is a panic on every stack, and a wild pointer is not"
# A fault in a DLL may be one the DLL handles itself: `IsBadReadPtr` reads a
# bad address under its own `__except` and answers 1. The vectored handler is
# asked before any frame, and it ended the program there. A fault nobody
# handles is still named, in a DLL as in the program's own code, on every
# stack. The proof is a runtime with the old handler registered.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    cat > "$work/handled.iyi" <<'EOF'
@[Unsafe("the program hands Windows a bad address on purpose: IsBadReadPtr handles the fault, RtlMoveMemory does not")]
module handled

@[Link("kernel32")]
lib LibProbe
  fun IsBadReadPtr(address : Void*, size : UInt64) : Int32
  fun RtlMoveMemory(to : Void*, from : Void*, size : UInt64) : Void
end

def bad? : Int32
  LibProbe.IsBadReadPtr(Pointer(Void).new(16_u64), 4_u64)
end

def fault(in_dll : Bool) : Nil
  here = 0_i64
  if in_dll
    LibProbe.RtlMoveMemory(pointerof(here).as(Void*), Pointer(Void).new(16_u64), 8_u64)
  else
    here = Pointer(Int64).new(16_u64).value
  end
  puts "still here: #{here}"
end

in_dll = Program.args[1]? == "dll"
case Program.args[0]?
when "main"   then fault(in_dll)
when "thread" then IyiThread.start { fault(in_dll); nil }.join
when "task"   then group { |g| g.spawn { fault(in_dll) } }
else
  puts "main #{bad?}"
  IyiThread.start { puts "thread #{bad?}"; nil }.join
end
EOF
    "$IYI" build -o "$work/handled" "$work/handled.iyi" > "$work/handled.log" 2>&1 ||
      fail "the handled-fault probe did not build: $(cat "$work/handled.log")"
    out=$("$work/handled" 2>&1) || fail "a fault that Windows handles ended the program: $out"
    [ "$out" = $'main 1\nthread 1' ] || fail "IsBadReadPtr on a bad address said: $out"
    for where in main thread task; do
      for owner in dll program; do
        set +e
        out=$("$work/handled" "$where" "$owner" 2>&1)
        code=$?
        set -e
        [ "$code" = 1 ] || fail "a fault in the $owner on the $where stack exited $code, wanted 1: $out"
        printf '%s' "$out" | grep -q "died of a memory fault" ||
          fail "a fault in the $owner on the $where stack was not named: $out"
      done
    done
    mkdir -p "$work/first/iyi"
    cp src/iyi/*.iyi "$work/first/iyi/"
    awk '/^    first = ->__iyi_win_first_fault\(Void\*\)$/ { found = 1; sub(/_first_fault/, "_fault") } { print } END { if (!found) exit 3 }' \
      src/iyi/prelude.iyi > "$work/first/iyi/prelude.iyi" ||
      fail "the handler this proof takes out is not in prelude.iyi any more"
    IYI_PATH="$(cygpath -m "$work/first");$(cygpath -m "$PWD/src")" \
      "$IYI" build -o "$work/first.exe" "$work/handled.iyi" > "$work/handled.log" 2>&1 ||
      fail "the probe did not build with the old handler: $(cat "$work/handled.log")"
    "$work/first.exe" > /dev/null 2>&1 && fail "the handled-fault check passed with the old handler"
    step "a fault that Windows handles does not end the program, and one nobody handles is named on every stack"
    ;;
esac

# ── 10b. a program may ask for larger fiber stacks before its first task ──
cat > "$work/stack_default.iyi" <<'EOF'
module stack_default

puts IyiFiber.stack_bytes
EOF
run "$work/stack_default.iyi"
[ "$code" = 0 ] && [ "$out" = "262144" ] || fail "default fiber stack size: exit $code, $out"
step "the default fiber stack is 256 KiB"

cat > "$work/stack_deep.iyi" <<'EOF'
module stack_deep

def down(n : Int32) : Int32
  return 0 if n == 0
  down(n - 1) + 1
end

IyiFiber.stack_bytes = 67108864_u64
group do |g|
  task = g.spawn { down(200000) }
  puts "a task 200000 calls deep came back: #{task.value}"
end
EOF
run "$work/stack_deep.iyi"
[ "$code" = 0 ] && [ "$out" = "a task 200000 calls deep came back: 200000" ] ||
  fail "larger fiber stack: exit $code, $out"
step "a larger fiber stack reaches 200000 calls"

cat > "$work/stack_shallow.iyi" <<'EOF'
module stack_shallow

def down(n : Int32) : Int32
  return 0 if n == 0
  down(n - 1) + 1
end

group do |g|
  task = g.spawn { down(200000) }
  puts "a task 200000 calls deep came back: #{task.value}"
end
EOF
overflow="iyi: panic: stack overflow: the stack ran out, which is infinite or very deep recursion"
run "$work/stack_shallow.iyi"
[ "$code" = 1 ] && [ "$out" = "$overflow" ] || fail "default fiber stack depth: exit $code, $out"
step "the same depth exceeds the default stack"

cat > "$work/stack_big_overflow.iyi" <<'EOF'
module stack_big_overflow

def down(n : Int32) : Int32
  down(n + 1) + 1
end

IyiFiber.stack_bytes = 1048576_u64
group do |g|
  g.spawn { down(0) }
end
EOF
run "$work/stack_big_overflow.iyi"
[ "$code" = 1 ] && [ "$out" = "$overflow" ] || fail "larger fiber stack overflow: exit $code, $out"
step "a larger fiber stack still has a guard"

cat > "$work/stack_windows.iyi" <<'EOF'
module stack_windows

def held(a : UInt64) : UInt64
  IyiRuntimeLock.lock
  top = IyiScheduler.fiber_top_holding(a)
  IyiRuntimeLock.unlock
  top
end

IyiFiber.stack_bytes = 16777216_u64
group do |g|
  g.spawn do
    top = IyiScheduler.current_stack_top
    if held(top - 4194304_u64) == top
      puts "a task's stack is its own 4 MiB down"
    else
      puts "a task's stack 4 MiB down is no task's"
    end
  end
end
t = IyiThread.start do
  IyiScheduler.current
  top = IyiScheduler.current_stack_top
  if top != 0 && held(top - 1048576_u64) != top
    puts "a thread's own stack kept the default window"
  else
    puts "a thread's window grew with the task size"
  end
  nil
end
t.join
EOF
run "$work/stack_windows.iyi"
[ "$code" = 0 ] && [ "$out" = "a task's stack is its own 4 MiB down
a thread's own stack kept the default window" ] || fail "fiber and thread stack windows: exit $code, $out"
step "stack walks use each fiber's own span"

cat > "$work/stack_late.iyi" <<'EOF'
module stack_late

group do |g|
  g.spawn(unit: :same) { 1 }
end
IyiFiber.stack_bytes = IyiFiber::STACK_BYTES
puts "the same size, asked again, is kept"
IyiFiber.stack_bytes = 16777216_u64
puts "a different size was taken after a task"
EOF
fixed="iyi: panic: IyiFiber.stack_bytes: the fiber stack size is fixed once a task is spawned, a stack is mapped or pooled, or a second thread is started"
run "$work/stack_late.iyi"
[ "$code" = 1 ] || fail "late fiber size exited $code: $out"
printf '%s\n' "$out" | grep -Fq "the same size, asked again, is kept" || fail "same size was refused: $out"
printf '%s\n' "$out" | grep -Fq "$fixed" || fail "late fiber size was not refused: $out"
if printf '%s\n' "$out" | grep -Fq "a different size was taken after a task"; then
  fail "late fiber size was taken: $out"
fi
step "the same size remains allowed after a task, a different size is refused"

# Exercise the pool alone: no task installs a stack maker and no second
# thread marks the scheduler shared.
cat > "$work/stack_pool.iyi" <<'EOF'
module stack_pool

fiber = IyiFiber.new
fiber.prepare_stack
fiber.release_stack
raise "the pool-only probe has no pooled stack" if IyiScheduler.state.stack_pool == 0_u64
raise "the pool-only probe started a task or thread" if IyiScheduler.makes_stacks? || IyiScheduler.shared?
IyiFiber.stack_bytes = IyiFiber::STACK_BYTES
puts "the pooled stack kept the same size"
IyiFiber.stack_bytes = 16777216_u64
puts "a different size was taken after a stack was pooled"
EOF
run "$work/stack_pool.iyi"
[ "$code" = 1 ] || fail "fiber size after pooling exited $code: $out"
printf '%s\n' "$out" | grep -Fq "the pooled stack kept the same size" || fail "same pooled size was refused: $out"
printf '%s\n' "$out" | grep -Fq "$fixed" || fail "fiber size after pooling was not refused: $out"
if printf '%s\n' "$out" | grep -Fq "a different size was taken after a stack was pooled"; then
  fail "fiber size after pooling was taken: $out"
fi
step "the same size remains allowed after pooling, a different size is refused"

# A mapped stack that has not reached the pool yet. The pool links and
# unmaps stacks at the process size, so a size taken here would put this
# stack's pool link 768 KiB past its 256 KiB mapping when it is released.
cat > "$work/stack_mapped.iyi" <<'EOF'
module stack_mapped

fiber = IyiFiber.new
fiber.prepare_stack
raise "the mapped-stack probe pooled its stack" if IyiScheduler.state.stack_pool != 0_u64
raise "the mapped-stack probe started a task or thread" if IyiScheduler.makes_stacks? || IyiScheduler.shared?
IyiFiber.stack_bytes = IyiFiber::STACK_BYTES
puts "the mapped stack kept the same size"
IyiFiber.stack_bytes = 1048576_u64
puts "a different size was taken while a stack was mapped"
fiber.release_stack
EOF
run "$work/stack_mapped.iyi"
[ "$code" = 1 ] || fail "fiber size while a stack is mapped exited $code: $out"
printf '%s\n' "$out" | grep -Fq "the mapped stack kept the same size" || fail "same size with a mapped stack was refused: $out"
printf '%s\n' "$out" | grep -Fq "$fixed" || fail "fiber size while a stack is mapped was not refused: $out"
if printf '%s\n' "$out" | grep -Fq "a different size was taken while a stack was mapped"; then
  fail "fiber size while a stack is mapped was taken: $out"
fi
step "the same size remains allowed with a mapped stack, a different size is refused"

cat > "$work/stack_thread.iyi" <<'EOF'
module stack_thread

t = IyiThread.start { nil }
t.join
IyiFiber.stack_bytes = 16777216_u64
puts "a different size was taken after a thread"
EOF
run "$work/stack_thread.iyi"
[ "$code" = 1 ] || fail "fiber size after thread exited $code: $out"
printf '%s\n' "$out" | grep -Fq "$fixed" || fail "fiber size after thread was not refused: $out"
if printf '%s\n' "$out" | grep -Fq "a different size was taken after a thread"; then
  fail "fiber size after thread was taken: $out"
fi
step "a different fiber size is refused after a thread starts"

for size in 300000 131072; do
  printf 'module stack_shape\n\nIyiFiber.stack_bytes = %s_u64\n' "$size" > "$work/stack_shape_$size.iyi"
  run "$work/stack_shape_$size.iyi"
  [ "$code" = 1 ] || fail "fiber size $size exited $code: $out"
  printf '%s\n' "$out" | grep -Fq "iyi: panic: IyiFiber.stack_bytes: a fiber stack is a whole number of 64 KiB and no smaller than 256 KiB" ||
    fail "invalid fiber size $size was not refused: $out"
done
step "fiber sizes must be whole 64 KiB multiples of at least 256 KiB"

case "$(uname -s)" in
  Linux | Darwin)
    mkdir -p "$work/spanless/iyi"
    cp src/iyi/*.iyi "$work/spanless/iyi/"
    awk '/^      return top if top != 0 && address <= top && address > top - fiber\.stack_span$/ {
        print "      return top if top != 0 && address <= top && address > top - IyiFiber::STACK_BYTES"; found = 1; next }
      { print } END { if (!found) exit 3 }' \
      src/iyi/concurrency.iyi > "$work/spanless/iyi/concurrency.iyi" ||
      fail "the fiber stack's window is not in concurrency.iyi any more"
    IYI_PATH="$work/spanless:$PWD/src" "$IYI" build -o "$work/spanless-run" "$work/stack_windows.iyi" > "$work/spanless.log" 2>&1 ||
      fail "the spanless probe did not build: $(cat "$work/spanless.log")"
    out=$("$work/spanless-run" 2>&1) || fail "the spanless probe failed: $out"
    [ "${out%%$'\n'*}" = "a task's stack 4 MiB down is no task's" ] ||
      fail "the stack window check passed without the fiber span: $out"
    step "the stack window check detects a default-sized task window"
    ;;
esac

# ── 11. a panic prints backtrace frames locating the call site ─────────────
if [ "$(uname -s)" = Darwin ]; then
  cat > "$work/trace.iyi" <<'EOF'
module trace

def depth3(x : Int32) : Int32
  raise "deep boom" if x > 0
  x
end

def depth2(x : Int32) : Int32
  depth3(x)
  x + 2
end

def depth1(x : Int32) : Int32
  depth2(x)
  x + 1
end

puts depth1(42)
EOF
  run "$work/trace.iyi"
  [ "$code" = 1 ] || fail "trace exit was $code, wanted 1"
  echo "$out" | grep -q "^iyi: panic: deep boom" || fail "trace message missing: $out"
  echo "$out" | grep -q "depth3" || fail "frame depth3 missing from backtrace: $out"
  echo "$out" | grep -q "depth2" || fail "frame depth2 missing from backtrace: $out"
  echo "$out" | grep -q "depth1" || fail "frame depth1 missing from backtrace: $out"
  step "a panic prints backtrace frames locating the call site"

  # ── 12. a panic resolver hook formats frames when installed ────────────────
  cat > "$work/hook.iyi" <<'EOF'
@[Unsafe("the resolver hook is handed the backtrace as a Pointer to frame addresses")]
module hook

def format_trace(frames : Pointer(Void*), count : Int32) : Nil
  print "custom resolver: "
  print count.to_s
  print " frames\n"
end

IyiPanic.resolver = ->format_trace(Pointer(Void*), Int32)

def cause_panic
  raise "hooked panic"
end

cause_panic
EOF
  run "$work/hook.iyi"
  [ "$code" = 1 ] || fail "hooked panic exit was $code, wanted 1"
  echo "$out" | grep -q "^iyi: panic: hooked panic" || fail "hooked panic message missing: $out"
  echo "$out" | grep -q "custom resolver:.*frames" || fail "custom resolver hook was not called: $out"
  step "a panic resolver hook formats frames when installed"
fi

# ── 12a. a program asks to be told of its panics: `IyiPanic.hook` hears
#       the message and the site after the report and before the defers,
#       once for a task that dies; its own panic is printed, does not call
#       it again, and leaves the defers and the task's message ───────────
cat > "$work/told.iyi" <<'EOF'
IyiPanic.hook = ->(panic : IyiPanic::Report) {
  puts "told #{panic.message} at #{panic.file.ends_with?("told.iyi") ? "told.iyi" : "the library"}:#{panic.line > 0}"
  raise "the hook broke" if panic.message == "break the hook"
}

def boom(message : String) : Int32
  defer puts "defer ran after #{message}"
  defer begin
    raise "the defer broke" if message == "break the defer"
  end
  raise message if message != ""
  1
end

def value_of(message : String) : Nil
  group do |g|
    task = g.spawn { boom(message) }
    answer = task.value
    puts "caught #{answer.message}" if answer.is_a?(Panicked)
  end
end

value_of("one")
value_of("break the hook")
value_of("break the defer")
value_of("two")
group do |g|
  task = g.spawn { [1][5] }
  puts "caught the index" if task.value.is_a?(Panicked)
end
defer puts "main's defer ran"
boom("last")
EOF
cat > "$work/told.want" <<'EOF'
told one at told.iyi:true
defer ran after one
caught one
told break the hook at told.iyi:true
defer ran after break the hook
caught break the hook
told break the defer at told.iyi:true
defer ran after break the defer
caught the defer broke
told two at told.iyi:true
defer ran after two
caught two
told index 5 out of range for 1 elements at the library:true
caught the index
told last at told.iyi:true
defer ran after last
main's defer ran
EOF
told() { # binary -> 0 when the hook heard what it should, when it should
  set +e
  "$1" > "$work/told.out" 2> "$work/told.err"
  code=$?
  set -e
  [ "$code" = 1 ] && tr -d '\r' < "$work/told.out" | cmp -s - "$work/told.want" &&
    [ "$(grep -c '^iyi: panic: the hook broke' "$work/told.err")" = 1 ]
}
"$IYI" build -o "$work/told" "$work/told.iyi" > "$work/told.log" 2>&1 ||
  fail "the program with a panic hook did not build: $(tail -5 "$work/told.log")"
told "$work/told" || fail "the hook did not hear what it should (exit $code): $(cat "$work/told.out" "$work/told.err")"
# The proof: a copy that takes the hook's own panic for the task's.
mkdir -p "$work/untold/iyi"
cp src/iyi/*.iyi "$work/untold/iyi/"
awk '/^    told = fiber\.hooking$/ { print "    told = false"; n++; next } { print } END { exit n != 1 }' \
  src/iyi/concurrency.iyi > "$work/untold/iyi/concurrency.iyi" || fail "the hook's guard is not where the copy takes it out"
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) path="$(cygpath -m "$work/untold");$(cygpath -m "$PWD/src")" ;;
  *) path="$work/untold:$PWD/src" ;;
esac
IYI_PATH="$path" "$IYI" build -o "$work/told_copy" "$work/told.iyi" > "$work/told.log" 2>&1 ||
  fail "the copy without the hook's guard did not build: $(tail -5 "$work/told.log")"
! told "$work/told_copy" || fail "a hook's panic taken for the task's was not caught"
step "a panic hook hears each dying task once, before its defers, and its own panic changes nothing"
# A panic may come from any thread, so the hook's call reaches every proc
# of its type: that type is the hook's own, and a program's proc of the
# same three values writes module state beside a parallel task as it did.
cat > "$work/unrelated.iyi" <<'EOF'
module reach

SEEN = [] of String

def note(a : String, b : String, n : Int32) : Nil
  SEEN << a
end

def work(n : Int32) : Int32
  raise "bad" if n > 5
  n
end

cb = ->(a : String, b : String, n : Int32) { note(a, b, n) }
cb.call("a", "b", 1)
group do |g|
  t = g.spawn(unit: :new) { work(1) }
  puts t.value.is_a?(Panicked)
end
puts SEEN.size
EOF
run "$work/unrelated.iyi"
[ "$code" = 0 ] || fail "a proc no hook has was taken for one: $out"
step "a proc of a message, a file and a line is not the hook's"

# ── 12. cast failure and closure-to-C panics call runtime raise funs ───────
cat > "$work/cast_generic.iyi" <<'EOF'
class Box(T)
  def initialize(@val : T)
  end
end

def get_box(cond : Bool) : Box(Int32) | Box(String)
  cond ? Box(Int32).new(1) : Box(String).new("a")
end

b = get_box(true)
b.as(Box(String))
EOF
run "$work/cast_generic.iyi"
[ "$code" = 1 ] || fail "cast_generic exit was $code, wanted 1"
echo "$out" | tr '\\' '/' | grep -q "^iyi: panic: Cast from Box(Int32) to Box(String) failed, at .*/cast_generic\.iyi:11:1:11" ||
  fail "cast_generic panic missing or mismatched: $out"
step "generic instance cast failure panics with exact message and site"

cat > "$work/cast_nested_generic.iyi" <<'EOF'
class Box(T)
  def initialize(@val : T)
  end
end

def get_box(cond : Bool) : Box(Box(Int32)) | Box(Box(String))
  cond ? Box(Box(Int32)).new(Box(Int32).new(1)) : Box(Box(String)).new(Box(String).new("a"))
end

b = get_box(true)
b.as(Box(Box(String)))
EOF
run "$work/cast_nested_generic.iyi"
[ "$code" = 1 ] || fail "cast_nested_generic exit was $code, wanted 1"
echo "$out" | tr '\\' '/' | grep -q "^iyi: panic: Cast from Box(Box(Int32)) to Box(Box(String)) failed, at .*/cast_nested_generic\.iyi:11:1:11" ||
  fail "cast_nested_generic panic missing or mismatched: $out"
step "nested generic cast failure panics with exact message and site"

cat > "$work/cast_union.iyi" <<'EOF'
def get_val(cond : Bool) : Int32 | String
  cond ? "hello" : 42
end

x = get_val(true)
x.as(Int32)
EOF
run "$work/cast_union.iyi"
[ "$code" = 1 ] || fail "cast_union exit was $code, wanted 1"
echo "$out" | tr '\\' '/' | grep -q "^iyi: panic: Cast from String to Int32 failed, at .*/cast_union\.iyi:6:1:6" ||
  fail "cast_union panic missing or mismatched: $out"
step "union member cast failure panics with exact message and site"

cat > "$work/cast_subclass.iyi" <<'EOF'
class Base; end
class Sub1 < Base; end
class Sub2 < Base; end

def get_obj(cond : Bool) : Base
  cond ? Sub1.new : Sub2.new
end

x = get_obj(true)
x.as(Sub2)
EOF
run "$work/cast_subclass.iyi"
[ "$code" = 1 ] || fail "cast_subclass exit was $code, wanted 1"
echo "$out" | tr '\\' '/' | grep -q "^iyi: panic: Cast from Sub1 to Sub2 failed, at .*/cast_subclass\.iyi:10:1:10" ||
  fail "cast_subclass panic missing or mismatched: $out"
step "virtual subclass cast failure panics with exact message and site"

cat > "$work/cast_nilable.iyi" <<'EOF'
def get_nilable(cond : Bool) : String?
  cond ? nil : "hello"
end

x = get_nilable(true)
x.as(String)
EOF
run "$work/cast_nilable.iyi"
[ "$code" = 1 ] || fail "cast_nilable exit was $code, wanted 1"
echo "$out" | tr '\\' '/' | grep -q "^iyi: panic: Cast from Nil to String failed, at .*/cast_nilable\.iyi:6:1:6" ||
  fail "cast_nilable panic missing or mismatched: $out"
step "nilable cast failure panics with exact message and site"

cat > "$work/cast_struct.iyi" <<'EOF'
struct Pt1
  def initialize(@x : Int32)
  end
end

struct Pt2
  def initialize(@y : Int32)
  end
end

def get_struct(cond : Bool) : Pt1 | Pt2
  cond ? Pt1.new(1) : Pt2.new(2)
end

x = get_struct(true)
x.as(Pt2)
EOF
run "$work/cast_struct.iyi"
[ "$code" = 1 ] || fail "cast_struct exit was $code, wanted 1"
echo "$out" | tr '\\' '/' | grep -q "^iyi: panic: Cast from Pt1 to Pt2 failed, at .*/cast_struct\.iyi:16:1:16" ||
  fail "cast_struct panic missing or mismatched: $out"
step "struct cast failure panics with exact message and site"

cat > "$work/cast_module.iyi" <<'EOF'
module Mod; end

class Foo
  include Mod
end

class Bar
  include Mod
end

def get_mod(cond : Bool) : Mod
  cond ? Foo.new : Bar.new
end

x = get_mod(true)
x.as(Bar)
EOF
run "$work/cast_module.iyi"
[ "$code" = 1 ] || fail "cast_module exit was $code, wanted 1"
echo "$out" | tr '\\' '/' | grep -q "^iyi: panic: Cast from Foo to Bar failed, at .*/cast_module\.iyi:16:1:16" ||
  fail "cast_module panic missing or mismatched: $out"
step "module-typed value cast failure panics with exact message and site"

cat > "$work/closure_to_c.iyi" <<'EOF'
@[Unsafe("declares a C callback API to exercise the runtime rejection of captured closures")]
lib LibC
  fun atexit(cb : -> Void) : Int32
end

c = 10
cb = ->{ c }
LibC.atexit(cb)
EOF
run "$work/closure_to_c.iyi"
[ "$code" = 1 ] || fail "closure_to_c exit was $code, wanted 1"
echo "$out" | grep -q "^iyi: panic: passing a closure to C is not allowed" ||
  fail "closure_to_c panic missing message: $out"
echo "$out" | grep -q "at ??:0" ||
  fail "closure_to_c panic missing site: $out"
step "passing a closure to C is refused with exact message and unknown location site"

DUMP=1 "$IYI" build -o "$work/cast_dump_bin" "$work/cast_union.iyi" > "$work/dump.out" 2>&1
grep -q "__iyi_raise_cast_failed" "$work/dump.out" ||
  fail "DUMP=1 did not show call to __iyi_raise_cast_failed: $(cat "$work/dump.out")"
step "DUMP=1 shows a call to __iyi_raise_cast_failed"

# ── 13. two threads panic at once and each trace is resolved whole ─────────
# std/debug's Windows reader kept the PDB, its directory, the DBI and
# `/names` streams and a module's stream in class variables: two threads
# that panicked together shared them, and one's `pdb_close` freed the
# buffers the other was walking. The reader is now one per trace. Two
# units panic in turn, each panic caught at its task's boundary so its
# thread goes on to the next while the other side's is resolved, and every
# frame either side prints must name its own function at its own line.
cat > "$work/pdb_threads.iyi" <<'EOF'
module pdbthreads

import std/debug

def left_depth3(x : Int32) : Int32
  raise "left boom" if x > 0
  x
end

def left_depth2(x : Int32) : Int32
  left_depth3(x)
  x + 2
end

def right_depth3(x : Int32) : Int32
  raise "right boom" if x > 0
  x
end

def right_depth2(x : Int32) : Int32
  right_depth3(x)
  x + 2
end

def rounds(left : Bool, n : Int32) : Int32
  caught = 0
  i = 0
  while i < n
    group do |g|
      t = left ? g.spawn { left_depth2(i + 1) } : g.spawn { right_depth2(i + 1) }
      caught = caught + 1 if t.value.is_a?(Panicked)
    end
    i = i + 1
  end
  caught
end

n = Program.args[0].to_i
left = 0
right = 0
group do |g|
  a = g.spawn(unit: :new) { rounds(true, n) }
  b = g.spawn(unit: :new) { rounds(false, n) }
  va = a.value
  vb = b.value
  left = va if va.is_a?(Int32)
  right = vb if vb.is_a?(Int32)
end
puts "caught #{left} #{right}"
EOF
# darwin names a frame by its linkage symbol (`dladdr`), so the names below
# are spelled otherwise there, and its reader holds nothing between frames
# that a thread could share; the program runs where the reader is the PDB's
# or DWARF's own.
if [ "$(uname -s)" != Darwin ]; then
  "$IYI" build -o "$work/pdb_threads" "$work/pdb_threads.iyi" > "$work/pdb_threads.log" 2>&1 ||
    fail "two threads' panics did not build: $(cat "$work/pdb_threads.log")"
  traces=40
  set +e
  "$work/pdb_threads" "$traces" > "$work/pdb_threads.out" 2> "$work/pdb_threads.err"
  code=$?
  set -e
  [ "$code" = 0 ] || fail "two threads' panics exited $code: $(tail -20 "$work/pdb_threads.err")"
  [ "$(tr -d '\r' < "$work/pdb_threads.out")" = "caught $traces $traces" ] ||
    fail "two threads' panics were not all caught: $(cat "$work/pdb_threads.out")"
  tr '\\' '/' < "$work/pdb_threads.err" | tr -d '\r' > "$work/pdb_threads.trace"
  # Each function at the line it is on in this file, once per trace, and
  # nowhere else, each frame a line of its own from its start: a frame
  # line is std/debug's one write, and `raise`'s report is one write too
  # (step 14). The frames were matched wherever they started while the
  # report went out piece by piece and two threads' tore each other's
  # lines - "  at …/pdb_threads.iyi:  at …/pdb_threads.iyi:6" then "16"
  # alone, 1 trace in 40 on Windows.
  for frame in left_depth3:6 left_depth2:11 right_depth3:16 right_depth2:21; do
    name=${frame%%:*}
    at=$(grep -cE "^[0-9]+   $name at .*/pdb_threads\.iyi:${frame#*:}(:[0-9]+)?$" "$work/pdb_threads.trace" || true)
    [ "$at" = "$traces" ] || fail "$name was resolved at its line in $at traces of $traces: $(head -40 "$work/pdb_threads.trace")"
    all=$(grep -cE "^[0-9]+ +$name( |$)" "$work/pdb_threads.trace" || true)
    [ "$all" = "$traces" ] || fail "$name was printed $all times, $at of them at its line, for $traces traces: $(grep -E "[0-9]+ +$name( |$)" "$work/pdb_threads.trace" | sort | uniq -c)"
  done
fi
# The reader back in module state is what the reach rule refuses, on
# every host, read for Windows: the module stream in a class variable as
# it was, and a reader kept between traces to save its reading.
for broken in modvar cached; do
  mkdir -p "$work/$broken/std"
  case $broken in
    modvar) sed -E 's/@mod([^_a-z]|$)/@@mod\1/g' src/std/debug.iyi > "$work/$broken/std/debug.iyi"
            want='reaches `@@mod : Pointer(UInt8)` (not Share)' ;;
    cached) awk '$0 == "    class PdbReader" { print "    @@reader : PdbReader? = nil"; found++ }
                 $0 == "      pdb = PdbReader.new" { print "      pdb = (@@reader ||= PdbReader.new)"; found++; next }
                 { print } END { if (found != 2) exit 3 }' src/std/debug.iyi > "$work/$broken/std/debug.iyi" ||
              fail "the reader this copy keeps between traces is not made where it was in debug.iyi"
            want='reaches `@@reader : (Std::Debug::DwarfResolver::PdbReader | Nil)` (not Share)' ;;
  esac
  ! cmp -s src/std/debug.iyi "$work/$broken/std/debug.iyi" || fail "the $broken copy changed nothing in debug.iyi"
  printf 'import std/debug\nputs 1\n' > "$work/$broken/main.iyi"
  path="$work/$broken:$PWD/src"
  case "$(uname -s)" in
    MINGW* | MSYS* | CYGWIN* | Windows_NT) path="$(cygpath -m "$work/$broken");$(cygpath -m "$PWD/src")" ;;
  esac
  set +e
  IYI_PATH="$path" "$IYI" build --no-codegen --target x86_64-windows-msvc -o "$work/$broken/main" "$work/$broken/main.iyi" > "$work/$broken.log" 2>&1
  code=$?
  set -e
  [ "$code" != 0 ] || fail "the reach rule let the $broken copy of std/debug build for Windows"
  grep -qF "$want" "$work/$broken.log" || fail "the $broken copy was refused, but not by the reach rule: $(grep -m1 Error "$work/$broken.log")"
done
step "two threads' panics resolve each trace whole, and the reader in module state is refused"

# ── 14. threads that panic at once print whole lines ───────────────────────
# `raise` wrote its report in eight pieces - `iyi: panic: `, the message,
# its newline, `  at `, the file, the colon, the line, its newline - and
# threads that panicked together tore each other's lines: eight units each
# panicking 200 times left 58 to 62 % of the lines on Linux and 85 to 95 %
# on Windows no whole line of any report, and 73 to 98 % of the messages
# without their own site under them.
# The report is put in a room on the stack and written in one call now.
# Eight units panic 400 times each, every panic caught at its task's
# boundary, and every line on the error stream must be a whole message or
# a whole site, every message with its own site on the line under it. The
# proof is a copy of the prelude whose `__iyi_say` writes each piece as it
# is put in the room, as the eight writes did: it must tear in one of
# three runs. darwin prints `backtrace_symbols_fd`'s frames after each
# report, each a whole line - all 15.4 million of 800 runs on macOS 26.6
# were, six to a report - in libSystem's columns, `%-4d%-35s 0x%016llx
# %s + %lu`: there those are set aside first, matched column by column
# from the line's start, so a torn piece in front of one - `4` of a site's
# line before a frame's `1` - moves the image's name off column 5 and is
# no frame, and what remains is held as everywhere else.
cat > "$work/raise_lines.iyi" <<'EOF'
module raiselines

def boom(k : Int32) : Int32
  raise "unit 0 boom" if k == 0
  raise "unit 1 boom" if k == 1
  raise "unit 2 boom" if k == 2
  raise "unit 3 boom" if k == 3
  raise "unit 4 boom" if k == 4
  raise "unit 5 boom" if k == 5
  raise "unit 6 boom" if k == 6
  raise "unit 7 boom" if k == 7
  k
end

def rounds(k : Int32, n : Int32) : Int32
  caught = 0
  i = 0
  while i < n
    group do |g|
      t = g.spawn { boom(k) }
      caught = caught + 1 if t.value.is_a?(Panicked)
    end
    i = i + 1
  end
  caught
end

n = Program.args[0].to_i
total = 0
group do |g|
  t0 = g.spawn(unit: :new) { rounds(0, n) }
  t1 = g.spawn(unit: :new) { rounds(1, n) }
  t2 = g.spawn(unit: :new) { rounds(2, n) }
  t3 = g.spawn(unit: :new) { rounds(3, n) }
  t4 = g.spawn(unit: :new) { rounds(4, n) }
  t5 = g.spawn(unit: :new) { rounds(5, n) }
  t6 = g.spawn(unit: :new) { rounds(6, n) }
  t7 = g.spawn(unit: :new) { rounds(7, n) }
  v0 = t0.value
  total = total + v0 if v0.is_a?(Int32)
  v1 = t1.value
  total = total + v1 if v1.is_a?(Int32)
  v2 = t2.value
  total = total + v2 if v2.is_a?(Int32)
  v3 = t3.value
  total = total + v3 if v3.is_a?(Int32)
  v4 = t4.value
  total = total + v4 if v4.is_a?(Int32)
  v5 = t5.value
  total = total + v5 if v5.is_a?(Int32)
  v6 = t6.value
  total = total + v6 if v6.is_a?(Int32)
  v7 = t7.value
  total = total + v7 if v7.is_a?(Int32)
end
puts "caught #{total}"
EOF
mkdir -p "$work/piecewise/iyi"
cp src/iyi/*.iyi "$work/piecewise/iyi/"
awk '$0 == "  return fill + take unless last || fill + take == 4096" { found++; next } { print } END { if (found != 1) exit 3 }' \
  src/iyi/prelude.iyi > "$work/piecewise/iyi/prelude.iyi" ||
  fail "the report's room is not kept until its last piece where it was in prelude.iyi"
path="$work/piecewise:$PWD/src"
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT) path="$(cygpath -m "$work/piecewise");$(cygpath -m "$PWD/src")" ;;
esac
"$IYI" build -o "$work/raise_lines" "$work/raise_lines.iyi" > "$work/raise_lines.log" 2>&1 ||
  fail "the panicking units did not build: $(cat "$work/raise_lines.log")"
IYI_PATH="$path" "$IYI" build -o "$work/raise_lines_piecewise" "$work/raise_lines.iyi" > "$work/raise_lines.log" 2>&1 ||
  fail "the panicking units did not build on the piecewise copy: $(cat "$work/raise_lines.log")"
rounds=400
darwin=0
[ "$(uname -s)" = Darwin ] && darwin=1
# stdin, DARWIN -> torn, unpaired, frames: lines that are no whole line of
# a report, reports whose message has not its own site on the line under
# it, and the frame lines set aside (when DARWIN is 1).
count_lines() {
  awk -v reports=$((8 * rounds)) -v darwin="$1" '
    # `%-4d%-35s 0x%016llx %s + %lu`: the frame number and its padding in
    # columns 1-4, the image from column 5 padded to 39 (the names here
    # are shorter than 35), then the address and the symbol.
    function frame(l) {
      return substr(l, 1, 4) ~ /^[0-9]+ *$/ && substr(l, 5, 35) ~ /^[^ ]+ *$/ &&
        length(substr(l, 40, 20)) == 20 && substr(l, 40, 20) ~ /^ 0x[0-9a-f]+ $/ &&
        substr(l, 60) ~ /^[^ ].* \+ [0-9]+$/
    }
    darwin && frame($0) { frames++; next }
    { line[++n] = $0 }
    END {
      torn = 0; pairs = 0
      for (i = 1; i <= n; i++) {
        if (line[i] ~ /^iyi: panic: unit [0-7] boom$/) {
          k = substr(line[i], 18, 1) + 0
          if (i < n && line[i + 1] ~ ("^  at .*/raise_lines\\.iyi:" (k + 4) "$")) { pairs++; i++ }
        } else if (line[i] !~ /^  at .*\/raise_lines\.iyi:[0-9]+$/) {
          torn++
        }
      }
      print torn, reports - pairs, frames + 0
    }'
}
# The frame match itself, on every host: a frame as darwin prints it is set
# aside, and the same frame behind a site's `4`, behind a message, or
# behind the `  at ` a site starts with is a torn line, not a frame.
f='1   raise_lines                         0x00000001025aa8f4 ~procProc(Int32)^raise_lines.iyi:20 + 16'
set -- $(printf '%s\n' "$f" "4$f" "unit 3 boom$f" "  at $f" | count_lines 1)
[ "$1 $3" = "3 1" ] || fail "the frame match set aside $3 of 4 lines and called $1 torn, wanted 1 and 3"
report_lines() { # binary -> torn, unpaired, frames
  set +e
  "$1" "$rounds" > "$work/raise_lines.out" 2> "$work/raise_lines.err"
  code=$?
  set -e
  [ "$code" = 0 ] || fail "the panicking units exited $code: $(tail -20 "$work/raise_lines.err")"
  [ "$(tr -d '\r' < "$work/raise_lines.out")" = "caught $((8 * rounds))" ] ||
    fail "the panicking units' panics were not all caught: $(cat "$work/raise_lines.out")"
  tr '\\' '/' < "$work/raise_lines.err" | tr -d '\r' | count_lines "$darwin" > "$work/raise_lines.count"
  read -r torn unpaired frames < "$work/raise_lines.count"
}
for try in 1 2 3; do
  report_lines "$work/raise_lines"
  [ "$torn" = 0 ] && [ "$unpaired" = 0 ] ||
    fail "run $try: $torn lines on the error stream were no whole line of a report and $unpaired of $((8 * rounds)) messages had not their own site under them: $(head -20 "$work/raise_lines.err")"
  # Every darwin report prints its frames: none set aside is a format the
  # match no longer knows, not a clean run.
  [ "$darwin" = 0 ] || [ "$frames" -ge $((8 * rounds)) ] ||
    fail "run $try: $frames frame lines were set aside for $((8 * rounds)) reports: $(head -20 "$work/raise_lines.err")"
done
caught=""
for try in 1 2 3; do
  report_lines "$work/raise_lines_piecewise"
  if [ "$torn" != 0 ] || [ "$unpaired" != 0 ]; then
    caught="$torn torn lines and $unpaired unpaired reports in run $try"
    break
  fi
done
[ -n "$caught" ] || fail "the copy writing the report piece by piece printed whole lines in 3 runs of $((8 * rounds)) panics"
step "eight units' panics print whole lines, each message with its site (the piecewise copy: $caught)"

echo "panics gate: every step held"
