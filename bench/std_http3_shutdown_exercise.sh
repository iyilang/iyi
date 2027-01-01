#!/usr/bin/env bash
# Exercise HTTP/3 shutdown and prove both checks reject broken implementations.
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
  if ! "$IYI" build "$@" -o "$WORK/$name.bin" "$REPO/bench/std_http3_shutdown_exercise.iyi" >"$WORK/$name.build" 2>&1; then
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
  for section in 'F10 idle' 'F10 response' 'F17' 'F40' 'F41'; do
    if ! grep -qE "^${section}: .*: PASS$" "$WORK/$name.out"; then
      echo "$name: missing $section PASS"
      cat "$WORK/$name.out"
      return 1
    fi
  done
  grep -qxF 'ALL CHECKS PASSED' "$WORK/$name.out" || return 1
  cat "$WORK/$name.out"
  echo "$name shutdown: PASS"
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

for name in drain admission cap excess; do
  mkdir -p "$WORK/broken-$name/std"
  python3 - "$REPO/src/std/http3.iyi" "$WORK/broken-$name/std/http3.iyi" "$name" <<'PY' || abort "could not create broken $name copy"
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
name = sys.argv[3]
if name == 'drain':
    old = '    while Time.monotonic.total_milliseconds.to_i64 < deadline\n'
    new = '    while false\n'
elif name == 'admission':
    old = '        connection.goaway if @stopping\n'
    new = ''
elif name == 'cap':
    old = '      retire_capped\n'
    new = ''
else:
    old = '        if too_many_streams?(stream.id)\n'
    new = '        if false\n'
if source.count(old) != 1:
    raise SystemExit(name + ' mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
  IYI_PATH="$WORK/broken-$name${PSEP}$IYI_PATH" build "broken-$name" || abort "broken $name build failed"
done
start_job drain negative broken-drain idle 'F10 idle: the client saw the close before a GOAWAY'
start_job admission negative broken-admission admission 'F17: client B was not rejected as unprocessed'
start_job cap negative broken-cap cap 'F40: the client did not see close 0x100'
start_job excess negative broken-excess excess 'F41: the server did not close with H3_EXCESSIVE_LOAD'

status=0
for i in "${!JOBS[@]}"; do
  wait "${PIDS[$i]}" || status=1
  name="${JOBS[$i]}"
  cat "$WORK/$name.log"
done
awk -v start="$START" -v end="$(now)" 'BEGIN { printf "total wall seconds: %.1f\n", end - start }'
if [ "$status" -ne 0 ]; then
  echo 'FAILED: a job above did not pass'
  exit 1
fi
echo 'ALL CHECKS PASSED'
