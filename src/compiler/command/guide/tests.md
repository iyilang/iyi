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

## Running

```sh
iyi test                       # everything under .
iyi test app                   # only under app/
iyi test --run "pops"          # named cases whose name holds "pops"
iyi test --affected stack.iyi  # only tests that import a changed file
iyi test --cached              # reuse passes whose code and inputs match
iyi test --chaos               # shuffle task scheduling, to find races
iyi test --json                # results as data
iyi test -v                    # show what passing tests printed
```

`test "name", skip: "why" do ... end` skips a case and says why. Code outside
a named case runs too, and a panic there fails the file.
