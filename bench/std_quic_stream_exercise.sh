#!/usr/bin/env bash
set -eu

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

"$IYI" build -Diyi_quic_open_count -o "$WORK/stream" "$REPO/bench/std_quic_stream_exercise.iyi" >"$WORK/build.log" 2>&1 || {
  echo 'stream exercise build failed'
  tail -40 "$WORK/build.log"
  exit 1
}
"$WORK/stream" >"$WORK/stream.out" 2>&1 || {
  echo 'stream exercise failed'
  cat "$WORK/stream.out"
  exit 1
}
grep -qF 'ALL CHECKS PASSED' "$WORK/stream.out" || {
  echo 'stream exercise missing pass sentinel'
  exit 1
}
cat "$WORK/stream.out"

mkdir -p "$WORK/broken/std"
python3 - "$REPO/src/std/quic_stream.iyi" "$WORK/broken/std/quic_stream.iyi" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old = 'return QuicError.new("stream data exceeds final size", QuicError::FINAL_SIZE_ERROR) if final_size && last > final_size'
new = 'return QuicError.new("stream data exceeds final size", QuicError::FINAL_SIZE_ERROR) if false'
if source.count(old) != 1:
    raise SystemExit('final-size mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
IYI_PATH="$WORK/broken${PSEP}$IYI_PATH" "$IYI" build -Diyi_quic_open_count -o "$WORK/broken-stream" "$REPO/bench/std_quic_stream_exercise.iyi" >"$WORK/broken-build.log" 2>&1 || {
  echo 'mutated stream build failed'
  tail -40 "$WORK/broken-build.log"
  exit 1
}
if "$WORK/broken-stream" >"$WORK/broken.out" 2>&1; then
  echo 'final-size mutation was accepted'
  exit 1
fi
if ! grep -qF 'failed final size rejects data after FIN' "$WORK/broken.out"; then
  echo 'final-size mutation failed at the wrong assertion'
  cat "$WORK/broken.out"
  exit 1
fi
echo 'final-size mutation rejected at expected assertion'

# Reassembly stays bounded only with the chunk bound, and tiny contiguous
# fragments stay under it only because chunks are joined.
reassembly_mutation() {
  local name="$1" old="$2" new="$3" expected="$4"
  mkdir -p "$WORK/$name/std"
  python3 - "$REPO/src/std/quic_stream.iyi" "$WORK/$name/std/quic_stream.iyi" "$old" "$new" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old, new = sys.argv[3:]
if source.count(old) != 1:
    raise SystemExit('reassembly mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
  IYI_PATH="$WORK/$name${PSEP}$IYI_PATH" "$IYI" build -Diyi_quic_open_count -o "$WORK/$name-stream" "$REPO/bench/std_quic_stream_exercise.iyi" >"$WORK/$name.build.log" 2>&1 || {
    echo "$name mutation build failed"
    tail -40 "$WORK/$name.build.log"
    exit 1
  }
  if "$WORK/$name-stream" >"$WORK/$name.out" 2>&1; then
    echo "$name mutation was accepted"
    exit 1
  fi
  if ! grep -qF "$expected" "$WORK/$name.out"; then
    echo "$name mutation failed at the wrong assertion"
    cat "$WORK/$name.out"
    exit 1
  fi
  echo "$name mutation rejected at expected assertion"
}
reassembly_mutation unbounded-chunks \
  '    return QuicError.new("received data is split into too many pieces", QuicError::INTERNAL_ERROR) if @chunks.size.to_u64 > max_chunks' \
  '    nil' \
  'failed fragmented data was not bounded'
reassembly_mutation unjoined-chunks \
  '    if chunk && chunk.last == position && chunk.held < MERGE' \
  '    if chunk && false' \
  'failed contiguous one-byte fragments were refused'
reassembly_mutation drained-only-chunks \
  '    if chunk && chunk.last == position && chunk.held < MERGE' \
  '    if chunk && chunk.last == position && chunk.remaining < MERGE' \
  'failed a partly read chunk is not grown past its bound'
