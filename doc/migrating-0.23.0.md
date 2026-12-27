# Moving from 0.22.0 to 0.23.0

From 0.23.0 on, `iyi` is the compiler written in iyi. The one you have used so
far, built on Crystal and LLVM, is installed beside it as `iyi-hosted`. Both
read the same source, the same library and the same `iyi.mod`.

Most programs need no change. In our own 17 repositories 11 lines had to
change, in four of them, all for one rule: [mixed integers](#two-integer-types-in-one-operation).

## The short way

1. Install over the old version; the installers are the same two lines. Your
   projects and `~/.cache/iyi` can stay.
2. Using iyi-pg? `iyi get github.com/iyilang/pg@v0.6.1`. Version 0.6.0 does not
   compile with 0.23.0; 0.6.1 compiles with both.
3. Run `iyi check`, change what it names, then `iyi test`.
4. Stuck on something? `iyi-hosted build app.iyi` compiles it with the other
   compiler, and `IYI_VERSION=0.22.0` in front of `sh` installs the old release
   again. Both are tested, in both directions. Then please
   [open an issue](https://github.com/iyilang/iyi/issues) with the program.

## What gets better

- **No toolchain needed.** `iyi` links a program itself: no LLVM, no C compiler,
  and on Windows no Visual Studio. Only a program that binds a C library still
  needs `cc`, or Microsoft's linker on Windows.
- **`--release` builds take a fraction of the time**, and programs are smaller:

  | Processor time, Linux | 0.22.0 | 0.23.0 |
  |---|---|---|
  | `hello`, `--release` | 7.5 s | 0.9 s |
  | a small web app, `--release` | 164 s | 25 s |
  | `hello`, first build | 0.84 s | 0.55 s |
  | a small web app, first build | 14.5 s | 9.2 s |
  | `hello`, one edit | 0.37 s | 0.57 s |
  | a small web app, one edit | 4.8 s | 9.8 s |
  | a small web app, `iyi check` | 2.3 s | 4.2 s |
  | size of `hello`, plain / `--release` | 452 / 529 KB | 353 / 241 KB |

  <!-- 27 December, a busy machine, best of five, d42948afd0: measured again on a quiet one before the release -->

- **`iyi check` and a build after one edit cost more processor time**, as the
  table says: `iyi-hosted` keeps LLVM's objects and links them again, `iyi`
  writes the program anew. It uses more cores, so you wait less than the numbers
  suggest. A build with nothing changed is skipped by both.
- **`iyi build --target`** writes programs for Linux, macOS and Windows from any
  of the three.
- **A program built on a Mac starts on macOS 14.4 and later.** With 0.22.0 it asked
  for the macOS of the Mac that built it, unless `MACOSX_DEPLOYMENT_TARGET` was
  set. `iyi-hosted` still builds that way.
- **`iyi test --cached`** skips tests whose inputs are unchanged;
  `--explain` says why one ran. A test that reads a file, the clock or the
  network runs every time.
- **`iyi lsp`** answers while it searches a workspace, and finds references in
  a `case`, an interpolation and a macro's arguments.

## What 0.22.0 builds and 0.23.0 refuses

Each refusal names the line, and most say what to write. "Refused by both"
means that `iyi-hosted` refuses it too; the others it still builds.

### Two integer types in one operation

Refused by both. The result used to take the type on the left, so `2 * big`
could overflow where `big * 2` did not.

<!-- old: 6 | new: refused: integer operands of different types | hosted: refused: integer operands of different types -->
```iyi
def total(sizes : Array(Int32)) : Int64
  sum = 0_i64
  sizes.each { |n| sum += n }
  sum
end

puts total([1, 2, 3])
```

Convert one of them: `sum += n.to_i64`. A number written without a suffix takes
the other side's type by itself.

<!-- old: 6 | new: 6 | hosted: 6 -->
```iyi
def total(sizes : Array(Int32)) : Int64
  sum = 0_i64
  sizes.each { |n| sum += n.to_i64 }
  sum
end

puts total([1, 2, 3])
```

### Comparing two number types without their module

Refused by both. 0.22.0 answered `false`.

<!-- old: false | new: refused: `==` of UInt32 and Int64 is in `std/int` | hosted: refused: is in `std/int` -->
```iyi
port = 443_u32
puts port == 443_i64
```

`import std/int`, or `std/float` for `Float32`, and the answer is `true`.

### A closure that reads a variable which may be nil by then

The task may run after the loop has ended, when `line` is nil. 0.22.0 built this
and the program could die.

<!-- old: died | new: refused: line can be nil here | hosted: died -->
```iyi
group do |g|
  while line = STDIN.gets
    g.spawn { puts line.size }
  end
end
```

Start the task in a def that takes the line, or loop with `loop do`, whose block
has its own variables each turn. **Do not copy the line inside the `while`**: a
`while` has one copy for all its turns, and every task would read the last line.

<!-- old: 4,6 | new: 4,6 | hosted: 4,6 -->
```iyi
private def report(g, line : String) : Nil
  g.spawn { puts line.size }
end

group do |g|
  while line = STDIN.gets
    report(g, line)
  end
end
```

### State that two threads could change at once

`g.spawn(unit: :new)` and `IyiThread.start` refuse a class variable that is
written after its start value, also when it is reached through `self.hit`. Use an
`Atomic`, or a `Mutex` from `std/mutex`.

<!-- old: 1 | new: refused: reaches the class variable `@@hits` | hosted: 1 -->
```iyi
class Counter
  @@hits : Int32 = 0

  def self.hit : Nil
    @@hits += 1
  end

  def self.hits : Int32
    @@hits
  end
end

group { |g| g.spawn(unit: :new) { Counter.hit } }
puts Counter.hits
```

<!-- old: 1 | new: 1 | hosted: 1 -->
```iyi
class Counter
  @@hits : Atomic(Int32) = Atomic.new(0)

  def self.hit : Nil
    @@hits.add(1)
  end

  def self.hits : Int32
    @@hits.get
  end
end

group { |g| g.spawn(unit: :new) { Counter.hit } }
puts Counter.hits
```

A lock that guards a list others can still reach by name is refused too. Give it
a copy: `Mutex.new { Rows.all.dup }`.

<!-- old: 1 | new: refused: so the lock does not guard it | hosted: 1 -->
```iyi
import std/mutex::{Mutex}

class Rows
  @@all : Array(Int32) = [1]

  def self.all : Array(Int32)
    @@all
  end
end

safe = Mutex.new { Rows.all }
safe.lock { |rows| puts rows.size }
```

### A `@[ThreadLocal]` variable that holds an object

The collector does not look into a thread's own memory, so the object could be
freed while in use. Numbers, `Bool`, `Char`, enums and structs of them stay.

<!-- old: ada | new: refused: may hold a reference | hosted: ada -->
```iyi
class Names
  @[ThreadLocal]
  @@last : String = ""

  def self.last=(name : String) : Nil
    @@last = name
  end

  def self.last : String
    @@last
  end
end

Names.last = "ada"
puts Names.last
```

### Commands in `ldflags:`

`iyi` starts no command and reads no shell variable while it links. Write
`@[Link(pkg_config: "sqlite3")]` for a library's flags and a path in full
instead of `$HOME`, or build with `iyi-hosted`.

<!-- old: 3.0000000000000004 | new: refused: which is refused | hosted: 3.0000000000000004 -->
```iyi
@[Unsafe("calls the C library's cbrt")]
module cube

@[Link(ldflags: "`echo -lm`")]
lib LibM
  fun cbrt(x : Float64) : Float64
end

puts LibM.cbrt(27.0)
```

### Rarely met

| What | What to write |
|---|---|
| `asm` with an instruction `iyi` does not know (`rdtsc`, `popcnt`, ...) | build with `iyi-hosted` |
| `mutex.@value`, or setting a field such as `@size` in a subclass of `Array` | the type's methods, or `@[Unsafe("why")]` above the module |
| a `defer` that writes one variable in a loop and again after it, with another type | let a def answer the value: `defer v = after(k)` |
| `-Dgc_none`, `-Dgc_boehm`, `-Dheap_partitions`, `--debug`, `--crystal`, `bind`, `migrate`, `run --sandbox`, `--emit llvm-ir`, other targets | nothing: `iyi` hands these to `iyi-hosted` |

## Same program, another answer

These build with both releases and print something else. Most were faults.

| Program | 0.22.0 | 0.23.0 | `iyi-hosted` 0.23.0 |
|---|---|---|---|
| `[1] == [1_i64]` | `false` | `true` | `true` |
| `x = (1..3).each { \|i\| break i if i > 20; i * 100 }`, no `break` taken | `300` | `nil` | `nil` |
| `h[-1] = "a"; h[-1_i64]?` in a `Hash(Int32 \| Int64, String)` | `nil` | `"a"` | `"a"` |
| `[9, 9.0].uniq.size` | `2` | `1` | `1` |
| `{:a => 1}` printed | `{a => 1}` | `{:a => 1}` | `{:a => 1}` |
| `(-1.0 / 0.0).infinite?` with `std/float` | `-1` | `true` | `true` |
| `b = "out"; keep { \|(a, b)\| ... }`, then `b` | `in` | `out` | `in` |
| `def f(x : Int32 \| Array(Int32))` written twice | `the first` | `the second` | `the first` |
| a field's start value `@id = next_id` in a generic subclass, first object | `2` | `1` | `2` |
| `shape.show(v, v.move(7))`, `v` a struct, two classes of shape | `8 and 8` | `1 and 8` | `8 and 8` |
| `if x.nil? && (x = 7)`, then `x + 1` | dies | `8` | dies |
| a `@[ThreadLocal]` number worked out at the start, on another thread | `0` | `5` | `0` |

- **Tasks that share a counter.** A plain `g.spawn` whose block changes a class
  variable now runs on its spawner's thread: the count is right, and the work is
  not parallel. `iyi check --explain-spawn` lists where each task runs.
- **`iyi-daemon` is not in the release any more.** It served the old compiler's
  builds; an update removes it.
- **Printed symbols** show their colon: `{:a => 1}`, not `{a => 1}`. A test that
  compares printed output may need the new text.

## Known faults

**A variable that first gets its value inside a `while`** can be read wrongly
when an earlier turn left another type in it. 0.22.0 has the same fault.

<!-- old: died | new: died | hosted: died -->
```iyi
k = 0
while k < 2
  k += 1
  late = "s" if k == 3
  puts late.inspect
  late = 5
end
```

Give it a value before the loop:

<!-- old: nil,5 | new: nil,5 | hosted: nil,5 -->
```iyi
k = 0
late = nil
while k < 2
  k += 1
  late = "s" if k == 3
  puts late.inspect
  late = 5
end
```

**A block whose type is written wider than what it is given** has the written
type inside, so an overload for the narrower one is not chosen.

<!-- old: cats | new: animals | hosted: cats -->
```iyi
class Animal
end

class Cat < Animal
end

def give(& : Animal -> T) : T | Nil forall T
  yield Cat.new
end

def name(x : Array(Cat)) : String
  "cats"
end

def name(x : Array(Animal)) : String
  "animals"
end

give { |a| puts name([a]) }
```

Write the type where it matters: `name([a.as(Cat)])`.

## `iyi` and `iyi-hosted`

| | `iyi` | `iyi-hosted` |
|---|---|---|
| Written in | iyi | Crystal, with LLVM inside |
| Needs | nothing | `cc`; on Windows the Visual C++ build tools |
| You call it | always | when `iyi` hands it a command, or to compare |

`iyi --debug` says so when it hands a build over: a plain build has the lines a
breakpoint and a backtrace need, and `iyi-hosted` adds the variables. If a program
behaves differently under the two, that is a bug we want to hear about.
