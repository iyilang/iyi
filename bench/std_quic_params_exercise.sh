#!/usr/bin/env bash
# Exercise QUIC transport parameters and a duplicate-detection mutation.
set -u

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

if ! "$IYI" build -o "$WORK/params" "$REPO/bench/std_quic_params_exercise.iyi" >"$WORK/build.log" 2>&1; then
  echo 'transport parameters: build failed'
  tail -30 "$WORK/build.log"
  exit 1
fi
if ! "$WORK/params" >"$WORK/run.log" 2>&1; then
  echo 'transport parameters: exercise failed'
  tail -30 "$WORK/run.log"
  exit 1
fi
if ! grep -qF 'ALL CHECKS PASSED' "$WORK/run.log"; then
  echo 'transport parameters: missing pass sentinel'
  exit 1
fi
echo 'transport parameters: exercise passed'

mkdir -p "$WORK/broken/std"
if ! python3 - "$REPO/src/std/quic_params.iyi" "$WORK/broken/std/quic_params.iyi" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old = 'return TransportParameters.error("duplicate transport parameter") if seen.has_key?(id)'
new = 'return TransportParameters.error("duplicate transport parameter") if false'
if source.count(old) != 1:
    raise SystemExit('duplicate-check mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
then
  echo 'duplicate-check mutation: could not create broken copy'
  exit 1
fi
if ! IYI_PATH="$WORK/broken${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/broken-params" "$REPO/bench/std_quic_params_exercise.iyi" >"$WORK/broken-build.log" 2>&1; then
  echo 'duplicate-check mutation: broken copy did not compile'
  tail -30 "$WORK/broken-build.log"
  exit 1
fi
if "$WORK/broken-params" >"$WORK/broken-run.log" 2>&1; then
  echo 'duplicate-check mutation: exercise accepted broken decoder'
  exit 1
fi
if ! grep -qF 'FAILED duplicate known parameter' "$WORK/broken-run.log"; then
  echo 'duplicate-check mutation: failed at an unexpected assertion'
  tail -30 "$WORK/broken-run.log"
  exit 1
fi
echo 'duplicate-check mutation: rejected at duplicate known parameter'
