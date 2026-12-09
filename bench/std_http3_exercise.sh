#!/usr/bin/env bash
# Exercise the HTTP/3 server and client over loopback in plain and optimized
# builds. Each build also runs bare, as the selfhost std gate runs it: no
# arguments, an empty working directory, and the skip line plus the sentinel.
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
SKIP_LINE='SKIP: no test PKI directory was given'
guard() { perl -e 'alarm shift; exec @ARGV' "$@"; }

mkdir -p "$WORK/pki"
(
  cd "$WORK/pki"
  printf '[ req ]\ndistinguished_name = dn\nprompt = no\n[ dn ]\nCN = Interop-Root\n[ ca ]\nbasicConstraints = critical,CA:TRUE\nkeyUsage = critical,keyCertSign\n' >ca.cnf
  printf '[ req ]\ndistinguished_name = dn\nprompt = no\n[ dn ]\nCN = Other-Root\n[ ca ]\nbasicConstraints = critical,CA:TRUE\nkeyUsage = critical,keyCertSign\n' >other.cnf
  printf '[ req ]\ndistinguished_name = dn\nprompt = no\n[ dn ]\nCN = localhost\n' >leaf.cnf
  printf 'subjectAltName=DNS:localhost,IP:127.0.0.1\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\n' >leaf.ext
  "$OPENSSL" req -x509 -config ca.cnf -extensions ca -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout ca.key -out ca.pem -days 30
  "$OPENSSL" req -x509 -config other.cnf -extensions ca -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout other.key -out other-ca.pem -days 30
  "$OPENSSL" req -new -config leaf.cnf -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout leaf.key -out leaf.csr
  "$OPENSSL" x509 -req -in leaf.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out leaf.pem -days 20 -extfile leaf.ext
) >"$WORK/pki.log" 2>&1 || {
  echo 'test certificate generation failed'
  cat "$WORK/pki.log"
  exit 1
}

# The selfhost gate's run: no arguments, an empty working directory.
bare_run() {
  local binary="$1" label="$2" dir
  dir="$(mktemp -d "$WORK/bare.XXXXXX")"
  if ! (cd "$dir" && guard 900 "$binary" </dev/null >"$WORK/$label.bare.out" 2>&1); then
    echo "$label bare run exited non-zero"
    cat "$WORK/$label.bare.out"
    return 1
  fi
  if ! grep -qF "$SKIP_LINE" "$WORK/$label.bare.out"; then
    echo "$label bare run did not print the skip line"
    cat "$WORK/$label.bare.out"
    return 1
  fi
  if ! grep -qxF 'ALL CHECKS PASSED' "$WORK/$label.bare.out"; then
    echo "$label bare run missed the sentinel"
    cat "$WORK/$label.bare.out"
    return 1
  fi
  echo "  $label bare run: skip line and sentinel, exit 0"
  return 0
}

build_and_run() {
  local name="$1"
  shift
  if ! "$IYI" build "$@" -o "$WORK/$name" "$REPO/bench/std_http3_exercise.iyi" >"$WORK/$name.build.log" 2>&1; then
    echo "$name build failed"
    tail -50 "$WORK/$name.build.log"
    return 1
  fi
  bare_run "$WORK/$name" "$name" || return 1
  if ! guard 900 "$WORK/$name" "$WORK/pki" </dev/null >"$WORK/$name.out" 2>&1; then
    echo "$name exercise failed"
    cat "$WORK/$name.out"
    return 1
  fi
  if grep -qF 'SKIP:' "$WORK/$name.out"; then
    echo "$name full run printed the skip line: it ran the reduced set"
    cat "$WORK/$name.out"
    return 1
  fi
  if ! grep -qxF 'ALL CHECKS PASSED' "$WORK/$name.out"; then
    echo "$name full run missed the sentinel"
    cat "$WORK/$name.out"
    return 1
  fi
  for phrase in \
    '== GET exact bodies and flow control' \
    '== POST String and IyiIO' \
    '== HEAD metadata' \
    '== client API and conversions' \
    '== concurrency: 16 requests on one connection' \
    '== streamed request body: 2 MiB echo as it reads' \
    '== stream_bodies: a body past max_body is refused, and the upload stops' \
    '== stream_bodies: an answer before the body is read stops the upload' \
    '== refusals: 413, 431, VERSION_FALLBACK, INTERNAL_ERROR' \
    '== header timeout: 300 ms before REQUEST_REJECTED' \
    '== QPACK dynamic table, iyi to iyi' \
    '== untrusted chain' \
    '== graceful stop: GOAWAY, drain, NO_ERROR close' \
    '== graceful stop: drain_ms expires with a request in flight' \
    '== client abort: a request reset mid-body counts at the server' \
    '== raw frames: an unknown uni stream, and trailers past max_field_section_size' \
    '== client: response trailers past max_field_section_size' \
    '== close-wake: client closes' \
    '== close-wake: server closes' \
    '== close-wake: idle timeout' \
    '== close-wake: client request waiting on QPACK when the server closes' \
    '== GOAWAY wakes a request waiting on QPACK; a request parked across a close ends unprocessed'; do
    if ! grep -qF "$phrase" "$WORK/$name.out"; then
      echo "$name missing section: $phrase"
      return 1
    fi
  done
  check_line() {
    if ! grep -qE "$1" "$WORK/$name.out"; then
      echo "$name output lacks $2: $1"
      cat "$WORK/$name.out"
      return 1
    fi
    return 0
  }
  check_line '^16 MiB exact under max_data [0-9]+ and max_stream_data [0-9]+, both below 16 MiB$' '16 MiB exact under windows below 16 MiB' || return 1
  check_line '^concurrent answers equal to 16: 16 of 16$' 'sixteen concurrent answers' || return 1
  check_line '^server connections: 1, peak in flight: 16$' 'one connection and a peak of 16' || return 1
  check_line '^streamed echo: 2097152 bytes' 'the streamed 2 MiB echo' || return 1
  check_line '^2 MiB POST past max_body 1 MiB: status 413$' 'the 413 for the 2 MiB POST' || return 1
  check_line '^70,000-byte header: status 431$' 'the 431 for the 70,000-byte header' || return 1
  check_line '^requests answered 200: 40 of 40$' 'forty QPACK requests answered 200' || return 1
  check_line '^client qpack_inserts: [1-9][0-9]*, ' 'a client dynamic-table insert' || return 1
  check_line '^server qpack_inserts: [1-9][0-9]*, ' 'a server dynamic-table insert' || return 1
  check_line '^header timeout: reset REQUEST_REJECTED true, after [0-9.]+ ms$' 'the REQUEST_REJECTED reset of the silent stream' || return 1
  check_line '^/upgrade: Http3Error H3_VERSION_FALLBACK$' '/upgrade ending as VERSION_FALLBACK' || return 1
  check_line '^/panic: Http3Error H3_INTERNAL_ERROR$' '/panic ending as INTERNAL_ERROR' || return 1
  check_line '^request after the panic: status 200$' 'the next request on the same connection after the panic' || return 1
  check_line '^untrusted chain: QuicError code 298$' 'the untrusted chain as QuicError 0x100 plus alert 42' || return 1
  check_line '^alternative authority on the wire: origin.example:44444 ' 'the alternative authority on the wire' || return 1
  check_line '^graceful stop: GOAWAY id 4, trickle 262144 bytes byte-exact, refused request made no stream, close 0x100 seen$' 'the graceful stop' || return 1
  check_line '^client abort: server resets_received 0x10c: [1-9][0-9]*$' 'the client abort counted at the server' || return 1
  check_line '^unknown uni stream type 0x21: stop_code 0x103 seen$' 'the unknown uni stream abandoned with 0x103' || return 1
  check_line '^trailers past max_field_section_size: 1 response head, 1000 body bytes$' 'one response for trailers past the field-section limit' || return 1
  check_line '^close-wake \(client closes, raw\): PASS$' 'the client-closes close-wake on the raw connection' || return 1
  check_line '^close-wake \(client closes, adapter\): PASS$' 'the client-closes close-wake on the adapter connection' || return 1
  check_line '^close-wake \(server closes, raw\): PASS$' 'the server-closes close-wake on the raw connection' || return 1
  check_line '^close-wake \(server closes, adapter\): PASS$' 'the server-closes close-wake on the adapter connection' || return 1
  check_line '^close-wake \(idle timeout, raw\): PASS$' 'the idle close-wake on the raw connection' || return 1
  check_line '^close-wake \(idle timeout, adapter\): PASS$' 'the idle close-wake on the adapter connection' || return 1
  check_line '^close-wake \(server closes, client QPACK wait\): Http3Error .+ ms after the server closed: PASS$' 'the client request waiting on QPACK woken by the server close' || return 1
  check_line '^GOAWAY wakes a request waiting on QPACK: Http3Error H3_REQUEST_REJECTED unprocessed, [0-9]+ ms after the GOAWAY and [0-9]+ ms before the server closed: PASS$' 'the GOAWAY wake of a request waiting on QPACK' || return 1
  check_line '^unprocessed request parked across the close: Http3Error H3_REQUEST_REJECTED unprocessed, [0-9]+ ms after the server closed: PASS$' 'the unprocessed request parked across the close' || return 1
  check_line '^stream_bodies past max_body: handler read HTTPError 413 with body past 1048576 bytes after [0-9]+ bytes; client status 413 in [0-9]+ ms; next GET 200; upload stopped with stop code 0x100 after [0-9]+ of 2097152 bytes: PASS$' 'the body past max_body refused and the upload stopped' || return 1
  check_line '^stream_bodies answer before the body: handler answered without reading; client status 200 in [0-9]+ ms with no upload error; next GET 200; upload stopped with stop code 0x100 after [0-9]+ of 2097152 bytes: PASS$' 'the answer before the body was read and the upload stopped' || return 1
  check_line '^graceful drain: drain_ms 200 with a request in flight: stop returned after [0-9]+ ms; the in-flight call ended after [0-9]+ ms with connection code 0x100; handler cancelled after [0-9]+ of 2000 ms; in_flight 0, live connections 0; close 0x100: PASS$' 'the drain stop with a request in flight' || return 1
  check_line '^client trailers past max_field_section_size 1024: response 200 with 1000 body bytes exact, trailers dropped, next GET 200 on the same connection: PASS$' 'the client trailers past the limit' || return 1
  cat "$WORK/$name.out"
  echo "$name passed"
  return 0
}

build_and_run plain || exit 1
build_and_run release --release || exit 1

echo '== negative control: DATA frame header'
mkdir -p "$WORK/broken/std"
python3 - "$REPO/src/std/http3.iyi" "$WORK/broken/std/http3.iyi" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old = 'header = @stream.write(Http3Frames.header(Http3Frames::DATA, count.to_u64))'
new = 'header = nil.as(Nil | QuicError | Cancelled)'
if source.count(old) != 1:
    raise SystemExit('DATA header mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
if [ "$?" -ne 0 ]; then
  echo 'could not create broken copy'
  exit 1
fi
if ! IYI_PATH="$WORK/broken${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/broken-exercise" "$REPO/bench/std_http3_exercise.iyi" >"$WORK/broken.build.log" 2>&1; then
  echo 'broken copy did not compile'
  tail -50 "$WORK/broken.build.log"
  exit 1
fi
if "$WORK/broken-exercise" "$WORK/pki" </dev/null >"$WORK/broken.out" 2>&1; then
  echo 'exercise accepted a missing DATA header'
  exit 1
fi
if ! grep -qF 'stream answer not byte-exact' "$WORK/broken.out"; then
  echo 'broken copy failed at the wrong assertion'
  cat "$WORK/broken.out"
  exit 1
fi
echo 'missing DATA header rejected at stream answer not byte-exact'

echo '== negative control: request body buffered instead of streamed'
mkdir -p "$WORK/broken-stream/std"
python3 - "$REPO/src/std/http3.iyi" "$WORK/broken-stream/std/http3.iyi" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old = 'if @settings.stream_bodies\n      request = Request.new('
new = 'if false\n      request = Request.new('
if source.count(old) != 1:
    raise SystemExit('stream_bodies mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
if [ "$?" -ne 0 ]; then
  echo 'could not create broken streaming copy'
  exit 1
fi
if ! IYI_PATH="$WORK/broken-stream${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/broken-stream-exercise" "$REPO/bench/std_http3_exercise.iyi" >"$WORK/broken-stream.build.log" 2>&1; then
  echo 'broken streaming copy did not compile'
  tail -50 "$WORK/broken-stream.build.log"
  exit 1
fi
if "$WORK/broken-stream-exercise" "$WORK/pki" </dev/null >"$WORK/broken-stream.out" 2>&1; then
  echo 'exercise accepted a buffered request body'
  exit 1
fi
if ! grep -qF 'streamed echo did not complete' "$WORK/broken-stream.out"; then
  echo 'broken streaming copy failed at the wrong assertion'
  cat "$WORK/broken-stream.out"
  exit 1
fi
echo 'buffered request body rejected at streamed echo did not complete'
echo '== negative control: a request sent after GOAWAY'
mkdir -p "$WORK/broken-goaway/std"
python3 - "$REPO/src/std/http3.iyi" "$WORK/broken-goaway/std/http3.iyi" "$REPO/src/std/http3_session.iyi" "$WORK/broken-goaway/std/http3_session.iyi" <<'PY'
import sys
from pathlib import Path
adapter = Path(sys.argv[1]).read_text()
session = Path(sys.argv[3]).read_text()
old_adapter = '    unless @connection.session.may_request?\n      return Http3Error.new(Http3Error::REQUEST_REJECTED, "the connection is going away", false, false, true)\n    end\n'
old_session = '    unless may_request?\n      return Http3Error.new(Http3Error::REQUEST_REJECTED, "connection is going away", false, false, true)\n    end\n'
if adapter.count(old_adapter) != 1 or session.count(old_session) != 1:
    raise SystemExit('may_request? mutation sites missing or ambiguous')
Path(sys.argv[2]).write_text(adapter.replace(old_adapter, ''))
Path(sys.argv[4]).write_text(session.replace(old_session, ''))
PY
if [ "$?" -ne 0 ]; then
  echo 'could not create broken GOAWAY copy'
  exit 1
fi
if ! IYI_PATH="$WORK/broken-goaway${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/broken-goaway-exercise" "$REPO/bench/std_http3_exercise.iyi" >"$WORK/broken-goaway.build.log" 2>&1; then
  echo 'broken GOAWAY copy did not compile'
  tail -50 "$WORK/broken-goaway.build.log"
  exit 1
fi
if "$WORK/broken-goaway-exercise" "$WORK/pki" </dev/null >"$WORK/broken-goaway.out" 2>&1; then
  echo 'exercise accepted a request after GOAWAY'
  exit 1
fi
if ! grep -qF 'ASSERTION FAILED: graceful stop: a request after GOAWAY reached the server' "$WORK/broken-goaway.out"; then
  echo 'broken GOAWAY copy failed at the wrong assertion'
  cat "$WORK/broken-goaway.out"
  exit 1
fi
echo 'request after GOAWAY refused at graceful stop: graceful stop: a request after GOAWAY reached the server'
echo '== negative control: the adapter skips the exchange bells when the dispatcher ends'
mkdir -p "$WORK/broken-close/std"
python3 - "$REPO/src/std/http3.iyi" "$WORK/broken-close/std/http3.iyi" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old = '      record_close\n      wake_all\n'
new = '      record_close\n      @control_bell.ring_all\n      @encoder_bell.ring_all\n      @decoder_bell.ring_all\n      @watchdog_bell.ring_all\n'
if source.count(old) != 2:
    raise SystemExit('dispatcher-end wake mutation sites missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
if [ "$?" -ne 0 ]; then
  echo 'could not create broken close-wake copy'
  exit 1
fi
if ! IYI_PATH="$WORK/broken-close${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/broken-close-exercise" "$REPO/bench/std_http3_exercise.iyi" >"$WORK/broken-close.build.log" 2>&1; then
  echo 'broken close-wake copy did not compile'
  tail -50 "$WORK/broken-close.build.log"
  exit 1
fi
guard 600 "$WORK/broken-close-exercise" "$WORK/pki" </dev/null >"$WORK/broken-close.out" 2>&1
broken_status=$?
if [ "$broken_status" -eq 0 ]; then
  echo 'exercise accepted a park that never woke on close'
  exit 1
fi
if ! grep -qF 'ASSERTION FAILED: close-wake (server closes, client QPACK wait): the parked call did not return within' "$WORK/broken-close.out"; then
  echo "broken close-wake copy failed at the wrong assertion (status $broken_status)"
  cat "$WORK/broken-close.out"
  exit 1
fi
echo 'exchange bells not rung at dispatcher end: close-wake (server closes, client QPACK wait): the parked call did not return within'
echo '== negative control: open without the GOAWAY branch'
mkdir -p "$WORK/broken-open/std"
python3 - "$REPO/src/std/http3.iyi" "$WORK/broken-open/std/http3.iyi" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old = '      unless @connection.session.goaway_received.nil?\n        return Http3Error.new(Http3Error::REQUEST_REJECTED, "request was not processed before GOAWAY", false, true, true)\n      end\n'
if source.count(old) != 1:
    raise SystemExit('open GOAWAY mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, ''))
PY
if [ "$?" -ne 0 ]; then
  echo 'could not create broken open copy'
  exit 1
fi
if ! IYI_PATH="$WORK/broken-open${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/broken-open-exercise" "$REPO/bench/std_http3_exercise.iyi" >"$WORK/broken-open.build.log" 2>&1; then
  echo 'broken open copy did not compile'
  tail -50 "$WORK/broken-open.build.log"
  exit 1
fi
guard 600 "$WORK/broken-open-exercise" "$WORK/pki" </dev/null >"$WORK/broken-open.out" 2>&1
broken_status=$?
if [ "$broken_status" -eq 0 ]; then
  echo 'exercise accepted a parked request that did not end unprocessed'
  exit 1
fi
if ! grep -qF 'ASSERTION FAILED: unprocessed across close: the parked request did not end REQUEST_REJECTED unprocessed' "$WORK/broken-open.out"; then
  echo "broken open copy failed at the wrong assertion (status $broken_status)"
  cat "$WORK/broken-open.out"
  exit 1
fi
echo 'open without the GOAWAY branch rejected at unprocessed across close: the parked request did not end REQUEST_REJECTED unprocessed'
echo 'ALL CHECKS PASSED'
