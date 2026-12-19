#!/usr/bin/env bash
# Exercise the HTTP/3 server against an independently implemented curl.
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd)"
IYI="${IYI:-$REPO/bin/iyi}"
OPENSSL="${OPENSSL:-openssl}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/http3-peers.XXXXXX")"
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
    print(f'{sys.argv[2]}: deadline expired', file=sys.stderr, flush=True)
    sys.exit(124)
sys.exit(result.returncode if result.returncode >= 0 else 128 - result.returncode)
PY
}

skip_or_fail() {
  local peer="$1" sections="$2" reason="$3"
  if [ "${QUIC_REQUIRE_PEER:-0}" = 1 ]; then
    echo "$peer is required: $reason"
    exit 1
  fi
  echo "SKIP: $sections: $reason"
}

HAS_CURL=0
if [ -n "${H3_PEERS_ONLY:-}" ]; then
  case "$H3_PEERS_ONLY" in S[1-9]) ;; *) echo "invalid H3_PEERS_ONLY: $H3_PEERS_ONLY"; exit 1 ;; esac
  echo "SKIP: C1 through C7 and N1: H3_PEERS_ONLY=$H3_PEERS_ONLY"
elif [ -z "${H3_CURL:-}" ]; then
  skip_or_fail curl 'C1 through C7 and N1' 'H3_CURL is unset'
elif ! command -v "$H3_CURL" >/dev/null 2>&1; then
  skip_or_fail curl 'C1 through C7 and N1' "H3_CURL is unavailable: $H3_CURL"
elif ! run_deadline 10 'curl version' "$H3_CURL" --version >"$WORK/curl.version" 2>&1; then
  skip_or_fail curl 'C1 through C7 and N1' "H3_CURL cannot run: $H3_CURL"
elif ! grep -qE '^Features:.*(^|[[:space:]])HTTP3([[:space:]]|$)' "$WORK/curl.version"; then
  skip_or_fail curl 'C1 through C7 and N1' 'H3_CURL has no HTTP3 support'
else
  HAS_CURL=1
  printf 'curl: '
  head -1 "$WORK/curl.version"
fi

HAS_AIOQUIC=0
if [ -z "${QUIC_PYTHON:-}" ]; then
  skip_or_fail aioquic 'A1 through A10 including A5L, R1 through R7, S1 through S9 and N2 through N4' 'QUIC_PYTHON is unset'
elif ! command -v "$QUIC_PYTHON" >/dev/null 2>&1; then
  skip_or_fail aioquic 'A1 through A10 including A5L, R1 through R7, S1 through S9 and N2 through N4' "QUIC_PYTHON is unavailable: $QUIC_PYTHON"
elif ! run_deadline 10 'aioquic version' "$QUIC_PYTHON" -c 'import aioquic, pylsqpack; import aioquic.h3.connection; print(aioquic.__version__ + " pylsqpack " + pylsqpack.__version__)' >"$WORK/aioquic.version" 2>&1; then
  skip_or_fail aioquic 'A1 through A10 including A5L, R1 through R7, S1 through S9 and N2 through N4' "$QUIC_PYTHON cannot import aioquic HTTP/3 and pylsqpack"
else
  HAS_AIOQUIC=1
  printf 'aioquic: '
  cat "$WORK/aioquic.version"
fi
if [ "$HAS_CURL" = 0 ] && [ "$HAS_AIOQUIC" = 0 ]; then
  echo 'ALL CHECKS PASSED'
  exit 0
fi

mkdir -p "$WORK/pki"
(
  cd "$WORK/pki"
  printf '[ req ]\ndistinguished_name = dn\nprompt = no\n[ dn ]\nCN = Interop-Root\n[ ca ]\nbasicConstraints = critical,CA:TRUE\nkeyUsage = critical,keyCertSign\n' >ca.cnf
  printf '[ req ]\ndistinguished_name = dn\nprompt = no\n[ dn ]\nCN = localhost\n' >leaf.cnf
  printf 'subjectAltName=DNS:localhost,IP:127.0.0.1\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\n' >leaf.ext
  run_deadline 30 'CA generation' "$OPENSSL" req -x509 -config ca.cnf -extensions ca -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout ca.key -out ca.pem -days 30
  run_deadline 30 'wrong CA generation' "$OPENSSL" req -x509 -config ca.cnf -extensions ca -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout other-ca.key -out other-ca.pem -days 30
  run_deadline 30 'leaf key generation' "$OPENSSL" req -new -config leaf.cnf -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout leaf.key -out leaf.csr
  run_deadline 30 'leaf signing' "$OPENSSL" x509 -req -in leaf.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out leaf.pem -days 20 -extfile leaf.ext
) >"$WORK/pki.log" 2>&1 || {
  echo 'test certificate generation failed'
  cat "$WORK/pki.log"
  exit 1
}

python3 - "$WORK" <<'PY'
from pathlib import Path
import sys
root = Path(sys.argv[1])
block = bytes((i * 31 + 7) & 255 for i in range(256))
for size in (1000, 1048576, 16777216):
    with (root / f'pattern-{size}').open('wb') as out:
        for _ in range(size // len(block)):
            out.write(block)
        out.write(block[:size % len(block)])
(root / 'large-header').write_text('x-big: ' + 'h' * 70000 + '\n')
PY

start_peer() {
  local binary="$1" label="$2" deadline
  rm -f "$WORK/stop" "$WORK/server.out" "$WORK/server.err"
  "$binary" server "$WORK/pki" "$WORK/stop" >"$WORK/server.out" 2>"$WORK/server.err" &
  PEER_PID=$!
  deadline=$((SECONDS + 15))
  while :; do
    if grep -q '^PORT [0-9][0-9]*$' "$WORK/server.out" && grep -q '^TCP [0-9][0-9]*$' "$WORK/server.out"; then break; fi
    if ! kill -0 "$PEER_PID" 2>/dev/null; then
      echo "$label: server exited before printing ports"
      cat "$WORK/server.out" "$WORK/server.err"
      return 1
    fi
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "$label: server did not print ports within 15 seconds"
      cat "$WORK/server.out" "$WORK/server.err"
      return 1
    fi
    sleep 0.1
  done
  H3_PORT="$(awk '/^PORT / {print $2; exit}' "$WORK/server.out")"
  TCP_PORT="$(awk '/^TCP / {print $2; exit}' "$WORK/server.out")"
}

stop_peer() {
  local label="$1" deadline
  : >"$WORK/stop"
  deadline=$((SECONDS + 15))
  while kill -0 "$PEER_PID" 2>/dev/null; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "$label: server did not stop within 15 seconds"
      cat "$WORK/server.out" "$WORK/server.err"
      return 1
    fi
    sleep 0.1
  done
  if ! wait "$PEER_PID"; then
    PEER_PID=''
    echo "$label: server exited with an error"
    cat "$WORK/server.out" "$WORK/server.err"
    return 1
  fi
  PEER_PID=''
  if ! python3 - "$WORK/server.out" <<'PY'
import json
from pathlib import Path
import sys
lines = Path(sys.argv[1]).read_text().splitlines()
stats = [line[6:] for line in lines if line.startswith('STATS ')]
if len(stats) != 1 or not isinstance(json.loads(stats[0]), dict):
    raise SystemExit('server did not print one STATS JSON object')
print('STATS ' + stats[0])
PY
  then
    echo "$label: invalid server stats"
    cat "$WORK/server.out" "$WORK/server.err"
    return 1
  fi
}

start_aio_server() {
  local label="$1" deadline
  rm -f "$WORK/stop" "$WORK/server.out" "$WORK/server.err"
  "$QUIC_PYTHON" "$REPO/bench/fixtures/http3_interop.py" --server --cert "$WORK/pki/leaf.pem" --key "$WORK/pki/leaf.key" --stop-file "$WORK/stop" >"$WORK/server.out" 2>"$WORK/server.err" &
  PEER_PID=$!
  deadline=$((SECONDS + 15))
  while ! grep -q '^PORT [0-9][0-9]*$' "$WORK/server.out"; do
    if ! kill -0 "$PEER_PID" 2>/dev/null || [ "$SECONDS" -ge "$deadline" ]; then
      echo "$label: aioquic server failed to print its port"
      cat "$WORK/server.out" "$WORK/server.err"
      return 1
    fi
    sleep 0.1
  done
  H3_PORT="$(awk '/^PORT / {print $2; exit}' "$WORK/server.out")"
}

stop_aio_server() {
  local label="$1" expected_after="$2" expected_goaway="${3:-1}" deadline
  : >"$WORK/stop"
  deadline=$((SECONDS + 15))
  while kill -0 "$PEER_PID" 2>/dev/null; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "$label: aioquic server did not stop within 15 seconds"
      cat "$WORK/server.out" "$WORK/server.err"
      return 1
    fi
    sleep 0.1
  done
  if ! wait "$PEER_PID"; then
    PEER_PID=''
    echo "$label: aioquic server failed"
    cat "$WORK/server.out" "$WORK/server.err"
    return 1
  fi
  PEER_PID=''
  python3 - "$WORK/server.out" "$expected_after" "$expected_goaway" <<'PY'
import json
from pathlib import Path
import sys
lines = [line[13:] for line in Path(sys.argv[1]).read_text().splitlines() if line.startswith("SERVER_STATS ")]
if len(lines) != 1:
    raise SystemExit("missing or duplicated SERVER_STATS")
stats = json.loads(lines[0])
print("SERVER_STATS " + json.dumps(stats, sort_keys=True))
if stats["goaway_sent"] != int(sys.argv[3]) or stats["after_goaway_streams"] != int(sys.argv[2]):
    raise SystemExit("S8: aioquic GOAWAY or post-GOAWAY stream count differs")
PY
}

hash_of() { shasum -a 256 "$1" | awk '{print $1}'; }

curl_h3() {
  local case_id="$1" max_time="$2"
  shift 2
  if ! "$H3_CURL" --noproxy '*' --http3-only --cacert "$WORK/pki/ca.pem" --resolve "localhost:$H3_PORT:127.0.0.1" --connect-timeout 10 --max-time "$max_time" --silent --show-error "$@" 2>"$WORK/curl.err"; then
    printf '\n%s: curl did not complete\n' "$case_id"
    cat "$WORK/curl.err"
    return 1
  fi
}

case_c1() {
  local limit="$1" info actual expected
  info="$(curl_h3 C1 "$limit" -o "$WORK/c1.body" -w '%{http_version} %{http_code} %{size_download}' "https://localhost:$H3_PORT/bytes/1000")" || { echo "$info"; return 1; }
  actual="$(hash_of "$WORK/c1.body")"
  expected="$(hash_of "$WORK/pattern-1000")"
  [ "$info" = '3 200 1000' ] && [ "$actual" = "$expected" ] || { echo "C1: unexpected answer $info sha256=$actual expected=$expected"; return 1; }
  echo "C1: $info sha256=$actual"
}

run_curl_cases() {
  local label="$1" info actual expected i
  start_peer "$2" "$label" || return 1
  case_c1 30 || return 1

  info="$(curl_h3 C2 120 -X POST --data-binary "@$WORK/pattern-1048576" -o "$WORK/c2.body" -w '%{http_version} %{http_code} %{size_download}' "https://localhost:$H3_PORT/echo")" || { echo "$info"; return 1; }
  actual="$(hash_of "$WORK/c2.body")"; expected="$(hash_of "$WORK/pattern-1048576")"
  [ "$info" = '3 200 1048576' ] && [ "$actual" = "$expected" ] || { echo "C2: unexpected answer $info sha256=$actual expected=$expected"; return 1; }
  echo "C2: $info sha256=$actual"

  info="$(curl_h3 C3 120 -o "$WORK/c3.body" -w '%{http_version} %{http_code} %{size_download}' "https://localhost:$H3_PORT/bytes/16777216")" || { echo "$info"; return 1; }
  actual="$(hash_of "$WORK/c3.body")"; expected="$(hash_of "$WORK/pattern-16777216")"
  [ "$info" = '3 200 16777216' ] && [ "$actual" = "$expected" ] || { echo "C3: unexpected answer $info sha256=$actual expected=$expected"; return 1; }
  echo "C3: $info sha256=$actual"

  local args=()
  for i in 1 2 3 4 5 6 7 8; do args+=( -o "$WORK/c4.$i" "https://localhost:$H3_PORT/barrier/8" ); done
  if ! curl_h3 C4 30 -Z --parallel-max 8 -w '%{http_version} %{http_code} %{size_download}\n' "${args[@]}" >"$WORK/c4.info"; then cat "$WORK/c4.info"; return 1; fi
  [ "$(grep -c '^3 200 1$' "$WORK/c4.info" || true)" = 8 ] && [ "$(wc -l <"$WORK/c4.info" | tr -d ' ')" = 8 ] || { echo 'C4: unexpected versions, statuses or sizes'; cat "$WORK/c4.info"; return 1; }
  for i in 1 2 3 4 5 6 7 8; do [ "$(cat "$WORK/c4.$i")" = 8 ] && [ "$(wc -c <"$WORK/c4.$i" | tr -d ' ')" = 1 ] || { echo "C4: answer $i differs"; return 1; }; done
  echo 'C4: 8 answers, each 3 200 1, body=8'

  info="$(curl_h3 C5 30 -H "@$WORK/large-header" -o "$WORK/c5.body" -w '%{http_version} %{http_code} %{size_download}' "https://localhost:$H3_PORT/bytes/1000")" || { echo "$info"; return 1; }
  case "$info" in '3 431 '*) ;; *) echo "C5: unexpected answer $info"; return 1 ;; esac
  echo "C5: $info"

  info="$(curl_h3 C6 30 -I -o "$WORK/c6.head" -w '%{http_version} %{http_code} %{size_download}' "https://localhost:$H3_PORT/bytes/70000")" || { echo "$info"; return 1; }
  [ "$info" = '3 200 0' ] || { echo "C6: unexpected answer $info"; return 1; }
  python3 - "$WORK/c6.head" <<'PY' || return 1
from pathlib import Path
import sys
headers, separator, body = Path(sys.argv[1]).read_bytes().partition(b'\r\n\r\n')
if not separator or body or b'content-length: 70000' not in headers.lower().split(b'\r\n'):
    raise SystemExit('C6: content-length missing or body present')
PY
  echo "C6: $info content-length=70000 body=0"

  for i in 1 2; do
    if ! "$H3_CURL" --noproxy '*' --cacert "$WORK/pki/ca.pem" --resolve "localhost:$TCP_PORT:127.0.0.1" --resolve "localhost:$H3_PORT:127.0.0.1" --connect-timeout 10 --max-time 30 --silent --show-error --alt-svc "$WORK/alt-svc" -o "$WORK/c7.$i" -w '%{http_version} %{http_code} %{size_download}' "https://localhost:$TCP_PORT/bytes/1000" >"$WORK/c7.$i.info" 2>"$WORK/curl.err"; then
      echo "C7.$i: curl did not complete"; cat "$WORK/curl.err"; return 1
    fi
    actual="$(hash_of "$WORK/c7.$i")"; expected="$(hash_of "$WORK/pattern-1000")"
    [ "$actual" = "$expected" ] || { echo "C7.$i: body differs sha256=$actual expected=$expected"; return 1; }
  done
  info="$(cat "$WORK/c7.1.info")"
  case "$info" in '1.1 200 1000'|'2 200 1000') ;; *) echo "C7.1: unexpected answer $info"; return 1 ;; esac
  [ "$(cat "$WORK/c7.2.info")" = '3 200 1000' ] || { echo "C7.2: unexpected answer $(cat "$WORK/c7.2.info")"; return 1; }
  awk -v tp="$TCP_PORT" -v hp="$H3_PORT" '$1 ~ /^h[12]$/ && $2 == "localhost" && $3 == tp && $4 == "h3" && $5 == "localhost" && $6 == hp { found=1 } END { exit !found }' "$WORK/alt-svc" || { echo 'C7: cache did not name the h3 localhost alternative'; cat "$WORK/alt-svc"; return 1; }
  echo "C7: first=$info second=$(cat "$WORK/c7.2.info") cache=localhost:$H3_PORT sha256=$actual"
  stop_peer "$label"
}

build_peer() {
  local label="$1"
  shift
  if ! run_deadline 180 "$label build" "$IYI" build "$@" -o "$WORK/$label" "$REPO/bench/fixtures/http3_peer.iyi" >"$WORK/$label.build.log" 2>&1; then
    echo "$label build failed"
    tail -50 "$WORK/$label.build.log"
    return 1
  fi
}

run_aio_cases() {
  local label="$1" binary="$2" failed=0
  echo "== $label aioquic"
  start_peer "$binary" "$label aioquic" || return 1
  run_deadline 360 "$label aioquic cases" "$QUIC_PYTHON" "$REPO/bench/fixtures/http3_interop.py" --port "$H3_PORT" --ca "$WORK/pki/ca.pem" --cases A1,A2,A3,A4,A5,A5L,A6,A7,A8,A9,R1,R2,R3,R4,R5,R6,R7 || failed=1
  stop_peer "$label aioquic" || return 1
  start_peer "$binary" "$label A10" || return 1
  run_deadline 150 "$label A10" "$QUIC_PYTHON" "$REPO/bench/fixtures/http3_interop.py" --port "$H3_PORT" --ca "$WORK/pki/ca.pem" --cases A10 || failed=1
  stop_peer "$label A10" || return 1
  if ! python3 - "$WORK/server.out" <<'PY'
import json
from pathlib import Path
import sys
line = next(line for line in Path(sys.argv[1]).read_text().splitlines() if line.startswith("STATS "))
count = json.loads(line[6:])["qpack_dynamic_sections"]
print(f"A10: server qpack_dynamic_sections={count}")
if count <= 0:
    raise SystemExit("A10: server saw no dynamic QPACK sections")
PY
  then
    failed=1
  fi
  return "$failed"
}

run_iyi_client_cases() {
  local label="$1" binary="$2" failed=0 cases='S1,S2,S3,S4,S5,S6,S7,S8,S9' deadline=360
  local expected_goaway=1
  if [ -n "${H3_PEERS_ONLY:-}" ]; then
    cases="$H3_PEERS_ONLY"
    deadline=30
    [ "$cases" = S8 ] || expected_goaway=0
  fi
  echo "== $label iyi client against aioquic: $cases"
  start_aio_server "$label iyi client" || return 1
  run_deadline "$deadline" "$label iyi client cases" "$binary" client "$WORK/pki" "$H3_PORT" "$cases" || failed=1
  stop_aio_server "$label iyi client" 0 "$expected_goaway" || failed=1
  return "$failed"
}

if [ -n "${H3_PEERS_ONLY:-}" ]; then
  if [ "$HAS_AIOQUIC" != 1 ]; then
    echo "SKIP: $H3_PEERS_ONLY requires aioquic"
    exit 0
  fi
  echo "SKIP: all cases except $H3_PEERS_ONLY"
  build_peer plain
  run_iyi_client_cases plain "$WORK/plain"
  echo 'ALL CHECKS PASSED'
  exit 0
fi

failed=0
build_peer plain
if [ "$HAS_CURL" = 1 ]; then run_curl_cases plain "$WORK/plain" || failed=1; fi
if [ "$HAS_AIOQUIC" = 1 ]; then
  run_aio_cases plain "$WORK/plain" || failed=1
  run_iyi_client_cases plain "$WORK/plain" || failed=1
fi
build_peer release --release
if [ "$HAS_CURL" = 1 ]; then run_curl_cases release "$WORK/release" || failed=1; fi
if [ "$HAS_AIOQUIC" = 1 ]; then
  run_aio_cases release "$WORK/release" || failed=1
  run_iyi_client_cases release "$WORK/release" || failed=1
fi

if [ "$HAS_CURL" = 1 ]; then
  echo '== N1: response FIN suppressed'
  mkdir -p "$WORK/broken/std"
  python3 - "$REPO/src/std/http3.iyi" "$WORK/broken/std/http3.iyi" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
old = '    exchange.finish\n    nil\n  end\n\n  private def spawn_user'
new = '    nil\n    nil\n  end\n\n  private def spawn_user'
if source.count(old) != 1:
    raise SystemExit('N1: response FIN mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
  IYI_PATH="$WORK/broken${PSEP}$IYI_PATH" build_peer broken-peer
  start_peer "$WORK/broken-peer" N1
  if case_c1 10 >"$WORK/n1.out" 2>&1; then
    echo 'N1: C1 accepted an answer with no FIN'
    failed=1
  elif ! grep -q '^C1: curl did not complete$' "$WORK/n1.out"; then
    echo 'N1: C1 failed at the wrong assertion'
    cat "$WORK/n1.out"
    failed=1
  else
    cat "$WORK/n1.out"
    echo 'N1: missing FIN rejected at C1: curl did not complete'
  fi
  stop_peer N1
fi

if [ "$HAS_AIOQUIC" = 1 ]; then
  echo '== N2: peer encoder stream ignored'
  mkdir -p "$WORK/broken-encoder/std"
  python3 - "$REPO/src/std/http3_session.iyi" "$WORK/broken-encoder/std/http3_session.iyi" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
old = '      ready = @decoder.feed_encoder_stream(data)'
new = '      ready = @decoder.feed_encoder_stream(Bytes.new(0))'
if source.count(old) != 1:
    raise SystemExit('N2: encoder stream mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
  IYI_PATH="$WORK/broken-encoder${PSEP}$IYI_PATH" build_peer broken-encoder-peer
  start_peer "$WORK/broken-encoder-peer" N2
  if run_deadline 40 N2 "$QUIC_PYTHON" "$REPO/bench/fixtures/http3_interop.py" --port "$H3_PORT" --ca "$WORK/pki/ca.pem" --cases A10 >"$WORK/n2.out" 2>&1; then
    echo 'N2: A10 accepted an ignored encoder stream'
    failed=1
  elif ! grep -qxF 'A10: no response within 10 s' "$WORK/n2.out"; then
    echo 'N2: A10 failed at the wrong assertion'
    cat "$WORK/n2.out"
    failed=1
  else
    cat "$WORK/n2.out"
    echo 'N2: ignored encoder stream rejected at A10: no response within 10 s'
  fi
  stop_peer N2

  echo '== N3: content-length check suppressed'
  mkdir -p "$WORK/broken-length/std"
  python3 - "$REPO/src/std/http3_session.iyi" "$WORK/broken-length/std/http3_session.iyi" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
old = '      if expected && !@suppress_body_check && @received != expected'
new = '      if false'
if source.count(old) != 1:
    raise SystemExit('N3: content-length mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
  IYI_PATH="$WORK/broken-length${PSEP}$IYI_PATH" build_peer broken-length-peer
  start_peer "$WORK/broken-length-peer" N3
  if run_deadline 40 N3 "$QUIC_PYTHON" "$REPO/bench/fixtures/http3_interop.py" --port "$H3_PORT" --ca "$WORK/pki/ca.pem" --cases R3 >"$WORK/n3.out" 2>&1; then
    echo 'N3: R3 accepted a missing content-length check'
    failed=1
  elif ! grep -qxF 'R3: mismatched content-length was answered' "$WORK/n3.out"; then
    echo 'N3: R3 failed at the wrong assertion'
    cat "$WORK/n3.out"
    failed=1
  else
    cat "$WORK/n3.out"
    echo 'N3: missing length check rejected at R3: mismatched content-length was answered'
  fi
  stop_peer N3

  echo '== N4: client ignores GOAWAY'
  mkdir -p "$WORK/broken-goaway/std"
  python3 - "$REPO/src/std/http3.iyi" "$WORK/broken-goaway/std/http3.iyi" "$REPO/src/std/http3_session.iyi" "$WORK/broken-goaway/std/http3_session.iyi" <<'PY'
from pathlib import Path
import sys
adapter = Path(sys.argv[1]).read_text()
session = Path(sys.argv[3]).read_text()
old_adapter = '    unless @connection.session.may_request?\n      return Http3Error.new(Http3Error::REQUEST_REJECTED, "the connection is going away", false, false, true)\n    end\n'
old_session = '    unless may_request?\n      return Http3Error.new(Http3Error::REQUEST_REJECTED, "connection is going away", false, false, true)\n    end\n'
if adapter.count(old_adapter) != 1 or session.count(old_session) != 1:
    raise SystemExit('N4: GOAWAY mutation sites missing or ambiguous')
Path(sys.argv[2]).write_text(adapter.replace(old_adapter, ''))
Path(sys.argv[4]).write_text(session.replace(old_session, ''))
PY
  IYI_PATH="$WORK/broken-goaway${PSEP}$IYI_PATH" build_peer broken-goaway-peer
  start_aio_server N4
  if run_deadline 40 N4 "$WORK/broken-goaway-peer" client "$WORK/pki" "$H3_PORT" S8 >"$WORK/n4.out" 2>&1; then
    echo 'N4: S8 accepted a client ignoring GOAWAY'
    failed=1
  elif ! grep -qxF 'S8: a request was sent after GOAWAY' "$WORK/n4.out"; then
    echo 'N4: S8 failed at the wrong assertion'
    cat "$WORK/n4.out"
    failed=1
  else
    cat "$WORK/n4.out"
    echo 'N4: ignored GOAWAY rejected at S8: a request was sent after GOAWAY'
  fi
  stop_aio_server N4 1 || failed=1
fi
[ "$failed" = 0 ] || exit 1
echo 'ALL CHECKS PASSED'
