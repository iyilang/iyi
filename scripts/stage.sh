#!/bin/sh
# Compiles a program of this checkout with a compiler, as the Makefiles build iyi:
#
#   sh scripts/stage.sh BUILDER OUT SOURCE [seed]
#
# With the library of this checkout, whatever the environment names, and with
# a cache of its own, so that no code of another compiler's is taken for what
# BUILDER writes. An empty BUILDER is the release seed.lock names
# (scripts/seed.sh). With `seed` as the last word, BUILDER compiles a copy of
# the source without the annotations seed.lock says that release does not
# know, and does not optimise what it writes: LLVM, in 0.22.0, takes more than
# 11 GB to. The first stage alone is built so, and it writes the second.
#
# STAGE_TARGET is the triple of the system OUT is for, when that is not this one.
#
# IYI_CONFIG_BUILD_COMMIT and SOURCE_DATE_EPOCH are what `iyi version` says,
# read from Git unless they are set.
set -eu

root=$(CDPATH= cd "$(dirname "$0")/.." && pwd -P)
builder=$1
out=$2
source=$3

# As the compiler takes a path: C:/... on Windows.
native() { printf '%s\n' "$1"; }
separator=:
slash=/
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*)
    native() { cygpath -m "$1"; }
    separator=';'
    slash='\'
    [ -z "$builder" ] || builder=$(cygpath -u "$builder")
    ;;
esac
if [ -n "$builder" ]; then
  builder=$(cd "$(dirname "$builder")" && pwd -P)/$(basename "$builder")
else
  builder=$(sh "$root/scripts/seed.sh")
fi
cd "$root"

place=$(dirname "$out")
mkdir -p "$place"
place=$(cd "$place" && pwd -P)
# Each stage writes a file of the same name: macOS signs the name into it.
out=$place/$(basename "$out")
rm -rf "$place/cache" "$place/tree"
trap 'rm -rf "$place/cache" "$place/tree"' EXIT

library=$(native "$root/src")
optimised=--release
if [ "${4:-}" = seed ]; then
  mkdir -p "$place/tree/src"
  (cd src && find iyi std compiler -type f \( -name '*.iyi' -o -name '*.ir' -o -path '*/guide/*.md' \) | tar -cf - -T -) | tar -xf - -C "$place/tree/src"
  cd "$place/tree"
  awk '$1 == "unknown" { print $2 }' "$root/seed.lock" | sed 's/[()]/\\&/g' | while IFS= read -r annotation; do
    grep -rlE "@\[$annotation(\(|\])" src/iyi src/std | while IFS= read -r file; do
      sed -E "s/@\[$annotation(\([^]]*\))?\];? ?//g" "$file" >"$place/tree/file" && cat "$place/tree/file" >"$file"
    done
  done
  library=$(native "$place/tree/src")
  optimised=
fi

config="\$ORIGIN$slash..${slash}share${slash}iyi${slash}src$separator\$ORIGIN$slash..${slash}src"
env -u IYI_OPTS -u CRYSTAL_OPTS -u CRYSTAL_PATH -u IYI_LIBRARY_PATH -u CRYSTAL_LIBRARY_PATH \
  IYI_PATH="$library" \
  IYI_CACHE_DIR="$(native "$place/cache")" \
  IYI_CONFIG_BUILD_COMMIT="${IYI_CONFIG_BUILD_COMMIT-$(git -C "$root" rev-parse --short=10 HEAD 2>/dev/null || true)}" \
  SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH-$(git -C "$root" show -s --format=%ct HEAD 2>/dev/null || true)}" \
  IYI_CONFIG_PATH="$config" \
  IYI_CONFIG_LIBRARY_PATH="\$ORIGIN$slash..${slash}lib${slash}iyi" \
  "$builder" build $optimised ${STAGE_TARGET:+--target "$STAGE_TARGET"} --threads "${THREADS:-4}" -o "$(native "$out")" "$source"
