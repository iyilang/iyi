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

mkdir -p "$WORK/pki"
(
  cd "$WORK/pki"
  printf '[ req ]\ndistinguished_name = dn\nprompt = no\n[ dn ]\nCN = Interop-Root\n[ ca ]\nbasicConstraints = critical,CA:TRUE\nkeyUsage = critical,keyCertSign\n' >ca.cnf
  printf '[ req ]\ndistinguished_name = dn\nprompt = no\n[ dn ]\nCN = localhost\n' >leaf.cnf
  printf 'subjectAltName=DNS:localhost,IP:127.0.0.1\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\n' >leaf.ext
  "$OPENSSL" req -x509 -config ca.cnf -extensions ca -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout ca.key -out ca.pem -days 30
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
  if ! (cd "$dir" && "$binary" </dev/null >"$WORK/$label.bare.out" 2>&1); then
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
  if ! "$WORK/$name" "$WORK/pki" </dev/null >"$WORK/$name.out" 2>&1; then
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
  for phrase in '== GET exact bodies and flow control' '== POST String and IyiIO' '== HEAD metadata' '== client API and conversions'; do
    if ! grep -qF "$phrase" "$WORK/$name.out"; then
      echo "$name missing section: $phrase"
      return 1
    fi
  done
  if ! grep -qE '^16 MiB flow-control blocked frames: [1-9][0-9]*$' "$WORK/$name.out"; then
    echo "$name did not show flow-control credit cycling for the 16 MiB transfer"
    cat "$WORK/$name.out"
    return 1
  fi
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
echo 'ALL CHECKS PASSED'
