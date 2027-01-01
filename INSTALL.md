# Installing iyi

The released version is 0.22.0. 0.23.0 is tried as a candidate, by name:
`IYI_VERSION=0.23.0-rc2` in front of `sh` installs the second one once it is
tagged, and the installers stay on 0.22.0 until 0.23.0 is out. [README.md](README.md#install) has the two-line install; this file is
what those lines check, how to do the same by hand, and what a compiler and a
program built by it depend on.

## Linux and macOS

```sh
curl -fsSL https://raw.githubusercontent.com/iyilang/iyi/master/install.sh | sh
~/.local/bin/iyi run ~/.local/share/iyi/samples/hello.iyi
```

[`install.sh`](install.sh) (POSIX sh over `curl` and `tar`) picks the
tarball for your machine, linux-x86_64, linux-arm64 (from 0.23.0 on) or
darwin-arm64, and refuses anything
else. It checks the tarball against the release's `SHA256SUMS` and unpacks
nothing on a mismatch, and nothing when `SHA256SUMS` cannot be fetched: every
release from 0.12.0 on publishes one. It fetches over HTTPS only.
`IYI_PREFIX` moves the destination and `IYI_VERSION=0.22.0` pins a release.
By hand it is the same check (`shasum -a 256` where there is no `sha256sum`)
and the same two lines:

```sh
sha256sum -c --ignore-missing SHA256SUMS
tar -xzf iyi-0.22.0-linux-x86_64.tar.gz -C ~/.local
~/.local/bin/iyi run ~/.local/share/iyi/samples/hello.iyi
```

### Where an archive was built

`SHA256SUMS` is published from the same place as the archives, so it says a
download arrived whole. The release job also records a build provenance
attestation for each archive and for `SHA256SUMS`: a statement, signed with
the identity GitHub gives that workflow run, that the file came out of
`.github/workflows/iyi.yml` in this repository. The
[GitHub CLI](https://cli.github.com) checks a downloaded file against it:

```sh
gh attestation verify iyi-<version>-linux-x86_64.tar.gz --repo iyilang/iyi
```

The same line takes the other tarballs, the Windows zip or `SHA256SUMS`, and
fails for a file no run of that workflow produced. A release cut before the
job recorded attestations has none, and `gh` says so. The installers check
the checksum and not the attestation, which needs `gh`.

The tarball is relocatable and carries every library a program can ask for:
iyi's own 1,641 KB prelude and the 6,826 KB of `src/std` that `import std/...`
resolves to. `bin/iyi` finds both beside itself, so there is nothing to
configure. `bin/iyi` is written in iyi and built by iyi. It writes a program's
machine code and links it itself, so building one asks for no C compiler and no
LLVM; a program that binds a C library is linked by `cc` on Linux and macOS, and
by Microsoft's linker on Windows. CI unpacks the archive in a bare Ubuntu 20.04
image with nothing added to it and builds a program there.

Up to 0.22.0 `iyi` was a compiler built on Crystal. What only that one did is
gone, and a command line that asks for it is refused by name: Crystal's sources
and `--crystal`, `iyi bind`, `iyi migrate`, `iyi daemon`, LLVM's output,
`--mcmodel`, `-Dgc_none`, `-Dgc_boehm` and `-Dheap_partitions`. An update takes
away the `iyi-daemon` and the library of Crystal's an earlier release brought.

The archive also carries `bin/iyi-fetch`, the HTTPS helper, beside `bin/iyi`.
It verifies certificates with `std/tls` against the platform's roots, or
`SSL_CERT_FILE` and `SSL_CERT_DIR` when either is set, and has no way to turn
that off. What it does not check: revocation is a stapled OCSP response alone
(no CRL is read and no responder asked); a wildcard certificate may match a
name under a public suffix (`*.co.uk`), as Go's verifier allows; and a
redirect to a loopback or private address is followed, as cross-host
redirects are. Its `--deadline-ms` bounds everything but DNS resolution,
which `std/socket` does not bound. Its error lines may name a proxy's host
and port, never its credentials.

**Linux** needs a kernel for x86-64, or from 0.23.0 on for arm64, and nothing
else: `iyi` and `iyi-fetch` are static executables, which load no libc, glibc or
musl.

**macOS** 14.4 is the floor for the compiler and for every program it builds:
the collector's helper threads sleep on the public futex API that release
added (GC_DESIGN.md, "darwin's helpers park").

## Windows

```powershell
irm https://raw.githubusercontent.com/iyilang/iyi/master/install.ps1 | iex
& "$env:LOCALAPPDATA\Programs\iyi\bin\iyi.exe" run "$env:LOCALAPPDATA\Programs\iyi\share\iyi\samples\hello.iyi"
```

The release also carries `iyi-0.22.0-windows-x86_64.zip`, and
[`install.ps1`](install.ps1) installs it the way `install.sh` installs the
tarball: checksums first, `IYI_PREFIX` and `IYI_VERSION` honoured, default
prefix `%LOCALAPPDATA%\Programs\iyi`, `<prefix>\bin` added to the user's
`PATH`, no administrator. Saved to disk rather than piped, run it as
`powershell -ExecutionPolicy Bypass -File install.ps1`. By hand:

```powershell
Expand-Archive iyi-0.22.0-windows-x86_64.zip -DestinationPath "$env:LOCALAPPDATA\Programs\iyi"
& "$env:LOCALAPPDATA\Programs\iyi\bin\iyi.exe" run "$env:LOCALAPPDATA\Programs\iyi\share\iyi\samples\hello.iyi"
```

`iyi.exe` links a program itself and needs nothing else, unless the program
binds a C library. That one is linked with the Visual C++ build tools: the MSVC
toolset and the Windows SDK, e.g. Visual Studio Build Tools with "Desktop
development with C++". iyi finds Microsoft's linker and the SDK's libraries
through the registry, so no developer prompt and nothing on `PATH` is needed.

The zip carries `bin\iyi.exe`, `bin\iyi-fetch.exe`, iyi's prelude and `src/std`.

## Going back, and removing it

An older release installs over a newer one: `IYI_VERSION=0.22.0` before `sh`,
or `$env:IYI_VERSION = '0.22.0'` before the Windows line. Take the installer of
the lines above, which knows every file a release has had.

`install.sh` writes down what it unpacked, so removing it takes nothing else:

```sh
cd ~/.local && grep -v '/$' share/iyi/installed-files | while IFS= read -r f; do rm -f -- "$f"; done
rm -rf ~/.local/share/iyi ~/.local/share/licenses/iyi ~/.cache/iyi
```

On Windows remove `%LOCALAPPDATA%\Programs\iyi` and its `bin` from your `PATH`;
`iyi env` says before that where the cache is.

## From source

iyi is built by an iyi: an earlier release, the *seed*. No Crystal and no LLVM is
needed, only Git, `make` and `curl`, and to begin with iyi 0.22.0, as this source
does, a C compiler, because that release links through one, and 9 GB of memory.

```console
$ make                                  # `iyi` and `iyi-fetch`
$ ./bin/iyi run samples/iyi/hello.iyi   # run it out of the checkout
$ sudo make install_iyi                 # or install it, PREFIX=/usr/local
```

`seed.lock` names the release and the SHA-256 of its archives. `make` fetches it
and refuses one that is not that archive. `make seed=/path/to/bin/iyi` takes a
compiler that is on the machine already, and `IYI_SEED_ARCHIVE=FILE` an archive
that was fetched before, for a build without a network. On Windows it is
`make -f Makefile.win` with the same words, and Git for Windows for its shell.

The seed compiles this source, and the compiler that comes out compiles it once
more: that second one is `iyi`. `make fixed_point` has it compile the source a
third time and compares the two byte for byte, and a release is made no other
way. So whatever seed you begin with, the compiler you end with is the same.

Where it began: 0.22.0 and every release before it was a Crystal program, built
by Crystal and LLVM. That compiler built the first iyi written in iyi, once, and
every one since is built by the one before.

On a system `seed.lock` names no archive for, build a compiler for it where one
runs, `make iyi_for target=TRIPLE`, copy `.build/for/TRIPLE/iyi` over and give it
to `make` as the seed. The first archive for Linux on arm64 was made so.

The compiler written in Crystal is still in the repository: the gates in
`bench/` compare the two. `make hosted=1` builds it, with Git, LLVM and Crystal
1.21 (`src/llvm/ext/llvm-versions.txt` lists every LLVM it accepts), and writes
the files in `crystal-upstream.lock` into `src/` and `spec/` first. It is no
part of iyi, is in no release, and goes with 0.24.0.

## Targets

An iyi program is built for `x86_64-linux-gnu`, `x86_64-linux-musl`,
`aarch64-linux-gnu`, `aarch64-linux-musl`, `aarch64-darwin`,
`x86_64-windows-msvc`, `wasm32-wasi`, and `wasm32-unknown-unknown`, on any of the
systems the compiler runs on: `iyi build --target TRIPLE` writes the program, and
with `--cross-compile` its object, and the command that links it there.

The compiler links a wasm32 program itself. One with C of its own is linked by
wasi-sdk (`WASI_SDK`, or `/opt/wasi-sdk`): its clang for wasm32-wasi, its
`wasm-ld` for `wasm32-unknown-unknown`, which has neither libc nor WASI. The
ES-module loader for the latter is installed at
`share/iyi/src/iyi/wasm/iyi.mjs`. The import and export contract is in
SPEC.md III.12.1. Freestanding tasks need JSPI for a park; wasm32-wasi has
no concurrency runtime.

For a browser release, `--release` omits DWARF but keeps function names for
stack traces.

## What a program depends on

On Linux nothing: a program is one static executable that loads no library, asks
the kernel directly and can be copied to any Linux of its processor, with
`--static` or without. On macOS it links `libSystem`, Apple's only supported
interface, and on Windows the system's own DLLs: `kernel32` and `ucrtbase`, and
`ws2_32` or `advapi32` where it uses sockets or entropy. A wasm32 build is one
self-contained module. The collector is iyi's own and adds no library.
`iyi` itself is such a
program, and no archive is made of one that loads more (`scripts/package-closed.sh`).

A program that binds a C library itself (`lib`, `@[Link]`) loads that library,
and on Linux the libc it needs.

## Shipping a program through npm

[`samples/npm`](samples/npm) shows a launcher package with optional native
packages for Linux x64, macOS arm64 and Windows x64. The launcher forwards
arguments and standard streams, and reports an unsupported platform or a
missing package. Each native package declares its `os` and `cpu`, so npm
installs the matching binary. This recipe does not cover Linux arm64, musl,
or other platforms.

Build the program for each platform on that platform, then assemble its
package. For example, on Linux x64:

```sh
iyi build --release -o /tmp/hello samples/iyi/hello.iyi
node samples/npm/assemble.mjs /tmp/packages linux x64 /tmp/hello
```

Change the name, version, binary path, shim and platform dependencies together
for your program. `bash bench/npm_recipe_exercise.sh` packs the host packages
and installs them from local tarballs without contacting the registry.
The example [`release.yml`](samples/npm/release.yml) builds all three
platforms and publishes the platform packages before the launcher. Copy and
adapt it to your repository, pin the compiler release and configure npm
trusted publishing for each package and the protected `npm` environment.
It requests an OIDC token and provenance, not a stored npm token. The
publishing path has not been exercised by this recipe.

## What the compiler depends on

What any iyi program does: nothing on Linux, `libSystem` on macOS, and Windows'
own DLLs there. No LLVM is in it and none is asked for. On macOS `iyi-fetch`
also links CoreFoundation and Security, for the system's certificates.
