# The x86_64 Linux target of the native backend

What `compiler/native/amd64/` does, and what it refuses. The shared passes
(regalloc, the frame, mir_clean, the MIR dump, the driver) are the aarch64
backend's; they reach a target through `target.iyi` and `targets.iyi`.

## The seam

| The shared pass asks | It reads |
|---|---|
| an opcode's role, a new instruction of a role, an operand rule | `target.iyi`'s hooks, which dispatch on `MFunction#isa` (`isa_aarch64` 0, `isa_amd64` 1) |
| the registers to allocate, to spill through, to save | `MFunction#regs`, a `RegFile` (`mir.iyi`) built by the `TargetDesc` and set by the selector |
| a register's name | `register_name(isa, reg)` |
| the description, the selector, the encoder | `targets.iyi`: `target_desc`, `select_mir`, `encode_mir` |

`target_desc` gives a module whose triple names x86_64 Linux the System V
description (`amd64/abi.iyi`) and one that names aarch64 darwin or Linux
aarch64's. Any other triple is refused by name (`no native target for
x86_64-pc-windows-msvc`): nothing falls back to another target's code.

## The MIR opcodes (`amd64/opcodes.iyi`, `XOp`)

Integers are canonical in a 64-bit register, as on aarch64: a value under
64 bits is sign-extended from its width, and i1 is 0 or 1. So every integer
operation is 64-bit, and the result of one that can leave the width is
normalised (`Movsx`, or `AndImm 1` for i1).

| Group | Opcodes |
|---|---|
| copies and constants | `Mov` `MovF` `MovToF` `MovFromF` `MovImm` |
| addresses | `Lea` `LeaFrame` `LeaOutgoing` `LeaSym` `LoadGot` `LoadTp` `LeaTpOff` |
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
internal convention passes it as its two leaves, like any other pair.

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
switch with at least four cases, of which at least 40 percent of the values
from the lowest to the highest are cases, indexes a table. Every other switch
is a compare chain. The table form:

```
sub  index, low                the value less the lowest case
cmp  index, span - 1
ja   default                   unsigned: below the lowest case is above
lea  base, [rip + table]       LeaTable
jmp  [base + index * 8]        JmpTable
```

The entries are the 8-byte block addresses the shared driver writes (the
function's symbol plus the block's offset), in `.data.rel.ro`: they are
relocated addresses, so the section is writable until the loader, or the
start code, has slid them. A hole in the range is an entry for the default.

## Inline asm and naked functions

The dialect is AT&T. `amd64/asm.iyi` assembles the statements the tree's own
templates are written in on x86_64 Linux, which `asm/inventory.iyi` lists
(the system calls, the fiber context switch, the stack and thread pointer
reads, the register spill, the signal return and thread trampolines, the
processor tests and the SSE4.1 and FMA statements of `float.iyi`):

| Statements | Operands |
|---|---|
| `syscall` `ret` `retq` `hlt` `ud2` `nop` `pause` `mfence` `cpuid` `xgetbv` | none |
| `movq` | two 64-bit registers; an immediate or a register to a register or to memory; memory to a register |
| `movb` | an immediate or a byte register to memory; memory to a byte register |
| `leaq` | memory to a register |
| `pushq` `popq` | a 64-bit register |
| `addq` `subq` `andq` `orq` `xorq` `cmpq` | an immediate or a register, to a register |
| `testq` | two registers |
| `call` `callq` `jmp` | a symbol (rel32 with the branch relocation), or `*%reg` |
| `jmp` and the conditional jumps | a numeric local label, `1f` or `1b`; `1:` defines one |
| `movups` | memory to an xmm register, or an xmm register to memory |
| `roundsd` | an immediate and two xmm registers |
| `vfmadd213sd` `vfmadd213ss` | three xmm registers |

Memory is `disp(%base)`, `symbol(%rip)` (a pc-relative relocation),
`disp(%rip)`, `%fs:disp` or `%gs:disp`.

| Operand constraint | What the selector does |
|---|---|
| `{reg}`, a general or an xmm register | an input is moved in before the template, an output out after it |
| `r`, `x` | a virtual register of the instruction; the encoder writes the register the allocator chose into the template (`$N`) |
| a number | the input is copied into that output's register first |
| `~{reg}` | a physical definition with no value; a callee-saved one is saved by the frame |
| `~{memory}` `~{cc}` `~{dirflag}` `~{fpsr}` `~{flags}` | nothing |

A spilled `r` or `x` operand is reloaded through a scratch register, and
there are two of each class. A template with more `r` or more `x` operands
than that gives each one a fixed caller-saved register that no constraint
and no clobber of the call names, so nothing is left to spill
(`vfmadd213sd $3, $2, $0` has three). A naked function is its template and
nothing else: no prologue, no epilogue, no operands.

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
| i128: an integer-to-float conversion, a cast other than an extension or a truncation, a switch, an atomic access | `SIToFP on an i128 is not lowered for x86_64` |
| an atomic operand that is not an integer or a pointer of 8, 16, 32 or 64 bits | `atomicrmw of float is not lowered for x86_64: an atomic operand is an integer or a pointer of 8, 16, 32 or 64 bits` |
| `atomicrmw` with a floating-point operation | `atomicrmw fadd is not lowered for x86_64` |
| a thread-local whose model is not local-exec | `thread-local tv has the InitialExec model; x86_64 Linux lowers only the local-exec model` |
| `threadpointer` of another target's register | `threadpointer 1 is not read on this target: x86_64 Linux reads %fs` |
| a load or store of a width that is not 8, 16, 32 or 64 bits | `a load of i24 is not lowered for x86_64: its width in memory is not 8, 16, 32 or 64 bits` |
| an asm statement outside the list above (every aarch64 template is one) | `inline asm statement 'yield' is not assembled for x86_64` |
| an asm operand the assembler does not read | `inline asm statement 'add x0, x0, #7' is not assembled for x86_64: an operand is not a register, an immediate or a memory reference this assembler reads` |
| an asm constraint or clobber that names no x86_64 register | `clobber 'x19' is not an x86_64 register the native backend maps` |
| an asm operand over 64 bits, or in the other register file from its value | `the asm output '=x' is in the other register file from its value` |
| the Intel asm dialect; asm that may unwind | `the Intel asm dialect is not lowered for x86_64 yet` |
| any access through `%gs` (address space 256), and any through `%fs` (257) but a load: a store, `cmpxchg`, `atomicrmw`, `memset`, `memcpy`, `memmove`, the copy of a byval argument | `atomicrmw through a pointer in address space 256 is not lowered for x86_64` |
| a global, a thread-local or a function aligned past a page (4096 bytes) | `over: an alignment of 32768 bytes is more than a page of the target, which is 4096: an image is loaded on a page boundary, and nothing in it is placed on a larger one` |
| an intrinsic outside the overflow family, trap, expect, assume, donothing, memcpy, memmove, memset, sqrt, fabs, copysign and the ten above (aarch64 lowers the same list) | `intrinsic ctpop is not lowered for x86_64 yet` |
| `frem`, which aarch64 does not lower either | `FRem is not lowered for x86_64` |
| a C result over 16 bytes without an sret parameter | `a result over 16 bytes is returned through sret` |
| exception pads | `a reachable exception pad (...) is a named error: iyi emits no exception tables` |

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

`backend/native.iyi`, `iyi-compile-native --target x86_64-unknown-linux-gnu`
and stage one's `build` and `run` on a Linux x86_64 host take this target.
darwin stays `iyi-compile-native`'s default, and IR for the other target is
refused by its target (`the module's target is not aarch64-apple-darwin`).

A program is three objects, and a fourth when it calls C, linked in memory by
`link/elf_exe.iyi` with the entry `_start` (`driver.iyi`:
`native_program_objects`, `link_native_objects`):

| Object | From |
|---|---|
| the start code | `rt/start_linux_x86_64.ir`, carried as `rt/start_linux_amd64_text.iyi` (`bench/lib/gen_runtime.py --check` holds the copy to the file). The names differ on purpose: a module path cannot hold `x86_64` (the module path rule), so the module that carries the text takes `amd64`, this backend's directory name, and the IR file keeps the target's, as `start_linux_aarch64.ir` does |
| the program | its module |
| the runtime | `rt/builtins.ir`, with its two target lines rewritten to the program's: the helpers are plain IR and name no target anywhere else |
| the C subset | `rt/libc_linux_x86_64.ir`, carried as `rt/libc_linux_amd64_text.iyi`: only the functions the other objects leave undefined and none defines (`libc_subset_object`) |

The executable is a static ELF that loads nothing: no interpreter, no dynamic
section, no libc. The prelude issues raw system calls on Linux (SPEC III.9),
so there is nothing to link. Two things follow, and both are refusals by
name, with nothing written:

- a library named for the program (`@[Link]`, or a line of `<p.ir>.imports`)
  is refused: `the program links the library z, and an x86_64 Linux program
  links none: it is a static executable with no libc`;
- a program that calls a C function outside the C subset is refused at the
  link by the function's name: `undefined symbol getppid, referenced from
  object 1`.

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
the same three objects as before, byte for byte. The iyi prelude names none
of them on Linux, so no sample or std program changes; a program that
declares one of them in its own `lib` now links and runs on Linux instead of
being refused. Output is unbuffered and memory is never reused; what a
program can observe against glibc, and why each difference is one C leaves
to the implementation or undefined, is listed at the top of the IR file, and
`bench/native_amd64_codegen_exercise.sh` (7e) runs each function against cc
and glibc. A function joins only when a program a gate builds calls it, with
its comparison against glibc in 7e.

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

And from the typed front end (`lower/`): a thread-local class variable takes
the accessor path darwin takes, and `IyiThread.program_calls_c?` folds to no,
since a program that calls C does not link.

## Win64, not selectable yet

`amd64/abi.iyi` carries the Win64 tables (`x86_64_target(true)`,
`win64_by_value`, `win64_slot`, the callee-saved list), and `target_desc`
refuses an x86_64 Windows triple. Two things are missing, and whoever makes
the target selectable has to do both in the same change:

- **There is no Win64 argument walk.** `win64_by_value` and `win64_slot` say
  where one argument goes; nothing assigns a call with them. The selector
  calls `sysv_assign_call` and `sysv_assign_return` for every C call, which
  is wrong for Win64's positional slots, shadow space and by-reference
  aggregates.
- **A callee-saved xmm register is saved as 8 bytes.** `frame.iyi` marks a
  callee-saved floating-point register's save and restore (`m.fp`), and
  `encode_fn.iyi`'s `store` and `load` write them with `movsd`. System V has
  no callee-saved xmm register, so this is never reached there. Win64 keeps
  the low 128 bits of xmm6..xmm15 across a call: the save slot must be 16
  bytes, 16-byte aligned, and written with `movaps` or `movups`.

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
- a module for a triple no native target compiles for (x86_64 Windows,
  wasm32, x86_64 FreeBSD) is refused by its triple, with no object.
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
- 101 mutations of the selector, the encoder, the frame, the System V walk,
  the target choice, the object's sections and symbols, the IR reader, the
  asm constraint reader, the ELF executable linker (whose mutants are
  built as `link_elf`) and the C subset (7e: the whole subset taken, none
  taken, `putchar`'s value, `malloc`'s alignment, `puts`'s count,
  `realloc(p, 0)` giving a block), each caught.

Whole programs, on a Linux x86_64 host. Each gate keeps what it holds for
darwin; the rows of this target are `<file>@linux-x86_64` in the same floor
file, read and written by that host alone:

- `bench/native_whole_program_exercise.sh`: every sample, every
  `native_whole` fixture and the parser, from the hosted compiler's IR through
  the import and `iyi-compile-native --target`, each a static ELF that runs
  equal to the hosted executable; the parser and the parser exercise agree
  with their hosted twins over the source corpus; a named library and a
  program that calls `getppid` (outside the C subset) are each refused by name; an aarch64 Linux
  module is refused for this target by its target, on every host; no host
  tool runs. The floor's own check is tried on copies each run (a lowered
  row, a program below its row, a missing row). Five mutations: the runtime
  compiled under its own target lines, the entry `main` in place of `_start`,
  a named library not refused, the linker's symbols not declared for asm
  templates, and any Linux module taken for an x86_64 Linux program.
- `bench/selfhost_pipeline_exercise.sh`, step 3b: the typed pipeline's 370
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
  runs, and a program that calls C outside the C subset (`getppid`) refused by the symbol's name.
- `bench/selfhost_samples_exercise.sh`: the 28 samples built by stage one, 16
  the same as the hosted build and 12 refused with darwin's diagnostics, and
  two mutations of the lowering's target-specific places
  (`IyiThread.program_calls_c?` answering yes; the thread-local class
  variable accessor path not taken).

The tool does not build itself for this target: `compile_native.iyi` calls C
through a lib block of its own, so its IR is refused at the link like any
program that does.
