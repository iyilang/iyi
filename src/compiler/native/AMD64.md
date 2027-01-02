# The x86_64 targets of the native backend: Linux and Windows

What `compiler/native/amd64/` does, and what it refuses. The shared passes
(regalloc, the frame, mir_clean, the MIR dump, the driver) are the aarch64
backend's; they reach a target through `target.iyi` and `targets.iyi`. The
sections below describe x86_64 Linux; "Win64" near the end says what differs
for x86_64 Windows, which shares the selector, the allocator and the encoder.

## The seam

| The shared pass asks | It reads |
|---|---|
| an opcode's role, a new instruction of a role, an operand rule | `target.iyi`'s hooks, which dispatch on `MFunction#isa` (`isa_aarch64` 0, `isa_amd64` 1) |
| the registers to allocate, to spill through, to save | `MFunction#regs`, a `RegFile` (`mir.iyi`) built by the `TargetDesc` and set by the selector |
| a register's name | `register_name(isa, reg)` |
| the description, the selector, the encoder | `targets.iyi`: `target_desc`, `select_mir`, `encode_mir` |

`target_desc` gives a module whose triple names x86_64 Linux the System V
description (`amd64/abi.iyi`), one that names x86_64 Windows with the MSVC
environment the Win64 description, and one that names aarch64 darwin or Linux
aarch64's. Any other triple is refused by name (`no native target for
wasm32-wasi`): nothing falls back to another target's code.

## The MIR opcodes (`amd64/opcodes.iyi`, `XOp`)

Integers are canonical in a 64-bit register, as on aarch64: a value under
64 bits is sign-extended from its width, and i1 is 0 or 1. So every integer
operation is 64-bit, and the result of one that can leave the width is
normalised (`Movsx`, or `AndImm 1` for i1).

| Group | Opcodes |
|---|---|
| copies and constants | `Mov` `MovF` `MovToF` `MovFromF` `MovImm` |
| addresses | `Lea` `LeaFrame` `LeaOutgoing` `LeaSym` `LoadGot` `LoadTp` `LeaTpOff` `LoadGotTpOff` |
| memory | `Load` `Store` `LoadFrame` `StoreFrame` `StoreOutgoing` |
| frame | `PushFp` `MovFp` `SpAdjust` `ProbeSp` `SpStore` `SpLoad` `PopFp` |
| tied integer | `Add` `Sub` `And` `Or` `Xor` `Imul` `Adc` `Sbb`, the `Imm` forms, `Shl` `Shr` `Sar` and their `Imm` forms, `Shld` `Shrd`, `Neg` `Not` |
| fixed-register | `Cqo` `Idiv` `Div` `Mul1` |
| widths | `Movsx` `Movzx` |
| flags | `Cmp` `CmpImm` `Test` `Ucomi`, read by `Setcc` `Cmov` `Jcc` |
| control | `Jmp` `Jcc` `Call` `CallInd` `JmpInd` `LeaTable` `JmpTable` `Ret` `Ud2` |
| SSE2 scalar | `FAdd` `FSub` `FMul` `FDiv` `FSqrt` `CvtI2F` `CvtF2I` `CvtF2F` |
| atomics | `LockCmpxchg` `LockXadd` `Xchg` `Mfence` |
| inline asm | `InlineAsm` |
| Windows | `Push` `Pop` (the prologue's and the epilogue's callee-saved registers), `LoadGs` `LeaSecRel` (a thread-local's address), `LeaCont` `CatchRet` `CleanupRet` (a catch's continuation, and a funclet's return) |

`MovImm` is `mov r32, imm32` for a value of at most 32 unsigned bits (the
32-bit move clears the upper half), `mov r64, simm32` for a negative one of 32
signed bits, and `movabs` for anything else. `Movzx` from 32 bits is
`mov r32, r32`; from 8 and 16 bits it is `movzx`, because an 8- or 16-bit move
leaves the rest of the register as it was.

## Two-address forms and the allocator

x86 writes most results over the first source. The selector's `tied` copies the
first source into a fresh virtual register `d` and emits the operation with `d`
as `defs[0]` and as `uses[0]`:

```
Mov d <- a
Sub d <- d, b
```

Linear scan gives one virtual register one home for its whole life, so both
positions of `d` are one register (or one spill scratch: `rewrite_spills`
reuses the scratch that holds `d`). `b` is live at the operation and `d` is
live across it, so they never share a register: the destination cannot alias
the second source. Nothing in the allocator knows the word "tied".

## Fixed registers

| Operation | In | Out |
|---|---|---|
| `Idiv` `Div` | dividend in rax; rdx is its sign (`Cqo`) or zero | quotient rax, remainder rdx |
| `Mul1` (unsigned 64 x 64 multiply: the overflow form, and the partial products of an i128 multiply) | rax | rdx:rax, CF and OF |
| `Shl` `Shr` `Sar` by a register, `Shld` `Shrd` | count in rcx | |
| `LockCmpxchg` | the expected value in rax | the value found in rax; ZF when the exchange happened |
| a call | the argument registers; al on a variadic call | rax, rdx, xmm0, xmm1 |

The selector moves values into and out of these registers and names them as
physical operands. The allocator reserves a physical register from the
instruction that writes it to the one that reads it, so no virtual register
lives there in between. r10 and r11 are the spill scratch registers and
xmm14 and xmm15 the floating-point ones; rsp and rbp are never allocated.

## Flags

`Mov`, `MovF`, `MovToF`, `MovFromF`, `MovImm`, the `Lea` forms, every load and
store, `Movsx`, `Movzx`, `Setcc` and `Cmov` leave the flags alone. The encoder
never writes a zero as `xor`. So between a compare and its reader there may be
copies, constants and the allocator's spill moves, and the selector emits
nothing else there: operands are made before the compare. `set_flag` is
`MovImm d, 0` then `Setcc d` (the low byte), after the compare.

## The frame

```
            +---------------------------+
rbp + 16 -> | incoming stack arguments  |
rbp +  8 -> | return address            |
rbp      -> | saved rbp                 |   push rbp ; mov rbp, rsp
            +---------------------------+
            | allocas and spill slots   |   each at its alignment
            | callee-saved saves        |   8 bytes each: rbx, r12..r15 as used
rsp      -> | outgoing stack arguments  |
            +---------------------------+   sub rsp, frame_size (a multiple of 16)
```

rsp is 16-byte aligned after `push rbp`, and the frame size is rounded to 16,
so it is aligned at every call. A frame over a page is entered page by page
with `or qword [rsp], 0`. Slots are addressed from rsp, which does not move
between the prologue and the epilogue. Nothing is addressed below rsp: the red
zone is never used, in a leaf or anywhere.

## Calls

The C convention is System V (`sysv_assign_call`, `sysv_assign_return`):
rdi rsi rdx rcx r8 r9 and xmm0..xmm7, then 8-byte stack slots; an aggregate of
at most 16 bytes by its eightbyte classes, all in registers or all in memory;
a MEMORY aggregate and a byval object in the argument area; sret in rdi and
returned in rax; al set to the number of xmm registers on a variadic call.
The internal convention is `lower.iyi`'s walk with this target's registers:
results in rax rdx rcx rsi rdi r8 and xmm0..xmm7, and the address of a result
that travels in memory in rax.

An i128 is two INTEGER eightbytes, low then high (psABI 3.2.3): two argument
registers when two are free, else 16 bytes of the stack area at a 16-byte
boundary, never one half in each, and a later integer argument still takes a
register the i128 left free. It is returned in rax (low) and rdx (high). The
internal convention is this walk for every call whose arguments are all
scalars, since a proc can hold a C function and the IR of a call through it
does not say so; a call with an aggregate keeps `lower.iyi`'s walk, which
passes an i128 as its two leaves.

Every argument is made first and the argument registers are loaded last, so no
argument's code runs after an earlier argument's register is written.

Symbols are position-independent: a definition's address is `lea sym(%rip)`,
an external declaration's is read from its GOT entry, and a direct call is
`call sym` with the PLT-relative relocation.

## Integers of 128 bits

An i128 is two registers, low then high, as on aarch64. What LLVM emits is
the reference for each sequence.

| Operation | Sequence |
|---|---|
| `add`, `sub` | `add` then `adc`, `sub` then `sbb`. The copy `tied` makes between the two is a `mov`, which leaves the carry alone |
| `mul` | `mul` (rdx:rax) of the low halves, then the two cross products by `imul`, added into the high half |
| `shl`, `lshr`, `ashr` | `shld` or `shrd` with the plain shift, both by cl, which the processor masks to 0..63; then `test` of bit 6 of the amount and two `cmov`s move the shifted half across and fill with zero or the sign |
| `icmp eq`, `ne` | the `or` of the halves' `xor`s, tested |
| `icmp` orderings | `cmp` of the low halves then `sbb` of the high ones, read as `b` `ae` `l` `ge`; ZF is not the whole value's, so the operands swap for the other four predicates |
| `zext`, `sext` from at most 64 bits | the value, then zero or `sar 63` of it |
| `trunc` | the low half |
| the overflow family | add and subtract read OF or CF of the `adc` or `sbb`; multiply takes all four partial products (unsigned), or the magnitudes' product negated (signed) |
| `sdiv` `udiv` `srem` `urem` | a call of `__iyi_native_divti3`, `udivti3`, `modti3`, `umodti3`, as aarch64 does: two i128 arguments, an i128 result |
| `fptosi`, `fptoui` to i128 | a call of `__iyi_native_fptosi_sat_i128` or `fptoui_sat_i128` with a double in xmm0, as aarch64 does |
| `sitofp`, `uitofp` from i128 | a call of `__iyi_native_floattidf`, `floatuntidf`, `floattisf` or `floatuntisf` (the i128 in rdi:rsi, the result in xmm0), rounded once as compiler-rt rounds; under Win64 the i128 travels by its address in rcx |

An integer over 128 bits is its 64-bit words for what the hosted compiler
does with one, as on aarch64: an extension of a value of at most 64 bits, a
constant, a plain load and store, and a truncation to at most 64 bits.

An initializer of more than 64 bits is written as its words too
(`emit.iyi`, shared with aarch64, which used to write the low word extended
over the whole value: `i128 -2^64` was sixteen zero bytes in a Mach-O object
as well). `wide_init.ir` reads globals, a constant, a struct, an array and
thread-locals back against C's `__int128`.

For i128 the bytes are LLVM's: `llc`'s objects for x86_64 ELF and arm64
Mach-O and this backend's were compared symbol by symbol, over globals,
constants, structs, arrays, packed structs and thread-locals. For a width
that is not a multiple of 64 (`i65`, `i96`, `i127`) two things differ: the
bits above the type, which are the sign's here and zero there, and the size
the global is given, which is the type's store size here and its alloc size
there (`@x = global i65 -1` is nine bytes of `ff` and a symbol of 9 here;
in LLVM 21's object it is eight of `ff`, `01`, seven zeros and a symbol of
16). The review that compared them found no program whose result depends
on either, so it is recorded and not changed.

## Atomics

Every ordering takes the same instructions. A locked instruction is a full
barrier (Intel SDM volume 3, 9.2.3.9), which is at least what any ordering
asks for, and the processor's own ordering already gives a plain load and a
plain store everything short of seq_cst.

| Operation | Instruction |
|---|---|
| a load of any ordering; a store weaker than seq_cst | `mov` |
| a seq_cst store | `xchg` with the memory, which locks without the prefix. A plain `mov` would let a later load of another location run before the store is visible |
| `fence seq_cst` | `mfence`; any other fence emits nothing |
| `cmpxchg` | the expected value into rax, `lock cmpxchg`, the value found out of rax, and the success flag from ZF, taken before the value is normalised |
| `atomicrmw add`, `sub` | `lock xadd`, which leaves the old value in its register; a subtraction adds the negation |
| `atomicrmw xchg` | `xchg` |
| `atomicrmw and` `or` `xor` `nand` `max` `min` `umax` `umin` | a `lock cmpxchg` loop: compute the new value from the old one, exchange, and go round again when the memory had changed |

Operands are integers and pointers of 8, 16, 32 and 64 bits; the instruction
takes the operand's width, and the old value is normalised to the register
form afterwards. An i1 is a byte in memory and takes the 8-bit forms; its
value is normalised with an `and`, which writes the flags, so a `cmpxchg`
takes its success flag before it normalises the value found.

## Thread-locals

The model is local-exec, variant II of the ELF TLS ABI: a thread's block ends
at its thread pointer, the TCB's first word holds the thread pointer itself,
and %fs is based there. The address of a thread-local is what LLVM emits for
the model:

```
mov  r, %fs:0                  LoadTp
lea  d, [r + sym@TPOFF]        LeaTpOff, R_X86_64_TPOFF32
```

The offset is negative and the linker writes it. The address is computed at
each use, as on aarch64, so none outlives a call that may have moved a fiber
to another thread; a thread-local global written as an operand takes the same
two instructions. `threadpointer` of kind `Fs` is the first instruction alone.

`thread_locals.iyi` places the storage in `.tdata` and `.tbss`, and types the
undefined symbol of a thread-local another object defines as `STT_TLS`, which
an ELF linker requires. `link/elf_exe.iyi` lays out PT_TLS, and
`rt/start_linux_x86_64.ir` maps the first thread's block, copies the
initialised part and sets %fs with `arch_prctl`. A thread started later
needs a block of its own. On Linux the runtime starts a thread with `clone`
and builds the block itself from the executable's PT_TLS (`IyiTlsImage`,
`src/iyi/thread.iyi`); the gate's stand-in runtime does the same for the
`tls_threads` fixture, so a second thread reads the layout this linker wrote.

## Section alignment

`.rodata`, `.data` and `.bss` each state the largest alignment among their
globals, and at least 8, as `.tdata` and `.tbss` do: a global's offset in its
section is a multiple of its own alignment, so its address is one only when
the section starts on the largest of them. `.text` states the largest among
its functions, and at least the target's code alignment: a function that
asks for more (`align 64`) starts on that boundary in the section.
`link/elf_exe.iyi` places each input section at its alignment inside its
output group and starts the group on the largest alignment among its
sections (`.text` and the data groups on at least 16, `.eh_frame` on at
least 8, `.rodata` and `.data.rel.ro` on a page), so a section of any
object, this backend's or cc's, lies on the boundary it asks for. The thread
block's size (PT_TLS's size in memory, `__iyi_tls_memsz`) is a multiple of
its alignment, which is how the start code and the runtime place a thread's
block under its thread pointer.

The largest alignment a global, a thread-local or a function may ask for is
a page of its target: 4096 bytes on x86_64 Linux and 16384 on aarch64
darwin, which are the pages `link/elf_exe.iyi` and `link/macho_exe.iyi` lay
segments out by (65536 for an aarch64 Linux object). A loader places an
image on a page boundary and no finer, so nothing inside it lies on a larger
one, whatever its section states; ld64 lowers a section's alignment to its
segment's for the same reason. A larger one is refused by name before any
byte is written (`over: an alignment of 32768 bytes is more than a page of
the target, which is 4096: ...`); it used to be padded for, up to a
two-gigabyte layout that ended in `arithmetic overflow`. The object formats
would state more (an ELF section's alignment is a 64-bit field and a Mach-O
section's a power of two in 32 bits), so the bound is the executable's, not
the object's. The IR reader refuses, by line, an alignment that is not a
power of two or that an Int32 does not hold. A declaration's alignment
places nothing and is not read, and an `alloca`'s is the frame's affair.

The driver is shared, so an aarch64 Mach-O object states the same: `__const`,
`__data` and `__bss` used to state 8 whatever they held, and a word aligned
to 32 in an object's `__const` was linked 16 bytes off its boundary. LLVM's
object for the same globals states 2^6 for each of the three sections, and
so does this one now. The Mach-O linker needed no change: `link/link.iyi`
places each input section at its alignment and gives the output section the
largest of them, and `link/macho_exe.iyi` starts each output section there.
Only an object with a global aligned past 8 changes; no fixture and no
sample has one. `bench/native_codegen_exercise.sh` step 4e holds it with
`bench/fixtures/native_cg_align/`.

## Switches

`jump_table.iyi` decides the form, for this selector and for aarch64's: a
switch with at least four cases, of which at least 10 percent of the values
from the lowest to the highest are cases, indexes a table. Every other switch
is a compare chain. The table form:

```
sub  index, low                the value less the lowest case
cmp  index, span - 1
ja   default                   unsigned: below the lowest case is above
lea  base, [rip + table]       LeaTable
movsxd entry, [base + index*4] LoadIdx
add  entry, base
jmp  entry                     JmpTable
```

The entries are 4 bytes, each the block's distance from the table's start, as
LLVM writes them (a PcRel32 relocation the linker settles), so no loader
relocates one and a Windows image has no `.reloc` entry for a table. They lie
in `.rdata` (COFF) and `.data.rel.ro` (ELF). A hole in the range is an entry
for the default.

## Inline asm and naked functions

The dialect is AT&T. `amd64/asm.iyi` assembles a template to the bytes LLVM's
assembler writes for it: the shortest immediate, displacement and jump.
`bench/fixtures/native_asm/forms.x86_64.tmpl` holds a statement for every
instruction it knows, and `bench/native_asm_exercise.sh` compares each with
the hosted compiler's.

| Statements | Which |
|---|---|
| general registers | `mov` `movabs` `lea`, the eight ALU operations, `test`, `inc` `dec` `not` `neg` `mul` `imul` `div` `idiv`, shifts, rotates, `shld` `shrd`, `bt*`, `bsf` `bsr` `popcnt` `lzcnt` `tzcnt` `bswap`, `movz*` `movs*`, `set*` `cmov*`, `xchg` `xadd` `cmpxchg` `cmpxchg8b` `cmpxchg16b`, `push` `pop`, `crc32`, `rdrand` `rdseed`, and BMI's `andn` `mulx` `pdep` `pext` `bzhi` `bextr` `shlx` `shrx` `sarx` |
| no operands | `syscall` `cpuid` `xgetbv` `rdtsc` `rdtscp` `pause` `lfence` `mfence` `sfence` `serialize`, the string moves, the sign extensions, the flag instructions, `ret` `int3` `ud2` `hlt` `nop` and more (`ATT_PLAIN` in `asm_table.iyi`) |
| on memory | the prefetches, `clflush` `clflushopt` `clwb`, `ldmxcsr` `stmxcsr` |
| prefixes | `lock` and `rep*`, in front of a statement or alone |
| control | `call` and `jmp` to a symbol (rel32 with the branch relocation), `*%reg` or `*memory`; `jmp` and the conditional jumps to a label of the template, `1f`, `1b` or a name |
| vector registers | the rows of `ATT_ROWS` in `asm_table.iyi`: SSE to SSE4.1, AES, SHA, PCLMULQDQ on xmm registers; with a `v`, their AVX and AVX2 forms on xmm and ymm registers, and FMA |
| data | `.byte` `.short` `.long` `.quad` |

An integer statement has its size suffix or a register that says the size.
A number is decimal, or octal behind `0`, binary behind `0b`, hexadecimal
behind `0x`, as LLVM reads it.
Memory is `disp(%base,%index,scale)` with any part left out, `symbol(%rip)`
(a pc-relative relocation), `disp(%rip)` or a bare address, each behind
`%fs:` or `%gs:` or not. `#`, `//` and `/* */` are comments. AVX-512, the x87
registers and what only a kernel may run are refused by name.

| Operand constraint | What the selector does |
|---|---|
| `{reg}`, a general or an xmm register by any of its names | an input is moved in before the template, an output out after it |
| `r`, `x` | a virtual register of the instruction; the encoder writes the register the allocator chose into the template |
| `i`, `n` | the constant itself, `$5`; `${N:c}` is 5 and `${N:n}` is -5 |
| a number | the input is copied into that output's register first |
| `{ah}` `{bh}` `{ch}` `{dh}` | refused: an operand is a whole register |
| the option `alignstack` | the function keeps its frame record, so rsp is a multiple of 16 at the statement |
| `~{reg}` | a physical definition with no value; a callee-saved one is saved by the frame |
| `~{memory}`, `~{cc}`, another flag's name, a name LLVM does not know either | nothing |

`$N` is the register's name at the size of the operand's type, `%eax` for an
`Int32`, and `${N:q}` `${N:k}` `${N:w}` `${N:b}` `${N:h}` give the other
names, `${N:t}` a ymm register's. A float in a general register and an
integer in a vector one go through a copy of the bits. An output never shares
a register with an input, so `=&r` is `=r`.

A spilled `r` or `x` operand is reloaded through a scratch register, and
there are two of each class. A template with more `r` or more `x` operands
than scratch registers its clobbers leave gives each one a fixed register
that no constraint and no clobber of the call names, so nothing is left to
spill (`vfmadd213sd $3, $2, $0` has three). A naked function is its template
and nothing else: no prologue, no epilogue, no operands.

## Rounding, minnum and maxnum, and the saturating conversions

aarch64 has an instruction for each of these intrinsics. The x86_64 baseline
has none (`roundsd` is SSE4.1, and the hosted compiler's baseline target
calls libm, which a native program does not link), so each is a sequence of
SSE2 and integer instructions.

| Intrinsic | Sequence |
|---|---|
| `trunc` `floor` `ceil` `round` | a value of 2^52 or more (2^23 for a float), an infinity or a NaN is the result. Below that, \|x\| goes through `cvttsd2si` and `cvtsi2sd`; `floor` and `ceil` add one when \|x\| is not whole and the result lies away from zero, `round` when the fraction is at least a half; the result takes x's sign, so a zero keeps it |
| `roundeven` `rint` | below 2^52, (\|x\| + 2^52) - 2^52, which the addition rounds to even, with x's sign. `rint` is the same under the default rounding mode, the only one a program runs in |
| `minnum` `maxnum` | `ucomis` and a `cmov` on the bit patterns take the smaller or the larger; a second compare of the second operand with itself puts the first back when the second is a NaN |
| `fptosi.sat` `fptoui.sat` | `cvttsd2si`, then the upper bound when the value is at or above it and zero for a NaN; a narrower result clamps the 64-bit one; an unsigned 64-bit result of 2^63 or more converts the value less 2^63. To i128, the runtime helper aarch64 calls |

## Not supported yet

Each is refused by name, with the function, and no object is written.

| Construct | Refusal |
|---|---|
| an integer over 128 bits, outside the four uses above | `an i256 value is used in a way that is not lowered for x86_64: past 128 bits the native backend lowers an extension of a value of at most 64 bits, a constant, a plain load and store, and a truncation` |
| i128: a cast other than an extension, a truncation or a conversion to a float, a switch, an atomic access | `BitCast on an i128 is not lowered for x86_64` |
| an atomic operand that is not an integer or a pointer of 8, 16, 32 or 64 bits | `atomicrmw of float is not lowered for x86_64: an atomic operand is an integer or a pointer of 8, 16, 32 or 64 bits` |
| `atomicrmw` with a floating-point operation | `atomicrmw fadd is not lowered for x86_64` |
| a thread-local whose model is not local-exec | `thread-local tv has the InitialExec model; x86_64 Linux lowers only the local-exec model` |
| `threadpointer` of another target's register | `threadpointer 1 is not read on this target: x86_64 Linux reads %fs` |
| a load or store of a width that is not 8, 16, 32 or 64 bits | `a load of i24 is not lowered for x86_64: its width in memory is not 8, 16, 32 or 64 bits` |
| an asm statement outside the list above (every aarch64 template is one) | `inline asm statement 'yield' is not assembled for x86_64; `.byte` writes any instruction by its bytes`; the ending follows the two rows below too |
| an asm operand the assembler does not read | `inline asm statement 'mov x0, sp' is not assembled for x86_64: an operand is not a register, an immediate or a memory reference this assembler reads` |
| an asm constraint that names no x86_64 register, or an operand in memory (`m`) | `'x19' is not an x86_64 register the native backend maps` |
| an asm operand over 64 bits | `the asm output '=r' is i128: an output is a scalar of at most 64 bits` |
| the Intel asm dialect; asm that may unwind | `the Intel asm dialect is not lowered for x86_64 yet` |
| any access through `%gs` (address space 256), and any through `%fs` (257) but a load: a store, `cmpxchg`, `atomicrmw`, `memset`, `memcpy`, `memmove`, the copy of a byval argument | `atomicrmw through a pointer in address space 256 is not lowered for x86_64` |
| a global, a thread-local or a function aligned past a page (4096 bytes) | `over: an alignment of 32768 bytes is more than a page of the target, which is 4096: an image is loaded on a page boundary, and nothing in it is placed on a larger one` |
| an intrinsic outside the overflow family, trap, expect, assume, donothing, memcpy, memmove, memset, sqrt, fabs, copysign and the ten above (aarch64 lowers the same list) | `intrinsic ctpop is not lowered for x86_64 yet` |
| `frem`, which aarch64 does not lower either | `FRem is not lowered for x86_64` |
| a C result over 16 bytes without an sret parameter | `a result over 16 bytes is returned through sret` |
| exception pads: a `landingpad` or `resume` (the Itanium model) on any target, and a funclet pad (`catchswitch`, `catchpad`, `cleanuppad`) on any target but x86_64 Windows, which lowers them (see "Exception funclets") | `a reachable exception pad (...) is a named error: iyi emits no exception tables`; `an exception funclet (catchswitch, catchpad, cleanuppad) is lowered for x86_64 Windows only` |

`frem` and `ctpop` are refused because aarch64 refuses them
(`FRem is not lowered in this slice`; `ctpop` is not in its
`lower_intrinsic`): a program must not compile for one target and be refused
for the other for a selector's reasons, so this selector lowers what
aarch64's lowers and nothing more. When aarch64 gains one, this target gains
it in the same change. LLVM's baseline x86_64 target, for reference, calls
`fmod` in libm for `frem` and writes `ctpop` inline, without `popcnt`.

`sdiv` and `srem` of the smallest integer by -1 trap on x86_64 (`idiv` raises
#DE) where aarch64 returns the smallest integer. Both are legal: the IR calls
that overflow poison, as it does a division by zero. Only a 64-bit operation
can reach it, because a narrower one divides canonical 64-bit values.

## Programs

This section is x86_64 Linux's; "Win64" below has its own "Programs" for
x86_64 Windows. The native runtime of `native/driver.iyi`,
`iyi-compile-native --target x86_64-unknown-linux-gnu` and stage one's
`build` and `run` on a Linux x86_64 host take this target. darwin stays
`iyi-compile-native`'s default, and IR for another target is refused by its
target (`the module's target is not aarch64-apple-darwin`).

An aarch64 Linux program is made the same way, from the aarch64 selector:
`rt/start_linux_aarch64.ir` and `rt/libc_linux_aarch64.ir` stand in the two
rows below, segments lie on 64 KiB, which every page size of an arm64 kernel
divides, and a thread's variables lie above its thread pointer, 16 bytes or
their alignment away, not below it. A local-exec offset is a `movz` and a
`movk` (`TprelOffset`), or two `add`s in an accessor; a C library's
thread-local is read through the GOT (`LoadGotTprel`). Another processor's C
driver links a program that needs C when `CC` names it
(`CC=aarch64-linux-gnu-gcc`); `--cross-compile` writes the object.
`bench/native_arm_linux_exercise.sh` holds the target.

A program is three objects, and a fourth when it calls C, linked in memory by
`link/elf_exe.iyi` with the entry `_start` (`driver.iyi`:
`native_program_objects`, `link_native_objects`):

| Object | From |
|---|---|
| the start code | `rt/start_linux_x86_64.ir`, carried as `rt/start_linux_amd64_text.iyi` (`bench/lib/gen_runtime.py --check` holds the copy to the file). The names differ on purpose: a module path cannot hold `x86_64` (the module path rule), so the module that carries the text takes `amd64`, this backend's directory name, and the IR file keeps the target's, as `start_linux_aarch64.ir` does |
| the program | its module |
| the runtime | `rt/builtins.ir`, with its two target lines rewritten to the program's: the helpers are plain IR and name no target anywhere else |
| the C subset | `rt/libc_linux_x86_64.ir`, carried as `rt/libc_linux_amd64_text.iyi`: of its public functions, only those the other objects leave undefined and none defines (`libc_subset_object`), with all of its internal helpers |

The executable is a static ELF that loads nothing: no interpreter, no dynamic
section, no libc. The prelude issues raw system calls on Linux (SPEC III.9),
so there is nothing to link. A program that names a library (`@[Link]`, or a
line of `<p.ir>.imports`) or calls a C function outside the C subset is linked
with libc instead ("The libc link" below).

**The C subset**, decided by the owner on 2026-12-01. Before, every C call
was refused here, as "the dependency floor, not a gap to close by linking
libc". The floor stands: the subset is not a libc and links nothing. It holds
`exit`, `malloc`, `free`, `calloc`, `realloc`, `putchar`, `puts`, `getpid`,
`time`, `strchr`, `memset`, `memcmp`, `abs` and `labs`, written on raw system
calls and compiled into the executable, which still has no interpreter, no
dynamic section and no library. The empty-prelude fixtures call these, and
the hosted compiler links them from glibc. A function of it is taken the way
a linker takes an archive member, so a program that defines one of these
names keeps its own, and a program that leaves none of them undefined links
the same three objects as before, byte for byte. `malloc`, `calloc`,
`realloc` and `free` share one block header, so they are one member: a
program that defines one of them and calls another is refused, naming both.
The iyi prelude names none
of them on Linux, so no sample or std program changes; a program that
declares one of them in its own `lib` now links and runs on Linux instead of
being refused. Output is unbuffered and memory is never reused; what a
program can observe against glibc, and why each difference is one C leaves
to the implementation or undefined, is listed at the top of the IR file, and
`bench/native_amd64_codegen_exercise.sh` (7e) runs each function against cc
and glibc. A function joins only when a program a gate builds calls it, with
its comparison against glibc in 7e.

**The libc link (Go's model), decided by the owner on 2026-12-08.** A
program that leaves a C name outside the subset undefined, whose used libs
name a library beyond libc's own (`c`, `m`, `pthread`, `dl`) or other ldflags,
or whose own code calls a `pthread_` function, is linked with glibc instead,
as Go links a program that uses cgo and as the hosted compiler links every
Linux program: the program's and the runtime's objects are written as ELF
relocatable objects and the host's C compiler driver (`$CC` or `cc`) links
them, `-rdynamic`, `-L` for each directory of `IYI_LIBRARY_PATH` and the libs'
ldflags and libraries after them, the ldflags and `$CC` split into words as the
shell splits hosted's line (`link/libc_link.iyi` `shell_words`). A library is
what pkg-config says of it (`link/pkg_config.iyi`), else `-l` and its name. The
decision is `driver.iyi` `link_native_objects`, by what `link/ask.iyi` holds. A
C library's thread-local variable is read by its offset in the GOT
(`LoadGotTpOff`, `R_X86_64_GOTTPOFF`), which that link fills in. The start code
and the subset take no part: crt1
calls `main`, ld.so relocates, glibc makes the main thread's TLS from the
executable's PT_TLS, and the code's local-exec thread-locals and PIC
addressing are what a PIE executable takes. The subset's five thread
functions (`pthread_attr_init`, `pthread_attr_setstack`,
`pthread_attr_destroy`, `pthread_create`, `pthread_join`) cover only what the
runtime's libc branch calls (`IyiThread.start_by_libc`, `join`): a raw clone
on the runtime's stack with the TLS block carved from its top, as the start
code lays out the main thread's. A program's own call of one of them is
glibc's.

What the hosted IR of a real program needed from the back end:

- the asm statement `movq $sym@TPOFF, %reg` (constraint `s`), which is how
  the hosted front end reads a thread-local's offset: `lea` from a zero
  register with `R_X86_64_TPOFF32`;
- a load through `%fs` (a pointer in address space 257): the thread pointer
  itself for `load i64, ptr addrspace(257) null`, and the thread pointer plus
  the pointer for any other. Every other access through it, and every access
  through `%gs`, is refused: the selector asks one place (`plain_access?`)
  before a load, a store, `cmpxchg`, `atomicrmw`, `memset`, `memcpy`,
  `memmove` or the copy of a byval argument emits anything;
- the linker's own symbols (`__ehdr_start` and the rest of `exe_link_names`)
  declared for the asm templates that name them;
- an undefined symbol that no relocation names is left out of an x86_64
  object, so an unused `declare printf` asks the link for nothing.

And from the typed front end (`lower/`): under the iyi prelude a thread-local
class variable is read as the hosted front end reads it, the thread pointer
plus the `@TPOFF` statement above at each access (`class_var.iyi`
`thread_pointer_address`). `IyiThread.program_calls_c?` folds to hosted's
answer (`SemanticProgram#iyi_runs_c?`, set where a C call outside the
prelude is typed): yes, and a thread is `pthread_create` through
`start_by_libc`, glibc's when the program links libc and the subset's when
it does not; no, and it is the runtime's own clone (lower/NEEDS.md;
`bench/selfhost_samples_exercise.sh` 3c).

## Win64

A module whose triple is `x86_64-pc-windows-msvc`, or `x86_64-windows-msvc`
as the hosted compiler writes it, is compiled with `x86_64_target(true)` and
written as a COFF object (`obj/coff.iyi`, through `native_cg obj`). The
selector, the allocator and the encoder are the ones above. What differs is
the description's register sets, the C convention's walk, the frame, the
unwind data, how a symbol and a thread-local are reached, and what is
refused. The references are Microsoft's "x64 calling convention" and "x64
exception handling", and what LLVM emits for the target.

### Registers

| Set | Registers |
|---|---|
| integer arguments | rcx rdx r8 r9 |
| floating-point arguments | xmm0..xmm3 |
| callee-saved | rbx rbp rdi rsi r12..r15, and the low 128 bits of xmm6..xmm15 |
| volatile | rax rcx rdx r8 r9 r10 r11, xmm0..xmm5 |
| spill scratch | r10 r11, xmm4 xmm5 |
| internal results | rax rdx rcx r8, xmm0..xmm3 |

rdi and rsi are callee-saved here and volatile under System V, so nothing in
the selector names them: the registers an inline asm operand may be fixed to
are the description's, the volatile ones first.

### The C convention (`win64_assign_call`, `win64_assign_return`)

Argument i has slot i whatever came before it. The first four slots are
rcx rdx r8 r9 for an integer or a pointer and xmm0..xmm3 for a float or a
double; slot i from the fifth on is the 8 bytes at `8 * i` of the outgoing
area. The area's first 32 bytes are the callee's to write (the shadow
space), so it is never under 32 bytes when a function calls C, a runtime
helper included.

| Value | Where it travels |
|---|---|
| an integer, a pointer | its slot's integer register, or its stack slot |
| a float, a double | its slot's xmm register, or its stack slot; in a variadic call a register one is copied into the slot's integer register too, because the callee reads its register arguments from there |
| an aggregate of 1, 2, 4 or 8 bytes | by value in its slot, in the integer register even when it holds a float |
| any other aggregate, and an i128 | by the address of a copy the caller makes in its own frame (16-byte aligned for an i128) |
| a `byval` argument | the address of a copy the caller makes, as LLVM does for the target |
| an `sret` pointer | the first argument, rcx; the function returns it in rax |
| a result | rax, or xmm0 for a float or a double; an aggregate of 1, 2, 4 or 8 bytes in rax; an i128 in xmm0 whole, as clang returns an `__int128` |

A C result of any other size is written with `sret` in the IR, as the hosted
front end writes it (`src/compiler/iyi/codegen/fun.cr:837` adds `StructRet`
when the ABI says so, and for Windows `abi/x86.cr` says so for every size but
1, 2, 4 and 8); one written as a value is refused. The selector adds no
hidden pointer of its own: it lowers the convention the IR states.

An i128 follows clang's C convention for the target, and not what LLVM does
with an `i128` it is handed as a value. The four producers, as the review of
this target measured them on Windows 10.0.26200 with clang 23.1.1 and `llc`:

| Producer | An i128 argument | An i128 result |
|---|---|---|
| this backend | the address of a 16-byte copy, in the slot | xmm0, all 16 bytes |
| clang, a C `__int128` | a pointer in the slot (`movq (%rcx), %rax`) | `<2 x i64>` in xmm0 |
| LLVM, an IR `i128` | two integer slots (rcx:rdx, r8:r9) | rax:rdx |
| the hosted front end, a C `fun` | IR `i128`, so LLVM's form | IR `i128`, so LLVM's form |

In one image, a native caller got 6 where 6 was expected from a clang C
callee and 5 where 5 was expected from a clang C result, and 2241428553812
and 0 from callees LLVM lowered from IR `i128`. So native code and C agree,
native code agrees with itself (the runtime helpers, `__iyi_native_divti3`
and the others, are called by the same rule from both sides), and the one
mismatch is the hosted compiler's: its Windows code calls a C function that
takes or returns an `__int128` by a convention no C compiler uses, whatever
this backend does. `src/compiler/lower/NEEDS.md` ("Notes for the owners")
records that for the hosted compiler.

The internal convention is the C convention's walk for every call whose
arguments are all scalars (integers of at most 64 bits, pointers, floats
and doubles): positional slots, and the fifth argument on above the 32
bytes of shadow space. A proc can hold a def or a C function (std/socket
reads `AcceptEx` and `ConnectEx` into one from `WSAIoctl`), the IR of a call
through it says nothing of which, and the hosted build passes both as C, so
with one placement for both such a call cannot disagree with its callee;
the results of those signatures agree already (rax, or xmm0 for a float).
A call with an aggregate or an i128 argument keeps `lower.iyi`'s walk: four
integer and four floating-point leaves in registers, each class counted on
its own, the rest in 8-byte slots of the outgoing area with no shadow space
under them. Results are in rax rdx rcx r8 and xmm0..xmm3, and the address of
a result that travels in memory arrives in rax, as on Linux.

### The frame (`amd64/win64.iyi`)

```
            +---------------------------+
rbp + 48 -> | incoming stack arguments  |   the fifth argument on
rbp + 16 -> | the shadow space          |
rbp +  8 -> | return address            |
rbp      -> | saved rbp                 |   push rbp
            | saved rbx rdi rsi r12..15 |   push, each one the function writes
            +---------------------------+
            | allocas and spill slots   |   each at its alignment
            | saved xmm6..xmm15         |   16 bytes each at a 16-byte boundary
rsp      -> | outgoing arguments        |   at least 32 bytes when the function calls C
            +---------------------------+   sub rsp, frame_size
```

The prologue is `push rbp`, a push for each callee-saved general register
the function writes, the allocation, `lea rbp, [rsp + frame_size + 8 *
pushes]`, and a `movaps` for each callee-saved xmm register it writes. rsp
is 8 past a 16-byte boundary at entry: the frame is a multiple of 16 after
an even number of pushes and 8 more after an odd one, so rsp is on a
boundary at every call and every xmm save. rsp does not move after the
prologue.

A function without funclets that reads no incoming stack argument keeps no
frame record: no `push rbp`, no `lea rbp`, no `pop rbp`, and rbp is the last
of its callee-saved registers. The parity is the other way about (8 more
after an even number of pushes, where a call or an aligned slot needs it),
the unwind codes stop at the prologue's last instruction, and CodeView finds
the variables from rsp.

An allocation of a page or more is `mov eax, size; call __chkstk; sub rsp,
rax`: the probe touches each page down to the new stack pointer and changes
no register. rax may hold the address of an internal result, so the
sequence keeps it in r11, which carries nothing at a function's entry: `mov
r11, rax` before and `mov rax, r11` after. The start code defines
`__chkstk` for an image the PE executable linker writes, and the C runtime
for one it links.

The epilogue is the one the unwinder recognises: the `movaps` restores,
then `add rsp, frame_size`, the pops in reverse order, `pop rbp` and `ret`.

### Unwind data

Every function with a prologue has a row in `.pdata` (its first byte, the
byte after its last, and its UNWIND_INFO, each an image-relative address
with an `IMAGE_REL_AMD64_ADDR32NB` relocation) and its UNWIND_INFO in
`.xdata`: version 1, no handler, and one code per prologue instruction that
moves rsp or saves a register, at the offset the instruction ends:
`UWOP_PUSH_NONVOL` for each push, `UWOP_ALLOC_SMALL` or `UWOP_ALLOC_LARGE`
for the allocation (the `sub` after `__chkstk` for a probed frame; two
slots up to 524,280 bytes and three past that), and `UWOP_SAVE_XMM128` for
each `movaps`. The description names no frame register: rbp is the base the
selector reads incoming arguments from, and the unwinder finds every frame
from rsp. `win64_unwind_info` reads the codes back from the prologue's own
instructions, each encoded by the function encoder, so a code's offset is
the object's. A naked function has no prologue and no row.

`SizeOfProlog` is the offset at which the last instruction with an unwind
code ends. Microsoft's text calls the field the "length of the function
prolog in bytes"; what a prologue's instructions without a code count for is
settled by what clang writes, and clang counts to the last coded one too.
For `long long realign(long long x) { _Alignas(64) volatile char buf[64];
... }` clang 21.1.8 emits `push rbp` (ends at 1), `sub rsp,
0xb0` (8), `lea rbp, [rsp + 0x80]` (0x10, `SET_FPREG`) and then `and rsp,
-0x40` (0x14), which sets the frame up and has no code, and state
`PrologSize: 16`. So `lea rbp` here, and `mov rax, r11` after a probe, lie
past the stated size, as clang's `and` does: a function of `push rbp; lea
rbp, [rsp]` states 1. The unwinder reads the field only to tell which codes
have run, and every code is at or before it; single-stepping 229
instruction boundaries of five frame shapes through `RtlVirtualUnwind` gave
the caller's rip, rsp and callee-saved registers at each.

`UWOP_SAVE_XMM128_FAR` is never written. A save lies just above the
outgoing arguments, and `UWOP_SAVE_XMM128` reaches 1,048,560 bytes above
rsp, so only a function that calls with more than 131,070 arguments would
need the far form; it is refused by name.

### Symbols, data and thread-locals

A COFF object has no GOT. Every symbol is addressed rip-relative (`lea` with
`IMAGE_REL_AMD64_REL32`), a call is `call sym`, and the linker gives an
imported function the address of its thunk; a pointer in data is
`IMAGE_REL_AMD64_ADDR64`. A jump table's entries are such pointers, in
`.rdata`: the loader slides a read-only section's entries too.

A thread-local's address is what LLVM emits for the target, whatever model
the IR names:

```
lea  r, [rip + _tls_index]        the image's index, which the loader stores
mov  i, dword [r]
mov  b, gs:[0x58]                 LoadGs: the thread's array of blocks, from the TEB
mov  b, [b + i * 8]               the image's block
lea  d, [b + sym@SECREL]          LeaSecRel, IMAGE_REL_AMD64_SECREL
```

The storage is in `.tdata` and `.tbss`, which the COFF writer names
`.tls$`. The PE executable linker defines `_tls_index` and the TLS
directory; in a link by another linker the C runtime does.

### The thread environment block

`%gs` is based at the thread environment block (TEB), and the block's word
at 0x30 is its own address (`NT_TIB.Self`). A load through a pointer in
address space 256 is lowered as the Linux `%fs` load is: `mov b, gs:[0x30]`
(`teb_self`, `LoadGs`), then an ordinary load at `b` plus the pointer, of
whatever width the IR asks. `threadpointer gs` is `b` itself. That is how
the hosted front end reads the word of the TEB a loop's preemption check
polls (`load volatile i64, ptr addrspace(256) %slot`, in a program that
reaches the worker pool), and the stack's bounds (0x8 and 0x10) and the
thread's array of thread-local blocks (0x58) are words of the same block.

No store through `%gs` is lowered, and none is needed: nothing the runtime
is compiled from writes a word of the TEB from the IR. The fiber switch
writes the stack's base, its limit and the guaranteed stack bytes
(`gs:[0x8]`, `gs:[0x10]`, `gs:[0x1478]`) in its naked asm template, and the
runtime reads `gs:[0x8]`, `gs:[0x10]` and `gs:[0x30]` in asm statements
too; `amd64/asm.iyi` assembles each.

### Refused on Windows

| Construct | Refusal |
|---|---|
| a C result that is not 1, 2, 4 or 8 bytes, written as a value: the IR states no `sret`, which the hosted front end adds for a C `fun` on Windows, so IR compiled for Windows carries it and IR retargeted from another convention (`calls.ir`, `structs.ir`) does not | `a result of 16 bytes is returned through sret: Win64 returns 1, 2, 4 or 8 bytes in rax` |
| a function that saves an xmm register and calls with more than 131,070 arguments | `xmm6 is saved 1048576 bytes above the stack pointer, and an unwind code reaches 1048560: the outgoing arguments of a call in this function are too many` |
| `threadpointer` of a kind other than `gs` | `threadpointer 0 is not read on this target: x86_64 Windows reads %gs` |
| a load through `%fs` (address space 257) | `a load through a pointer in address space 257 is not lowered for x86_64 Windows: %fs is no thread pointer there` |
| a store, `cmpxchg`, `atomicrmw`, `memset`, `memcpy`, `memmove` or a `byval` copy through `%gs` (address space 256) | `a store through a pointer in address space 256 is not lowered for x86_64` |
| the asm statement `movq $sym@TPOFF, %reg` | `an asm `@TPOFF` read is not lowered for x86_64 Windows: a thread-local is reached through _tls_index` |
| a pad inside a cleanup funclet (a `catchswitch` or `cleanuppad` whose parent is a `cleanuppad`, a catch nested in a cleanup), which clang compiles; the hosted front end writes no `cleanuppad` | `a cleanup funclet holds a pad of its own: a cleanup for the C++ personality takes no exceptional action` |

Everything in "Not supported yet" above is refused on Windows with the same
text. Inline asm is assembled as on Linux; a template that names System V's
argument registers is a System V program, which is why the two naked
fixtures are held as `win64_naked.ir`, with the templates written for rcx
and rdx. A variadic function's own body (`va_start`) is not lowered on
either target. A funclet pad is lowered, with the tables of the C++
exception model ("Exception funclets" below); a `landingpad` is refused
as on Linux.

### What holds it

`bench/native_win64_codegen_exercise.sh`, on every host and in full on
Windows x86_64:

- `bench/native_win64_codegen.floor`, exact: each `native_cg` fixture,
  retargeted, is `run-equal` (equal to its hosted twin through the PE
  executable linker with the natively compiled start code, and linked by
  clang with the C runtime), `run-equal-crt` (the C runtime's link only:
  the two that print `%g`), `unlinked` (an object the linker refuses by a
  name: the one that reads libc's `environ`) or `refused`, with the text.
- three fixtures have Windows twins, each held to the hosted program of the
  fixture it stands in for: the two that return more than 8 bytes as a
  value (through `sret` here) and the one that reads `environ`. The two
  whose naked templates read System V's argument registers are left out:
  their hosted programs do not build for Windows, and `win64_naked.ir` is
  their program, against a C twin.
- `fixtures/native_win64_cg/check_obj.py` on every object, on every host: it
  decodes each prologue from the bytes of `.text` and requires the function
  table, the UNWIND_INFO codes, the `__chkstk` form of a frame of a page or
  more, rsp on a 16-byte boundary, and a read of `_tls_index` beside every
  thread-local offset. It decodes each thread-local address too, and
  requires one read of `gs:[0x58]` and one shift, left by 3: an
  executable's index is 0, so no run shows the scale. `llvm-readobj
  --unwind` must list the same rows.
- every object links through the PE executable linker behind the natively
  compiled start code, and `fixtures/native_pe/check_pe.py` inspects the
  image, on every host. Where no clang writes a COFF object, the fixtures'
  names come from `link_stub.ir` and the image is never run.
- `win64_abi.ir` against clang-compiled C in both directions: mixed integer
  and floating-point positions, arguments past the fourth, aggregates of 1,
  2, 3, 4, 8, 16 and 24 bytes in registers, by reference and on the stack,
  results in rax and through a hidden pointer that must come back in rax,
  `byval`, variadic calls, an i128 by reference and in xmm0, a callee that
  writes its shadow space, the stack's alignment at calls from frames with
  odd and even pushes and from a probed frame, and every callee-saved
  register, which a C caller fills with sentinels: the general ones and all
  128 bits of xmm6..xmm15.
- `win64_frames.ir` against its C twin: an internal result in memory from a
  frame that calls `__chkstk`, six integers and six doubles under the
  internal convention, and values held in callee-saved registers across
  internal calls. `win64_naked.ir` against its C twin: two naked functions
  that read their arguments from rcx and rdx. `win64_teb.ir` against its C
  twin: `threadpointer gs` and loads through `%gs` of 64 and 32 bits, at
  constant offsets and at one that arrives as an argument, each held to
  what the system documents at that word of the TEB.
- `win64_indirect.ir` against clang-compiled C in both directions: six
  integers and mixed floating-point positions through function pointers,
  a pointer loaded from data initialised with an import, C calling
  native functions through pointers, a proc that holds a C function called
  under the internal convention (`iyicc`) with six integers and with the
  mixed five, and C calling a def of the mixed five through a pointer.
- `win64_unwind.ir`: four native frames (every callee-saved register
  saved; more than 512 KiB of locals, whose allocation takes the three-slot
  code; two pages of locals; the smallest) between C and C. In the image
  the PE executable linker writes, `RtlCaptureStackBackTrace` returns the
  return addresses the frame-pointer chain holds. Linked with the C
  runtime, `RtlLookupFunctionEntry` and `RtlVirtualUnwind` walk out to a
  caller that filled every callee-saved register with a sentinel, and the
  context they restore holds every sentinel; and an exception raised in the
  innermost frame is caught in `main`.
- a call of 131,070 arguments, which puts an xmm save at the last offset an
  unwind code reaches, compiles and reads back; one of 131,072 is refused.
- 24 seeds of `bench/native_amd64_gen.py`, retargeted, against its Python
  reference, under both allocators.
- five named refusals, and the target choice: both spellings of the triple
  give a COFF object, and `wasm32-wasi` and `x86_64-pc-windows-gnu` are
  refused by name.
- 26 mutations, each caught: the shadow space dropped; the fifth argument
  read as if no shadow space lay under it; a floating-point argument in the
  next slot's register; a 16-byte struct by value; the hidden pointer not
  returned in rax; an xmm register not saved, saved as 8 bytes, and saved
  in slots 8 bytes apart; rdi and rsi volatile; a variadic double not
  copied to its integer register; a `byval` object not copied; the frame's
  parity; an indirect call through rcx; an internal call of scalars placed
  by the internal walk; `__chkstk` skipped; an unwind code
  missing for a push, for an xmm save, wrong for the allocation, and in two
  slots for an allocation over 512 KiB; an xmm save past a code's reach
  written; a function table row that ends early; `_tls_index` not read, and
  scaled by 4; the target not chosen; the TEB's own address read at 0x38;
  and a load through `%gs` done at the pointer alone. Ten of them are
  caught by reading the object, on every host; the rest need the program
  to run.

### Programs

The native runtime of `native/driver.iyi`, `iyi-compile-native --target x86_64-pc-windows-msvc`
and stage one's `build` and `run` on a Windows x86_64 host take this target.
`iyi-compile-native` takes it on every host, and `x86_64-windows-msvc` with
it: the PE linker reads no library and nothing of the host, so the same
objects give the same image wherever it runs. Running one needs Windows.

A program is three objects, linked in memory by `link/pe_exe.iyi` with the
entry `__iyi_start` (`driver.iyi`: `pe_program?`, `native_program_objects`,
`link_native_objects`):

| Object | From |
|---|---|
| the start code | `rt/start_windows_x86_64.ir`, carried as `rt/start_windows_amd64_text.iyi` (`bench/lib/gen_runtime.py --check` holds the copy to the file): `__iyi_start`, which aligns the stack, builds argc and argv from the command line and passes main's result to `ExitProcess`, and with it `__chkstk`, `_fltused` and the vtable of `type_info` |
| the program | its module |
| the runtime | `rt/builtins.ir`, with its two target lines rewritten to the program's, as for x86_64 Linux |

The executable is a PE32+ console image with no C runtime in front of it.
Every import binds by the linker's own table (`link/pe_imports.iyi`), to a
DLL of the dependency floor: hello imports 51 names from kernel32.dll and
`fflush` from ucrtbase.dll, and nothing from vcruntime140.dll or any other
C runtime DLL. The prelude's Windows runtime needed no name the table did
not already list.

A program may call the C functions of the x86_64 Linux C subset that
ucrtbase.dll exports under the same name (`exit`, `malloc`, `calloc`,
`realloc`, `free`, `putchar`, `puts`, `strchr`, `memset`, `memcmp`, `abs`,
`labs`): the table lists them under ucrtbase.dll, which implements each, so
a program with no prelude that allocates, prints or exits through C links and
runs as on Linux, and one that calls none of them imports nothing more. The
one exception is `labs`: C `long` is 32 bits on Windows, so ucrtbase's `labs`
is its `abs`, and a program that declares it over `Int64` (as the Linux
subset defines it) gets another answer than on Linux for a value of 2³¹ or
more; the hosted build links the same function there and answers the same.
They are ucrtbase's own: `putchar` and `puts` buffer stdout when it is not a
console, and the buffer is written when the program calls `exit`, or, when
main returns to `ExitProcess`, when ucrtbase is detached from the ending
process (it flushes its streams then). `getpid` and `time` are not exported
under those names and stay refused by name. The table also lists `_write`,
with which a `--stub-refused` build's stub of a refused def writes its
message, since ucrtbase has no POSIX `write`.

**A program that needs another library is linked by Microsoft's linker**, as the
hosted compiler links every Windows program (`link/msvc_link.iyi`): one that
names a library that is no DLL of the floor, gives linker flags, or calls a
function the table does not list. The objects get the records the linker makes
the program database from (`obj/codeview.iyi`), the C runtime's start code
calls `main`, and the own start object takes no part. A C variable is another
image's data: its address is the import table's slot, `__imp_` and its name.
`iyi-compile-native`, which compiles IR, never asks that linker, so the first
three rows below are its refusals, and stage one's where it builds for Windows
on another host.

What is refused, by name and with nothing written:

| Construct | Refusal |
|---|---|
| a call of a function no object defines and the table lists under no DLL | `undefined symbol Beep, referenced from object 1: no object defines it, and the import table (compiler/native/link/pe_imports) lists it under no DLL of the floor` |
| imported data: the table lists functions, so a data symbol of a DLL (libc's `environ`) is such a name | the same text, with the symbol's name |
| a library named for the program (`@[Link]`, or a line of `<p.ir>.imports`) that is not a DLL of the floor; one that is (`kernel32`) adds nothing and is accepted | `the program links the library z, and an x86_64 Windows program imports from kernel32.dll, ucrtbase.dll, advapi32.dll, ws2_32.dll, crypt32.dll only: the dependency floor` |
| another Windows triple (`x86_64-pc-windows-gnu`), asked of `iyi-compile-native` | `the native backend builds aarch64-apple-darwin, x86_64-unknown-linux-gnu, aarch64-unknown-linux-gnu, x86_64-pc-windows-msvc, wasm32-wasi and wasm32-unknown-unknown only, and x86_64-pc-windows-gnu was asked for` |
| the same, asked of stage one on any host | `iyi does not build for x86_64-pc-windows-gnu: it builds for aarch64-apple-darwin, x86_64-unknown-linux-gnu, aarch64-unknown-linux-gnu, x86_64-pc-windows-msvc, wasm32-wasi and wasm32-unknown-unknown. iyi 0.22.0 is the last release that builds for that one` |
| a module of another target, asked for this one | `the module's target is not x86_64-pc-windows-msvc` |
| a funclet the back end does not lower: a block shared by two funclets, a value or a phi across a funclet's boundary (LLVM's preparation demotes those to memory, and this back end does not), a phi ahead of a pad in its block, a `ret` inside a funclet, a pad for another personality than `__CxxFrameHandler3`, a catchpad without a type descriptor, adjectives and an alloca | each by name, for example `block %b is reached from two funclets: a block of one funclet is not shared` or `a pad is not the first instruction of block %rescue` |
| a variadic function's own body (`va_start`) | as on Linux: the intrinsic is outside the list this selector lowers |

What the prelude's Windows runtime needed, beyond the code generator of
the sections above:

- nothing of the assembler: every template the runtime's Windows arm writes
  was already assembled, the naked fiber switch with its `%gs` stores among
  them;
- the loads through `%gs` of "The thread environment block" above, for a
  program that reaches the worker pool;
- of the bridge: an MSVC module's defs are spelled `.2A.Name` and `.7E.Name`
  (`Iyi.safe_mangling`), and are imported with the iyi convention as `*Name`
  and `~Name` are (`backend/llvm/import.iyi`, `convention_of`);
- of the typed front end (`lower/`, `semantic/`), which had not typed or
  lowered the prelude's Windows arm: a thread-local class variable is
  general-dynamic there and takes the accessor path; `ldflags:` that names
  only import libraries (`msvcrt.lib ucrt.lib vcruntime.lib`, the prelude's
  LibC) is no link line to port, because the PE linker reads none; a
  `StaticArray` sized by a constant written as a number (`UInt8[PIECE]`;
  a negative size is refused, as the hosted instantiation refuses it);
  a proc pointer (`->__iyi_win_fault(Void*)`) is lowered as its expansion,
  which stands at the pointer; and `Crystal::IYI_UNSAFE_MODULES`, the
  program's own `@[Unsafe]` modules, which the fault handler names.

`bench/native_whole_program_exercise.sh` holds the program build on every
host with two small IR modules (`windows_main.ir`: the smallest program's
image and entry, a library outside the floor, another Windows triple;
`windows_unlisted_import.ir`: an unlisted import) and six mutations that
read the image or the refusal, and on Windows with a `@windows-x86_64` row
per program and two more mutations that run hello.
`bench/selfhost_samples_exercise.sh`, `bench/selfhost_stage_one_exercise.sh`
and `bench/lib/selfhost_pipeline.sh` hold stage one and the typed
pipeline there, with `@windows-x86_64` rows of their own. Stage one refuses
an output that names a source or a module it imports, through a hard link or
a symlink too, by the volume serial number and file index Windows gives a
handle (`File.info?`, `same_file?`), as the hosted compiler does. An `-o`
name with no extension gets `.exe` there, so the stage-one gate's aliases
carry one.

### Exception funclets

The hosted front end writes raise, rescue and ensure for an MSVC target
in the C++ exception model, whose personality is `__CxxFrameHandler3`. In
the six whole-program samples that rescue, every handler has one shape:

```
rescue:      %cs = catchswitch within none [label %catch_body] unwind to caller   ; or: unwind label %outer
catch_body:  %p = catchpad within %cs [ptr @"\01??_R0PEAX@8", i32 0, ptr %slot]
             ...loads...
             catchret from %p to label %ensure_after_catch
```

An exception is a `void *` (the type descriptor `??_R0PEAX@8`), thrown by
`_CxxThrowException(ptr %slot, ptr @_TI1PEAX)`, whose throw info
`_TI1PEAX`, catchable type array `_CTA1PEAX` and catchable type
`_CT??_R0PEAX@88` the module defines with image-relative fields
(`trunc (sub (ptrtoint @x, ptrtoint @__ImageBase))`). The catchpad copies
the thrown pointer into `%slot`, the funclet returns at once, and the rescue
and a re-raise run in the parent after the `catchret`. No sample writes a
`cleanuppad`; an ensure is the defer registry, run in the parent. The
design follows what clang 21 writes for the same C++ (`try { g(); } catch
(void *p) { ... }`) for `x86_64-pc-windows-msvc`, and what the C++ runtime
reads.

**The IR.** A pad's value is a token, which the IR names by a value of type
`ptr`, as its reader and builder do (`ir/parser.iyi`, `ir/builder.iyi`); a
pad at the top of a function has the parent `none`, the null of that type.
The bridge imports `catchswitch`, `catchpad`, `cleanuppad`, `catchret` and
`cleanupret` with their parents, handlers, arguments and unwind targets
(`backend/llvm/import.iyi`).

**The funclets of a function.** Only the blocks the entry reaches count,
as LLVM removes the rest before its preparation: the hosted front end
writes a `defer`'s `catchswitch` and `catchpad` even when the guarded body
makes no call, so no `invoke` reaches them, and a function whose pads are
all unreachable has no funclet and no tables (clang writes none either).
An `invoke`'s unwind edge counts when its destination's first instruction
that is not a phi is a `catchswitch` or a `cleanuppad`, as LLVM places a
pad; a phi ahead of the pad is then refused by name (`a pad is not the
first instruction of block %rescue`), since lowering it means demoting it
to memory as LLVM's preparation does, rather than dropping the pad and
lowering the invoke as a plain call with no tables.
Each block belongs to the parent or to one
funclet: a `catchpad` or `cleanuppad` block starts a funclet, and a block
reached from it without passing its `catchret` or `cleanupret` is in it. A
`catchswitch` block is the parent's, holds only `ud2` and is entered by the
unwinder alone. The selector gives each MIR block its funclet and places
the parent's blocks first and each funclet's after them, entry first, so a
funclet is one range of the function's bytes with a row of its own in
`.pdata`, as each of clang's is.

**Values across the boundary.** The C++ runtime calls a catch funclet from
its own frame, below the throw, with the parent's frame in rdx and nothing
of the parent in any register; after the funclet returns, `RtlUnwindEx`
restores the parent's non-volatile registers from the frames it unwinds
and jumps to the continuation. So:

- an `invoke`'s block has the `catchret` targets its unwind pad can reach as
  successors for liveness, and a value live at one of them is live across
  the call: it lives in a callee-saved register or a frame slot, which is
  what the unwinder gives back. The allocator's backward walks add those
  values at the call itself, so a phi copy after the call (an invoke whose
  normal edge enters a block with phis) does not end them there, and the
  liveness rows have them come into the invoke's block even where the block
  reads them nowhere;
- a funclet reads only constants, symbols, the addresses of allocas (slots of
  the parent's frame) and its own values. A value of the parent read in a
  funclet, a value of a funclet read outside it, and a phi fed from a
  funclet are refused by name: LLVM's preparation demotes them to memory
  first, and the hosted front end writes none.

**The funclet's frame.** The parent's frame is the one above (see "The
frame"), except that its slots start at least 32 bytes above rsp, as a
funclet's do: the C++ runtime reads a catch object at displacement 0 from
the establisher frame as none and writes nothing there, so a function with
funclets whose calls need no outgoing area (an internal call of an
aggregate) still keeps the shadow space under its first alloca. Its unwind
data names no frame register, so the establisher frame
the runtime passes in rdx is the parent's rsp after its prologue, and the
parent's rbp is rdx plus `P` = `frame_size + 8 * pushes`. A funclet is
entered as clang enters one:

```
mov  [rsp + 16], rdx        the establisher frame, in the caller's shadow space: ParentFrameOffset finds it
push rbp
push <callee-saved registers the funclet writes>
sub  rsp, A                 32 bytes of shadow space, the outgoing area, the xmm saves, the parity
lea  rbp, [rdx + P]         the parent's own rbp
movaps saves
```

In a funclet a frame slot is addressed from rbp (`rbp + offset - P`), so an
alloca, a spill slot and an incoming argument are the parent's; the
outgoing area is the funclet's own, from its rsp. A `catchret` is
`lea rax, [rip + continuation]`, then the funclet's epilogue (`add rsp`,
the pops, `pop rbp`) and `ret`, in clang's order, so the epilogue ends in
`ret` as the unwinder requires of one: the runtime resumes the parent at
the address in rax. A `cleanupret` is the epilogue and `ret`.

**Unwind data.** The parent's UNWIND_INFO states `UNW_FLAG_EHANDLER |
UNW_FLAG_UHANDLER`, and after its codes the handler `__CxxFrameHandler3`
and the handler's data, the address of the function's `FuncInfo`, each
image-relative (`IMAGE_REL_AMD64_ADDR32NB`). Each funclet has the same
handler and data, and codes read back from its own prologue. The handler
is imported from ucrtbase.dll (`link/pe_imports.iyi`), as
`_CxxThrowException` is: nothing comes from vcruntime140.dll.

**The tables** (in `.xdata`, as clang's `$cppxdata$`, `$stateUnwindMap$`,
`$tryMap$`, `$handlerMap$` and `$ip2state$`):

- states are numbered as LLVM numbers them (`calculateWinCXXEHStateNumbers`):
  from each top-level pad, a catchswitch takes its try state, then the
  catchswitches nested in its try body, then one state for its handlers;
  a cleanuppad takes one. Each state's row of the unwind map names its
  parent state and, for a cleanup, the cleanup funclet;
- a try map row per catchswitch, nested ones first: its try states, its
  catch state and its handlers;
- a handler row per catchpad: the adjectives and the type descriptor (none
  for a catch-all) from the pad's arguments, the catch object's offset from
  the establisher frame (the slot's offset from the parent's rsp), the
  funclet, and ParentFrameOffset, where the funclet's prologue stored rdx:
  `16 + 8 * (1 + pushes) + A` above the funclet's rsp;
- the IP-to-state map: the function's first byte at state -1, each catch
  funclet's first byte at its handler state, and a row at the byte after the
  start of each call whose state differs from the one before: an invoke's
  call takes its pad's state, any other call the state of the code it is in.
  The runtime looks up a return address, which lies inside the call's range
  and not at its start, as LLVM's `label + 1` rows are read;
- `UnwindHelp`, an 8-byte slot of the parent's frame that the prologue sets
  to -2, as clang's does, and the runtime reads and writes.

**Data.** `trunc (sub (ptrtoint @x, ptrtoint @__ImageBase))` in an
initializer is an image-relative field with an `ADDR32NB` relocation in a
COFF object (`const_expr.iyi`); in code, and for another format, it is
refused as a difference of two symbols. A name LLVM marks with a leading
`\01` (no prefix: `\01??_R0PEAX@8`) is the object's symbol without it, so
it meets the start code's `??_7type_info@@6B@`.

**What holds it.** `bench/native_win64_eh_exercise.sh`, on every host and in
full on Windows x86_64. Every host compiles the start code and
`fixtures/native_win64_eh/eh_core.ir` natively, builds its twin (the same
module by clang) and the clang-compiled C++ half (`eh_core_cpp.cpp`), and
reads the native object back with `check_eh.py`: what this section
states (the handler and its data on every row of the function and its
funclets, the IP-to-state map, each funclet's prologue, catch or cleanup,
and its `lea rbp`, ParentFrameOffset, the UnwindHelp store); from the
funclets' code, decoded, an unwind code for every callee-saved register,
general or xmm, a funclet writes, and after each continuation's `lea` the
epilogue held to the unwind codes (an xmm restore for each save, `add rsp`
by the allocation, the pops in reverse order of the pushes); each
continuation's `lea` the first byte of a block a `catchret` continues at
(`native_cg layout` gives the blocks' offsets); each catch object's slot
read by its funclet or its continuation; tables for every IR function in
which a reached `invoke` unwinds to a pad, each try listing its
`catchswitch`'s handlers in the IR's order, and no catch object that the
IR names at displacement 0; and the normalised tables of each function
equal to clang's. `fixtures/native_win64_eh/phipad.ir` (a `catchswitch`
behind a phi) must be refused by name. Both images link through the PE
executable linker and pass `check_pe.py`; on Windows both print
`eh_core.expected` (raise and rescue in one function and across frames,
the ensure shape, a cleanup funclet, nested rescues, rescue by type, a
catch-all, a raise inside a catch funclet, exceptions crossing C++
frames with destructors both ways, a defer's unreachable pads, values
that only the unwinder's edge to a continuation placed before the invoke
keeps live, loop variables whose phi copies follow the invoke's call, one
of them read by the rescue alone, a
try nested in a catch whose funclet holds values in
callee-saved registers, three handlers by type and two of one type, where
order decides, a funclet holding a double in a callee-saved xmm register,
a catch object that is the frame's first alloca, and a catch funclet that
saves xmm6 and rbx and returns to a C++ caller) and exit 0. 32
mutations, each caught: the invoke's state one up, a try with one handler
fewer, a catch funclet's rbp 8 bytes up, a funclet without a row of the
function table, the shadow space under a function's slots dropped, the
handlers in reverse order, ParentFrameOffset without the funclet's pushes,
a funclet's general-register saves dropped and a catch object's
displacement 8 bytes off, each by the run and by the object; the `nop`
after a call that ends a function dropped, the continuations dropped from
liveness, their values dropped at the call and dropped from what comes
into the invoke's block, by the run; the last in the carried and in the
solved rows, by the code the two give; and by the
object, the funclet analysis
reading unreachable blocks (a refusal), a funclet's xmm saves dropped, the
unwind edge into a pad behind a phi ignored (`phipad.ir` compiles), the
unwind edges into a cleanuppad ignored (without clang's tables), a catch
funclet's epilogue freeing 16 bytes too many or restoring no xmm register,
a cleanup funclet's rbp 8 bytes up, and a continuation's address 4 bytes
past its block (decided on a catch-all handler). The nineteen proofs that
read the object or the code are caught on every host; the rest need Windows.

### Left for the next part

- a value or a phi across a funclet's boundary, which LLVM's preparation
  demotes to memory: refused by name, and no sample's hosted IR has one;
- `va_start`, and data imported through `__imp_`;
- the start code's naked `__chkstk` moves rsp and has no unwind row, so an
  exception raised by a stack probe's fault cannot pass through it.

## What holds it

`bench/native_amd64_codegen_exercise.sh`, on every host and in full on Linux
x86_64:

- `bench/native_amd64_codegen.floor`, exact: each `native_cg` fixture,
  retargeted, is `run-equal` (equal to its hosted twin linked by cc, and
  through the ELF executable linker with the natively compiled start code),
  `run-equal-libc` (cc only: the two that print `%g`), or `refused` with the
  refusal's text. A fixture above or below its row fails.
- `bench/fixtures/native_amd64_cg/abi.ir` against cc-compiled C in both
  directions: arguments past the register limits, every eightbyte class
  passed and returned, sret, byval, variadic al, stack alignment, and the
  callee-saved registers, which a C caller fills with sentinels.
- `wide_abi.ir` against cc-compiled C in both directions: an i128 in two
  registers, on the stack whole when one register is left, at its 16-byte
  boundary there, and returned in rax and rdx; and every i128 predicate on
  pairs whose high halves are equal.
- `atomic.ir` against its C twin: every `atomicrmw` operation, `cmpxchg`
  won and lost, and a seq_cst store, at 8, 16, 32 and 64 bits and on a
  pointer; and four threads at once on one cell through `lock xadd`, the
  program's own compare-and-exchange loop and the backend's.
- the disassembly of `atomic.ir`'s object: a `lock cmpxchg`, a `lock xadd`,
  an `xchg` and an `mfence` for each operation that asks for one, and no
  `cmpxchg` or `xadd` without the prefix. A lost update cannot be made to
  happen on demand, so the prefix is read.
- `tls_abi.ir` against cc-compiled C: each side reads and writes a
  thread-local the other defines, and three threads started by the C side
  each find the initial values.
- the eleven `x86_*` fixtures, the x86_64 twins of the `native_cg` fixtures
  whose templates are aarch64's, each run equal to its hosted twin; and
  `asm_rt.ir` against its C twin, whose templates the system assembler
  reads: the fiber context switch on a second stack, the stack and thread
  pointer reads, a rip-relative address, the stores, the register spill,
  local labels, an indirect call, `cpuid`, `xgetbv`, `roundsd` and
  `vfmadd213sd`.
- every `asm(...)` expression the tree holds under the x86_64 Linux flags
  (67 today), each given to the selector in a function of its own: all are
  assembled.
- `fpint.ir` against its C twin over libm: 491 results of the rounding
  intrinsics, `minnum`, `maxnum` and the saturating conversions, with zeros
  of both signs, halves, values at and past 2^52, the bounds of each
  integer type, infinities and NaNs.
- `hazards.ir` against its C twin: the two-address, fixed-register, flag,
  width, immediate and rip-relative cases above.
- a scan of every object for an operand below rsp.
- 24 seeds of `bench/native_amd64_gen.py` against its Python reference,
  under both allocators, at 8, 16, 32, 64 and 128 bits.
- a module for a triple no native target compiles for (wasm32, x86_64
  FreeBSD) is refused by its triple, with no object, and an x86_64 Windows
  module is a COFF object, never an ELF one.
- each switch of the jump fixtures takes the form aarch64's takes: seven
  tables with the same entry counts and lowest cases, and two compare
  chains.
- `tls_align.ir` and `tls_data.ir` against their C twins, through both links:
  thread-locals aligned to 16, 32 and 64 bytes in `.tdata` and `.tbss`, on
  the first thread and on started ones, and the PT_TLS alignment each
  executable states against the one cc states for the twin. `.tdata` and
  `.tbss` are as aligned as their most aligned global (`thread_locals.iyi`,
  shared with aarch64): they used to state 8, so the segment did too, and
  every thread's block, which the start code and the runtime's
  `IyiTlsImage` place by that field, could lie off an over-aligned
  global's boundary.
- `wide_ops.ir` against its C twin: an i128 extended from and truncated to
  8, 16 and 32 bits, unsigned division and remainder, the conversions from a
  double and a float through the runtime helpers, and a signed multiply whose
  overflow is in the cross terms.
- in `atomic.ir`, a min and a max of 8 and of 16 bits by four threads on one
  cell, which is how the loop's second round is reached: every exchange moves
  a count from the value it found to the value it stored, and no count is
  left when each stored the smaller or the larger. It takes two processors.
  And a `cmpxchg` of an i1, won and lost.
- in `asm_rt.ir`, a template with four `r` operands and a clobber it writes
  between its reads of them.
- `link_align_a.ir` and `link_align_b.ir` through the ELF executable linker:
  a byte and then a word aligned to 64 in each of `.data`, `.rodata`, `.bss`,
  `.tdata` and `.tbss`, and two functions aligned to 64 after `main`. The
  program finds its five words and two functions on their boundaries, and
  the executable says the same: its symbol table, every allocated section's
  address against the alignment its header states (`.eh_frame`'s too, after a
  `.rodata` that ends off any boundary), and a PT_TLS segment whose size in
  memory is a multiple of its alignment.
- inputs that used to end the driver in a panic, each refused by name in one
  line for x86_64 Linux and for aarch64 darwin: a hexadecimal constant of an
  integer type (`line 9: column 12: 0x1122 is a hexadecimal constant, ...`);
  an asm operand index and a tie constraint past any integer (`operand
  $1234605616436508552 has no register`); an unnamed local of twenty digits
  and one that only starts with a digit (`no unnamed value
  %99999999999999999999 in this function`); an alignment no Int32 holds, one
  that is not a power of two, and an `extractvalue` index past any integer;
  and a global aligned to 2^30 and to 2^29 bytes.
- `align_page.ir`, which asks for a page's alignment in `.data`, `.bss`,
  `.tdata` and `.text` and is compiled for both targets, and the three
  `align_over_page_*.ir`, each refused with its target's page.
- `tls_hosted.ir` against its C twin, through both links: the thread-local
  forms the hosted front end writes for x86_64 Linux, which are the asm
  statement `movq $sym@TPOFF, %reg` for a variable's offset and a load
  through `%fs` (address space 257) for the thread pointer or for the
  variable itself. Its object must not carry the function the module
  declares and never calls as an undefined symbol.
- fourteen `seg_*.ir`, each refused by name with no object: a load (plain
  and atomic) and a store (plain and seq_cst) through `%gs`, and through
  either segment a `cmpxchg`, an `atomicrmw` (the `lock xadd` form and the
  compare-and-exchange loop), `memset`, `memcpy` by its source, `memmove` by
  its destination, and the copy of a byval argument under each convention.
  Before the selector asked, each read or wrote at the pointer's bits.
- 115 mutations of the selector, the encoder, the frame, the System V walk,
  the target choice, the object's sections and symbols, the IR reader, the
  asm constraint reader, the ELF executable linker (whose mutants are
  built as `link_elf`) and the C subset (7e: the whole subset taken, none
  taken, `putchar`'s value, `malloc`'s alignment, `puts`'s count,
  `realloc(p, 0)` giving a block, `realloc`'s copy length and `realloc(NULL,
  n)`, `memcmp` signed, `calloc`'s overflow bound, a defined `malloc` with
  the subset's `realloc`, `getpid`'s and `time`'s system calls, `strchr`'s
  byte, `memset`'s result, `abs` and `labs`), each caught. The allocation
  lock is held by reading only: no gate runs two threads.

Whole programs, on a Linux x86_64 host. Each gate keeps what it holds for
darwin; the rows of this target are `<file>@linux-x86_64` in the same floor
file, read and written by that host alone:

- `bench/native_whole_program_exercise.sh`: every sample, every
  `native_whole` fixture and the parser, from the hosted compiler's IR through
  the import and `iyi-compile-native --target`, each a static ELF that runs
  equal to the hosted executable; the parser and the parser exercise agree
  with their hosted twins over the source corpus; a program that calls
  `getppid` (outside the C subset), and one that calls `pthread_create`
  itself, each link libc from their imported IR and print as the hosted
  build does; an aarch64 Linux module is refused for this target by its
  target, on every host; no host tool runs for a program that calls nothing
  beyond the C subset. The floor's own check is tried on copies each run (a
  lowered row, a program below its row, a missing row). Six mutations: the
  runtime compiled under its own target lines, the entry `main` in place of
  `_start`, a named library left off the libc link, a program's own
  `pthread_create` in its IR taken for the runtime's, the linker's symbols not
  declared for asm templates, and any Linux module taken for an x86_64 Linux
  program.
- `bench/lib/selfhost_pipeline.sh`, step 3b: the typed pipeline's 370
  fixtures, hello and parse built for the target. With the C subset, 314
  fixtures and hello run equal; one fixture stops at the link, which names
  the C function it calls (`SecRandomCopyBytes`, a darwin framework's;
  `src/compiler/lower/NEEDS.md` has the counts before the subset). A raise writes only
  the rows of the host it runs on, which the gate tries on a copy of the
  floor each run: the plain rows, the table floor and `PIPELINE.md`'s block
  are darwin's, and a cross-build on another host is held to them without
  writing them.
- `bench/selfhost_stage_one_exercise.sh`: stage one is held to its `run`
  phase, with the option, path, source-protection and library checks darwin
  runs; a program that calls C outside the C subset (`getppid`) and one whose
  lib names `z` are linked with libc and run.
- `bench/selfhost_samples_exercise.sh`: the 28 samples built by stage one, 16
  the same as the hosted build and 12 refused with darwin's diagnostics;
  three threaded programs (glibc beyond the subset, the subset only, no C)
  equal to the hosted build, each linked as the decision says; and mutations
  of the lowering's target-specific places (`IyiThread.program_calls_c?`
  answering no for a glibc caller and yes for a program with no C; the link
  decision forced static and forced to libc; the subset's `pthread_create`
  with the wrong argument or stack; the thread-local class variable accessor
  path not taken).

The whole-program gate does not build the tool for this target from the
hosted IR (the import alone takes ten minutes); `bench/native_selfcompile_exercise.sh`
builds it from source, a static executable on the C subset's threads.
