#!/usr/bin/env bash
# Exercise Alt-Svc discovery against an iyi TCP origin and HTTP/3 alternative.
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
  printf '[ req ]\ndistinguished_name = dn\nprompt = no\n[ dn ]\nCN = AltSvc-Root\n[ ca ]\nbasicConstraints = critical,CA:TRUE\nkeyUsage = critical,keyCertSign\n' >ca.cnf
  printf '[ req ]\ndistinguished_name = dn\nprompt = no\n[ dn ]\nCN = localhost\n' >leaf.cnf
  printf 'subjectAltName=DNS:localhost,IP:127.0.0.1\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\n' >leaf.ext
  "$OPENSSL" req -x509 -config ca.cnf -extensions ca -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout ca.key -out ca.pem -days 30
  "$OPENSSL" req -new -config leaf.cnf -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout leaf.key -out leaf.csr
  "$OPENSSL" x509 -req -in leaf.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out leaf.pem -days 20 -extfile leaf.ext
  printf 'subjectAltName=DNS:wrong.example\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\n' >wrong.ext
  "$OPENSSL" req -new -config leaf.cnf -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout wrong.key -out wrong.csr
  "$OPENSSL" x509 -req -in wrong.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out wrong.pem -days 20 -extfile wrong.ext
) >"$WORK/pki.log" 2>&1 || {
  echo 'test certificate generation failed'
  cat "$WORK/pki.log"
  exit 1
}

bare_run() {
  local binary="$1" label="$2" dir
  dir="$(mktemp -d "$WORK/bare.XXXXXX")"
  if ! (cd "$dir" && "$binary" </dev/null >"$WORK/$label.bare.out" 2>&1); then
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
  if ! "$IYI" build "$@" -o "$WORK/$name" "$REPO/bench/std_alt_svc_client_exercise.iyi" >"$WORK/$name.build.log" 2>&1; then
    echo "$name build failed"
    tail -50 "$WORK/$name.build.log"
    return 1
  fi
  bare_run "$WORK/$name" "$name" || return 1
  if ! "$WORK/$name" "$WORK/pki" </dev/null >"$WORK/$name.out" 2>&1; then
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
    '== unprocessed request'; do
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
if ! IYI_PATH="$WORK/broken${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/broken-exercise" "$REPO/bench/std_alt_svc_client_exercise.iyi" >"$WORK/broken.build.log" 2>&1; then
  echo 'broken copy did not compile'
  tail -50 "$WORK/broken.build.log"
  exit 1
fi
if "$WORK/broken-exercise" "$WORK/pki" </dev/null >"$WORK/broken.out" 2>&1; then
  echo 'exercise accepted an ignored broken mark'
  exit 1
fi
if ! grep -qF 'broken alternative tried again' "$WORK/broken.out"; then
  echo 'broken copy failed at the wrong assertion'
  cat "$WORK/broken.out"
  exit 1
fi
echo 'ignored broken mark rejected at broken alternative tried again'
echo 'ALL CHECKS PASSED'
