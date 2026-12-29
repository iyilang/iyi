#!/usr/bin/env bash
# Exercise Alt-Svc discovery against an iyi TCP origin and HTTP/3 alternative.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
IYI="${IYI:-$REPO/bin/iyi}"
OPENSSL="${OPENSSL:-openssl}"
WORK="$(mktemp -d)"
PEER_PID=''
cleanup() {
  if [ -n "$PEER_PID" ]; then
    kill "$PEER_PID" 2>/dev/null || true
    local deadline=$((SECONDS + 5))
    while kill -0 "$PEER_PID" 2>/dev/null && [ "$SECONDS" -lt "$deadline" ]; do sleep 0.1; done
    kill -9 "$PEER_PID" 2>/dev/null || true
    wait "$PEER_PID" 2>/dev/null || true
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    REPO="$(cygpath -m "$REPO")"
    WORK="$(cygpath -m "$WORK")"
    PSEP=';'
    # run_deadline starts its command from Python, and Windows cannot start
    # bin/iyi from there: it is a shell script that only execs this binary.
    case "$IYI" in
      */bin/iyi)
        if [ -x "${IYI%/bin/iyi}/.build/iyi.exe" ]; then IYI="$(cygpath -m "${IYI%/bin/iyi}/.build/iyi.exe")"; fi
        ;;
    esac
    ;;
  *) PSEP=':' ;;
esac
export IYI_PATH="$REPO/src${PSEP}$REPO/samples/iyi"
SKIP_LINE='SKIP: no test PKI directory was given'

run_deadline() {
  local seconds="$1" label="$2"
  shift 2
  python3 - "$seconds" "$label" "$@" <<'PY'
import os
import subprocess
import sys
command = sys.argv[3:]
# Windows is handed the exact file: for `-o NAME` the compiler writes NAME.exe there.
if os.name == "nt" and not os.path.splitext(command[0])[1] and os.path.isfile(command[0] + ".exe"):
    command[0] += ".exe"
try:
    result = subprocess.run(command, timeout=int(sys.argv[1]))
except subprocess.TimeoutExpired:
    print(f"{sys.argv[2]}: deadline expired", file=sys.stderr, flush=True)
    sys.exit(124)
sys.exit(result.returncode if result.returncode >= 0 else 128 - result.returncode)
PY
}

HAS_AIOQUIC=0
if [ -z "${QUIC_PYTHON:-}" ]; then
  peer_reason='QUIC_PYTHON is unset'
elif ! command -v "$QUIC_PYTHON" >/dev/null 2>&1; then
  peer_reason="QUIC_PYTHON is unavailable: $QUIC_PYTHON"
elif ! run_deadline 10 'aioquic version' "$QUIC_PYTHON" -c 'import aioquic, pylsqpack; import aioquic.h3.connection; print(aioquic.__version__ + " pylsqpack " + pylsqpack.__version__)' >"$WORK/aioquic.version" 2>&1; then
  peer_reason="$QUIC_PYTHON cannot import aioquic HTTP/3 and pylsqpack"
else
  HAS_AIOQUIC=1
  printf 'aioquic: '
  cat "$WORK/aioquic.version"
fi
if [ "$HAS_AIOQUIC" = 0 ]; then
  if [ "${QUIC_REQUIRE_PEER:-0}" = 1 ]; then
    echo "aioquic is required: $peer_reason"
    exit 1
  fi
  echo "SKIP: aioquic Alt-Svc upgrade and Alt-Used negative control: $peer_reason"
fi

mkdir -p "$WORK/pki"
(
  cd "$WORK/pki"
  printf '[ req ]\ndistinguished_name = dn\nprompt = no\n[ dn ]\nCN = AltSvc-Root\n[ ca ]\nbasicConstraints = critical,CA:TRUE\nkeyUsage = critical,keyCertSign\n' >ca.cnf
  printf '[ req ]\ndistinguished_name = dn\nprompt = no\n[ dn ]\nCN = localhost\n' >leaf.cnf
  printf 'subjectAltName=DNS:localhost,DNS:pinned.test,IP:127.0.0.1\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\n' >leaf.ext
  run_deadline 30 'CA generation' "$OPENSSL" req -x509 -config ca.cnf -extensions ca -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout ca.key -out ca.pem -days 30 || exit 1
  run_deadline 30 'leaf key generation' "$OPENSSL" req -new -config leaf.cnf -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout leaf.key -out leaf.csr || exit 1
  run_deadline 30 'leaf signing' "$OPENSSL" x509 -req -in leaf.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out leaf.pem -days 20 -extfile leaf.ext || exit 1
  printf 'subjectAltName=DNS:wrong.example\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\n' >wrong.ext
  run_deadline 30 'wrong-host key generation' "$OPENSSL" req -new -config leaf.cnf -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout wrong.key -out wrong.csr || exit 1
  run_deadline 30 'wrong-host signing' "$OPENSSL" x509 -req -in wrong.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out wrong.pem -days 20 -extfile wrong.ext || exit 1
) >"$WORK/pki.log" 2>&1 || {
  echo 'test certificate generation failed'
  cat "$WORK/pki.log"
  exit 1
}

bare_run() {
  local binary="$1" label="$2" dir
  dir="$(mktemp -d "$WORK/bare.XXXXXX")"
  if ! (cd "$dir" && run_deadline 60 "$label bare run" "$binary" </dev/null >"$WORK/$label.bare.out" 2>&1); then
    echo "$label bare run exited non-zero"
    cat "$WORK/$label.bare.out"
    return 1
  fi
  if ! grep -qxF '== always TCP: proxy and HTTP' "$WORK/$label.bare.out" || ! grep -qF "$SKIP_LINE" "$WORK/$label.bare.out" || ! grep -qxF 'ALL CHECKS PASSED' "$WORK/$label.bare.out"; then
    echo "$label bare run missed a TCP section, the skip line or sentinel"
    cat "$WORK/$label.bare.out"
    return 1
  fi
  echo "  $label bare run: skip line and sentinel, exit 0"
}

build_and_run() {
  local name="$1"
  shift
  if ! run_deadline 180 "$name build" "$IYI" build "$@" -o "$WORK/$name" "$REPO/bench/std_alt_svc_client_exercise.iyi" >"$WORK/$name.build.log" 2>&1; then
    echo "$name build failed"
    tail -50 "$WORK/$name.build.log"
    return 1
  fi
  bare_run "$WORK/$name" "$name" || return 1
  if ! run_deadline 180 "$name full run" "$WORK/$name" "$WORK/pki" </dev/null >"$WORK/$name.out" 2>&1; then
    echo "$name full run failed"
    cat "$WORK/$name.out"
    return 1
  fi
  if grep -qF 'SKIP:' "$WORK/$name.out" || ! grep -qxF 'ALL CHECKS PASSED' "$WORK/$name.out"; then
    echo "$name full run skipped sections or missed the sentinel"
    cat "$WORK/$name.out"
    return 1
  fi
  for phrase in \
    '== always TCP: proxy and HTTP' \
    '== upgrade and origin authority' \
    '== clear' \
    '== age, percent encoding, quoted pair and expiry' \
    '== 421 removes and ignores the alternative' \
    '== always TCP: proxy, HTTP and IyiIO' \
    '== request methods and TCP options' \
    '== alternative certificate checks the origin host' \
    '== broken alternative and backoff' \
    '== post-send failures and VERSION_FALLBACK' \
    '== unprocessed request' \
    '== POST failures after response and idle close' \
    '== HTTPClient resolver and timeout over h3' \
    'a silent handshake gave up at timeout_ms and used TCP: PASS' \
    'H3_REQUEST_REJECTED after final head: stream error returned, TCP 0, fallbacks 0: PASS' \
    'H3_VERSION_FALLBACK after final head: stream error returned, TCP 0, fallbacks 0: PASS' \
    'idle POST: idle timeout, code nil, transport code 0, TCP 0, fallbacks 0: PASS'; do
    if ! grep -qxF "$phrase" "$WORK/$name.out"; then
      echo "$name missing section: $phrase"
      return 1
    fi
  done
  cat "$WORK/$name.out"
  echo "$name passed"
}

build_and_run plain || exit 1
build_and_run release --release || exit 1

echo '== negative control: ignoring the broken mark'
mkdir -p "$WORK/broken/std"
if ! python3 - "$REPO/src/std/alt_svc_client.iyi" "$WORK/broken/std/alt_svc_client.iyi" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old = '      @cache.broken(origin, choice, now)'
if source.count(old) != 1:
    raise SystemExit('broken mark mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, '      nil'))
PY
then
  echo 'could not create broken copy'
  exit 1
fi
if ! IYI_PATH="$WORK/broken${PSEP}$IYI_PATH" run_deadline 180 'broken-mark build' "$IYI" build -o "$WORK/broken-exercise" "$REPO/bench/std_alt_svc_client_exercise.iyi" >"$WORK/broken.build.log" 2>&1; then
  echo 'broken copy did not compile'
  tail -50 "$WORK/broken.build.log"
  exit 1
fi
if run_deadline 180 'broken-mark exercise' "$WORK/broken-exercise" "$WORK/pki" </dev/null >"$WORK/broken.out" 2>&1; then
  echo 'exercise accepted an ignored broken mark'
  exit 1
fi
if ! grep -qF 'broken alternative tried again' "$WORK/broken.out"; then
  echo 'broken copy failed at the wrong assertion'
  cat "$WORK/broken.out"
  exit 1
fi
echo 'ignored broken mark rejected at broken alternative tried again'

echo '== negative control: VERSION_FALLBACK after a final response'
if ! python3 - "$REPO/src/std/alt_svc_client.iyi" "$WORK/broken/std/alt_svc_client.iyi" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old = 'result.unprocessed || result.fallback'
new = 'result.unprocessed || result.code == Http3Error::VERSION_FALLBACK'
if source.count(old) != 1:
    raise SystemExit('retry flag mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
then
  echo 'could not create retry-flag broken copy'
  exit 1
fi
if ! IYI_PATH="$WORK/broken${PSEP}$IYI_PATH" run_deadline 180 'retry-flag build' "$IYI" build -o "$WORK/retry-broken" "$REPO/bench/std_alt_svc_client_exercise.iyi" >"$WORK/retry-broken.build.log" 2>&1; then
  echo 'retry-flag broken copy did not compile'
  tail -50 "$WORK/retry-broken.build.log"
  exit 1
fi
if run_deadline 180 'retry-flag exercise' "$WORK/retry-broken" "$WORK/pki" </dev/null >"$WORK/retry-broken.out" 2>&1; then
  echo 'exercise accepted a POST replay after a final response'
  exit 1
fi
if ! grep -qF 'POST replayed after VERSION_FALLBACK final head' "$WORK/retry-broken.out"; then
  echo 'retry-flag broken copy failed at the wrong assertion'
  cat "$WORK/retry-broken.out"
  exit 1
fi
echo 'POST replayed after VERSION_FALLBACK final head: rejected as expected'

# The HTTPClient's resolver and timeout_ms each stop reaching HTTP/3.
client_option_control() {
  local name="$1" old="$2" new="$3" expect="$4" module="${5:-alt_svc_client}"
  rm -rf "$WORK/option"
  mkdir -p "$WORK/option/std"
  echo "== negative control: $name"
  if ! python3 - "$REPO/src/std/$module.iyi" "$WORK/option/std/$module.iyi" "$old" "$new" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old, new = sys.argv[3], sys.argv[4]
if source.count(old) != 1:
    raise SystemExit('client option mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
  then
    echo "$name: could not create the broken copy"
    exit 1
  fi
  if ! IYI_PATH="$WORK/option${PSEP}$IYI_PATH" run_deadline 180 "$name build" "$IYI" build -o "$WORK/option-broken" "$REPO/bench/std_alt_svc_client_exercise.iyi" >"$WORK/option-broken.build.log" 2>&1; then
    echo "$name: broken copy did not compile"
    tail -50 "$WORK/option-broken.build.log"
    exit 1
  fi
  if run_deadline 180 "$name exercise" "$WORK/option-broken" "$WORK/pki" </dev/null >"$WORK/option-broken.out" 2>&1; then
    echo "$name: exercise accepted it"
    exit 1
  fi
  if ! grep -qF "$expect" "$WORK/option-broken.out"; then
    echo "$name: broken copy failed at the wrong assertion"
    cat "$WORK/option-broken.out"
    exit 1
  fi
  echo "$name: rejected at $expect"
}

client_option_control 'the resolver not passed to HTTP/3' 'resolver: @http.resolver)' 'resolver: nil)' 'the pinned resolver was not used over h3'
client_option_control 'the timeout not passed to HTTP/3' 'settings.pause_timeout_ms = limit
' 'settings.pause_timeout_ms = 0
' "a late response head: the client's timeout_ms did not end it"
client_option_control 'the handshake not bounded by the timeout' '      quic.handshake_timeout_ms = limit if limit < quic.handshake_timeout_ms
' '' 'a silent handshake took'
client_option_control 'the upload not bounded' '      opened.write_timeout_ms = limit
' '' "an upload the server does not read: the client's timeout_ms did not end it" http3
client_option_control 'the response body not bounded' '&& @request_sent && @reading && @failure.nil?' '&& @request_sent && @reading && @failure.nil? && !@message.final_seen?' "a body that stops: the client's timeout_ms did not end it" http3
client_option_control 'the stream opening not bounded' 'open_stream(true, limit > 0 ? limit : nil)' 'open_stream(true, nil)' "a server that allows no request stream: the client's timeout_ms did not end it" http3

if [ "$HAS_AIOQUIC" = 1 ]; then
  cat >"$WORK/check-peer.py" <<'PY'
import json
import sys
from pathlib import Path

client = Path(sys.argv[1]).read_text().splitlines()
server = Path(sys.argv[2]).read_text().splitlines()

def one(lines, prefix):
    values = [line[len(prefix):] for line in lines if line.startswith(prefix)]
    if len(values) != 1:
        raise SystemExit(f"aioquic log expected one {prefix.strip()} line, got {len(values)}")
    return values[0]

origin = one(client, "PEER_ORIGIN ")
expected_alt = one(client, "PEER_ALT_USED ")
fields = json.loads(one(server, "REQUEST_FIELDS "))
stats = json.loads(one(server, "SERVER_STATS "))
if fields.get("alt-used") != expected_alt:
    raise SystemExit(f"aioquic alt-used differs: expected {expected_alt!r}, got {fields.get('alt-used')!r}")
if fields.get(":authority") != origin:
    raise SystemExit(f"aioquic authority differs: expected {origin!r}, got {fields.get(':authority')!r}")
if fields.get(":method") != "GET" or fields.get(":path") != "/bytes/1000":
    raise SystemExit(f"aioquic request method or target differs: {fields!r}")
if stats["connections"] != 1 or stats["requests"] != 1:
    raise SystemExit(f"aioquic server counts differ: {stats!r}")
print("AIOQUIC_REQUEST_FIELDS " + json.dumps(fields, sort_keys=True))
print("AIOQUIC_SERVER_STATS " + json.dumps(stats, sort_keys=True))
PY

  start_aio_server() {
    local label="$1" deadline
    rm -f "$WORK/$label.stop" "$WORK/$label.server.out" "$WORK/$label.server.err"
    "$QUIC_PYTHON" "$REPO/bench/fixtures/http3_interop.py" --server --cert "$WORK/pki/leaf.pem" --key "$WORK/pki/leaf.key" --stop-file "$WORK/$label.stop" >"$WORK/$label.server.out" 2>"$WORK/$label.server.err" &
    PEER_PID=$!
    deadline=$((SECONDS + 15))
    while ! grep -qE '^PORT [0-9]+$' "$WORK/$label.server.out"; do
      if ! kill -0 "$PEER_PID" 2>/dev/null || [ "$SECONDS" -ge "$deadline" ]; then
        echo "$label: aioquic server failed to print its port before the deadline"
        cat "$WORK/$label.server.out" "$WORK/$label.server.err"
        return 1
      fi
      sleep 0.1
    done
    H3_PORT="$(awk '/^PORT / {print $2; exit}' "$WORK/$label.server.out")"
  }

  stop_aio_server() {
    local label="$1" deadline
    : >"$WORK/$label.stop"
    deadline=$((SECONDS + 15))
    while kill -0 "$PEER_PID" 2>/dev/null; do
      if [ "$SECONDS" -ge "$deadline" ]; then
        echo "$label: aioquic server did not stop before the deadline"
        cat "$WORK/$label.server.out" "$WORK/$label.server.err"
        return 1
      fi
      sleep 0.1
    done
    if ! wait "$PEER_PID"; then
      PEER_PID=''
      echo "$label: aioquic server exited with an error"
      cat "$WORK/$label.server.out" "$WORK/$label.server.err"
      return 1
    fi
    PEER_PID=''
  }

  run_aio_case() {
    local binary="$1" label="$2"
    start_aio_server "$label" || return 1
    if ! run_deadline 60 "$label aioquic request" "$binary" aioquic "$WORK/pki" "$H3_PORT" </dev/null >"$WORK/$label.client.out" 2>&1; then
      echo "$label: Alt-Svc client failed against aioquic"
      cat "$WORK/$label.client.out" "$WORK/$label.server.out" "$WORK/$label.server.err"
      stop_aio_server "$label" || true
      return 1
    fi
    stop_aio_server "$label" || return 1
    if grep -qF 'SKIP:' "$WORK/$label.client.out" || ! grep -qxF 'ALL CHECKS PASSED' "$WORK/$label.client.out"; then
      echo "$label: aioquic client skipped or missed the sentinel"
      cat "$WORK/$label.client.out"
      return 1
    fi
    cat "$WORK/$label.client.out"
  }

  for mode in plain release; do
    run_aio_case "$WORK/$mode" "$mode-peer" || exit 1
    if ! run_deadline 10 "$mode aioquic log check" python3 "$WORK/check-peer.py" "$WORK/$mode-peer.client.out" "$WORK/$mode-peer.server.out"; then
      exit 1
    fi
  done

  echo '== negative control: missing Alt-Used on aioquic request'
  mkdir -p "$WORK/no-alt/std"
  cat >"$WORK/make-no-alt.py" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old = '    sent["alt-used"] = AltSvc.used(choice.host, choice.port)'
if source.count(old) != 1:
    raise SystemExit("Alt-Used mutation site missing or ambiguous")
Path(sys.argv[2]).write_text(source.replace(old, "    nil"))
PY
  if ! run_deadline 10 'Alt-Used mutation setup' python3 "$WORK/make-no-alt.py" "$REPO/src/std/alt_svc_client.iyi" "$WORK/no-alt/std/alt_svc_client.iyi"; then
    echo 'could not create Alt-Used broken copy'
    exit 1
  fi
  if ! IYI_PATH="$WORK/no-alt${PSEP}$IYI_PATH" run_deadline 180 'Alt-Used broken build' "$IYI" build -o "$WORK/no-alt-exercise" "$REPO/bench/std_alt_svc_client_exercise.iyi" >"$WORK/no-alt.build.log" 2>&1; then
    echo 'Alt-Used broken copy did not compile'
    tail -50 "$WORK/no-alt.build.log"
    exit 1
  fi
  run_aio_case "$WORK/no-alt-exercise" no-alt-peer || exit 1
  if run_deadline 10 'broken Alt-Used log check' python3 "$WORK/check-peer.py" "$WORK/no-alt-peer.client.out" "$WORK/no-alt-peer.server.out" >"$WORK/no-alt.check" 2>&1; then
    echo 'aioquic check accepted a missing Alt-Used'
    exit 1
  fi
  if ! grep -qF 'aioquic alt-used differs' "$WORK/no-alt.check"; then
    echo 'missing Alt-Used failed at the wrong assertion'
    cat "$WORK/no-alt.check"
    exit 1
  fi
  cat "$WORK/no-alt.check"
  echo 'missing Alt-Used rejected at aioquic alt-used differs'
fi
echo 'ALL CHECKS PASSED'
