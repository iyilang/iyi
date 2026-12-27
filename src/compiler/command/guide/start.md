# Getting started

iyi is a compiled language with a syntax close to Ruby's and Crystal's, stricter
module rules, and errors as values. A program is a `.iyi` file that starts with
its module name. `iyi` builds and links it alone: no C compiler and no LLVM.

## A first program

```iyi program
module hello

name = Program.args[0]? || "world"
puts "hello, #{name}"
```

```text
hello, world
```

```sh
iyi run hello.iyi             # build and run
iyi run hello.iyi -- ada      # arguments after --
iyi build hello.iyi -o hello  # a native binary
iyi build --release hello.iyi # optimised
```

## A new project

```sh
iyi init hello    # writes iyi.mod and hello.iyi
iyi run hello.iyi
iyi test          # runs every *_test.iyi under here
```

`iyi.mod` names the project and its requirements. A module's path is its
file's path under the project: `app/users` lives in `app/users.iyi` and is
imported with `import app/users`.

## Where to go next

- `iyi guide syntax`: values, methods, blocks, control flow
- `iyi guide types`: classes, structs, unions, traits, generics
- `iyi guide errors`: errors are values; `!` propagates them
- `iyi guide modules`: `import`, `pub`, and where an `impl` may live
- `iyi guide tests`: `iyi test`
- `iyi guide tools`: check, fix, doc and the agent verbs
- `iyi guide from-ruby-crystal`: what is different if you know either
- `iyi doc String`: the methods of a type; `iyi doc std/json`: a module's
