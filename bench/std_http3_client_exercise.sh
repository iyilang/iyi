#!/usr/bin/env bash
# Exercise client request validation and failure precedence with a local PKI.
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
guard() { perl -e 'alarm shift; exec @ARGV' "$@"; }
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
) >"$WORK/pki.log" 2>&1 || { echo 'PKI generation failed'; cat "$WORK/pki.log"; exit 1; }

abort() {
  echo "$1"
  for pid in ${PIDS[@]+"${PIDS[@]}"}; do kill "$pid" 2>/dev/null || true; done
  wait 2>/dev/null || true
  exit 1
}

build() {
  local name="$1"; shift
  if ! "$IYI" build "$@" -o "$WORK/$name.bin" "$REPO/bench/std_http3_client_exercise.iyi" >"$WORK/$name.build.log" 2>&1; then
    echo "$name build failed"
    tail -80 "$WORK/$name.build.log"
    return 1
  fi
}

start_job() {
  local name="$1"; shift
  JOBS+=("$name")
  ( "$@" ) >"$WORK/$name.log" 2>&1 &
  PIDS+=("$!")
}

full_run() {
  local name="$1" phrase
  mkdir -p "$WORK/empty-$name"
  if ! (cd "$WORK/empty-$name" && guard 900 "$WORK/$name.bin" </dev/null >"$WORK/$name.bare" 2>&1); then
    echo "$name bare run failed"; cat "$WORK/$name.bare"; return 1
  fi
  grep -qF 'SKIP: no test PKI directory was given, so these sections did not run:' "$WORK/$name.bare" || return 1
  grep -qxF 'ALL CHECKS PASSED' "$WORK/$name.bare" || return 1
  if ! guard 900 "$WORK/$name.bin" "$WORK/pki" </dev/null >"$WORK/$name.out" 2>&1; then
    echo "$name run failed"; cat "$WORK/$name.out"; return 1
  fi
  if grep -qF 'SKIP:' "$WORK/$name.out" || ! grep -qxF 'ALL CHECKS PASSED' "$WORK/$name.out"; then
    echo "$name output missing full run sentinel"; cat "$WORK/$name.out"; return 1
  fi
  for phrase in \
    '== F22: authority follows the dialled host' \
    '== F26: String content-length' \
    '== F34: malformed requests fail locally' \
    '== F30: peer field section limit' \
    '== F31: session failure before GOAWAY refusal' \
    '== F9 response reset' \
    '== F20 refusal' \
    '== F20 early response' \
    '== F26 file long' \
    '== F26 file short' \
    '== F24 status 600' \
    '== F20 fallback'; do
    grep -qxF "$phrase" "$WORK/$name.out" || { echo "$name missing $phrase"; cat "$WORK/$name.out"; return 1; }
  done
  check_line() {
    grep -qE "$1" "$WORK/$name.out" || { echo "$name missing $2"; cat "$WORK/$name.out"; return 1; }
  }
  check_line '^F22: foreign host and invalid port refused before connecting; handler saw localhost:44444: PASS$' 'F22 refusal' || return 1
  check_line '^F22: uppercase LOCALHOST:44444 accepted on the wire: PASS$' 'F22 uppercase' || return 1
  check_line '^F26: bad, conflicting and mismatched lengths refused; one length 3 reached the handler: PASS$' 'F26' || return 1
  check_line '^F34: malformed methods, targets and fields refused before opening streams: PASS$' 'F34' || return 1
  check_line '^F30: 2000-byte field refused locally before server request count changed: PASS$' 'F30' || return 1
  check_line '^F31: second SETTINGS returned 0x105, connection true, unprocessed false: PASS$' 'F31' || return 1
  check_line '^F9 response reset: PASS$' 'F9 response reset' || return 1
  check_line '^F20 refusal: PASS$' 'F20 refusal' || return 1
  check_line '^F20 early response: PASS$' 'F20 early response' || return 1
  check_line '^F26 file long: PASS$' 'F26 file long' || return 1
  check_line '^F26 file short: PASS$' 'F26 file short' || return 1
  check_line '^F24 status 600: PASS$' 'F24 status 600' || return 1
  check_line '^F20 fallback: PASS$' 'F20 fallback' || return 1
  echo "== $name: bare and full runs"
  cat "$WORK/$name.out"
}

negative_run() {
  local name="$1" expected="$2" rc
  guard 900 "$WORK/$name.bin" "$WORK/pki" </dev/null >"$WORK/$name.out" 2>&1
  rc=$?
  if [ "$rc" -eq 0 ] || ! grep -qF "$expected" "$WORK/$name.out"; then
    echo "$name negative control failed at the wrong point (status $rc)"
    cat "$WORK/$name.out"
    return 1
  fi
  echo "$name negative control: $expected: PASS"
}

build plain || abort 'plain build failed'
start_job plain full_run plain
build release --release || abort 'release build failed'
start_job release full_run release

mkdir -p "$WORK/broken-order/std" "$WORK/broken-head/std" "$WORK/broken-f9/std" "$WORK/broken-f20/std" "$WORK/broken-fallback/std"
python3 - "$REPO/src/std/http3.iyi" "$WORK/broken-order/std/http3.iyi" "$WORK/broken-head/std/http3.iyi" "$WORK/broken-f9/std/http3.iyi" "$WORK/broken-f20/std/http3.iyi" "$WORK/broken-fallback/std/http3.iyi" <<'PY' || abort 'mutation failed'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
failure = '    if failure = @connection.session.failure\n      return failure\n    end\n'
goaway = '    unless @connection.session.may_request?\n      return Http3Error.new(Http3Error::REQUEST_REJECTED, "the connection is going away", false, false, true)\n    end\n'
head = '    if flaw = Http3Message.request_head_flaw(fields)\n      return HTTPError.new("HTTP/3 request: #{flaw}")\n    end\n'
reset = '      else\n        # The response failed before its final head. Cancel the upload, or the\n        # group waits for a body that is parked on credit.\n        exchange.reset(Http3Error::REQUEST_CANCELLED)\n        answer = head\n'
stopped = '        fail_send(Http3Error.new(code, "the server stopped the request upload", false, true, unprocessed, fallback))\n'
flag = '        fallback = code == Http3Error::VERSION_FALLBACK && early\n'
if any(source.count(site) != 1 for site in (failure + goaway, head, reset, stopped, flag)):
    raise SystemExit('mutation sites missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(failure + goaway, goaway + failure))
Path(sys.argv[3]).write_text(source.replace(head, ''))
Path(sys.argv[4]).write_text(source.replace(reset, '      else\n        answer = head\n'))
Path(sys.argv[5]).write_text(source.replace(stopped, ''))
Path(sys.argv[6]).write_text(source.replace(flag, '        fallback = false\n'))
PY
IYI_PATH="$WORK/broken-order${PSEP}$IYI_PATH" build broken-order || abort 'F31 control build failed'
start_job broken-order negative_run broken-order 'ASSERTION FAILED: F31 stored failure lost'
IYI_PATH="$WORK/broken-head${PSEP}$IYI_PATH" build broken-head || abort 'F34 control build failed'
start_job broken-head negative_run broken-head 'ASSERTION FAILED: F34 method: expected HTTPError'
IYI_PATH="$WORK/broken-f9${PSEP}$IYI_PATH" build broken-f9 || abort 'F9 control build failed'
start_job broken-f9 negative_run broken-f9 'ASSERTION FAILED: F9 response reset did not return promptly'
IYI_PATH="$WORK/broken-f20${PSEP}$IYI_PATH" build broken-f20 || abort 'F20 control build failed'
start_job broken-f20 negative_run broken-f20 'ASSERTION FAILED: F20 refusal did not return promptly'
IYI_PATH="$WORK/broken-fallback${PSEP}$IYI_PATH" build broken-fallback || abort 'F20 fallback control build failed'
start_job broken-fallback negative_run broken-fallback 'ASSERTION FAILED: F20 fallback returned the wrong error'

status=0
for pid in "${PIDS[@]}"; do wait "$pid" || status=1; done
for name in "${JOBS[@]}"; do cat "$WORK/$name.log"; done
awk -v a="$START" -v b="$(now)" 'BEGIN { printf "total wall seconds: %.1f\n", b-a }'
if [ "$status" -ne 0 ]; then echo 'FAILED: a client exercise job failed'; exit 1; fi
echo 'ALL CHECKS PASSED'
