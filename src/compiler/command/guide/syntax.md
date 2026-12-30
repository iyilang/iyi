# Syntax

The syntax is close to Ruby's, with types. Every statement below runs as
written.

## Values and variables

Locals are inferred. Integers default to `Int32`, decimals to `Float64`.

```iyi
count = 3
big = 5_000_000_000_i64
ratio = 7.0 / 2      # => 3.5
whole = 7 // 2       # => 3
7 / 2                # => 3.5
maybe : String? = nil
maybe                # => nil
```

Arithmetic that overflows panics; it never wraps silently. An operation on two
integer types answers in the left one's, and only where that type holds every
value of the right one's: an `Int64` takes an `Int32`, an `Int32` takes no
`Int64` and no `UInt32`. Convert one of them otherwise; the error names the
conversion, which `iyi fix` does not write. A number written without a suffix
takes the other side's type by itself.

```iyi
sizes = [1, 2, 3]
sum = 0_i64
sizes.each { |n| sum += n.to_i64 }
sum                  # => 6
sum + 1              # => 7
```

```iyi error
module main

big = 5_000_000_000_i64
puts [1, 2].size + big
```

```text
integer operands of different types
```

Comparing two number types asks for their module: `import std/int`, or
`std/float` for `Float32`. Collections compare by value: `[1] == [1_i64]` is true.

## Strings and characters

```iyi
name = "iyi"
"hi #{name}, #{1 + 1}"          # => "hi iyi, 2"
"Hello".upcase                  # => "HELLO"
"a,b,c".split(',')              # => ["a", "b", "c"]
"a, b".split(", ")              # => ["a", "b"]
"12".to_i + 1                   # => 13
"twelve".to_i?                  # => nil
"crystal".starts_with?("cry")   # => true
"  padded  ".strip              # => "padded"
'a'.ord                         # => 97
```

Single quotes are a `Char`; double quotes are a `String`. `split` takes
either; `split('/')` is the character form.

## Arrays, hashes, sets, ranges

```iyi
xs = [3, 1, 2]
xs << 4
xs.size                              # => 4
xs.sorted                            # => [1, 2, 3, 4]
xs.map { |x| x * 10 }                # => [30, 10, 20, 40]
xs.select { |x| x.even? }            # => [2, 4]
xs.sum                               # => 10
xs.first                             # => 3
xs[10]?                              # => nil
(1..4).map { |i| i * i }             # => [1, 4, 9, 16]
empty = [] of String
empty.join(",")                      # => ""

ages = {"ada" => 36}
ages["alan"] = 41
ages["ada"]?                         # => 36
ages.fetch("grace", 0)               # => 0
ages.keys                            # => ["ada", "alan"]

seen = Set(Int32).new
seen.add(1)                          # => true
seen.includes?(2)                    # => false
```

`sorted` returns a copy. The in-place form is `sort_in_place`, spelled out
because a name ending in `!` cannot exist (`!` propagates an error).

## Methods and blocks

```iyi
def area(width : Int32, height : Int32 = 1) : Int32
  width * height
end

area(3, 4)                 # => 12
area(5)                    # => 5
area(height: 2, width: 6)  # => 12

def twice(n : Int32, & : Int32 -> Int32) : Int32
  yield(yield n)
end

twice(2) { |x| x * 3 }     # => 18

add = ->(a : Int32, b : Int32) { a + b }
add.call(1, 2)             # => 3
```

Parameter and return types may be left out inside a module; `pub` methods
must write them (see `iyi guide modules`).

A block's parameters are its own, unpacked ones too: they never write a
variable of the same name around the block. Any other variable a block assigns
is the one around it. A block that ends without `break` leaves the call's own
answer.

```iyi
b = "out"
pairs = [{1, "in"}]
pairs.each { |(a, b)| a + b.size }
b                                    # => "out"

count = 0
[1, 2].each { |x| count += x }
count                                # => 3
```

A default value is worked out at each call that leaves the argument out, and a
def written twice with the same parameters is the later one.

```iyi
class Ids
  @@last : Int32 = 0

  def self.next : Int32
    @@last += 1
  end
end

def label(id : Int32 = Ids.next) : String
  "item #{id}"
end

label                                # => "item 1"
label                                # => "item 2"
label(9)                             # => "item 9"
```

## Control flow

```iyi
score = 72
grade = if score >= 90
          "a"
        elsif score >= 70
          "b"
        else
          "c"
        end
grade                                  # => "b"

size = case score
       when 0..49  then "low"
       when 50..79 then "mid"
       else             "high"
       end
size                                   # => "mid"

total = 0
3.times { |i| total += i }
total                                  # => 3

n = 0
while n < 10
  n += 3
end
n                                      # => 12
```

## Cleanup

`defer` runs when its scope ends, last one first, however it ends.

```iyi
log = [] of String

def work(log : Array(String)) : Nil
  defer log << "closed"
  log << "working"
end

work(log)
log            # => ["working", "closed"]
```
