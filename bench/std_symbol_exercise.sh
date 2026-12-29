#!/usr/bin/env bash
# Exercises `std/symbol`.
#
#     bash bench/std_symbol_exercise.sh
#
# Proves the exercise holds plain and --release, that symbol identity,
# interning, string conversion, ordering (<=>, <, <=, >, >=), inspect
# quoting, and named argument quoting hold, and that broken ordering,
# dropped inspect quotes, or raw named arguments fail with a clear assertion.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
# The gate runs the compiler the caller names; bin/iyi is a POSIX shell
# wrapper a Windows build cannot run.
IYI="${IYI:-$REPO/bin/iyi}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# A native compiler cannot resolve this shell's own path mapping: a search
# path built from the shell's `pwd` finds no prelude at all, and a scratch
# directory named `/tmp/tmp.X` is silently ignored on that path, so the
# patched copy is never read and the proof that a check can fail quietly
# stops proving it.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    REPO="$(cygpath -m "$REPO")"
    WORK="$(cygpath -m "$WORK")"
    ;;
esac

# The search path is a list, and the byte between its entries is the
# platform's: `;` where a drive letter already owns the colon.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT) PSEP=';' ;;
  *) PSEP=':' ;;
esac

# The negative proofs are patched by python, and a machine can answer
# `python3` with a store stub that prints a refusal instead of running, so
# the interpreter is resolved once and proven to run before it is trusted.
PY=""
for candidate in python3 python; do
  if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import sys' >/dev/null 2>&1; then
    PY="$candidate"
    break
  fi
done

status=0
# A proof that did not run is counted, so the closing line cannot claim more
# than was measured.
unmeasured=0
export IYI_PATH="$REPO/src${PSEP}$REPO/samples/iyi"

build_and_run() {
  local label="$1" name="$2"
  shift 2
  if ! "$IYI" build "$@" -o "$WORK/$name" "$REPO/bench/std_symbol_exercise.iyi" \
       >"$WORK/$name.build.log" 2>&1; then
    echo "$label: build failed"
    tail -12 "$WORK/$name.build.log"
    status=1
    return 1
  fi
  "$WORK/$name" >"$WORK/$name.out" 2>&1
  local exit_code=$?
  sed 's/^/  /' "$WORK/$name.out"
  if [ "$exit_code" -ne 0 ]; then
    echo "$label: exited $exit_code"
    status=1
    return 1
  fi
  return 0
}

echo "== the std/symbol exercise, plain build"
build_and_run "plain" symbol-plain
if ! grep -q "ALL CHECKS PASSED" "$WORK/symbol-plain.out" 2>/dev/null; then
  echo "plain: missing pass sentinel"
  status=1
fi

echo
echo "== every symbol section reported"
for phrase in "== identity and equality" "== string conversion" "== ordering" "== inspect" "== quote helpers"; do
  if ! grep -q "$phrase" "$WORK/symbol-plain.out" 2>/dev/null; then
    echo "  missing section: $phrase"
    status=1
  fi
done
[ "$status" -eq 0 ] && echo "  sections reported"

echo
echo "== the same program with optimisation on (--release)"
build_and_run "release" symbol-release --release >/dev/null
if ! grep -q "ALL CHECKS PASSED" "$WORK/symbol-release.out" 2>/dev/null; then
  echo "release: missing pass sentinel"
  status=1
fi

echo
echo "== proving the checks can fail when the module is broken"
prove_fails() { # prove_fails <label> <dir> <phrase> <source> <old> <new>
  local label="$1" dir="$2" phrase="$3" source="$4" old="$5" new="$6"
  if [ -z "$PY" ]; then
    echo "  $label: skipped, no working python3 to make the broken copy with"
    unmeasured=$((unmeasured + 1))
    return 0
  fi
  local rel="${source#src/}"
  if [ "${source#src/iyi/}" != "$source" ]; then
    mkdir -p "$WORK/$dir/iyi"
    cp -R "$REPO/src/iyi/." "$WORK/$dir/iyi/"
  else
    mkdir -p "$WORK/$dir/$(dirname "$rel")"
  fi
  "$PY" - "$old" "$new" "$REPO/$source" "$WORK/$dir/$rel" <<'PY'
import sys
from pathlib import Path
old = sys.argv[1]
new = sys.argv[2]
out_path = Path(sys.argv[4])
src = Path(sys.argv[3]).read_text()
if old not in src:
    raise SystemExit(f"patch site missing: {old!r}")
out_path.write_text(src.replace(old, new, 1))
PY
  if [ $? -ne 0 ]; then
    echo "  $label: the patch did not apply"
    status=1
    return
  fi
  if ! IYI_PATH="$WORK/$dir${PSEP}$REPO/src${PSEP}$REPO/samples/iyi" "$IYI" build -o "$WORK/$dir/program" "$REPO/bench/std_symbol_exercise.iyi" >"$WORK/$dir/build.log" 2>&1; then
    echo "  $label: the patched module did not build"
    sed -n '1,12p' "$WORK/$dir/build.log"
    status=1
    return
  fi
  "$WORK/$dir/program" >"$WORK/$dir/out" 2>&1
  local exit_code=$?
  if [ "$exit_code" -eq 0 ]; then
    echo "  $label: the exercise still passed, so it does not test this"
    status=1
    return
  fi
  if ! grep -q "$phrase" "$WORK/$dir/out"; then
    echo "  $label: failed, but not at the expected check ('$phrase')"
    sed -n '$p' "$WORK/$dir/out"
    status=1
    return
  fi
  printf '  %s: exits %s at "%s"\n' "$label" "$exit_code" "$(grep -m1 "$phrase" "$WORK/$dir/out" | sed 's/^iyi: panic: //')"
}

prove_fails "inverted <=> ordering" inv_order \
  "ASSERTION FAILED: <=> less" \
  src/std/symbol.iyi \
  's1 < s2 ? -1 : 1' \
  's1 < s2 ? 1 : -1'

prove_fails "inspect omits required quotes" dropped_quotes \
  "ASSERTION FAILED: inspect with space" \
  src/iyi/object.iyi \
  'Symbol.needs_quotes?(name) ? ":" + name.inspect : ":" + name' \
  '":" + name'

prove_fails "quote_for_named_argument leaves special names raw" raw_named \
  "ASSERTION FAILED: quote_for_named_argument _" \
  src/std/symbol.iyi \
  '"\"" + escape_quoted_body(string) + "\""' \
  'string'

prove_fails "inspect does not escape an inner quote" unescaped_quote \
  "ASSERTION FAILED: inspect escapes inner quote" \
  src/iyi/string.iyi \
  "if self == quote || self == '\\\\'" \
  "if self == '\\\\'"

prove_fails "needs_quotes? quotes a legal bang identifier" quoted_bang \
  "ASSERTION FAILED: needs_quotes? sort!" \
  src/iyi/object.iyi \
  '(b == 33_u8 || b == 63_u8)' \
  '(b == 63_u8)'

# The escapes the other library's inspect writes, each dropped in turn: a
# control with no name of its own left raw, the escape byte without its
# name, and `#{` left to read as interpolation.
prove_fails "inspect leaves a bare control raw" raw_control \
  "ASSERTION FAILED: inspect writes other controls as" \
  src/iyi/string.iyi \
  'return io << self if printable?' \
  'return io << self'

prove_fails "inspect writes the escape byte by number" unnamed_escape \
  "ASSERTION FAILED: inspect escapes an escape byte" \
  src/iyi/string.iyi \
  'o == 27 ? "\\e" : "\\0"' \
  'o == 26 ? "\\e" : "\\0"'

prove_fails "inspect leaves #{ to interpolate" raw_interpolation \
  "ASSERTION FAILED: inspect escapes interpolation" \
  src/iyi/string.iyi \
  'to_unsafe[at + 1] == 123_u8' \
  'to_unsafe[at + 1] == 0_u8'

echo
if [ "$status" -ne 0 ]; then
  echo "the std/symbol exercise did not hold"
elif [ "$unmeasured" -eq 0 ]; then
  echo "the std/symbol exercise holds"
else
  echo "the std/symbol exercise holds, and $unmeasured of its proofs were not measured here"
fi
exit $status
