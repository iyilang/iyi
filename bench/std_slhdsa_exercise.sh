#!/usr/bin/env bash
# Exercises `std/slhdsa`.
#
#     bash bench/std_slhdsa_exercise.sh
#
# Builds bench/std_slhdsa_exercise.iyi --release and runs it three ways:
# the self test on fast sets (sizes, contexts, hedged signing, a signature
# or a key one byte off); the subset of NIST's ACVP vectors vendored in
# bench/std_slhdsa_fixture; and the 12-set known-answer table
# bench/std_slhdsa_vectors.tsv, where per set keygen(seed) reproduces the
# public key and deterministic signing reproduces the signature digest.
# The known-answer pass takes the longest (SLH-DSA signing is not cheap);
# SKIP_KAT=1 leaves it out. Then broken copies of the module: the checks
# must fail where they say.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"

case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT) PSEP=';' ;;
  *) PSEP=':' ;;
esac

PY=""
for candidate in python3 python; do
  if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import sys' >/dev/null 2>&1; then
    PY="$candidate"
    break
  fi
done

IYI="${IYI:-$REPO/bin/iyi}"
WORK="$(mktemp -d)"
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    REPO="$(cygpath -m "$REPO")"
    WORK="$(cygpath -m "$WORK")"
    ;;
esac
trap 'rm -rf "$WORK"' EXIT

status=0
export IYI_PATH="$REPO/src${PSEP}$REPO/samples/iyi"
PROGRAM="$REPO/bench/std_slhdsa_exercise.iyi"
VECTORS="$REPO/bench/std_slhdsa_fixture/acvp_slh_dsa.tsv"

if ! "$IYI" build --release "$PROGRAM" -o "$WORK/slh" >"$WORK/build.out" 2>&1; then
  cat "$WORK/build.out"
  echo "FAIL: the build"
  exit 1
fi

run_exercise() {
  # run_exercise <label> <arguments...>
  local label="$1"
  shift
  echo "== the std/slhdsa exercise, $label"
  if "$WORK/slh" "$@" >"$WORK/run.out" 2>&1; then
    cat "$WORK/run.out"
  else
    cat "$WORK/run.out"
    echo "FAIL: the $label run"
    status=1
  fi
}

run_exercise "the self test"
run_exercise "NIST's ACVP vectors" data "$VECTORS"
if [ "${SKIP_KAT:-0}" != "1" ]; then
  run_exercise "the known answers of the 12 sets" known "$REPO/bench/std_slhdsa_vectors.tsv"
fi

echo "== proving the checks can fail when the module is broken"
# prove_broken <label> <phrase> <old> <new> [<arguments...>]: the exercise,
# run with the arguments, must fail on the changed module and say <phrase>.
prove_broken() {
  local label="$1" phrase="$2" old="$3" new="$4"
  shift 4
  rm -rf "$WORK/patched"
  mkdir -p "$WORK/patched/std"
  if [ -z "$PY" ]; then
    echo "  no python3 on this machine, so the proof '$label' is unmeasured"
    return
  fi
  if ! OLD="$old" NEW="$new" "$PY" - "$REPO/src/std/slhdsa.iyi" "$WORK/patched/std/slhdsa.iyi" <<'PY'
import os
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
if src.count(os.environ["OLD"]) != 1:
    raise SystemExit("patch site missing")
Path(sys.argv[2]).write_text(src.replace(os.environ["OLD"], os.environ["NEW"]), encoding="utf-8")
PY
  then
    echo "  FAIL: the patch '$label' did not apply"
    status=1
  elif ! IYI_PATH="$WORK/patched${PSEP}$REPO/src${PSEP}$REPO/samples/iyi" \
    "$IYI" build --release "$PROGRAM" -o "$WORK/broken" >"$WORK/mut.out" 2>&1; then
    echo "  FAIL: the copy '$label' did not build:"
    tail -3 "$WORK/mut.out" | sed 's/^/    /'
    status=1
  elif "$WORK/broken" "$@" >"$WORK/mut.out" 2>&1; then
    echo "  FAIL: the exercise PASSED on $label"
    status=1
  elif grep -qF -e "$phrase" "$WORK/mut.out"; then
    echo "  $label is caught"
  else
    echo "  FAIL: $label failed, but not where it should have:"
    tail -3 "$WORK/mut.out" | sed 's/^/    /'
    status=1
  fi
}

prove_broken "the context's bytes left out on both sides" "another context of the same length verified" \
  'o[2 + i] = ctx[i]' 'o[2 + i] = 0_u8'
prove_broken "the context's bytes left out, at NIST's vectors" "slhdsa acvp vectors failed" \
  'o[2 + i] = ctx[i]' 'o[2 + i] = 0_u8' data "$VECTORS"
prove_broken "rnd ignored" "rnd ignored" \
  'opt = rnd.size == n ? rnd : pkseed' 'opt = pkseed'
prove_broken "rnd ignored, at NIST's vectors" "slhdsa acvp vectors failed" \
  'opt = rnd.size == n ? rnd : pkseed' 'opt = pkseed' data "$VECTORS"
prove_broken "a longer signature accepted" "a signature one byte too long verified" \
  'sig.size == p.sig_bytes' 'sig.size >= p.sig_bytes'
prove_broken "a longer signature accepted, at NIST's vectors" "slhdsa acvp vectors failed" \
  'sig.size == p.sig_bytes' 'sig.size >= p.sig_bytes' data "$VECTORS"
prove_broken "verify without its context limit" "arithmetic overflow" \
  '&& ctx.size <= 255' ''
prove_broken "the root compared on one byte" "a root that matches in its first byte verified" \
  'while i < p.n
      same = false' 'while i < 1
      same = false'

if [ "$status" -eq 0 ]; then
  echo "ALL CHECKS PASSED"
else
  echo "SOME CHECKS FAILED"
fi
exit $status
