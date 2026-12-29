#!/usr/bin/env bash
# Exercises `std/slhdsa`.
#
#     bash bench/slhdsa_exercise.sh [KAT_DIR]
#
# Builds bench/slhdsa_exercise.iyi --release and runs it: first the self
# test on fast sets, then the 12-set known-answer table
# slhdsa_vectors.tsv (from KAT_DIR, default the bench directory): per set
# keygen(seed) reproduces the public key and deterministic signing
# reproduces the signature digest, then verifies. The known-answer pass
# takes about a minute and a half (SLH-DSA signing is not cheap); SKIP_KAT=1
# runs only the self test.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
PSEP=':'
case "$(uname -s)" in MINGW* | MSYS* | CYGWIN* | Windows_NT) PSEP=';' ;; esac
IYI="${IYI:-$REPO/bin/iyi}"
export IYI_PATH="$REPO/src${PSEP}$REPO/samples/iyi"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
"$IYI" build --release "$REPO/bench/slhdsa_exercise.iyi" -o "$WORK/slh" || exit 1
"$WORK/slh" || exit 1
if [ "${SKIP_KAT:-0}" = "1" ]; then
  exit 0
fi
KAT="$REPO/bench"
if [ "${1+set}" = set ]; then KAT="$1"; fi
if [ ! -f "$KAT/slhdsa_vectors.tsv" ]; then
  echo "no slhdsa_vectors.tsv in $KAT" >&2
  exit 1
fi
"$WORK/slh" "$KAT" || exit 1
