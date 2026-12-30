#!/usr/bin/env bash
# Exercises `std/slhdsa`.
#
#     bash bench/std_slhdsa_exercise.sh [KAT_DIR]
#
# Builds bench/std_slhdsa_exercise.iyi plain and --release. The plain build
# runs only the self test (the full known-answer pass is too slow without
# optimisation); the --release build runs the self test and, unless
# SKIP_KAT=1, the 12-set known-answer table slhdsa_vectors.tsv (from KAT_DIR,
# default the bench directory): per set keygen(seed) reproduces the public
# key and deterministic signing reproduces the signature digest, then
# verifies. The known-answer pass takes about a minute and a half (SLH-DSA
# signing is not cheap). It also proves on a broken copy of the module that
# the tampered-signature check fails.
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

run_build() {
  local label="$1" name="$2"
  shift 2
  if ! "$IYI" build "$@" -o "$WORK/$name" "$REPO/bench/std_slhdsa_exercise.iyi" >"$WORK/$name.build.log" 2>&1; then
    echo "$label: build failed"
    tail -12 "$WORK/$name.build.log"
    status=1
    return 1
  fi
  return 0
}

run_case() {
  local label="$1" name="$2" expected="$3" flags="$4"
  if [ -n "$flags" ]; then
    run_build "$label" "$name" "$flags" || return 1
  else
    run_build "$label" "$name" || return 1
  fi
  "$WORK/$name" >"$WORK/$name.out" 2>&1
  local exit_code=$?
  sed 's/^/  /' "$WORK/$name.out"
  if [ "$exit_code" -ne 0 ]; then
    echo "$label: exited $exit_code"
    status=1
    return 1
  fi
  if ! grep -q "$expected" "$WORK/$name.out"; then
    echo "$label: missing expected text: $expected"
    status=1
    return 1
  fi
  return 0
}

echo "== std/slhdsa self test, plain build"
if run_case "plain" slhdsa-plain "selftest ok" ""; then
  echo "  plain self test passed"
fi

echo
echo "== std/slhdsa self test and known answers, --release"
if [ "${SKIP_KAT:-0}" = "1" ]; then
  if run_case "release" slhdsa-release "selftest ok" "--release"; then
    echo "  release self test passed (known answers skipped)"
  fi
else
  KAT="$REPO/bench"
  if [ "${1+set}" = set ]; then KAT="$1"; fi
  if [ ! -f "$KAT/slhdsa_vectors.tsv" ] || [ ! -f "$KAT/slhdsa_acvp_keygen.tsv" ]; then
    echo "no slhdsa_vectors.tsv or slhdsa_acvp_keygen.tsv in $KAT" >&2
    status=1
  elif run_build "release" slhdsa-release --release; then
    "$WORK/slhdsa-release" "$KAT" >"$WORK/slhdsa-release.out" 2>&1
    exit_code=$?
    sed 's/^/  /' "$WORK/slhdsa-release.out"
    if [ "$exit_code" -ne 0 ]; then
      echo "release: exited $exit_code"
      status=1
    elif ! grep -q "known answers ok=12 bad=0" "$WORK/slhdsa-release.out" ||
         ! grep -q "acvp keygen ok=12 bad=0" "$WORK/slhdsa-release.out"; then
      echo "release: known answers did not all pass"
      status=1
    else
      echo "  release self test and 12-set known answers passed"
    fi
  fi
fi

echo
echo "== proving the checks can fail when std/slhdsa is broken"
rm -rf "$WORK/patched"
mkdir -p "$WORK/patched"
cp -R "$REPO/src/std" "$REPO/src/iyi" "$WORK/patched/"
sed 's/verify_internal(p, pk, pure_message(ctx, msg), sig)/true/' "$REPO/src/std/slhdsa.iyi" >"$WORK/patched/std/slhdsa.iyi"
if ! IYI_PATH="$WORK/patched${PSEP}$REPO/src${PSEP}$REPO/samples/iyi" "$IYI" build --release -o "$WORK/slhdsa-broken" "$REPO/bench/std_slhdsa_exercise.iyi" >"$WORK/broken.build.log" 2>&1; then
  echo "broken: the patched std library did not build"
  tail -12 "$WORK/broken.build.log"
  status=1
elif "$WORK/slhdsa-broken" >"$WORK/broken.out" 2>&1; then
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
