#!/usr/bin/env bash
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd)"
IYI="${IYI:-$REPO/bin/iyi}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    REPO="$(cygpath -m "$REPO")"
    WORK="$(cygpath -m "$WORK")"
    PSEP=';'
    ;;
  *) PSEP=':' ;;
esac
export IYI_PATH="$REPO/src${PSEP}$REPO/samples/iyi"

if ! "$IYI" build -o "$WORK/recovery" "$REPO/bench/std_quic_recovery_exercise.iyi" >"$WORK/build.log" 2>&1; then
  cat "$WORK/build.log"
  exit 1
fi
if ! "$WORK/recovery" >"$WORK/run.log" 2>&1; then
  cat "$WORK/run.log"
  exit 1
fi
cat "$WORK/run.log"
grep -qF 'ALL CHECKS PASSED' "$WORK/run.log"

mkdir -p "$WORK/broken/std"
python3 - "$REPO/src/std/quic_recovery.iyi" "$WORK/broken/std/quic_recovery.iyi" <<'PY'
import pathlib
import re
import sys
source = pathlib.Path(sys.argv[1]).read_text()
mutated, count = re.subn(r'(?m)^(\s*PACKET_THRESHOLD\s*=\s*)3_u64$', r'\g<1>30_u64', source)
if count != 1:
    raise SystemExit('packet-threshold mutation site missing or ambiguous')
pathlib.Path(sys.argv[2]).write_text(mutated)
PY
if ! IYI_PATH="$WORK/broken${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/broken-recovery" "$REPO/bench/std_quic_recovery_exercise.iyi" >"$WORK/broken-build.log" 2>&1; then
  echo 'packet-threshold mutant did not compile'
  cat "$WORK/broken-build.log"
  exit 1
fi
if "$WORK/broken-recovery" >"$WORK/broken-run.log" 2>&1; then
  echo 'packet-threshold mutant unexpectedly passed'
  exit 1
fi
if ! grep -qF 'failed packet threshold loss' "$WORK/broken-run.log"; then
  echo 'packet-threshold mutant failed at the wrong assertion'
  cat "$WORK/broken-run.log"
  exit 1
fi
echo 'packet-threshold mutant rejected at packet threshold loss'
