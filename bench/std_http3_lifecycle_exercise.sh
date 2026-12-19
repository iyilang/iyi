#!/usr/bin/env bash
# Exercise HTTP/3 lifecycle paths with loopback peers and broken-code controls.
set -u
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
guard() { perl -e 'alarm shift; exec @ARGV or die "exec failed: $!"' "$@"; }
# Seconds since the epoch, with a fraction. Bash 5 has EPOCHREALTIME. Bash 3.2, which
# the macOS runners start, has not, and perl reads the clock there.
now() {
  if [ -n "${EPOCHREALTIME:-}" ]; then
    printf '%s\n' "$EPOCHREALTIME"
  else
    perl -MTime::HiRes=time -e 'printf "%.6f\n", time'
  fi
}
START="$(now)"
# PIDS[i] is the process id of the job JOBS[i]: bash 3.2 has no associative arrays.
JOBS=()
PIDS=()

mkdir -p "$WORK/pki"
(
  cd "$WORK/pki"
  printf '[ req ]\ndistinguished_name = dn\nprompt = no\n[ dn ]\nCN = Interop-Root\n[ ca ]\nbasicConstraints = critical,CA:TRUE\nkeyUsage = critical,keyCertSign\n' >ca.cnf
  printf '[ req ]\ndistinguished_name = dn\nprompt = no\n[ dn ]\nCN = localhost\n' >leaf.cnf
  printf 'subjectAltName=DNS:localhost,IP:127.0.0.1\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\n' >leaf.ext
  "$OPENSSL" req -x509 -config ca.cnf -extensions ca -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout ca.key -out ca.pem -days 30
  "$OPENSSL" req -new -config leaf.cnf -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout leaf.key -out leaf.csr
  "$OPENSSL" x509 -req -in leaf.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out leaf.pem -days 20 -extfile leaf.ext
) >"$WORK/pki.log" 2>&1 || { cat "$WORK/pki.log"; exit 1; }

abort() {
  echo "$1"
  for pid in ${PIDS[@]+"${PIDS[@]}"}; do kill "$pid" 2>/dev/null || :; done
  wait 2>/dev/null || :
  exit 1
}

build() {
  local name="$1"
  shift
  if ! "$IYI" build "$@" -o "$WORK/$name.bin" "$REPO/bench/std_http3_lifecycle_exercise.iyi" >"$WORK/$name.build" 2>&1; then
    echo "$name build failed"
    cat "$WORK/$name.build"
    return 1
  fi
}

start_job() {
  local name="$1"
  shift
  JOBS+=("$name")
  ("$@") >"$WORK/$name.log" 2>&1 &
  PIDS+=("$!")
}

full() {
  local name="$1" section
  mkdir -p "$WORK/bare-$name"
  if ! (cd "$WORK/bare-$name" && guard 900 "$WORK/$name.bin" </dev/null >"$WORK/$name.bare" 2>&1); then
    cat "$WORK/$name.bare"; return 1
  fi
  grep -qF 'SKIP: no test PKI directory was given, so these sections did not run:' "$WORK/$name.bare" || return 1
  grep -qxF 'ALL CHECKS PASSED' "$WORK/$name.bare" || return 1
  echo "$name bare: skip and sentinel: PASS"
  if ! guard 900 "$WORK/$name.bin" "$WORK/pki" </dev/null >"$WORK/$name.out" 2>&1; then
    cat "$WORK/$name.out"; return 1
  fi
  for section in 'F5 client' 'F5 server reset' 'F5 server timeout' 'F6 read' 'F29 QPACK' 'F13 server control' 'F13 server encoder' 'F13 client' 'F8' 'F1 rejected after head' 'F1 rejected before head' 'F1 fallback before head' 'F1 fallback after head' 'F2 close mapping' 'F2 idle close' 'F19 client uni limit' 'F19 server uni limit' 'F30 peer field limit' 'F4 buffered' 'F4 stream_bodies' 'F4 disabled' 'F18 response timeout' 'F18 disabled' 'F32 header timeout' 'F32 handler panic' 'F33 response reset'; do
    if ! grep -qE "^${section}: .*: PASS$" "$WORK/$name.out"; then
      echo "$name: missing $section PASS"
      cat "$WORK/$name.out"
      return 1
    fi
  done
  grep -qxF 'ALL CHECKS PASSED' "$WORK/$name.out" || return 1
  cat "$WORK/$name.out"
  echo "$name lifecycle: PASS"
}

negative() {
  local name="$1" mode="$2" assertion="$3" status=0
  guard 900 "$WORK/$name.bin" "$WORK/pki" "$mode" </dev/null >"$WORK/$name.out" 2>&1 || status=$?
  if [ "$status" -eq 0 ] || ! grep -qF "ASSERTION FAILED: $assertion" "$WORK/$name.out"; then
    echo "$name: failed to detect the expected defect (status $status)"
    cat "$WORK/$name.out"
    return 1
  fi
  echo "negative control $name: ASSERTION FAILED: $assertion: PASS"
}

build plain || abort 'plain build failed'
start_job plain full plain
build release --release || abort 'release build failed'
start_job release full release

for name in notify goaway close; do
  mkdir -p "$WORK/broken-$name/std"
  python3 - "$REPO/src/std/http3.iyi" "$WORK/broken-$name/std/http3.iyi" "$name" <<'PY' || abort "could not create broken $name copy"
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
name = sys.argv[3]
if name == 'notify':
    old, new = '    @stream.notify(@bell)\n', ''
elif name == 'goaway':
    old, new = '          @exchanges.each { |_, exchange| exchange.reject_unprocessed }\n', ''
else:
    old = '      record_close\n      wake_all\n      return\n'
    new = '      record_close\n      wake_all\n      0\n'
if source.count(old) != 1:
    raise SystemExit(name + ' mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
  IYI_PATH="$WORK/broken-$name${PSEP}$IYI_PATH" build "broken-$name" || abort "broken $name build failed"
done
start_job notify negative broken-notify client-reset 'F5 client: the request blocked on QPACK did not return after the peer reset'
start_job goaway negative broken-goaway goaway-read 'F6 read: the request did not return on GOAWAY'
start_job close negative broken-close server-close 'F8: closed connection did not cancel the handler and clear in_flight and live_connections'

mkdir -p "$WORK/broken-final/std" "$WORK/broken-mapping/std"
python3 - "$REPO/src/std/http3.iyi" "$WORK/broken-final/std/http3.iyi" "$REPO/src/std/http3_frame.iyi" "$WORK/broken-mapping/std/http3_frame.iyi" <<'PY' || abort 'could not create E2 negative controls'
import sys
from pathlib import Path
adapter = Path(sys.argv[1]).read_text()
old = 'code == Http3Error::REQUEST_REJECTED && !final_seen, code == Http3Error::VERSION_FALLBACK && !final_seen'
new = 'code == Http3Error::REQUEST_REJECTED, code == Http3Error::VERSION_FALLBACK'
if adapter.count(old) != 1:
    raise SystemExit('final_seen guard mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(adapter.replace(old, new))
frame = Path(sys.argv[3]).read_text()
old = '    Http3Error.new(nil, message, true, remote, false, false, code)\n'
new = '    Http3Error.new(code, message, true, remote, false, false, code)\n'
if frame.count(old) != 1:
    raise SystemExit('transport namespace mutation site missing or ambiguous')
Path(sys.argv[4]).write_text(frame.replace(old, new))
PY
IYI_PATH="$WORK/broken-final${PSEP}$IYI_PATH" build broken-final || abort 'broken final-head build failed'
IYI_PATH="$WORK/broken-mapping${PSEP}$IYI_PATH" build broken-mapping || abort 'broken mapping build failed'
start_job final negative broken-final reset-rejected-after 'F1 after head: REQUEST_REJECTED incorrectly marked unprocessed'
start_job mapping negative broken-mapping close-mapping 'F2 mapping: transport close leaked into the application code'

for name in request-deadline settle; do
  mkdir -p "$WORK/broken-$name/std"
  python3 - "$REPO/src/std/http3.iyi" "$WORK/broken-$name/std/http3.iyi" "$name" <<'PY' || abort "could not create broken $name copy"
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
name = sys.argv[3]
if name == 'request-deadline':
    old = '    nearest = request if request && (nearest.nil? || request < nearest)\n'
else:
    old = '    defer exchange.settle(Http3Error::REQUEST_CANCELLED)\n'
if source.count(old) != 1:
    raise SystemExit(name + ' mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, ''))
PY
  IYI_PATH="$WORK/broken-$name${PSEP}$IYI_PATH" build "broken-$name" || abort "broken $name build failed"
done
start_job request-deadline negative broken-request-deadline request-buffered 'F4 buffered: no request timeout reset 0x10c'
start_job settle negative broken-settle settle-reset 'F33: response did not reset with 0x10c after the upload reset'

status=0
for pid in "${PIDS[@]}"; do wait "$pid" || status=1; done
for name in "${JOBS[@]}"; do cat "$WORK/$name.log"; done
awk -v a="$START" -v b="$(now)" 'BEGIN { printf "total wall seconds: %.1f\n", b - a }'
if [ "$status" -ne 0 ]; then
  echo 'FAILED: a lifecycle job did not pass'
  exit 1
fi
echo 'ALL CHECKS PASSED'
