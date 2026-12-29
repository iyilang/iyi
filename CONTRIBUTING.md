# Contributing

iyi began as a fork of [Crystal](https://github.com/crystal-lang/crystal), and it
is pre-release. If your issue is with Crystal the language, it belongs in
Crystal's tracker, not here; what belongs here is anything about the rules in
[SPEC.md](SPEC.md), the `.iyimod` artifact, or the compiler's behaviour on a
`.iyi` file.

## Building it

You need Git, `make` and `curl`: iyi is built by an earlier iyi, which `make`
fetches ([INSTALL.md](INSTALL.md#from-source)).

```console
$ make                    # .build/iyi and .build/iyi-fetch
$ ./bin/iyi run samples/iyi/hello.iyi
```

The gates in `bench/` compare that compiler with the one it was translated from,
which is written in Crystal, and until 0.24.0 deletes it they need both. It
wants LLVM 19 and Crystal to build it:

```console
$ export hosted=1         # what `make` builds, for this shell
$ make                    # .build/crystal and .build/iyi, the compiler written in Crystal
$ make iyi-native         # .build/iyi-native, iyi built by it
```

With `hosted=1`, `make` puts the files listed in `crystal-upstream.lock` into
`src/` and `spec/` from the pinned upstream commit. `./bin/crystal` does the same
when its upstream state is missing. Git ignores these files. To change one, run
`sh scripts/crystal-upstream.sh adopt path/to/file`, then `git add path/to/file`.
To discard an edit, run `sh scripts/crystal-upstream.sh restore path/to/file`.
A full clone has the commit locally. For an offline build, set
`IYI_CRYSTAL_UPSTREAM_SOURCE` to a repository with the pinned commit or
`IYI_CRYSTAL_UPSTREAM_CACHE` to a populated cache.

`./bin/iyi` runs whichever compiler was built last. `./bin/crystal` is Crystal's
own wrapper around the compiler written in Crystal: it compiles `.cr` files, and
it is what the specs and some of the benches use.

## What has to pass

One workflow, `.github/workflows/iyi.yml`, and it is the whole of CI:

```console
$ ./bin/crystal tool format --check src spec
$ ./bin/crystal spec spec/compiler/iyimod_spec.cr spec/compiler/iyi_import_spec.cr \
    spec/compiler/semantic/iyi_spec.cr spec/compiler/compiler_spec.cr
$ make compiler_spec primitives_spec std_spec
$ bash bench/samples_roundtrip.sh
```

The last one is the claim taken literally: it builds the samples, deletes the
imported modules' source, builds them again from the artifacts, and compares
what the two programs print.

A pull request runs the fast part of it, about half an hour, and less when it
touches only docs or only `bench/`; `scripts/ci_plan.py` says which jobs and
why. The whole of it, the samples round trip and every Windows and darwin job
included, runs on every push to master and nightly, so a failure only it can
see shows after the merge. Before merging a risky change, run the workflow on
its branch from the Actions tab for the whole of it. A push to any other
branch runs nothing.

## What this repository expects of a change

**A number, where the change is about speed.** `bench/build_speed.py` prints the
table and exits non-zero while the front-end target is unmet. SPEC.md records
what was measured and what was thrown away for the reason it records; a claim
without a measurement does not go in it.

**A sample or a spec, where the change is about the language.** The programs in
`samples/iyi` each document one part of the design, and they run in CI. The
prelude grows only when one of them needs something, which is why `basics.iyi`
exists: it is the first half hour, written down.

Tests of iyi behavior belong under `test/` as named cases in `*_test.iyi`
files. Run them with `make iyi_test` or `./bin/iyi test test/`.

**Crystal's licence and copyright stay.** iyi's source is derived from
Crystal's: Apache 2.0, Copyright 2012-2026 Manas Technology Solutions.
See [LICENSE](LICENSE), [NOTICE.md](NOTICE.md) and [NOTICE.repository.md](NOTICE.repository.md).
