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
  # The same leaf with names enough to make it 3.3 KB, so the server's first
  # flight is several datagrams.
  {
    printf 'subjectAltName=DNS:localhost'
    i=0
    while [ "$i" -lt 88 ]; do
      printf ',DNS:alternative-name-%03d.localhost' "$i"
      i=$((i + 1))
    done
    printf '\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\n'
  } >big.ext
  "$OPENSSL" x509 -req -in leaf.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out big.pem -days 20 -extfile big.ext
) >"$WORK/pki.log" 2>&1 || {
  echo 'test certificate generation failed'
  cat "$WORK/pki.log"
  exit 1
}

build_and_run() {
  "$IYI" build -Diyi_quic_open_count -o "$WORK/core" "$REPO/bench/std_quic_core_exercise.iyi" >"$WORK/build.log" 2>&1 || {
    echo 'core exercise build failed'
    tail -40 "$WORK/build.log"
    exit 1
  }
  "$WORK/core" "$WORK/pki" >"$WORK/core.out" 2>&1 || {
    echo 'core exercise failed'
    cat "$WORK/core.out"
    exit 1
  }
  if grep -qF 'certificate-dependent sections skipped: no test PKI directory was given' "$WORK/core.out"; then
    echo 'core exercise unexpectedly skipped certificate-dependent checks'
    exit 1
  fi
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
  "$WORK/core" "$WORK/pki" contention-only >"$WORK/contention-only.out" 2>&1 || {
    echo 'contention-only baseline failed'
    cat "$WORK/contention-only.out"
    exit 1
  }
  grep -qF 'reader and writer bell contention passed' "$WORK/contention-only.out" || {
    echo 'contention-only baseline missing pass sentinel'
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
  IYI_PATH="$WORK/$name${PSEP}$IYI_PATH" "$IYI" build -Diyi_quic_open_count -o "$WORK/$name-core" "$REPO/bench/std_quic_core_exercise.iyi" >"$WORK/$name.build.log" 2>&1 || {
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
mutation pto-one-space \
  '        probe(Space::Initial, 1) if probed != Space::Initial && crypto_outstanding?(@initial)' \
  '        nil' \
  'handshake stuck after losing server datagrams 1, 3, 7 and 10' 'loss-sweep-only'
mutation initial-ack-held \
  '(kind != PacketType::Initial || @server) && !closing' \
  'kind != PacketType::Initial && !closing' \
  'Initial ACK was held by a full congestion window' 'full-window-only'
mutation unbounded-retirements \
  'if @retiring.size >= MAX_RETIRING' \
  'if false' \
  'unacknowledged retirements were not bounded' 'retire-only'
mutation first-update-unacknowledged \
  'if @write_phase == @read_phase && @peer_update_pending_ack' \
  'if @write_phase == @read_phase' \
  'a first key update before any 1-RTT ACK closed the connection' 'early-update-only'
mutation terminal-wake \
  '    signal_waiters(true)' \
  '    signal_waiters(false)' \
  'untrusted woke all connection waiters'
mutation drain-ack-wake \
  $'          record.send.on_acked(frame.b, frame.c >> 1, (frame.c & 1_u64) != 0_u64)\n          stream_bell(frame.a).ring_all' \
  $'          record.send.on_acked(frame.b, frame.c >> 1, (frame.c & 1_u64) != 0_u64)\n          nil' \
  'completing ACK did not wake a drained-stream waiter' 'streams-only'
mutation responder-update \
  '    if @write_phase != phase' \
  '    if false && @write_phase != phase' \
  'two acknowledged key updates did not complete on both peers' 'updates-only'
mutation trial-previous-then-next \
  '    plain = candidate.open_prepared(bytes, header, number)' \
  $'    if choice == 2\n      previous = @previous_read_keys\n      previous.open_prepared(bytes, header, number) if previous\n    end\n    plain = candidate.open_prepared(bytes, header, number)' \
  'one AEAD open for next-phase packet' 'updates-only'

# Restore the shared-token broadcast that let a writer consume its own wake.
mkdir -p "$WORK/bell-livelock/std"
python3 - "$REPO/src/std/quic_core.iyi" "$WORK/bell-livelock/std/quic_core.iyi" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
start = source.index("# A waiter has its own token")
end = source.index("pub enum QuicState", start)
old = '''# Deliberately broken shared-token bell.
pub class QuicBell
  def initialize
    @channel = Channel(Int32).new(1)
    @waiters = 0
    @broadcast = false
  end
  def ring : Nil
    select
    when @channel.send(1)
      nil
    else
      nil
    end
  end
  def ring_all : Nil
    @broadcast = true if @waiters > 0
    ring
  end
  def wait(ms : Int32? = nil) : Bool | Cancelled
    @waiters = @waiters + 1
    answer : Bool | Cancelled = false
    if ms
      select
      when received = @channel.receive
        answer = received.is_a?(Cancelled) ? received : true
      when timeout(ms)
        nil
      end
    else
      received = @channel.receive
      answer = received.is_a?(Cancelled) ? received : true
    end
    @waiters = @waiters - 1
    if @broadcast
      if @waiters > 0
        ring
      else
        @broadcast = false
      end
    end
    answer
  end
end

'''
Path(sys.argv[2]).write_text(source[:start] + old + source[end:])
PY
IYI_PATH="$WORK/bell-livelock${PSEP}$IYI_PATH" "$IYI" build -Diyi_quic_open_count -o "$WORK/bell-livelock-core" "$REPO/bench/std_quic_core_exercise.iyi" >"$WORK/bell-livelock.build.log" 2>&1 || {
  echo 'bell-livelock mutation build failed'
  tail -40 "$WORK/bell-livelock.build.log"
  exit 1
}
if "$WORK/bell-livelock-core" "$WORK/pki" contention-only >"$WORK/bell-livelock.out" 2>&1; then
  echo 'shared-token bell mutation was accepted'
  exit 1
fi
if ! grep -qF 'writer consumed its own broadcast repeatedly' "$WORK/bell-livelock.out"; then
  echo 'shared-token bell failed at the wrong assertion'
  cat "$WORK/bell-livelock.out"
  exit 1
fi
echo 'shared-token bell rejected at the wake-count assertion'

# A deliberately noncompliant initiator bypasses its local ACK guard. The
# receiver must reject the next phase before acknowledging the previous one.
mkdir -p "$WORK/illegal-peer/std"
python3 - "$REPO/src/std/quic_core.iyi" "$WORK/illegal-peer/std/quic_core.iyi" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old = '    return QuicError.new("current QUIC key phase is not acknowledged") unless @write_phase_acked'
new = '    return QuicError.new("current QUIC key phase is not acknowledged") if false'
if source.count(old) != 1:
    raise SystemExit('key-update ACK guard is missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
IYI_PATH="$WORK/illegal-peer${PSEP}$IYI_PATH" "$IYI" build -Diyi_quic_open_count -o "$WORK/illegal-peer-core" "$REPO/bench/std_quic_core_exercise.iyi" >"$WORK/illegal-peer.build.log" 2>&1 || {
  echo 'illegal-peer fixture build failed'
  tail -40 "$WORK/illegal-peer.build.log"
  exit 1
}
if ! "$WORK/illegal-peer-core" "$WORK/pki" illegal-only >"$WORK/illegal-peer.out" 2>&1; then
  echo 'illegal-peer fixture failed'
  cat "$WORK/illegal-peer.out"
  exit 1
fi
grep -qF 'illegal key update passed' "$WORK/illegal-peer.out" || {
  echo 'illegal-peer fixture missing pass sentinel'
  exit 1
}
echo 'unacknowledged peer key update rejected with 0x0e'

# A late STREAM frame for a released stream must not re-track its id: the
# STREAM path must keep its retired guards.
mutation late-stream-guard \
  $'      return nil if record && record.retired\n      limit = table.connection_credit_update\n      queue_control(Frame.new(0x10_u64, [limit])) if limit\n      retire_stream(table, id) if record && record.recv.abandoned\n      return nil if record && record.retired\n' \
  $'      limit = table.connection_credit_update\n      queue_control(Frame.new(0x10_u64, [limit])) if limit\n      retire_stream(table, id) if record && record.recv.abandoned\n' \
  'late STREAM frame changed tracked stream ids' 'late-only'
