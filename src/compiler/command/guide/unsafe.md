# Unsafe code and C

Ordinary iyi cannot reach raw memory. Pointers, `pointerof`, `lib` and `fun`
bindings, `asm` and `uninitialized` are refused unless the module says it is
unsafe, and why, above its `module` line.

```iyi error
module main

x = 1
p = pointerof(x)
puts p.value
```

```text
@[Unsafe(
```

```iyi program
@[Unsafe("reads and writes a local through a pointer, to show the form")]
module main

x = 1
p = pointerof(x)
p.value = p.value + 1
puts x
```

```text
2
```

Keep unsafe code in small modules with safe `pub` functions, so a reader can
check it in one place. The compiler tells you when a module marked unsafe no
longer needs the mark.

## C bindings

```iyi program
@[Unsafe("calls C's abs, which takes and returns a plain integer")]
module main

lib LibC
  fun abs(n : Int32) : Int32
end

puts LibC.abs(-3)
```

```text
3
```

Link another library with `@[Link("name")]` above the `lib`, or with
`@[Link(pkg_config: "name")]` for the flags pkg-config has. `ldflags:` takes
flags, no command in backquotes and no `$VARIABLE`. A program that names a
library is linked by the system's `cc`, or Microsoft's linker on Windows; every
other program `iyi` links itself.

`asm` takes x86-64 and arm64 instructions; what the compiler does not know can be
written by its bytes, with `.byte` or `.inst`.
