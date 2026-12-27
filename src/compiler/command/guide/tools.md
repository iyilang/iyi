# Tools

Every verb answers `--help`. Most have `--json` or `-f json` for programs.

## The edit loop

```sh
iyi mod context app/users.iyi    # the module and its imports' signatures only
iyi check app/users.iyi          # type-check, no binary
iyi check -f json app/users.iyi  # errors as data, with suggested edits
iyi fix app/users.iyi            # apply the compiler's did-you-mean edits
iyi test --affected app/users.iyi
```

## Looking things up

```sh
iyi doc std/json                 # a module's exported surface and docs
iyi doc String                   # a prelude type's methods
iyi guide errors                 # this guide, offline
```

## Other verbs

| Verb | Does |
| --- | --- |
| `iyi run --sandbox FILE` | run code as WebAssembly that reaches nothing; needs `wasmtime` |
| `iyi build --release` | optimised binary |
| `iyi build --debug` | variables and types for a debugger |
| `iyi build --target TRIPLE` | a program for another system |
| `iyi fmt [--check]` | format files |
| `iyi vet` | report unreachable code |
| `iyi mod dump FILE.iyimod` | print a compiled module's interface |
| `iyi lsp` | language server over stdio |
| `iyi mcp` | these verbs as Model Context Protocol tools |
| `iyi doctor` | where the library and the cache are, and whether a program builds |
| `iyi env` | the paths and settings in use |

## Agents

`iyi guide skill` prints a short skill file for coding agents. Install it where
your agent reads skills, for example:

```sh
mkdir -p .claude/skills/iyi && iyi guide skill > .claude/skills/iyi/SKILL.md
```
