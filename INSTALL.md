# Installing iyi

The released version is 0.22.0, and a build from current source reports the
same. [README.md](README.md#install) has the two-line install; this file is
what those lines check, how to do the same by hand, and what a compiler and a
program built by it depend on.

## Linux and macOS

```sh
curl -fsSL https://raw.githubusercontent.com/iyilang/iyi/master/install.sh | sh
~/.local/bin/iyi run ~/.local/share/iyi/samples/hello.iyi
```

[`install.sh`](install.sh) (POSIX sh over `curl` and `tar`) picks the
tarball for your machine, linux-x86_64 or darwin-arm64, and refuses anything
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

The same line takes the darwin tarball, the Windows zip or `SHA256SUMS`, and
fails for a file no run of that workflow produced. A release cut before the
job recorded attestations has none, and `gh` says so. The installers check
the checksum and not the attestation, which needs `gh`.

The tarball is relocatable and carries every library a program can ask for:
iyi's own 1,613 KB prelude, the 6,126 KB of `src/std` that `import std/...`
resolves to, and Crystal's standard library for `--crystal`. `bin/iyi` finds
all three beside itself, so there is nothing to configure. `bin/iyi` is the
compiler written in iyi. It links a program itself, with no LLVM and no C
compiler; a program that binds a C library is linked by `cc` on Linux and
macOS, and by Microsoft's linker on Windows.

`bin/iyi-hosted` beside it is the compiler built on Crystal. It reads the same
library and cache and takes the same command line, and `iyi` hands it what it
does not do itself: Crystal sources and `--crystal`, LLVM's output, `--debug`,
`bind`, `migrate`, `run --sandbox`, targets other than the three it is
released for, `-Dgc_none`, `-Dgc_boehm` and `-Dheap_partitions`, and the test
receipts of other machines. Of these `--debug` says so on standard error: a
plain build has the lines a breakpoint and a backtrace need, and none of the
variables and types. LLVM is inside `iyi-hosted` (a static minimal build from
`scripts/build-static-llvm.sh`), so `lib/` holds only libstdc++ on Linux and
nothing on darwin. It links through `cc`, the one thing the tarball does not
bring. CI unpacks the archive in a bare Ubuntu 20.04 image with nothing but
`gcc` and builds a program there.

The archive has no build daemon, which serves only `iyi-hosted`: `iyi daemon`
says so, and an update removes the `iyi-daemon` of an earlier release.
`make iyi-daemon` builds one from source. `make iyi-tarball` without `native=1`
makes the archive of the releases before: `iyi` is the compiler built on
Crystal, with the daemon and the other one, as `iyi-native`, beside it.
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

**Linux** needs glibc 2.31 or newer (Ubuntu 20.04, Debian 11, RHEL 9 and
later), because the tarball is built on Ubuntu 20.04.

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
binds a C library. `iyi-hosted.exe`, the compiler built on Crystal that it
hands the rest to, needs the Visual C++ build tools, and so does a program
with a C library: the MSVC toolset and the Windows SDK, e.g. Visual Studio
Build Tools with "Desktop development with C++". Both find Microsoft's linker,
and the SDK's libraries, through the registry, so no developer prompt and
nothing on `PATH` is needed.

The zip carries `bin\iyi.exe`, `bin\iyi-hosted.exe`, `bin\iyi-fetch.exe`, the `LLVM-C.dll` that
`iyi-hosted.exe` loads, iyi's prelude and `src/std`. It does not carry Crystal's standard library, whose
`.lib` files on Windows only come with Crystal's own package, so `--crystal`
there needs a checkout of this repository on `IYI_PATH` and that package's
`lib` on `CRYSTAL_LIBRARY_PATH`. It does not carry the daemon either, which is
POSIX-only (`poll(2)` and `fork`).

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

Building it needs Git, LLVM and a Crystal compiler to bootstrap from. CI
bootstraps with Crystal 1.21, and the Linux and macOS releases link LLVM 20.1;
`src/llvm/ext/llvm-versions.txt` lists every LLVM the build accepts.

The build writes the files in `crystal-upstream.lock` into `src/` and `spec/`.
A full clone has their pinned commit locally. GitHub's generated source archives
do not include those files or git history, so the build needs a fetch or a
local source.
For an offline build, set `IYI_CRYSTAL_UPSTREAM_SOURCE` to a repository holding
the pinned commit, or `IYI_CRYSTAL_UPSTREAM_CACHE` to a populated cache.
In a Git checkout the default cache is `crystal-upstream/objects.git` under
the Git common directory, shared by its worktrees and retained by `make clean`.
In a source archive it is `.build/crystal-upstream/objects.git`.

```console
$ make                                  # the compiler, `iyi` and `iyi-fetch`
$ ./bin/iyi run samples/iyi/hello.iyi   # run it out of the checkout
$ sudo make install_iyi                 # or install it, PREFIX=/usr/local
```

`make` also builds the same compiler under Crystal's name, as `./bin/crystal`,
which compiles `.cr` files and is what the specs and the benches use. On
Windows it is `make -f Makefile.win crystal` then `make -f Makefile.win iyi`,
with Crystal's own Windows package and the Visual C++ build tools.
`make iyi-native` builds the compiler written in iyi with the `iyi` just built.
To build only the HTTPS helper from source, use `make iyi-fetch` (on Windows,
`make -f Makefile.win iyi-fetch`).

## Targets

An iyi program produces code for `x86_64-linux-gnu`, `x86_64-linux-musl`,
`aarch64-linux-gnu`, `arm-linux-gnueabihf`, `x86_64-darwin`, `aarch64-darwin`,
`x86_64-w64-mingw32`, `x86_64-windows-msvc`, `wasm32-wasi`, and
`wasm32-unknown-unknown`. CI type-checks Crystal's library on the first nine
and audits iyi's own-prelude objects for eight targets, including the
freestanding one. CI runs programs on x86-64 glibc, x86-64 musl, aarch64
under emulation, wasm32-wasi under wasmtime, freestanding wasm in Node and
headless Chrome, and aarch64-darwin natively. Windows x86-64 is also built
and tested natively.

A wasm32-wasi program links with a WASI toolchain's `cc` (CI uses wasi-sdk's
clang). A `wasm32-unknown-unknown` build links directly with `wasm-ld` on
`PATH`, without libc or WASI. Its ES-module loader is installed at
`share/iyi/src/iyi/wasm/iyi.mjs`. The import and export contract is in
SPEC.md III.12.1. Freestanding tasks need JSPI for a park; wasm32-wasi has
no concurrency runtime.

For a browser release, `--release` omits DWARF but keeps function names for
stack traces. Add `-d` to retain full debugging information. The optional
`-O z` mode produces smaller code but, in the wasm collector exercises,
retained objects those exercises expected to reclaim. Use the default release
mode when the collector's precision matters.

## What a program depends on

A plain build with iyi's own prelude links the platform's C library and
nothing else from the thirteen libraries Crystal's published list requires:
no libgc, no libevent, no openssl, no zlib. On Linux the object
itself asks libc for nothing, since the prelude issues its own syscalls; the
linked executable still references the C toolchain's startup objects. On macOS
it links `libSystem`, Apple's only supported interface. The collector is iyi's
own and adds no library; `-Dgc_boehm` swaps in bdw-gc and `-Dgc_none` a bump
allocator that never frees. `bench/dependency_floor.sh` holds all of this, on
own-prelude builds; a `--crystal` build links Crystal's library and whatever
its shards pull.

**On Linux the binary can travel as one file.** `iyi build --static` passes
`-static` to the C toolchain and the result has no dynamic loader at all: copy
it to a bare Linux and run it. macOS has no static libc, so there the default
build links `libSystem` alone and still copies to another Mac. A Windows build
imports `kernel32` (plus `advapi32` and `ws2_32` for entropy or sockets), the
dynamic Visual C++ runtime and five UCRT façades; `--static` changes nothing
there. A wasm32 build is one self-contained module already.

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

The compiler links LLVM, the C++ runtime and libc. On the released Linux
binary LLVM is inside it, and the loader is asked for libstdc++ (shipped in
`lib/`), libgcc_s, libm and libc. pcre2 is gone: macro-level regex runs on
iyi's own engine, and `bench/dependency_floor.sh` forbids `libpcre` outright.

On macOS, `iyi-fetch` links CoreFoundation, Security and libSystem; on Linux
(a build on Ubuntu 26.04, `ldd`) libc and the loader alone. Its Windows
dependencies have not been measured here.
