#!/usr/bin/env bash
# Exercise the HTTP/3 frame codec and streaming reader.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
IYI="${IYI:-$REPO/bin/iyi}"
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
status=0

build_and_run() {
  local label="$1" name="$2"
  shift 2
  if ! "$IYI" build "$@" -o "$WORK/$name" "$REPO/bench/std_http3_frame_exercise.iyi" >"$WORK/$name.build.log" 2>&1; then
    echo "  $label: build failed"
    tail -30 "$WORK/$name.build.log"
    status=1
    return 1
  fi
  if ! "$WORK/$name" </dev/null >"$WORK/$name.out" 2>&1; then
    echo "  $label: exercise failed"
    tail -30 "$WORK/$name.out"
    status=1
    return 1
  fi
  if ! grep -qF 'ALL CHECKS PASSED' "$WORK/$name.out"; then
    echo "  $label: missing pass sentinel"
    status=1
    return 1
  fi
  echo "  $label passed"
}

echo '== HTTP/3 frame exercise'
build_and_run plain frame-plain || true
for phrase in \
  '== known-answer frames' \
  '== reserved and HTTP/2 identifiers' \
  '== SETTINGS decoding' \
  '== identifier and varint boundaries' \
  '== incremental frame reader'; do
  if ! grep -qF "$phrase" "$WORK/frame-plain.out" 2>/dev/null; then
    echo "  missing section: $phrase"
    status=1
  fi
done
build_and_run release frame-release --release || true

echo '== negative control: reserved identifier arithmetic'
mkdir -p "$WORK/broken/std"
if ! python3 - "$REPO/src/std/http3_frame.iyi" "$WORK/broken/std/http3_frame.iyi" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old = '(value - 0x21_u64) % 0x1f_u64'
new = '(value - 0x21_u64) % 0x1e_u64'
if source.count(old) != 1:
    raise SystemExit('reserved identifier mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
then
  echo '  could not create broken copy'
  status=1
elif ! IYI_PATH="$WORK/broken${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/frame-broken" "$REPO/bench/std_http3_frame_exercise.iyi" >"$WORK/broken.build.log" 2>&1; then
  echo '  broken copy did not compile'
  tail -30 "$WORK/broken.build.log"
  status=1
elif "$WORK/frame-broken" </dev/null >"$WORK/broken.out" 2>&1; then
  echo '  exercise accepted the broken reserved identifier'
  status=1
elif ! grep -qF 'reserved identifier 0x40 not recognised' "$WORK/broken.out"; then
  echo '  broken copy failed at the wrong assertion'
  tail -30 "$WORK/broken.out"
  status=1
else
  echo '  reserved identifier 0x40 not recognised: rejected as expected'
fi

echo '== aioquic interoperability'
QUIC_PYTHON="${QUIC_PYTHON:-python3}"
if ! command -v "$QUIC_PYTHON" >/dev/null 2>&1 || ! "$QUIC_PYTHON" -c 'import aioquic' >/dev/null 2>&1; then
  echo "  skipped: $QUIC_PYTHON cannot import aioquic"
  if [ "${QUIC_REQUIRE_PEER:-0}" = 1 ]; then
    echo '  aioquic is required'
    status=1
  fi
elif [ ! -x "$WORK/frame-plain" ]; then
  echo '  interoperability driver was not built'
  status=1
elif ! "$QUIC_PYTHON" - "$WORK/frame-plain" <<'PY'
import random
import subprocess
import sys

import aioquic
from aioquic.buffer import Buffer
from aioquic.h3.connection import encode_frame, parse_settings

print(f'  aioquic {aioquic.__version__}')

def varint(n):
    b = Buffer(capacity=8)
    b.push_uint_var(n)
    return b.data

vectors = [
    (0, b'hi', '00026869'),
    (7, varint(8), '070108'),
    (13, varint(64), '0d024040'),
    (4, bytes.fromhex('01500006800100000710'), '040a01500006800100000710'),
    (0x40, b'', '404000'),
]
for frame_type, payload, expected in vectors:
    if encode_frame(frame_type, payload).hex() != expected:
        raise AssertionError(f'aioquic frame vector {frame_type:x}')
if parse_settings(vectors[3][1]) != {1: 4096, 6: 65536, 7: 16}:
    raise AssertionError('aioquic default settings vector')

proc = subprocess.Popen([sys.argv[1]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
try:
    while True:
        line = proc.stdout.readline()
        if not line:
            raise AssertionError('iyi driver exited before sentinel')
        if line.strip() == 'ALL CHECKS PASSED':
            break
    rng = random.Random(9114)
    ids = [1, 6, 7, 0x21, 0x40, 0x5f, 0x22, 0xf0700, 0x70000000]
    edges = [0, 63, 64, 16383, 16384, (1 << 30) - 1, 1 << 30, (1 << 62) - 1]
    for case in range(200):
        chosen = rng.sample(ids, rng.randrange(len(ids) + 1))
        pairs = [(ident, rng.choice(edges) if rng.randrange(2) else rng.randrange(1 << 62)) for ident in chosen]
        payload = b''.join(varint(ident) + varint(value) for ident, value in pairs)
        parsed = parse_settings(payload)
        if parsed != dict(pairs):
            raise AssertionError(f'aioquic settings parse {case}')
        command = 'settings' + ''.join(f' {ident} {value}' for ident, value in pairs)
        proc.stdin.write(command + '\n')
        proc.stdin.flush()
        answer = proc.stdout.readline().strip()
        expected = 'S ' + encode_frame(4, payload).hex()
        if answer != expected:
            raise AssertionError(f'iyi settings encode {case}: {answer} != {expected}')
        proc.stdin.write('read ' + (payload.hex() or '-') + '\n')
        proc.stdin.flush()
        answer = proc.stdout.readline().strip()
        expected = 'R {} {} {} {}'.format(
            parsed.get(1, 0), parsed.get(6, '-'), parsed.get(7, 0),
            sum(ident not in (1, 6, 7) for ident in parsed),
        )
        if answer != expected:
            raise AssertionError(f'iyi settings decode {case}: {answer} != {expected}')
    proc.stdin.close()
    if proc.wait() != 0:
        raise AssertionError('iyi driver failed')
finally:
    if proc.poll() is None:
        proc.kill()
        proc.wait()
print('  vectors and 200 seeded SETTINGS payloads passed')
PY
then
  echo '  aioquic interoperability failed'
  status=1
else
  echo '  aioquic interoperability passed'
fi

if [ "$status" -eq 0 ]; then
  echo 'the std/http3_frame exercise holds'
else
  echo 'the std/http3_frame exercise did not hold'
fi
exit "$status"
