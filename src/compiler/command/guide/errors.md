# Errors

There are no exceptions to catch. An error is an ordinary value whose type
implements `Error`, and a function that can fail says so in its return type.

```iyi
struct NotFound
  getter key : String

  def initialize(@key : String)
  end
end

impl Error for NotFound
  def message : String
    "no such key: #{key}"
  end
end

def lookup(key : String) : Int32 | NotFound
  return NotFound.new(key) unless key == "answer"
  42
end

# `!` returns the error from the caller, or evaluates to the value.
def doubled(key : String) : Int32 | NotFound
  lookup(key)! * 2
end

doubled("answer")                # => 84

case r = doubled("nope")
in Int32    then "got #{r}"
in NotFound then r.message
end

lookup("nope").or(-1)            # => -1
lookup("answer").or_panic        # => 42
```

- `expr!` needs the enclosing function's return type to include the error.
- `case ... in` over the result is checked: add an error type to a function and
  every `case` that misses it stops compiling.
- `.or(default)` takes a default; `.or_panic` takes the value or panics.
- `!` is never part of a name: `sort!` or `not_nil!` cannot be written.

## Panics

A panic is a bug, not a result: an out-of-range index, an overflow, a failed
`assert`, or `raise "why"`. It ends the task it happens in, and there is no
`rescue`. Running code inside a `group` is how a panic is observed
(`iyi guide concurrency`); tests use `assert_panics` (`iyi guide tests`).

## Cleanup

`defer` runs on every way out, including an early return from `!`.

```iyi
log = [] of String

struct Oops
  def initialize
  end
end

impl Error for Oops
  def message : String
    "oops"
  end
end

def fail_midway(log : Array(String)) : Int32 | Oops
  defer log << "closed"
  log << "opened"
  return Oops.new if log.size > 0
  1
end

def run(log : Array(String)) : Int32 | Oops
  value = fail_midway(log)!
  value
end

run(log).or(0)    # => 0
log               # => ["opened", "closed"]
```
