#!/usr/bin/env bash
# Exercises `std/region`: aligned, zeroed, non-overlapping allocations the
# collector keeps, reused zeroed after `free`.
#
#     bash bench/std_region_exercise.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
# The gate runs the compiler the caller names; bin/iyi is a POSIX shell
# wrapper a Windows build cannot run.
IYI="${IYI:-$REPO/bin/iyi}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# A native compiler cannot resolve this shell's own path mapping.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    REPO="$(cygpath -m "$REPO")"
    WORK="$(cygpath -m "$WORK")"
    PSEP=';'
    ;;
  *) PSEP=':' ;;
esac

# The negative proofs are patched by python, resolved once and proven to run.
PY=""
for candidate in python3 python; do
  if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import sys' >/dev/null 2>&1; then
    PY="$candidate"
    break
  fi
done

status=0
export IYI_PATH="$REPO/src${PSEP}$REPO/samples/iyi"

build_and_run() { # build_and_run <label> <name> [build flags]
  local label="$1" name="$2"
  shift 2
  if ! "$IYI" build "$@" -o "$WORK/$name" "$REPO/bench/std_region_exercise.iyi" >"$WORK/$name.build.log" 2>&1; then
    echo "$label: did not build"
    sed -n '1,20p' "$WORK/$name.build.log"
    status=1
    return
  fi
  if ! "$WORK/$name" >"$WORK/$name.out" 2>&1; then
    echo "$label: run failed"
    status=1
  fi
  if ! grep -q "ALL CHECKS PASSED" "$WORK/$name.out"; then
    echo "$label: missing pass sentinel"
    status=1
  fi
  sed 's/^/  /' "$WORK/$name.out"
}

echo "== the std/region exercise, plain build"
build_and_run plain region-plain

echo
echo "== the same program with optimisation on (--release)"
build_and_run release region-release --release >/dev/null

echo
echo "== proving the checks can fail when the module is broken"
# A broken copy must compile: one that does not also "fails", and proves nothing.
prove_fails() { # prove_fails <label> <name> <phrase> <old> <new>
  local label="$1" name="$2" phrase="$3" old="$4" new="$5"
  if [ -z "$PY" ]; then
    echo "  $label: skipped, no working python3"
    return
  fi
  mkdir -p "$WORK/$name/std"
  "$PY" - "$old" "$new" <<PY || { status=1; return; }
import sys
from pathlib import Path
src = Path("$REPO/src/std/region.iyi").read_text()
old, new = sys.argv[1], sys.argv[2]
if old not in src:
    raise SystemExit("patch site missing: " + old)
Path("$WORK/$name/std/region.iyi").write_text(src.replace(old, new, 1))
PY
  if ! IYI_PATH="$WORK/$name${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/$name/program" "$REPO/bench/std_region_exercise.iyi" >"$WORK/$name/build.log" 2>&1; then
    echo "  $label: the broken copy did not compile"
    sed -n '1,20p' "$WORK/$name/build.log"
    status=1
    return
  fi
  if "$WORK/$name/program" >"$WORK/$name/out" 2>&1; then
    echo "  $label: the exercise PASSED on a broken module"
    status=1
  elif ! grep -qF -- "$phrase" "$WORK/$name/out"; then
    echo "  $label: failed, but not at \"$phrase\""
    sed -n '1,20p' "$WORK/$name/out"
    status=1
  else
    echo "  $label: caught at \"$(grep -m1 -F -- "$phrase" "$WORK/$name/out" | sed 's/^.*ASSERTION/ASSERTION/')\""
  fi
}

prove_fails "a reused chunk left dirty" broken_dirty "ASSERTION FAILED: every allocation is zeroed" \
  'words[k.to_i32] = 0_u64' 'words[k.to_i32] = words[k.to_i32]'
prove_fails "free dropping its chunks" broken_drop "ASSERTION FAILED: the same requests land in the same chunks" \
  '      @spare = Pointer(Void).new(chunk)
      chunk = following' '      chunk = following'
prove_fails "a cursor that does not advance" broken_overlap "ASSERTION FAILED: every allocation is zeroed" \
  '@cursor = start + need' '@cursor = start'

echo
if [ "$status" -eq 0 ]; then
  echo "the std/region exercise holds"
else
  echo "the std/region exercise did not hold"
fi
exit $status
