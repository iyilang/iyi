<p align="center"><img src="doc/assets/iyi-logo.png" alt="iyi's mascot: a red heart, waving" width="160"></p>

# iyi

[![iyi](https://github.com/iyilang/iyi/actions/workflows/iyi.yml/badge.svg)](https://github.com/iyilang/iyi/actions/workflows/iyi.yml) [![licence](https://img.shields.io/badge/licence-Apache--2.0-blue.svg)](LICENSE) [![site](https://img.shields.io/badge/site-iyi.dev-black.svg)](https://iyi.dev) [![packages](https://img.shields.io/badge/packages-iyipacks-blue.svg)](https://packs.iyi.dev/) [![reddit](https://img.shields.io/badge/reddit-r%2Fiyilang-FF4500.svg?logo=reddit&logoColor=white)](https://www.reddit.com/r/iyilang/) [![discord](https://img.shields.io/badge/discord-join-5865F2.svg?logo=discord&logoColor=white)](https://discord.gg/hKYtbSNTx2) [![X](https://img.shields.io/badge/X-%40iyi__lang-black.svg?logo=x&logoColor=white)](https://x.com/iyi_lang)

**A language built for Developer & Agentic Experience, Portability, Performance,
and Efficiency.** (*iyi* is Turkish for "good".) They are one design decision
seen from four sides: a module is compiled against its dependencies'
**declarations**, never their bodies.

| | measured |
|---|---|
| **Developer experience** | edit one module in a 7,207-line project and rebuild: **0.13 s**, against Crystal's 1.17 s and `go build`'s 0.16 s |
| **Agentic experience** | `iyi mod context` hands an edit the exact surface of every import at **52–59%** of the sources' size, and a model writing against it spent **31–43% fewer prompt tokens** (`bench/context_pack.py`, AI_FIRST.md §5) |
| **Portability** | an iyi program compiles for **ten targets**; CI runs x86-64 glibc, x86-64 musl, aarch64 under emulation, wasm32-wasi under wasmtime, freestanding wasm in Node and Chrome, and aarch64-darwin natively |
| **Performance** | native code through LLVM, and a front end that answers `hello` in **0.034 s**. At run time, within noise of Crystal's library wherever both do the same work |
| **Efficiency** | that `hello` is a **36 KB** binary that starts in **1.6 ms**; the same program with Crystal's library is 1,553 KB and 3.2 ms |

<sup>Build times: AMD Ryzen AI 9 465 under WSL2; size and start-up: macOS arm64. Every number names the
command that prints it ([BENCHMARKS.md](BENCHMARKS.md)), and `python3 bench/doc_numbers.py` fails when one drifts.</sup>

## Install

Linux x86-64, or macOS 14.4 or later on arm64, into `~/.local`:

```sh
curl -fsSL https://raw.githubusercontent.com/iyilang/iyi/master/install.sh | sh
~/.local/bin/iyi run ~/.local/share/iyi/samples/hello.iyi
```

Windows x86-64, with the Visual C++ build tools installed:

```powershell
irm https://raw.githubusercontent.com/iyilang/iyi/master/install.ps1 | iex
& "$env:LOCALAPPDATA\Programs\iyi\bin\iyi.exe" run "$env:LOCALAPPDATA\Programs\iyi\share\iyi\samples\hello.iyi"
```

Both check the release's checksums first. By hand and from source: [INSTALL.md](INSTALL.md).

## Delete the library's source, and it still builds

A module's path is its file's path, and the importer names what it wants in
scope; the library does not get to put names there.

```crystal
module app/greeter                     # app/greeter.iyi

pub def polite(name : String) : String
  "Hello, #{name}."
end
```

```crystal
module main                            # main.iyi

import app/greeter::{polite}

puts polite("world")
```

```console
$ iyi run main.iyi
Hello, world.
```

Build once keeping each module's artifact, **delete the library's source**, and build again:

```console
$ iyi build --emit-iyimod mods -o hello main.iyi
$ rm -r app                                     # the library, gone
$ iyi build --use-iyimod mods -o hello main.iyi
$ ./hello
Hello, world.
```

The second build reads `mods/app/greeter.iyimod`: declarations to type-check
against and machine code to link. A module compiles against what its imports
*say*, not what they *do* (R-1), and `bench/samples_roundtrip.sh` checks it on
every push. The rules are in [SPEC.md](SPEC.md); the table under
[Coming from Crystal](#coming-from-crystal) shows what each one changes.

What they buy: one script writes the same program in iyi, Crystal and Go,
**30 modules** and 7,207 lines, changes one number in one module, and rebuilds:

<img src="doc/assets/edit-loop.anim.svg" alt="rebuild after one edit: iyi 0.13 s, Crystal 1.17 s, go build 0.16 s" width="742">

The Crystal column is this same compiler under the one rule iyi drops: a class
is open until the last file, so every rebuild reads all 7,207 lines
again. Without that rule the line you just changed costs **9x less**: the
twenty-nine modules you did not touch arrive as declarations. **Where it
loses:** a full build of 6,912 never-seen lines is 0.24 s against `go build`'s 0.09 s
([BENCHMARKS.md](BENCHMARKS.md#the-full-build)).

## For agents

A module's interface is a *file*, so a tool can read it without the repository
and ask whether a change reached anybody:

```console
$ iyi mod diff before/app/greeter.iyimod after/app/greeter.iyimod
module          app/greeter
interface       changed    what a consumer type-checks against
implementation  unchanged  the bodies a consumer compiles: macros, generics, the initialiser
source          changed    the file
dependencies    unchanged  what this module was compiled against

  gone   def polite(name : String) : String
  gone   def title : String
  new    def polite(name : String, formal : Bool) : String

Consumers have to be rebuilt: what they compile against moved.
```

- `iyi mod context --json` prints the surface an edit may rely on, with no body in it.
- `iyi check -f json` is the verdict as data, with `suggested_edit` spans; `iyi fix` applies them.
- `iyi test --affected` runs only what an edit can reach; `iyi run --sandbox` runs generated code against a runtime holding nothing.
- `iyi lsp` and `iyi mcp` serve the same verbs over stdio. There is no agent mode.
- `iyi guide` is the language guide, offline in the binary, and every example in it compiles. `iyi guide skill > .claude/skills/iyi/SKILL.md` teaches a coding agent the loop.

The token figures are the model's, over the runs written up in AI_FIRST.md §5:
31–43% fewer prompt tokens, with rounds to green tied three times and lost
three. The 52–59% was measured on two samples and is not a general ratio.

## Errors name the rule

Errors are ordinary union members (`Int32 | IOError | ParseError`, propagated
with `!`), so an incomplete `case` does not compile:

```console
$ iyi build samples/iyi/errors.iyi
In errors.iyi:64:3

 64 | case load(path)
      ^
Error: case is not exhaustive.

Missing types:
 - Samples::Errors::ParseError
```

Break a rule and the compiler names it, and the line to write:

```console
Error: `App::Greeter` is not imported here — it is in the program only because
some other file imported it. Add an import in this file, or have a module this
file imports re-export it with `pub import` (SPEC.md R-1)
```

```console
Error: can't implement Lib::Shape::Drawable for Lib::Shape::Circle in App::Main:
an impl must live in the module that defines the trait (Lib::Shape) or the
module that defines the type (Lib::Shape). This is R-3, the orphan rule, and it
is what lets coherence be checked without a global pass
```

A framework's promise is checked at your line: [`webapp.iyi`](samples/iyi/webapp.iyi), a port of [Kemal](https://kemalcr.com)'s
router, refuses a handler a body cannot be made of, where Kemal serves an empty body forever:

```console
$ iyi build samples/iyi/webapp.iyi
In webapp.iyi:33:1

 33 | get "/bad" do |env|
      ^--
Error: Array(Int32) does not implement Kemal::Router::IntoBody, required by `B` in `get`
```

## Coming from Crystal

**iyi is its own language, and it is compatible with [Crystal](https://crystal-lang.org).**
The same compiler builds `.cr` files, and `iyi build --crystal` gives an iyi
program Crystal's standard library instead of 37,887 lines of iyi's own prelude:

```crystal
module site

require "kemal"

get "/" do |env|
  "Hello from an iyi program"
end

get "/json" do |env|
  env.response.content_type = "application/json"
  {message: "iyi"}.to_json
end

Kemal.run
```

```console
$ iyi build --crystal -o site site.iyi
$ ./site &
$ curl localhost:3000/json
{"message":"iyi"}
```

| Crystal | iyi | why |
|---|---|---|
| `require "foo"` pulls a file into the program | `import app/foo` names a module, and the module's path is its file's path | R-1: a module is a unit, so it has a name rather than a location in a concatenation |
| a `require`d file's names are simply *there* | `import app/foo::{bar}` brings them in, written by the consumer | R-2b: a library cannot take a name in your file |
| reopen any class, anywhere, including `String` | you may not reopen | R-3: what a type is, is settled where it is written |
| `include`/`extend` a module into a class | `trait` and `impl Trait for Type`, in the trait's module or the type's | R-3's orphan rule, which is what makes coherence checkable without reading the program |
| everything is public unless `private` | everything is the module's own unless `pub`, and `pub` writes its types | R-2 |
| shards, `shard.yml` | `--crystal` can `require` shards from `IYI_PATH`; `iyi bind` puts every shard under `lib/` behind a boundary, one `.iyimod` each | a required shard's source is compiled into the program, a bound one's object code is linked (SPEC.md III.6) |
| a Crystal project you already have | `iyi migrate SRC --out DIR --annotate` writes it as iyi modules | SPEC.md III.6 |
| `sort!`, `not_nil!` | `a = a.sort`, `maybe.as(String)`: `!` propagates an error, so a `.iyi` file cannot call these; Crystal's standard library has **50 such names** | |
| macros, `Nil`, union types, blocks, local inference | kept | |

## What is young, and what is not here

- **The syntax is not stable.** 0.22.0 is a language still moving; SPEC.md marks what will move as PROPOSED.
- **The library is small on purpose.** iyi's own library is 37,887 lines, and that library is 1,603 KB on disk beside the binary. Sockets, format strings and TLS are opt-in `std/` modules; `std/tls` is not audited.
- **No registry and no self-hosting.** Dependencies resolve from git tags (`iyi get`, `iyi.mod`, `iyi.sum`).
- **Concurrency** runs on Linux, macOS arm64 and Windows x86-64, not on wasm32-wasi.

## Where things are

| | |
|---|---|
| [`samples/iyi`](samples/iyi) | twenty-eight programs: twenty documenting a part of it, seven being a first hour, and `calc`, a language |
| [`src/iyi`](src/iyi) | iyi's own library, 37,887 lines. `--crystal` swaps it for Crystal's |

The design is [SPEC.md](SPEC.md), the agent runs [AI_FIRST.md](AI_FIRST.md), the
measurements [BENCHMARKS.md](BENCHMARKS.md) and [`bench/`](bench/), editor configs
[`editors/`](editors/). Talk on [Discord](https://discord.gg/hKYtbSNTx2) or
[r/iyilang](https://www.reddit.com/r/iyilang/); bugs to [issues](https://github.com/iyilang/iyi/issues),
vulnerabilities per [SECURITY.md](SECURITY.md), changes per [CONTRIBUTING.md](CONTRIBUTING.md).

## Licence and provenance

iyi's compiler is built on the Crystal compiler and carries Crystal's licence
and copyright: Apache 2.0, Copyright 2012-2026 Manas Technology Solutions. See
[LICENSE](LICENSE) and [NOTICE.md](NOTICE.md). Everything here that is not
Crystal's is a change to Crystal's source. `iyi --version` reports
`iyi 0.22.0 (built on Crystal 1.22.0-dev)`: the language first, then what it
is built on. The compatibility binary in the same checkout still reports itself
as `Crystal 1.22.0-dev`, because that is what it is. This paragraph is a licence
obligation and an accurate one; the language above it is iyi's own.
