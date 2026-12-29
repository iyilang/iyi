#!/bin/sh
# Refuses a package whose programs load a library that a fresh machine has not:
#
#   sh scripts/package-closed.sh <package root>
#
# On Linux a program of the package loads nothing at all: each is a static
# executable, so no libc is too old for it. On macOS each names Apple's own
# libraries alone. "It ran" says nothing on the machine that built it, which
# has every library it was linked against: early releases asked for a libLLVM
# no user had. What the file names says it on any machine.
set -eu

root=${1:?usage: package-closed.sh <package root>}
status=0
for program in "$root"/bin/*; do
  case "$(uname -s)" in
    Linux)
      loaded=$(ldd "$program" 2>&1 | grep -E '=>|ld-linux' || true) ;;
    Darwin)
      loaded=$(otool -L "$program" | tail -n +2 | awk '{ print $1 }' | grep -vE '^(/usr/lib/|/System/)' || true) ;;
    *) echo "package-closed.sh: no answer for $(uname -s)" >&2; exit 2 ;;
  esac
  if [ -n "$loaded" ]; then
    printf '%s loads what the package does not carry:\n%s\n' "$program" "$loaded" >&2
    status=1
  fi
done
[ "$status" = 0 ] && echo "closed: the package's programs load no library but the system's own"
exit "$status"
