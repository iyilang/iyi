---
name: iyi
description: Write, check and test iyi code (.iyi files). Use whenever editing an iyi project.
---

# iyi

A compiled language with a syntax close to Crystal's, module rules of its own,
and errors as values. It is not Ruby or Crystal: check names before using them.

## The loop

1. `iyi mod context FILE.iyi` before editing: the file and the signatures of
   everything it imports.
2. Edit.
3. `iyi check -f json FILE.iyi`, then `iyi fix FILE.iyi` for suggested edits.
4. `iyi test` (or `iyi test --affected FILE.iyi`).

`iyi doc std/NAME` and `iyi doc TypeName` print real signatures. `iyi guide`
lists offline pages: syntax, types, errors, modules, tests, concurrency,
unsafe, std, from-ruby-crystal, tools.

## Rules that catch people

- First line: `module path/to/file`, matching the file's path.
- Import with `import app/users::{find, User}` or `import std/json::{JSON}`.
  There is no `require`. `import app/users` alone leaves names qualified:
  `App::Users.find`.
- Only `pub` items are visible to other modules, and `pub` methods write their
  parameter and return types.
- No reopening another module's class and no `include` of a trait: use `trait`
  and `impl Trait for Type` in the trait's or the type's module.
- No `raise`/`rescue`: return `T | MyError` (a type with `impl Error`), then
  `expr!`, `.or(default)`, `.or_panic` or an exhaustive `case ... in`.
- No method names end in `!`. Use `sorted` and `sort_in_place`, not `sort!`.
- `split` takes a `Char` or a `String`: `line.split('/')`.
- `case ... in` must cover every member of the union.
- Two integer types do not mix: `sum += n.to_i64` when `sum` is an `Int64`.
- A task must not read a variable a `while` assigns again: start it in a method
  that takes the value, or loop with `loop do`. A copy inside the `while` is the
  same mistake.
- No bare `spawn`: tasks start in `group do |g| g.spawn { ... } end`, and the
  `end` waits for them. `channel.receive` answers the value, `ChannelClosed` or
  `Cancelled`.

## Shapes

```iyi
import std/json::{JSON}

struct User
  getter name : String

  def initialize(@name : String)
  end
end

struct BadRecord
  def initialize
  end
end

impl Error for BadRecord
  def message : String
    "bad record"
  end
end

def parse_user(line : String) : User | BadRecord
  doc = JSON.parse(line)!
  name = doc["name"]?.try(&.as_s?)
  return BadRecord.new unless name
  User.new(name)
end
```

```iyi
channel = Channel(Int32).new(4)
total = 0

group do |g|
  g.spawn do
    (1..3).each { |n| channel.send(n) }
    channel.close
    0
  end

  loop do
    case v = channel.receive
    in Int32                    then total += v
    in ChannelClosed, Cancelled then break
    end
  end
  0
end
```

## Tests

```iyi
test "adds" do
  assert_eq(1 + 1, 2)
end
```

Also `assert`, `assert_nil`, `assert_includes`, `assert_error(Type) { }`,
`assert_panics("text") { }`. Test files end in `_test.iyi`.
