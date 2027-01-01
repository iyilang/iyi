#!/usr/bin/env python3
"""Fails when Crystal's name stands in for iyi's own.

iyi is a permanent fork. Crystal is the language it came from, not its
identity, so the name is allowed only where it genuinely denotes Crystal: the
standard library a `--crystal` program compiles against, the licence and
provenance, the compatibility binary, and upstream's documentation kept beside
ours. Everywhere else it is leakage, and leakage is what this refuses.

    python3 bench/identity_floor.py            # check
    python3 bench/identity_floor.py --list     # every unallowed occurrence

Two layers, because either alone is fooled. PATHS catches a whole tree that
should have been renamed. LINES catches a name inside a file that was otherwise
cut over, which is the shape a skipped hunk leaves behind.

A new match is not automatically wrong. It is a claim that this occurrence
denotes Crystal rather than iyi, and the way to make that claim is to add it
here, in the same commit, with the reason. What this refuses is the version
where the name creeps back and nobody notices.

This is written in Python rather than shell on purpose: the first draft used
`grep -P`, the `grep` on the PATH inside a script has no `-P`, and every
allowlist test errored and failed OPEN. A gate that cannot fail is worse than
no gate, so the matching is done here where the semantics are exact.
"""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent

# Trees and files that are Crystal's, not iyi's. Each carries its reason.
ALLOWED_PATHS: list[tuple[str, str]] = [
    (r"(^|/)guide/from-ruby-crystal\.md$", "the guide page for readers who know Ruby or Crystal"),
    (r"^crystal-upstream\.lock$", "the pin and blob identities for upstream files"),
    (r"^scripts/crystal-upstream\.sh$", "materializes files from the pinned upstream tree"),
    (r"^bench/crystal_upstream_exercise\.sh$", "exercises the pinned upstream file materializer"),
    # Crystal's standard library. A `--crystal` program compiles against it,
    # and so does the compiler, which is a Crystal program (SPEC.md B.2).
    # `src/std/` is iyi's own library and is not in this exemption: a std
    # module that says "conforming to Crystal's X" is exactly what this gate
    # exists to catch, and forty-five of them arrived that way once.
    (r"^src/(?!compiler/|iyi/|std/)", "Crystal's standard library"),
    (r"^spec/std/", "that library's own specs"),
    (r"^spec/primitives/", "that library's primitives specs"),
    # Crystal's compiler, tested as Crystal: these suites assert Crystal's
    # semantics on `.cr` sources through the compatibility binary, and their
    # fixtures are Crystal programs naming Crystal's runtime symbols.
    (r"^spec/compiler/(codegen|semantic|parser|formatter|lexer|loader)/", "Crystal's own semantics, tested as Crystal"),
    (r"^spec/compiler/data/", "Crystal source fixtures"),
    (r"^spec/(syntax|std|wasm32_std)_spec\.cr$", "that library's spec entrypoints"),
    (r"^spec/support/", "the harness those suites share"),
    (r"^scripts/", "generators that emit Crystal's stdlib tables"),
    # Drives the compatibility binary by the name a user types.
    (r"^spec/compiler-cli/", "compatibility binary's CLI specs"),
    (r"^bench/spec_census\.py$", "compares examples against the original source names"),
    (r"^bench/spec_census\.ceiling$", "per-file paths include the compatibility binary's CLI specs"),
    # crystal-metric's port: each note beside a changed line says what the
    # Crystal original does there, which is the other language by name.
    (r"^bench/metric/", "a port that compares itself with the Crystal program"),
    # Provenance, licence, copyright.
    (r"^README\.crystal\.md$", "upstream's README, kept"),
    (r"^LICENSE", "Crystal's licence"),
    (r"^NOTICE(\.repository)?\.md$", "Crystal's copyright"),
    # The compatibility binary, shipped so `.cr` sources still build.
    (r"^bin/crystal", "the compatibility binary"),
    # Upstream's manual pages, artwork, and editor integration keyed on
    # Crystal's own type names.
    (r"^doc/man/crystal", "upstream's manual pages"),
    (r"^doc/assets/", "upstream's artwork"),
    (r"^etc/", "debugger and editor integration"),
    # Bootstrap toolchain lookup.
    (r"^Makefile\.win$", "bootstrap toolchain lookup"),
    (r"^shell\.nix$", "bootstrap toolchain lookup"),
    (r"^\.gitattributes$", "language detection for the .cr tree"),
    (r"^CODE_OF_CONDUCT\.md$", "Crystal's code of conduct, kept"),
    (r"^GC_DESIGN\.md$", "cites gcry, Crystal's collector, as prior art"),
    (r"^src/compiler/crystal\.cr$", "the compatibility binary's entrypoint"),
    # This gate names Crystal in order to say what it forbids, so it cannot be
    # subject to itself. Its own correctness is proved by the pass/fail probe
    # in `main`, not by its prose.
    (r"^bench/identity_floor\.py$", "the gate's own prose"),
    (r"^src/compiler/crystal_front\.cr$", "the front-end bench binary's entrypoint"),
    # Crystal's stdlib highlighter, and Crystal programs that used the compiler
    # as a library, still `require "compiler/crystal/syntax"`. This directory
    # is the shim that makes that path resolve.
    (r"^src/compiler/crystal/", "shims so Crystal's stdlib can still require the compiler"),
    # `init` and `spec` are in CRYSTAL_ONLY: `iyi init` answers "it belongs to
    # Crystal", so this file is only ever reached under the crystal name and its
    # banners are correct as written.
    (r"^src/compiler/iyi/tools/init\.cr$", "a Crystal-only command's implementation"),
    # These measure the compatibility binary against iyi, so naming it is the
    # measurement. `bench/identity_floor.py` is excluded above for its prose.
    (r"^bench/(build_speed|artifact_speed|incremental|macro_cost|runtime)", "benches that measure iyi against Crystal's library"),
    (r"^bench/(incremental|build_speed)/", "the generators those benches drive"),
    (r"^spec/(debug|spec_helper\.cr)", "the spec harness driving both binaries"),
    (r"^bin/check-compiler-flag$", "builds the compatibility binary twice"),
    (r"^bench/(machine_probe|dependency_floor|build_tool_floor|build_tool_scan)", "measures the compatibility binary, its libraries, and build tools"),
    (r"^spec/compiler/util_spec\.cr$", "specs Crystal's own util module"),
    (r"^samples/iyi/", "programs whose comments compare iyi with Crystal"),
    # The self-hosting platform support oracle. It verifies target triple parsing,
    # flags, naming, and linker command generation against the frontend iyi is
    # still bootstrapped from.
    (r"^bench/selfhost_platform_exercise\.sh$", "the frontend the selfhost platform support is checked against"),
    (r"^spec/compiler/stale/predefined_constants_spec\.cr$", "predefined constants in the Crystal module, tested for omission when unread"),
]

# Lines that name Crystal legitimately inside a file that is otherwise iyi's.
ALLOWED_LINES: list[tuple[str, str]] = [
    (r"crystal-upstream", "the pinned upstream files and the tool that materializes them"),
    (r"from-ruby-crystal|Ruby or Crystal prior", "the guide page for readers who know Ruby or Crystal: it denotes the other language"),
    (r"\"crystal\"\.starts_with\?\(\"cry\"\)", "a guide example string: the word is data, not the language's name"),
    (r"crystal_upstream_exercise\.sh", "the exercise for the pinned upstream files"),
    (r"^/(src|spec)/\S+$", "exact ignore paths for the pinned upstream files"),
    (r"IYI_CRYSTAL_UPSTREAM(?:_SOURCE|_CACHE|_EDITS)?", "settings for the pinned upstream files"),
    (r"the files iyi takes unchanged from Crystal are not in place", "the make refusal for missing upstream files"),
    (r"--crystal", "the compatibility mode's own flag"),
    (r'startswith\(\("IYI_", "CRYSTAL_"\)\)', "both prefixes of the variables Config.env reads, cleared for the command lines a gate runs"),
    (r"\b(the one|(the|not the) compiler) built on Crystal\b", "the compiler beside the one written in iyi, told apart by what it is written in"),
    (r"does not build Crystal sources|build Crystal sources, and #", "a source of the other language, which only that compiler reads"),
    (r"\(built on Crystal #", "the version line, which names the language first and, for its licence, what the compiler is built on"),
    (r"Crystal library effects are not classified", "stale testing refusal reason for crystal compatibility mode"),
    (r"shared Crystal entrypoint for stale gates|native Crystal launcher", "the Crystal launcher (bin/crystal) a stale gate or spec must start, named as the program it runs"),
    (r"CRYSTAL_CONFIG_LIBRARY_PATH", "the other toolchain's own environment variable, which its launcher sets before running its compiler"),
    (r"CRYSTAL_LOAD_DEBUG_INFO", "the runtime's own environment variable, read once by the first exception a process raises on Windows; the compiler keeps it out of a build's recorded inputs and names it in the comment that says so"),
    (r"CRYSTAL_LIBRARY_PATH", "the bootstrap Crystal package's own library-path variable: on Windows the RG8 def-body mutant is built by that toolchain, whose `.lib` files are in it, and the compiler prefers IYI_LIBRARY_PATH to it"),
    (r"crystal eval", "the other toolchain's `crystal eval` command, which the shared launcher runs"),
    (r"\$p\.Name -match .*\|crystal", "the process names a gate's kill-time stack dump looks for on Windows: the bootstrap toolchain's compiler runs as crystal.exe"),
    (r"category.*['\"]crystal['\"]", "stale testing refusal category for crystal compatibility mode"),
    # `bench/std_dependency_floor.sh` fails when a standard library module
    # reaches an ancestor dependency, and the failure has to say where the
    # reachable bindings are. They are Crystal's, under src/openssl, src/yaml,
    # src/xml, src/compress, src/digest, src/crypto and src/big, so the
    # sentence names the other language because that is what it denotes.
    (r"\bvendored Crystal bindings under", "the ancestor's bindings the std floor warns about"),
    # An install ships the other language's library under
    # `share/iyi/crystal`, and the file that made a stale upgrade fatal is
    # a file of *that* library: `crystal/dwarf.cr` requires `./dwarf/**`,
    # so a module a release deleted was still required. The installer, the
    # Makefile and the gate name it because that is the path on disk.
    (r"`crystal/dwarf\.cr`", "the other library's own file, named as a path"),
    # The same file, planted by the Windows job's upgrade check under the
    # prefix `install.ps1` writes: `share\iyi\crystal\crystal\dwarf\...`,
    # the other library's directory spelled with the platform's separator.
    (r"share\\iyi\\crystal\\crystal\\dwarf", "the other library's own directory, as the installed path"),
    (r"crystal_front", "the front-end bench binary"),
    (r"CRYSTAL_ONLY", "the list of commands that belong to Crystal"),
    (r"Crystal 1\.", "the upstream version this forked from"),
    (r"\bfork of Crystal", "provenance"),
    (r"README\.crystal", "provenance"),
    (r"Manas Technology", "copyright holder"),
    (r"crystal-lang\.org", "upstream's site"),
    (r"github\.com/crystal-lang", "upstream's repository"),
    # The tarball job builds on ubuntu:20.04 from Crystal's own 1.21.0
    # release, the bootstrap compiler the fork is built with: it prints its
    # version, and its libraries, `libgc.a` among them, are on disk under
    # `/usr/lib/crystal`, the path the job's LIBRARY_PATH names.
    (r"/usr/lib/crystal\b", "the bootstrap release's library directory, as a path"),
    (r"^\s*crystal --version$", "the bootstrap compiler reporting itself"),
    (r"[Cc]opyright.*Crystal", "copyright"),
    # The compiler still declares these names itself, in
    # `src/compiler/iyi/macros.cr`: `__crystal_pseudo_sizeof`,
    # `__crystal_pseudo_is_a?` and their siblings, with
    # `CRYSTAL_PSEUDO__NoReturn` and `CRYSTAL_PSEUDO__Void` as the types the
    # documentation stubs hang from. An exercise that instantiates them has to
    # spell them the way the compiler does, so the leak is upstream of the
    # exercise and renaming it there is the fix. Recorded rather than hidden,
    # so the rename stays visible as owed work instead of passing silently.
    (r"__crystal_pseudo", "an identifier the compiler declares today"),
    (r"CRYSTAL_PSEUDO__", "a type the compiler's documentation stubs declare today"),
    # Three arrivals from upstream's tarball work. `crystal/syntax_highlighter`
    # is a real path inside Crystal's standard library, and the reason the
    # tarball has to ship `compiler/`: the highlighter requires
    # `compiler/crystal/syntax`, Crystal's exception page requires the
    # highlighter, and Kemal requires the page. Naming it is the finding.
    (r"crystal/syntax_highlighter", "a path inside Crystal's standard library"),
    (r"Crystal::SyntaxHighlighter", "a class inside Crystal's standard library"),
    # Upstream's packaging, cited because iyi took a rule from it: their
    # build refuses a compiler that names a host library, and iyi's
    # package refuses the same thing. A reader who cannot find the file
    # cannot check the claim, so the filename travels.
    (r"omnibus/config/software", "a path inside upstream's packaging repository"),
    # Provenance of a *rule*, not a naming slip: where the fork keeps an
    # upstream semantic (lazy typing, in `iyi check`'s header) the honest
    # comment says which language the rule came from.
    (r"\binherited from Crystal", "provenance of an inherited semantic"),
    # The artifact header records which library a module was built against, and
    # an import across the two is refused by name in both directions. The field
    # is called what it means (SPEC.md IV.5).
    (r"crystal_library", "the header field naming the other library"),
    # Crystal's daemon is its own binary with its own socket: `iyi` and
    # `crystal` are one compiler with two command surfaces, and each looks up a
    # server named after the binary that was typed.
    (r"CRYSTAL_DAEMON_(BIN|SOCKET)", "the other command surface's own daemon"),
    # A message that has to name the language the *file* is written in: this
    # compiler reads both, and reporting a `.iyi` file of unreadable bytes as
    # "not a valid Crystal source file" named the wrong one. The line is the
    # choice between them, so it mentions both by necessity.
    (r'ends_with\?\(".iyi"\) \? "iyi" : "Crystal"', "the line that picks which language a file is"),
    (r"Crystal (caches|runs|raises|takes|answers|defines)", "a sentence about the other language"),
    # kostya's benchmark suite for the other language is a repository named
    # `crystal-metric`; iyi's port of it is measured against it by name.
    (r"\bcrystal-metric\b", "the name of the other language's benchmark suite"),
    (r"\bshared with Crystal", "the one-name rule (SPEC.md III.1.7a) naming the other language"),
    # `iyi migrate` and `iyi bind` are about the other language by
    # definition: a Crystal project, a Crystal file kept as Crystal, the
    # tree's own output compared against what Crystal answered. Their
    # gates say "Crystal" because that is the input.
    # Word-bounded on purpose. Without the `\b` the alternation matched
    # inside other words, so `this Crystal` was allowed by the `is` branch
    # and `thin Crystal` by `in`: any sentence at all could be exempted by
    # the letters that happened to precede the name. Found by planting a
    # leak to check this gate could see one, which it could not.
    (r"\b(a|the|as|ordinary|becomes|is|in|not|One|A) Crystal", "a sentence about the other language"),
    (r"\bwhich is the lookup Crystal performs", "a sentence about the other language"),
    (r"\bevery Crystal bang|Crystal ignores", "a sentence about the other language's rule"),
    (r"\b(are|stay|stays|stayed|still) Crystal", "a sentence about files that keep being the other language"),
    (r"crystal_shards", "the module a migrated tree keeps its shard requires in"),
    (r"crystal_shop|crystal\.(out|err)|CRYSTAL=|\$CRYSTAL\b", "the gate's own Crystal arm"),
    (r"struct Int32", "the fixture's reopening of a library type"),
    (r"\bstays Crystal", "where a reopening belongs (SPEC.md III.6)"),
    (r"Crystal::EventLoop", "a class inside Crystal's standard library"),
    # Crystal's DWARF reader, arriving with the 1.22 merge: the spec exercises
    # `Crystal::DWARF` directly, and that is the namespace the class is
    # actually in, on the `--crystal` side this fork keeps whole.
    (r"Crystal::DWARF", "a namespace inside Crystal's standard library"),
    # A constant `openssl_ext` defines inside its own `lib`, named for the
    # language whose `IO` it bridges. A boundary that reopens a namespace the
    # library already has must not assign it twice, and naming the one that
    # caught it is the finding.
    (r"CRYSTAL_BIO", "a constant a shard defines, named for the other language"),
    # The GitHub organisation two of the shards these gates pin are published
    # under. A dependency's coordinates are not prose and there is no other
    # spelling of them: `crystal-community/jwt` is where `shards install` looks.
    (r"github: crystal-community/", "a shard's own coordinates"),
    # And the driver's, for the same reason: `crystal-lang/crystal-sqlite3` is
    # where `shards install` looks and there is no other spelling of it.
    (r"github: crystal-lang/", "a shard's own coordinates"),
    # `samples/iyi/hello.iyi` line 115 builds `User.new("crystal")`, so the
    # greeting it prints carries that name. The hero quotes the run, and the
    # word is data the program printed rather than a language being renamed.
    (r"Hello, crystal!", "a line a sample prints, quoted from a real run"),
    (
        r"Crystal's (own|library|licence|license|compiler|semantics|stdlib|"
        r"standard|prelude|codegen|cache|interpreter|fibers|ecosystem|list|"
        r"requirements|answer|version|numbers|README)",
        "a sentence about the other language",
    ),
    (
        r"the Crystal (project|language|compiler|standard|library|ecosystem|"
        r"binary|bootstrap|stdlib)",
        "a sentence about the other language",
    ),
    (r"\bas Crystal\b", "a comparison with the other language"),
    (r"\bthan Crystal\b", "a comparison with the other language"),
    (r"Crystal\b.*(shard|Kemal|ecosystem)", "the ecosystem it borrows"),
    # The compiler is a Crystal program, built by a Crystal bootstrap, and
    # ships a second binary called `crystal`. Naming that toolchain is not
    # leakage: it is the build saying which compiler compiles this one.
    (r"bin/crystal|\.build/crystal|make crystal|crystallang/crystal", "the bootstrap and compatibility binaries"),
    (r"\\bin\\crystal\.bat\b", "the Windows compatibility wrapper running Crystal specs"),
    (r"crystal (spec|build|run|tool|env|deps|version)\b", "a command run against those binaries"),
    (r"CRYSTAL_(VERSION|PATH|HAS_WRAPPER|SPEC_|ONLY|BIN|ENV|FORMATTERS|WORKERS|BOOTSTRAP_)", "read by Crystal's runtime, bootstrap or wrapper"),
    # `Config.env` reads `IYI_<name>` and then the compatibility binary's
    # `CRYSTAL_<name>`; a child compiler run with neither set clears both.
    (r'"CRYSTAL_OPTS" => nil', "the compatibility name Config.env falls back to, cleared for a child"),
    # The old warning text, quoted where its fix is told and checked: the
    # entry says what `check` printed, the gate that it prints it no more.
    (r"\(run `crystal$|grep -qi crystal colon\.out", "the replaced warning, quoted by its fix and its gate"),
    (r"__crystal_|crystal_type_id|crystal_instance_type_id|LibCrystalMain", "Crystal's runtime ABI symbols"),
    (r"Crystal::(LLVM_VERSION|VERSION|DESCRIPTION|ABI)", "constants the bootstrap injects"),
    (r"Crystal\.format|\bmodule Crystal\b", "Crystal's own API, called or reopened"),
    (r"```crystal", "a fenced code block's language tag"),
    # What a build and a package of iyi are without: the archives' jobs and gate and the makefile say so, and deny it.
    (r"no Crystal and no LLVM|No Crystal and no LLVM|LLVM (?:and|or) Crystal", "a toolchain a build of iyi does not have"),
    (r"TRIPWIRE_TOOLS=", "programs a build may not start"),
    (r"Crystal sources are there", "files a package may not hold"),
    # A switch 0.22.0 had, and the words help may not hold now.
    (r"mcmodel\|crystal\||word for word in \(.Crystal", "a switch and words that are gone"),
    (r"samples/crystal/", "programs an older release had, for Crystal's library"),
    (r"src/crystal/", "a path inside Crystal's standard library"),
    (r"name: crystal\b", "the CI artifact holding that binary"),
    (r"sdogruyol/gcry|gcry", "Crystal's collector, cited as prior art"),
    (r"\bvalid Crystal source", "the formatter's message on a `.cr` source"),
    (r"Crystal (could not|does not|reads|ships|has|is the language|cannot|of course)", "a sentence about the other language"),
    (r"\b(and|as|a|an|ordinary|shared|the) Crystal (one|program|shard|source|binary|proc|truth)", "a sentence about the other language"),
    (r"Crystal's", "a sentence about the other language"),
    # The Makefile's targets and the binaries they build. `make crystal` builds
    # the compatibility binary, `crystal-front` the front-end bench binary, and
    # `crystal-daemon` the build daemon that binary execs. Those are their names.
    (r"crystal-front|crystal-daemon|IYI_DAEMON_BIN", "binaries named for the compatibility binary"),
    # Built as `crystal`, that binary's `spec` and `eval` name their programs
    # `crystal-run-<basename>-<pid>.tmp` in the shared cache; the compiler's
    # sweep lists both runner names, and the gate plants those files by name.
    (r"crystal-run-spec-|RUNNERS = \{\"iyi\", \"crystal\"\}", "the compatibility binary's leftover programs, by their name on disk"),
    (r"^\.PHONY: crystal|^crystal[:-]|^all: crystal|^build: crystal|make clean crystal|install crystal", "Makefile targets building those binaries"),
    (r"share/crystal|doc/crystal|DATADIR\)/doc", "where Crystal's library and docs install"),
    (r"CRYSTAL \?=|previous crystal compiler", "the bootstrap compiler the build reads"),
    # Crystal's own API, called from a compiler that is a Crystal program.
    (r"Crystal::(Digest|System|Macros|Repl)", "Crystal's stdlib API"),
    (r"Crystal::BUILD_COMMIT", "the hosted compiler's build-commit global, which lower_gate.iyi names `<hosted>::BUILD_COMMIT` and the build-constant probe names by its module"),
    (r'require "crystal/', "a require of Crystal's stdlib"),
    (r"crystal_(malloc|realloc|raise|type_id|instance_type_id)", "Crystal's runtime ABI symbols"),
    # The `Crystal` module the compiler DEFINES in the program it compiles:
    # a program reads `Crystal::VERSION`, so the constant is the language's.
    (r"define_crystal_|types\[\"Crystal\"\]|@crystal\b|crystal\.types", "the Crystal module a compiled program reads"),
    # Crystal's library, licence, docs and shell completions install under
    # Crystal's name because they are Crystal's files.
    (r"DATADIR\)/(crystal|licenses/crystal|bash-completion|zsh|fish)", "where Crystal's files install"),
    (r"completions/crystal|_crystal|crystal\.fish", "Crystal's shell completions"),
    (r"clean_crystal|crystal-next", "the compatibility binary's build rules"),
    # A backtick-quoted `crystal ...` is the compatibility binary, named as a
    # command. Prose and comments say it constantly, because half the point of
    # the fork is explaining which binary does what.
    (r"`crystal[ `-]|`\.?/?bin/crystal", "the compatibility binary, quoted as a command"),
    (r"/crystal-cache|/x/crystal|/tmp/x/crystal", "a path in the prefix-is-not-a-parent example"),
    (r"Crystal name|\ba Crystal (program|project|file|one|source|style|proc)", "a sentence about the other language"),
    (r"Crystal (type|types|code|docs|projects|which this compiler)", "a sentence about the other language"),
    (r"\bin Crystal\b|\bto Crystal\b|\bbelongs to Crystal|\bof Crystal\b", "a sentence about the other language"),
    (r"crystal\.\*|Usage: crystal|\bprint Crystal environment|crystal <command>", "the compatibility binary's own banner and log source"),
    (r'program_name : String = "crystal"', "the documented default, set by the entrypoint"),
    (r"with crystal\]|the crystal compiler package|~/\.cache/crystal", "the compatibility binary's build and cache"),
    (r"'crystal deps' has been removed", "a message about a removed Crystal command"),
    (r"Crystal (requires|spells|passes|puts|duck-types|monomorphises|exception|Core Team)", "a sentence about the other language"),
    (r"\bthe way Crystal|\bway Crystal does|\brather than a Crystal|\bthan Crystal", "a comparison with the other language"),
    (r"crystal@manas\.tech", "the copyright holder's address"),
    (r'"Crystal"\.scan|/Crystal/|"Crystal"\.', "the word as test data in a macro spec"),
    (r"Crystal::Rx", "the compiler's own engine, named for its namespace"),
    (r'parsed\["crystal"\]|"crystal" *=>', "shards' own manifest key"),
    (r"crystal-release|src/compiler/crystal\.cr|clean_cache crystal", "the compatibility binary's build"),
    (r"names crystal in the same banner|program_name = \"crystal\"", "the spec that pins the compatibility name"),
    (r"from-crystal|reads CRYSTAL_PATH when IYI_PATH", "the spec that pins the Crystal env-var fallback"),
    # SPEC.md III.13. The list of a program's own marked modules is a constant
    # the compiler defines in the `Crystal` module a compiled program reads,
    # beside `Crystal::VERSION`; `iyi migrate`'s reason says what the module
    # was migrated from; and `bench/unsafe.sh`'s last step holds that the
    # check leaves `--crystal` and `.cr` programs alone, reading a test word.
    (r"Crystal::IYI_UNSAFE_MODULES", "the Crystal module a compiled program reads"),
    (r"migrated from Crystal that uses", "what a migrated module's reason says it came from"),
    (r'Crystal is unaffected|"crystal"\.to_unsafe', "bench/unsafe.sh's step on the other language"),
    # Backticks required. A bare `CRYSTAL_DAEMON` matched the Makefile's
    # `CRYSTAL_DAEMON_BIN`, which the cutover had renamed to `IYI_DAEMON_BIN`,
    # and so hid a real break: upstream's new `check_daemon_matches` expanded
    # an undefined variable, ran `--version` on a directory, and reported the
    # daemon's version as empty. An allowlist entry wide enough to cover a
    # defect is not an allowlist entry.
    (r"CRYSTAL_#\{name\}|`CRYSTAL_DAEMON(_SOCKET)?`|crystal docker image", "the fallback that keeps Crystal's env vars working"),
    # The same fallback, in the sentence that refuses a cache directory.
    # `Config.env` reads `IYI_CACHE_DIR` and then `CRYSTAL_CACHE_DIR`, so the
    # refusal names whichever of the two is set: a sentence about
    # `IYI_CACHE_DIR` read by somebody who set the other one names a variable
    # they do not have. Backticked or quoted, by the rule above — a bare
    # `CRYSTAL_CACHE_DIR` would cover a slip as well as this.
    (r'`CRYSTAL_CACHE_DIR`|: "CRYSTAL_CACHE_DIR"|"?CRYSTAL_OPTS"?|"?CRYSTAL_CACHE_DIR"?', "the variable the other command surface's author set, or locator variables in stale/compiler_env"),
    # The bootstrap compiler's cache, set beside iyi's in the gate that reads
    # the broken copy's objects out of it: the bootstrap reads no other name.
    (r'CRYSTAL_CACHE_DIR="\$WORK/\$label-cache"', "the bootstrap compiler's cache, where bench/symbol_names.sh reads its broken copy"),
    (r'"crystal_version"',
     "the Crystal compiler identity recorded in the native IR oracle manifest"),
    (r'^# Normalize external LLVM/Crystal transport only;',
     "the LLVM layout oracle compiled from Crystal, not the iyi driver under test"),
    # The linker's search path, in the gate that proves the binaries build
    # with bdw-gc unreachable. `IYI_LIBRARY_PATH` is not a substitute: it adds
    # to the default search path where `CRYSTAL_LIBRARY_PATH` replaces it, and
    # the swap made that gate pass with the collector back on the binaries,
    # which is to say it stopped measuring anything. The build runs through
    # `./bin/crystal`, so the variable that governs it is Crystal's. Backticked
    # or assigned, by the rule above, so a bare mention is still caught.
    (r'`CRYSTAL_LIBRARY_PATH`|CRYSTAL_LIBRARY_PATH="\$EMPTY"',
     "the search path the build's own compiler reads, where iyi's adds instead of replacing"),
    # The Windows job installs the other language's own package, because the
    # compiler is still a Crystal program (SPEC.md B.2) and Windows has no
    # second way to bootstrap it: upstream's action, the version it is asked
    # for, and the search path that package's `crystal env` answers with,
    # handed to the job's environment so `make -f Makefile.win` can read it.
    # Each names upstream's artifact, not this compiler.
    (r"crystal-lang/install-crystal", "upstream's action, which installs the bootstrap compiler"),
    (r"^\s*crystal: \d", "the bootstrap compiler's version, that action's own input"),
    (r'"CRYSTAL_LIBRARY_PATH=\$lib"', "the bootstrap package's search path, put in the job's environment"),
    (r"search=\$\{CRYSTAL_LIBRARY_PATH:-\}",
     "the same search path, read by the LLVM bridge's flag helper when ours is unset: the Windows job sets no other"),
    # The compiler reads `CRYSTAL_EXEC_PATH` where `IYI_EXEC_PATH` is unset, so a
    # gate that must find a helper by the compiler's own directory unsets both.
    (r"env -u IYI_EXEC_PATH -u CRYSTAL_EXEC_PATH", "unsetting the compatibility name the compiler also reads"),
    (r"Crystal on the machine|\ba Crystal\b", "a sentence about the other language"),
    # Comments citing Crystal's own source, DWARF producer strings, and the
    # version banner's "a fork of Crystal X" clause. All name the other
    # language or upstream's files, none is a name a person is shown as ours.
    (r"crystal/(tools|dwarf|system)/", "a path inside Crystal's own source"),
    (r'"Crystal" *<<|"Crystal", is_optimised|io << "Crystal "', "the DWARF producer and version banner naming upstream"),
    (r"\b(compiled|interpreted|valid|future|in) Crystal\b", "a sentence about the other language"),
    (r"Crystal (only ever|refuses|injects|module|needs|repository|path)", "a sentence about the other language"),
    (r"crystal (was compiled|code|repository)|in crystal\b|\.crystal\b", "a sentence about the other language"),
    (r"Crystal source files", "the formatter's description of `.cr` input"),
    (r"\$crystal|\$CRYSTAL\b|\$\{CRYSTAL\}|regex crystal", "a shell variable and a type-name list"),
    (r"Crystal (resolves|infers|compiles|writes|builds|already|narrows|standard library)", "a sentence about the other language"),
    (r"\bother Crystal|the crystal\b|as crystal\b|CONST \(Crystal\)", "a sentence about the other language"),
    (r"crystal-lang/crystal#", "an upstream issue reference"),
    (r"^\s*#\s+Crystal (and|is|are|does|has|was)\b", "a wrapped sentence about the other language"),
    (r"^\s*#\s*(is|are) Crystal\b", "a wrapped sentence about the other language"),
    # A comment whose sentence about the other language wraps, leaving
    # `Crystal` as the last word on the line with its verb on the next.
    (r"(#|\*) .*\bCrystal$", "a wrapped sentence about the other language"),
    (r'"cr", "crystal"|crystal language tag', "the fenced-block language tag the formatter normalises"),
    (r'File\.join\(iyi_exec_path, "crystal"\)', "the spec runner finding the Crystal-only binary"),
    (r"Crystal (docker|is unable|compiler built with)", "the bootstrap toolchain and its diagnostics"),
    (r"Codegen \(crystal\)", "a progress label for the Crystal codegen stage"),
    (r"predefined types|C functions to Crystal procs", "Crystal's own type setup"),
    # 0.2.0 ships Crystal's standard library inside the tarball so `--crystal`
    # works in what people download. It installs under `share/iyi/crystal`,
    # which names the library it holds.
    (r"share/iyi/crystal|/iyi/crystal", "where an older release put Crystal's library"),
    (r"\$\(O\)/crystal", "the compatibility binary the build compares against"),
    (r'compiler/crystal/syntax', "the shim path Crystal's stdlib requires"),
    (r"Compatible with Crystal", "what the shard manifest says iyi is compatible with"),
    (r"\bwhere Crystal uses the plain verb", "a sentence about the other language"),
    # `bench/doc_numbers.py` holds the patterns that match the docs' own
    # sentences, so it quotes SPEC's "lines, Crystal, forked" verbatim.
    (r"lines, Crystal, forked", "a pattern matching SPEC's own sentence"),
    # `tool bind` writes an artifact for a `--crystal` consumer, so two of the
    # things it carries are Crystal's and are named for it. `crystal_types` is
    # the set of names that consumer already has from Crystal's library, which
    # is what decides whether a bound shard may name a type. `crystal_requires`
    # is the `require`s a shard's source made that resolved into Crystal's
    # library, replayed in the artifact because the consumer's prelude does not
    # hold every file of it. Renaming either would claim a name iyi does not own.
    # `crystal_private` is the other half of that question: the names Crystal's
    # library declares `private`, which a bound shard may *hold* a value of and
    # may not write down. Same table, same language, one predicate apart.
    (r"crystal_types|crystal_requires|crystal_private", "what a --crystal consumer already has, carried by name"),
    (r"a \*Crystal\* source", "a sentence about the other language"),
    (r'TRIPWIRE_TOOLS="\$TRIPWIRE_TOOLS crystal iyi"', "the seeded tests deny the Crystal compiler by its name"),
]

PATH_RES = [(re.compile(p), why) for p, why in ALLOWED_PATHS]
LINE_RES = [(re.compile(p), why) for p, why in ALLOWED_LINES]
NEEDLE = re.compile("crystal", re.IGNORECASE)


def tracked_files() -> list[str]:
    # `-c safe.directory=*` is required inside the crystal docker image:
    # checkout writes files owned by a different user than the container,
    # git 2.35+ refuses `ls-files` with exit 128, and a gate that crashes
    # is a gate that is not checking.
    #
    # `--others --exclude-standard` adds files that exist but are not staged
    # yet, so a local run sees what CI will see. Without it a new file was
    # invisible until `git add`, every local run passed, and the gate first
    # spoke on the pull request. Twice, the second time on this file's own
    # sibling. Ignored files stay ignored, which is what `--exclude-standard`
    # is for.
    def ls(*args: str) -> list[str]:
        return subprocess.run(
            ["git", "-c", "safe.directory=*", "ls-files", *args],
            cwd=REPO,
            capture_output=True,
            text=True,
            check=True,
        ).stdout.splitlines()

    return sorted(set(ls()) | set(ls("--others", "--exclude-standard")))


def path_allowed(rel: str) -> str | None:
    for rx, why in PATH_RES:
        if rx.search(rel):
            return why
    return None


# In prose, `Crystal` capitalised is the other language's proper name, and the
# fork explaining its relationship to it is the point of these documents. What
# stays checked in them is lowercase `crystal`, because that is what a binary, a
# path, a command, an environment variable and a URL are spelled with - and a
# wrong one of those sends a person somewhere real. The security-advisory link
# in CODE_OF_CONDUCT.md pointed at another owner's repository, and that is the
# shape this keeps looking for while letting the prose alone.
# `.mdx` is a lesson: prose with components in it, and the same reasoning
# applies to it as to `.md`.
PROSE_DOC = re.compile(r"\.mdx?$")
LOWER_NEEDLE = re.compile(r"crystal")


def line_allowed(line: str, rel: str = "") -> str | None:
    for rx, why in LINE_RES:
        if rx.search(line):
            return why
    prose = PROSE_DOC.search(rel)
    if prose and not LOWER_NEEDLE.search(line):
        return "the other language's name, in prose"
    return None


def main() -> int:
    show_all = "--list" in sys.argv
    path_hits: list[str] = []
    line_hits: list[tuple[str, int, str]] = []

    for rel in tracked_files():
        if path_allowed(rel):
            continue

        if NEEDLE.search(rel):
            path_hits.append(rel)

        fp = REPO / rel
        try:
            text = fp.read_text()
        except (UnicodeDecodeError, OSError, IsADirectoryError):
            continue
        for n, line in enumerate(text.splitlines(), 1):
            if NEEDLE.search(line) and not line_allowed(line, rel):
                line_hits.append((rel, n, line.strip()[:120]))

    if not path_hits and not line_hits:
        print("iyi owns its name")
        return 0

    print("CRYSTAL'S NAME IS STANDING IN FOR IYI'S")
    print()
    limit = None if show_all else 30
    for rel in path_hits[:limit]:
        print(f"PATH  {rel}")
    if limit and len(path_hits) > limit:
        print(f"      ... and {len(path_hits) - limit} more paths")
    print()
    for rel, n, line in line_hits[:limit]:
        print(f"LINE  {rel}:{n}  {line}")
    if limit and len(line_hits) > limit:
        print(f"      ... and {len(line_hits) - limit} more lines")

    by_file: dict[str, int] = {}
    for rel, _, _ in line_hits:
        by_file[rel] = by_file.get(rel, 0) + 1
    print()
    print(f"paths: {len(path_hits)}    lines: {len(line_hits)}    files: {len(by_file)}")
    if by_file and not show_all:
        print()
        print("worst files:")
        for rel, n in sorted(by_file.items(), key=lambda kv: -kv[1])[:10]:
            print(f"  {n:6}  {rel}")
    print()
    print("Each is a place iyi is called Crystal. If an occurrence genuinely")
    print("denotes the other language, add it to ALLOWED_PATHS or ALLOWED_LINES")
    print("in this script, in the same commit, and say why.")
    return 1


if __name__ == "__main__":
    sys.exit(main())
