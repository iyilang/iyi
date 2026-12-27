#!/bin/sh
# Compiles a program of this checkout with a compiler, as the Makefiles build iyi:
#
#   sh scripts/stage.sh BUILDER OUT SOURCE [seed]
#
# With the library of this checkout, whatever the environment names, and with
# a cache of its own, so that no code of another compiler's is taken for what
# BUILDER writes. An empty BUILDER is the release seed.lock names
# (scripts/seed.sh). With `seed` as the last word, BUILDER compiles with the
# library it was released with: a release knows its own, and may not know what
# this checkout's asks of a compiler. The first stage alone is built so.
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
posix() { printf '%s\n' "$1"; }
separator=:
slash=/
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*)
    native() { cygpath -m "$1"; }
    posix() { cygpath -u "$1"; }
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
if [ "${4:-}" = seed ]; then
  # The compiler's sources stand among that library as they stand among this one's: a program's own files are held to
  # more than the library's, and a program's own directory comes before the library's.
  library=
  while IFS= read -r at; do
    at=$(posix "$at")
    [ -z "$library" ] && [ -f "$at/iyi/prelude.iyi" ] && library=$at
  done <<EOF
$(env -u IYI_PATH -u CRYSTAL_PATH "$builder" env IYI_PATH | tr -d '\r' | tr "$separator" '\n')
EOF
  [ -n "$library" ] || { echo "stage.sh: $builder has no library beside it" >&2; exit 1; }
  mkdir -p "$place/tree/src"
  cp -R "$library/iyi" "$library/std" "$place/tree/src/"
  (cd src && find compiler -type f \( -name '*.iyi' -o -name '*.ir' \) | tar -cf - -T -) | tar -xf - -C "$place/tree/src"
  library=$(native "$place/tree/src")
  cd "$place/tree"
fi

config="\$ORIGIN$slash..${slash}share${slash}iyi${slash}src$separator\$ORIGIN$slash..${slash}src"
env -u IYI_OPTS -u CRYSTAL_OPTS -u CRYSTAL_PATH -u IYI_LIBRARY_PATH -u CRYSTAL_LIBRARY_PATH \
  IYI_PATH="$library" \
  IYI_CACHE_DIR="$(native "$place/cache")" \
  IYI_CONFIG_BUILD_COMMIT="${IYI_CONFIG_BUILD_COMMIT-$(git -C "$root" rev-parse --short=10 HEAD 2>/dev/null || true)}" \
  SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH-$(git -C "$root" show -s --format=%ct HEAD 2>/dev/null || true)}" \
  IYI_CONFIG_PATH="$config" \
  IYI_CONFIG_LIBRARY_PATH="\$ORIGIN$slash..${slash}lib${slash}iyi" \
  "$builder" build --release --threads "${THREADS:-4}" -o "$(native "$out")" "$source"
