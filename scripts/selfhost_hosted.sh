#!/bin/sh
# The release hosted compiler the self-host gates build their tools with, built once a run and handed to the shards.
#
#   sh scripts/selfhost_hosted.sh stamp     after the build job's `make ... release=1`: writes .build/selfhost-hosted.stamp and
#                                           copies it and the files it names into ./selfhost-hosted, the artifact
#   sh scripts/selfhost_hosted.sh verify    in a shard after the artifact is downloaded: takes the artifact or fails
#
# Every self-host gate builds a dozen to hundreds of tools with `bin/iyi build`, and a release hosted compiler does each
# in a third of the time of the debug one `make iyi` builds (compile_native: 35 to 38 s against 11 to 15 s on a
# Ryzen 9 9950X, byte-identical tools and identical `--emit llvm-ir` modules and diagnostics over 1,379 fixtures, one
# commit, one LLVM). Twelve shards each built a debug one on Linux (100 to 178 s) and on Windows (160 to 272 s); the
# darwin shards already take the release one darwin-build makes (.github/workflows/iyi.yml).
#
# The stamp names what the artifact was built from and what it holds: the tree of the commit's sources (src/, the
# Makefiles, the version files, the shard and lock files: everything `make iyi` reads), the SHA-256 of each binary, and
# the compiler's own `--version`. A shard takes the artifact when the files hold what the stamp says, its checkout has
# the same tree, no binary says it was not built in release mode, and `make -q` finds nothing left to build; any other
# answer fails the job where it happened, never a run on another compiler. The files are touched first, since the
# artifact carries the build job's file times, which are older than the shard's checkout.
set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
cd "$here"
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*)
    exe=.exe
    binaries=".build/iyi.exe .build/crystal.exe"
    make_args="-f Makefile.win iyi crystal"
    ;;
  *)
    exe=
    binaries=".build/iyi .build/iyi-daemon"
    make_args="-o .build/crystal iyi iyi-daemon"
    ;;
esac
# On Windows `iyi.exe` cannot start without the DLLs the build copied beside it (LLVM-C.dll, gc.dll, ...): they are part of
# the artifact, stamped one by one.
if [ "$exe" = .exe ] && [ -z "${SELFHOST_HOSTED_FILES:-}" ] && [ "${1:-}" = stamp ]; then
  for d in .build/*.dll; do [ -f "$d" ] && binaries="$binaries $d"; done
  # crystal.exe is made from crystal.res and that from crystal.rc (Makefile.win): without them make builds it again.
  binaries="$binaries .build/crystal.rc .build/crystal.res"
fi
# SELFHOST_HOSTED_FILES names other files than the host's own (to try the checks on a build that has no daemon).
binaries="${SELFHOST_HOSTED_FILES:-$binaries}"
stamp=.build/selfhost-hosted.stamp

# What `make iyi` is a function of: one line, the git tree of these paths at HEAD.
inputs() {
  git rev-parse "HEAD:src" "HEAD:Makefile" "HEAD:Makefile.win" "HEAD:shard.yml" "HEAD:shard.lock" "HEAD:crystal-upstream.lock" \
    "HEAD:scripts/crystal-upstream.sh" | tr '\n' ' '
}

sum_of() {
  if command -v sha256sum > /dev/null 2>&1; then sha256sum "$1" | cut -d ' ' -f 1; else shasum -a 256 "$1" | cut -d ' ' -f 1; fi
}

release_check() {
  for b in $binaries; do
    case "$b" in *crystal* | *.dll) continue ;; esac
    if "$b" --version 2>&1 | grep -q "not built in release mode"; then
      echo "selfhost_hosted: $b is not an optimised build" >&2
      return 1
    fi
  done
}

case "${1:-}" in
  stamp)
    release_check
    {
      echo "inputs $(inputs)"
      for b in $binaries; do echo "sha256 $(sum_of "$b") $b"; done
      echo "version $(.build/iyi$exe --version 2>&1 | head -n 1)"
    } > "$stamp"
    cat "$stamp"
    # The artifact is this directory: one flat level, which a shard downloads into .build. (A list of paths with a glob
    # in it made upload-artifact find none of them on Windows, run 51312131050.)
    rm -rf selfhost-hosted
    mkdir selfhost-hosted
    for b in $binaries "$stamp"; do cp "$b" selfhost-hosted/; done
    ;;
  verify)
    [ -f "$stamp" ] || { echo "selfhost_hosted: no $stamp in the artifact" >&2; exit 1; }
    want="inputs $(inputs)"
    [ "$(sed -n '1p' "$stamp")" = "$want" ] || {
      echo "selfhost_hosted: the artifact was built from other sources than this checkout's" >&2
      echo "  artifact: $(sed -n '1p' "$stamp")" >&2
      echo "  checkout: $want" >&2
      exit 1
    }
    listed=$(sed -n 's/^sha256 [0-9a-f]* //p' "$stamp" | tr '\n\r' '  ')
    [ -n "$listed" ] || { echo "selfhost_hosted: the stamp lists no file" >&2; exit 1; }
    for b in $binaries; do
      case " $listed " in *" $b "*) ;; *) echo "selfhost_hosted: the stamp does not list $b" >&2; exit 1 ;; esac
    done
    for b in $listed; do
      [ -f "$b" ] || { echo "selfhost_hosted: $b is in the stamp and not in the artifact" >&2; exit 1; }
      chmod +x "$b"
      got="sha256 $(sum_of "$b") $b"
      grep -qxF "$got" "$stamp" || { echo "selfhost_hosted: $b is not the file the build job stamped" >&2; exit 1; }
    done
    binaries="$listed"
    release_check
    # One time for all of them: touched one after another, crystal.res came out newer than crystal.exe, which make builds from it
    # (run 52491496751, Windows shard 5).
    # shellcheck disable=SC2086
    set -- $binaries
    touch "$1"
    touch -r "$1" "$@"
    # shellcheck disable=SC2086
    make -q ${SELFHOST_HOSTED_MAKE:-$make_args} release=1 || {
      echo "selfhost_hosted: make would build again after the artifact was put in place:" >&2
      # shellcheck disable=SC2086
      make -n ${SELFHOST_HOSTED_MAKE:-$make_args} release=1 2>&1 | head -n 20 >&2
      exit 1
    }
    echo "the hosted compiler is the artifact the build job made: $(sed -n '/^version /p' "$stamp")"
    ;;
  *)
    echo "usage: sh scripts/selfhost_hosted.sh stamp | verify" >&2
    exit 2
    ;;
esac
