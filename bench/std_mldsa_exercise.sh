#!/usr/bin/env bash
# Exercises `std/mldsa`.
#
#     bash bench/std_mldsa_exercise.sh [WYCHEPROOF_JSON_DIR]
#
# Builds bench/std_mldsa_exercise.iyi plain and --release and runs it: with
# WYCHEPROOF_JSON_DIR (holding mldsa_{44,65,87}_verify_test.json and
# mldsa_{44,65,87}_sign_seed_test.json) the full 180 + 210 + 241
# verification and 86 + 105 + 96 signing cases; with no argument the self
# test from a fixed seed for each level. It also proves on a broken copy of
# the module that the tampered-signature check fails.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
PSEP=':'
case "$(uname -s)" in MINGW* | MSYS* | CYGWIN* | Windows_NT) PSEP=';' ;; esac
IYI="${IYI:-$REPO/bin/iyi}"
WORK="$(mktemp -d)"
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    REPO="$(cygpath -m "$REPO")"
    WORK="$(cygpath -m "$WORK")"
    ;;
esac
trap 'rm -rf "$WORK"' EXIT
export IYI_PATH="$REPO/src${PSEP}$REPO/samples/iyi"
status=0

PY="${PY:-}"
if [ -z "$PY" ]; then
  for candidate in python3 python; do
    if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import sys' >/dev/null 2>&1; then
      PY="$candidate"
      break
    fi
  done
fi

if [ "${1+set}" = set ]; then
  if [ -z "$PY" ]; then
    echo "a Python interpreter is needed to convert the Wycheproof JSON vectors" >&2
    exit 1
  fi
  echo "== converting Wycheproof vectors"
  if ! "$PY" "$REPO/bench/std_mldsa_exercise_vectors.py" "$1" "$WORK/vec"; then
    exit 1
  fi
fi

for mode in "" "--release"; do
  echo "== bench/std_mldsa_exercise.iyi $mode"
  if ! "$IYI" build $mode "$REPO/bench/std_mldsa_exercise.iyi" -o "$WORK/wy" >"$WORK/build.log" 2>&1; then
    echo "build failed:"
    tail -12 "$WORK/build.log"
    status=1
    continue
  fi
  if [ "${1+set}" = set ]; then
    "$WORK/wy" "$WORK/vec" || status=1
  else
    "$WORK/wy" || status=1
  fi
done

echo
echo "== proving the checks can fail when std/mldsa is broken"
rm -rf "$WORK/patched"
mkdir -p "$WORK/patched"
cp -R "$REPO/src/std" "$REPO/src/iyi" "$WORK/patched/"
sed 's/verify_raw(p, bytes_of(pk), bytes_of(msg), bytes_of(sig), bytes_of(ctx))/true/' "$REPO/src/std/mldsa.iyi" >"$WORK/patched/std/mldsa.iyi"
if ! IYI_PATH="$WORK/patched${PSEP}$REPO/src${PSEP}$REPO/samples/iyi" "$IYI" build -o "$WORK/broken" "$REPO/bench/std_mldsa_exercise.iyi" >"$WORK/broken.build.log" 2>&1; then
  echo "broken: the patched std library did not build"
  tail -12 "$WORK/broken.build.log"
  status=1
elif "$WORK/broken" >"$WORK/broken.out" 2>&1; then
  echo "broken: the exercise still passed, so it does not test the tampered signature"
  status=1
elif ! grep -q "tamper" "$WORK/broken.out"; then
  echo "broken: the exercise failed, but not at the tampered-signature check:"
  tail -5 "$WORK/broken.out"
  status=1
else
  echo "  the exercise refused a verifier that always succeeds"
fi

exit $status
