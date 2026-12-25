# Modules

Every file is a module, named by its path: `app/greeter.iyi` starts with
`module app/greeter`. Nothing is shared until it is marked `pub`.

```iyi file=app/greeter.iyi
module app/greeter

pub def polite(name : String) : String
  "Dear " + honorific(name)
end

pub def shout(text : String) : String
  text.upcase
end

# Not `pub`, so no other module can reach it.
def honorific(name : String) : String
  "Dr. " + name
end
```

```iyi program
module main

import app/greeter::{polite}
import app/greeter

puts polite("ada")
puts App::Greeter.shout("done")
```

```text
Dear Dr. ada
DONE
```

## The three import forms

| Line | Brings into scope |
| --- | --- |
| `import app/greeter` | nothing unqualified; write `App::Greeter.polite` |
| `import app/greeter::{polite, shout}` | those names |
| `import app/greeter::*` | every `pub` name |

- A local definition beats an imported one.
- Two imports exporting one name are an error only where the name is used.
- `pub import` re-exports what it imports.
- `pub` items must write their parameter and return types.
- Standard library modules are imports too: `import std/json::{JSON}`.

```iyi error
module main

import app/greeter::{honorific}

puts honorific("ada")
```

```text
honorific
```

## Traits across modules

An `impl Trait for Type` may live in the module that defines `Trait` or the
module that defines `Type`, and nowhere else.

## Dependencies

A project's `iyi.mod` lists what it requires; `iyi.sum` pins each version's
content.

```sh
iyi get example.com/someone/lib   # add or move a requirement
iyi get -u                        # bring all up to date
iyi mod tidy                      # drop unused requirements
```
