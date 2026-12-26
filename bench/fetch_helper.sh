#!/usr/bin/env bash
# Exercise contract 1 against isolated local TLS endpoints, then prove each
# security guard by deleting it and watching the case that names it fail.
# Parameterized fixture routes use /bytes/N, /chunked/N, /drip/GAP/COUNT,
# /chain/N, /slow-chain/N and /slow/ROUTE, not queries: contract 1 rejects
# query-bearing URLs.
# OpenSSL is a test-only requirement for generating local certificates; the
# helper and compiler do not run it, and it is not a runtime tool-floor tool.
#
#   bash bench/fetch_helper.sh
#
# IYI_FETCH names the helper (.build/iyi-fetch) and IYI the compiler the
# mutants are built with (.build/iyi).
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/bench/lib/mutation.sh"
WORK="$(mktemp -d)"
SERVER_PID=
cleanup() {
  if [ -n "$SERVER_PID" ]; then kill "$SERVER_PID" 2>/dev/null || :; wait "$SERVER_PID" 2>/dev/null || :; fi
  rm -rf "$WORK"
}
trap cleanup EXIT
unset http_proxy HTTP_PROXY https_proxy HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY
# LibreSSL (macOS's /usr/bin/openssl) signs a CSR with -CA as a self-signed
# certificate; OpenSSL 1.1.1 and 3.x make the chain certs.sh asks for.
if ! command -v openssl >/dev/null 2>&1 || ! openssl version | grep -q '^OpenSSL '; then
  echo 'iyi-fetch gate: OpenSSL (not LibreSSL) is required for test certificates' >&2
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
COMPILER="${IYI:-$ROOT/.build/iyi}"
[ -x "$HELPER" ] || { echo "iyi-fetch gate: helper binary not found or not executable: $HELPER" >&2; exit 1; }
[ -x "$COMPILER" ] || { echo "iyi-fetch gate: compiler not found or not executable, for the mutation proofs: $COMPILER" >&2; exit 1; }
export PATH="$(dirname "$PY"):$PATH"
PYTHON="$PY" bash "$ROOT/bench/fetch_helper/certs.sh" "$WORK" >"$WORK/certs.log" 2>&1 || { echo 'iyi-fetch gate: could not generate temporary certificates' >&2; cat "$WORK/certs.log" >&2; exit 1; }
"$PY" "$ROOT/bench/fetch_server.py" --certs "$WORK" >"$WORK/ports" 2>"$WORK/server.err" &
SERVER_PID=$!
for i in $(seq 1 100); do [ -s "$WORK/ports" ] && break; kill -0 "$SERVER_PID" 2>/dev/null || break; sleep .1; done
[ -s "$WORK/ports" ] || { echo 'iyi-fetch gate: fixture server failed to start' >&2; cat "$WORK/server.err" >&2; exit 1; }
port() { "$PY" -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$WORK/ports" "$1"; }
now_ms() { "$PY" -c 'import time; print(int(time.monotonic() * 1000))'; }
GOOD="$(port good)"; PLAIN="$(port plain)"; PROXY="$(port proxy)"; GOOD6="$(port good6)"
BASE="https://127.0.0.1:$GOOD"
export SSL_CERT_FILE="$WORK/root.pem"
unset SSL_CERT_DIR
# Each case's output goes to OUT in a fresh private directory, as the
# compiler gives it one; DIR must hold OUT alone after exit 0, and nothing
# after any other exit - no partial file left behind.
DIR="$WORK/o"
OUT="$DIR/out"
count=0
plain_hits() { "$PY" -c 'import http.client,sys; c=http.client.HTTPConnection("127.0.0.1",int(sys.argv[1])); c.request("GET","/hits"); print(c.getresponse().read().decode())' "$PLAIN"; }
# Control requests to the TLS fixture do not count as helper requests.
good_get() { "$PY" -c 'import http.client,ssl,sys; c=http.client.HTTPSConnection("127.0.0.1",int(sys.argv[1]),timeout=8,context=ssl.create_default_context(cafile=sys.argv[2])); c.request("GET",sys.argv[3]); print(c.getresponse().read().decode())' "$GOOD" "$WORK/root.pem" "$1"; }

# The helper run with "$@", its stdout and stderr in WORK; its status in RC,
# 124 when it ran past LIMIT seconds and was killed.
LIMIT=30
run_helper() {
  local pid waited=0
  "$HELPER" "$@" >"$WORK/stdout" 2>"$WORK/stderr" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$waited" -ge $((LIMIT * 10)) ]; then
      kill -9 "$pid" 2>/dev/null || :
      wait "$pid" 2>/dev/null || :
      RC=124
      return 0
    fi
    sleep 0.1
    waited=$((waited + 1))
  done
  RC=0
  wait "$pid" || RC=$?
}

fresh_dir() { rm -rf "$DIR"; mkdir "$DIR"; chmod 700 "$DIR"; }

one_line() {
  [ "$(wc -l < "$WORK/stderr" | tr -d ' ')" = 1 ] && grep -E '^iyi-fetch: .+' "$WORK/stderr" >/dev/null
}

# case_run NAME EXIT STDOUT STDERR-PATTERN FILE URL [CAP IDLE DEADLINE]
case_run() {
  local name="$1" expected="$2" stdout="$3" pattern="$4" file="$5" url="$6" cap="${7:-1000000}" idle="${8:-1000}" deadline="${9:-5000}"
  fresh_dir
  run_helper --contract 1 --output "$OUT" --max-bytes "$cap" --idle-timeout-ms "$idle" --deadline-ms "$deadline" --user-agent 'iyi-fetch-gate/1' -- "$url"
  if [ -n "$stdout" ]; then printf '%s\n' "$stdout" >"$WORK/stdout.expected"; else : >"$WORK/stdout.expected"; fi
  if [ "$RC" -ne "$expected" ] || ! cmp -s "$WORK/stdout.expected" "$WORK/stdout"; then
    echo "FAIL $name: expected exit $expected and stdout '$stdout', got exit $RC and stdout '$(cat "$WORK/stdout")'" >&2; cat "$WORK/stderr" >&2; return 1
  fi
  if [ "$pattern" = empty ]; then
    [ ! -s "$WORK/stderr" ] || { echo "FAIL $name: unexpected stderr" >&2; cat "$WORK/stderr" >&2; return 1; }
  else
    one_line && grep -Ei "$pattern" "$WORK/stderr" >/dev/null || { echo "FAIL $name: wrong stderr class, expected $pattern" >&2; cat "$WORK/stderr" >&2; return 1; }
  fi
  if [ "$file" = yes ]; then
    [ -f "$OUT" ] && [ "$(ls -A "$DIR")" = out ] || { echo "FAIL $name: expected the output alone in its directory, found: $(ls -A "$DIR" | tr '\n' ' ')" >&2; return 1; }
  else
    [ -z "$(ls -A "$DIR")" ] || { echo "FAIL $name: left in the output directory: $(ls -A "$DIR" | tr '\n' ' ')" >&2; return 1; }
  fi
  count=$((count + 1))
}

# A case that must end with exit 2 within the deadline plus one idle wait
# (and a second and a half for process start and the handshake).
bounded() {
  local name="$1" url="$2" idle=1000 deadline=1500 start elapsed
  start="$(now_ms)"
  case_run "$name" 2 '' 'time|deadline|interim|trailer|encoding|header' no "$url" 1000000 "$idle" "$deadline" || return 1
  elapsed=$(( $(now_ms) - start ))
  [ "$elapsed" -lt $((deadline + idle + 1500)) ] || { echo "FAIL $name: took $elapsed ms, past $deadline ms + $idle ms" >&2; return 1; }
  echo "  $name: exit 2 after $elapsed ms: $(cat "$WORK/stderr")"
}

usage() {
  local name="$1"; shift
  fresh_dir
  run_helper "$@"
  [ "$RC" = 64 ] && [ ! -s "$WORK/stdout" ] && [ -z "$(ls -A "$DIR")" ] && one_line || { echo "FAIL usage $name: exit $RC" >&2; cat "$WORK/stderr" >&2; return 1; }
  count=$((count + 1))
}

# planted WHAT ROUTE: WHAT (file, directory, partial, or partialdir - a
# directory at PATH.partial, which Windows refuses an exclusive create of
# as ERROR_ACCESS_DENIED rather than "exists") put at the output
# path, or at PATH.partial, while the server holds the helper's request for
# ROUTE, which it answers a second late. 0 when the helper leaves it as it
# was and exits as the contract says - 1 for a 404, 64 for an existing
# output - with nothing of its own left; 1 when it exits 0 or replaces what
# was put there.
# The thing is put there once the request has reached the server, not after
# a fixed sleep: the helper refuses an output path that already holds
# something before it sends anything, so a helper slow to start (a busy Mac
# runner, master run 46645879577) met the planted file at that first check,
# never reached the rename the no-replace proof breaks, and the proof read
# its own guard as missing.
planted() {
  local what="$1" route="$2" pid rc=0 want=64 target="$OUT"
  [ "$route" = ok ] || want=1
  fresh_dir
  local before waited=0
  before="$(good_get /hits)"
  "$HELPER" --contract 1 --output "$OUT" --max-bytes 1000 --idle-timeout-ms 3000 --deadline-ms 5000 --user-agent gate -- "$BASE/slow/$route" >"$WORK/stdout" 2>"$WORK/stderr" &
  pid=$!
  while [ "$(good_get /hits)" = "$before" ] && kill -0 "$pid" 2>/dev/null; do
    waited=$((waited + 1))
    [ "$waited" -le 200 ] || { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; echo "FAIL: the helper's request for /slow/$route never reached the server"; return 2; }
    sleep 0.05
  done
  case "$what" in
    file) printf theirs > "$OUT" ;;
    directory) mkdir "$OUT" ;;
    partial) printf theirs > "$OUT.partial"; target="$OUT.partial" ;;
    partialdir) mkdir "$OUT.partial"; target="$OUT.partial" ;;
  esac
  wait "$pid" || rc=$?
  if [ "$rc" = 0 ]; then echo "decisive: exit 0 over a $what put at the path"; return 1; fi
  case "$what" in
    directory | partialdir) [ -d "$target" ] ;;
    *) [ -f "$target" ] && [ "$(cat "$target")" = theirs ] ;;
  esac || { echo "decisive: the $what put at the path was replaced"; return 1; }
  [ "$rc" = "$want" ] && [ "$(ls -A "$DIR")" = "$(basename "$target")" ] && one_line || { echo "FAIL: exit $rc (want $want), left $(ls -A "$DIR" | tr '\n' ' ')"; cat "$WORK/stderr"; return 2; }
}

# Wait for the helper to open a file, not for a second since launch. The
# server withholds the second half until after the observation or kill.
# Only an early OUT is decisive (1); a missed observation is invalid (2).
partial_hidden() {
  local action="${1:-finish}" pid seen=none waited=0 rc=0 release
  fresh_dir
  "$HELPER" --contract 1 --output "$OUT" --max-bytes 1000 --idle-timeout-ms 8000 --deadline-ms 10000 --user-agent gate -- "$BASE/held" >"$WORK/stdout" 2>"$WORK/stderr" &
  pid=$!
  while [ "$waited" -lt 200 ] && kill -0 "$pid" 2>/dev/null; do
    if [ -e "$OUT" ]; then seen=out; break; fi
    if [ -f "$OUT.partial" ]; then seen=partial; break; fi
    sleep 0.05
    waited=$((waited + 1))
  done
  if [ "$seen" = none ]; then
    kill "$pid" 2>/dev/null || :
    wait "$pid" 2>/dev/null || :
    echo 'FAIL: the helper opened neither file during the held download'
    cat "$WORK/stderr"
    return 2
  fi
  if [ "$action" = kill ]; then
    kill -9 "$pid" 2>/dev/null || :
    wait "$pid" 2>/dev/null || rc=$?
  fi
  release="$(good_get /release)" || release=unreachable
  if [ "$action" = finish ]; then wait "$pid" || rc=$?; fi
  [ "$release" = released ] || { echo "FAIL: held download: $release"; return 2; }
  if [ "$seen" = out ]; then echo "decisive: $OUT existed before the server released the rest of the body"; return 1; fi
  if [ "$action" = kill ]; then
    [ "$rc" -eq 137 ] && [ -f "$OUT.partial" ] && [ "$(ls -A "$DIR")" = out.partial ] ||
      { echo "FAIL: interrupted download (exit $rc) did not leave only OUT.partial"; return 2; }
    return 0
  fi
  [ "$rc" -eq 0 ] && [ "$(cat "$OUT")" = xxxxxxxxxx ] && [ "$(ls -A "$DIR")" = out ] || { echo "FAIL: the download did not end as OUT alone (exit $rc)"; cat "$WORK/stderr"; return 2; }
  local mode
  mode="$("$PY" -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$OUT")"
  [ "$mode" = 0o600 ] || { echo "FAIL: the output is not the owner's alone (mode $mode)"; return 2; }
  return 0
}

run_cases() {
  local p rc start
  case_run ok 0 200 empty yes "$BASE/ok"; [ "$(cat "$OUT")" = ok ] || return 1
  # No Accept-Encoding is sent, and a coded body is refused: the cap counts
  # the bytes on the wire.
  case_run echo 0 200 empty yes "$BASE/echo"
  printf 'UA=iyi-fetch-gate/1\nAE=-\nAUTH=-\nHOST=127.0.0.1:%s\n' "$GOOD" > "$WORK/expected"
  cmp -s "$WORK/expected" "$OUT" || { echo 'FAIL echo headers' >&2; cat "$OUT" >&2; return 1; }
  case_run gzip 2 '' 'encoding' no "$BASE/gzip/200"
  case_run 'Content-Encoding: br' 2 '' 'encoding' no "$BASE/encoding-br"
  case_run 'Content-Encoding: identity' 0 200 empty yes "$BASE/encoding-identity"
  for p in 404 410 500; do case_run "status $p" 1 "$p" 'status|http|response' no "$BASE/status/$p"; done
  for p in status/301 status/302 status/303 status/307 status/308 empty-location blank-location two-locations ftp-location file-location javascript-location long-location userinfo-location upper-downgrade; do
    case_run "redirect $p" 2 '' 'redirect|location|https|scheme|protocol|header|length' no "$BASE/$p"
  done
  case_run 'redirect userinfo' 2 '' 'userinfo' no "$BASE/userinfo-location"
  ! grep -q secret "$WORK/stderr" || { echo 'FAIL: a redirect target'"'"'s password reached stderr' >&2; return 1; }
  case_run 'two Locations' 2 '' 'more than one Location' no "$BASE/two-locations"
  case_run 'dot segment redirect' 0 200 empty yes "$BASE/dot-location"
  case_run 'ten redirects' 0 200 empty yes "$BASE/chain/9"
  case_run 'eleven redirects' 2 '' 'redirect|hop|limit' no "$BASE/chain/10"
  case_run 'unread redirect body' 0 200 empty yes "$BASE/redirect-body"
  for p in wrong_host impostor tampered expired tls12; do case_run "TLS $p" 2 '' 'tls|ssl|cert|handshake|verify|trust|signature|alert|root|issuer|expired|valid|version' no "https://127.0.0.1:$(port "$p")/ok"; done
  unset SSL_CERT_FILE SSL_CERT_DIR
  case_run 'untrusted root' 2 '' 'tls|ssl|cert|handshake|verify|trust|root|issuer|authority' no "$BASE/ok"
  echo "untrusted root: $(cat "$WORK/stderr")"
  export SSL_CERT_FILE="$WORK/root.pem"
  case_run relative 0 200 empty yes "$BASE/relative"
  case_run absolute 0 200 empty yes "$BASE/absolute"
  case_run downgrade 2 '' 'redirect|https|scheme|protocol' no "$BASE/downgrade"
  [ "$(plain_hits)" = 0 ] || { echo "FAIL downgrade: the plain server received a request" >&2; return 1; }
  case_run loop 2 '' 'redirect|hop|limit|loop' no "$BASE/loop"
  # The cap: the body's bytes, by its length before it is read and as it
  # arrives in chunks; exactly the cap is allowed.
  case_run 'cap, exactly' 0 200 empty yes "$BASE/bytes/1000" 1000
  case_run length-cap 3 '' 'cap|limit|byte|large|size' no "$BASE/bytes/1001" 1000
  case_run chunk-cap 3 '' 'cap|limit|byte|large|size' no "$BASE/chunked/1001" 1000
  case_run 'chunked, exactly the cap' 0 200 empty yes "$BASE/chunked/1000" 1000
  # Content-Length short of the body: the length is the body, and the rest
  # is not read. Long: the body is cut short, which is a failure.
  case_run 'Content-Length short' 0 200 empty yes "$BASE/short-length"; [ "$(cat "$OUT")" = xxxxx ] || { echo 'FAIL: a short length read past itself' >&2; return 1; }
  case_run 'Content-Length long' 2 '' 'truncat|eof|closed|incomplete|read|length|body|unexpected|ended' no "$BASE/truncated"
  case_run 'chunk cut short' 2 '' 'truncat|eof|closed|incomplete|read|length|body|unexpected|ended|chunk' no "$BASE/chunk-cut"
  case_run idle 2 '' 'time|deadline|read|wait' no "$BASE/drip/3000/3" 1000 500 5000
  # The deadline is wall time: across slow reads, across redirects, and
  # inside one exchange that never ends.
  bounded 'deadline across slow reads' "$BASE/drip/200/100"
  bounded 'deadline across redirects' "$BASE/slow-chain/9"
  bounded 'endless bytes after a gzip member' "$BASE/gzip-tail"
  bounded 'endless trailers' "$BASE/trailers-forever"
  bounded 'endless interim answers' "$BASE/interim-forever"
  bounded 'a head a byte at a time' "$BASE/slow-head"
  # Hosts: an IPv6 literal, escapes and capitals.
  if [ "$GOOD6" != 0 ]; then
    case_run 'IPv6 literal' 0 200 empty yes "https://[::1]:$GOOD6/ok"
  else
    echo '  IPv6 literal: not measured, this machine has no ::1'
  fi
  case_run 'percent-encoded IPv4 host' 0 200 empty yes "https://%31%32%37.0.0.1:$GOOD/ok"
  case_run 'capitals' 0 200 empty yes "HTTPS://LOCALHOST:$GOOD/ok"
  export https_proxy="http://127.0.0.1:$PROXY"
  case_run proxy 0 200 empty yes "https://proxied.test:$GOOD/ok"
  grep -Fx "proxied.test:$GOOD" "$WORK/proxy.log" >/dev/null || { echo 'FAIL proxy: CONNECT not logged' >&2; return 1; }
  # A Unicode host goes out as its A-labels: in the CONNECT, in SNI and the
  # certificate's name, and in Host.
  case_run 'IDN host' 0 200 empty yes "https://bücher.test:$GOOD/echo"
  grep -Fx "HOST=xn--bcher-kva.test:$GOOD" "$OUT" >/dev/null || { echo 'FAIL IDN host: Host is not the A-label' >&2; cat "$OUT" >&2; return 1; }
  grep -Fx "xn--bcher-kva.test:$GOOD" "$WORK/proxy.log" >/dev/null || { echo 'FAIL IDN host: CONNECT is not the A-label' >&2; return 1; }
  case_run 'percent-encoded IDN host' 0 200 empty yes "https://B%C3%BCcher.test:$GOOD/ok"
  case_run 'proxy denied' 2 '' '407' no "https://denied.test:$GOOD/ok"
  bounded 'a CONNECT answer a byte at a time' "https://slow.test:$GOOD/ok"
  # The proxy's credentials never reach stderr; its host and port may.
  export https_proxy="http://gate:s3cret@127.0.0.1:$PROXY"
  case_run 'proxy credentials' 2 '' '407' no "https://denied.test:$GOOD/ok"
  ! grep -Eq 's3cret|gate:' "$WORK/stderr" || { echo 'FAIL: the proxy credential reached stderr' >&2; cat "$WORK/stderr" >&2; return 1; }
  for p in https socks5; do
    export https_proxy="$p://127.0.0.1:$PROXY"
    case_run "proxy $p" 2 '' 'proxy|scheme|unsupported|https|socks' no "https://proxied.test:$GOOD/ok"
  done
  unset https_proxy
  # Flags: each of the six once, in any order, then -- and one URL.
  fresh_dir
  run_helper --user-agent gate --deadline-ms 5000 --output "$OUT" --idle-timeout-ms 1000 --max-bytes 1000 --contract 1 -- "$BASE/ok"
  [ "$RC" = 0 ] && [ "$(cat "$OUT")" = ok ] || { echo "FAIL flags in another order: exit $RC" >&2; cat "$WORK/stderr" >&2; return 1; }
  count=$((count + 1))
  local c='--contract 1' o="--output $OUT" m='--max-bytes 1000' i='--idle-timeout-ms 1000' d='--deadline-ms 5000' u='--user-agent gate'
  # shellcheck disable=SC2086 # each flag and its value are two words
  {
    usage 'no contract' $o $m $i $d $u -- "$BASE/ok"
    usage 'wrong contract' --contract 2 $o $m $i $d $u -- "$BASE/ok"
    usage 'no output' $c $m $i $d $u -- "$BASE/ok"
    usage 'an unknown flag' $c $o $m $i $d $u --retries 3 -- "$BASE/ok"
    usage 'a flag twice' $c $o $m $i $d $u $m -- "$BASE/ok"
    usage 'a flag without its value' $c $o $m $i $d --user-agent
    usage 'no --' $c $o $m $i $d $u "$BASE/ok"
    usage 'two URLs' $c $o $m $i $d $u -- "$BASE/ok" "$BASE/ok"
    usage 'no URL' $c $o $m $i $d $u --
    usage 'version and more' --version $c
    usage http $c $o $m $i $d $u -- "http://127.0.0.1:$PLAIN/ok"
    usage userinfo $c $o $m $i $d $u -- "https://a@127.0.0.1:$GOOD/ok"
    usage query $c $o $m $i $d $u -- "$BASE/ok?q"
    usage fragment $c $o $m $i $d $u -- "$BASE/ok#f"
    usage 'no host' $c $o $m $i $d $u -- "https:///ok"
    usage 'an escape that is no host' $c $o $m $i $d $u -- "https://evil%2Fx.test/ok"
    usage 'not a URL' $c $o $m $i $d $u -- "https://a b/ok"
    usage 'a control character' $c $o $m $i $d --user-agent "$(printf 'a\tb')" -- "$BASE/ok"
    usage 'idle 0' $c $o $m --idle-timeout-ms 0 $d $u -- "$BASE/ok"
    usage 'idle past 2^31' $c $o $m --idle-timeout-ms 2147483648 $d $u -- "$BASE/ok"
    usage 'deadline 0' $c $o $m $i --deadline-ms 0 $u -- "$BASE/ok"
    usage 'a signed cap' $c $o --max-bytes +1000 $i $d $u -- "$BASE/ok"
    usage 'a cap past 2^63' $c $o --max-bytes 9223372036854775808 $i $d $u -- "$BASE/ok"
  }
  [ "$(plain_hits)" = 0 ] || { echo "FAIL usage http: the plain server received a request" >&2; return 1; }
  # The output: a missing directory is an I/O failure; anything already at
  # the path or at PATH.partial - a file, a directory, a dangling link - is
  # left as it was.
  local target="$WORK/missing-parent/out"
  run_helper --contract 1 --output "$target" --max-bytes 1000 --idle-timeout-ms 1000 --deadline-ms 5000 --user-agent gate -- "$BASE/ok"
  [ "$RC" = 2 ] && [ ! -s "$WORK/stdout" ] && [ ! -e "$WORK/missing-parent" ] && one_line || { echo "FAIL missing output directory: exit $RC" >&2; cat "$WORK/stderr" >&2; return 1; }
  count=$((count + 1))
  for p in file directory dangling partial; do
    fresh_dir
    case "$p" in
      file) printf keep > "$OUT"; target="$OUT" ;;
      directory) mkdir "$OUT"; target="$OUT" ;;
      dangling) ln -s "$DIR/nowhere" "$OUT"; target="$OUT" ;;
      partial) printf keep > "$OUT.partial"; target="$OUT.partial" ;;
    esac
    run_helper --contract 1 --output "$OUT" --max-bytes 1000 --idle-timeout-ms 1000 --deadline-ms 5000 --user-agent gate -- "$BASE/ok"
    [ "$RC" = 64 ] && [ ! -s "$WORK/stdout" ] && one_line && grep -q 'exists' "$WORK/stderr" || { echo "FAIL existing output ($p): exit $RC" >&2; cat "$WORK/stderr" >&2; return 1; }
    case "$p" in
      file | partial) [ "$(cat "$target")" = keep ] ;;
      directory) [ -d "$target" ] && [ -z "$(ls -A "$target")" ] ;;
      dangling) [ -L "$target" ] && [ ! -e "$DIR/nowhere" ] ;;
    esac || { echo "FAIL existing output ($p) changed" >&2; return 1; }
    count=$((count + 1))
  done
  # Something put at the path, or at PATH.partial, while the helper waits
  # is not the helper's: left as it was, whether the answer is a 404 or a
  # 200, and never renamed over.
  for p in file directory partial partialdir; do
    for q in status/404 ok; do
      planted "$p" "$q" >"$WORK/planted.log" 2>&1 || { echo "FAIL a $p put at the path during $q" >&2; cat "$WORK/planted.log" >&2; return 1; }
      count=$((count + 1))
    done
  done
  partial_hidden || return 1
  count=$((count + 1))
  partial_hidden kill || return 1
  count=$((count + 1))
}
run_cases
printf 'iyi-fetch contract: %s cases passed\n' "$count"

echo '== mutation proofs: each deleted guard is caught'
ORIGINAL_HELPER="$HELPER"
printf '#!/bin/sh\nexit 0\n' >"$WORK/always-zero"
chmod +x "$WORK/always-zero"
HELPER="$WORK/always-zero"
if case_run ok 0 200 empty yes "$BASE/ok" >"$WORK/always-zero.log" 2>&1; then
  echo 'FAIL gate: always-zero helper passed' >&2; exit 1
fi
echo "    caught: a helper that always exits 0 ($(grep -m1 FAIL "$WORK/always-zero.log"))"

# The mutant built from the sources as prove_mutation left them; 2 when it
# does not build, which proves nothing.
mutant() {
  if ! "$COMPILER" build -o "$WORK/mutant" "$ROOT/tools/iyi-fetch/fetch.iyi" >"$WORK/mutant.log" 2>&1; then
    tail -20 "$WORK/mutant.log"
    return 2
  fi
  HELPER="$WORK/mutant"
}

# 1 only when the mutant does what the guard forbids: the case that names
# the guard, run for the unguarded outcome, passes.
unguarded() {
  mutant || return 2
  if case_run "$@"; then echo "decisive: $1 passed without its guard"; return 1; fi
  return 0
}
plain_reached() {
  mutant || return 2
  case_run 'downgrade followed' 0 200 empty yes "$BASE/downgrade" || return 0
  [ "$(plain_hits)" != 0 ] || return 0
  echo 'decisive: an https:// to http:// redirect reached the plain server'
  return 1
}
# unbounded URL [PROXY]: 1 when a fetch of URL that drips forever, through
# PROXY if given, holds the mutant past 8 s.
unbounded() {
  mutant || return 2
  LIMIT=8
  if [ -n "${2:-}" ]; then export https_proxy="$2"; fi
  case_run 'dripped forever, held' 2 '' 'time|deadline' no "$1" 1000000 1000 1500 && return 0
  [ "$RC" = 124 ] || return 0
  echo "decisive: $1 held the helper past 8 s"
  return 1
}
replaced() {
  mutant || return 2
  planted file ok
}
atomic_broken() {
  mutant || return 2
  # Delay the head past the old one-second sample (master run 49078642376).
  BASE="$BASE/slow" partial_hidden
}
FETCH="$ROOT/tools/iyi-fetch/fetch.iyi"
TLS="$ROOT/src/std/tls.iyi"
X509="$ROOT/src/std/x509.iyi"
HTTP_STD="$ROOT/src/std/http.iyi"
failed=0
prove_mutation 'https only: an http:// URL is fetched' "$FETCH" \
  'return nil unless (url.scheme || "").downcase == "https" && host' 'return nil unless host' -- \
  unguarded 'http fetched' 0 200 empty yes "http://127.0.0.1:$PLAIN/ok" || failed=1
prove_mutation 'host verification: a certificate for another name is accepted' "$TLS" \
  'verified = X509.verify(chain[0], chain[1, chain.size - 1], roots, @name,' 'verified = X509.verify(chain[0], chain[1, chain.size - 1], roots, nil,' -- \
  unguarded 'wrong host accepted' 0 200 empty yes "https://127.0.0.1:$(port wrong_host)/ok" || failed=1
prove_mutation 'chain verification: a certificate no trusted root signed is accepted' "$X509" \
  'problem = signed_error(child, child_at, issuer, search)' 'problem = nil.as(String?)' -- \
  unguarded 'impostor accepted' 0 200 empty yes "https://127.0.0.1:$(port impostor)/ok" || failed=1
prove_mutation 'redirect scheme: an https:// to http:// redirect is followed' "$FETCH" \
  'resolved = secure_url(current.resolve(target))' 'resolved = current.resolve(target)' -- \
  plain_reached || failed=1
prove_mutation 'hop limit: an eleventh redirect is followed' "$FETCH" \
  'if hops >= 10' 'if hops >= 11' -- \
  unguarded 'eleven redirects followed' 0 200 empty yes "$BASE/chain/10" || failed=1
prove_mutation 'size limit: a chunked body past the cap is kept' "$FETCH" \
  'if total > cap' 'if false' -- \
  unguarded 'chunked past the cap kept' 0 200 empty yes "$BASE/chunked/1001" 1000 || failed=1
prove_mutation 'atomic output: the body is written to the output path as it arrives' "$FETCH" \
  'Partial.new(output + ".partial")' 'Partial.new(output)' -- \
  atomic_broken || failed=1
prove_mutation 'deadline: an exchange runs past the deadline' "$HTTP_STD" \
  'conn.deadline_at(until_ns, "read an answer before the request'"'"'s deadline")' 'conn.no_deadline' -- \
  unbounded "$BASE/slow-head" || failed=1
prove_mutation 'deadline: a proxy drips its CONNECT answer past the deadline' "$HTTP_STD" \
  'conn.deadline_at(until_ns, "read the proxy'"'"'s answer before the request'"'"'s deadline") if until_ns > 0_i64' '' -- \
  unbounded "https://slow.test:$GOOD/ok" "http://127.0.0.1:$PROXY" || failed=1
prove_mutation 'no replace: the finished body is renamed over a file put at the path' "$FETCH" \
  'moved = File.rename_new?(partial.path, output)' 'moved = File.rename(partial.path, output)' -- \
  replaced || failed=1
HELPER="$ORIGINAL_HELPER"
[ "$failed" = 0 ] || { echo 'iyi-fetch gate: a deleted guard went unnoticed' >&2; exit 1; }
echo 'iyi-fetch gate: every case held and every deleted guard was caught'
