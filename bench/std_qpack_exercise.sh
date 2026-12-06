#!/usr/bin/env bash
# Exercise RFC 9204 QPACK in plain and optimized builds.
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
  if ! "$IYI" build "$@" -o "$WORK/$name" "$REPO/bench/std_qpack_exercise.iyi" >"$WORK/$name.build.log" 2>&1; then
    echo "$label: build failed"
    tail -20 "$WORK/$name.build.log"
    status=1
    return 1
  fi
  "$WORK/$name" >"$WORK/$name.out" 2>&1
  local result=$?
  if [ "$result" -ne 0 ]; then
    echo "$label: exited $result"
    tail -20 "$WORK/$name.out"
    status=1
    return 1
  fi
  if ! grep -qF 'ALL CHECKS PASSED' "$WORK/$name.out"; then
    echo "$label: missing pass sentinel"
    status=1
    return 1
  fi
  echo "  $label passed"
  return 0
}

echo '== QPACK exercise'
build_and_run plain qpack-plain || true
for phrase in \
  '== primitives: N-bit prefix strings and 62-bit integers' \
  '== static table (Appendix A, 99 entries)' \
  '== Appendix B, decoder side' \
  '== Appendix B, encoder side' \
  '== required insert count wraps (4.5.1.1)' \
  '== Base, post-Base and invalid references' \
  '== fragmented encoder and decoder streams' \
  '== blocked streams' \
  '== eviction, references and capacity' \
  '== encoder blocking budget' \
  '== decoder instructions the encoder refuses' \
  '== field section size limit' \
  '== loopback round trip'; do
  if ! grep -qF "$phrase" "$WORK/qpack-plain.out" 2>/dev/null; then
    echo "  missing section: $phrase"
    status=1
  fi
done
build_and_run release qpack-release --release || true

PY=""
for candidate in python3 python; do
  if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import sys' >/dev/null 2>&1; then
    PY="$candidate"
    break
  fi
done

echo '== negative control: altered static field value'
if [ -z "$PY" ]; then
  echo '  failed: Python is required to make the broken copy'
  status=1
else
  mkdir -p "$WORK/broken/std"
  if ! "$PY" - "$REPO/src/std/qpack.iyi" "$WORK/broken/std/qpack.iyi" <<'PY'
import sys
from pathlib import Path
src = Path(sys.argv[1]).read_text()
old = 'HeaderField.new("content-type", "text/html; charset=utf-8")'
new = 'HeaderField.new("content-type", "text/html;charset=utf-8")'
if src.count(old) != 1:
    raise SystemExit('static field mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(src.replace(old, new))
PY
  then
    echo '  failed: could not make the broken copy'
    status=1
  elif ! IYI_PATH="$WORK/broken${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/qpack-broken" "$REPO/bench/std_qpack_exercise.iyi" >"$WORK/broken.build.log" 2>&1; then
    echo '  failed: broken copy did not compile'
    tail -20 "$WORK/broken.build.log"
    status=1
  elif "$WORK/qpack-broken" >"$WORK/broken.out" 2>&1; then
    echo '  failed: exercise accepted the corrupted field value'
    status=1
  elif ! grep -qF 'static table RFC fingerprint' "$WORK/broken.out"; then
    echo '  failed: corrupted field value was rejected at the wrong assertion'
    tail -20 "$WORK/broken.out"
    status=1
  else
    echo '  altered field value was rejected at the expected assertion'
  fi
fi

echo '== API argument refusals'
refuses() {
  local label="$1" name="$2" phrase="$3" program="$4"
  printf 'module main\nimport std/slice::{Bytes}\nimport std/qpack::{Encoder, Decoder}\n%s\n' "$program" >"$WORK/$name.iyi"
  if ! "$IYI" build -o "$WORK/$name" "$WORK/$name.iyi" >"$WORK/$name.build.log" 2>&1; then
    echo "  $label: program did not compile"
    tail -10 "$WORK/$name.build.log"
    status=1
  elif "$WORK/$name" >"$WORK/$name.out" 2>&1; then
    echo "  $label: input was accepted"
    status=1
  elif ! grep -qF "$phrase" "$WORK/$name.out"; then
    echo "  $label: refused for a different reason"
    tail -10 "$WORK/$name.out"
    status=1
  else
    echo "  $label was refused"
  fi
}
refuses 'decoder maximum above 2^30' decoder-over \
  'QPACK maximum table capacity exceeds 2^30' 'Decoder.new(1073741825_u64)'
refuses 'encoder maximum above 2^30' encoder-over \
  'QPACK maximum table capacity exceeds 2^30' 'Encoder.new(1073741825_u64)'
refuses 'second blocked section on one stream' duplicate-blocked \
  'QPACK stream already has a blocked section' \
  'd = Decoder.new(220_u64, 1_u64)
b = Bytes.new(4) { |i| [0x03_u8, 0x81_u8, 0x10_u8, 0x11_u8][i] }
d.decode_section(4_u64, b)
d.decode_section(4_u64, b)'

echo '== pylsqpack interoperability'
QPACK_PYTHON="${QPACK_PYTHON:-python3}"
if ! command -v "$QPACK_PYTHON" >/dev/null 2>&1 || ! "$QPACK_PYTHON" -c 'import pylsqpack' >/dev/null 2>&1; then
  echo "  skipped: $QPACK_PYTHON cannot import pylsqpack"
elif ! "$IYI" build -o "$WORK/qpack-interop" "$REPO/bench/fixtures/qpack_interop.iyi" >"$WORK/interop.build.log" 2>&1; then
  echo '  interoperability driver build failed'
  tail -20 "$WORK/interop.build.log"
  status=1
elif ! "$QPACK_PYTHON" "$REPO/bench/fixtures/qpack_interop.py" "$WORK/qpack-interop"; then
  echo '  interoperability check failed'
  status=1
else
  echo '  interoperability check passed'
fi

if [ "$status" -eq 0 ]; then
  echo 'the std/qpack exercise holds'
else
  echo 'the std/qpack exercise did not hold'
fi
exit "$status"
