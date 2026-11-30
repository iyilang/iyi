#!/usr/bin/env bash
# Exercise contract 1 against isolated local TLS endpoints.
# Parameterized fixture routes use /gzip/N, /bytes/N, /chunked/N and
# /drip/GAP/COUNT, not queries: contract 1 rejects query-bearing URLs.
# OpenSSL is a test-only requirement for generating local certificates; the
# helper and compiler do not run it, and it is not a runtime tool-floor tool.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
SERVER_PID=
cleanup() {
  if [ -n "$SERVER_PID" ]; then kill "$SERVER_PID" 2>/dev/null || :; wait "$SERVER_PID" 2>/dev/null || :; fi
  rm -rf "$WORK"
}
trap cleanup EXIT
unset http_proxy HTTP_PROXY https_proxy HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY
if ! command -v openssl >/dev/null 2>&1 ||
   ! (openssl req -help 2>&1 || :) | grep -q -- '-addext' ||
   ! (openssl x509 -help 2>&1 || :) | grep -q -- '-copy_extensions'; then
  echo 'iyi-fetch gate: OpenSSL with req -addext and x509 -copy_extensions is required for test certificates' >&2
  exit 1
fi
openssl version
PY=
for candidate in "$(command -v python3 || :)" /opt/homebrew/bin/python3 /usr/local/bin/python3 /usr/bin/python3; do
  [ -x "$candidate" ] || continue
  if "$candidate" -c 'import ssl,sys; sys.exit(not ssl.HAS_TLSv1_3)' 2>/dev/null; then PY="$candidate"; break; fi
done
[ -n "$PY" ] || { echo 'iyi-fetch gate: no Python with TLS 1.3 support' >&2; exit 1; }
HELPER="${IYI_FETCH:-$ROOT/.build/iyi-fetch}"
SELF=0
if [ "${1:-}" = '--self-test' ]; then
  SELF=1
  HELPER="$ROOT/bench/fetch_helper/self_test_double.py"
fi
[ -x "$HELPER" ] || { echo "iyi-fetch gate: helper binary not found or not executable: $HELPER" >&2; exit 1; }
export PATH="$(dirname "$PY"):$PATH"
PYTHON="$PY" bash "$ROOT/bench/fetch_helper/certs.sh" "$WORK" >"$WORK/certs.log" 2>&1 || { echo 'iyi-fetch gate: could not generate temporary certificates' >&2; cat "$WORK/certs.log" >&2; exit 1; }
"$PY" "$ROOT/bench/fetch_server.py" --certs "$WORK" >"$WORK/ports" 2>"$WORK/server.err" &
SERVER_PID=$!
for i in $(seq 1 100); do [ -s "$WORK/ports" ] && break; kill -0 "$SERVER_PID" 2>/dev/null || break; sleep .1; done
[ -s "$WORK/ports" ] || { echo 'iyi-fetch gate: fixture server failed to start' >&2; cat "$WORK/server.err" >&2; exit 1; }
port() { "$PY" -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$WORK/ports" "$1"; }
GOOD="$(port good)"; PLAIN="$(port plain)"; PROXY="$(port proxy)"
BASE="https://127.0.0.1:$GOOD"
export SSL_CERT_FILE="$WORK/root.pem"
unset SSL_CERT_DIR
count=0
case_run() {
  local name="$1" expected="$2" stdout="$3" pattern="$4" file="$5" url="$6" cap="${7:-1000000}" idle="${8:-1000}" deadline="${9:-5000}" rc=0
  rm -f "$WORK/out" "$WORK/stdout" "$WORK/stderr"
  "$HELPER" --contract 1 --output "$WORK/out" --max-bytes "$cap" --idle-timeout-ms "$idle" --deadline-ms "$deadline" --user-agent 'iyi-fetch-gate/1' -- "$url" >"$WORK/stdout" 2>"$WORK/stderr" || rc=$?
  if [ -n "$stdout" ]; then printf '%s\n' "$stdout" >"$WORK/stdout.expected"; else : >"$WORK/stdout.expected"; fi
  if [ "$rc" -ne "$expected" ] || ! cmp -s "$WORK/stdout.expected" "$WORK/stdout"; then
    echo "FAIL $name: expected exit $expected and stdout '$stdout', got exit $rc and stdout '$(cat "$WORK/stdout")'" >&2; cat "$WORK/stderr" >&2; return 1
  fi
  if [ "$pattern" = empty ]; then
    [ ! -s "$WORK/stderr" ] || { echo "FAIL $name: unexpected stderr" >&2; cat "$WORK/stderr" >&2; return 1; }
  else
    [ "$(wc -l < "$WORK/stderr" | tr -d ' ')" = 1 ] && grep -Ei '^iyi-fetch: .+' "$WORK/stderr" >/dev/null && grep -Ei "$pattern" "$WORK/stderr" >/dev/null || { echo "FAIL $name: wrong stderr class, expected $pattern" >&2; cat "$WORK/stderr" >&2; return 1; }
  fi
  if [ "$file" = yes ]; then [ -f "$WORK/out" ] || { echo "FAIL $name: missing output file" >&2; return 1; }
  else [ ! -e "$WORK/out" ] || { echo "FAIL $name: output file remains" >&2; return 1; }; fi
  count=$((count + 1))
}
usage() {
  local name="$1"; shift; local rc=0
  rm -f "$WORK/out"
  "$HELPER" "$@" >"$WORK/stdout" 2>"$WORK/stderr" || rc=$?
  [ "$rc" = 64 ] && [ ! -s "$WORK/stdout" ] && [ ! -e "$WORK/out" ] && [ "$(wc -l < "$WORK/stderr" | tr -d ' ')" = 1 ] && grep -E '^iyi-fetch: .+' "$WORK/stderr" >/dev/null || { echo "FAIL usage $name: exit $rc" >&2; cat "$WORK/stderr" >&2; return 1; }
  count=$((count + 1))
}
run_cases() {
  local p rc before after start
  case_run ok 0 200 empty yes "$BASE/ok"; [ "$(cat "$WORK/out")" = ok ] || return 1
  case_run gzip 0 200 empty yes "$BASE/gzip/200000" 300000
  "$PY" -c 'import sys; assert open(sys.argv[1],"rb").read() == b"x"*200000' "$WORK/out"
  case_run echo 0 200 empty yes "$BASE/echo"
  printf 'UA=iyi-fetch-gate/1\nAE=gzip, deflate, zstd\nAUTH=-\n' > "$WORK/expected"
  cmp -s "$WORK/expected" "$WORK/out" || { echo 'FAIL echo headers' >&2; return 1; }
  for p in 404 410 500; do case_run "status $p" 1 "$p" 'status|http|response' no "$BASE/status/$p"; done
  if [ "$SELF" = 0 ]; then
    for p in status/301 status/302 status/303 status/307 status/308 empty-location blank-location ftp-location file-location javascript-location long-location; do
      case_run "redirect $p" 2 '' 'redirect|location|https|scheme|protocol|header|length' no "$BASE/$p"
    done
    case_run 'dot segment redirect' 0 200 empty yes "$BASE/dot-location"
    case_run 'ten redirects' 0 200 empty yes "$BASE/chain/9"
    case_run 'eleven redirects' 2 '' 'redirect|hop|limit' no "$BASE/chain/10"
    case_run 'unread redirect body' 0 200 empty yes "$BASE/redirect-body"
  fi
  for p in wrong_host impostor tampered expired tls12; do case_run "TLS $p" 2 '' 'tls|ssl|cert|handshake|verify|trust|signature|alert|root|issuer|expired|valid|version' no "https://127.0.0.1:$(port "$p")/ok"; done
  unset SSL_CERT_FILE SSL_CERT_DIR
  case_run 'untrusted root' 2 '' 'tls|ssl|cert|handshake|verify|trust|root|issuer|authority' no "$BASE/ok"
  echo "untrusted root: $(cat "$WORK/stderr")"
  export SSL_CERT_FILE="$WORK/root.pem"
  case_run relative 0 200 empty yes "$BASE/relative"
  case_run absolute 0 200 empty yes "$BASE/absolute"
  case_run downgrade 2 '' 'redirect|https|scheme|protocol' no "$BASE/downgrade"
  before="$("$PY" -c 'import http.client,sys; c=http.client.HTTPConnection("127.0.0.1",int(sys.argv[1])); c.request("GET","/hits"); print(c.getresponse().read().decode())' "$PLAIN")"
  [ "$before" = 0 ] || { echo "FAIL downgrade: plain server received $before requests" >&2; return 1; }
  case_run loop 2 '' 'redirect|hop|limit|loop' no "$BASE/loop"
  case_run length-cap 3 '' 'cap|limit|byte|large|size' no "$BASE/bytes/1001" 1000
  case_run chunk-cap 3 '' 'cap|limit|byte|large|size' no "$BASE/chunked/1001" 1000
  case_run gzip-cap 3 '' 'cap|limit|byte|large|size' no "$BASE/gzip/4000" 1000
  case_run truncated 2 '' 'truncat|eof|closed|incomplete|read|length|body|unexpected' no "$BASE/truncated"
  case_run idle 2 '' 'time|deadline|read|wait' no "$BASE/drip/3000/3" 1000 500 5000
  start="$("$PY" -c 'import time; print(time.monotonic())')"
  case_run deadline 2 '' 'time|deadline|read|wait' no "$BASE/drip/200/100" 1000 1000 1500
  "$PY" -c 'import sys,time; assert time.monotonic()-float(sys.argv[1]) < 8, "deadline exceeded 8 seconds"' "$start"
  export https_proxy="http://127.0.0.1:$PROXY"
  case_run proxy 0 200 empty yes "https://proxied.test:$GOOD/ok"
  grep -Fx "proxied.test:$GOOD" "$WORK/proxy.log" >/dev/null || { echo 'FAIL proxy: CONNECT not logged' >&2; return 1; }
  case_run 'proxy denied' 2 '' '407' no "https://denied.test:$GOOD/ok"
  for p in https socks5; do
    export https_proxy="$p://127.0.0.1:$PROXY"
    case_run "proxy $p" 2 '' 'proxy|scheme|unsupported|https|socks' no "https://proxied.test:$GOOD/ok"
  done
  unset https_proxy
  local -a common=(--contract 1 --output "$WORK/out" --max-bytes 1000 --idle-timeout-ms 1000 --deadline-ms 5000 --user-agent gate)
  usage 'no contract' --output "$WORK/out" --max-bytes 1000 --idle-timeout-ms 1000 --deadline-ms 5000 --user-agent gate -- "$BASE/ok"
  usage 'wrong contract' --contract 2 --output "$WORK/out" --max-bytes 1000 --idle-timeout-ms 1000 --deadline-ms 5000 --user-agent gate -- "$BASE/ok"
  usage http "${common[@]}" -- "http://127.0.0.1:$PLAIN/ok"
  usage userinfo "${common[@]}" -- "https://a@127.0.0.1:$GOOD/ok"
  usage query "${common[@]}" -- "$BASE/ok?q"
  usage 'no output' --contract 1 --max-bytes 1000 --idle-timeout-ms 1000 --deadline-ms 5000 --user-agent gate -- "$BASE/ok"
  if [ "$SELF" = 0 ]; then
    local rc=0 target="$WORK/missing-parent/out"
    "$HELPER" --contract 1 --output "$target" --max-bytes 1000 --idle-timeout-ms 1000 --deadline-ms 5000 --user-agent gate -- "$BASE/ok" >"$WORK/stdout" 2>"$WORK/stderr" || rc=$?
    [ "$rc" = 2 ] && [ ! -s "$WORK/stdout" ] && [ ! -e "$target" ] && [ "$(wc -l < "$WORK/stderr" | tr -d ' ')" = 1 ] && grep -E '^iyi-fetch: .+' "$WORK/stderr" >/dev/null || { echo "FAIL missing output directory: exit $rc" >&2; cat "$WORK/stderr" >&2; return 1; }
    count=$((count + 1))
    for target in "$WORK/existing" "$WORK"; do
      [ "$target" = "$WORK" ] || printf 'keep' >"$target"
      rc=0
      "$HELPER" --contract 1 --output "$target" --max-bytes 1000 --idle-timeout-ms 1000 --deadline-ms 5000 --user-agent gate -- "$BASE/ok" >"$WORK/stdout" 2>"$WORK/stderr" || rc=$?
      [ "$rc" = 64 ] && [ ! -s "$WORK/stdout" ] && [ -e "$target" ] && [ "$(wc -l < "$WORK/stderr" | tr -d ' ')" = 1 ] && grep -E '^iyi-fetch: .+' "$WORK/stderr" >/dev/null || { echo "FAIL existing output: exit $rc" >&2; cat "$WORK/stderr" >&2; return 1; }
      count=$((count + 1))
    done
    [ "$(cat "$WORK/existing")" = keep ] || { echo 'FAIL existing output changed' >&2; return 1; }
  fi
}
run_cases
printf 'iyi-fetch contract: %s cases passed\n' "$count"
if [ "$SELF" = 1 ]; then
  for mode in always-zero downgrade no-cap; do
    case "$mode" in
      always-zero) args=(ok 0 200 empty yes "$BASE/ok") ;;
      downgrade) args=(downgrade 2 '' 'redirect|https|scheme|protocol' no "$BASE/downgrade") ;;
      no-cap) args=(chunk-cap 3 '' 'cap|limit|byte|large|size' no "$BASE/chunked/1001" 1000) ;;
    esac
    if ( export FETCH_DOUBLE_MODE="$mode"; case_run "${args[@]}" ) >"$WORK/mutation.log" 2>&1; then
      echo "FAIL self-test: $mode double passed" >&2; exit 1
    fi
    echo "self-test caught $mode: $(grep -m1 FAIL "$WORK/mutation.log")"
  done
  exit 0
fi
ORIGINAL_HELPER="$HELPER"
printf '#!/bin/sh\nexit 0\n' >"$WORK/always-zero"
chmod +x "$WORK/always-zero"
HELPER="$WORK/always-zero"
if case_run ok 0 200 empty yes "$BASE/ok" >"$WORK/always-zero.log" 2>&1; then
  echo 'FAIL gate: always-zero helper passed' >&2; exit 1
fi
echo "caught always-zero helper: $(grep -m1 FAIL "$WORK/always-zero.log")"
HELPER="$ORIGINAL_HELPER"
# Mutate exactly the two helper conditions; fail closed if the anchors change.
SOURCE="$ROOT/tools/iyi-fetch/fetch.iyi"
COMPILER="${IYI:-$ROOT/.build/iyi}"
[ -x "$COMPILER" ] && [ -f "$SOURCE" ] || { echo 'iyi-fetch gate: compiler or helper source missing for mutation checks' >&2; exit 1; }
for mutation in redirect cap; do
  case "$mutation" in
    redirect) original='if !https_url?(resolved)' ;;
    cap) original='if total > cap' ;;
  esac
  sed "s/$original/if false/" "$SOURCE" >"$WORK/$mutation.iyi"
  cmp -s "$SOURCE" "$WORK/$mutation.iyi" && { echo "FAIL $mutation: mutation did not change source" >&2; exit 1; }
  "$COMPILER" build -o "$WORK/$mutation" "$WORK/$mutation.iyi"
  HELPER="$WORK/$mutation"
  if [ "$mutation" = redirect ]; then
    if case_run 'mutated downgrade' 2 '' 'redirect|https|scheme|protocol' no "$BASE/downgrade" >"$WORK/mutation.log" 2>&1; then echo 'FAIL redirect mutation survived' >&2; exit 1; fi
  else
    if case_run 'mutated chunk cap' 3 '' 'cap|limit|byte|large|size' no "$BASE/chunked/1001" 1000 >"$WORK/mutation.log" 2>&1; then echo 'FAIL cap mutation survived' >&2; exit 1; fi
  fi
  echo "caught $mutation mutation: $(grep -m1 FAIL "$WORK/mutation.log")"
done
