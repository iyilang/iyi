#!/usr/bin/env bash
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd)"
IYI="${IYI:-$REPO/bin/iyi}"
OPENSSL="${OPENSSL:-openssl}"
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

mkdir -p "$WORK/pki"
(
  cd "$WORK/pki"
  printf '[ req ]\ndistinguished_name = dn\nprompt = no\n[ dn ]\nCN = Interop-Root\n[ ca ]\nbasicConstraints = critical,CA:TRUE\nkeyUsage = critical,keyCertSign\n' >ca.cnf
  printf '[ req ]\ndistinguished_name = dn\nprompt = no\n[ dn ]\nCN = localhost\n' >leaf.cnf
  printf 'subjectAltName=DNS:localhost\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\n' >leaf.ext
  "$OPENSSL" req -x509 -config ca.cnf -extensions ca -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout ca.key -out ca.pem -days 30
  "$OPENSSL" req -new -config leaf.cnf -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout leaf.key -out leaf.csr
  "$OPENSSL" x509 -req -in leaf.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out leaf.pem -days 20 -extfile leaf.ext
) >"$WORK/pki.log" 2>&1 || {
  echo 'test certificate generation failed'
  cat "$WORK/pki.log"
  exit 1
}

build_and_run() {
  "$IYI" build -o "$WORK/core" "$REPO/bench/std_quic_core_exercise.iyi" >"$WORK/build.log" 2>&1 || {
    echo 'core exercise build failed'
    tail -40 "$WORK/build.log"
    exit 1
  }
  "$WORK/core" "$WORK/pki" >"$WORK/core.out" 2>&1 || {
    echo 'core exercise failed'
    cat "$WORK/core.out"
    exit 1
  }
  grep -qF 'ALL CHECKS PASSED' "$WORK/core.out" || {
    echo 'core exercise missing pass sentinel'
    exit 1
  }
  cat "$WORK/core.out"
  "$WORK/core" "$WORK/pki" streams-only >"$WORK/streams-only.out" 2>&1 || {
    echo 'bounded streams-only baseline failed'
    cat "$WORK/streams-only.out"
    exit 1
  }
  grep -qF 'ALL CHECKS PASSED' "$WORK/streams-only.out" || {
    echo 'bounded streams-only baseline missing pass sentinel'
    exit 1
  }
  "$WORK/core" "$WORK/pki" updates-only >"$WORK/updates-only.out" 2>&1 || {
    echo 'bounded updates-only baseline failed'
    cat "$WORK/updates-only.out"
    exit 1
  }
  grep -qF 'ALL CHECKS PASSED' "$WORK/updates-only.out" || {
    echo 'bounded updates-only baseline missing pass sentinel'
    exit 1
  }
}

mutation() {
  local name="$1" old="$2" replacement="$3" expected="$4" mode="${5:-all}"
  mkdir -p "$WORK/$name/std"
  python3 - "$REPO/src/std/quic_core.iyi" "$WORK/$name/std/quic_core.iyi" "$old" "$replacement" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old, replacement = sys.argv[3:]
if source.count(old) != 1:
    raise SystemExit('mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, replacement))
PY
  IYI_PATH="$WORK/$name${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/$name-core" "$REPO/bench/std_quic_core_exercise.iyi" >"$WORK/$name.build.log" 2>&1 || {
    echo "$name mutation build failed"
    tail -40 "$WORK/$name.build.log"
    exit 1
  }
  if "$WORK/$name-core" "$WORK/pki" "$mode" >"$WORK/$name.out" 2>&1; then
    echo "$name mutation was accepted"
    exit 1
  fi
  if ! grep -qF "$expected" "$WORK/$name.out"; then
    echo "$name mutation failed at the wrong assertion"
    cat "$WORK/$name.out"
    exit 1
  fi
  echo "$name mutation rejected at expected assertion"
}

build_and_run
mutation held-packets \
  'if buffer && buffer.read_keys && !buffer.discarded' \
  'if buffer && buffer.read_keys && !buffer.discarded && false' \
  'handshake needed a PTO without loss'
mutation initial-padding \
  'if kind == PacketType::Initial && (!@server || eliciting)' \
  'if false' \
  'client Initial below 1200'
mutation stream-requeue \
  '  private def requeue_lost(packet : SentPacket) : Nil' \
  $'  private def requeue_lost(packet : SentPacket) : Nil\n    return' \
  'echo incomplete' 'streams-only'
mutation terminal-wake \
  '@broadcast = true if @waiters > 0' \
  '@broadcast = false' \
  'untrusted woke all connection waiters'
mutation drain-ack-wake \
  $'          record.send.on_acked(frame.b, frame.c >> 1, (frame.c & 1_u64) != 0_u64)\n          stream_bell(frame.a).ring_all' \
  $'          record.send.on_acked(frame.b, frame.c >> 1, (frame.c & 1_u64) != 0_u64)\n          nil' \
  'completing ACK did not wake a drained-stream waiter' 'streams-only'
mutation responder-update \
  '    if @write_phase != phase' \
  '    if false && @write_phase != phase' \
  'two acknowledged key updates did not complete on both peers' 'updates-only'
