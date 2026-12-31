#!/usr/bin/env bash
# Exercise HTTP/3 session openings and peer unidirectional streams.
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
  if ! "$IYI" build "$@" -o "$WORK/$name" "$REPO/bench/std_http3_session_exercise.iyi" >"$WORK/$name.build.log" 2>&1; then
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

echo '== HTTP/3 session exercise'
build_and_run plain session-plain || true
for phrase in \
  '== request and response messages' \
  '== dynamic QPACK both directions' \
  '== blocked QPACK, acknowledgements and cancellation' \
  '== QPACK decompression error table' \
  '== malformed QPACK section classification' \
  '== unsent QPACK feedback' \
  '== stream and feedback bounds' \
  '== blocked receive teardown' \
  '== request stream error table' \
  '== session lifecycle and GOAWAY' \
  '== openings and SETTINGS exchange' \
  '== control stream error table' \
  '== unidirectional stream error table' \
  '== QPACK streams and sticky failure' \
  '== message rules' \
  '== message size and too-large flags' \
  '== GOAWAY cutoff and processed requests' \
  '== server-wide request admission' \
  '== content-length before refused trailers' \
  '== request rejection and final response' \
  '  max_requests: PASS' \
  '  trailer lengths: PASS' \
  '  final response rejection: PASS'; do
  if ! grep -qF "$phrase" "$WORK/session-plain.out" 2>/dev/null; then
    echo "  missing section: $phrase"
    status=1
  fi
done
grep -E '^  (max_requests|trailer lengths|final response rejection): PASS$' "$WORK/session-plain.out" 2>/dev/null || true
build_and_run release session-release --release || true

echo '== negative control: SETTINGS must be first'
mkdir -p "$WORK/broken/std"
if ! python3 - "$REPO/src/std/http3_session.iyi" "$WORK/broken/std/http3_session.iyi" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old = 'if @peer_settings.nil? && type != Http3Frames::SETTINGS'
new = 'if false && @peer_settings.nil? && type != Http3Frames::SETTINGS'
if source.count(old) != 1:
    raise SystemExit('SETTINGS-first mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
then
  echo '  could not create broken copy'
  status=1
elif ! IYI_PATH="$WORK/broken${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/session-broken" "$REPO/bench/std_http3_session_exercise.iyi" >"$WORK/broken.build.log" 2>&1; then
  echo '  broken copy did not compile'
  tail -30 "$WORK/broken.build.log"
  status=1
elif "$WORK/session-broken" </dev/null >"$WORK/broken.out" 2>&1; then
  echo '  exercise accepted a control stream without SETTINGS'
  status=1
elif ! grep -qF 'control stream without SETTINGS accepted' "$WORK/broken.out"; then
  echo '  broken copy failed at the wrong assertion'
  tail -30 "$WORK/broken.out"
  status=1
else
  echo '  control stream without SETTINGS accepted: rejected as expected'
fi

echo '== negative control: content-length must match DATA'
if ! python3 - "$REPO/src/std/http3_session.iyi" "$WORK/broken/std/http3_session.iyi" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old = 'if expected && !@suppress_body_check && @received != expected'
new = 'if false && expected && !@suppress_body_check && @received != expected'
if source.count(old) != 1:
    raise SystemExit('content-length mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
then
  echo '  could not create broken copy'
  status=1
elif ! IYI_PATH="$WORK/broken${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/length-broken" "$REPO/bench/std_http3_session_exercise.iyi" >"$WORK/length-broken.build.log" 2>&1; then
  echo '  broken copy did not compile'
  tail -30 "$WORK/length-broken.build.log"
  status=1
elif "$WORK/length-broken" </dev/null >"$WORK/length-broken.out" 2>&1; then
  echo '  exercise accepted mismatched content-length'
  status=1
elif ! grep -qF 'content-length 10 with 9 bytes accepted' "$WORK/length-broken.out"; then
  echo '  broken copy failed at the wrong assertion'
  tail -30 "$WORK/length-broken.out"
  status=1
else
  echo '  content-length 10 with 9 bytes accepted: rejected as expected'
fi

negative_control() {
  local label="$1" old="$2" replacement="$3" expected="$4" count="$5"
  echo "== negative control: $label"
  if ! python3 - "$REPO/src/std/http3_session.iyi" "$WORK/broken/std/http3_session.iyi" "$old" "$replacement" "$count" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old = sys.argv[3].replace("\\n", "\n")
new = sys.argv[4].replace("\\n", "\n")
if source.count(old) != int(sys.argv[5]):
    raise SystemExit("mutation site missing or ambiguous")
Path(sys.argv[2]).write_text(source.replace(old, new, 1))
PY
  then
    echo "  $label: could not create broken copy"
    status=1
  elif ! IYI_PATH="$WORK/broken${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/safety-broken" "$REPO/bench/std_http3_session_exercise.iyi" >"$WORK/safety.build.log" 2>&1; then
    echo "  $label: broken copy did not compile"
    tail -30 "$WORK/safety.build.log"
    status=1
  elif "$WORK/safety-broken" </dev/null >"$WORK/safety.out" 2>&1; then
    echo "  $label: broken behavior was accepted"
    status=1
  elif ! grep -qF "$expected" "$WORK/safety.out"; then
    echo "  $label: failed at the wrong assertion"
    tail -30 "$WORK/safety.out"
    status=1
  else
    echo "  $expected: rejected as expected"
  fi
}

negative_control 'decoder byte budget' \
  'if @decoder_pending.size + count > MAX_PENDING' \
  'if false && @decoder_pending.size + count > MAX_PENDING' \
  'decoder feedback budget bypassed' 1
negative_control 'coalesced increments' \
  '@decoder_increment = next_increment' \
  '@decoder_increment = next_increment\n        flush_decoder_increment' \
  'insert increments were not coalesced' 1
negative_control 'encoder byte budget' \
  'if cost > available - total' \
  'if false && cost > available - total' \
  'encoder instruction budget bypassed' 1
negative_control 'reset statistics buckets' \
  'bucket = Http3Stats.error_bucket(code)' \
  'bucket = code' \
  'unknown reset codes were retained' 2
negative_control 'unknown stream retirement' \
  '@streams.delete(id) if refused.is_a?(Http3Abandon)' \
  '@streams.delete(id) if false && refused.is_a?(Http3Abandon)' \
  'unknown streams were retained' 1
negative_control 'blocked receive teardown' \
  'if message && message.stop_receiving(code, remote)' \
  'if false && message && message.stop_receiving(code, remote)' \
  'blocked stream retained input after reset' 1
negative_control 'unsent encoder feedback' \
  '@encoder.feed_decoder_stream(data, @encoder_handed_inserts)' \
  '@encoder.feed_decoder_stream(data)' \
  'unsent insert increment accepted' 1
negative_control 'host and authority equality' \
  'return "host differs from :authority" if authority && !ascii_equal?(host, authority)' \
  'return "host differs from :authority" if false && authority && !ascii_equal?(host, authority)' \
  'host differing from :authority accepted' 1
negative_control 'DATA past content-length' \
  'return stream_error(Http3Error::MESSAGE_ERROR, "DATA past content-length") if event.length > remaining' \
  'return stream_error(Http3Error::MESSAGE_ERROR, "DATA past content-length") if false && event.length > remaining' \
  'DATA past content-length not refused at its frame' 1
negative_control 'host count' \
  'return "host twice" if host_count > 1' \
  'return "host twice" if false && host_count > 1' \
  'host twice accepted' 1
negative_control 'server-wide max_requests' \
  'if @stats.in_flight >= @settings.max_requests.to_i64' \
  'if false && @stats.in_flight >= @settings.max_requests.to_i64' \
  'max_requests: the third request was not refused' 1
negative_control 'content-length before trailers' \
  'if @phase == 1 && expected && !@suppress_body_check && @received != expected' \
  'if false && @phase == 1 && expected && !@suppress_body_check && @received != expected' \
  'trailer after short body: no MESSAGE_ERROR' 1
negative_control 'request rejection after final response' \
  'remote && code == Http3Error::REQUEST_REJECTED && !@final_seen' \
  'remote && code == Http3Error::REQUEST_REJECTED' \
  'reset after final head incorrectly marked unprocessed' 1

echo '== negative control: malformed QPACK error scope'
cp "$REPO/src/std/http3_session.iyi" "$WORK/broken/std/http3_session.iyi"
if ! python3 - "$REPO/src/std/qpack.iyi" "$WORK/broken/std/qpack.iyi" <<'PY'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
old = 'QpackError.new(QpackError::DECOMPRESSION_FAILED, status == 0 ? "Truncated field section" : "Invalid field section integer or length")'
new = 'QpackError.new(QpackError::DECOMPRESSION_FAILED, status == 0 ? "Truncated field section" : "Invalid field section integer or length", status != 0)'
if source.count(old) != 1:
    raise SystemExit("malformed QPACK mutation site missing or ambiguous")
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
then
  echo '  malformed QPACK: could not create broken copy'
  status=1
elif ! IYI_PATH="$WORK/broken${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/qpack-scope-broken" "$REPO/bench/std_http3_session_exercise.iyi" >"$WORK/qpack-scope.build.log" 2>&1; then
  echo '  malformed QPACK: broken copy did not compile'
  tail -30 "$WORK/qpack-scope.build.log"
  status=1
elif "$WORK/qpack-scope-broken" </dev/null >"$WORK/qpack-scope.out" 2>&1; then
  echo '  malformed QPACK: broken behavior was accepted'
  status=1
elif ! grep -qF 'malformed field integer was not a connection error' "$WORK/qpack-scope.out"; then
  echo '  malformed QPACK: failed at the wrong assertion'
  tail -30 "$WORK/qpack-scope.out"
  status=1
else
  echo '  malformed field integer was not a connection error: rejected as expected'
fi
rm -f "$WORK/broken/std/qpack.iyi"

refuses_limit() {
  local label="$1" name="$2" body="$3"
  printf 'module main\nimport std/http3_frame::{Http3FrameReader}\nimport std/http3_session::{Http3Settings, Http3Session}\n%s\n' "$body" >"$WORK/$name.iyi"
  if ! "$IYI" build -o "$WORK/$name" "$WORK/$name.iyi" >"$WORK/$name.build.log" 2>&1; then
    echo "  $label: fixture did not compile"
    tail -20 "$WORK/$name.build.log"
    status=1
  elif "$WORK/$name" >"$WORK/$name.out" 2>&1; then
    echo "  $label: invalid limit was accepted"
    status=1
  elif ! grep -qF 'HTTP/3 frame limit exceeds 16 MiB' "$WORK/$name.out"; then
    echo "  $label: wrong refusal"
    tail -20 "$WORK/$name.out"
    status=1
  else
    echo "  $label: invalid limit rejected"
  fi
}
echo '== construction limit refusals'
refuses_limit 'session field limit' limit-session 's = Http3Settings.new; s.max_field_section_size = 16777217_u64; Http3Session.new(false, s)'
refuses_limit 'reader header limit' limit-header 'Http3FrameReader.new(16777217_u64)'
refuses_limit 'reader control limit' limit-control 'Http3FrameReader.new(65536_u64, 16777217_u64)'

if [ "$status" -eq 0 ]; then
  echo 'the std/http3_session exercise holds'
else
  echo 'the std/http3_session exercise did not hold'
fi
exit "$status"
