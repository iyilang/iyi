#!/usr/bin/env bash
# Exercise QUIC endpoints on loopback in plain and optimized builds.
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
  local label="$1"
  shift
  "$IYI" build "$@" -o "$WORK/$label" "$REPO/bench/std_quic_endpoint_exercise.iyi" >"$WORK/$label.build.log" 2>&1 || {
    echo "$label build failed"
    tail -40 "$WORK/$label.build.log"
    exit 1
  }
  "$WORK/$label" "$WORK/pki" >"$WORK/$label.out" 2>&1 || {
    echo "$label exercise failed"
    cat "$WORK/$label.out"
    exit 1
  }
  grep -qF 'ALL CHECKS PASSED' "$WORK/$label.out" || {
    echo "$label exercise missing pass sentinel"
    exit 1
  }
  if grep -qF 'SKIPPED endpoint scenarios:' "$WORK/$label.out"; then
    echo "$label exercise unexpectedly skipped certificate scenarios"
    cat "$WORK/$label.out"
    exit 1
  fi
  echo "== $label"
  cat "$WORK/$label.out"
}

build_and_run plain
build_and_run release --release

# Other classes in std/quic_endpoint may use these helpers; consumers may not.
refuses_internal() {
  local label="$1" method="$2" expression="$3"
  cat >"$WORK/internal-$label.iyi" <<EOF
module bench/internal_$label
import std/quic_endpoint::{QuicClient}
import std/tls::{TlsConfig}
QuicClient.connect("127.0.0.1", 1, "localhost", TlsConfig.new) do |connection|
  $expression
  nil
end
EOF
  if "$IYI" build -o "$WORK/internal-$label" "$WORK/internal-$label.iyi" >"$WORK/internal-$label.log" 2>&1; then
    echo "internal $method was callable by a consumer"
    exit 1
  fi
  if ! grep -qF "protected method '$method' called" "$WORK/internal-$label.log"; then
    echo "internal $method failed for an unrelated reason"
    tail -30 "$WORK/internal-$label.log"
    exit 1
  fi
}
refuses_internal core core 'connection.core'
refuses_internal started handler_started 'connection.handler_started'
refuses_internal set_started 'handler_started=' 'connection.handler_started = true'
refuses_internal pending 'close_pending?' 'connection.close_pending?'
refuses_internal deadline close_deadline 'connection.close_deadline'
refuses_internal apply apply_close 'connection.apply_close'
refuses_internal send send_failed 'connection.send_failed'
echo 'driver internals are inaccessible to consumers'

# Hold the client handshake space open to exercise the bounded close path
# when confirmation never arrives. The core copy exists only for this run.
mkdir -p "$WORK/no-confirmation/std"
python3 - "$REPO/src/std/quic_core.iyi" "$WORK/no-confirmation/std/quic_core.iyi" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text()
old = '''      @confirmed = true
      @recovery.handshake_confirmed = true
      @recovery.peer_completed_address_validation = true
      discard_space(@handshake)
    elsif kind == 0x07_u64'''
new = '''      nil
    elsif kind == 0x07_u64'''
if source.count(old) != 1:
    raise SystemExit('handshake confirmation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
IYI_PATH="$WORK/no-confirmation${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/no-confirmation-exercise" "$REPO/bench/std_quic_endpoint_exercise.iyi" >"$WORK/no-confirmation.build.log" 2>&1 || {
  echo 'no-confirmation exercise build failed'
  tail -40 "$WORK/no-confirmation.build.log"
  exit 1
}
"$WORK/no-confirmation-exercise" "$WORK/pki" no-confirmation >"$WORK/no-confirmation.out" 2>&1 || {
  echo 'no-confirmation exercise failed'
  cat "$WORK/no-confirmation.out"
  exit 1
}
grep -qF 'ALL CHECKS PASSED' "$WORK/no-confirmation.out" || {
  echo 'no-confirmation exercise missing pass sentinel'
  exit 1
}
echo 'unconfirmed handshake close deadline passed'

mkdir -p "$WORK/broken/std"
python3 - "$REPO/src/std/quic_endpoint.iyi" "$WORK/broken/std/quic_endpoint.iyi" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text()
old = '      @wake.ring\n    end\n  end\n\n  def take : QuicDatagram?'
new = '      nil\n    end\n  end\n\n  def take : QuicDatagram?'
if source.count(old) != 1:
    raise SystemExit('reader wake mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
IYI_PATH="$WORK/broken${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/broken-endpoint" "$REPO/bench/std_quic_endpoint_exercise.iyi" >"$WORK/broken.build.log" 2>&1 || {
  echo 'reader wake mutation build failed'
  tail -40 "$WORK/broken.build.log"
  exit 1
}
if "$WORK/broken-endpoint" "$WORK/pki" >"$WORK/broken.out" 2>&1; then
  echo 'reader wake mutation was accepted'
  exit 1
fi
if ! grep -qF 'failed client did not establish connection' "$WORK/broken.out"; then
  echo 'reader wake mutation failed at the wrong assertion'
  cat "$WORK/broken.out"
  exit 1
fi
echo 'reader wake mutation rejected at expected assertion'

# Each Initial flood check must fail without what it guards: an Initial that does
# not authenticate takes a slot, no Retry is sent under load, and a Retry token
# is not bound to the client address.
flood_mutation() {
  local name="$1" mode="$2" old="$3" new="$4" expected="$5"
  mkdir -p "$WORK/$name/std"
  python3 - "$REPO/src/std/quic_endpoint.iyi" "$WORK/$name/std/quic_endpoint.iyi" "$old" "$new" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text()
old, new = sys.argv[3:]
if source.count(old) != 1:
    raise SystemExit('flood mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
  IYI_PATH="$WORK/$name${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/$name-endpoint" "$REPO/bench/std_quic_endpoint_exercise.iyi" >"$WORK/$name.build.log" 2>&1 || {
    echo "$name mutation build failed"
    tail -40 "$WORK/$name.build.log"
    exit 1
  }
  if "$WORK/$name-endpoint" "$WORK/pki" "$mode" >"$WORK/$name.out" 2>&1; then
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
flood_mutation unauthenticated-slot unauthenticated-flood-only \
  '            next unless QuicCore.authentic_initial?(bytes, header)' \
  '            nil' \
  'unauthenticated Initials: the real client saw 1 Retry packets, not 0'
flood_mutation no-retry spoofed-flood-only \
  '    unvalidated >= threshold' \
  '    false' \
  'spoofed valid Initials: the real client did not connect'
flood_mutation unbound-token retry-binding-only \
  '    host.bytesize.times { |i| data << host.byte_at(i) }
    data << 0_u8
    data << ((port >> 8) & 255).to_u8
    data << (port & 255).to_u8' \
  '    data << 0_u8' \
  'retry binding: a token from another address was accepted'
flood_mutation silent-invalid-token retry-binding-only \
  '                @network.refuse(header, QuicError::INVALID_TOKEN, datagram.host, datagram.port)
                next' \
  '                retried_from = nil' \
  'retry binding: a token from another address was accepted'

# Corrupt one echoed byte in the endpoint's receive path. The loopback check
# must fail at its byte comparison, not merely compile the mutated copy.
mkdir -p "$WORK/broken-stream/std"
python3 - "$REPO/src/std/quic_endpoint.iyi" "$WORK/broken-stream/std/quic_endpoint.iyi" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text()
old = '      if result.is_a?(Array(UInt8))\n        bell.ring_all'
new = '      if result.is_a?(Array(UInt8))\n        result[0] = result[0] ^ 1_u8 if !@connection.server? && !result.empty?\n        bell.ring_all'
if source.count(old) != 1:
    raise SystemExit('stream read mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
IYI_PATH="$WORK/broken-stream${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/broken-stream-exercise" "$REPO/bench/std_quic_endpoint_exercise.iyi" >"$WORK/broken-stream.build.log" 2>&1 || {
  echo 'stream mutation build failed'
  tail -40 "$WORK/broken-stream.build.log"
  exit 1
}
if "$WORK/broken-stream-exercise" "$WORK/pki" stream-echo-only >"$WORK/broken-stream.out" 2>&1; then
  echo 'corrupted stream bytes were accepted'
  exit 1
fi
if ! grep -qF 'failed 64 KiB echo bytes differ' "$WORK/broken-stream.out"; then
  echo 'stream mutation failed at the wrong assertion'
  cat "$WORK/broken-stream.out"
  exit 1
fi
echo 'stream byte mutation rejected at expected assertion'

# A peer reset must reach a registered watcher.
mkdir -p "$WORK/broken-notify/std"
python3 - "$REPO/src/std/quic_core.iyi" "$WORK/broken-notify/std/quic_core.iyi" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
old = '      @accept_bell.ring\n      notify_stream_event(id)\n      stream_bell(id).ring_all'
new = '      @accept_bell.ring\n      stream_bell(id).ring_all'
if source.count(old) != 1:
    raise SystemExit('reset notification mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
IYI_PATH="$WORK/broken-notify${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/broken-notify-exercise" "$REPO/bench/std_quic_endpoint_exercise.iyi" >"$WORK/broken-notify.build.log" 2>&1 || {
  echo 'reset notification mutation build failed'
  tail -40 "$WORK/broken-notify.build.log"
  exit 1
}
if python3 -c 'import subprocess,sys; p=subprocess.run(sys.argv[1:],timeout=15); sys.exit(p.returncode)' "$WORK/broken-notify-exercise" "$WORK/pki" q1-peer-reset-only >"$WORK/broken-notify.out" 2>&1; then
  echo 'reset notification mutation was accepted'
  exit 1
fi
if ! grep -qF 'notify: peer RESET_STREAM did not ring within 1000 ms' "$WORK/broken-notify.out"; then
  echo 'reset notification mutation failed at the wrong assertion'
  cat "$WORK/broken-notify.out"
  exit 1
fi
echo 'reset notification mutation rejected at expected assertion'

# A response must wake a reader even when a writer is waiting first.
mkdir -p "$WORK/broken-duplex/std"
python3 - "$REPO/src/std/quic_core.iyi" "$WORK/broken-duplex/std/quic_core.iyi" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
old = '      stream_bell(id).ring_all\n    elsif kind == 0x10_u64'
new = '      stream_bell(id).ring\n    elsif kind == 0x10_u64'
if source.count(old) != 1:
    raise SystemExit('duplex wake mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
IYI_PATH="$WORK/broken-duplex${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/broken-duplex-exercise" "$REPO/bench/std_quic_endpoint_exercise.iyi" >"$WORK/broken-duplex.build.log" 2>&1 || {
  echo 'duplex wake mutation build failed'
  tail -40 "$WORK/broken-duplex.build.log"
  exit 1
}
if python3 -c 'import subprocess,sys; p=subprocess.run(sys.argv[1:],timeout=15); sys.exit(p.returncode)' "$WORK/broken-duplex-exercise" "$WORK/pki" q1-duplex-response >"$WORK/broken-duplex.out" 2>&1; then
  echo 'duplex wake mutation was accepted'
  exit 1
fi
if ! grep -qF 'duplex response lost wake' "$WORK/broken-duplex.out"; then
  echo 'duplex wake mutation failed at the wrong assertion'
  cat "$WORK/broken-duplex.out"
  exit 1
fi
echo 'duplex wake mutation rejected at expected assertion'

# A bell registered after the stream already saw STOP_SENDING must still ring on the later RESET_STREAM.
mkdir -p "$WORK/broken-register/std"
python3 - "$REPO/src/std/quic_endpoint.iyi" "$WORK/broken-register/std/quic_endpoint.iyi" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
old = '    @connection.core.notify_stream(@id, bell)\n    bell.ring_all if @local_reset || @local_stop || reset_code || stop_code\n'
new = '    if @local_reset || @local_stop || reset_code || stop_code\n      bell.ring_all\n    else\n      @connection.core.notify_stream(@id, bell)\n    end\n'
if source.count(old) != 1:
    raise SystemExit('late registration mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
IYI_PATH="$WORK/broken-register${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/broken-register-exercise" "$REPO/bench/std_quic_endpoint_exercise.iyi" >"$WORK/broken-register.build.log" 2>&1 || {
  echo 'late registration mutation build failed'
  tail -40 "$WORK/broken-register.build.log"
  exit 1
}
if python3 -c 'import subprocess,sys; p=subprocess.run(sys.argv[1:],timeout=15); sys.exit(p.returncode)' "$WORK/broken-register-exercise" "$WORK/pki" q1-stop-then-reset-only >"$WORK/broken-register.out" 2>&1; then
  echo 'late registration mutation was accepted'
  exit 1
fi
if ! grep -qF 'notify: peer RESET_STREAM after registration did not ring within 1000 ms' "$WORK/broken-register.out"; then
  echo 'late registration mutation failed at the wrong assertion'
  cat "$WORK/broken-register.out"
  exit 1
fi
echo 'late registration mutation rejected at expected assertion'

echo '== retention after 500 exchanges (built with -Diyi_quic_open_count)'
"$IYI" build -Diyi_quic_open_count -o "$WORK/retention-exercise" "$REPO/bench/std_quic_endpoint_exercise.iyi" >"$WORK/retention.build.log" 2>&1 || {
  echo 'retention exercise build failed'
  tail -40 "$WORK/retention.build.log"
  exit 1
}
"$WORK/retention-exercise" "$WORK/pki" q2-retention-only >"$WORK/retention.out" 2>&1 || {
  echo 'retention exercise failed'
  cat "$WORK/retention.out"
  exit 1
}
if ! grep -qF 'F12 retention after 500 exchanges: PASS' "$WORK/retention.out"; then
  echo 'retention exercise missing pass line'
  cat "$WORK/retention.out"
  exit 1
fi
echo 'retention after 500 exchanges passed'
"$WORK/retention-exercise" "$WORK/pki" q2-retired-accept-only >"$WORK/retired-accept.out" 2>&1 || {
  echo 'retired accept exercise failed'
  cat "$WORK/retired-accept.out"
  exit 1
}
grep -qF 'retired accept and bell wake: PASS' "$WORK/retired-accept.out" || {
  echo 'retired accept exercise missing pass line'
  cat "$WORK/retired-accept.out"
  exit 1
}
echo 'retired accept and bell wake: PASS'

# An EOF read after release must not restore a stored bell.
mkdir -p "$WORK/broken-bell/std"
python3 - "$REPO/src/std/quic_core.iyi" "$WORK/broken-bell/std/quic_core.iyi" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
old = '    return @retired_stream_bell if stream_retired?(id)\n'
if source.count(old) != 1:
    raise SystemExit('retired bell mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, ''))
PY
IYI_PATH="$WORK/broken-bell${PSEP}$IYI_PATH" "$IYI" build -Diyi_quic_open_count -o "$WORK/broken-bell-exercise" "$REPO/bench/std_quic_endpoint_exercise.iyi" >"$WORK/broken-bell.build.log" 2>&1 || {
  echo 'retired bell mutation build failed'
  tail -40 "$WORK/broken-bell.build.log"
  exit 1
}
if "$WORK/broken-bell-exercise" "$WORK/pki" q2-retired-accept-only >"$WORK/broken-bell.out" 2>&1; then
  echo 'retired bell mutation was accepted'
  exit 1
fi
if ! grep -qF 'F12 stored bell after released read' "$WORK/broken-bell.out"; then
  echo 'retired bell mutation failed at the wrong assertion'
  cat "$WORK/broken-bell.out"
  exit 1
fi
echo 'retired bell mutation rejected at expected assertion'

# A retired id must not be tracked when accepted: the accept path skips it.
mkdir -p "$WORK/broken-accept/std"
python3 - "$REPO/src/std/quic_endpoint.iyi" "$WORK/broken-accept/std/quic_endpoint.iyi" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
old = '        @stream_ids[accepted] = true unless @core.stream_retired?(accepted)\n'
if source.count(old) != 1:
    raise SystemExit('accept mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, '        @stream_ids[accepted] = true\n'))
PY
IYI_PATH="$WORK/broken-accept${PSEP}$IYI_PATH" "$IYI" build -Diyi_quic_open_count -o "$WORK/broken-accept-exercise" "$REPO/bench/std_quic_endpoint_exercise.iyi" >"$WORK/broken-accept.build.log" 2>&1 || {
  echo 'accept mutation build failed'
  tail -40 "$WORK/broken-accept.build.log"
  exit 1
}
if "$WORK/broken-accept-exercise" "$WORK/pki" q2-retired-accept-only >"$WORK/broken-accept.out" 2>&1; then
  echo 'accept mutation was accepted'
  exit 1
fi
if ! grep -qF 'retired accept: id was tracked' "$WORK/broken-accept.out"; then
  echo 'accept mutation failed at the wrong assertion'
  cat "$WORK/broken-accept.out"
  exit 1
fi
echo 'retired accept tracking mutation rejected at expected assertion'


# A release that keeps a released stream's ids must fail the retention check.
mkdir -p "$WORK/broken-release/std"
python3 - "$REPO/src/std/quic_core.iyi" "$WORK/broken-release/std/quic_core.iyi" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
old = '    @stream_bells.delete(id)\n    @stream_watchers.delete(id)\n    forget_stream(id)\n    @released_streams << id\n'
if source.count(old) != 1:
    raise SystemExit('release mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, ''))
PY
IYI_PATH="$WORK/broken-release${PSEP}$IYI_PATH" "$IYI" build -Diyi_quic_open_count -o "$WORK/broken-release-exercise" "$REPO/bench/std_quic_endpoint_exercise.iyi" >"$WORK/broken-release.build.log" 2>&1 || {
  echo 'release mutation build failed'
  tail -40 "$WORK/broken-release.build.log"
  exit 1
}
if "$WORK/broken-release-exercise" "$WORK/pki" q2-retention-only >"$WORK/broken-release.out" 2>&1; then
  echo 'release mutation was accepted'
  exit 1
fi
if ! grep -qE 'tracked stream ids|F12 stored bell after released read' "$WORK/broken-release.out"; then
  echo 'release mutation failed at the wrong assertion'
  cat "$WORK/broken-release.out"
  exit 1
fi
echo 'release mutation rejected at expected assertion'

# The F12 retention check must fail when a released stream keeps its bell.
mkdir -p "$WORK/broken-retention-bell/std"
python3 - "$REPO/src/std/quic_core.iyi" "$WORK/broken-retention-bell/std/quic_core.iyi" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
old = '    return @retired_stream_bell if stream_retired?(id)\n'
if source.count(old) != 1:
    raise SystemExit('retention bell mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, ''))
PY
IYI_PATH="$WORK/broken-retention-bell${PSEP}$IYI_PATH" "$IYI" build -Diyi_quic_open_count -o "$WORK/broken-retention-bell-exercise" "$REPO/bench/std_quic_endpoint_exercise.iyi" >"$WORK/broken-retention-bell.build.log" 2>&1 || {
  echo 'retention bell mutation build failed'
  tail -40 "$WORK/broken-retention-bell.build.log"
  exit 1
}
if "$WORK/broken-retention-bell-exercise" "$WORK/pki" q2-retention-only >"$WORK/broken-retention-bell.out" 2>&1; then
  echo 'retention bell mutation was accepted'
  exit 1
fi
if ! grep -qF 'F12 stored bell after released read' "$WORK/broken-retention-bell.out"; then
  echo 'retention bell mutation failed at the wrong assertion'
  cat "$WORK/broken-retention-bell.out"
  exit 1
fi
echo 'retention stored-bell mutation rejected at expected assertion'

# The F12 write-tracking check must fail when a finish after release re-tracks the id.
mkdir -p "$WORK/broken-write-tracking/std"
python3 - "$REPO/src/std/quic_endpoint.iyi" "$WORK/broken-write-tracking/std/quic_endpoint.iyi" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
old = '    @write_ids[id] = true unless @core.stream_retired?(id)\n'
if source.count(old) != 1:
    raise SystemExit('write tracking mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, '    @write_ids[id] = true\n'))
PY
IYI_PATH="$WORK/broken-write-tracking${PSEP}$IYI_PATH" "$IYI" build -Diyi_quic_open_count -o "$WORK/broken-write-tracking-exercise" "$REPO/bench/std_quic_endpoint_exercise.iyi" >"$WORK/broken-write-tracking.build.log" 2>&1 || {
  echo 'write tracking mutation build failed'
  tail -40 "$WORK/broken-write-tracking.build.log"
  exit 1
}
if "$WORK/broken-write-tracking-exercise" "$WORK/pki" q2-retention-only >"$WORK/broken-write-tracking.out" 2>&1; then
  echo 'write tracking mutation was accepted'
  exit 1
fi
if ! grep -qF 'F12 write tracking after released finish' "$WORK/broken-write-tracking.out"; then
  echo 'write tracking mutation failed at the wrong assertion'
  cat "$WORK/broken-write-tracking.out"
  exit 1
fi
echo 'write tracking mutation rejected at expected assertion'

echo '== aioquic interoperability'
QUIC_PYTHON="${QUIC_PYTHON:-python3}"
if ! command -v "$QUIC_PYTHON" >/dev/null 2>&1 || ! "$QUIC_PYTHON" -c 'import aioquic' >/dev/null 2>&1; then
  if [ "${QUIC_REQUIRE_PEER:-0}" = 1 ]; then
    echo "aioquic is required but $QUIC_PYTHON cannot import it"
    exit 1
  fi
  echo "skipped: $QUIC_PYTHON cannot import aioquic"
else
  "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" selftest
  "$IYI" build -o "$WORK/quic-endpoint-peer" "$REPO/bench/fixtures/quic_endpoint_peer.iyi" >"$WORK/peer.build.log" 2>&1 || {
    echo 'interop peer build failed'
    tail -40 "$WORK/peer.build.log"
    exit 1
  }
  "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" iyi-client --peer "$WORK/quic-endpoint-peer"
  "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" iyi-client-retry --peer "$WORK/quic-endpoint-peer"
  "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" iyi-client-loss --peer "$WORK/quic-endpoint-peer"
  "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" iyi-client-loss-hybrid --peer "$WORK/quic-endpoint-peer"
  "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" iyi-client-untrusted --peer "$WORK/quic-endpoint-peer"
  "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" iyi-server --peer "$WORK/quic-endpoint-peer"
  "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" iyi-server-loss --peer "$WORK/quic-endpoint-peer"
  "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" iyi-client-stream --peer "$WORK/quic-endpoint-peer"
  "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" iyi-client-upload --peer "$WORK/quic-endpoint-peer"
  "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" iyi-client-retry-stream --peer "$WORK/quic-endpoint-peer"
  "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" iyi-server-stream --peer "$WORK/quic-endpoint-peer"
  "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" full-s1 --peer "$WORK/quic-endpoint-peer"
  "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" full-s3 --peer "$WORK/quic-endpoint-peer"
  "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" full-iyi1 --peer "$WORK/quic-endpoint-peer"
  "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" full-iyi3 --peer "$WORK/quic-endpoint-peer"
  for role in full-s1 full-s3; do
    for initiator in aioquic iyi; do
      "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" "$role" --peer "$WORK/quic-endpoint-peer" --no-loss --update "$initiator"
      "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" "$role" --peer "$WORK/quic-endpoint-peer" --update "$initiator"
    done
  done

  # An update must retain the original header-protection key. The mutated
  # copy must handshake, reach the 128 KiB update, then stall the echo.
  mkdir -p "$WORK/new-hp/std"
  python3 - "$REPO/src/std/quic.iyi" "$WORK/new-hp/std/quic.iyi" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text()
old = 'derive_with_hp(previous.secret, previous.suite, previous.hp, true)'
new = 'derive_with_hp(previous.secret, previous.suite, nil, true)'
if source.count(old) != 1:
    raise SystemExit('header-protection mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
  IYI_PATH="$WORK/new-hp${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/new-hp-peer" "$REPO/bench/fixtures/quic_endpoint_peer.iyi" >"$WORK/new-hp.build.log" 2>&1 || {
    echo 'new header-protection key mutation build failed'
    tail -40 "$WORK/new-hp.build.log"
    exit 1
  }
  "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" negative-hp --peer "$WORK/new-hp-peer"

  # N1 loses retransmission. The handshake must finish, a stream must make
  # partial progress, and the full echo must remain incomplete after a loss.
  # N3 sends past peer credit; aioquic must report FLOW_CONTROL_ERROR.
  mkdir -p "$WORK/n1/std" "$WORK/n3/std"
  python3 - "$REPO/src/std/quic_core.iyi" "$WORK/n1/std/quic_core.iyi" "$WORK/n3/std/quic_core.iyi" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text()
start = '  private def requeue_lost(packet : SentPacket) : Nil\n'
end = '  def service(now : Int64) : Nil\n'
if source.count(start) != 1 or source.count(end) != 1:
    raise SystemExit('N1 requeue mutation site missing or ambiguous')
first = source.index(start)
last = source.index(end, first)
Path(sys.argv[2]).write_text(source[:first] + start + '    nil\n  end\n\n' + source[last:])

broken = source
for old, new in (
    ('credit = table.write_credit(id)', 'credit = VarInt::MAX - record.send_highest'),
    ('error = table.reserve_write(id, last)', 'error = nil.as(QuicError?)'),
):
    if broken.count(old) != 1:
        raise SystemExit('N3 credit mutation site missing or ambiguous: ' + old)
    broken = broken.replace(old, new)
Path(sys.argv[3]).write_text(broken)
PY
  for name in n1 n3; do
    IYI_PATH="$WORK/$name${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/$name-peer" "$REPO/bench/fixtures/quic_endpoint_peer.iyi" >"$WORK/$name.build.log" 2>&1 || {
      echo "$name peer build failed"
      tail -40 "$WORK/$name.build.log"
      exit 1
    }
    "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" "negative-$name" --peer "$WORK/$name-peer"
  done

  mkdir -p "$WORK/no-padding/std"
  python3 - "$REPO/src/std/quic_core.iyi" "$WORK/no-padding/std/quic_core.iyi" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text()
old = 'if kind == PacketType::Initial && (!@server || eliciting)'
if source.count(old) != 1:
    raise SystemExit('Initial padding mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, 'if false'))
PY
  IYI_PATH="$WORK/no-padding${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/no-padding-peer" "$REPO/bench/fixtures/quic_endpoint_peer.iyi" >"$WORK/no-padding-peer.build.log" 2>&1 || {
    echo 'no-padding peer build failed'
    tail -40 "$WORK/no-padding-peer.build.log"
    exit 1
  }
  "$QUIC_PYTHON" "$REPO/bench/fixtures/quic_endpoint_interop.py" iyi-client-no-padding --peer "$WORK/no-padding-peer"
fi
echo 'the std/quic_endpoint exercise holds'
