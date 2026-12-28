#!/usr/bin/env bash
# Exercises `std/mldsa`.
#
#     bash bench/mldsa_exercise.sh [WYCHEPROOF_JSON_DIR]
#
# Builds bench/mldsa_wycheproof.iyi plain and --release and runs it: with
# WYCHEPROOF_JSON_DIR (holding mldsa_{44,65,87}_verify_test.json and
# mldsa_{44,65,87}_sign_seed_test.json) the full 180 + 210 + 241
# verification and 86 + 105 + 96 signing cases; with no argument the self
# test from a fixed seed for each level.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
PSEP=':'
case "$(uname -s)" in MINGW* | MSYS* | CYGWIN* | Windows_NT) PSEP=';' ;; esac
IYI="${IYI:-$REPO/bin/iyi}"
export IYI_PATH="$REPO/src${PSEP}$REPO/samples/iyi"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
status=0
for mode in "" "--release"; do
  echo "== bench/mldsa_wycheproof.iyi $mode"
  "$IYI" build $mode "$REPO/bench/mldsa_wycheproof.iyi" -o "$WORK/wy" || { status=1; continue; }
  if [ "${1+set}" = set ]; then
    python3 "$REPO/bench/mldsa_wycheproof_vectors.py" "$1" "$WORK/vec" || { status=1; continue; }
    "$WORK/wy" "$WORK/vec" || status=1
  else
    "$WORK/wy" || status=1
  fi
done
exit $status
