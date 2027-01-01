# Moving from 0.22.0 to 0.23.0

From 0.23.0 on, `iyi` is the compiler written in iyi. The one you have used so
far was built on Crystal and LLVM, and is not in the release any more. The new
one reads the same source, the same library and the same `iyi.mod`; what it does
not do is listed under [What 0.23.0 leaves out](#what-0230-leaves-out).

Most programs need no change. Our own 17 repositories need none, and their
released versions compile as they are (iyi-jwt and iyi-redis 0.1.0 do not, with
0.22.0 neither). Of 27 other public projects that build
with 0.22.0, 20 need none either. The rest need 1 to 10 lines, or a newer version
of a library, nearly always for [mixed integers](#two-integer-types-in-one-operation).

## The short way

1. Install over the old version; the installers are the same two lines. Your
   projects and `~/.cache/iyi` can stay.
2. Run `iyi check` on your program's main file (`iyi check app.iyi`), change
   what it names, then `iyi test`. When it names a line in a library, `iyi get`
   that library's newest version.
3. Stuck on something? `IYI_VERSION=0.22.0` in front of `sh` installs the old
   release again; with `IYI_PREFIX="$HOME/iyi-0.22"` too it stands beside the new
   one. What you change for 0.23.0 builds with 0.22.0 as well. Then please
   [open an issue](https://github.com/iyilang/iyi/issues) with the program.

**If you stay on 0.22.0 on Linux x86-64:** build a program whose tasks run on
more than one core (`spawn(unit: :new)`) without `--release`. A collection could
free an object such a task still used: 3 of 40 programs written to try it gave a
wrong number, without a message. Without `--release` all runs were right, and
0.23.0 has it repaired.

## What gets better

- **No toolchain needed.** `iyi` links a program itself: no LLVM, no C compiler,
  and on Windows no Visual Studio. Only a program that binds a C library still
  needs `cc`, or Microsoft's linker on Windows.
- **`--release` builds take a fraction of the time**, and on Linux programs are
  smaller:

  | Seconds you wait, Linux (Intel Core i5-14400F) | 0.22.0 | 0.23.0 |
  |---|---|---|
  | `hello`, `--release` | 2.1 | 0.55 |
  | 618 lines, `--release` | 4.4 | 1.4 |
  | iyi-web's `json_api` example, `--release` | 13.6 | 8.8 |
  | the same, processor time | 143 | 21 |
  | 618 lines, first build | 0.47 | 0.46 |
  | `json_api`, first build | 2.4 | 2.1 |
  | 618 lines, build after one edit | 0.33 | 0.40 |
  | `json_api`, build after one edit | 1.7 | 1.8 |
  | 618 lines, `iyi check` | 0.20 | 0.26 |
  | `json_api`, `iyi check` | 1.22 | 1.32 |
  | iyi-web's `hello` example, `iyi check` | 1.21 | 1.29 |
  | size of `samples/iyi/hello.iyi`, plain / `--release` | 454 / 529 KB | 344 / 242 KB |

  <!-- 31 December, 16 threads, nothing else running, least of seven (`--release`: of five), t23-rc2 91213405c8; the size row: 1 January, f472c19b1d -->

  On Windows `--release` programs are larger than 0.22.0's: `hello` 181 KB for
  164, iyi-metric 899 for 704, kilim's `bench/core` 1,654 for 1,187. Without a
  flag they are 3 to 22% smaller. On Linux they are smaller both ways, with
  `--release` about half.

- **`iyi check` takes longer**, up to 1.4 times as long as with 0.22.0 on what
  was measured: 1.05 to 1.15 on a hello and on iyi-web's examples
  (`sessions_and_csrf` 1.23 s → 1.39 s), 1.3 on a 618-line program and 1.25 to
  1.4 on kilim's (`smoke_access` 1.46 → 2.04 s). 0.22.0 was compiled by
  LLVM and kept the machine code LLVM had made; this compiler is compiled by
  itself. A build with nothing changed is skipped by both, in about 0.01 s.
- **Some programs run slower.** 0.22.0's code was optimized by LLVM. Measured
  with `--release` on the 26 programs of iyi-metric and the 57 cases of kilim
  0.36.0's `bench/core`, 0.23.0's time over 0.22.0's, geometric means:

  | `--release` | iyi-metric | kilim `bench/core` |
  |---|---|---|
  | Windows 11, AMD Ryzen AI 9 465 | 1.04 | 1.08 |
  | Windows virtual machine | 0.94 | 1.11 |
  | Linux virtual machine on a loaded host | 1.10 | 0.95 |

  The worst on the first machine: a relayout of a 10,000-paragraph Markdown view
  1.63 times as long, binary trees 1.54, a sort by number of a 10,000-row table
  1.36 and a relayout after a resize about 1.3; reverse complement of DNA 1.21
  there and 1.52 on Linux. Big-number, password and cryptography code has more
  ground to make up, and `std/big` is close to 0.22.0's instruction counts.
  Measure yours before you move a program that has to be fast.

  Built without flags, the same programs take 0.59 to 0.86 of 0.22.0's time
  (geometric means, a Windows and a Linux virtual machine).

  <!-- 1 January, medians of three to five rounds (one for iyi-metric without a flag on the Windows virtual machine), t23-rc2 0b26cda294; optimizer changes made after it are not in these numbers -->

- **`iyi build --target`** writes programs for Linux, macOS and Windows from any
  of the three.
- **A program built on a Mac starts on macOS 14.4 and later.** With 0.22.0 it asked
  for the macOS of the Mac that built it, unless `MACOSX_DEPLOYMENT_TARGET` was
  set.
- **`iyi test --cached`** skips tests whose inputs are unchanged;
  `--explain` says why one ran. A test that reads a file, the clock or the
  network runs every time.
- **`iyi lsp`** answers while it searches a workspace, and finds references in
  a `case`, an interpolation and a macro's arguments.

## What 0.22.0 builds and 0.23.0 refuses

Most refusals name the line and say what to write. One about `ldflags:` or
`asm` quotes the text instead of naming a line.

### A closure that reads a variable the loop assigns again

What you are most likely to meet: of 2,900 ordinary programs written to try this
release, 4 were refused here. A task or a proc reads the variable when it runs,
and by then the `while` has moved on. This program should print 0, 2 and 4;
built with 0.22.0 it prints `0 0 0` or `2 0 0`, another answer each time. With
`while line = lines.pop?` such a program can also die.

<!-- old: not: 0,2,4 | new: refused: job is (Cancelled | ChannelClosed | Int32) here: the closure reads it when it runs -->
```iyi
jobs = Channel(Int32).new(4)
group do |g|
  g.spawn { 3.times { |i| jobs.send(i) }; jobs.close }
  while (job = jobs.receive).is_a?(Int32)
    g.spawn { puts job * 2 }
  end
end
```

Make the task in a def that takes the job, or loop with `loop do`, whose block
has its own variables each turn. **Do not copy the job inside the `while`**: a
`while` has one copy for all its turns, and every task would read the last job.

<!-- old: sorted: 0,2,4 | new: sorted: 0,2,4 -->
```iyi
private def twice(g, job : Int32) : Nil
  g.spawn { puts job * 2 }
end

jobs = Channel(Int32).new(4)
group do |g|
  g.spawn { 3.times { |i| jobs.send(i) }; jobs.close }
  while (job = jobs.receive).is_a?(Int32)
    twice(g, job)
  end
end
```

### A field that starts as a constant marked `@[SafeReach]`

The mark promises that nothing writes the constant once tasks run. A field that
starts as the constant itself is a second name for the same array, and a write
through the field would change it for everybody. 0.22.0 refused this inside
`initialize` and let it pass as a field's default.

<!-- old: 789516 | new: refused: @[SafeReach] on `COLOURS` is refused -->
```iyi
@[SafeReach("filled before the first task, then only read")]
COLOURS = [0x0C0C0C, 0xCCCCCC]

class Screen
  @colours : Array(Int32) = COLOURS

  def back : Int32
    @colours[0]
  end
end

puts Screen.new.back
```

Give the field an array of its own: `@colours : Array(Int32) = COLOURS.dup`.

<!-- old: 789516 | new: 789516 -->
```iyi
@[SafeReach("filled before the first task, then only read")]
COLOURS = [0x0C0C0C, 0xCCCCCC]

class Screen
  @colours : Array(Int32) = COLOURS.dup

  def back : Int32
    @colours[0]
  end
end

puts Screen.new.back
```

### Two integer types in one operation

The result takes the type on the left, as with 0.22.0, and almost every such line
is as it was: `big + 2`, `sum += n`, `2_u64 * list.size`. Two kinds are refused
now:

- **The right side is the wider type.** `n * big` overflows where `big * n` does
  not.
- **`|`, `&`, `^`, `&+`, `&-` and `&*` between a signed and an unsigned
  number.** There -1 became 4294967295 without a word.

<!-- old: 12 | new: refused: integer operands of different types -->
```iyi
def bytes(width : Int32, rows : Int64) : Int64
  (width * rows).to_i64
end

puts bytes(4, 3_i64)
```

Convert one of them. The message names the conversions. `iyi fix FILE` writes
one only where the new line answers what 0.22.0 answered, value, type and
overflow. For `+`, `-` and `*`, and for `&` where the left side has no sign, it
computes in the right side's wider type and converts the answer back:
`(n.to_i64 + big).to_i32`, and `total = (total.to_i64 + big).to_i32` for
`total += big`. For `/` it writes the right side as a float (`a / b.to_f`).
Every other case it leaves to you: there a conversion could change the answer.
So it does for `a += b` where writing `a` twice would run something twice, for
a method that takes several types or a block, or that a subclass or an
including type has too, for an expression of several lines, where a loop, a
block or a proc gives a variable a wider type later, where the program has a
method of its own that the line would reach (`def /(other : Int64)` on
`Int32`), where the line is given to a macro, and in every file whose `module`
line names a module other than `main`, or that declares something `pub`, since
other files can import it. `iyi
check -f json` and the editor offer no conversion. A number
written without a suffix takes the other side's type by itself.

<!-- old: 12 | new: 12 -->
```iyi
def bytes(width : Int32, rows : Int64) : Int64
  width.to_i64 * rows
end

puts bytes(4, 3_i64)
```

### Comparing two number types without their module

0.22.0 answered `false` to `==`, and `true` to `!=`.

<!-- old: false | new: refused: `==` of UInt32 and Int64 is in `std/int` -->
```iyi
port = 443_u32
puts port == 443_i64
```

`import std/int`, or `std/float` for `Float32`, and the answer is `true`.

### State that two threads could change at once

`g.spawn(unit: :new)` and `IyiThread.start` refuse a class variable that is
written after its start value, also when it is reached through `self.hit`. Use an
`Atomic`, or a `Mutex` from `std/mutex`.

The check also looks behind a field typed as a trait or a module now: what the
block takes along is refused when one of the types that implement the trait holds
something that is not safe to share, as an `Array` that is written. 0.22.0 let
it pass. The message follows the fields down to the one it is about.

<!-- old: 1 | new: refused: reaches the class variable `@@hits` -->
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

<!-- old: 1 | new: 1 -->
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

The same check reads `std/http`'s server, also with
`Server.serve(listener, workers: 1)`: there the handler runs on one thread, but
a class variable that it, or a socket the listener accepts, writes is refused
all the same. 0.22.0 took it. Use an `Atomic` or a `Mutex`. A method of a class
the program never makes, nor a subclass of it, writes nothing and is not asked.

A lock that guards a list others can still reach by name is refused too. Give it
a copy: `Mutex.new { Rows.all.dup }`.

<!-- old: 1 | new: refused: so the lock does not guard it -->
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

<!-- old: ada | new: refused: may hold a reference -->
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
instead of `$HOME`.

<!-- old: 3.0000000000000004 | new: refused: which is refused -->
```iyi
@[Unsafe("calls the C library's cbrt")]
module cube

@[Link(ldflags: "`echo -lm`")]
lib LibM
  fun cbrt(x : Float64) : Float64
end

puts LibM.cbrt(27.0)
```

### An `llvm.` function in a `lib`

0.22.0 handed any such name to LLVM. `iyi` writes these itself:

- everywhere: the overflow operations, counting and reversing bits, byte swaps,
  `fshl` and `fshr`, `abs`, `smax` and its kind, saturating `add` and `sub`,
  `memcpy`, `memmove` and `memset`, the mathematics, `lrint` and `lround`,
  `expect`, `assume`, `prefetch`, `trap`, `debugtrap`, `ubsantrap`,
  `readcyclecounter`, `stacksave` and `stackrestore`;
- on x86-64: `pause`, the three fences, `clflush`, `rdtsc`, `rdtscp`, `xgetbv`;
- on arm64: `hint`, `isb`, `dmb`, `dsb`, `clrex`.

Any other is refused, also by `iyi check`: write the instruction with `asm`, or
bind a C function that does the same.

<!-- old: 2147483647 | new: refused: which this compiler does not lower -->
```iyi
@[Unsafe("binds an LLVM intrinsic")]
module bits

lib LibBits
  fun shl_sat = "llvm.sshl.sat.i32"(value : Int32, by : Int32) : Int32
end

puts LibBits.shl_sat(1000000, 20)
```

### Rarely met

| What | What to write |
|---|---|
| `asm` with AVX-512, SVE, x87 or kernel instructions, or in Intel's dialect | the instruction by its bytes: `.byte` on x86-64, `.inst` on arm64 |
| `mutex.@value`, or setting a field such as `@size` in a subclass of `Array` | the type's methods, or `@[Unsafe("why")]` above the module |
| a block that two `yield`s call with different `with` scopes | give the scope as the block's parameter: `yield a` |
| `JSON.from_json(text, Rec)`, where the alias `Rec` names itself | `JSON.from_json("[" + text + "]", Array(Rec))[0]` |
| `-> { self.name }` as a constant's value in a class | `-> { Names.name }` |
| `LIST = [1, 2].map { \|i\| wide(i) }`, where `wide` is written `Int32 \| Nil`, only answers nil, and makes a proc that reads `LIST` | the type at the block's end, `wide(i).as(Int32 \| Nil)`; the message says which |
| a constant whose value calls a def that reads the constant and has no written answer | the def's answer: `def first(n : Int32) : Int32` |
| `dish.class.add(v)` on one of several classes, `v` of two types, where one of the classes writes `add` again with a macro that asks for `@type` | the call on each class by its name, or one type for `v` |
| a `@[SafeReach]` claim in a module read from its artifact (`--use-iyimod`), which a build from source takes | build without artifacts there, or use a `Mutex` or an `Atomic` |

## What 0.23.0 leaves out

| 0.22.0 had | Instead |
|---|---|
| Crystal sources, `--crystal` | Crystal's own compiler, or 0.22.0 beside the new one |
| `iyi bind`, `iyi migrate` | 0.22.0 |
| `iyi daemon` | nothing to do: `iyi build` never needed it, and an update removes `iyi-daemon` |
| `--emit llvm-ir`, `llvm-bc` and `asm`, `--ll` | `--emit obj`, and `objdump -d` shows its code |
| `-Dgc_boehm`, `-Dgc_none`, `-Dheap_partitions` | leave the flag out: every program has iyi's collector |
| `--mcmodel`, also `--mcmodel small` | leave it out |
| targets `x86_64-windows-gnu`, `x86_64-darwin`, `aarch64-linux-android` | `x86_64-windows-msvc`, which needs no Visual Studio now; 0.22.0 for the other two |

0.22.0 does all of these and stays downloadable.

## Same program, another answer

These build with both releases and print something else. Most were faults.

| Program | 0.22.0 | 0.23.0 |
|---|---|---|
| `[1] == [1_i64]` | `false` | `true` |
| `x = (1..3).each { \|i\| break i if i > 20; i * 100 }`, no `break` taken | `300` | `nil` |
| `h[-1] = "a"; h[-1_i64]?` in a `Hash(Int32 \| Int64, String)` | `nil` | `"a"` |
| `[9, 9.0].uniq.size` | `2` | `1` |
| `{:a => 1}` printed | `{a => 1}` | `{:a => 1}` |
| `(-1.0 / 0.0).infinite?` with `std/float` | `-1` | `true` |
| `b = "out"; keep { \|(a, b)\| ... }`, then `b` | `in` | `out` |
| `def f(x : Int32 \| Array(Int32))` written twice | `the first` | `the second` |
| a field's start value `@id = next_id` in a generic subclass, first object | `2` | `1` |
| `shape.show(v, v.move(7))`, `v` a struct, two classes of shape | `8 and 8` | `1 and 8` |
| `if x.nil? && (x = 7)`, then `x + 1` | dies | `8` |
| `a, b = "s", 2.5`, three turns of a `while` with `a, b = b, a; next if b.is_a?(String)`, then `b` | `4.8e-310` | `"s"` |
| `late = "s" if turn == 3; puts late.inspect; late = 5` in a `while`, second turn | dies | `5` |
| `found = nil if turn == 1; puts found.inspect; found = 2.5 if turn == 1` in a `while`, second turn | `nil` | `2.5` |
| a `@[ThreadLocal]` number worked out at the start, on another thread | `0` | `5` |
| `2 &* big`, `big` an `Int64` of 5,000,000,000, with `std/int` | `1410065408` | `10000000000` |
| `100 &+ a`, `a` an `Int8` of 100, with `std/int` | `200` | `-56` |
| `a == b`, both `1_u32` (or `Int8` and so on), without `std/int`; `includes?` follows | `false` | `true` |
| `Set` `-`, `&`, `^`, `superset_of?`, `disjoint?` with a set of another number type | equal numbers do not match | they match |
| `1.5.hash`, a collection's `hash` | one number | another |
| `h.dup[key]` after the array used as `key` was changed | the value | `nil` |
| `[0.0 / 0.0, 2.0, 1.0].sorted` | `[NaN, 1.0, 2.0]` | `[1.0, 2.0, NaN]` |
| `HTTP.content_length("3000000000")` | `2147483648` | `3000000000` |
| `receive` on a `UdpSocket` with no address yet, another task sending from it later | the reply | a panic: bind it, or send first |
| an HTTP server that sends more than 5 interim (1xx) answers | the answer | an `HTTPError` |
| `{{ "1a" =~ /^[[:digit:]]/ }}`, a POSIX class in a macro's pattern | `false` | `true` |

- **The library's own answers.** `Array#sort_in_place` panics where its block
  changes the array. `Iterator#reduce?` keeps a `nil` its block answers instead
  of starting again. `NamedTuple#clone` copies the arrays and hashes it holds.
  A `File.tempfile` block sees its file, and `File.touch?` answers `false` where
  it panicked. `DnsError#to_s` is the message, not the type's name; two error
  texts of `Base64` and `OcspResponse` are reworded. `Params.new` with keys and
  values of different length panics, `OptionParser` no longer takes `-qx` as an
  optional value, and `Mail::Address.new` panics on a line break. An XML
  document that declares no encoding says `UTF-8`, and a node's `name=`,
  `prefix=`, `parent=` and `children=` move it in the tree. The walks of
  `std/indexable` no longer read an element their own block removed.
- **Tasks that share a counter.** A plain `g.spawn` whose block changes a class
  variable now runs on its spawner's thread: the count is right, and the work is
  not parallel. `iyi check --explain-spawn` lists where each task runs.
- **A number without a suffix on the left** takes the type on the right. `&+`,
  `&-` and `&*` wrap in that type without a message; `+`, `-` and `*` panic where
  the result does not fit it. Write `100_i32` to keep an `Int32`.
- **Printed symbols** show their colon: `{:a => 1}`, not `{a => 1}`. A test that
  compares printed output may need the new text.

## Known faults

**These build without a word and answer otherwise than with 0.22.0.** Each needs
an uncommon shape, and there may be more:

- A block inside a `defer` in a class body that assigns a name no line has
  declared, where the cleanup assigns it again behind the block
  (`[1].each { x = 5 }`, then `x = 6`): behind the body, `x = nil if` a false
  test reads what the cleanup wrote, where 0.22.0 prints `nil`. Give the
  cleanup's local a name of its own.
- `0.0 / 0.0` of two locals, built without `--release`, is a positive NaN;
  0.22.0's is negative. `puts` prints `NaN` either way.
- A macro's `union_types` of an alias with `Nil` can list the members in another
  order, and `typeof` of a local that holds closures, assigned again around a
  `while` with a `break`, can name another proc type.
- A generic instance made after a method asked `value.is_a?(Root)` of a value
  typed as a module can end in an illegal instruction in that branch.
- A call on one of several classes after a local is given another type, with a
  method that asks `{{ @type }}` in the class above: in some forms with a
  closure or a loop the class above's copy runs. Call it in each branch of a
  `case` on the value.
- The field list of a class between and the artifact's `@type` method, both
  below.

**`iyi fix` leaves two things to a hand** and says the file is clean. A
`@[SafeReach]` claim that belongs in a dependency's file is not written there,
where 0.22.0 wrote it: add
`@[SafeReach("set before the first parallel task starts, then only read")]`
above the constant. And a package's old spelling of a module, `::Codec` for
`::IyiWeb::Codec`, is left as it is: write the new one; the warning stays until
then.

**`iyi check` takes a recursive block whose return type nothing says**, which
0.22.0 refuses.

**`exit` in a task whose `defer` waits** (for time, a lock or a channel) lets
other tasks run past the end of their groups, and the program can end with
status 0, print a wrong value, crash or wait. 0.22.0 has the same fault. Let
the task answer the status, and call `exit` behind the group.

**A name first written inside a `defer`**, in an `if`, and again in a block behind
it is nil after that block. 0.22.0 refuses most such programs, and prints a wild
number for the others.

<!-- old: refused: read before assignment | new: nil -->
```iyi
def once(&)
  yield 1
end

def work(k : Int32) : Nil
  begin
    defer begin
      if k == 5
        r = 9
      end
    end
    once { r = 7 }
  end
  puts r.inspect
end

work(1)
```

Give it a value before the `defer`: `r = nil`. Then it is 7.
**Structs of two classes below one abstract struct** are equal through the parent
where their fields are, while their hashes differ. A `Set`, a `Hash` or `uniq`
holds them as one or as two by what else the program declares, so a build from
`.iyimod` files can answer otherwise than one from source. 0.22.0 has the same
fault. Give the parent an `==` of its own that asks for the class:
`def ==(other : Shape) : Bool` with `self.class == other.class && ...`.

**A struct's own `==` that takes `self`, below an abstract struct,** is not
asked any more once a value of the parent's type was compared with a struct of
another class: `Struct#==` answers, field by field. 0.22.0 has the same fault.

```iyi
abstract struct Shape
  getter size : Int32

  def initialize(@size : Int32)
  end
end

struct Square < Shape
end

struct Ring < Shape
  def ==(other : self) : Bool
    (size - other.size).abs < 2
  end
end

def pick(size : Int32) : Shape
  size > 9 ? Square.new(size) : Ring.new(size)
end

puts pick(1) == Square.new(10)
puts Ring.new(1) == Ring.new(2)
```

It prints `false` twice, and `true` for the second line alone. Write the parent
for `self`: with `def ==(other : Shape)` the second line is `true` in both.

**A block whose type is written wider than what it is given** has the written
type inside, so an overload for the narrower one is not chosen.

<!-- old: cats | new: animals -->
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

**A method that asks a macro for `@type`, in a class with classes below.** Two
forms go wrong, and 0.22.0 has both. A class that takes such a method from a
module hands it on: an object of a class below, called through a class above, is
told the class between, so a method that writes the fields leaves its own out.

<!-- old: salt,salt size,salt size | new: salt,salt size,salt size -->
```iyi
module Fields
  def fields : String
    {{ @type.instance_vars.map { |field| field.name.stringify }.join(" ") }}
  end
end

class Dish
  @salt : Int32 = 1

  def fields : String
    "salt"
  end
end

class Plate < Dish
  include Fields
  @size : Int32 = 2
end

class Saucer < Plate
  @cup : Int32 = 3
end

[Dish.new, Plate.new, Saucer.new].each { |dish| puts dish.fields }
```

Write `include Fields` in `Saucer` too, and its line is `salt size cup`.

The same can happen without a module, where `Plate` writes such a method and
`Dish` one that asks for nothing: 0.22.0 and 0.23.0 may leave the field out in
different calls. Write the method once, in `Dish`, and every class is told its
own fields.

And where `super` stands in such a method, or leads to one, the method can run
twice or more for a class below that does not write it. How often can hang on
which call comes first, so the two releases may differ:

<!-- old: a dish for Plate,a dish for Saucer for Saucer | new: a dish for Plate,a dish for Saucer for Saucer -->
```iyi
class Dish
  def told : String
    "a dish"
  end
end

class Plate < Dish
  def told : String
    super + " for " + {{ @type.name.stringify }}
  end
end

class Saucer < Plate
end

[Plate.new, Saucer.new].each { |plate| puts plate.told }
```

Ask for `@type` in a method of its own, which calls no `super`, and call that:
`super + " for " + kind`.
`--emit-iyimod` refuses this second form in a module of yours, and names the
class below.

**A method with overloads that asks a macro for `@type`, written again in a class
between,** can be passed over where a local in the argument is declared with one
value and given another type below: the class at the top answers.

<!-- old: a dog's number | new: a number for Puppy -->
```iyi
class Animal
  def say(n : Int32) : String
    "a number for " + {{ @type.name.stringify }}
  end

  def say(n : Nil) : String
    "nothing"
  end
end

class Dog < Animal
  def say(n : Int32) : String
    "a dog's number"
  end
end

class Puppy < Dog
end

def pick(small : Bool) : Animal
  small ? Puppy.new : Animal.new
end

def speak(small : Bool) : Nil
  animal = pick(small)
  x : Int32 | Nil = nil
  x = 4 if small
  puts animal.say(x)
end

speak(true)
```

Ask for the type first and call in each branch, and `Dog`'s answers in both
releases:

<!-- old: a dog's number | new: a dog's number -->
```iyi
class Animal
  def say(n : Int32) : String
    "a number for " + {{ @type.name.stringify }}
  end

  def say(n : Nil) : String
    "nothing"
  end
end

class Dog < Animal
  def say(n : Int32) : String
    "a dog's number"
  end
end

class Puppy < Dog
end

def pick(small : Bool) : Animal
  small ? Puppy.new : Animal.new
end

def speak(small : Bool) : Nil
  animal = pick(small)
  x : Int32 | Nil = nil
  x = 4 if small
  case x
  when Int32 then puts animal.say(x)
  else            puts animal.say(x)
  end
end

speak(true)
```

For the same reason `typeof` of a field, read through the parent of a generic
class, can name a type that no object has when the class was made with such a
local.

**`getter` and `property` drop a block** without a word, and the value is `nil`.
0.22.0 does the same.

<!-- old: nil | new: nil -->
```iyi
class Box
  getter x : Int32? do
    5
  end
end

puts Box.new.x.inspect
```

Write it as a method:

<!-- old: 5 | new: 5 -->
```iyi
class Box
  @x : Int32?

  def x : Int32
    @x ||= 5
  end
end

puts Box.new.x.inspect
```

**A method that lists the fields** (`{% for iv in @type.instance_vars %}`),
written in a class between, can leave out the field of a class below when the
object comes out of a generic box, without a word. 0.22.0 does not here. Write
the method in the class at the top.

**Macros refused where 0.22.0 builds:** `resolve` of aliases nested down to two
instances of one generic (name the types without the aliases); a union of one
generic's instances where the generic has a superclass of its own, is a tuple,
is abstract or has a class below it; an `import` in a macro that reads a constant
or `@type` to say what to import (pass the name as the call's argument), or that
is called with a path, `M.imp`, from a module body or through an import (import
its name, `import m::{imp}`, and write `imp`).

**Very deep recursion that is no loop,** with `--release`: `b(n - 1)` in one
method and `n &+ a(n - 1)` in the other, or a method that calls itself through a
`Proc` it keeps, uses a frame a call, where 0.22.0 ran some of them to any
depth. Write a `while`.

**A class method that calls `super` in a generic class and leads to
`{{ @type }}`**, called on one of several class objects (`b.class.add(1)`), runs
until the stack is full. Call it on each class by its name, or make it a method
of the object.

**Read back from an artifact** (`--use-iyimod`), a method that asks
`{{ @type }}` in a class above, called with an argument of two types where a
class below writes the name for the other type, can answer for the class below.
Give the call one type, with a `case`.

**An alias that names a class declared again further down.** With a `Key`
outside a module and another `Key` in it below an alias that is used in
between, the alias is of the nearer class; 0.22.0 kept the one its first use
found.

<!-- old: Array(Key) | new: Array(Store::Key) -->
```iyi
class Key
end

module Store
  alias Keys = Array(Key)

  class Box
    @keys : Keys = Keys.new

    def kind : String
      @keys.class.to_s
    end
  end

  class Key
  end
end

puts Store::Box.new.kind
```

Write which one it is: `alias Keys = Array(::Key)`.

**A module's file with both `def self.show(n)` and `def show(n)`**: a class inside
the module that calls `show(1)` gets the module's plain `def show`. 0.22.0 went
past the module to the main file's. Give the two their own names.

