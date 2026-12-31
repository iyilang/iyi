#!/usr/bin/env bash
# Exercise QUIC version 1 integer, frame, packet number and protection primitives.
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
status=0

build_and_run() {
  local label="$1" name="$2"
  shift 2
  if ! "$IYI" build "$@" -o "$WORK/$name" "$REPO/bench/std_quic_exercise.iyi" >"$WORK/$name.build.log" 2>&1; then
    echo "  $label build failed"
    tail -20 "$WORK/$name.build.log"
    status=1
    return 1
  fi
  if ! "$WORK/$name" >"$WORK/$name.out" 2>&1; then
    echo "  $label failed"
    tail -20 "$WORK/$name.out"
    status=1
    return 1
  fi
  if ! grep -qF 'ALL CHECKS PASSED' "$WORK/$name.out"; then
    echo "  $label missing pass sentinel"
    status=1
    return 1
  fi
  echo "  $label passed"
}

echo '== QUIC exercise'
build_and_run plain quic-plain || true
for phrase in '== QUIC integers and packet numbers' '== RFC 9001 packet protection' '== RFC 9001 frames' '== QUIC frame families'; do
  if ! grep -qF "$phrase" "$WORK/quic-plain.out" 2>/dev/null; then
    echo "  missing section: $phrase"
    status=1
  fi
done
build_and_run release quic-release --release || true

echo '== negative control: incorrect Initial IV label'
PY=""
for candidate in python3 python; do
  if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import sys' >/dev/null 2>&1; then
    PY="$candidate"
    break
  fi
done
if [ -z "$PY" ]; then
  echo '  failed: Python is required to make the broken copy'
  status=1
else
  mkdir -p "$WORK/broken/std"
  if ! "$PY" - "$REPO/src/std/quic.iyi" "$WORK/broken/std/quic.iyi" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old = 'expand_label(secret, "quic iv", 12, sha384)'
new = 'expand_label(secret, "quic xv", 12, sha384)'
if source.count(old) != 1:
    raise SystemExit('IV-label mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
  then
    echo '  failed: could not make the broken copy'
    status=1
  elif ! IYI_PATH="$WORK/broken${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/quic-broken" "$REPO/bench/std_quic_exercise.iyi" >"$WORK/broken.build.log" 2>&1; then
    echo '  failed: broken copy did not compile'
    tail -20 "$WORK/broken.build.log"
    status=1
  elif "$WORK/quic-broken" >"$WORK/broken.out" 2>&1; then
    echo '  failed: exercise accepted the broken IV derivation'
    status=1
  elif ! grep -qF 'failed client iv' "$WORK/broken.out"; then
    echo '  failed: broken derivation was rejected at the wrong assertion'
    tail -20 "$WORK/broken.out"
    status=1
  else
    echo '  wrong IV label was rejected at the RFC client IV assertion'
  fi
fi

echo '== QUIC TLS Initial-flight contract'
if ! "$IYI" build -o "$WORK/quic-tls-contract" "$REPO/bench/fixtures/quic_tls_contract.iyi" >"$WORK/tls-contract.build.log" 2>&1; then
  echo '  TLS contract driver build failed'
  tail -20 "$WORK/tls-contract.build.log"
  status=1
elif ! "$WORK/quic-tls-contract" >"$WORK/tls-contract.out" 2>&1; then
  echo '  TLS contract failed'
  tail -20 "$WORK/tls-contract.out"
  status=1
elif ! grep -qF 'QUIC TLS contract: guards and record-free Initial flight pass' "$WORK/tls-contract.out"; then
  echo '  TLS contract missing pass sentinel'
  status=1
else
  echo '  factory guards and record-free Initial flight passed'
fi

echo '== negative control: missing QUIC ALPN'
if [ -z "$PY" ]; then
  echo '  failed: Python is required to make the broken TLS copy'
  status=1
else
  mkdir -p "$WORK/broken-tls/std"
  if ! "$PY" - "$REPO/src/std/tls.iyi" "$WORK/broken-tls/std/tls.iyi" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old = 'return TlsError.new("QUIC requires ALPN", TlsAlert::NO_APPLICATION_PROTOCOL) if protocols.empty?'
new = 'return TlsError.new("QUIC requires ALPN", TlsAlert::NO_APPLICATION_PROTOCOL) if false'
if source.count(old) != 1:
    raise SystemExit('ALPN guard mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
  then
    echo '  failed: could not make the broken TLS copy'
    status=1
  elif ! IYI_PATH="$WORK/broken-tls${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/quic-tls-broken" "$REPO/bench/fixtures/quic_tls_contract.iyi" >"$WORK/tls-broken.build.log" 2>&1; then
    echo '  failed: broken TLS copy did not compile'
    tail -20 "$WORK/tls-broken.build.log"
    status=1
  elif "$WORK/quic-tls-broken" >"$WORK/tls-broken.out" 2>&1; then
    echo '  failed: contract accepted a missing ALPN guard'
    status=1
  elif ! grep -qF 'missing ALPN was accepted' "$WORK/tls-broken.out"; then
    echo '  failed: broken TLS was rejected at the wrong assertion'
    tail -20 "$WORK/tls-broken.out"
    status=1
  else
    echo '  missing ALPN guard was rejected at the expected assertion'
  fi
fi

echo '== aioquic interoperability'
QUIC_PYTHON="${QUIC_PYTHON:-python3}"
if ! command -v "$QUIC_PYTHON" >/dev/null 2>&1 || ! "$QUIC_PYTHON" -c 'import aioquic' >/dev/null 2>&1; then
  echo "  skipped: $QUIC_PYTHON cannot import aioquic"
elif ! "$IYI" build -o "$WORK/quic-interop" "$REPO/bench/fixtures/quic_interop.iyi" >"$WORK/interop.build.log" 2>&1; then
  echo '  interoperability driver build failed'
  tail -20 "$WORK/interop.build.log"
  status=1
elif ! "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_interop.py" "$WORK/quic-interop"; then
  echo '  interoperability check failed'
  status=1
else
  echo '  interoperability check passed'
fi

echo '== OpenSSL QUIC TLS handshake interoperability'
OPENSSL_QUIC_PREFIX="${OPENSSL_QUIC_PREFIX:-/opt/homebrew/opt/openssl@4}"
if [ -z "$PY" ] || ! command -v cc >/dev/null 2>&1 || \
   [ ! -x "$OPENSSL_QUIC_PREFIX/bin/openssl" ] || \
   [ ! -r "$OPENSSL_QUIC_PREFIX/include/openssl/ssl.h" ]; then
  echo '  skipped: OpenSSL 4.1, cc or Python is unavailable'
elif ! "$PY" "$REPO/bench/fixtures/quic_tls_interop.py" --iyi "$IYI" --openssl-prefix "$OPENSSL_QUIC_PREFIX"; then
  echo '  OpenSSL QUIC TLS interoperability failed'
  status=1
else
  echo '  OpenSSL QUIC TLS interoperability passed'
fi

if [ "$status" -eq 0 ]; then
  echo 'the std/quic exercise holds'
else
  echo 'the std/quic exercise did not hold'
fi
exit "$status"
