# iyi Garbage Collector Design

**Status:** Stages 1 to 7 and 9 built, and **the collector is the
default allocator on POSIX**: a plain build allocates from the arena,
collects under its own allocation-pressure trigger, and hands memory back.
The flip followed the measurement below. `-Dgc_none` opted out to the bump
pointer, `-Dgc_boehm` to libgc; the compiler of 0.23.0 refuses both, and
`-Dheap_partitions`, by name. Stage 4 is the stop-the-world over kernel
threads the runtime has (`src/iyi/thread.iyi`, the section below); Stage 7
is the parallel marker on helper threads; Stage 9 is the mark beside the
program, on the compiler's write barrier, with two stops of tens of
microseconds where the mark was one stop of milliseconds (the section
after Stage 4's). The heap's footprint follows the live set: a one-word
header, size classes eight bytes apart, pages handed back to the kernel
by the sweep and taken up again by the carve, and Go's two answers to
a mutator outrunning the mark - allocate black, and assist (the section
after Stage 9's). Stage 8 is the sweep beside the program: in slices,
by the helpers after every collection and by an allocating thread only
for the slice it needs (the section after the footprint's). Stage 10
is design.

Stage 6: the sweep. One walk over every carved chunk, a white object's chunk
goes back on its class's free list, a black one survives and is repainted white
for the next cycle. Large objects walk their own list with `next` read before
the node is released. The proof is reuse rather than a counter: 300 objects
nothing references, collect, 300 more allocations, and 299 of them come back
from addresses the sweep reclaimed. A rooted object keeps every byte, comes out
white, and its chunk is not handed out again.

Finalizers are not built, and not for lack of time. Nothing in this language
defines a finalizer, there is no `def finalize` anywhere in `src/iyi` or
`samples/iyi`, so a finalizer queue would be a mechanism no program could put
an entry in. Weak references waited on the same answer until `std/weak_ref`
gave them a user, and are built now (Stage 6's third item, below). Statistics
are the honest subset, counted as the walk goes: chunks swept, chunks kept,
bytes freed, collections run.

Stage 5: the mark phase. Roots go gray through Stage 3's walker, a queue in its
own mapping drains, each object's payload is scanned to the bound its size
header carries, and what is still white when the queue empties is unreachable.
The object header is real now, and it is one word: with `P` the pointer a
program holds, `P-8` is the mark word - colour, flags, and the `type_id`
in its high half - and `P` the user data. The size is the chunk's, which
the arena knows (the section on the heap's footprint, below, says what
the three-word header it replaced cost).

Marking is **precise for typed objects and conservative for the rest**.
Codegen stores the `type_id` into the header at the allocation site
(`allocate_aggregate`), the mark loop binary-searches the embedded layout
table (`__iyi_gc_layouts`) and scans exactly the offsets the `TypeLayout`
names, so an integer field holding an address retains nothing through a
typed object. A zero id — a `Pointer(T).malloc` buffer, a closure
environment — and an id the table does not carry both word-scan
conservatively, which is what Boehm does in production and errs in the
safe direction: a false positive retains a dead object, only a false
negative frees a live one. `bench/mark_exercise.sh` proves the precision
differentially and proves the check fails when the lookup is disabled.

The stack is conservative too, and an optimised build decides what is on
it. Three ways a dead structure stayed marked were measured and closed. A
helper the top level called once was inlined into `__iyi_main`, whose
frame lives as long as the program, and its array spilled to a slot of
that frame nothing wrote again: 312 MB stayed marked through three
`GC.collect` under --release, where a debug build freed it all. The
compiler keeps a call the top level makes once out of line
(`keep_call_out_of_main`, codegen/call.cr). The collector's own
frames are built over what earlier, deeper calls left on the stack, so a
slot one of them never wrote held a returned helper's 32 MB array:
`IyiMark.collect` zeroes 2 KiB of dead stack first, as Boehm's
`GC_clear_a_few_frames` does, from its caller's frame: it is always
inlined, so no frame of the collection's own sits above the zeroed
stretch. Out of line, its frame grew to 160 bytes when the stopper's
priority became two thread-locals, and its lowest word, which nothing
writes, kept the same 32 MB on Windows under LLVM 20.1.7. And
`__iyi_main`'s frame is laid over the stack the loader ran on before
`main` - dyld left 2,209 words
down to 21,696 bytes under it on macos-15, Linux x86_64's start 5,352
bytes deep - so a slot of it the program never wrote held the loader's
word: on macos-15 four bytes dyld wrote, beside an `Int32` the top level
left at 4, made a word inside a 64 MB string, and
bench/concurrency_exercise.iyi's rendezvous check found 61 MiB kept in
25 runs of 40 on one runner. `main` enters the program through
`__iyi_enter`, which zeroes the 64 KiB under itself before
`__iyi_main`'s frame is made. Two cases stay open, both
measured. A helper inlined into a top-level *loop* can leave its last
pass's structure in that frame (156 MB after a two-pass loop of the same
helper), because keeping calls in a loop out of line cost a loop of a
small function 2.6 times its time (613 ms against 240). And a debug
build's own `collect` frame sits above the zeroed stretch, where a
stale word kept the 32 MB. `bench/root_exercise.sh` checks the first two
closed cases in its --release run, and the third with a top-level array
the program never writes, which reads zero plain and --release and holds
the loader's words in a copy of the prelude that zeroes nothing.

Stage 6 sweeps what this stage decided, and the collector runs *itself*: an
allocation-pressure trigger in the allocator's one funnel runs a collection
when the bytes allocated since the last one cross the budget, and the budget
after each collection is twice what survived it, floored at a MiB — churn
against a small live set collects often, against a big one rarely, and a
program under a MiB never pays. `bench/collect_trigger.sh` proves it with
nobody calling `collect`: the heap stays bounded, a rooted survivor and a
parked fiber's only reference both live through triggered collections, and
the checks fail when the trigger or the budget growth is removed. The
trigger's steady state is also what turned the freed-chunk check into the
mark word's FREE flag: the free-list walk this design called "fine until a
profile asks" made every sweep quadratic the day one did, 106 seconds of
exercise against 0.1 after the flag.

The heap breathes in both directions now. A sweep that finds an arena with
no live chunk hands the whole mapping back to the kernel — the class's
free list stripped first, the arena unlinked from the heap's own walk,
then the `munmap` — with one warm arena per class kept as the cushion
that spares a spike-then-idle program the mmap on its next allocation.
A class nobody has refilled for three collections and a second is
past needing one: its cache lets the empty arena go, and its idle pages
go cold whatever the warm budget (`IyiMark.class_idle?`).
And the pauses have numbers rather than adjectives: a collection times
itself on the kernel's own monotonic clock (a raw syscall on Linux into a
page of the collector's own, libSystem's `clock_gettime_nsec_np` on
darwin), and `last`/`max`/`total` ride the statistics.
`bench/collect_trigger.sh` holds both: a 64 MiB spike's arenas go back
when the root drops — the check fails by name when the scavenge is
disabled — and the pause line is printed from a real run, reported
rather than asserted because a budget would be a number the gate made
up.

The default-allocator question now has its measurement (`bench/gc_default.py`,
release builds, best of five, worst peak RSS of the same five). The columns
are the arms that script passes *today*: the flip below renamed both of the
first two — what was `default` when this was measured is `-Dgc_none` now, and
what was `-Dgc_iyi` is the default — so the header said, for a while, to run
a flag the script no longer has:

| workload | default (the collector) | `-Dgc_none` (the bump pointer) | `-Dgc_boehm` |
|---|---|---|---|
| arithmetic (no allocation) | 0.039 s / 15 MiB | 0.038 s / 15 MiB | 0.046 s / 15 MiB |
| live set (8M-element array) | 0.017 s / 84 MiB | 0.018 s / 66 MiB | 0.018 s / 74 MiB |
| churn (512 MiB, ~64 B live) | **0.048 s / 15 MiB** | 0.125 s / 551 MiB | 0.091 s / 15 MiB |
| string churn (40k rebuilds) | **0.218 s / 34 MiB** | 0.387 s / 767 MiB | 0.257 s / 15 MiB |

The owned collector wins or ties every time column and holds RSS at the live
set where the bump pointer holds it at the garbage. The first reading was not
this one: the live-set row started at 0.187 s, ten times the bump pointer,
and the cause was the header having no way to say *atomic* — a 32 MiB
`Array(Int32)` buffer was word-scanned at every triggered collection.
`ATOMIC_FLAG` (mark-word bit 3, set where `clear` is false, carried across
`realloc`) is the fix, and it is Boehm's own contract: `GC_malloc_atomic`
memory is never opened. **The flip followed:** with the table above as the
evidence and every stage gated, the default moved to the collector, and
the doors out are `-Dgc_none` and `-Dgc_boehm`. The selection lives in two
places that must agree — the prelude's allocator seam and
`Program#iyi_gc_arena?` in the compiler — and both name each other.

Stage 1: the artifact carries a pointer map per type it owns (`.iyimod` format
v43, `Layouts` section 64), and the object header and its CAS-safe mark word
exist and are tested as a unit. Stage 1's own tasks 3 and 4, work distribution
and write barriers, are design here and deferred to Stage 6 by their own text;
they were not built.

Stage 2: a size-class arena allocator — the default's, since the flip — on
Linux x86_64 and aarch64 and on darwin. Size classes to 16 KiB, 16 MiB
arenas, free lists, large objects by their own mapping and released with
`munmap`, and the two properties Stage 3 needs: a pointer resolves to its
arena and class, and the arena list walks. On Linux it costs no symbol and
no library — mmap and munmap are raw syscalls — and on darwin it costs
libSystem's `mmap`/`munmap`, named in the floor's list with the flip as
the reason.

What it does not do yet: Windows and wasm32 keep their existing
allocators — the first's memory diagnosis (the prelude memset's stride)
retired after thirty-six clean builds of CI's twenty-run watch, which is a
gate now; the second has no mmap and its watermark arena is a separate
design.
Threads, and with them Stages 4, 7, 8 and 9, were waiting when this was
written; the sections after the next one are their account.

## What the staging above got wrong, and what the rebase onto 0.6.0 corrected

This plan was written assuming iyi has threads and fibers, and when the first
three stages were built it had neither. That half inverted while the work was
in flight: 0.4.0 shipped structured concurrency — a cooperative scheduler,
`spawn`/`group`, `Channel`, 256 KiB mmap'd fiber stacks in
`src/iyi/concurrency.iyi`. Threads are still absent, and III.9's reason
stands.

What that does to the stages, restated against the tree as it is:

* **Stage 3's fiber enumeration is closed.** The scheduler keeps an
  all-fibers registry — its wait queues could not serve the walk, since a
  channel-parked fiber lives in the channel's own nodes — and
  `each_fiber_root` scans every suspended fiber from its saved stack
  pointer to its stack top; the running stack's own scan caps at the
  current fiber's top rather than the thread base, because the gap
  between the two mappings is unmapped. `bench/root_exercise.sh` holds
  it both ways: an address held only on a suspended fiber's stack is
  found, and a prelude with the fiber walk removed exits 1 at that
  check's own name.
* **Stage 4's thread suspension is built**, because there are threads to
  suspend: `IyiThread.start` is a kernel thread in the runtime, a
  collection takes the runtime lock and stops every other thread by
  signal, each stopped thread's registers and stack are roots, and
  `bench/thread_exercise.sh` holds it — the section "Threads in the
  runtime, and the stop" below is the account. Register capture, the
  part that was real with one thread, had moved into Stage 3; the
  stopped threads' capture is the same spill, written by the handler.
* **Stages 7 and 8**, parallel marking and concurrent sweeping, are the
  reason the owner chose to own a collector, and they wait on nothing
  now: the threads exist, the mark word is CAS-safe on the prelude's own
  `Atomic`, and the header already reserves its bits. The thread
  exercise's price table is their case — eight threads idle through
  every pause a single thread sweeps.
* **Stage 9** is conditional on measuring Stage 7.

This is worth stating plainly rather than leaving the plan to read as ten
achievable steps: the collector can reach a working single-fiber
mark-and-sweep today, a fiber-aware one after Stage 3's registry walk, and
the parallelism the decision was made for arrives after threads do.

So the point of no return, Stage 5, is still ahead.

**What a thread costs is now measured, before the design that needs one
is written** (`bench/thread_floor.iyi`, driven by `bench/thread_floor.sh`,
in CI beside the dependency floor with its aarch64 arm under emulation).
III.9's fear was exact: a scheduler that reached for pthreads would put
libc back on the link line. So the probe reaches for the kernel instead —
`clone` with the thread flags onto a stack of the program's own mapping,
the child's whole life inside the asm, `futex` on the tid word the kernel
clears at exit for the join — and the binary keeps the floor: the five
C-template names and nothing else, plain and release, and the aarch64
object is as empty as any sample's. The stop-the-world is the same
probe: `rt_sigaction` with the kernel's own four-word struct (a
two-instruction `rt_sigreturn` restorer on x86_64, the vdso's on aarch64),
`tgkill` to every thread, a handler that counts itself in, parks on a
futex, and counts itself out on one wake. That is Stage 4's mechanism
entire, and the part between the two counts is in the probe now too:
the handler reads the interrupted thread's sp and pc out of the
`ucontext` — the kernel's on Linux, at 160/168 on x86_64 and 432/440
on aarch64 past the 128-byte sigmask; libSystem's on darwin, through
the mcontext pointer at 48 to sp at 264 and pc at 272 — and asserts
the sp is on that thread's own stack, because a context that is not
the thread's would scan the wrong stack and root nothing; the driver's
third failure proof moves one offset by a word and every handler says
so. Stage 3's register capture, generalised to the thread that did
not ask. The handler also records how far below the interrupted sp it
ran, and that number is a design input: 5.7 KB on x86_64 Linux and 4.7
KB on aarch64 Linux (the kernel's frame carries the vector state), 1.2
KB on darwin. A signal lands on whatever stack the thread is on, and a
scheduler thread is on a fiber's 256 KiB mapping most of the time, so
Stage 4 either keeps 8 KB above every fiber stack's guard page spare
for the frame or gives each scheduler thread a `sigaltstack` — one
more name on darwin, a syscall on Linux — and the number says the
first is affordable.

The numbers, release build, 20 cores, 200 rounds, threads spinning the
whole time (the case a stop has to handle; a parked thread is the easy
one): stop 1 thread best 2.1 µs / mean 2.3 µs; 4 threads 5.0 / 5.9 µs; 8
threads 8.2 / 11.5 µs; 16 threads 22 / 31 µs; 64 threads 84 / 139 µs
with a 0.6 ms worst. Resume: 0.6 / 0.8 µs for 1 thread, 2.9 / 4.0 µs
for 4, 4.3 / 36 µs for 8, 11 µs best but 0.42 ms mean for 16, and 6.4
ms best / 11.9 ms mean for 64. The shape is the finding. Below the core
count the pause is a signal per thread, roughly a microsecond each. Past
it the stop stays bounded, because a handler that parks gives its core
up and the next signalled thread runs its handler on it at once; the
resume is the timeslice, because every woken thread goes straight back
to spinning and the last one to count itself out waits for the kernel's
scheduler to reach it — the same shape darwin's section below reads off
XNU's quantum. (A first reading put the milliseconds on the stop and
called the resume one wake: the release probe's `xchg` store had
clobbered the register its counters were zeroed from, so no thread
parked; CHANGELOG.md's Fixed entry has the instruction.) Two decisions
follow for Stages 4 and 7: marking workers never exceed the core count,
and the mutator side is M:N with M bounded the same way, or a resume is
milliseconds by construction.

The first run had no thread pointer at all — no `CLONE_SETTLS` — and the
child still ran compiled iyi code (a `fun`, atomics by inline asm,
syscalls), so the compiler emits nothing thread-relative for a body that
neither allocates nor raises. That located the real first cost of
threads, which is not the thread: `IyiScheduler.current`, the poller fd,
the arena's free lists and the collector's own state are all class
variables today, one thread's globals. The second run answered where
per-thread state can live, and it is the language's own
`@[ThreadLocal]`, on the floor. The compiler now emits such a variable
local-exec outright — one `%fs:`-relative or `tpidr_el0`-relative load at
a link-time offset, inside the `noinline` address accessor the compiler
keeps for every thread-local so a fiber that changes threads never
reads a cached address — because a program iyi links is always an
executable; the general-dynamic default was relaxed to the same
instructions by the linker but left `__tls_get_addr` undefined in the
dynamic symbol table, a name the floor counts for a call never made,
and that name is gone. The probe lays out each thread's block the way a
static libc's startup does: PT_TLS found by walking the program headers
from `__ehdr_start`, the initialised image copied, the rest zero, the
pointer placed by the ABI's variant (below the block with a self-pointer
at `%fs:0` on x86_64, above a 16-byte control block on aarch64) and
handed to `clone`. Every thread then saw the image's initialiser in its
own copy and its own tid in its own slot for the whole run, the main
thread's slot survived them all, and dropping the one flag bit — the
driver's failure proof — makes every thread share the main thread's
block and the program name the clash. So a thread-local class variable
is the mechanism, and the runtime's cutover is a spelling — but not the
one this paragraph first wrote. Every scheduler field its own
`@[ThreadLocal]` costs a `noinline` accessor call per field per entry
(the touch line above: three times a class variable's), and it puts the
run queue's head in a TLS block the root walk cannot see. **The
scheduler is cut over now, the other way:** every field lives on one
`IyiSchedulerState` — the running fiber, the run queue, the sleep and io
lists, the poller and its buffer — and one `@[ThreadLocal]` pointer
names the thread's own, Go's `g`. An entry pays one accessor, then
plain loads; the object roots itself the way the fibers do, on a global
list every state is linked to when it is made, so the walk that scans
the image's data reaches it and the thread-local is a cache of a
pointer the globals already hold. `bench/collect_trigger.sh` holds
that: the state lives through 64 triggered collections with nothing on
the stack naming it, and the proof unlinks the list and reads the
sweep's own free flag off the chunk. The price, measured by
`bench/defer_cost.sh` (a `defer` reaches `IyiScheduler.current` twice):
about 8 ns per defer against about 5, the accessor's two calls, and
one `mrs TPIDR_EL0`/`%fs:` load in the whole scheduler where there were
none. **The allocator is cut over the same way.** `IyiHeap` is a cache
per thread and a centre everything shares: the cache is one page a
`@[ThreadLocal]` address names, laid out as the old directory was (a
free-list head and a fill arena per class) and linked on `@@caches`
for the scavenge; the centre is the class lists the sweep fills, the
arena list and the large list, behind one spin lock on the prelude's
`Atomic`. The fast path — pop the cache, or carve the cache's own
arena — takes no lock and touches no shared word; a cache that runs
dry takes the centre's whole list for the class under the lock (one
pointer swap; a bounded batch is the fairness a two-thread profile may
ask for, not guessed); `free` goes to the caller's own cache, because
a grow-by-doubling loop that sent it to the centre paid two lock
cycles a step and measured 61 ns an alloc+free pair against 27; the
sweep links an arena's white chunks as it walks and splices them to
the centre under one take of the lock, and pause totals in
`bench/collect_trigger.sh` fell from 86 ms to 70 ms over 87
collections with the batching. The price of the split, on
`bench/arena_exercise.sh` which now measures release builds too: 4 ns
to 6 ns an allocation in release (the one `%fs:` load), 23 ns to 27
in a plain build (one call). **And a Stage 4 design input this
decides:** a thread stopped while it holds the heap lock — inside a
refill, a carve that maps, a large free — deadlocks the sweep that
needs it, so the stop handler must not park a thread holding it; the
lock word is the thread's own to check, and a held lock defers the
park to the release. Go's "no preemption inside mallocgc", arrived at
from the other end. What is still one thread's is the trigger's
`allocated_since`, a class variable every `take` adds to; it becomes
a per-cache count folded at the collection, and that waits for the
thread that would race it. The other absence
is closed: the prelude has `Atomic(T)` now (`src/iyi/atomic.iyi`, SPEC.md
III.4.10), built for the probe as its first caller and gated by it —
`get`, `set`, `add`, `sub`, `swap`, `compare_and_set` on the four
arithmetic integers, sequentially consistent and nothing else, the
compiler's `atomicrmw`/`cmpxchg` rather than asm, and no name on the
floor. The mark word's CAS is `compare_and_set` on a `UInt64`, and every
shared counter is an `add`; what Stage 7 measures decides whether a
weaker verb is ever added.

**Threads in the runtime, and the stop — Stage 4, built.** The probe's
mechanism is `src/iyi/thread.iyi` now: `IyiThread.start { }` is a
kernel thread — raw `clone` onto a mapping of its own with a guard
page and a TLS block laid out from PT_TLS on Linux, `pthread_create`
on darwin — and `join` is the futex on the tid word the kernel clears,
or `pthread_join`. A thread gets a scheduler state and a heap cache on
first touch, so it spawns fibers and allocates without a lock, and it
is not a task: no group owns it and nothing cancels it, and what
crosses threads is what `Share` lets a thread's block capture -
`Atomic(T)`, a `Mutex(T)`, immutable values, and since SPEC.md III.4.13
a `Channel(T)` of `Share` values. III.4.13's pool is threads of this
kind: the workers parallel tasks run on are `IyiThread`s the runtime
starts, so the stop below takes them as it takes any thread. A Linux
program that calls C itself gets `pthread_create` on the same mapping
instead, and `pthread_join`, because C on a raw clone runs without
libc's thread state (SPEC.md III.4.11, issue #158); the thread names its
own tid and links its own line, darwin's order.

A collection takes the runtime lock first, so no thread it stops can
be holding it; then signals every other registered thread and waits
for each to count itself in. The handler copies the interrupted
general registers out of the ucontext onto the thread's line, records
sp and pc, and parks — on a futex, the kernel's on Linux and libSystem's
on darwin — and the collector scans each stopped thread's spill and its
stack from that sp to the top of whichever mapping holds it, the
thread's own or a fiber's, found by asking every fiber. Two threads are
not parked where they stand, and both are the Go rule this document
reached from the allocator's side: one inside `IyiHeap.take` — between
reading a cache list's head and popping it, a stop would leave a chunk
claimed by nobody the sweep could then unmap — finds the handler
leaving a request on its cache page and parks itself on the way out,
spilling its own callee-saved registers; and one spinning for the
runtime lock parks inside the spin, where it holds nothing.
`SA_RESTART` restarts the syscalls a stop interrupts, and the poller
already read EINTR as a wakeup with no news. A thread's last act
returns its cache to the centre, lets its fill arenas go, and leaves
the list a stop walks; the stop that began before it left waited for
it. Its first act is the mirror, and the platforms differ there. On
Linux the line is linked, the tid in it, before `clone` returns, and a
stop that signals the thread before its first instruction finds the
line by that tid. On darwin a thread links its own line, after its
first touch of a thread-local: dyld makes a thread's thread-locals
there, one `calloc` of the image's block, and the stop's handler reads
two of them (the line and the heap's cache). Linked by its parent
before `pthread_create`, a thread could take the stop's signal inside
that `calloc`; the handler's read made the block again and took the
lock the interrupted call held, and on macOS 26.6 (the M2 Pro)
libplatform killed the process ("Trying to recursively lock an
os_unfair_lock") - `bench/thread_exercise.sh`'s switching program in 5
runs of 130, and threads born beside a thread collecting in a loop
(its step 7d) in 19 of 20, each inside 4 s. No stop names a darwin
thread before that touch now, and the handler is never the one to make
the block. The thread counts its line where it links it, too: counted
by its parent, a thread yet to link was one a stop's count held and its
walk never found, and a collection in that instant released nobody,
cleared the counts the last release's threads leave by, and left the
next stop waiting for them for good - 3 hangs in 276 plain runs of
`bench/std_gc_exercise.iyi` on the M2 (step 7j makes the instant at
will). Linux's block is mapped and copied by the parent before
`clone`, and its thread-locals are loads that allocate nothing;
Windows' stop runs no code on the thread it suspends, and the loader
hands a thread its TLS array when it creates it. A thread's stack top,
which bounds the scan of its stack, is the other thing a stop needs
before the thread holds anything: the parent writes Linux's before
`clone`, and a darwin thread writes `pthread_get_stackaddr_np`'s as its
first store. It wrote it after `IyiStackGuard.install`'s allocation,
and a stop in between scanned that stack from sp up to 0: the eager
sweep in `GC.collect`'s pause freed the thread's first chunk, the
thread's stores into it wrote over the free batch it went onto, and the
centre's next pop faulted - 13 runs of 342 of step 7d on macos-15's
three cores, before the thread-local fix as after it.

What the build found, and what it decided. The trigger's count moved
off the class variable onto the centre's atomic, folded per cache
every 64 KiB, and the decision to collect is made twice — on the count
as seen, and again under the lock, because two threads cross the
budget in the same instant and the second must not collect a heap the
first just swept. A whole-list refill let one of eight threads take
every chunk the sweep freed and the other seven carve, and the heap
and every sweep grew with it; the centre keeps a class's chunks as a
stack of the sweep's own per-arena batches now and a refill takes one.
And a budget floored at a MiB met eight allocating threads as 4,000
collections a second, each a stop of eight and a sweep of eleven
arenas, 300 µs where one thread's was 15: **the budget was floored at
half of what the sweep walked**, so a collection cost a bounded
amount per byte allocated however many arenas the threads carved —
the single-thread gates kept their arithmetic exactly (64 MiB of churn
is 64 collections), and eight threads went from 634 ns an allocation
to 239. The lazy sweep took that floor out again (its feedback took
binary trees' heap to 160 MiB for 3 MiB live), and the budget is the
mark's live bytes times the growth, floored at 4 MiB. The stop's own
cost is the floor's table: 22 µs for seven threads, 7% of the pause.
The frame question was answered by use
rather than by a mechanism: the handler runs on whatever stack the
thread is on, a 256 KiB fiber stack included, and the probe's 5.7 KB
frame is what a fiber has to have spare above its guard page when a
stop lands. The exercise's fibers take stops on their own stacks. A
`sigaltstack` per thread — a syscall on Linux, one name on darwin —
is the answer if a program's fiber is ever that deep, and it is not
built ahead of one.

`bench/thread_exercise.sh` holds it, plain and release, on Linux and darwin:
eight threads allocating from their own caches while collections run from
whichever crosses the budget, each holding a live list in nothing but its own
frames through those collections and finding it intact by checksum and by the
sweep's own free flag (after one explicit collection with every worker spinning
on its list, and after twenty bursts of churn), each running fibers of its own
with a parked one holding an object's only reference, then twice the core count,
clamped to 9 to 32 threads; the floor read off the binary, five names on Linux;
and the failure proof removes the thread-root walk from a copy of the prelude and
the spinning threads' lists are swept out from under them by name. CI's cross-run
job runs the aarch64 build of `bench/thread_exercise.iyi` under emulation, which
this script does not do. The price, release, 20
cores: 76 ns an allocation with one thread, 162 with four, 268 with
eight — wall time per allocation per thread, every pause included,
which is what Stages 7 and 8 exist to bring down: every thread stands
still for a sweep one thread runs.

**The mark runs beside the program, on the compiler's write barrier —
Stage 9, built, and Stage 7's other half.** The parallel marker made a
mark of a million nodes 6 ms on twenty cores; it was still a stop of 6
ms. The stop is two now, and neither is the mark. The first, on the
triggering thread under the runtime lock: the world stopped, the roots
grayed onto the pool, a byte raised (`__iyi_marking`), the helpers
woken, the world resumed — 15 to 35 µs, roots and nothing else. The
helpers drain beside the program. The second, on helper 0 once every
helper found the pool empty: every thread's barrier stack flushed, the
roots again, and what those found drained; then the scavenge, the
sweep's beginning, the budget, and the byte lowered.

What the program does between the stops is what the barrier is for.
Codegen wraps every store that can put a heap pointer into heap memory
— an instance variable, a class variable, an ivar initialiser, a tuple
element, a `Pointer#value=` (which is what `Pointer#[]=` and every
collection's store come to), a C struct's field, a closure's captured
variables, its parent and its `self` — in a
test of the byte and, while it is up, a call after the store with the
destination's words: each heap pointer among them is grayed and queued
on the storing thread's own stack (Dijkstra's insertion barrier, done
by re-reading the destination rather than by passing the value, so one
shape serves a word and a struct alike). Stores into stack slots — an
`alloca`, or a field or element of one, walked through the casts and
GEPs codegen puts between a local and its parts — are not wrapped: the
stack is rescanned at the second stop. The test is a byte load and a
branch, and `bench/defer_cost.sh` still reads 15 ns a defer; a store
under a running mark pays the call. Objects born under the mark are
born gray and queued the same way, and a `realloc`'s copy is shaded
whole. The bracket around a store — a depth counter on the thread's
cache page, the same one the allocator uses — is what keeps a thread
from being parked between a pointer store and the barrier that shades
it, or the second stop's rescan could miss what the store just put
into a black object.

Two things the second stop found, and what it does about them. A
pointer a thread loaded from a white object into a register is a
whole structure the marker never reached — 200 000 nodes of a chain,
2 ms walked inside the stop — and what the program published between
the helpers finding the pool empty and the stop can be as large. So
the stop looks before it drains: a white root, or a pool past sixteen
batches, and it resumes the program, marks beside it once more, and
stops again, up to eight times — Go's mark termination makes the same
check and the same retreat. What the last stop still finds is drained
alone: waking fifteen helpers inside a stop cost 0.1 to 1.5 ms of
scheduling for the thousand entries they were woken for.

Three things the build corrected. A program that never started a
thread had a main thread with no line, so a helper's stop stopped
nobody and swept beside it; the trigger registers the main thread
before its first concurrent collection, before the lock, because
registering takes it. The pool's page was made by whichever thread
reached it first, and with the helpers started before the stop, two
threads reached it at once and counted ready on different pages; the
collector makes it before the first helper exists. And a mark-worker's
32 MiB stack, touched at one end, was given a transparent huge page at
its first touch: 2 MB resident per worker for 4 KB used, 34 MB across
sixteen, so the stacks refused huge pages by `madvise` - and begin at
64 KB now and grow, the footprint section says.

And one thing a fuzz of `std/semantic_version` found after. The program
frees a large chunk itself when `realloc` outgrows it, under the lock,
and that unlinked the node and unmapped it at once. The helpers walk
the large list without the lock - `containing_large`, for every scanned
word no arena holds - and may have the chunk grayed and queued: a helper
read the unmapped node's link and faulted, in one run of four of a
program joining a 4 MB string beside a mark over 200,000 versions. Under
a mark the chunk stays mapped and listed now, and the sweep after the
mark frees it; the look at the flag is under the lock the mark raises
and lowers it under. `bench/concurrent_mark.sh` outgrows blocks under
marks, requires each still listed while the mark runs and each freed
after, and its proof removes the look.

And one thing a server on every core found (#149). The mark's workers -
the helpers, the collector, a mutator's assist - count themselves in and
out of one word, and a drain ends when it reads zero with the pool
empty. Each round also *stored* that word as it began: `mark` 1, the
first stop 0, the second stop 1, the remainder round 0. The remainder
round runs beside the program when the second stop retreats, and
assists run there too: an assist counted in before the store had its
one wiped, and its own -1 afterwards took the count below zero, where
it never reads zero again. Every helper spun in `drain`, `@@collecting`
stayed up, no collection ran again, and the heap of an API server on a
twelve-vCPU Windows VM grew until the machine ran out, at eight and
twelve workers and never at four. Windows' release is a `ResumeThread`
per thread and then a wait for every thread that parked at the stop,
and the threads resumed first allocate all the while; Linux's is one
futex wake, and twenty runs of fifteen seconds of the server's shape at
twelve workers here (`bench/mark_stall.iyi`, 1,588 second stops
retreated) never stalled. The stores hid most of it besides: an assist
whose -1 landed after the drains had ended left a count the next stop's
store wrote over. A copy of the prelude that paused 200 µs before the
remainder round's store saw 253 assists begin inside the pause over 22
rounds, the count 1 to 6 before the store, and no stall; with each of
those assists held until the store had landed, it stalled at its 39th
collection with the count at 2^64 - 8, ten helpers holding permits and
none done - the issue's nine helpers in `drain`, one from
`remainder_round`.

The count moves by one now and nothing stores it. Every round starts
from the zero the last one ended at, because its drainers are waited
for and a stop waits out every assist; the remainder round counts
helper 0 in by one before the permits open, as `mark` counts the
collector. Reviewing every store and permit found one more: helper 0
read the generation it waits past next after letting the collection
go, so a mark another thread began in between was one it waited past,
and with one helper nobody drained it. It reads the generation before
the lock is let go. And Windows showed one more, in the same place:
`@@collecting` fell after helper 0 released the threads, and on a
four-core runner the eight released workers took helper 0's cores, so
they allocated with no mark to assist and no trigger to cross - 19,745
slices turned away by `pressure`, the count since the last collection at
334 MB against a budget of 4.3; the server's shape had its watchdog end
3 to 7 runs of 8 there, on master and with the count fixed alike. The collection is let
go before the release now, and the first thread to cross the budget
waits at the lock for helper 0's accounts. The collections a program's
own thread finishes had the same order - the trigger's whose mark ends
in its first stop, the trigger's with no helper, and `collect` - and
there the window was the program thread's: unwidened, with 8 and 12
threads allocating garbage beside a small live set, the longest window
in a run lasted 1.6 to 24.2 ms on twelve Linux cores, 18.9 to 164.2 ms
on four-core Windows runners and 23.4 to 151.5 ms on a three-core darwin
one, and the most counted in one was 176,816,128 bytes against a budget
of 4,194,304. `collect_locked` and `finish_stopped` let the collection
go before their release too, and `settle` waits for the lock after the
flag, so a program that reads the accounts after it reads them whole.
And a mark that does not end
says so, on standard
error, with the count, the pool's head, the generation, the permits and
the helpers done: a count that goes below zero is fatal at the -1 that
took it there, a round that begins with a worker counted in or a mark
with work in its pool is fatal at its stop, and a mark in flight is
looked at every ten seconds by an assist (every 64th), a drain with
nothing to do, or a `collect` waiting for it, and reported when nothing
was marked and no helper finished between two looks, then once per
doubling of its age. The longest mark measured beside the server's shape
was 42 ms, but age alone does not tell a stuck mark from a long one: the
compiler building itself past its memory cap, its heap read back from
swap a page at a time, marked for 10 to 22 s and ended, and was reported
as a bug while the report went by age.

A helper could also take a finish that was not its own. The first to
take a permit finishes a mark beside the program, and it read the flag
that says so after it had counted itself done. The rounds that ask no
finish - a stopped mark, a second stop's remainder - wait for that count
alone, so a helper off its core just past it could read the flag of the
next mark. Come back between that mark's flag and its permits, it closed
a round nobody had joined, and stopped the program while the mark's
helpers drained: fatal at the stop, or, where the helper joined after the
stop's look, a sweep beside a drain. It reads the flag before it counts
itself done, while the round still waits for it. Walking every
interleaving of the hand-shake as a small model found it; 100 runs with
random pauses at every hand-over did not.

`bench/concurrent_mark.sh` runs `bench/mark_stall.iyi` at twelve
workers with every helper and with one; its watchdog holds the tasks
once the collections have stood still for 256 MiB of allocation and
fails the run if none ends in five seconds. And it runs
`bench/release_trigger.iyi`: one collection on each of the program
thread's paths, then a second thread's slices past the budget, which
must trigger the next. Its proofs put the store back, a retreat forced
at every second stop and a window before the store held open until an
assist has counted itself in, which the runtime's below-zero check
catches at the first collection; the late generation read back with one
helper, held until the next mark begins, which the overdue report and
the watchdog both catch at the second; and each `@@collecting` after its
release again, its thread held between the two - helper 0 ten seconds,
past its unlock, the others a second - which the watchdog catches for
helper 0 and `bench/release_trigger.iyi` names by round for the others.
The first three were left to the machine once: the store's missed on
four-core Windows and three-core darwin runners, the late read's on a
four-core Windows one, and helper 0's held the tasks there at 287 and 289
MiB against the watchdog's 256. Before the proofs were forced, each was caught in every run:
12 of 12 each here held to three, four and twelve cores, and one run on
each of three four-core Windows runners and a three-core darwin one,
where `bench/concurrent_mark.sh` and `bench/parallel_mark.sh` passed
whole. Helper 0's was held then until the count stood still for half a
second, and beside #150's warm room it slipped through in 2 runs of 12 on
twelve cores: a cache folds its allocation into the count a slice at a
time, so the held tasks still allocated, and a slice collected once the
flag fell. A fixed hold under the lock was worse, 2 of 36 caught; a
fixed hold after the unlock is caught 36 of 36 on three, four and twelve
cores.

The budget is twice what survived, and what was allocated under the
mark did not survive anything: born gray, so counted marked, but not
live in the sense the budget wants, and counted the other way a program
allocating through every mark doubled its heap each cycle. Those bytes
are the first of the next budget's instead. The first collection of a
program has no live-set estimate and went beside the program too, the
helpers spawned before its stop; stopped, it was the longest pause in
every table.

`bench/concurrent_mark.sh` holds it: twenty-four rounds each build a
200 000-node chain with a payload on its last node, allocate until the
byte is up, move the payload from the chain's tail into a holder the
marker blackened first and cut the tail's edge — a barrier-only
object — and read it back after the collection, its header without the
sweep's free flag and its bytes the pattern written; and the failure
proof removes the barrier's shade from a copy of the prelude and the
first payload is freed by name. The numbers, release, 20 cores: the
same chain marked stopped is 1.9 ms; beside the program the longest
first stop is 0.6 ms (the trigger's second collection, its helpers'
first spawn) and the longest second 0.2 ms, with about twenty of
forty-eight second stops retreating once. On `bench/gc_race.py` against
Go, the table `python3 bench/gc_race.py` prints — release builds, best
wall of five, worst resident of five, longest and total pause — read on
this machine (20 cores) the day Stage 9 landed:

| program | iyi wall | RSS | pause max | paused | Boehm wall | RSS | paused | Go wall | RSS | pause max | paused |
|---|---|---|---|---|---|---|---|---|---|---|---|
| binary trees | 0.276 s | 62 MB | 0.10 ms | 2.6 ms | 0.170 s | 18 MB | 63 ms | 0.149 s | 18 MB | 0.19 ms | 2.1 ms |
| live churn | 0.160 s | 316 MB | 0.47 ms | 1.1 ms | 0.149 s | 91 MB | 92 ms | 0.225 s | 134 MB | 0.10 ms | 0.3 ms |
| churn | 0.047 s | 38 MB | 0.03 ms | 0.3 ms | 0.078 s | 15 MB | 40 ms | 0.069 s | 15 MB | 0.48 ms | 3.6 ms |

The pauses are Go's now or under them, on every program (binary trees'
longest was 2.3 ms with the parallel marker alone, 2.7 before it).
Wall time is Boehm's column on two of three: the write barrier's
test is on every pointer store, and the helpers share the cores the
program runs on. Resident memory was Go's column by three times, and
the section below is what closed it.

**The footprint follows the live set: a one-word header, eight-byte
classes, pages handed back, allocate-black and the assist.** Binary
trees held 6 MB live in 62 MB resident, and the reasons were four.

The header was three words - a size, a type id, a mark word - ahead of
every object, so a 16-byte object cost 40 bytes of heap where Go's and
Boehm's cost 16. The size is the chunk's, which the arena knows
(`IyiHeap.size_of` reads it there, or off a large object's node); the
type id is 32 bits and the mark word had 58 to spare; so the header is
one word at `P-8`, colour and flags in its low bits and the type id in
its high half, stored by codegen as a u32 at `P-4`. A free chunk's link
and its batch's chain ride in the payload, which is nobody's while it
is free. (The object carried the id twice until 0.10.0, once here and
once as an `i32` at its front, Crystal's layout; the section on one
type id, below, is where the second copy went. And since 0.11.0 the
word is there only for a class something reads the id off, the
collector's bits and the other classes' ids being tables at the
arena's head: "The header round, built", below.) The size classes were
powers of two, so a 24-byte object - two pointers behind its type id,
the commonest shape a program has - took a 32-byte class and a 40-byte
object a 64-byte one; they are
eight-byte steps to 128 and four to each doubling above, 67 classes,
and the waste is capped at eight bytes below 128 and a fifth above. A
16-byte object costs 24 bytes now, a 24-byte one 32: Boehm's granule.

Then the pages. A collector that frees chunks but never pages has a
resident size that is its high-water mark. The sweep hands runs of dead
pages back to the kernel with `madvise(MADV_DONTNEED)` (darwin: a fresh
`mmap(MAP_FIXED)` laid over the run; Windows: a decommit), a bit per page in the arena's first page saying
so, and the carve takes a run up again as its bump region before it
touches the frontier - which it now carves a slab at a time, 64 KB, so
that the heap fills from its low addresses and the frontier stays cold.
On Windows, where a committed page is charged whether it is touched or
not, a slab is committed as the frontier reaches it, and the arena's
tables with it: the entries and colour bytes of the slab's chunks, not
of every chunk the mapping could hold (4 MiB of a 16 MiB arena of
16-byte chunks). The mark reads the entry of any word that lands in an
arena, so a word of the header, `OFF_TABLE_END`, says how far the tables
go, and `shade_word` and the barrier refuse a word past it before they
read; it is stored after the pages are committed and never lowered, on
the line of the grid's origin, which both have read by then. Sixteen
threads with 36 MB live held 510 MB of arena commit with the tables
whole, 364 MB of it tables, and hold 158 MB (iyilang/iyi#390). A
partition's arena (`-Dheap_partitions`) still commits its tables whole,
and its bound is its whole grid.
A cold run is left decommitted on Windows (`IyiHeap.release_cold`) and
committed when the carve takes it up (`IyiHeap.take_run`). Committed again
as it was released, it gave back its memory and none of its charge, and an
arena was charged for the most it ever held until it was empty. Two edges
of a run are a chunk's whose head is not in it. The chunk that reaches into
it from below may be on a list, or go on one, so the pages it reaches are
committed again, zero, as the whole run was; and a run cut at a slice's
word is committed as far as its last chunk goes, onto a page that stays
cold. So a decommitted page holds bytes only of chunks whose head is on a
cold page, and nothing reads those. Eight tasks that each built 60,000
strings and kept one in 2,000 held 65-72 MB of private bytes after two
collections and three seconds idle, and hold 36. What is left of #390's
own program, 131-141 MB of arena commit for 33 MB of chunks in use, is
84-92 MB of pages with one of those chunks on them, which a collector that
does not move objects cannot hand back, 19-20 MB of slabs opened and not
yet carved, one a thread and class, and some 30 MB of tables, warm pages
and runs too short to release.
A chunk is on a released page when its head is; such a chunk is on no
list, reads as zero, and the mark, the sweep and the root walk refuse it
by the bit. Three things the build found. Every free list is dropped at
the pause, the centre's and each stopped thread's cache's: a chunk left
on a list between two dead ones broke the run they would have made and
kept its page resident, and with the lists carried across an arena of
40-byte chunks holding 1.5 MB live kept 12 MB of pages. Released on
sight, every page the program churns through went back and came back
each cycle, a syscall per run and a fault per page, and a 64-byte
allocation cost 220 ns where it had cost 21: the epoch's sweeps keep a
budget's worth of free pages resident - what the program will allocate
before the next collection - and release what is free beyond it. And a
16 MB arena touched at one end was given a transparent huge page, two
megabytes resident for a class with ten objects in it, so the marker's
stacks and the heap's first eight arenas refused them by `madvise`;
past 128 MB of arenas the two megabytes were taken as a rounding of the
heap, since the page walk they save is what a large heap pays most -
live churn, 48 MB live, ran 17% faster on huge pages. The rule is per
arena now, and says so below (the resident set's second cycle): an
arena's first four megabytes refuse huge pages and the rest is the
kernel's default.

Then what Go does about a mutator outrunning the mark, both halves.
Objects born under the mark are born black: their fields are empty and
every store into them goes through the barrier, so there is nothing to
scan - born gray, they fed the pool a batch per sixty-four allocations
from every thread and the mark could not find the pool empty to end.
And the assist: a mutator that allocated a slice (64 KB) under a
running mark scans a thousand objects of the pool's before it goes on,
counting itself active on the pool while it holds a batch. Thirty-two
threads allocating through a mark bore 13 MB beside a 4 MB budget, and
every collection's end was the next one's trigger.

Two things moved out of the stop on the way. The scavenge's unmap: the
kernel frees a resident 16 MB mapping in half a millisecond, ten of
them were the whole of a 5 ms stop, and a released arena - off the
list, out of the directory - is nobody's to touch, so the unmap waits
for the program to be running again. And the allocator's sweep runs
outside the runtime lock, claimed by epoch: with every list dropped at
the pause every thread refills at once after a collection, and
thirty-two threads sweeping one arena each in turn under one lock were
a convoy the thread exercise measured as a hang. An arena is one
cache's at a time, claimed under the lock when a region is set in it,
so two caches never bump one cursor; a region is never set in an arena
a walk holds; a walk that parked through a pause discards its batch as
the old epoch's; and the scavenge leaves alone an arena that is
claimed, or walked, or whose mapping a parked walker still names.

The table, read on the tree 0.10.0 shipped: the lock-free carve, the
growth default of 200, Stage 8's slices, one type id and the sweep
round's retry all in, one run of `bench/gc_race.py` on mains, the
median of four:

| program | iyi wall | RSS | pause max | paused | Boehm wall | RSS | paused | Go wall | RSS | pause max | paused |
|---|---|---|---|---|---|---|---|---|---|---|---|
| binary trees | 0.207 s | 29 MB | 0.59 ms | 6.7 ms | 0.188 s | 18 MB | 76 ms | 0.214 s | 16 MB | 0.14 ms | 3.2 ms |
| live churn | 0.110 s | 224 MB | 0.37 ms | 1.0 ms | 0.163 s | 91 MB | 106 ms | 0.248 s | 130 MB | 0.12 ms | 0.5 ms |
| churn | 0.059 s | 15 MB | 0.01 ms | 0.5 ms | 0.078 s | 15 MB | 40 ms | 0.082 s | 15 MB | 0.17 ms | 3.9 ms |

The wall time is under Go's on all three and under Boehm's on two -
binary trees is a tenth behind Boehm and a hundredth under Go - and the
total paused is a fortieth to a tenth of Boehm's. The longest pause is
under Go's on churn, three times Go's on live churn and four times on
binary trees, whose second stop retreats over a 200,000-node chain
held on a register; the spread across the four runs is the tell -
binary trees paused 4.4 ms, 6.7, 8.1 and 10.0 while Go paused 3.1 to
3.3 - and the retreat is what Stage 9's own section says is the one
stop it does not bound.

The spread, same four runs: binary trees 0.197 to 0.223 s and 26 to 29
MB, live churn 0.110 to 0.117 s and 186 to 238 MB, churn 0.051 to
0.060 s and 15 MB. Live churn's resident set moves because the budget
is what the last mark found live times the growth, and which
collection the run ends on decides the peak; binary trees' moves with
where its collections fall in the iteration. Against 0.9.0 on this
machine the wall time is a little better on binary trees (0.227 to
0.207) and live churn (0.136 to 0.110) and unchanged on churn, and the
resident set is what the layout bought: a 200,000-node list marks
200,000 times eight bytes fewer, which shows in live churn's floor
(249 MB to 186) more than in binary trees' (29 to 26-29, its peak
being a budget rather than a live set). On battery, under the
`powersave` governor, every arm of this table reads about twice as
slow, so a run that is to be compared with it is a run on mains.

The sweep round's retry landed after the previous reading of this
table and is in this one. Interleaved against the build before it, on
the same machine, minimum of eight: binary trees 402 ms to 367 on
battery, with churn and live churn where they were. Churn's footprint is Go's and Boehm's; binary trees' is within a
budget of Go's (its live set doubles into the next budget the same
way, and Go's 16-byte node was our 32-byte one, its type id ahead of
two pointers - a 24-byte one since the type id left the object, below);
live churn's is two budgets over Go's, which is the
growth default applied to a 40 MB live set. The policy is a knob with
Go's meaning: `IyiMark.growth = percent` is what the program may
allocate before the next collection, in hundredths of the live set -
Go's default is 100, iyi's 200, because its collections are concurrent
and its allocation path is where it pays; at 100 binary trees traded a
fifth of its wall time for a smaller peak. What remained was the wall
time, and the next section measures where it went.

**The resident set, measured, and what it was made of.** 0.11.0's first
cycle began from a probe (`bench/resident_probe.iyi`, driven by
`bench/resident_probe.py`: peak RSS per process from `wait4`, the pages
every arena has touched, the sweep's page counters, one tree
interleaved against another): a 500,000-node live list of 48-byte
chunks, 22 MB, under 384 MB of churn in a class of its own, 64-byte
blocks in 72-byte chunks. Where the design says live set plus a budget
- 22 + 38 MB - the tree 0.10.0 shipped touched 55 to 151 MB of arenas
from run to run and peaked at 103 to 225 MB resident, on two and on
eight cores. The spread is the
first finding: the churn class allocates 10 to 17 MB while a mark of
the 22 MB list runs beside it, born black and dead only at the next
sweep, and how much depends on where the mark falls, so the probe's
own number moves by a third between runs of one tree. What was
supposed to be the gap - a budget's worth of pages kept warm that the
carve never took up - was not there: the kept pages were consumed
every epoch, and where they went was three other places.

The kept pages did not survive a pause. Whole pages of dead chunks were
kept warm as chunks on the sweep's batch, and a pause drops every
list, so whatever of a budget's worth the program had not got to was
gone at the next collection: the next epoch's sweep found and linked
the same pages again while the program carved the frontier or waited
on a slice. Now the sweep lists their pages as well
(`OFF_LISTED_PAGES`), a refill that takes a batch unlists the batch's
pages, and the pause turns what is still listed into idle warm pages -
a bit per page, which a pause does not drop. The refill threads a run
of them into the cache's list before it sweeps a slice or carves a
slab, and the sweep meets them as idle and ages them against the
epoch's budget, so a class the program stopped allocating keeps a
budget's worth at most. The sweep exercise's `warm` check is the gate:
four thousand chunks, a collection, a second collection before
anything takes the batch, and the next four thousand come from the
first's pages, cleared, with the class's high water where it was.

The budget was overshot by a run and undershot by the header. A run
kept or released whole overshot the budget by the run, and a run is an
arena when the arena is all dead: 13 MB warm for a 4 MB budget. The
run is split at the budget now. And the budget was counted in pages
against bytes the program asks for; a 64-byte class's page holds an
eighth less payload than its bytes, so the warm pages held an eighth
less than the epoch's demand and the carve took the difference from the
frontier every epoch. The count is of payload. And the payload was
counted at the chunk, where past 128 bytes a request rounds up by as
much as a quarter of it: crystal-metric's Pidigits asked 40 KB of
48 KB chunks, a fifth of every epoch's pages went back to the kernel and
came back by a fault a page, and the loop took 680 ms against 500. A
quarter-step class's page is counted at the least a request in it asks,
one byte past the class below; the sweep exercise's `rounding` check
churns 32,769-byte requests a budget at a time and requires no page of
theirs to go back cold, which the chunk count failed with 1,928. Peak
resident set: the probe's the same (median 119 MB against 118), Pidigits'
14.2 MB against 13.1.

The scavenge unmapped a churning class's arenas every pause - every
one of them is dead at every mark - and every epoch mapped fresh ones
and faulted a budget's worth of pages in again: 9 to 14 arenas released
over 11 collections, 21 to 27 mapped in all. This one stays as it is.
Sparing an arena the epoch had allocated from (an epoch stamp per
arena) kept the mappings and the faults away, and the trigger
exercise's mappings from 5 to 2 on a churn two arenas wide - and the
probe read 140 MB median against 129 without it, on two cores, with
the race table the same either way: a churning class's dead arena is
resident garbage until the sweep reaches it, and the kernel should have
it back. Sparing only arenas holding warm pages spared nothing a churn
leaves, since a churn consumes its kept pages. Both were built,
measured and taken out.

What those measured was a budget two arenas deep. A deep one pays the
faults in proportion: crystal-metric's Base64Encode, run after Revcomp
left 133 MB alive, allocated its 400 KB strings under a 266 MB budget,
and every epoch's arenas were dead at the next mark, unmapped, mapped
again and faulted in - 740,000 faults where it took 18,000 alone, 1.25 s
against 0.73. So the scavenge keeps empty arenas up to the part of the
budget past `SPARE_BELOW` = 64 MB, and hands back the rest. The floor
is why the probe does not move: its budget is 38 MB and nothing is
spared, where sparing every empty arena a budget covers read 148 MB
median against 112 on it, the same verdict as before. Base64Encode after
Revcomp takes 0.9 s, its peak 56 MB higher on 842. A kept arena is debt
like any other, and its sweep keeps a budget's worth of pages warm and
hands the rest back cold. The trigger exercise holds 48 MB live and
requires the second of two epochs of garbage to map at most one arena
afresh; handing every empty arena back maps two.

Three more things were built on the way and measured out. Warm runs as
bump regions the carve took up first, no fault and no slice: the carve
became the allocator's main path, and the carve's ordered cursor store
and a refill's worth of loads per allocation ran churn 48 ms to 73.
Warm runs threaded into a list the moment the sweep closed them: a
pass over memory the sweep had just made, and churn ran 67. A refill
that spun for a helper's slice to end when the warm pages it wanted
were inside it: the wait is the refill's own slice, as it was. Kept:
a run that continues one a slice's end cut begins on its own first
page rather than the next, so the page a slice ended in is nobody's no
longer; the two places a page is released late - a cold part of a run
continuing another, and an idle page aged cold - leave the first page
alone when a chunk of the page before reaches into it, because that
chunk may be an object by the time the `madvise` lands and the
`madvise` would zero its tail; a free chunk of the current epoch's
parity is a live list's and the sweep leaves it where it is, which is
also what makes a hand-freed chunk safe from the sweep of its own
epoch; and the sweep's own loop tests the parity first, two tests for
a dead chunk where it was three.

That covers a chunk freed in its own epoch, and not one the last mark
kept and the program freed before the lazy sweep of its arena reached
it: such a chunk wears the last epoch's parity, and a slice walking past
it reads its entry, then its colour, and writes the entry back. A free
between the two reads left it looking allocated before the mark and
white, dead, and the slice linked it into its batch while it sat on the
freeing thread's list, handed out twice; a free between the read and
the write lost its free flag to the survivor's restamp. Windows' CI
printed a kept chunk lost and then a memory fault. `free` reads the
entry's parity now, without the lock - a slice restamping it beside the
read has passed the chunk - and a chunk of the last parity is listed
under the lock with no slice of its arena in flight, a claim standing
waited out off the lock (`IyiHeap.free_unswept`); a chunk of the
current parity takes the cache's path as before, an alloc+free pair 3.4
ns before the look and 3.5 after, release. Under a mark there is none of
the last parity: the debt is paid before the first stop and the epoch
turns at the last. `bench/concurrent_mark.sh`'s bursts of frees free 64
chunks the mark kept as soon as a slice of their arena is in flight: on
four cores beside two busy loops the plain build faulted in 4 runs of
1,000 and the release build in 108, and none of either after. The window
is a few instructions, so the gate also runs the program on a copy of
the prelude whose slice waits up to 100 us at each kept chunk of a
kilobyte or more and exits by name if the entry changes under it; with
the old free put back that copy failed by name in 200 runs of 200, plain
and release alike, before the copy was forced; the gate now catches it on one run.

Two more levers on that garbage were tried in the second cycle and
are not in the tree. A prefetch of a shaded object's line at its push:
a million-node tree marked in 14.2 ms alone against 14.5 with it, the
tree and the probe's list both allocated in the order they are
walked, which the hardware prefetches already. And Go's pacer - the
mark started early by what the last mark saw allocated beside it, so
the heap peaks at the budget: the trigger already charges a mark's
allocation to the next epoch (`allocated_word` starts the epoch at
`born`), so starting early by the same amount charged it twice, the
epochs shortened, and the probe read 138 MB median against 106.

What the probe reads now, interleaved against the tree before, nine
runs each, on two cores: peak RSS 103 to 150 MB against 103 to 153,
the medians 121 and 132 on two sittings against 131 and 118 - inside
the probe's own spread, which is the mark's. The table, read the same
way as the one above on the same machine, the median of four, with the
tree before it read in the same sitting for reference:

| program | iyi wall | RSS | pause max | paused | Boehm wall | RSS | paused | Go wall | RSS | pause max | paused |
|---|---|---|---|---|---|---|---|---|---|---|---|
| binary trees | 0.150 s | 25 MB | 0.60 ms | 5.5 ms | 0.184 s | 18 MB | 76 ms | 0.156 s | 16 MB | 0.12 ms | 1.6 ms |
| live churn | 0.111 s | 214 MB | 0.09 ms | 0.3 ms | 0.160 s | 92 MB | 103 ms | 0.190 s | 131 MB | 0.07 ms | 0.2 ms |
| churn | 0.044 s | 15 MB | 0.01 ms | 0.3 ms | 0.077 s | 15 MB | 39 ms | 0.064 s | 15 MB | 0.16 ms | 2.1 ms |

The tree before, same sitting: binary trees 0.180 s and 26 MB, live
churn 0.111 s and 205 MB, churn 0.052 s and 15 MB. Binary trees and
churn run a sixth faster: the budget counted in pages fell short of
the epoch's demand, so the tail of every epoch's dead pages went cold
and was faulted in again - churn released and reopened 5,444 pages
over its 122 collections, and releases none now - and the sweep's
loop is two tests a dead chunk where it was three; taking the split, the continuation, the
listing or the refill's early carve out one at a time moved neither
program, so the gain is the two things every variant shared. Both are
under Boehm's wall, binary trees under Go's; live churn is where it
was, its resident set moving with where its last collection falls,
194 to 234 MB across the eight runs of both trees. The resident set
this cycle set out to cut is the mark's floating garbage and the edges
runs lose to it, and the next cycles' terms - the pool region and the
workers' stacks - are the heap's neighbours, not the heap.

**The warm room past the budget (#150).** The budget is what an epoch
allocates when the mark is short. Beside many workers it is not: a
concurrent mark lasts as long as its helpers take to get a core, the
workers allocate all the while, and what they ask past the budget is
carved from the pages the sweep has just released - a release on the
allocating thread's own refill (a thread inside the allocator made
99% of them on a windows-2025 runner's four logical processors, and on
this Linux machine at twelve workers on twelve cores, where helpers
get no core), then a fault a page when the carve takes the run up
again, and on Windows a decommit and a commit whose TLB flush reaches
every core the workers run on. Twelve workers on a 4 MB budget took
94-97% of the pages released back cold on Windows and 97-98% on
Linux. Moving the releases to the helpers would not have saved the
faults, and the helpers are the threads that get no core in that
shape. So the pages the carve takes up cold in an epoch are added to
the next epoch's warm room, fading by a sixteenth an epoch
(`IyiMark.warm_pages`, `begin_sweep`): a steady shortfall settles at
sixteen seventeenths kept, and a churn that slows hands its pages back
again. `bench/release_pages.iyi` counts the releases, the ones made
inside the allocator, their time under `-Dgc_release_timing` and the
pages; on this 12-core machine, in-process check_version, three
interleaved rounds of 8 s: twelve workers 1.57-1.60 million requests a
second and 366,000-372,000 releases (14 of the 96 processor seconds in
them, peak RSS 157-203 MB) before, 3.54-3.59 million and 70,000-74,000
(3.2 s, 367-434 MB) after; four workers, whose releases helpers make,
1.91-1.92 million and 34,000-36,000 (25-26 MB) against 1.94-1.96
million and 29,000-30,000 (26-30 MB). Served over HTTP to wrk on the
same cores at twelve workers, 215,000 a second and 854-1,037 releases
a second, 12-15 of them inside the allocator, against 220,000-221,000
and 450-509, at 24-26 MB either way. On a windows-2025 runner (2
cores, 4 logical processors), the same rounds: twelve workers
473,000-514,000 a second and 151,000-162,000 releases, 3.1-3.6 of the 32
processor seconds inside `VirtualFree` and `VirtualAlloc`, peak working
set 292-427 MB, against 720,000-758,000, 14,000-18,000 and 0.5-0.8 s at
407-719 MB; four workers 689,000-831,000 against 594,000-723,000, inside
the runner's noise (an earlier run of the same arms read 7-9% the other
way); served to oha at 32 connections, 41,000-42,000 against
54,000-67,000 at twelve workers and 48,000-50,000 against 67,000-72,000
at four. The resident set is the price
where the shortfall was large: the epoch's allocation is resident
either way, and releasing it kept the peak lower only by the pages
between their release and their next carve. `bench/sweep_exercise.sh`'s
refault check churns twice the budget an epoch and allows a quarter of
the excess back over eight steady epochs: 344 pages of 8,256, and the
copy without the carry-over hands back 6,960.

**The warm room per class, and the idle trim (h22/warm).** The room
above was a budget's worth of payload plus the carry-over, every class's
runs counted against it in the order the sweep met them. Most of an
epoch is served by the chunks of the pages the sweep found partly alive,
which keep no page warm, and the room went to whichever classes the
sweep reached first: issue #145's app kept 14-57 MB of warm pages idle
across a collection on a 40-48 MB budget. So each class now keeps warm
what it took whole in the epoch before (`IyiHeap.taken_add`): the warm
pages it took off its batches, the warm runs it threaded, and what it
carved from cold runs and the frontier when those fell short, which is
where #150's pages carved back cold are counted now - in pages, up at
once to a larger take and a quarter of the way down to a smaller one
(`IyiMark.warm_pages`, `begin_sweep`). And the room is a prediction
that a next epoch comes, which an idle program never sends: with no
sweep to age them, the last sweep's warm pages stayed resident for as
long as the program waited
(#145's app held 228 MB of working set 5 s after its last request on
Windows 11 and 235 MB on macOS 26.6, against goturkiye's 46 and 57). The
pool's monitor, parked with every worker idle, now wakes once after a
second of it with no collection in between and runs the idle trim
(`IyiMark.trim_idle`): under the runtime lock and each class's lock in
turn, the centre's batches holding listed pages are dropped and those
pages made idle (`IyiHeap.idle_batches`), then every warm run goes cold
(`IyiHeap.cool_warm`).

`cool_warm` reads the bitmap alone, and keeps a run's first page for the
chunk that reaches into it from the page before. That holds because no
idle bit lies under a chunk whose head is on a page that is not idle,
past the one page it ends on, and one case broke it: a chunk longer than
a page and no whole number of pages, the first of a run of dead chunks
that continues no other. `IyiMark.close_run` lists the run's whole pages
from the boundary past that chunk's head, the chunk's own among them.
No cache takes the batch, the pause makes the pages idle, and the chunk
is free on no list; two collections on - its entry wears the parity of
the epoch between - the sweep links it again by its head and a refill
hands it out. `close_run` takes the idle bits off the whole pages of
every run it closes, and their counts with them, before it lists or
cools them: left set, the trim handed back the pages under the object,
and the pages were counted idle twice (`bench/trim_rest.iyi`, which
`bench/sweep_exercise.sh` runs against a copy that leaves the bits).

The trim runs beside threads that allocate, and the page two adjacent
sweep slices share is where it can go wrong. A slice's run that
continues the slice before lists that page whole (`IyiMark.close_run`),
while the lower slice's batch still has chunks on it. The trim makes idle
only the pages strictly inside a batch's range - such a page has every
chunk whose head is on it in that batch, and every chunk reaching into
it from below too - and leaves both edge pages listed for the next pause
(`bench/sweep_exercise.iyi` check 11b replays the window on one thread;
the copies that idle either edge fail there). The shared page also broke
the count of listed pages: two refills adopting the two batches at once
both read it listed and both counted it off, the arena's count reached
zero with pages still listed, the next refill to read zero left its
batch's pages listed under the objects it handed out, and the trim and
the pause made those pages idle - the carve handed them out a second
time. `IyiHeap.unlist_page` counts a page off only in the refill whose
compare-and-set clears it. `bench/trim_stress.iyi` (eight threads in six
classes, the trim run back to back) caught the old counting in 11 runs
of 11 on macOS's sixteen-kilobyte pages, but two adoptions met in the
window only 0-3 times in 10 s on four-kilobyte pages and three runs
passed on Windows 11. So `bench/sweep_exercise.sh` no longer races the window.
`bench/unlist_count.iyi` checks the count on one thread with the interleaving
forced: the copy that counts the lost clear reads 0 against 2 and fails on its
only run. The fix runs under the 10 s trim stress with the same interleaving at
every batch edge, and `IyiHeap.audit_listed` checks each arena's count against
its bitmap at every pause and after every trim, so a count that reads short
fails the stress at the first check that sees it.

Two more ways left a page idle under an object. The count of listed
pages was raised after the bits it counts: a slice listing the page it
shares with the slice below sat between the two while the refill
adopting the batch below unlisted that page and counted it off, the
count stayed one short until the slice caught up, and a refill of the
arena that read 0 meanwhile left its own batch's pages listed under the
objects it handed out. The count was whole again by the pause, so the
pause's count audit passed; the pause made the pages idle, and the next
refill threaded their chunks a second time - the trim stress's residual
(about one 20 s run in fifty, PR #242). A copy recording every chunk's
owner and every change to the listed pages caught it in 4 of 237 runs
on macOS 26.6 and 6 of 354 on Linux, each after a refill had cleared a
page its slice had not yet counted. `IyiHeap.list_pages` now raises the
count first, so the count is never below the bitmap and a refill that
reads 0 has nothing of its own listed; the copy caught none in 235 and
405. The gate's copies play that refill between a slice's count and its
bits, end the program where a refill reads listed a page its slice has
not counted (`bench/unlist_count.iyi`'s `listing:` check, on one thread),
and audit at every pause that a listed page's chunks are all free. And a run
a sweep slice in flight cuts short (`IyiHeap.take_run`) was cut at the
slice's word, off the chunk grid: a chunk longer than a page taken last
reached over idle pages of the rest, which the trim hands back keeping a
run's first page only - the copy caught the trim handing back two pages
under a 20,480-byte chunk on Linux's 4 KB pages. It is cut at the last
page a chunk begins on, as a run cut at a slab's worth is
(`bench/sweep_exercise.iyi` check 10b).

Measured with #145's harness, six rounds per machine, iyiturkiye built
by 0.21.0 against goturkiye, steady / peak / 5 s after the load, MB:
on this Linux machine (12 vCPU, shared) 127 / 163 / 124 against 170 /
217 / 212, Go 47 / 60 / 50; on Windows 11, 12 logical processors (the
user's machine) 123 / 158 / 137 against 166 / 228 / 225, Go 50 / 128 /
47; on macOS 26.6, Apple M2 Pro, 10 cores (the user's machine) 134 /
163 / 150 against 179 / 239 / 235, Go 54 / 57 / 57. That closes 35-37%
of the steady gap to Go, 34-70% of the peak gap and 47-55% of the idle
gap. A copy with no warm pages at all closes 41-63% of the steady gap,
so the room saves 56-88% of what keeping nothing warm saves, and
keeping nothing cost 14% more app CPU a request on Windows. The
room's own CPU was -5.9% a request on Windows and -1.2% on macOS; on
Linux +9.9% over the six rounds, most of it one round (+23%), the median
round +2.7%, where Go's own CPU a request moved between 2.98 and 4.38 ms
from round to round.

The pause's sweep went a batch a slice with the room, so that a refill
taking a batch is counted for the warm pages on it alone. Its first
pass, the debt it pays before the mark, kept that and cost
`bench/alloc_scaling.iyi` at 8 workers 13-17% on macOS 26.6, Apple M2
Pro, 10 cores (the user's machine): 628-650 ms against 535-566 with
0.21.0's prelude (medians of three sessions of 5 interleaved rounds).
Not the room: it starts at the first epoch's take (7.3-8.2 MB in epoch
1, nothing handed back in the first five epochs), a room that never
hands a page back ran as slowly, and no idle trim ran. Not the refill
either: the time in refills and carves moved by 20 ms of the 750 ms of
CPU the run gained. Those batches are what the threads allocate from
while the mark runs beside them, each allocation counted live in its
arena (`count_live`, 15-16 million adds a run either way), and an arena
the stop found a walker in went out to every thread at once; the marks
beside the program lasted 6.4 ms against 4.6. The debt pass hands each
arena over as one batch again (`IyiMark.sweep_one_held`), marks 5.0 ms,
while the eager sweep after an explicit collection's turn stays a batch
a slice for the room's count. Final run at 8 workers, medians of 5
interleaved rounds, 0.21.0 / before / fix: macOS 541 / 625 / 562 ms,
Windows 11 374 / 359 / 387, Linux 393 / 366 / 379; at 1 and 4 workers
the fix is within 5% of 0.21.0 on each machine.
[INFERENCE: the cost is eight threads adding to one arena's line;
Windows 11's and Linux's x86 cores showed no difference past noise.]
`bench/sweep_exercise.iyi` check 12 holds an arena as a stopped walker
would and counts the batches the pause hands it over in.

**The heap's neighbours, read from `/proc/self/smaps`.** The second
cycle began by reading every mapping's resident size at the end of
binary trees and of the probe, rather than the terms the first cycle
had been handed, and the terms were not what had been said. The
marker's pool region, a 64 MB mapping bump-allocated and reset each
mark, was 2 MB resident: its first touch was a transparent huge page,
for 425 KB of batches in binary trees and 12 KB in the probe. The
workers' stacks, 32 MB reserved each, were 40 KB resident across eight
- a mark's deepest stack was thirty entries - but 272 MB of address
space and overcommit. The arena directory, 16 MB committed a page at a
time, was 2 MB resident for the same reason as the pool. And five
arenas of binary trees' were exactly 2 MB resident each, 10 MB of a 33
MB set: the ninth arena and after took huge pages, and the ninth arena
is not the large one, the large one is.

So: a batch taken from the pool is a batch's words free again, on a
free list pushed without the lock and popped under it, and new words
come from 64 KB pieces that refuse huge pages - the pool holds the most
batches ever in it at once, 64 KB through eleven marks of a million
nodes with fifteen helpers, and the 64 MB reservation and its "pool
region is full" are gone. A worker's stack begins at 8,192 entries and
doubles when a push or a taken batch needs more, the entries copied and
the old mapping given back (`grow_stack`); the drains read the stack's
address per pop, since a push inside a scan may have moved it. The
directory refuses huge pages. And an arena's first `HUGE_AT` bytes,
four megabytes, refuse them, with the rest of the mapping left to the
kernel's default: a class of a few objects never touches the tail,
and an arena carved past the line is large, its tail faulting in huge
where THP is `always`, so the page walk a large heap pays is still
saved. Asking for the tail outright with `MADV_HUGEPAGE` was built
and measured out: under the common `defer+madvise` defrag setting an
asked-for region is compacted for on the fault path, and a mutator
stalled in a fault answers a stop late - live churn's longest pause
read 4 to 10 ms in three runs of twelve where it reads 0.1 to 0.3 -
where the default policy defers compaction and stalls nobody. Binary
trees' resident set at its end fell from 33 MB to 16 on this machine,
the race table's peak from 26 to 22-24, live churn's from 194-206 to
173-186, and the resident-set probe's median from 123-140 to 100 on two
cores; the parallel mark exercise gates the pool's size and the
stack's growth by name, and the arena exercise reads the kernel's own
books - resident pages from `statm` for twelve one-object arenas, and
the flags it holds for an arena's two halves from `smaps`, `nh` on
the first and not the second - with what it gave reported from
`AnonHugePages`, because what it gives is its own.

**The last eight bytes: what the next round decides, measured first.**
An object is a one-word header and its fields; Go's node is its
fields. Taking the word out is the only way to Go's 16-byte node, and
what it buys is the header's share of each program's chunks: binary
trees' nodes are 16-byte objects in 24-byte chunks, a third of every
chunk, and its 21 MB peak would read some 15; live churn's items are
32 in 40, a fifth, 8 MB of 178; the probe's nodes 40 in 48, a sixth.
What the word carries has to go somewhere. The five bits - two of
colour, free, atomic, the epoch's parity - would go to a byte per
chunk at the arena's head, and that was built first, on its own, for
everyone, with the type id left at `P-4`: a byte for every sixteen
bytes of the mapping, a megabyte an arena resident where chunks are,
the mark's shade a compare-and-set on the byte, the sweep reading and
restamping the byte, `free_listed?` reading it, neither touching a
live object's line. It was measured out. The mark of a million-node
tree ran 14.1 ms to 15.7 alone and 6.3 to 7.2 with helpers, churn 40
ms to 48, binary trees and live churn 5% slower: the object's line is
loaded for its fields whatever the header holds, so dirtying it costs
almost nothing, and the byte is a second dependent line and an arena
lookup on every shade, every scan and every pop. (A byte per chunk by
the arena's reciprocal, tried before the sixteenth, was worse: two
loads and a multiply per pop, churn 54.) So the bits stay in the word,
and any headerless layout pays that mark for the objects it takes the
word from. The type id, 32 bits, is the decision, because it is what
dynamic dispatch reads - the three loads of `type_id.cr` - and it has
three homes:

- *In the object, as now:* `P-4`, one load on a line the method body
  is about to touch anyway.
- *One per arena:* arenas per (class, type), the id at the arena's
  head, one mask and one load; every type of a size class gets a
  mapping of its own with its own partial pages, and the atomic and
  untyped allocations of the class share one.
- *A byte or a word per chunk in the arena's head:* the chunk's index
  by a multiply-and-shift reciprocal of the chunk size held at the
  arena's head, then a load; the chunks of a class share arenas as
  they do now.

Measured, one million 24-byte objects in 16 MB arenas visited in a
shuffled order, the object's first field read in every arm so the
line the method needs is loaded in all of them, one core: the header
5.2 ns a dispatch, the arena's head 5.8, the side table 7.3 - the
table is a second dependent line, and with the objects out of cache
it is what a cache miss costs; at a hundred thousand objects, in
cache, 0.65 against 0.83 and 1.02. So the side table is the layout
that changes nothing about how arenas are shared and costs a dispatch
a fifth in cache and half out of it; the arena's head is the cheaper
dispatch and the one that multiplies mappings by types. Either moves
the object layout every module was compiled against - `.iyimod` v45 -
and the two gates that pin the header (`object_header_spec.cr`, the
arena exercise's `header:` check).

The fourth home is the one the numbers point at: *nowhere, for the
classes nothing reads it from.* What reads an object's type id is
`object_type_id`, and it is reached from exactly two shapes of static
type - a virtual type over an ancestor of the class, and a reference
union the class or an ancestor is a member of; a class in a mixed union
rides under the union's own tag, and a nilable class is a null test.
The compiler can say which classes those are, and the census says it
(`IYI_HEADER_CENSUS=1 iyi build`, one line a class on stderr,
`gc_layouts.cr`): binary trees, 0 of 58 classes laid out need the id
in the object; live churn 0 of 57; the probe 0 of 62; the web sample
with its router 0 of 76; the concurrency exercise 0 of 108; calc's
three modules 0 of 74. A program written to dispatch - two classes
under a virtual type, two in a reference union - reads 3 of 59. So
Go's 16 bytes are reachable for every object these programs allocate
without touching how dispatch reads an id, because these programs do
not dispatch; what stands in the way is not the language but separate
compilation: the layout is in a module's object code, and a module
that allocates a class cannot know that a consumer will put it under a
virtual type. The shape that fits is a descriptor a class - size,
whether it wears its id, its arena class - a weak global every module
defines as "headed" and the final program's codegen defines strong
with the census's answer, the allocation path reading it; the field
offsets do not move either way, only the chunk's size and the id's
store, so a module's code is right under both. A headerless object's
five collector bits go to the byte table this cycle measured, and its
layout for the mark to the arena's head, arenas per (class, layout)
rather than per type - layouts per class being a handful - and the
mark's arena lookup, which was the byte table's whole cost when the id
stayed in the word, is then the read that replaces the header's. What
the round pays and buys, on the numbers here: the mark some 5% for the
table's line, allocation a byte store for a word store, a third of
every 16-byte chunk and a fifth of every 32-byte one back.

**The header round, built.** An object is its fields. A class carries
its type id in a word ahead of the object only when the program that
links says so - `gc_layouts.cr`'s `iyi_headed?`: a virtual type over
an ancestor was ever made, a reference union has it or an ancestor,
the id does not fit sixteen bits, or it is `String`, the one class the
prelude builds from bytes and stores the id under itself - and the
answer is a byte per class, `Name:headed` beside `Name:type_id`,
defined in the main module and referenced from a unit's object code
the way the id is, so a module allocates right under a consumer that
dispatches on a class it never did (`.iyimod` v45). Codegen allocates
an instance through `__iyi_new(size, type_id, flags)`; untyped memory
- `Pointer.malloc`'s - is headless whatever the class, and a 4096-byte
buffer is a 4096-byte chunk where it was 5120. Past the top class an
object is a mapping and headed, its bits in the word as before.

What the word carried moved to the arena's head, in two tables, both
indexed by the chunk's number on the grid (a multiply by the chunk
size's reciprocal, held with the grid's origin in one word of the
header's first line). The *entry*, three bytes a chunk: the
allocator's flags - free, atomic, the epoch's parity, headed, untyped
- and a headless object's sixteen-bit type id, because the mark reads
both for every object and a tree's objects are anywhere. The *colour*,
a byte a chunk in a table of its own, because the allocator writes the
entry and the mark's helpers write the colour, and with the two in one
byte the carve and the marker fought over a line twenty-one chunks
wide for the whole of every concurrent mark. A chunk on the grid costs
its bytes and four: 16-byte nodes are 20 where they were 24 and Go's
are 16; a 40-byte node 44 where it was 48.

What the round measured and turned back, in order. The grid
arithmetic on the allocation's path: two words of the header two
lines down were churn 50 ms to 63, packed into the first line changed
nothing, and what did was taking the arithmetic off the path - a free
chunk's second word is its grid index, written by whoever freed it,
the carve keeps the entry of its cursor's chunk beside the cursor, and
the type id goes into the entry with the stamp rather than by a second
lookup. A walk of a batch for its pages at the refill, in place of the
range the header word had stashed: churn 50 to 62, the pass over
memory the allocation was about to touch; the range rides in the high
sixteen bits of the batch head's two words now. The epoch's parity
read before the refill rather than at the stamp: a refill's lock parks
for a pause, whose sweep turns the epoch, and the thread exercise
found its live lists freed. A free colour in the mark table so the
mark's inner loop never reads the entry: no measurable gain, and a
store on the mark line at every pop, turned back. Born-white objects,
alive to the sweep by their parity, so the mutator never writes the
mark table: every store of a fresh object into a fresh parent then
grayed and pushed it and the helpers marked the whole of what the
program built under the mark - binary trees 169 ms to 175, against
151 before; allocate-black stays, one byte store on a line the next
sixty-three allocations share. A barrier that pushed without
graying, for the worker to gray at its pop: 175, the same reason. The
barrier's compare-and-set without a read first: a failed one is a
locked write of the line, and the barrier's usual object is black.

The table, read as the ones above, the median of four:

| program | iyi wall | RSS | pause max | paused | Boehm wall | RSS | paused | Go wall | RSS | pause max | paused |
|---|---|---|---|---|---|---|---|---|---|---|---|
| binary trees | 0.158 s | 19 MB | 0.32 ms | 5.3 ms | 0.217 s | 18 MB | 93 ms | 0.163 s | 15 MB | 0.35 ms | 1.9 ms |
| live churn | 0.112 s | 199 MB | 0.05 ms | 0.3 ms | 0.186 s | 91 MB | 124 ms | 0.182 s | 127 MB | 0.04 ms | 0.2 ms |
| churn | 0.045 s | 15 MB | 0.01 ms | 0.4 ms | 0.078 s | 15 MB | 40 ms | 0.066 s | 15 MB | 0.16 ms | 2.1 ms |

Binary trees' resident set is Go's now, 25 MB to 19 against Go's 18,
and the rest of the price is wall on eight cores: binary trees 0.150 s
to 0.158, forty-one interleaved runs 141 to 152 ms at the minimum,
live churn and churn inside their spread; on one core the three are
where they were (binary trees 233 ms against 231, churn 48 against 48).
The eight-core cost was the mark's, and half of it was false sharing
in the arena's header: the chunk size, the grid word and the mark
table's address, read by the helpers for every pointer shaded, sat on
the two lines the carve writes its cursor and its cursor's entry to,
and were fetched again from the carving core at every shade; on a
line of their own, with the frontier and the idle bitmap no longer
read either (a carved bit in the entry, set with every stamp, and an
uncarved chunk's entry is zero), binary trees reads 4% over the tree
before at the minimum of forty-one, live churn 3% under. What is left
is a shade being two table lines and the object's where it was the
object's alone. And the growth knob at Go's 100 rather than 200, read
after the round on the same machine, eleven runs each: live churn 176
MB median to 162 for 101 ms to 113, binary trees 16 to 13 for 138 to
141 - live churn's set is the mark's floating garbage more than the
budget, and the wall is the allocation path's, so 200 stays. The
probe reads 19 MB
live in 40-byte chunks where it read 22 in 48, and its peak, the
mark's floating garbage, where it was.

**Stage 8: the sweep beside the program, in slices.** Two
measurements first, both on this tree's release builds. The barrier:
a prelude with `__iyi_write_barrier_begin` renamed makes codegen emit
no barrier at all (binary trees' object carries 26 loads of
`__iyi_marking`, then 5, the runtime's own), and under a stop-the-world
mark, where the barrier is only its load and branch, binary trees ran
239 ms without it against 242 with, live churn 134 against 136, churn
64 against 63: one percent, not the gap. The sweep on the allocating
thread, timed with `rdtsc` around the allocator's own walks: 41 ms of
binary trees' 214 (a fifth), a third of live churn's, a fifth of
churn's - and binary trees' whole gap to Go was 15 ms. A sweep is a
walk of every chunk header in the heap, at memory's speed, 1.6 ns a
chunk; a heap three times the live set is walked once per collection,
and the thread that allocates was walking it.

The first cut, recorded above as taken out, put whole arenas on the
helpers and made the allocating thread wait for the first arena's
batch or carve fresh chunks: it waited a whole arena, or carved, and a
page faulted in costs what sweeping a hundred chunks does. The shape
that works sweeps in *slices*: 64 KB of arena from a cursor the arena
carries (`OFF_SWEEP_CURSOR`, `SWEEP_DONE` past the high water), by
whoever needs the chunks or has the time. An allocating thread that
finds nothing swept for its class takes one slice of an arena of that
class - a few microseconds - and allocates from it; the helpers, after
every collection, take slice after slice until nothing is left, and
hand each slice's batch to the centre as they go. The walk claim
(`OFF_SWEEPING`) is held for one slice, so three helpers are on one
arena at once and the arena a program churns through is swept three
times faster; a thread that finds every arena of its class inside
another's slice spins off the lock for the batch that is microseconds
away. The cursor is written before anything can stop the writer - a
mutator is inside the allocator, a helper is counted in - so it is
accurate whenever no slice is in flight, and a pause takes no claim:
every thread is stopped where no slice is, and it finishes whatever is
left from the cursors. The triggering thread does the same before it
stops anything, under a claim with the lock released for the walk,
because a half-swept arena wears two epochs' colours and the mark
reads one; what a thread was inside a slice of at that moment is
finished under the stop, a slice per thread at most.

The round: opened at a collection's end before the stopped threads are
released (opened after, the first refill found no round and swept the
arena it wanted, the largest, itself), woken after the lock is
released (seven helpers woken inside the stop preempted the waker and
made a 90 µs pause 1.6 ms - the first cut's other failure), and taken
by `SWEEP_HELPERS` = 3 of the helpers through permits and a futex wake
of that many: a sweep outruns an allocating thread's consumption
tenfold, and fifteen helpers beside binary trees cost it its core's
other half and ran slower than none. The next collection closes the
round under the lock and waits out the slices in flight with the lock
released, since a slice's end wants it. A per-class count of arenas
with sweeping left, on the centre's page, is the allocator's answer
without the lock: the first cut of the slices took the lock on every
refill of a class with nothing left and made eight threads' 269 ns
allocation 8 µs.

A helper that finds every arena with work inside another's slice does
not leave the round: a program whose nodes fit one arena would then be
swept by the thread allocating out of it, 471 slices to 34 on binary
trees. Nor does it look again at once. Every look takes the runtime
lock and walks the arena list, and a look after 64 pause hints - the
first cut of the wait - meant 450 looks for every slice a helper
swept, 4.6 million across binary trees. The wait is `SWEEP_BUSY_SPINS`
= 4096 pause hints, which is `SWEEP_SPAN` bytes of walking, ended
early when `POOL_SWEEPERS` falls, because a claim is let go at some
walker's slice end and that is the event waited for: 71,000 looks, five
a slice, and the helpers take more slices than the short wait did
(13,258 against 10,292). What the short wait cost is the darwin
section below.

The numbers, release builds, pinned to this machine's four fast cores
and interleaved, minimum and median of ten: binary trees 222 / 228 ms
to 199 / 201, live churn 102 / 107 to 101 / 104, churn 52 / 53 to 40
/ 40. The pauses did not move (binary trees' longest 72 to 105 µs
with one 278, live churn's 66 to 78, churn's 15). The thread exercise's
allocation under four threads is 104 ns to the old 99, under eight 282
to 269, and under thirty-two 10 µs to 19. Two things found on the way:
the pause clock wrote its timespec into one page shared by every
caller, and a probe that read it from an allocation while helper 0
read it under the lock saw time go backwards (the runtime's own calls
were all under the lock; the stamp is on the stack now); and the
runtime lock's spin was a CAS, which takes the line for writing on
every failed try, so fifteen helpers spinning on it slowed whoever
held it - it reads first now, and pauses between tries.

**darwin's race, for the record.** The darwin job runs the same
`bench/gc_race.py` on GitHub's arm64 runner (an M-series machine with
three cores the parallel mark sees, shared, not a machine to gate on),
so darwin's numbers are in every log; the run that landed this step,
release builds, best of five:

| program | iyi wall | RSS | pause max | paused | Boehm wall | RSS | paused | Go wall | RSS | pause max | paused |
|---|---|---|---|---|---|---|---|---|---|---|---|
| binary trees | 0.271 s | 23 MB | 0.78 ms | 8.9 ms | 0.290 s | 17 MB | 108 ms | 0.241 s | 15 MB | 0.98 ms | 5.8 ms |
| live churn | 0.160 s | 173 MB | 0.87 ms | 1.6 ms | 0.218 s | 101 MB | 146 ms | 0.202 s | 292 MB | 0.10 ms | 0.3 ms |
| churn | 0.077 s | 6 MB | 0.04 ms | 1.1 ms | 0.099 s | 3 MB | 37 ms | 0.100 s | 10 MB | 0.11 ms | 5.9 ms |

The same shape as Linux's with three cores in place of twenty: the wall
time under Boehm's on all three programs, under Go's on churn and live
churn and a tenth over it on binary trees, where three cores give the
mark two helpers and the sweep round two; the footprint 23 MB where
Linux reads 25 and under Go's on live churn, whose 292 MB is the same
live set at Go's own budget on a machine with less memory to spare; and
the pauses under a millisecond, in a run where Go's own longest was
0.98 ms.

How much of that table is the machine: between this run and the one
before it, on the same commit tree but for one constant, Boehm's binary
trees moved 0.241 s to 0.290 and Go's 0.211 to 0.241, a fifth of the
wall time, with iyi's arm moving with them. It is a shared runner and it
reads like one, which is why it is here for the record and why the
comparisons that decided anything in this cycle were made interleaved
on one machine, minimum of nine or fifteen rounds, with `IyiMark.workers
= 2` where the point was to stand where three cores stand.

**Which thread a mark runs on is measured, not estimated.** A mark
beside the program costs two stops and a helper's wake; a mark inside
one stop costs the live set. Until 0.10.0 the choice came from an
estimate - the last mark's live bytes against `PARALLEL_FROM`, a
megabyte - and an estimate is the last mark's, not this one's. Binary
trees' second mark read sixteen bytes, the stretch tree having gone,
and marked the three-megabyte long-lived tree inside its pause: 2 ms,
in a table whose other rows are tens of microseconds. Bounding the
estimate the other way (the last mark's bytes plus what was allocated
since, which is what could be live) put churn's 122 tiny marks beside
the program, and waking fifteen helpers 122 times cost churn three
times its wall time.

So there is no estimate. Every collection stops the world, pays the
sweep debt, shades the roots and then marks up to `STW_MARK_BOUND` =
1024 objects on the triggering thread, with nothing running and no
barrier needed. A mark that ends inside the bound *was* the whole
mark: the collection finishes in that one stop, no helper woken, no
second stop - churn's every collection, 87 µs at its longest. One that
does not is a large live set: the triggering thread hands what is left
of its stack to the pool in batches, raises the marking flag, releases
the threads and wakes the helpers, and helper 0 finishes with the
second stop as before. The bound is a thousand objects because that is
about ten microseconds of scanning, which is the price of finding out.

A mark whose last one kept fewer than `STW_MARK_SMALL` = 8192 objects
is given that bound instead. A small live set above a thousand went
beside the program at every collection: after crystal-metric's ring of
503 tasks a conservative slot held its channels, 5,043 objects and
278 KB, and Base64Encode, which ran next, woke a helper at each of its
collections. On a loaded machine a third of those wakes were past a
millisecond and the second stop waited on them: an allocation loop ran
587 ms against 194, its longest pause 8 ms against 0.1. Marked in the
stop, its 181 collections paused 110 µs each and 244 at the longest.
The larger bound for every mark was 7,000 objects of scanning that a
large live set pays in each first stop before going beside the program
anyway, and binary trees' pauses summed a third more. The last mark's
count is a guess, like the estimate before it, but a wrong guess costs
the bound's scanning once rather than a whole mark.

Both platforms measure, and darwin came to it late. It kept the
estimate for most of this cycle on a measurement of a rule without its
drain: `concurrent_possible?` was opened to every collection while the
bounded mark stayed behind a Linux-only flag, so every collection on
darwin went beside the program whatever it found, and churn's 122 of
them cost 0.49 s against 0.075 - a true number for a rule nobody would
ship, read as the bound's price. With the drain on both, churn's 122
marks all end inside the bound: one stop each, 18 µs at their longest,
none beside the program, and its wall time does not move. What the
estimate cost is a stop the bound has no room for: binary trees' second
collection, on darwin with the two helpers three cores give, read
sixteen bytes of last mark, marked 2,097,568 bytes stopped and paused
2.1 ms where every other stop in that run is under 230 µs. Whether a
run lands on that collection is luck - 0.9.0's runner read 0.06 ms and
this cycle's, whose smaller objects moved the collection points, read
2.56 ms on the same three cores - and with the bound there is no such
stop to land on: 0.10 ms, and the wall times below.

What the mark asks for changed with it. A concurrent mark asks every
helper there is, where sizing it by the live set (one per megabyte) cost
binary trees a tenth of its wall time: inside a pause the wake and the
end-detection are on the critical path, so fifteen helpers over three
megabytes cost twice what three did, but beside the program the mark's
length is what the mutator pays for - in barrier work, in assists, in a
budget it cannot reset - and the cores are otherwise idle. A mark's
permits are as many helpers as it asks, and a helper woken without one
parks again without counting itself in; on Linux each helper parks on a
word of its own, a cache line apart, so waking three wakes three
threads rather than fifteen.

**One type id: the object is its fields.** Crystal's object layout
puts the type id at the object's front, an `i32` before the first
field, and the header above put it in the mark word's high half too:
every class object carried it twice, eight bytes past its fields, and
binary trees' node - two pointers - was a 32-byte chunk where Go's is
16. In 0.10.0 the front copy is gone. The compiler's `LLVMTyper` lays
a class out as its instance variables and nothing before them; every
dynamic type-id read (`type_id.cr`'s three loads, which every dispatch,
`is_a?`, cast and union unboxing go through) is the u32 at `P-4`;
`offsetof`, the layout tables and the type-info dump lost their shift
of one; and a string literal's global is `{header word, {bytesize,
length, bytes}}` with the program's pointer past the word. The word
has to be there under every allocator, or a module's object code would
link under one and corrupt under another: the arena had it; the bump
pointer and wasm's linear memory keep their size word at `P-16` and
leave `P-8` for it; Boehm's and the process heap's blocks are eight
bytes larger with the pointer eight bytes in, an interior pointer
libgc follows by default. A `--crystal` program keeps Crystal's layout
- its runtime is Crystal's, allocating through Boehm with nothing under
the pointer - and so does the compiler's own bootstrap, which is such
a program; `Program#iyi_object_layout?` is the switch, true when the
iyi prelude is loaded, and the spec harness's JIT-run snippets, which
carry the default without loading it, keep Crystal's layout for the
same reason. `.iyimod` is v44: the layouts a module carries are laid
out differently, and a 0.9.0 artifact is rejected and rebuilt.

The footprint: binary trees 29 MB resident to 25, live churn 249 to
186, churn unchanged at 15 - a class object is eight bytes smaller and
the size classes are eight bytes apart, so the saving is every object's.
The live-churn program's own accounting says the same thing from the
other side: its 200,000-node list marked 14,400,096 bytes under 0.9.0's
layout and 12,800,272 under this one, which is 200,000 times eight.
Two things found on the way. A helper at the sweep round that found
every arena with work inside another's slice went back to its park as if
nothing were left, and the allocating thread swept the heap itself,
slice after slice; smaller objects and a smaller heap made the one arena
of binary trees' nodes always somebody's, and the round was worth
nothing until the helper learned to wait a slice and look again - how
long that wait has to be is darwin's story below. And the concurrent
mark's failure proof assumed the holder it moves a payload into is black
when the move happens; when it turns black is the workers' order of
business, and with objects eight bytes smaller the 200,000-cell chain
came first on the same stacks and the holder last, so the move now waits
for the holder's colour, which is the property the proof's message
always claimed.

**darwin's throughput, which the release waited on: it was the round's
retry, and its longest pause was the estimate.** Every gate passed on
darwin, its pauses were microseconds and its footprint fell with
everyone's - and its wall time on `bench/gc_race.py` was five times what
0.9.0 measured on the same three-core runner: binary trees 1.56 s
against 0.23, churn 0.74 against 0.075, live churn 0.47 against 0.10. It
was the wait in the sweep round's retry, above: a helper that finds
every arena with work inside another's slice looked again after 64 pause
hints, and every look takes the runtime lock and walks the arena list.
That is the lock every refill takes. On the shared path it came to 4.6
million looks across binary trees where the slice-long wait comes to
71,000 - the count is the code's, not the platform's, and what differed
is what a look cost the thread that wanted the lock: twenty cores and
parked helpers absorbed it, three cores and helpers that spin rather
than park did not, and the allocating thread paid for it in refills.

What the wait is worth, on a ten-core M2 Pro, unpinned, interleaved,
minimum of nine rounds: binary trees 1.33 s to 0.33, churn 0.32 to
0.061, live churn 0.33 to 0.124, where 0.9.0's own compiler measures
0.30, 0.082 and 0.116 on the same machine and the same programs. With
`IyiMark.workers = 2`, the two helpers a three-core runner gets:
binary trees 0.39 s to 0.19, churn 0.17 to 0.051, live churn 0.15 to
0.087, against 0.9.0's 0.21, 0.068 and 0.085. The round is not weaker
for the longer wait - the helpers take 13,258 slices where the short
wait took 10,292, and the allocating thread sweeps 34 where the short
wait left it 7 and no retry at all left it 471 - and every gate still
passes, `collect_trigger`'s among them, whose helpers begin 218 arenas
to the allocator's 10.

With the walls back, the pause was left, and it was the estimate's:
the longest stop in a binary trees run was 2.0 ms - one collection in
fifty-three, the one the estimate mispredicted, marking two megabytes
stopped while every other stop in the run was under 230 µs. darwin
measures the bound now too, which costs its walls nothing (churn 0.050
s against the estimate's 0.049, live churn 0.095 against 0.094, binary
trees 0.199 against 0.203, fifteen interleaved rounds each) and takes
that stop out: the same rounds read binary trees' longest stop 88 µs
against 0.9.0's 283, churn's 20 against 54, live churn's 65 against 40.
Against 0.9.0 on the same machine, with the two helpers three cores
give: binary trees 0.199 s against 0.217, churn 0.050 against 0.066,
live churn 0.095 against 0.091 at 173 MB resident against 187. That is
where the release was cut.

What the wall time was not, each measured: the helpers' park (the pipe
was built, measured and refused; they spun as they did until the
bounded spin and the futex below), the
thread-local (Mach-O keeps its accessor), the two hangs found on
few-core machines (both fixed, both in this document's Stage 8 and 9
sections), the 16-kilobyte page against `RELEASE_PAGES` (churn hands
no page back and takes none up - its counters are zero in every one of
these runs - so the resident set that moved between runs is not the
sweep's `madvise` traffic, and it moves under 0.9.0's compiler too,
6.7 MB on one run and 26 on the next), and the layout, which this
cycle changed for every program and which measures at 0.9.0's numbers
once the wait is a slice. The mark's thread was not the wall either -
it reads the same under both rules - but it was darwin's longest
*pause*, and the rule is the measured bound there now: "Which thread a
mark runs on is measured, not estimated" above has the numbers.

**darwin's helpers park: a bounded spin, then the public futex.** The
spin they kept had a price the race could not show: an idle program
held a core per helper. `bench/web_cores.iyi`'s server, idle after a
second of load, used 88.9 s of CPU in ten seconds of wall on a ten-core
M2 Pro (macOS 26.6, nine helpers) and 19.9 s on CI's three-core
macos-14 (two), and `sample` found the helpers in
`IyiMark::helper_main`; under load the spinners had the workers' cores.
darwin's helpers now do what Windows' do: spin `SPIN_BEFORE_PARK_NS` on
the generation by the clock, then sleep - on the generation word itself,
in `os_sync_wait_on_address`, the kernel comparing the word before it
sleeps the helper, and the collector's wake is one
`os_sync_wake_by_address_all`, made only when the sleepers count says
somebody sleeps. Interleaved against the spinning helpers, best of five
on the M2 and best (median) of nine on the three-core runner:

| | M2 Pro, spinning | M2 Pro, parked | macos-14, spinning | macos-14, parked |
|---|---|---|---|---|
| idle CPU over 10 s after load | 88.9 s | 0.0 s | 19.9 s | 0.0 s |
| check_version, 8 workers | 64,331 req/s, p99 44.7 ms | 114,495, p99 0.92 ms | 37,743 (33,385) | 40,870 (37,366) |
| binary trees | 0.281 s | 0.144 s | 0.177 s (0.199) | 0.192 s (0.205) |
| churn | 0.076 s | 0.060 s | 0.067 s (0.078) | 0.064 s (0.075) |

The spin is darwin's own, a quarter of a millisecond, chosen from
fifty microseconds to five milliseconds: on the M2 a long spin is cores
the program wanted (binary trees 0.135 s at fifty, 0.173 at one
millisecond, 0.274 at five; check_version 115,279, 104,986 and 81,834),
and on three cores a short one parks a helper between a burst's
collections and wakes it late (binary trees' median 0.257 s at fifty,
0.230 at a hundred, 0.205 at 250). The pipe refused before parked
between every collection with no spin first, and cost the three-core
runner binary trees 1.07 s against 0.23; with the spin first the cost
there is the table's. One cost seemed to stay on the M2:
`concurrent_mark`'s stopped mark of a 200,000-cell chain, five explicit
collections back to back with the mark alone, read 2.6 ms a pause
beside spinning helpers and 5.1 to 6.0 ms beside parked ones in the
interleaved runs above. It is not the park's. The gate's own program,
built both ways and run alternately, reads 2,592 to 2,615 µs a pause
parked and 2,594 to 2,656 spinning, each after a first run of 5.1 to
6.6 ms, and no sweep is paid inside any of those pauses (the
guess was that a parked sweep round left the next stop arenas to
sweep; the count of them is zero both ways). The second stop beside
the program fell, from 108 µs to 10.1 ms across five runs to about
300 µs [INFERENCE: its threads no longer wait behind nine spinners for
a core]. The wake is the program's own thread's: at most 25 µs on the
M2.

Why this futex. It is public from macOS 14.4, and a program built on
macOS 14 says it runs on 14.0 (`minos` 14.0 on CI's macos-14 runner,
14.8.9; 26.0 on the M2), so iyi's darwin programs need 14.4 now. A weak
import, the old spin its fallback where the name is absent, would keep
14.0 to 14.3, and iyi has no weak linkage: no annotation declares one and
codegen gives a `lib` function no linkage but the external one, so the
floor is stated (README, SPEC.md III.9) rather than worked around.
`__ulock_wait`, the private call beneath it - a parked helper's frame
under `sample` is `__ulock_wait2`, and the wake's disassembly is a call
to `__ulock_wake` -
is the same futex without the 14.4, but every program would carry a
private name, which this document refused for the stop's park. A Mach
semaphore is public everywhere, four names with `mach_task_self_`, and a
trap per sleeper in a wake the program's thread pays. A condition
variable is ruled out by the stop: no caller of the wake runs in a
signal handler, but a program thread can be stopped inside the wake
(`wake_sweep_round` runs after the runtime lock is let go), and a thread
parked holding the condition's mutex would hold the collector's next
wake. `bench/parallel_mark.sh` holds the property on all three
platforms: a second of sleep after the marks costs the process under a
tenth of a core's second (0 ms on Linux, Windows and both Macs). The
same second read 8.6 to 8.9 s with nine helpers on the M2 under the
forever spin, and the gate's copy whose spin never gives up reads 8.8 s
with nine there, 2.0 s with two on macos-14, 3.0 s with three on
windows-2025 and 9.2 s with eleven on a twelve-core Linux machine.

**This machine's cores are not alike, and the race's numbers move
with placement.** The Ryzen AI 9 465 has four Zen 5 cores and six Zen
5c: binary trees pinned to one of the first runs 241 ms, to one of the
second 358, and an unpinned run lands where the scheduler puts it - so
do Go's and Boehm's. The tables in this document are unpinned, as a
person runs a program; the comparisons between builds above were made
pinned and interleaved, which is the only way two builds' difference
was readable through it.

**darwin's thread is measured too, and it is the pthreads price by
name.** III.9's rule there is the opposite of Linux's: raw syscalls are
not a stable ABI and libSystem is the platform, so the same probe
(`{% elsif flag?(:darwin) %}`, the same table, atomics, run and
assertions) is `pthread_create`, `pthread_join`, `pthread_kill`,
`pthread_threadid_np` for the tid both the thread and its parent can
ask for, and `sigaction` with libSystem's sixteen-byte struct and
libSystem's own trampoline for the handler's return. The park is where
darwin differs in kind: there is no futex, and the `__ulock_wait`
beneath libSystem's locks is private ABI, so a stopped thread parks on
what libSystem exports. Three were measured. A mutex and condition are
four names; one `os_unfair_lock` the main thread holds is two, but the
kernel hands it waiter to waiter and the resume becomes a chain at some
40 µs a link (177 µs mean for 4 threads, 415 µs for 8); one
`os_unfair_lock` per thread, on its line, taken by the main thread
before it signals and released by N unlocks issued back to back, is two
names and resumes as fast as the broadcast. That was the probe's park
for a day, and it has a defect the numbers cannot show:
`os_unfair_lock_lock` is not on Apple's list of what a signal handler
may call, so a stop built on it works with no promise. The question
was asked again with async-signal-safety in it, and two parks that
POSIX does promise were measured against the lock: `sigsuspend` on a
mask that lets a second signal through, released by one `pthread_kill`
per thread — Boehm's stop on every POSIX, one name, and a resume that
pays the kill loop twice (711 µs mean for 8 threads against the lock's
135) — and a pipe per thread, the handler blocked in `read` and the
main thread releasing it with one `write` per thread, which is the
lock's numbers below the core count (stop 2.0 / 20 / 50 µs best for 1,
4, 8 threads; resume 0.8 µs, 27 µs, 122 µs mean) for `pipe` and `read`
where the lock cost its two calls. The pipe is the probe's park now,
and the handler finds its own pipe through a `@[ThreadLocal]`, which
is what Stage 4's handler will do for the thread's state. Past the
core count the pipe's stop mean is several times the lock's (3.6 ms
against 0.5 for 16 threads) for a reason not yet read, and outside the
regime the design lives in. `sched_yield` was measured and left out:
it is a name, its own reschedule is 4 µs on the one-thread stop, and a
`yield` hint in the main thread's spin costs neither. The floor is
therefore held as an exact list by `bench/thread_floor.sh`: the
runtime's twelve names, plus these eight — the five above, `pipe` and
`read`, and `__tlv_bootstrap` — with each refused variant held to a
list of its own.

The pipe did not survive the runtime. Each thread's pipe was made when
the thread was and never closed, two descriptors for every thread a
program ever started, and under a terminal's `ulimit -n` of 256 five
hundred short-lived threads died at "pipe failed" (macOS 26.6, Apple M2
Pro, 10 cores, the user's machine). Once the mark helpers needed macOS
14.4 for libSystem's public futex, the stop could park on it as Linux's
does on the kernel's: `os_sync_wait_on_address` on the one release
word, released by one `os_sync_wake_by_address_all`. Its disassembly
is an argument check and one `__ulock_wait2` system call, holding no
lock and writing nothing but errno on a failure, which the handler puts
back — as safe there as `read`, without POSIX's list to say so. It is
the probe's park now, and costs the floor no name, since the helpers'
park already carries both: a thread's names are six, the five above and
`__tlv_bootstrap`. One thread's best resume in the probe was 0.21 µs
against the pipe's 1.75, and 10.5 and 14.6 µs against 12.5 and 19.3
for 4 and 8 threads, in one run of each on the M2; `-Dtf_park_pipe`
keeps the pipe measured.

Go's stop was weighed too, and it is the one this probe cannot build
without the compiler's help. Go's handler blocks nowhere: it
rewrites the interrupted context so the thread, on return from the
signal, runs a trampoline that saves every register, parks in ordinary
code where any lock is legal, restores every register and jumps back
to the instruction it was interrupted at. The jump back is the
problem: after every register is restored there must be one left to
hold the address, and aarch64 has no jump through memory. Go's
compiler reserves R27 for exactly this (and preempts only at safe
points where it knows R27 is dead); LLVM reserves nothing for iyi, and
x18, the one register darwin reserves, is zeroed by the kernel on any
exception return, so a jump through it has a window a context switch
can hit. On x86_64 `ret` pops the way back and no register is needed.
So the Go-shaped stop on aarch64 is a codegen decision — reserve a
register the way Go does, at the cost of one fewer for every
function, and emit safe-point information or accept preempting
anywhere — and Stage 4 records it as the option that buys a handler
with no blocking call in it, against the pipe, which blocks in the
one call POSIX promises. The pipe is the default until that decision
is measured.

`__tlv_bootstrap` is what a thread-local costs darwin. There is no
local-exec on Mach-O: the compiler emits `adrp`/`add` to a 24-byte
descriptor in `__thread_vars`, loads its thunk and calls it, and the
thunk the linker wrote is `__tlv_bootstrap`, which dyld rebinds to its
own `tlv_get_addr` at load. Every `@[ThreadLocal]` access on darwin is
that call. And on Linux it is a call too, which the IR says and the
earlier "one load" did not: the compiler wraps every thread-local
class variable's address in a `noinline` function (`*Tls::slot` in the
release IR of both targets), on purpose — a fiber can move between
threads, so the address must never be cached across a context switch
— and the local-exec load lives inside it. Measured, because the
cutover puts the scheduler's current fiber behind it: the probe's
release build does ten million read-modify-writes of a
`@[ThreadLocal]` and of a plain class variable, each in its own
`@[NoInline]` frame, and the thread-local costs 3.2 ns to the plain
2.0 on darwin (two accessor calls, one for the load and one for the
store, each a thunk call inside, dyld's fast path being a
`tpidrro_el0` read and a table lookup) and 4.7 to 3.0 on aarch64 Linux
in a container. The price is the accessor call, not the platform; a
call, but not a cost the cutover has to design around. The block
itself costs nothing:
dyld lays it out per thread from `__thread_data` on first touch,
however the thread was made, so `Tls.make` has no darwin arm and the
probe's proof is the assertion alone — every thread read the image's 7
in its own copy and its own tid in its own slot for the whole run — and
the driver's failure proof is to delete the annotation, after which the
slots are one thread's class variables and the program names the clash
on the first thread joined. One more name appeared in a darwin
`--release` binary and it was not the thread's: `bzero`, the aarch64
back end's lowering of a memset it will not inline, and the compiler
zeroed every `Pointer.malloc` with one then (under the arena it no longer
does, SPEC.md III.4.13 part 9) — a plain binary had only small
constant ones, a release binary inlines the allocator and keeps its
variable-length ones, and a plain binary with a large constant one (the
root exercise's 1.5 MiB object) named it too. A release `hello` carried
it and `bench/dependency_floor.sh`, which builds plain, never saw it.
It is the program's own now: the prelude defines `bzero` beside its
`memset`, in inline-asm stores because the loop-idiom pass would turn
a zeroing loop in a function of any other name back into the intrinsic
(the first version tail-called itself), and a darwin binary asks
libSystem to clear nothing — which is where Go stands on darwin, with
its own `memclr` and libSystem only for the kernel's door.

The numbers, release build, an M2 Pro (10 cores, 6 performance and 4
efficiency), 200 rounds, threads spinning the whole time, read on the
24 MHz counter (CLOCK_MONOTONIC_RAW, which is the prelude's darwin
clock now, because CLOCK_MONOTONIC there is rounded to the
microsecond): stop 1 thread best 2.0 µs / mean 2.2 µs; 4
threads 23 / 35 µs; 8 threads 54 / 100 µs with a 1.9 ms worst; 16
threads best 90 µs but mean 0.95 ms and worst 15 ms; 64 threads best
0.5 ms, mean 2.2 ms, worst 35–54 ms. Resume: 0.2 µs for 1 thread, 10 /
45 µs for 4, 18 / 155 µs for 8 — and then 4 ms best and 20 ms mean for
16, 13–44 ms best and 110 ms mean for 64. Two readings. The stop is the
`pthread_kill` loop itself: timing the loop apart from the handlers'
arrival gives 0.5 µs for one kill and 24, 83 and 612 µs for 4, 8 and
16, so every kill after the first costs 6–7 µs in the call — delivery
is serialised somewhere the sender waits on — where Linux's `tgkill`
costs about one, and a darwin stop below the core count is linear in
threads at that slope. Past the core count the resume, not the stop,
is the timeslice: the released threads run and spin, and a thread the
unlock woke has to wait for one of them to be descheduled, which on
XNU's default 10 ms quantum is the 4 ms best and 20 ms mean 16 threads
show — the same half of the pause Linux's oversubscribed resume lands
on, at the larger quantum. The two decisions above
stand on darwin with more force: marking workers and the mutator's M
are bounded by the core count, or a resume is tens of milliseconds by
construction.

The obvious other darwin stop was measured and refused. A signal is not
the only way to hold a thread there: Mach's `thread_suspend` on the
port `pthread_mach_thread_np` answers returns with the thread held —
XNU waits for it — and `thread_get_state` with ARM_THREAD_STATE64 then
reads its registers with no handler and no park, which is what Boehm
does on darwin. Four libSystem names for the signal arm's four, and it
is kept under `-Dtf_mach` with its own exact list and its own table in
the driver, because the comparison should stay a measurement. Same
machine, same rounds: stop 1 thread 3.8 µs best to the signal's 2.0;
4 threads 24 / 52 µs to 23 / 35; 8 threads 58 µs / 160 µs to 54 / 100;
16 threads best 110 µs but mean 5.4 ms to 0.95; 64 threads mean 31 ms
to 2.2. Resume is worse still past 4 threads: 3 ms mean for 8 against
155 µs. The reading is serial against parallel: each `thread_suspend`
returns only once its target has been through a core and stopped, and
the next begins after it, where N `pthread_kill`s are queued at once
and the handlers stop in parallel as their threads get a core. So
Stage 4's darwin stop is the signal and a park the stop releases at
once - the per-thread pipe then, libSystem's futex since - and its
register capture is the handler's `ucontext`, as on Linux.

**Owner's Decision:** Own the garbage collector. Concurrency, parallelism, and performance control are the reasons. gcry is prior art: measurements, design hints, and a record of what has already been tried and cost what. iyi writes the heap, the STW mechanism, root discovery, and finalizers from scratch.

---

## The Cost of Ownership

iyi is now responsible for what gcry has working: a memory allocator with size classes, stop-the-world synchronization across threads and fibers, root discovery including the suspended-register cases that took gcry until v0.19 to close, finalizer execution, and weak reference handling. This is not an implementation of an algorithm; it is infrastructure. **Point of no return: Stage 5 (Marking).** Once the compiler emits pointer maps and marks live objects, bdw-gc can no longer be the fallback. The compiler's parallel codegen depends on collection; a broken collector breaks the compiler.

What iyi gains: exact control over concurrent marking (parallel work distribution, work stealing), tight coupling between codegen and collector (pointer maps, object headers, write barriers), and a performance baseline measured against real workloads rather than inherited from Boehm.

---

## The Two Precision Requirements (SPEC.md II.5)

1. **Heap-layout precision (REQUIRED):** Which words inside an object are pointers. R-4 stencils one compiled body per GC shape, so pointer maps travel with shapes. The compiler has this table exactly; no discovery needed.

2. **Stack-root precision (DEFERRED):** Which stack slots hold pointers. Requires stack maps from codegen and a frame walker at runtime. gcry measured this at approximately 2x cost with no RSS win (FINDINGS from github.com/sdogruyol/gcry/blob/master/docs/STACK_MAPS.md: "**stack-map precision is correctness-stable and NOT an RSS win**"). That result is worth inheriting rather than repeating. Do not implement; measure first if workloads differ.

---

## Staged Implementation Plan

Each stage is independently verifiable; the tree is never left broken between them.

### Stage 1: Pointer Map Emission & Parallel Marking Infrastructure

**What is TRUE at the end:** Every type has a `TypeLayout` in `.iyimod`, keyed by `type_id`. Object headers include a mark word designed for parallel concurrent marking (tri-color bits, CAS-safe). The architecture accommodates parallel work distribution.

**Tasks:**

1. **Pointer Map Emission:**
   - Extend `.iyimod` with a `Layouts` section: `type_id` → `TypeLayout` entries.
   - `TypeLayout` struct: `type_id: Int32`, `alloc_size: UInt32`, `scan_cap: UInt32` (unrounded instance size, caps conservative fallback), `scan_offsets: Array(UInt16)` (pointer field byte offsets, mark and recurse), `noscan_offsets: Array(UInt16)` (pointer-containing fields that are not themselves traced, e.g., weak references, integer tables like `Array` buffer).
   - Codegen pass: after all types are lowered, walk the type table and emit a `TypeLayout` for each monomorphic instance (within-module) or per GC shape (cross-module).
   - Compiler embeds layouts into every binary; no runtime discovery.

2. **Object Header Design (Parallel Marking):**
   - Object layout: `[header][user_data]`.
   - Header includes:
     - `type_id: u32` (index into layout table).
     - `mark_word: u64` (atomic, CAS-safe, holds three pieces of information):
       - Bits 0-1: color bits (00=white, 01=gray, 10=black). Tri-color invariant: a black object has no pointers to white objects.
       - Bits 2-5: reserved for future flags (e.g., has_finalizer, is_pinned).
       - Bits 6-63: can be repurposed for forwarding pointer if moving collection is added later.
   - Mark word allows atomic CAS to change color (e.g., `cas(&mark_word, white, gray)` in marking, `cas(&mark_word, gray, black)` in scan completion).

3. **Concurrent Marking Work Distribution (Design):**
   - Global work queue: thread-safe, lock-free (or fine-grained locks for now; optimize later).
   - Each marking worker thread: pop a gray object from the queue, scan its pointer fields, enqueue any white targets it finds as gray.
   - Load balancing: work stealing (if one worker's queue is empty, steal from another's). Deferred to Stage 6; for now, a shared queue is sufficient.
   - Mark word state transitions: only the marking phase changes colors; mutators do not touch the mark word (write barriers observe the mark word but do not change it).

4. **Write Barrier Design (for concurrent marking):**
   - When a mutator writes a pointer to a heap object: if source is black and target is white, change target to gray (add to marking queue).
   - Implementation: codegen inserts a check before every heap-to-heap pointer write (Stage 2 inserts the instrumentation, Stage 6 does the marking from it).
   - No barrier needed for writes from stack (stack is re-scanned each collection).

**Verification:** `iyi build` produces `.iyimod` with `Layouts` section; object headers are the right size; mark word bit manipulations are CAS-safe.

---

### Stage 2: Allocator: mmap-backed Size Classes

**What is TRUE at the end:** Memory allocation uses size-class arenas; arena growth is via mmap; allocation and free are O(1) on average; heap is addressable and traversable.

**Tasks:**

1. **Size Classes:**
   - Define size classes: 16, 32, 64, 128, 256, 512, 1024, ... bytes, up to ~1 MB.
   - Each size class has a free list and an arena (one or more mmap regions).
   - Allocation: find size class for the requested size (round up), pop from free list. If empty, mmap a new arena and populate its free list.
   - Free (after mark): add chunk back to its size class's free list.

2. **Arena Structure:**
   - One arena = one contiguous mmap region (e.g., 16 MB or 32 MB per arena).
   - Arena header: size, number of free chunks, free list.
   - Chunks within the arena are sized uniformly (all chunks in a size-16 arena are 16 bytes).
   - Arena is addressable: given a pointer, the allocator can find its containing arena and size class.

3. **Large Objects (> ~1 MB):**
   - Allocated via direct mmap, one object per mmap region.
   - Freed directly via munmap.
   - Tracked separately (large-object list).

4. **Platform Integration:**

   **Linux (x86_64, aarch64):**
   - `mmap(PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0)`.
   - `munmap(addr, size)` to free.
   - Page size: 4 KiB (portable; do not assume).

   **macOS (x86_64, arm64):**
   - `mmap(PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0)`.
   - `munmap(addr, size)` to free.
   - Mach VM is available but mmap is sufficient.

   **Windows (x86_64, arm64):**
   - `VirtualAlloc(NULL, size, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE)`.
   - `VirtualFree(addr, size, MEM_RELEASE)`.
   - Granularity: 64 KiB allocation granule, 4 KiB page granule.

   **wasm32 (wasi):**
   - No mmap. Use `memory.grow(delta_pages)` (iyi has this primitive per decision #4).
   - Manage heap manually within linear memory: watermark allocator for now (allocate from the end of used memory; no freeing until next collection).
   - Deferred complexity: fragmentation management via free lists in wasm32 heap.

5. **Allocator State:**
   - Global allocator lock (fine-grained or per-arena later).
   - Arena list: traversable for GC root scanning and heap statistics.
   - Free lists: per size class, per arena or global (measure before choosing).

**Verification:** Allocate and free objects of various sizes; verify no corruption; inspect arena structure; measure allocation speed (should be O(1) or close).

---

### Stage 3: Root Discovery (Conservative, Precise in Scope)

**What is TRUE at the end:** STW is not implemented yet, but the mechanisms to find roots are in place: stack bounds are recorded, global segment ranges are known, Fibers are enumerable, and the logic to identify heap pointers exists.

**Tasks:**

1. **Stack Bounds (per Thread/Fiber):**
   - At thread creation: record `stack_base` (highest address) and estimate initial `stack_top` (lowest address used so far).
   - At fiber creation: record fiber's stack boundaries from the fiber's structure.
   - Conservative stack scanning: every word from `stack_top` to `stack_base` is a potential pointer. If it points into an allocated chunk, mark the target.

2. **Register Scanning (Deferred to Stage 4 with STW):**
   - At STW, read registers from suspended threads.
   - Treat register contents as roots.

3. **Global Segment Scanning:**
   - Identify static memory ranges:
     - **Linux:** `__data_start` to `__bss_end` (from link script or symbols).
     - **macOS:** `__DATA` and `__DATA_CONST` segments (from Mach headers).
     - **Windows:** `.data` and `.bss` sections (from PE header).
     - **wasm32:** Static memory region (compile-time known; no runtime discovery).
   - Conservative scan: every word in the segment is a potential pointer.

4. **Fiber Enumeration:**
   - Maintain a registry of live Fibers (Fiber struct includes a linked-list node or an array index).
   - At GC time, enumerate all Fibers.
   - For each Fiber, scan its stack conservatively.

5. **Pointer Validation:**
   - Given a word-sized value, determine if it is a valid heap pointer:
     - Is it within any arena's address range? (use arena list).
     - Is it within an allocated chunk's bounds? (use chunk headers or a bitmap).
   - If yes, it is a pointer; mark the target object.
   - False positives are safe (conservative scanning); false negatives (missing a live pointer) are bugs.

**Verification:** Write a test that allocates objects and embeds pointers in global memory, stack, and registers; verify that manual root discovery finds them.

---

### Stage 4: Stop-the-World Synchronization

**What is TRUE at the end:** All threads and fibers can be paused simultaneously; their registers and stacks are accessible; the program is paused long enough for a collection phase.

**Tasks:**

1. **Threading Model (iyi/Crystal):**
   - iyi inherits Crystal's Fiber-based concurrency. Fibers are lightweight; many can run on one thread.
   - Threads exist (System threads that run Fibers). At STW, all threads must pause.
   - Main thread initiates collection (a GC trigger: either an allocation request or an explicit call to `GC.collect()`).

2. **Platform-Specific STW:**

   **Linux:**
   - Use `SIGSTOP` (better) or `SIGUSR1` (compatible) to pause threads.
   - `raise(SIGSTOP)` on other threads; they pause.
   - Parent thread waits for all to pause (via `/proc/<pid>/stat` checking thread state, or a barrier).
   - Run collection.
   - `SIGCONT` to resume all threads.
   - Alternative: `ptrace(PTRACE_ATTACH)` on each thread, but `SIGSTOP` is lighter.

   **macOS:**
   - Use Mach `thread_suspend()` to pause threads.
   - Enumerate threads via Mach kernel; call `thread_suspend()` on each.
   - Run collection.
   - `thread_resume()` to resume all.

   **Windows:**
   - Use `SuspendThread(thread_handle)` on each thread.
   - Get thread context via `GetThreadContext()` to access registers.
   - Run collection.
   - `ResumeThread(thread_handle)` to resume.

   **wasm32:**
   - Single-threaded; no STW needed. Collection happens at a cooperative yield point (e.g., at the end of a Fiber's `yield`).

3. **Safe Points:**
   - A thread can only be paused safely if it is not inside an atomic operation or a signal handler.
   - For now (Stage 4), assume all threads are at safe points (i.e., in user code, not in libc).
   - Deferred: add explicit safe-point checks for long-running operations (e.g., polling inside a library).

4. **Register & Stack Access:**
   - At STW, read the suspended thread's registers and stack:
     - **Linux:** Read from `/proc/<pid>/task/<tid>/regs` (via `ptrace`).
     - **macOS:** Extract from Mach `thread_state`.
     - **Windows:** `GetThreadContext()`.
   - Use registers and stacks as additional roots (Stage 3 prepared for this).

**Verification:** Pause a running program with multiple threads; verify they are paused; resume them; verify they continue correctly (no crashes).

---

### Stage 5: Marking Phase (Tri-Color, Single-Threaded STW)

**What is TRUE at the end:** Live objects are correctly marked. Unreachable objects remain white. The mark representation (tri-color) supports the parallel marking of Stage 6.

**This is the point of no return.** Once the compiler emits pointer maps and the GC marks heap objects, bdw-gc is no longer a fallback. The compiler's parallel codegen depends on garbage collection.

**Tasks:**

1. **Tri-Color Marking:**
   - White: unreachable (to be swept).
   - Gray: reachable but not yet scanned.
   - Black: scanned, live.
   - Invariant: no black object has a pointer to a white object.

2. **Root Marking:**
   - At STW, shade all root pointers gray:
     - Stack: scan conservatively (Stage 3).
     - Registers: scan (Stage 4).
     - Globals: scan conservatively (Stage 3).
     - Fibers: enumerate and shade from their roots.
   - Add all gray objects to a work queue.

3. **Mark Loop (Single-Threaded for now):**
   - While the work queue is not empty:
     - Pop a gray object.
     - Read its `TypeLayout` from the layout table (keyed by `type_id`).
     - If `TypeLayout` is found and matches the object's size, use `scan_offsets` to find pointer fields. Otherwise, conservatively word-scan.
     - For each pointer found: if the target is white, shade it gray and enqueue.
     - After scanning, shade the object black.

4. **Mark Word Atomicity:**
   - Color transitions use CAS on the `mark_word` to be thread-safe (even though marking is single-threaded here; this prepares for Stage 6).
   - E.g., `cas(&obj.mark_word, white, gray)` to shade gray; `cas(&obj.mark_word, gray, black)` to shade black.

5. **False Positives:**
   - Conservative scanning may find pointers that are not actually pointers (integers that happen to alias valid heap addresses).
   - This is safe: marking a white object as gray and then black does not hurt; it is a false negative (failing to mark a reachable object) that is a bug.

**Verification:** Mark the heap manually (with the above algorithm); compare the marked set against Boehm's mark set for the same roots on small programs; confirm match or identify differences.

---

### Stage 6: Sweep Phase & Finalizers

**What is TRUE at the end:** Unreachable objects are freed; heap space is reclaimed; finalizers run.

**Tasks:**

1. **Sweep Iteration:**
   - Iterate over all allocated objects (via arena list and chunk headers).
   - For each white object: add its chunk back to the size class's free list. Re-shade it white for the next collection.
   - For each black object: shade it white (reset for next cycle).

2. **Finalizer Execution:**
   - Before freeing a white object, check if its type has a registered finalizer.
   - Run the finalizer in a safe context (not in an arbitrary Fiber; use a dedicated finalizer queue or thread).
   - Then free the object.
   - Finalizers must not allocate or spawn tasks (enforce in design docs; runtime check deferred).

3. **Weak References:** built, as `IyiWeak` under `std/weak_ref`.
   - A weak reference is a *cell*: eight bytes of atomic memory, which the mark
     blackens and never scans, holding the target's address. Reading it is one
     load into a register, where the next stop's root walk finds it, so a read
     never races the clearing.
   - The cells are registered in a table under the runtime lock. At the end of
     every mark, before the epoch turns and the sweep can reuse anything
     (`scavenge`), a cell left white is forgotten (its `WeakRef` is garbage) and
     a live cell whose target is white is zeroed. A concurrent mark clears in its
     second stop, after the last drain. wasm32's collector clears between its
     mark and its sweep, and libgc does the same through
     `GC_general_register_disappearing_link`.
   - A weak reference returning `nil` after a collection is expected behavior;
     no finalizer or error. `bench/std_weak_ref_exercise.sh` holds it, with
     four threads reading beside marks that run beside the program.

4. **Heap Statistics:**
   - Track: bytes allocated, bytes freed, pause time, number of collections, objects finalized.
   - Expose via `GC.stats()` for observability.
   - Emit to metrics if the program links a metrics library (deferred).

**Verification:** Allocate objects with finalizers; collect garbage; verify finalizers run in the right order and at the right time; check RSS before and after collection.

---

### Stage 7: Parallel Marking (Concurrent STW, Multi-Worker)

**What is TRUE at the end:** Multiple threads participate in marking concurrently. Work is distributed and stolen fairly. The object header's mark word supports concurrent color transitions via CAS.

**This is where concurrency and parallelism are realized.** The owner said they want them; this stage delivers them.

**Tasks:**

1. **Work Distribution:**
   - Marking is no longer single-threaded. Multiple worker threads mark concurrently.
   - Shared work queue: thread-safe, append-only until marking is done.
   - Each worker: pop gray objects from the queue, scan them, enqueue pointer targets.
   - Synchronization: work queue uses locks or atomic CAS. Optimize after correctness.

2. **Work Stealing:**
   - If a worker's local queue is empty, it steals from other workers' queues.
   - Reduces global lock contention.
   - Deferred to Stage 7b (measure first).

3. **Mark Completion:**
   - When all workers' queues are empty and no worker is scanning, marking is complete.
   - Coordinate via a barrier or a completion counter (atomic decrement until zero).

4. **Write Barriers (Active, from Stage 1 Design):**
   - Mutators continue to run during marking (concurrent marking); they emit write barriers.
   - Write barrier: before a heap-to-heap pointer write, check if source is black and target is white. If yes, shade target gray.
   - Implementation: codegen (instrumented in Stage 1) calls a barrier function or inlines the check.
   - Barrier function is cheap: an atomic CAS on the mark word; most writes do not cross the black-white boundary.

5. **Pause Phases:**
   - Brief initial pause (STW): shade roots gray; start marking threads.
   - Concurrent marking: mark runs while mutators run and emit barriers.
   - Brief final pause (STW): rescan roots and stack (changed while marking ran); mark any new gray objects; mark all workers as black.
   - Sweep: not STW; can happen concurrently with mutators (deferred; measure first).

**Verification:** Spawn multiple tasks; allocate heavily; verify mark completes correctly; check for missed or over-marked objects; measure pause time and throughput.

---

### Stage 8: Concurrent Sweeping & Finalization

**What is TRUE at the end:** Sweep does not require STW. Finalizers run asynchronously in a dedicated thread. Memory is reclaimed while the program runs.

**Tasks:**

1. **Non-STW Sweep:**
   - After mark phase (all workers idle), start a dedicated sweep thread.
   - Sweep iterates over arenas and chunks; does not hold a lock (or minimal locking).
   - Mutators can allocate from un-swept arenas (using a different free list or bitmap).
   - Built, not as planned: no dedicated thread, but slices of an arena from a cursor, taken by the mark's helpers after every collection and by an allocating thread for the slice it needs (the footprint section's account of Stage 8).

2. **Finalizer Thread:**
   - Finalizers run in a dedicated thread (not in the marking threads, not in mutator threads).
   - Finalizer queue: populated during sweep.
   - Finalizer thread: dequeue and run, one at a time.
   - If a finalizer allocates, it can trigger the next collection immediately; ensure no deadlock.

**Verification:** Collect garbage; verify finalizers run asynchronously; measure time between sweep start and mutator resume.

---

### Stage 9: Incremental Marking (Measured, Optional)

**What is TRUE at the end:** Pause time is predictable and small (e.g., < 10 ms). Marking happens in incremental bursts instead of one long STW.

**Only if:**
- Measurements show concurrent marking from Stage 7 is insufficient (pause still > 100 ms on large heaps).
- Predictability is a requirement (e.g., interactive apps with strict latency budgets).

**Approach:**
- Divide marking into multiple STW bursts, each < 10 ms.
- Between bursts, mutators run (with write barriers active).
- On the next burst, resume from where the previous burst left off.
- Requires careful synchronization (work queue, barrier).

**Decision:** Measure first (Stage 7). Do not implement unless needed.

---

### Stage 10: All Four Platforms (Windows & wasm32)

**What is TRUE at the end:** GC works on all four targets: Linux, macOS, Windows, and wasm32. Pointer maps account for platform-specific sizes and alignments.

**Tasks:**

1. **Windows Integration:** (Completed for x86_64)
   - STW: `SuspendThread()` and `GetThreadContext()` for register capture.
   - Allocator: `VirtualAlloc()` / `VirtualFree()` arenas, MAP-aligned via reserve/release/commit loop; `PAGE_READWRITE`, and a page release that decommits, the page committed again before it is next used, so it reads zero the way one `MADV_DONTNEED` released does (`MEM_RESET` did not: `bench/reuse_integrity.sh`).
   - Root discovery: PE header parsing for `.data` and `.bss` ranges (omitting `.rdata` to avoid scanning read-only constants); TEB stack bounds (`StackBase` at `gs:0x08`, `StackLimit` at `gs:0x10`); callee-saved registers (rbx, rbp, rdi, rsi, r12-r15) via `spill_registers` (64 bytes).
   - Test: `bench/windows_exercise.iyi` and `bench/windows_exercise.sh`, executed in CI on `windows-2022` (`windows-collector` job).

2. **wasm32 Integration:** (Completed for wasm32-wasi)
   - Allocator: linear memory watermark with 64 KiB size-classed arenas, chunk headers, and free list reuse.
   - Root discovery: linear memory scan from stacksave to __heap_base, and globals from 0 to __data_end; the compiler keeps in a stack slot every value a call may outlive (`src/compiler/iyi/wasm_roots.cr`), so a value held only in a wasm local is in linear memory too.
   - Mark and sweep: mark-queue with layout table traversal; sweep into free lists and large object tracking.
   - Verified: bench/wasm32_exercise.sh passes under wasmtime in default and release modes.
   - Large objects reserve the arena header at offsets 0, 8, 16 and 40,
     followed by object header words at offsets 48, 56 and 64. The payload
     begins at offset 72; allocation reserves 96 bytes in addition to the
     payload. Interior pointers in any page resolve through the large-object
     list, even if payload bytes resemble an arena's magic value. Sweep marks
     an unreachable large object free and counts its payload bytes; wasm
     linear memory and large-object pages are retained rather than reused.
     The exercise holds twelve 1,048,592-byte strings across collections,
     keeps an object alive with only a third-page pointer, and checks sweep,
     weak references and realloc. Mutations restoring the overlapping header
     or limiting lookup to the first page must fail.
   - The mark queue starts in the first heap page with room for 7,936
     entries. When it fills it moves to pages of its own with twice the
     room, and the pages it leaves are not reused; a growth the host
     refuses ends the program with `iyi: out of memory`. The exercise holds
     40,000 nodes in one array, each holding another, across a collection.
     Mutations growing the queue a page at a time or refusing its pages
     must fail.
   - **Locals are roots (closed).** The walk reads linear memory, and a wasm
     local is not in it: an object held only by a value the backend kept in
     a local was freed by a collection that came while it was held. Under
     `--release` a top-level array of 200 objects read back empty after a
     collection and the same in a function ended the program; a plain build
     lost a temporary - `pair(Box.new(40), Box.new(2))` added to 1848, the
     first box freed while the second was made. The fix is a pass the
     compiler runs on wasm32 after optimisation, plain or not
     (`src/compiler/iyi/wasm_roots.cr`): every parameter and instruction
     whose type can carry an address (a pointer, an integer of 32 bits or
     more, an aggregate) that is used past a call - in another block, by a
     phi, or in its block with a call between - is stored to an alloca of
     its own where it is defined, with a volatile store. SSA values do not
     change, so one store keeps the value reachable while its frame lives.
     LLVM's `llvm.gcroot` covers allocas only, and Binaryen's
     `--spill-pointers` i32 locals only and is another tool to ship; this
     covers temporaries and integers and is part of the compiler.
     `bench/wasm32_exercise.sh` section 7 holds objects in locals alone -
     an array at the top level and in a function, a call's arguments, a
     chain, a union made in place - across a collection with the stack
     scrubbed beneath it, and the weak section holds its arrays in locals
     with the trigger on; the compiler without the pass fails both, plain
     and `--release`, and each of four rules removed (parameters, a call in
     the block, a use elsewhere, integers) fails one. The cost under
     `--release`: an allocation-heavy tree build 0.14 s to 0.19 s, an
     arithmetic loop unchanged, the binary 5% larger.

3. **Platform-Specific Pointer Maps:** (Measured and verified)
   - Codegen emits target-specific TypeLayout entries for each build target based on LLVM target data.
   - On wasm32, pointer fields and allocations take 32-bit sizes and alignments (e.g. 16 bytes vs 32 bytes on 64-bit host).
   - .iyimod artifacts strictly record target_triple in their header and reject mismatched imports at compile time; entries do not need extra target keying.

**Verification:** Build and run samples on all four platforms; verify collection works; measure RSS and pause time.

---

## The Asymmetry: Pointer Maps as iyi's Advantage

gcry's layout.cr reverse-engineers type layouts from outside the compiler:
- Walks `Reference` subclasses with a macro.
- Maintains a blacklist of unsafe prefixes (`Crystal::`, `LibC::`) whose layout cannot be trusted.
- Hardcodes field offsets for Crystal's `Hash` internals.
- Falls back to conservative word-scanning when unsure.

From github.com/sdogruyol/gcry/blob/master/src/gcry/layout.cr:
```
# Compile-time prefix blacklist. Types whose ivar layout Crystal guarantees
# to keep stable across versions (built-in stdlib) get precise offsets via
# the macro walk below; types in these prefixes ("Cry", "Crystal::",
# "LibC::") change shape across versions or carry platform-specific
# conditional fields that the macro cannot see. Skip them: they keep
# conservative scanning, which is safe.
UNSAFE_PREFIXES = {"Cry", "Crystal::", "LibC::"}
```

**iyi emits the same table exactly**, for every type, with no macro walk, no blacklist, no hardcoded offsets, and no fallback to conservative scanning (except when a type is genuinely unknown at runtime, which is an error or a dynamic load). The compiler has the layouts; it computes them while building the type; it emits them directly into `.iyimod`. This is the fundamental asymmetry that justifies ownership.

---

## Concurrency Coupling to III.4 (Structured Concurrency)

III.4 defines structured concurrency: tasks are spawned inside a `group`, and the group's block cannot exit until all tasks finish. The GC must respect this boundary.

**Stage 7 Integration:**
- Each spawned task is a Fiber. The task group is a collection of Fibers.
- During STW, only Fibers in the active task set are paused. Fibers from completed groups are not live (they are not roots).
- The GC can enumerate active task groups and pause their Fibers selectively.
- No task can escape an STW pause (enforce in the task scheduler; a task cannot block or run during marking).

**Write Barriers & Cancellation:**
- A task can be cancelled by its group. Cancellation is a control-flow event (not an exception, not a signal).
- Write barriers do not need to know about cancellation; barriers run before the write happens.
- If a task is cancelled, it unwinds (or stops gracefully); any objects it allocated are reclaimed by the next collection.

**Tasks across cores (SPEC.md III.4.13), built: nothing new in the
collector.** Parallel tasks run on a pool of worker threads, each an
`IyiThread` with a registered line, so a collection stops a worker with
the same signal (a suspend on Windows) wherever it stands - running a
task, or waiting in its poller, whose `EINTR` is a wakeup with no news -
and scans its spill and its stack from the stopped sp to the top of the
mapping that holds it, a fiber's or the worker's own. Parked fibers on
every worker are on the one fiber registry the root walk already reads;
a parallel task waiting in the pool to start has no stack yet, and is
rooted through the registry by its proc. Nothing in the collector
assumes a fiber stays on one thread either, now that a started task
resumes on whichever worker is free: the registry is one list for every
thread, a stopped thread's stack is bounded by whichever fiber's mapping
holds its sp (`IyiScheduler.fiber_top_holding`, asked of every fiber),
and a fiber on its way between workers - runnable in a ring, its saved sp
on its own stack - is scanned from that sp, while the thread still
switching away from it covers it from its own. The worker's allocator
cache is a thread-local read through the thread pointer at every access,
so a frame that resumes elsewhere allocates from the new thread's.
`bench/parallel_exercise.sh` holds it: eight parallel tasks each keep a
list of 150,000 nodes on their own stacks through the collections the
others trigger, and find it whole by checksum; and
`bench/parallel_migrate.iyi` checks 32 tasks' lists node by node after
each of 30 parks, hundreds of them resumed on another worker, through
20 to 28 stops, where a collector that skipped runnable fibers loses one.

**A pool's workers and the centre: a lock per size class.** The pool
was the first thing to put a dozen threads on the allocator's slow path
at once, and the slow path was one lock. Every refill a cache could not
satisfy, every claim of a sweep slice, every warm run threaded and every
bump region set took the runtime lock and walked the whole arena list
under it - a list that grows by a fill arena per class per worker. A
12-worker HTTPS `check_version` server had 111 of 500 sampled thread
stacks inside that lock (refill 38, the sweep's claim 30, `reopen_pages`
20), and `bench/web_cores.py` answered 20,400 requests a second per core
there against 30,500 on four workers.

The split is Go's mcentral beside its heap lock. Each size class has a
line of its own on the centre: a lock, the stack of batches the sweep
helpers leave, and the list of the class's own arenas. A refill, a
slice's claim and its hand-back, a warm run threaded, a region set and
`free_unswept` take their class's lock and walk their class's arenas.
The runtime lock keeps what is the heap's - the list of every arena and
the directory, the large list, the caches list, the epoch and the pause
- and is taken before a class's lock, never after: its spin parks a
thread for a pause, and a thread parked holding a class's lock would
hold it against the pause's own sweep. Nothing parks under a class's
lock, so a pause finds them all free and takes none. And a thread that
sweeps a slice for its cache keeps the slice's batch as its own list
rather than pushing it to the centre and popping one back, the mcache
sweeping the span it is about to use: one lock round trip fewer per
slice, and the batch is the sweeper's. The collector's side is
unchanged - every list is dropped at a pause, a thread's last act
retires its cache, an object born under a mark is black - and two waits
on another walker's claim (the refill's, `free_unswept`'s) park for a
stop where they hold nothing, as the runtime lock's spin did when they
waited there: the claim may be a helper's whose end waits for the
runtime lock the stopping thread holds.

Measured interleaved with the build before it, best of three, 0 to 0.2
cores busy elsewhere: HTTPS `check_version` on twelve workers 204,526 a
second on 599% CPU against 167,319 on 819% - 34,100 a second per core
against 20,400, and Go's 32,200 - with no sampled stack in a lock (10
stops, 250 stacks) and 41,000 minor faults in ten seconds against
781,000. `bench/alloc_cache.sh` holds it: workers' cells whole through
collections, no chunk on two lists, every list empty after a collection,
no cache left by an ended thread, a class's dead cells handed back out
before any of it is carved afresh, and broken copies - a sweep that
hands nothing back, a worker that throws its swept batch away, lists
kept across a collection, a class's lock or a walk claim that excludes
nobody, an unretired cache - each caught.

The reuse check is the second one written. The first summed every
arena's frontier over a wave of work beside the helpers, and it was
unsound three ways: it failed 21 runs in 120 with the runtime before the
split and 11 with it, the frontier growing by up to 0.92 of what the wave
allocated; the helpers' batches handed back what a worker's dropped
batch lost; and the scavenge handed back the arenas a sweep that returns
nothing leaves all dead, so the sum fell. The check now runs first, with
no helper and the trigger off but for one lazy collection. The workers
drop every other cell of an 88-byte class of their own, so no page is
all dead and neither the warm and cold page paths nor the scavenge come
into it; they sweep the class back themselves; and a second wave of as
many cells may move the class's frontier by what the caches can hold
past their need - a slice's batch and a carved page each - and no more.
It passed 60 runs of 60 at each of four, eight and twelve workers, plain
and release, the frontier moving 65,472 bytes at the most where twelve
workers' caches may hold 905,216; both broken copies carve the whole
wave, 11,555,456 bytes on eight workers, and fail at the check by name.

What the split did not move is `bench/alloc_scaling.py`'s curve: twelve
workers allocating flat out still run at 22% of one worker's rate per
worker (24% before), with the lock gone from their stacks too (1 of 500
against 87). Their heap grows, and the cause is measured, and it is not
the budget. Interleaved with the build before the split, five runs each
of 200,000 requests a worker, peak resident set, collections, minor
faults and wall time:

| workers | build | peak RSS | collections | minor faults | wall |
|---:|---|---:|---:|---:|---:|
| 1 | before | 11 MB | 57 | 2,531 to 2,595 | 0.106 to 0.115 s |
| 1 | after | 11 MB | 57 | 2,526 to 2,542 | 0.103 to 0.131 s |
| 4 | before | 89 to 114 MB | 54 to 66 | 24,300 to 29,899 | 0.223 to 0.242 s |
| 4 | after | 79 to 114 MB | 50 to 66 | 20,878 to 30,789 | 0.200 to 0.261 s |
| 12 | before | 593 to 899 MB | 23 to 41 | 170,676 to 267,174 | 0.419 to 0.851 s |
| 12 | after | 637 to 925 MB | 14 to 28 | 192,093 to 301,879 | 0.398 to 0.665 s |

The suspect was the budget's floor of half of what the sweep walked,
which the Stage 4 account above describes; it went with the lazy sweep.
A counting copy of the runtime (not committed) found the budget at its
4 MiB floor on four workers and at 9.1 MB at the most on twelve, twice
the 4.6 MB a mark found live. What grows the heap is allocation while a
collection waits.
The thread that crosses the budget pays the last epoch's sweep debt
alone before its first stop - 1,239 to 2,794 arenas over a twelve-worker
run, up to 71 ms at a time, 267 to 411 ms in all - and the other eleven
allocate 1.5 to 2.3 GB beside it, unchecked, since a collection is under
way; the stop finds the heap 281 to 478 MB past the budget, and the
marks beside the program take 358 to 595 MB more. With no helper, every
collection stopped, twelve workers peaked at 131 to 186 MB through 45 to
94 collections, in 0.66 to 0.94 s against 0.43 to 0.61. A server is not
that shape: `bench/web_cores.iyi` on twelve workers, HTTPS
`check_version` under wrk for 20 s, three runs each, peaked at 29 to 30
MB resident where it peaked at 47 to 75 before, through 5,309 to 5,377
collections (1,744 to 1,904), with 81,370 to 103,065 minor faults
(1,428,966 to 1,446,569), answering 200,022 to 201,538 requests a second
(147,597 to 156,580). The debt paid alone is left as it is: what the
other threads may allocate while a collection waits on it is the
trigger's question, not the centre's.

Neither build hung in 240 runs each of the scaling program and the
first reuse check's gate at four, eight and twelve workers, plain and
release; one four-worker run of a cut without the two parks did hang
past ten minutes, and five more runs of that cut did not repeat it.

**The collection's ceiling.** The trigger's question has an answer now.
The debt's assist (#145) has the threads past the budget sweep while the
triggering thread pays the debt, and the budget is floored for every
thread; but every slice still allocated on once there was no debt left
to take - through the stop, a mark beside the program and its second
stop - and an object born black under a mark is swept only after the
next mark, so the heap held the largest epoch twice. A counting copy of
the runtime (not committed) found twelve workers of the scaling program
on a 52 MB budget counting up to 232 MB in one epoch, and up to 85 MB
born under a single mark of 6 to 25 ms, its second stop alone 2 to 13
ms of one (Linux, 12 vCPUs).

So an epoch has a ceiling of 125% of its budget, the budget and the
collection's own allocation counted together - the mark's slices are
counted where the trigger's are, and its end sets the count to what was
born under it as it did. A thread whose slice finds a collection under
way and the count past the ceiling holds (`IyiMark.hold`): it sweeps
the debt, or marks while the pool has work for it, and otherwise
sleeps until the collection is let go - on a futex on Linux, a kernel32
semaphore on Windows, an empty kqueue's tenth of a millisecond on
darwin - out of the allocator's bracket, where a stop takes it as it
stands. Go's assist is the same bargain with a pacer in front of it. A
hold lasts 100 ms at the most, so a mark that never ends slows the
program rather than stopping it, and the watchdogs that look for one
still get to say so. Twelve workers peak at 158 to 180 MB in 0.70 to
0.74 s against 692 to 856 MB in 1.02 to 1.12 on the Linux machine, 154
to 161 MB against 204 to 265 on Windows 11 with 12 logical processors,
and 156 to 162 MB in 1.33 to 1.41 s against 408 to 481 MB in 1.68 to
1.99 on macOS 26.6 with an M2 Pro's 10 cores (both the user's machines),
the walls faster where the faults on fresh pages went. Servers, whose
collections end before their ceiling, did not move: `bench/web_cores.iyi`
on twelve workers within its run-to-run spread on both of the user's
machines, and `bench/release_pages.iyi` in-process at 1.83M against 1.79M
a second on the M2, peaking at 121 to 124 MB against 267 to 355.
`bench/collect_trigger.sh` runs `bench/working_set.iyi`, the scaling
program's load held to four budgets, and a copy without the ceiling that
peaks past them; `bench/release_trigger.iyi` asks besides that no slice
holds at a collection that was let go.

---

## What gcry Measured (Prior Art)

From github.com/sdogruyol/gcry/blob/master/README.md and docs/:

**Throughput:** "gcry runs at ~87% of Boehm's throughput with ~0.80x the RSS (Linux)." On Kemal (a web framework):
- Kemal `/json` throughput: ~87% of Boehm.
- Post-GC RSS: ~0.80x Boehm.
- Kemal `/` throughput: ~82% of Boehm.

**What moved RSS:**
> "Finalizer correctness and a retain policy closed the fat-app gap while precise stacks did not."

From docs/STACK_MAPS.md and measurement data: Stack-map precision cost approximately 2x overhead with no RSS win on the tested workloads.

**Root-Discovery Bugs:**
- gcry took until v0.19 to close suspended-register cases (reading the suspended thread's register state correctly).
- Fiber stack scrubbing (writing specific patterns to detect whether a stack slot was ever used) was measured as throughput-neutral (~0.1% on Kemal).
- Static root blacklisting (ignoring certain global segments to reduce false positives) did not hurt RSS but caught some edge cases.

**Implication for iyi:** The same bugs (suspended-register cases, fiber stack bounds) will appear in iyi's collector. Inherit the solutions; do not rediscover them. Use similar stress and fuzz testing to catch them early.

---

## Correctness: Stress, Fuzz, Soak, Invariants

### Stress Testing

- Allocate, write, read, deallocate in a tight loop.
- Vary object sizes, reference graph shapes, collection frequency.
- Run for hours; measure peak memory, pause time, output correctness.
- Environment: `GC_STRESS=1` (trigger collection every N allocations, e.g., 100). Finds bugs that appear only when collection is frequent.

### Fuzzing

- Generate random object types and allocations.
- Allocate, build reference graphs, collect.
- Verify live objects are reachable from roots, dead objects are freed.
- Tool: libFuzzer or similar. iyi's samples are good fuzz inputs.

### Soak Testing

- Web server (Kemal) under synthetic load for 24+ hours.
- Monitor RSS, pause time, response latency.
- Trigger manual collections to verify pause/resume.

### Heap Invariant Checker

- Build flag: `GC_DEBUG_INVARIANTS=1`.
- Checks at collection boundaries:
  - Every object has a valid `type_id`.
  - Every scan offset is within `[0, scan_cap)`.
  - Every marked object is reachable from a root.
  - Free list is consistent.
- Crash on violation; dump heap state.

---

## The Verification Gate

**File:** `bench/dependency_floor.sh` (extended).

**Enforces:**
1. An iyi program compiled with `-Dgc_none` (default, no collection) links only libc (Linux), libSystem (macOS), kernel32 (Windows), wasi (wasm32).
2. An iyi program compiled with `-Dgc_gcry_internal` (iyi's own collector, once Stage 2 is done) links only platform libc plus atomic/concurrency symbols (pthreads on some platforms, Mach primitives on macOS).
3. New symbols must be justified by SPEC.md or Appendix B.
4. Regression detected: CI fails if a commit adds a symbol.

**Behavior:**
- Green: program links only expected symbols.
- Red: new symbol found. Author updates the expected list with SPEC.md justification.

**Example:**
```bash
iyi build samples/hello.iyi -o hello
nm -u hello | awk '{print $1}' | sort > /tmp/actual.txt

# Expected (Stage 4+):
# Linux: write, exit, memset, malloc, realloc
#        + mmap, munmap, signal (STW)
#        + pthread_atfork (fork reinit)
# macOS: + above but from libSystem
# Windows: VirtualAlloc, VirtualFree, SuspendThread, GetThreadContext, ... (kernel32)
# wasm32: wasi_fd_write, wasi_proc_exit (+ libc malloc/realloc for wasm32)

# Compare
diff /tmp/expected.txt /tmp/actual.txt > /dev/null || {
  echo "ERROR: New symbols found"
  comm -13 /tmp/expected.txt /tmp/actual.txt
  exit 1
}
```

---

## Summary: The Stages in Order

1. **Stage 1:** Pointer maps in `.iyimod`, object header design for tri-color marking, write barrier infrastructure.
2. **Stage 2:** mmap-backed allocator, size classes, arenas, platform integration.
3. **Stage 3:** Root discovery mechanisms (stack bounds, globals, fibers), pointer validation.
4. **Stage 4:** STW synchronization (platform-specific signals/Mach/Windows APIs).
   - **Point of no return:** Compiler depends on collection; bdw-gc fallback is gone.
5. **Stage 5:** Tri-color marking (single-threaded STW).
6. **Stage 6:** Sweep, finalizers, weak references.
7. **Stage 7:** Parallel marking (concurrent STW, multiple workers, work stealing, write barriers active).
8. **Stage 8:** Concurrent sweep, finalizer thread (optional; measure if necessary).
9. **Stage 9:** Incremental marking (optional; measure if necessary).
10. **Stage 10:** Windows and wasm32 support.

---

## The One Decision That Most Changes Its Size

**Parallel marking as a built-in design principle (Stage 1), not an add-on (Stage 7).**

The object header's mark word, the tri-color invariant, the write barrier infrastructure, and the work queue are all designed in Stage 1 to support concurrent marking. If parallel marking were an afterthought (added in Stage 7 by redesigning the mark representation), the cost would be a rewrite of Stages 1 to 6. By designing for parallelism from the start, Stage 7 is an implementation detail (adding worker threads), not a redesign. This is the difference between owning a collector and reimplementing gcry's single-threaded shape.

---

## Precise Stack Roots: Measured, and Not Taken

Every thread and fiber stack is scanned conservatively (Stage 3): each
word between a stack's pointer and its top that falls inside a live
chunk keeps that chunk. Two retentions came from that.

* **The loader's words.** A slot of `__iyi_main`'s frame that the
  program never wrote still held dyld's word. On macos-15 it lay inside
  `bench/concurrency_exercise.iyi` step 16e's 64 MB string, and 61 MiB
  were kept in 25 runs of 40.
* **The clock.** An integer the program kept on purpose did the same: a
  clock reading at 0x49f9af3be, live in the top level's frame, kept
  that string in 2 of 720 runs.

A heap per unit (PARALLEL_PLAN layer 4) wants exact roots as well. This
section is the measurement behind not building precise stack roots now
(slice n9/precise, 2026-11-04). The prototype is not in the tree. The
two retentions are, as gate steps that fail on conservative scanning
(see "What is in the tree" below).

### The options

* **(a) Statepoints and stack maps.** LLVM's
  `rewrite-statepoints-for-gc` (RS4GC) turns every call in a function
  marked `gc "<strategy>"` into a `gc.statepoint`. The statepoint lists
  the references live across the call, and code generation records
  where each one is, per call site, in `.llvm_stackmaps`
  (`__LLVM_STACKMAPS,__llvm_stackmaps` on darwin).
  * The C API has `LLVMSetGC` and `LLVMGetGC`.
  * The pass registry `LLVMRunPasses` reads knows
    `rewrite-statepoints-for-gc`, `place-safepoints` and
    `shadow-stack-gc-lowering` by name.
  * A strategy of iyi's own (`GCStrategy`) needs C++, which Windows'
    `LLVM-C.dll` cannot take. The built-in `statepoint-example` strategy
    treats `addrspace(1)` as managed, and it worked from `opt-21` on a
    micro test. It was not tried through iyi's own pass string or the
    static 20.1.2 build. A static link may drop its registration, since
    nothing in the C API references LLVM's built-in GCs. **[not
    measured]**
  * Stack maps were emitted for x86_64-linux, x86_64-windows-msvc,
    aarch64-linux and arm64-macos, with a local `__LLVM_StackMaps`
    table symbol per object.
* **(b) A shadow stack.** One frame per function, holding every pointer
  live across a call, chained from a thread-local head. The experiment
  wrote its own, Linux x86-64 only, rather than use LLVM's
  `shadow-stack-gc-lowering`.
* **(c) Hybrid.** iyi-compiled frames precise, while C and runtime
  frames, signal frames and a stopped thread's registers stay
  conservative. The prototype of (a) already had that shape: the
  prelude's runtime (`__iyi*`, `Iyi*`, prelude.iyi, concurrency.iyi,
  thread.iyi) is left unmarked.

### How it was measured

The prototype was built off the tree, on the IR iyi itself optimises
(`IYI_RELEASE_PARTITIONS=1 iyi build --release --emit llvm-ir`).

* A driver linked against LLVM runs the variant's passes, then `-O3`
  PIC code generation, then the link iyi does. On the M2 Pro, iyi's own
  binary and the driver's `base` timed within about 2% of each other.
* The strategy is `iyi`: statepoints, RS4GC, and `addrspace(1)` as the
  managed space.
* Every non-runtime function is marked, and its heap pointers are moved
  to `addrspace(1)`. Stack, global and inline-asm pointers stay in 0.
* The variants:
  * `base`: no GC lowering.
  * `sp`: pointers only.
  * `spp`: `sp`, plus the allocator's addresses held as integers, made
    roots.
  * `spi`: `spp`, plus every 64-bit integer loaded or extracted. This is
    an upper bound, because it includes ordinary integers.
  * `spreg`: `sp` with `-max-registers-for-gc-values=8`.
  * `shadow`: option (b).
  * `basefp`: frame pointers on.
* The programs:
  * `bench/runtime.py`'s four (arithmetic, array, hash, strings).
  * Trees, objects, JSON and bcrypt.
  * `bench/web_cores.iyi`: its three endpoints served through wrk, 4
    threads and 32 connections, http, by one worker and by a pool of
    four.
  * `samples/iyi/cores.iyi`, std/http and TLS, for size and compile
    time.

Every variant's output matched `base`'s. The web builds answered every
endpoint with the same bytes.

### What LLVM would not do, and what was done instead

1. **Inline-asm calls.** They crash RS4GC in `findBaseDefiningValue`
   (`__iyi_monotonic_ns`'s `syscall`). They are marked
   `gc-leaf-function`.
2. **Two other RS4GC crashes.** An alloca reaching a call crashed it
   (`raise`'s call stack), and so did the `addrspace(257)` loads x86
   uses for `%fs`/`%gs`. Both are avoided by moving only heap pointers
   to `addrspace(1)`.
3. **A call whose return value the target demotes to a hidden pointer
   cannot be a statepoint.** That is more than three leaves on x86-64,
   where `{ i32, [3 x i64] }` gives "Cannot select: store ... undef",
   and more than eight on aarch64, both Linux and darwin. This was
   measured with `llc-21` for each N of `{ i32, [N x i64] }` and
   `[N x i64]`.
   * iyi's unions are exactly that shape. 145 functions and 1,053 calls
     of cores.iyi return one, and 128 and 970 of web_cores.iyi on Linux.
   * The prototype demotes them itself: an out-pointer, and a stack
     slot in the caller loaded after the call. That is neutral on its
     own: cores.iyi's `.text` went from 1,480,558 to 1,479,442 bytes,
     and its code generation from 6.13 to 6.16 s.
4. **`invoke`, iyi's `rescue`.** It needs nothing more once the
   demotion is in. With the 8 of 866 functions in cores.iyi that hold
   one marked too, the build ran with `base`'s output.

### Typing pointers is not precise for iyi

A word-sized integer live across a call in a non-runtime function is
sometimes a reference. The pass counted them:

| program | pointers | i64 from a pointer | i64 loaded or extracted | other i64 | functions |
|---|---:|---:|---:|---:|---:|
| trees | 28 | 5 | 0 | 14 | 6 |
| json | 275 | 28 | 0 | 95 | 31 |
| bcrypt | 43 | 15 | 0 | 27 | 14 |
| cores.iyi | 7,314 | 648 | 886 | 4,948 | 684 |

* "From a pointer" is the inlined allocator, whose `IyiHeap.take`
  answers `UInt64`.
* "Loaded or extracted" includes union payloads, which are
  `[N x i64]`: a payload is a reference or not depending on the tag.
* The stack slots RS4GC does not track hold references too: anything
  `pointerof` reaches, `byval` structs, and the demoted returns' slots.
  These would have to be reported as regions to scan conservatively.
  **[not measured]**

So a sound build needs code generation to type those values (the
allocator's answer as a pointer, and a union's payload by its tag).
`spp` and `spi` bracket what that costs.

### Run time

Ratios against `base`, best of N interleaved runs, all outputs
identical.

**Linux x86_64** (12 vCPU, shared, LLVM 21.1.8, load average 2.6 to 9
over the runs). Two runs of the same binaries differ by 3 to 5% here.

| program | sp, run 2 (best of 11) | sp, run 3 (best of 11) | spp, run 3 | shadow, run 2 |
|---|---:|---:|---:|---:|
| arithmetic | 1.024 | 1.008 | 0.999 | 0.998 |
| array | 1.047 | 0.992 | 0.990 | 1.061 |
| bcrypt | 0.989 | 0.996 | 0.994 | 0.998 |
| hash | 1.030 | 1.005 | 1.013 | 1.029 |
| json | 0.980 | 0.993 | 0.975 | 1.541 |
| objects | 0.962 | 0.975 | 1.014 | 1.296 |
| strings | 1.029 | 1.055 | 1.056 | 0.978 |
| trees | 0.992 | 1.007 | 0.993 | 1.156 |

`basefp` cost arithmetic 1.33 to 1.34x. Statepoints do not need frame
pointers.

**macOS 26.6, Apple M2 Pro, 10 cores (the user's machine)** (LLVM
20.1.2 static, load average 1.2 to 4.4), best of 15:

| program | sp | spp | spreg |
|---|---:|---:|---:|
| arithmetic | 1.000 | 1.001 | 1.000 |
| array | 0.965 | 0.951 | 0.969 |
| bcrypt | 1.001 | 1.000 | 1.002 |
| hash | 0.988 | 0.998 | 0.992 |
| json | **1.047** | **1.080** | **1.068** |
| objects | 1.001 | 0.994 | 1.043 |
| strings | 1.009 | 0.997 | 0.988 |
| trees | 0.963 | 0.965 | 0.975 |

JSON's `sp` was also 1.050 (best of 15) and 1.047 (best of 21) in two
earlier runs on the same machine.

**web_cores**, requests a second, best of 3 interleaved:

| server, endpoint | Linux base | sp | spi | M2 Pro base | sp | spi | spreg |
|---|---:|---:|---:|---:|---:|---:|---:|
| 1 worker, login | 27 | 0.999 | 0.995 | 20 | 0.994 | 1.000 | 0.999 |
| 1 worker, check_version | 54,160 | 0.950 | 0.938 | 76,836 | 0.981 | 0.978 | 0.971 |
| 1 worker, order | 35,732 | 0.930 | 0.969 | 61,516 | 0.969 | 0.968 | 0.950 |
| 4 workers, login | 104 | 0.991 | 0.987 | 75 | 0.999 | 0.994 | 1.003 |
| 4 workers, check_version | 212,118 | 0.967 | 0.950 | 128,318 | 0.993 | 0.995 | 0.997 |
| 4 workers, order | 143,523 | 1.008 | 0.960 | 123,236 | 1.003 | 1.006 | 1.000 |

### Code size

`.text` bytes, and the stack map beside it:

| program, machine | base | sp | spp | spi | stack map (sp) |
|---|---:|---:|---:|---:|---:|
| json, Linux | 202,814 | 208,830 (+3.0%) | 209,918 | 209,918 | 80,896 |
| json, M2 Pro | 175,012 | 179,636 (+2.6%) | | | 122,080 |
| the other seven, Linux | 139,806 to 160,270 | +0.5 to +0.7% | | | 6,112 to 11,960 |
| web_cores, Linux | 1,418,270 | 1,635,728 (+15.3%) | 1,669,408 (+17.7%) | 1,691,040 (+19.2%) | 2,158,056 |
| web_cores, M2 Pro | 1,338,444 | 1,432,884 (+7.1%) | 1,448,720 (+8.2%) | 1,453,596 (+8.6%) | 2,602,816 |
| cores.iyi, Linux | 1,480,558 | 1,792,598 (+21.1%) | 1,835,222 (+24.0%) | 1,871,826 (+26.4%) | 2,664,360 |

* The small programs are mostly runtime, which is unmarked. A program
  made of std/http and TLS is not.
* In those programs the stack map is 1.3 to 1.8 times the new code, and
  `.text` and map together come to 2.7 to 3.0 times the old `.text`.
* `spreg` grew web_cores' `.text` by 30.9% on Linux and 18.9% on the
  M2 Pro: more registers are saved around calls.

### Compile time

**Linux, rewrite plus code generation.** These are four interleaved
pairs on the one-module IR.

* cores.iyi:
  * `base` took 6.13, 7.14, 6.99 and 6.58 s.
  * `sp` took 8.06, 8.74, 9.20 and 9.01 s.
  * That is +22 to +37%, with peak memory going from 189 to 273 MB.
  * RS4GC itself took 0.28 to 0.35 s.
* web_cores.iyi:
  * `base` took 5.94, 6.33, 6.10 and 6.10 s.
  * `sp` took 7.55, 7.78, 8.16 and 7.79 s.
  * That is +23 to +34%, with peak memory going from 193 to 246 MB.
* On the small programs RS4GC took 2 to 19 ms.

**The M2 Pro.** web_cores' code generation went from 6.64 s to
7.88 s (+19%) for `sp`, and to 8.07 s (+22%) and 8.20 s (+24%) for
`spp` and `spi`. Peak memory went from 394 to 581 MB.

**Against a whole build.** The figures are for cores.iyi with this
branch's compiler, a non-release build, on Linux.

* `--no-codegen` took 2.44 s.
* One module took 24.8 s wall, of which LLVM (`bc+obj`) was 22.6 s. The
  1.6 to 2.4 s that `sp` adds is +6 to +10% of that.
* The default partitioned build took 7.84 s wall, with `bc+obj` at
  5.88 s wall and 40.6 s of CPU. It was not run through the prototype.
  **[INFERENCE]** If code generation is the same share of the LLVM work
  there as in one module (6.6 to 7.1 of 22.6 s), +28% of it adds about
  3.4 s of CPU to 40.6 s, so about +8%.

### Stops, preemption, fibers, partitions and toolchains

**A stack map is valid only at a statepoint, which is a call.**

* A collecting thread is always at one: its own frames are calls into
  `GC.collect`, and allocation stops inside `IyiHeap.take`.
* A thread stopped by signal (Linux, darwin) or `SuspendThread`
  (Windows, `IyiThread.capture_thread_registers`) is stopped at any pc.
* There are two ways to handle such a thread:
  * Roll it forward to its next safepoint: the handler only marks it,
    and it parks at its next poll. The back-edge checks of
    `preempt_checks.cr` are such polls, and so is every call. A thread
    in a long C call has every iyi frame of it at a call already.
  * Option (c): scan its top frame and registers conservatively, and
    every frame under them precisely.
* (c) keeps a conservative window one frame deep per stopped thread.
  Both recorded retentions were on the collecting thread's own stack,
  so (c) would still have fixed both.
* Walking frames without frame pointers needs each function's stack
  size, which the map records, and an unwinder (`.eh_frame`) for the
  runtime and C frames between iyi frames.

**Preemption checks.** `PreemptChecks.run` inserts the back-edge checks
after optimisation (compiler.cr). RS4GC has to run after it, so that
the slow path's `__iyi_preempt` call becomes a statepoint. Its spills
are then on the slow path only.

**Fibers.** A parked fiber's `saved_sp` is inside the runtime's switch,
which is a call. Every iyi frame above it is at a statepoint, so its
stack is precise apart from the runtime's own frames.

**Partitions.** Each partition's object has its own local
`__LLVM_StackMaps`, and the linker concatenates the sections.

* ELF gives `__start_`/`__stop_` symbols only to sections named as C
  identifiers (GNU ld's documented rule; `.llvm_stackmaps` starts with
  a dot), so a runtime cannot find the tables that way. **[not
  measured]**
* Each partition would need to register its table, or the section
  would need renaming after code generation.
* On Linux PIE the section carries `R_X86_64_64` relocations in a
  read-only section. `ld` warned "relocation in read-only section" and
  made the binary `DT_TEXTREL`. The tables would have to move to a
  RELRO section.

**LLVM on CI** (20.1.2 static on macOS, 21 on Linux, 23 on Windows).

* RS4GC and statepoint lowering behaved the same on 20.1.2 (the M2 Pro)
  and 21.1.8 (Linux), apart from the demotion limits above.
* LLVM 23, which Windows builds with, was not tried. Neither was a
  strategy chosen through the C API alone, which is all Windows'
  `LLVM-C.dll` exports.

### Decision: not now

The bar was at most 3% run time and 10% compile time.

* **Run time fails the bar even unsound.**
  * JSON runs 1.047 to 1.050x on the M2 Pro with pointers alone, in
    three runs. It runs 1.080x once the allocator's integer addresses
    are roots (`spp`), which a sound build needs at least.
  * web_cores' light endpoints lose 2 to 3% on one worker on the M2
    Pro, and up to 7% on Linux (one row of four gained 0.8%), where the
    noise is about the same size.
  * The shadow stack (b) is far worse: JSON 1.52 to 1.54x, objects
    1.30 to 1.33x, trees 1.16 to 1.24x.
* **Code size fails, though the brief set no bar for it.** Real
  programs' code grows 7 to 26%, and their stack maps are larger than
  their code: code and map come to 2.7 to 3.0 times the old code.
* **Compile time is at the bar.** It is +6 to +10% of a one-module
  build measured, and about +8% partitioned (estimated), with LLVM's
  code generation itself +19 to +37%.
* **The prototype is not sound yet.** Making it sound means typed
  integers and union payloads in code generation, conservative scanning
  of the untracked slots, a frame walker with an unwinder, a stop that
  reaches a safepoint, and table registration for partitions. Every one
  of those adds cost to numbers that are already over the bar.

So the collector stays conservative. The retentions it causes are
handled one at a time, as both measured ones already are.

### What would change the answer

* **A need for exact roots that a targeted fix cannot meet.** That
  means a heap per unit (layer 4) whose ownership checks must not see
  false references, or a moving collector. A moving collector is what
  statepoints' relocation is for. A non-moving one pays for the spills
  and uses none of the relocation.
* **Cheaper statepoints.** Lowering that keeps references in
  callee-saved registers without the extra saves would help, as would
  LLVM's demotion limit being lifted. `spreg` did not help: JSON ran
  1.068x and the code grew more.
* **Compressed tables.** The stack maps converted at link time to a
  table of iyi's own would cut the size cost. LLVM's version 3 format
  takes 12 bytes or more per live value per call site. **[not
  measured]**
* **Frontend typing.** With references typed in iyi's own code
  generation instead of inferred after optimisation, `spp`'s cost on
  JSON could be measured again on equal terms. If it comes out under
  3%, the run-time objection goes.
* **Partial precision instead of exact roots.** A per-call-site map of
  dead stack slots could answer the retention cases without exact
  roots: the collector would skip the slots instead of reading their
  roots. **[not measured]**

### What is in the tree

`bench/root_exercise.sh`'s step "a word that only looks like a pointer
keeps 64 MB, and each fix takes it back" has two cases, each built and
run with and without its fix.

* **The loader's words.** A frame laid over one that left a word into a
  dropped 64 MB string, in a slot it never writes. The fix is
  `__iyi_enter`'s: zero the stack under a frame before it is used.
* **The clock.** An integer into the string, live in the top level's
  frame across the collection. The fix is a `def` of its own.

Each fix must free the string. Each case without its fix must keep it:
64,050,705 bytes against 50,696 to 50,712, 5 runs of 5 on Linux x86_64
and on macOS 26.6, Apple M2 Pro, 10 cores (the user's machine). Keeping
it is conservative scanning failing the case. If precise roots are ever
built, that assertion becomes the check.
