# Syntax

The syntax is Crystal's, which is Ruby's with types. Every statement below
runs as written.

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

Arithmetic that overflows panics; it never wraps silently.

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
