# Tests

A test is a program. `iyi test` builds and runs every `*_test.iyi` under the
current directory; exit 0 passes, anything else fails and prints why.

```iyi file=stack.iyi
module stack

pub class Stack
  def initialize
    @items = [] of Int32
  end

  def push(x : Int32) : Nil
    @items << x
  end

  def pop : Int32?
    @items.pop?
  end
end
```

```iyi test
module stack_test

import stack::{Stack}

test "pops in reverse order" do
  s = Stack.new
  s.push(1)
  s.push(2)
  assert_eq(s.pop, 2)
  assert_eq(s.pop, 1)
  assert_nil(s.pop)
end

test "a panic can be asserted" do
  assert_panics("out of range") { [1, 2][5] }
end
```

## Assertions

| Call | Passes when |
| --- | --- |
| `assert(cond)` | `cond` is true |
| `assert_eq(actual, expected)` | they are `==` |
| `assert_ne(a, b)` | they differ |
| `assert_nil(x)` | `x` is nil |
| `assert_in_delta(a, b, delta)` | floats are close |
| `assert_includes(collection, x)` | `x` is in it |
| `assert_ok { expr }` | the value is not an error; returns it |
| `assert_error(SomeError) { expr }` | it answers that error; returns it |
| `assert_panics("text") { expr }` | it panics saying `text` |

A failure shows the expression, both values and the line.

## Properties

`std/property` runs a test on values it makes, and shrinks one that fails to the
smallest that still does.

```iyi test
module reverse_test

import std/property::{counterexample, for_all, Gen}

for_all "reversing twice changes nothing", Gen.array(Gen.int32) do |xs|
  assert_eq(xs.reversed.reversed, xs)
end

test "a property that does not hold has a smallest counterexample" do
  assert_eq(counterexample("small", Gen.int32) { |n| assert(n < 1000) }, 1000)
end
```

The values are the same in every run, on every system. A failure prints
`iyi test --seed N FILE`, which repeats it; `iyi test --seed random` tries others.
A property whose generator panics, or whose filter refuses everything, fails.

## Allocation budgets

`std/budget` fails a block that allocates more than it promised. `iyi test`
builds such a test so that it counts; `iyi run` and `iyi build` take
`-Diyi_count_allocs`. What other tasks allocate meanwhile is counted too.

```iyi test
module join_test

import std/budget::{assert_max_allocs}

def greeting(name : String) : String
  "hello, " + name
end

test "a greeting is one allocation" do
  assert_max_allocs(1) { greeting("ada") }
end
```

## Running

```sh
iyi test                       # everything under .
iyi test app                   # only under app/
iyi test --run "pops"          # named cases whose name holds "pops"
iyi test --affected stack.iyi  # only tests that import a changed file
iyi test --no-cached           # run every test, reusing no earlier pass
iyi test --chaos               # shuffle task scheduling, to find races
iyi test --json                # results as data, with each named case
iyi test -v                    # show what passing tests printed
```

A plain run answers a test from its last pass while everything the test was
built from is the same, and says how many it answered so. A test that reads
the clock, files, the network or starts processes always runs. On Windows every
test runs unless `--cached` is given.

`test "name", skip: "why" do ... end` skips a case and says why. Code outside
a named case runs too, and a panic there fails the file.
