# Coming from Ruby or Crystal

The syntax is familiar. These are the differences that change what you write.

| Ruby or Crystal | iyi |
| --- | --- |
| `require "foo"` | `import app/foo::{Bar}`; a module's path is its file's path |
| Everything is visible | Only `pub` is, and `pub` items write their types |
| Reopening a class | Another module's class cannot be reopened, and no library method replaced. `class ::String` may add a method |
| `include`/`extend` a module | `trait` and `impl Trait for Type`; a trait is never `include`d |
| `raise` and `rescue` | Errors are values: `T \| MyError`, `!`, `.or`, `case`. `raise "why"` panics, and nothing rescues a panic |
| `sort!`, `map!`, `not_nil!` | `sort_in_place`, `x.as(T)`; `!` propagates errors |
| `sort` returning a copy | `sorted` |
| `eval`, `define_method`, `method_missing` | Macros run at compile time only |
| Threads | `group` and `g.spawn`; no task outlives its group |
| `spec/` and `it` | `*_test.iyi` with `test "name" do`; `iyi test` |

## Common mistakes

```iyi error
module main

require "json"
```

```text
require
```

```iyi error
module main

class ::String
  def upcase : String
    "mine"
  end
end
```

```text
is the prelude's method
```

```iyi error
module main

begin
  puts "1".to_i
rescue ex
  puts ex
end
```

```text
no exceptions to rescue
```

- The top of a file is `module name/matching/path`.
- Import std modules before use: `import std/json::{JSON}`.
- A method you expect may live in a std module (`std/text`, `std/enumerable`,
  `std/time`); `iyi doc std/text` lists them.
- `iyi` builds `.iyi` files and no Crystal source, and shards are not iyi modules:
  look in `iyi guide std` first.
- Two integer types do not mix in one operation, a symbol prints with its colon
  (`{:a => 1}`), and `infinite?` answers true or false.
