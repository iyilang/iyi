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
| addresses | `Lea` `LeaFrame` `LeaOutgoing` `LeaSym` `LoadGot` |
| memory | `Load` `Store` `LoadFrame` `StoreFrame` `StoreOutgoing` |
| frame | `PushFp` `MovFp` `SpAdjust` `ProbeSp` `SpStore` `SpLoad` `PopFp` |
| tied integer | `Add` `Sub` `And` `Or` `Xor` `Imul` `Adc` `Sbb`, the `Imm` forms, `Shl` `Shr` `Sar` and their `Imm` forms, `Neg` `Not` |
| fixed-register | `Cqo` `Idiv` `Div` `Mul1` |
| widths | `Movsx` `Movzx` |
| flags | `Cmp` `CmpImm` `Test` `Ucomi`, read by `Setcc` `Cmov` `Jcc` |
| control | `Jmp` `Jcc` `Call` `CallInd` `JmpInd` `Ret` `Ud2` |
| SSE2 scalar | `FAdd` `FSub` `FMul` `FDiv` `FSqrt` `CvtI2F` `CvtF2I` `CvtF2F` |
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
| `Mul1` (unsigned 64-bit multiply with overflow) | rax | rdx:rax, CF and OF |
| `Shl` `Shr` `Sar` by a register | count in rcx | |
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

Every argument is made first and the argument registers are loaded last, so no
argument's code runs after an earlier argument's register is written.

Symbols are position-independent: a definition's address is `lea sym(%rip)`,
an external declaration's is read from its GOT entry, and a direct call is
`call sym` with the PLT-relative relocation.

## Not supported yet

Each is refused by name, with the function, and no object is written.

| Construct | Refusal |
|---|---|
| integers over 64 bits | `an i128 value is not lowered for x86_64 yet: integers over 64 bits are a later slice` |
| `cmpxchg`, `atomicrmw` | `CmpXchg is not lowered for x86_64 yet: atomics are a later slice` |
| a seq_cst store or fence | `a seq_cst store is not lowered for x86_64 yet: atomics are a later slice` |
| thread-locals, the thread pointer | `ThreadLocalAddr is not lowered for x86_64 yet: thread-locals are a later slice` |
| a load or store of a width that is not 8, 16, 32 or 64 bits | `a load of i24 is not lowered for x86_64: its width in memory is not 8, 16, 32 or 64 bits` |
| inline asm with an `r` or `x` operand | `the asm input 'r' is not lowered for x86_64 yet: only named registers and tied operands are` |
| an asm statement outside `amd64/asm.iyi`'s list | `inline asm statement '...' is not assembled for x86_64 yet` |
| an intrinsic outside the overflow family, trap, expect, assume, donothing, memcpy, memmove, memset, sqrt, fabs, copysign | `intrinsic llvm.floor is not lowered for x86_64 yet` |
| a C result over 16 bytes without an sret parameter | `a result over 16 bytes is returned through sret` |
| exception pads | `a reachable exception pad (...) is a named error: iyi emits no exception tables` |

A switch is a compare chain; jump tables are a later slice. A load of any
ordering and a store weaker than seq_cst are plain moves, which x86's ordering
allows.

`sdiv` and `srem` of the smallest integer by -1 trap on x86_64 (`idiv` raises
#DE) where aarch64 returns the smallest integer. Both are legal: the IR calls
that overflow poison, as it does a division by zero. Only a 64-bit operation
can reach it, because a narrower one divides canonical 64-bit values.

`backend/native.iyi` and the `build` and `run` commands do not take this
target yet: `native_cg obj` and `link_elf` are how a module is compiled and
linked for it.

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
- `hazards.ir` against its C twin: the two-address, fixed-register, flag,
  width, immediate and rip-relative cases above.
- a scan of every object for an operand below rsp.
- 24 seeds of `bench/native_amd64_gen.py` against its Python reference,
  under both allocators.
- a module for a triple no native target compiles for (x86_64 Windows,
  wasm32, x86_64 FreeBSD) is refused by its triple, with no object.
- 19 mutations of the selector, the encoder, the frame, the System V walk
  and the target choice, each caught.
