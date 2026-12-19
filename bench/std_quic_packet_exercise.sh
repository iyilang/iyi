#!/usr/bin/env bash
# Exercise packet construction, parsing, protection and the length negative control.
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

if ! "$IYI" build -o "$WORK/packet" "$REPO/bench/std_quic_packet_exercise.iyi" >"$WORK/build.log" 2>&1; then
  echo 'packet exercise build failed'
  tail -30 "$WORK/build.log"
  exit 1
fi
if ! "$WORK/packet" >"$WORK/packet.out" 2>&1; then
  echo 'packet exercise failed'
  tail -30 "$WORK/packet.out"
  exit 1
fi
for phrase in '== RFC 9001 Initial packets' '== Coalescing and short headers' '== Retry and Version Negotiation' '== Malformed packets and constructors' 'ALL CHECKS PASSED'; do
  if ! grep -qF "$phrase" "$WORK/packet.out"; then
    echo "packet exercise missing: $phrase"
    exit 1
  fi
done
cat "$WORK/packet.out"

echo '== Negative control: omit the AEAD tag from the long-header Length'
PY=''
for candidate in python3 python; do
  if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import sys' >/dev/null 2>&1; then
    PY="$candidate"
    break
  fi
done
if [ -z "$PY" ]; then
  echo 'negative control needs Python'
  exit 1
fi
mkdir -p "$WORK/broken/std"
if ! "$PY" - "$REPO/src/std/quic_packet.iyi" "$WORK/broken/std/quic_packet.iyi" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old = 'packet_length = payload_length + pn_bytes.size + 16'
new = 'packet_length = payload_length + pn_bytes.size'
if source.count(old) != 1:
    raise SystemExit('packet Length mutation site missing or ambiguous')
mutated = source.replace(old, new)
if mutated == source or mutated.count(new) != 1:
    raise SystemExit('packet Length mutation was not applied exactly once')
Path(sys.argv[2]).write_text(mutated)
PY
then
  echo 'negative control mutation failed'
  exit 1
fi
if ! IYI_PATH="$WORK/broken${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/broken-packet" "$REPO/bench/std_quic_packet_exercise.iyi" >"$WORK/broken-build.log" 2>&1; then
  echo 'negative control failed to compile'
  tail -30 "$WORK/broken-build.log"
  exit 1
fi
if "$WORK/broken-packet" >"$WORK/broken.out" 2>&1; then
  echo 'negative control accepted the wrong packet length'
  exit 1
fi
if ! grep -qF 'failed RFC A.2 unprotected header' "$WORK/broken.out"; then
  echo 'negative control failed at an unexpected assertion'
  tail -30 "$WORK/broken.out"
  exit 1
fi
echo 'negative control rejected the altered Length at the RFC A.2 header assertion'
