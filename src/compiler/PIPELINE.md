# The typed pipeline: status and refusal table

The typed pipeline takes one program from source to a native executable through the typed analysis
and the typed lowering, with no LLVM and no host tool. It is `Compiler#compile` in `compiler/compiler.iyi`
and the program assembly in `compiler/lower/program.iyi`, reached from `iyi-compile-native <program.iyi>
-o <exe> [--prelude] [--probe-phase] [--keep-going] [--emit ir] [-O0|-O3|--release]`. It is the only pipeline: the
integrator flipped the default to it and retired the codegen pipeline (`compiler/codegen/codegen.iyi`) on 2026-12-04.
`--pipeline typed` is still accepted and names it; any other pipeline is refused by name.

Phases, in order: `parse`, `declarations`, `bodies`, `lower`, `verify`, `opt`, `native`, `link`. With
`--probe-phase` each phase prints `[phase] X: start`, then `[phase] X: pass` when it passes. A refusal
prints `X: fail: <message>` and `reached: <last pass>` and writes no output.

The `opt` phase runs the optimizer tier the build names (`tier_passes` in `compiler/ir/opt/pipeline.iyi`), then
verifies the module again. `--release` and `-O3` name the release tier, and `--release` also sets the `release`
compile-time flag, as the hosted compiler's does and as `-O3` alone does not. With no `-O` flag the default tier
runs, and `-O0` runs no pass. The default tier's passes read one function each and nothing beside it, so they have no
phase either: a thread of the native phase verifies a function, runs them on a copy of it and makes the code of that, and a
function whose code the last build left is not optimized again (`native/driver.iyi`, `NativeStream`). Only `--emit ir`,
`IYI_VERIFY_PASSES=1` and `IYI_TIME_PASSES=1` run the default tier as an `opt` phase, with the same code from it. A build
for wasm32 without a flag runs no pass, and neither does one with `--debug` alone: each variable stays where a debugger
reads it.

The release tier is in two parts. Its head, up to the passes after escape analysis (`release_head`), reads other functions
and runs on the module in the `opt` phase. Its tail (`release_tail`) reads one function and `TailFacts`, what it needs of the
module read once behind the head, and a thread of the native phase runs it on a copy of the function where it makes the
code. A function no code reaches any more is left out of the object, as the tier's last `deadfn` leaves it out. `--emit ir`,
`IYI_VERIFY_PASSES=1`, `IYI_TIME_PASSES=1`, `--debug` and wasm32 run the whole tier as the `opt` phase, the tail a function
at a time.
`-O1`, `-O2`, `-Os` and `-Oz` are refused by name, and so are `--release` and `-O3` on an IR input, which runs no
pass. The command (`iyi build`) takes `--release`, `-O 3` and `-O 0` the same
way. `IYI_VERIFY_PASSES=1` also verifies each function a pass changed, after that pass; the module is verified after
the tier either way. `IYI_TIME_PASSES=1` prints each pass's time. `bench/native_opt_pipeline_exercise.sh` holds all
of this.

The verifier and the native phase take the functions of a module on several threads (`compiler/foundation/parallel`):
one for each 20,000 and each 4,000 IR instructions, eight at the most, so a small module stays on the compile's own
thread. A function's MIR, registers and bytes are made from the module, the symbol table and the target, which no thread
writes, and what a thread remembers of a type's layout is its own (`DataLayout#fresh`). The compile's own thread then
places the functions in the module's order and gives the jump tables their symbols, so the object is the same bytes at
any number of threads, and a refusal is the first in that order. `IYI_COMPILER_THREADS` names the number, 1 for none
but its own. `bench/native_parallel_exercise.sh` holds this.

The files are parsed on several threads too (`compiler/parse_ahead`), before the loader reads them: the files the program
names are guessed from the lines that import and require, a long one is parsed in pieces of 16 KB and more, and the loader
takes the tree of a file it reaches when text, name and package are the ones it was parsed with. It parses the file itself
otherwise, and every refusal is the loader's own. A type of more than 64 KB is a piece with gaps, and the runs of its members
that belong there are pieces too. What an inline macro of the top level writes is parsed the same way from 32 KB on: the
prelude's heap is one such text. `bench/selfhost_parse_ahead_exercise.sh` compares the trees with whole parses.

A build that runs no optimizer pass and writes no IR, and whose heap is under 768 MiB when its program is typed
(`CollectorGrowth::STREAM_HEAP`), does not wait for the lowering to end: the lowering, which stays on
one thread and in its order, hands each function to the threads once nothing more is written in it (`hand_over` in
`compiler/lower/preempt.iyi`), and they verify and compile it (`NativeStream` in `compiler/native/driver.iyi`). A
thread reads no table that grows meanwhile: it numbers the symbols it meets itself and makes the types it needs in a
table of its own. A function whose code depends on what the lowering may still do (it takes the address of a symbol the
module has only declared, or gets a check when its call cycle is known) is compiled when the module is whole. The `verify`
and `native` phases then only gather. `bench/native_stream_exercise.sh` holds the output to the one thread's.

The command keeps the machine code of a program's functions in the cache directory from one build to the next
(`compiler/native/code_cache.iyi`): a file `code-…` for each program, target and kind of build, which `build`, `run` and
`test` share. A function is looked up by a digest of its final IR, of what the selector asks of the functions and globals it
names, of the target and of the compiler, and one that is there is neither verified nor compiled. The program is still
lowered whole, so a layout, a type id or an inlined body that another file changed is in the digest; a symbol and a source
line are not, and are taken from the build at hand, so code whose lines moved is kept. A file that is damaged, of another
compiler or not there is as good as an empty one. The files take 256 MiB at the most, and the least lately used go first.
`iyi build --stats` says how many functions were reused, and `IYI_DISABLE_CODE_CACHE=1` builds without them. An optimizing
build looks its functions up after the passes, but the release tier's before its tail, which a function found does not run.
A function whose tail made a float constant of the module is compiled each build. `bench/native_code_cache_exercise.sh` holds the digest and the file, and
`bench/code_cache_edits.py` compares builds of a program edited at random with builds that start from nothing.

What the up-to-date check goes by (`compiler/command/build_inputs.iyi`) is each file's bytes, and for a file of the program's
own that nothing but the parser read, its code: the lexer notes where the comments begin, the record holds their lines and
columns and a digest of the code without their words (`SourceCode`), and a file with other words there, or with other
comments and blank lines after its last line of code, is the same program.
The environment counts but for what a shell or a terminal says of itself (`SESSION`), unless a macro asked for it.
`iyi run` keeps its program in the cache under the same rules (`ran-…`, one for each directory and command line without the
program's own arguments). `bench/up_to_date_typed.sh` holds the check, and `bench/selfhost_parse_ahead_exercise.sh` that no tree depends on a comment.

`--keep-going` (probe only) switches the body typer to total mode before the bodies phase: a construct it
cannot type is recorded on its node with its reason, and typing goes on. After the bodies phase the tool prints
the refusal table below: the body refusals, then the lowering column, one `table:` line per row. Lowering of the
whole program still stops at its first refusal; the lowering column lowers each reached def alone.

The integration merge changes the hello root-driven floor from 810 reached, 737 typed clean, and 328 lowered clean
to 814, 742, and 243. The lowering count falls because a probe now counts as clean only when its own body finishes
and its function verifies. This one floor reduction is authorized for the integration merge. These are not census counts.

## Host-specific paths and probes

The Windows loader splits search paths on semicolons and converts backslashes
to slashes before expanding `$ORIGIN` or resolving imports. Separator conversion
uses the iyi string builder and preserves other bytes, including UTF-8.
POSIX loading preserves literal backslashes.

The argument-arm, abstract-requirement, procedure-scope, program-owner and
recursion-target probes require fixture and search-path arguments.
`selfhost_arg_arms_exercise.sh` and the six parts of the body-typing gate,
`selfhost_bodies_1a_exercise.sh`, `selfhost_bodies_1b_exercise.sh`, `selfhost_bodies_2_exercise.sh`, `selfhost_bodies_3a_exercise.sh`, `selfhost_bodies_3b_exercise.sh` and `selfhost_bodies_4_exercise.sh`, supply those
arguments and check their semantic results on each selected native host.
The no-argument Windows runtime sweep leaves these probes to those gates.

On macOS the native compiler honors `MACOSX_DEPLOYMENT_TARGET` first, otherwise
caps an explicit `SDKROOT` version at the OS product version, and uses the OS
version when `SDKROOT` is unset because its native linker has no clang SDK link
target.

## Strict bootstrap checks

At `33f36d5da2` on macOS arm64, hosted `bin/iyi` builds the real
`src/compiler/stage1.iyi` command entry. Stage1 builds stage2 from that same
source, then stage2 builds stage3 with the same source and options. Stage2 and
stage3 are byte-identical, with SHA-256
`bd9afaae218eca641d78900411ef369864bb37e9d08289051babb2d60eefd7e5`.
Both self-built binaries have valid signatures and link only `libSystem.B.dylib`.

The self-built stage2 runs `samples/iyi/hello.iyi` with all six expected output
lines, empty stderr and exit 0. Stage1 builds the standalone parser, which
accepts hello and rejects incomplete syntax with exit 1. The hosted compiler
remains the default. A self-bootstrap on other hosts remains unproven.

At `16b2671a3`, LLVM-named C bindings lower through the typed intrinsic registry
rather than being imported as C symbols. Numeric, tuple-narrowing and intrinsic
fixtures compile through the stage1 command and match hosted output and exit
status. Unsupported intrinsic bindings fail during lowering and produce no
executable.

At `33f36d5da2`, the while-next fixture matches all five hosted functions and
the block-next/break fixture matches all six, including module-level IR.
Their native executables exit 30 and 57 with hosted-identical stdout and stderr.
Literal expansions retain their trees across flow retyping, keeping generated
temporaries stable; recursive retyping clears those trees' speculative bindings.

The pointer-forwarding and inline-annotation fixtures match hosted IR and return
42. The external-global access fixture matches hosted IR and returns 7. At
`1aabe425d`, all eight functions of the loop-carried-narrowing fixture and its
module-level IR match the hosted output.

At `7eb3c7c30`, both yielded-block generic fixtures compile with the real prelude
through linking and exit 0. Both failed on an unbound `U` in the preceding stage1.
At `d08d64739`, the generic-instance checks accept nullable unions and reject
incompatible members, and the IR builder passes 16 exact constant-fold checks
and 20 retained-instruction checks. The keyword-predicate fixture matches all
three hosted functions and its module-level IR.

At `c0f74685f`, the superclass fixture matches all 11 hosted functions and its
module-level IR, and its native executable exits 42 like hosted. Missing parent
methods and unsupported default forwarding remain named refusals. The exported
fun-definition fixture also matches all five functions and its module-level IR.
At `4e5e4b20a`, nil-left alternatives pass strict typing, match all five hosted
functions and exit 15. Parser compilation passes both the `super` call and
`string_pool || StringPool.new`, then stops with
`undefined method 'ident_start?' for Compiler::Syntax::Lexer.class`.

At the same revision, read-observed Nil storage fixes the three IR differences in
`lower_expansion_temps`, `lower_named_tuple` and `lower_tuple_literal`. The new
branch/loop/root and writer-block-read fixtures match hosted IR and exit 25 and 6.
Block-family pointer joins match all seven functions of `lower_union_consumers`
and all four of `lower_union_block_jumps`, including module-level IR. Their native
outputs are `ABCDEFG` and `HI`, both with status 0. All eight fixtures compile
through the source pipeline; real-prelude hello still runs equal to hosted and
the hosted-built stage1 links only libSystem.

At `de1d9ab55`, inherited methods resolve names in their defining scope, and
lowering reads each constant binding recorded by the analysis. The lexical-name
and shadowed-constant fixtures match all seven and nine hosted functions,
respectively, and both exit 7. The module-order fixture matches all five functions
and exits 6. All three also match module-level IR.

Top-level statements use their file's imports, and import-scope metadata emits
no instructions. The two-unit inherited-name program compiles through linking
and exits 7, equal to hosted. All 11 single-file regressions run equal to hosted;
real-prelude hello still exits 0 with identical output, and stage1 links only
libSystem. At that revision, the strict parser stopped in bodies at `expected type, got B`.
A real-prelude character-range probe reproduces that refusal at `72d1eac67`,
while the hosted build exits 7.

The omitted-fun-return, inline-macro-expansion and nested-body-scope regressions
compile, link and run natively. Their results match hosted execution: status 0,
`ABCDE\n` with status 0, and status 7 respectively. Each failed in the preceding
stage1. At `0e2157406`, stage1's only linked dylib is `libSystem.B.dylib`.

At `10df29874`, the union-consumer regression prints `ABCDEFG` with status 0,
and the program-allocator selection regression exits 3; both match hosted execution.
The declaration initializer is evaluated in value mode rather than storing an
undefined Nil value. At `04f93ac04`, all 14 normal-path defer fixtures match hosted
IR and execution, including a union result preserved across cleanup. The gate
rejects replacing the union's pointer phi with an aggregate phi.

At `90dc7e8cc`, an empty method evaluates both unused argument expressions in order
(`AB`, status 3). Class and struct constructors with empty two-argument initializers
each exit 7. All three results match hosted execution.

The census table below is an earlier diagnostic snapshot, separate from these
strict whole-program checks.


## What the table counts

- `defs-reached`: distinct instantiations the body typer started. The label is the receiver, the name and
  the argument types. A call clones the def, and the clone's node id is new every time; counting those ids
  counted one instantiation once per call site. The same instantiation reached again does not add a count.
- `defs-typed-clean`: those instantiations whose every clone has no refusal node under it.
- `root-refusals`: refusals on top-level code, outside any def.
- `refusal-sites`: distinct (node, reason) pairs. A node refused once per instantiation counts once.
- One row per refusal reason, largest count first: its count, the slice that owns it (`owner`, from
  `typed_owner` in `lower/program.iyi`), the reason's first line, and one example with its file and line
  and the def that holds it. `owner=unassigned` means no rule names the reason yet and the rule belongs in
  `typed_owner`.
 
Lowering per instantiation runs `lower_def_probe` (lower/lower.iyi) on each reached clone, alone, into one
 module. Its refusals are ranked as the body rows are, with the lowering's owner. An instantiation is lowered
 clean when every probe of that label succeeds. `defs-lowered-clean` counts those labels, not clones and not
 the lines of `.names`. `defs-probed` counts the labels the lowering probes: the reached instantiations less
 Primitive-bodied defs (lowered at the call, hosted codegen/primitives.cr) and yielding defs with no captured
 block (inlined at the call, hosted codegen/call.cr), for which hosted emits no function. The lowering ratio is
 `defs-lowered-clean` / `defs-probed`, not / `defs-reached`. A lowering refusal names its def, not a node,
 since the lowering carries no location yet. `.names` lists each clean function name once (`names.uniq` at the
 write). It used to repeat a name once per clean instance; the coverage comparison is on the set of names
 either way.

## Gate

`bench/lib/selfhost_pipeline.sh` runs the tool with `--keep-going` on the three prelude roots and the
compiler's own tools, regenerates the block below (`SELFHOST_PIPELINE_RAISE=1`), fails when it is stale, and
holds `defs-reached`, `defs-typed-clean`, `defs-lowered-clean` and `defs-probed` per root against `bench/selfhost_pipeline_table.floor`.
All four may only rise, and the gate fails when one falls below its floor or when more defs are lowered clean than probed. The variation the earlier floors allowed for (identical builds gave reached 5218/5219/5218) came from the typer's node keys and is gone: `NodeMap` holds the nodes it is keyed by (integration `5e633ea4d`), and three runs of one build give byte-identical output. The phase floor is `bench/selfhost_pipeline.floor`.

The floor on 6fc731844 counts distinct instantiations, not clones. The rows it replaced (hello 601 375 194, parse 913 505 272, compile_native 2905 1839 1492) counted one instantiation once per call site. They are not a higher value of this measure. Of 62 labels a bodies merge no longer reaches under the lane's receiver, 50 moved off a bogus metaclass receiver (`Array(Some.class)#meth` and the same shape on `Pointer`). That move is a correction, not a loss, and it is not a reason to read the old number as ahead. 12 name and argument pairs are absent entirely; that remainder is a bodies regression (a splat restriction refused before the autocast retry), not a floor.

Merging inline macros a0a16fc2b drops 11 compile_native reached labels. They are not hosted functions (hosted-filtered reached stayed 348, 0 labels unmapped). The 11 are Array or Pointer of a metaclass (`Module.class`, `ObjectFile.class`) plus `Array(Int32)#count`. Hosted has 0 of those names and 12 methods on `Array(Compiler::Ir::Module::Module)`, the instance type. That drop is a correction. `Array(Compiler::Ir::Module::Module)#<<`, `#empty?`, and `#first` were already unreached before the merge.

Retiring the codegen pipeline lowers the compile_native row from 41770 reached (37799 lowered) to 37708 (33846), measured the same on Linux and darwin. The tool no longer holds the code: 4,399 labels left and 337 came. 4,144 of those that left name a deleted type (`Compiler::Codegen::*`, `LlvmBackend`, `BuildRequest`). The other 255 were reached only through the deleted codegen branch of `Compiler#compile`: its `TopLevelVisitor` per class, its `MainVisitor` task, `Normalizer.new`, `register_primitive_operators` into `SemanticProgram#add_def`, and `NativeBackend#build` into `link_native_program`. Some were instances only that code made, or signatures the retirement changed (`CompilerConfig`, `Compiler#initialize`). Of the 337 that came, 329 are the rescue/ensure refuser under its new module `Compiler::ExceptionHandlers`. The rest are the new signatures and `MainVisitor#unbound_in`/`#unbound_type_parameter?`.

## Headline: coverage against the hosted compiler

The number that says how far stage 1 is: which functions the hosted compiler emits for a root, and how many of them the
port lowers clean under the same name. The hosted list is the `define` names of `./bin/iyi build --no-debug --emit llvm-ir
-o <dir>/hosted <root>`. The port's list is `<output>.names`, written by the tool under `--keep-going` (one line per
distinct clean function name). `bench/pipeline_coverage.py <hosted.ll> <output>.names <root>` prints the line and the first missing names.

As measured on 2026-11-13 on `selfhost/s3-pipeline-wip` at 225a3f07d (the declarations trunk `d7ff41054` merged onto 61ffc5278; Class is a ClassType metaclass, builtin type ids in hosted order). The hosted IR is built by this checkout's `bin/iyi` from the same source. The port's names are as the call lowering names them: a class method by its class, `*Point::new`, as `call.iyi` passes `class_owner`. An instance-variable getter is not listed, since a call reads it in place (call.iyi 207).

- `hello`: hosted 698 functions; 73 match the port's clean list; 625 missing; 21 extra. (72 of 698 on 61ffc5278.)
- `compile_native` (as root): hosted 11,811 functions; 101 match; 11,710 missing; 43 extra. (100 of 11,772 on 61ffc5278. The hosted total moves with the compiler's own sources.)

The 625 missing names on hello, by the frontier: 378 not reached by the port; 58 `^Generic(T)` names (lowering core, `mangled_name`); 39 lowering-core refusals; 34 calls; 28 runtime shims; 24 bodies; 20 unassigned (no rule in `typed_owner`); 19 reached and lowered under another name; 13 declarations; 8 closures; 2 entry; 2 constant initialisers. On `compile_native`: 6,519 not reached; 4,869 `^Generic(T)`; 55 lowering core; 46 calls; 43 bodies; 38 closures; 36 shims; 35 unassigned; 32 lowered under another name; 20 constants; 15 declarations; 2 entry.

A class method the probe lowered can still be counted not-reached. `lower_def_probe` (lower.iyi) calls `target_def_fun` with the metaclass as `self_type` and no `class_owner`, so the function is emitted `*Owner.class#meth`. The table and the call lowering name it `*Owner::meth` (program.iyi, call.iyi `class_owner`). The lookup misses, and the clean function is left out of `.names`. The fix is in `lower_def_probe`, which lowering core owns.

The comparison is on exact `define` names. What is still counted as missing or extra and is not work:

- Generic instances. The hosted compiler names a method of a generic class with its owner's type parameters
  (`*Array(IyiSchedulerState)^Array(T)#grow:Nil`, 66 such defines in hello). The port's names carry no `^Generic(T)`
  segment at all (0 names with `^`). `mangled_name` (lower/fun.iyi, lowering core's) must add it. Until it does, every
  generic-class method is missing here.
- Extras that are over-reach, not naming. The body typer types and the lowering lowers defs the hosted compiler never
  reaches (`*Array(Int32)#each` is extra on hello; hosted hello has no `Array(Int32)`). Those are the typer's and are a
  real signal that the port lowers more than the program calls.
- Top-level prelude defs: the hosted compiler prefixes the file path (`*/abs/prelude.iyi::__iyi_say`); the script drops
  that file part on the hosted side so both sides compare on the def.

The gate does not check this line (the hosted build and the probe are too slow to run every gate); it is measured by hand
and recorded here.

The table below counts instances per call site (the typer had no instance cache on this head). Its reach counts are not
a measure of progress and are not a floor to chase; the coverage line above is.

## Owners and known exceptions

Program assembly (lower/program.iyi, this slice): the top-level code is named by the prelude (lower.iyi
`main_function_name`, as the hosted `abi_prefix` does): `__crystal_main` for a prelude-free program, `__iyi_main` with the
iyi prelude. The C `main` is emitted only when the root has no `fun main` of its own (fixture lower_fun_main). The
prelude-free name is checked by the gate. The prelude name is not: the prelude does not reach IR in the typed pipeline
yet (strict mode raises at main_visitor.iyi:214 on the prelude's macro control, concurrency.iyi:1557), so no fixture
can show it.

- Proc literals (`~procProc`, `~proc2Proc`, `~proc3Proc`): owner agent://S2a9Core (lowering core, closures).
- Runtime shims `__iyi_*`, `memcpy`, `memmove`, `memset`, `bzero`: owner agent://S2a9Core (landed on s2a-core as d6b6bdbb9).
- `~NAME:const_init` and the `STDOUT`/`STDERR` constants: owner agent://S2e6Globals. The port emits no `~STDOUT:const_init`
  or `~STDERR:const_init`, so a read of `STDOUT` refuses.
- Exception: a `@[ThreadLocal]` class variable (`IyiScheduler.class#state`) is lowered as a plain global, silently, on
  s2e-globals b2ef4c5b0. It is not counted as lowered clean until agent://S2e6Globals refuses or lowers it. Until then it
  is an exception here.
- Instance-variable getters (a def whose body is one instance variable) are read at the call (call.iyi 207, hosted
  call.cr 614) and are not listed as functions in the names. Their lowering still counts as clean.

## Known differences from the hosted compiler

Hosted is wrong in these programs and the port is right, so the gates hold the port to the written answer, not to hosted's:

- `pointerof(@@x)`: hosted runs the variable's initializer again at each `pointerof` and loses what the program wrote there. The
  port points at the value it has (fixture compile_class_var_pointer).
- `x.is_a?(M)`, M a module: hosted answers false for an instance of a generic class that is first made after the method
  holding the test was typed, or runs into undefined behaviour. The port answers true (fixture compile_late_narrowing).
- `def f(x : Reference) : Int32`: hosted refuses a def with a declared return type that takes a `Reference`, called or not
  ("can't use Reference as the type of a variable yet"), and accepts the same def without the return type. The port accepts both.

- A proc called with a Bool or an integer narrower than 32 bits: the port says in the call how the number is extended
  (`zeroext`, `signext`; not integers on Windows), since the proc may hold a C function, and one clang compiled reads all 32 bits. Hosted leaves it
  out, and such a function reads -7 as 65529. One call serves a def's proc and a C function's, so the lowering gates drop the
  attribute from a call through a proc before they compare (bench/lib/lower_gate.iyi without_proc_extension);
  bench/native_c_abi_exercise.sh checks it.

In these the port is wrong:

- A class nobody makes whose `initialize` takes an `Array(Int32, Int32)` is accepted; hosted refuses the second argument.
- The body of a loop whose condition can never hold (`while t.is_a?(C)`, where no value of t is a C) is not checked: an
  undefined method called there is refused by hosted and built by the port. The body never runs.

## Table

<!-- table:begin: generated by bench/lib/selfhost_pipeline.sh; do not edit by hand -->
```text
table: hello defs-reached=1024 defs-typed-clean=1024 root-refusals=0 refusal-sites=0
table: hello defs-lowered-clean=832 defs-probed=832 lowering-refusal-sites=0
table: parse defs-reached=8746 defs-typed-clean=8746 root-refusals=0 refusal-sites=0
table: parse defs-lowered-clean=7611 defs-probed=7611 lowering-refusal-sites=0
table: compile_native defs-reached=71850 defs-typed-clean=71850 root-refusals=0 refusal-sites=0
table: compile_native defs-lowered-clean=63112 defs-probed=63112 lowering-refusal-sites=0
```
<!-- table:end -->
