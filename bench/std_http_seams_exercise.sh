#!/usr/bin/env bash
# Exercise the std/http pieces, sink and field seams.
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
  if ! "$IYI" build "$@" -o "$WORK/$name" "$REPO/bench/std_http_seams_exercise.iyi" >"$WORK/$name.build.log" 2>&1; then
    echo "  $label: build failed"
    tail -20 "$WORK/$name.build.log"
    status=1
    return 1
  fi
  if ! "$WORK/$name" >"$WORK/$name.out" 2>&1; then
    echo "  $label: exercise failed"
    tail -20 "$WORK/$name.out"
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

echo '== HTTP seam exercise'
build_and_run plain http-seams-plain || true
for phrase in \
  '== pieces and limits' \
  '== pieces remember a socket error' \
  '== sink and writer' \
  '== HTTP field delegation'; do
  if ! grep -qF "$phrase" "$WORK/http-seams-plain.out" 2>/dev/null; then
    echo "  missing section: $phrase"
    status=1
  fi
done
build_and_run release http-seams-release --release || true

# H2Connection is private. Export it only in a scratch copy to compare the
# public seams with the unchanged helper implementations on the same cases.
echo '== comparison with HTTP/2 field helpers'
mkdir -p "$WORK/reference/std"
if ! python3 - "$REPO/src/std/http.iyi" "$REPO/bench/std_http_seams_exercise.iyi" "$WORK/reference/std/http.iyi" "$WORK/reference.iyi" <<'PY'
import sys
from pathlib import Path

module = Path(sys.argv[1]).read_text()
old = '\nclass H2Connection\n'
if module.count(old) != 1:
    raise SystemExit('H2Connection declaration missing or ambiguous')
Path(sys.argv[3]).write_text(module.replace(old, '\npub class H2Connection\n', 1))

program = Path(sys.argv[2]).read_text()
anchor = '  check(HTTPFields.answer_status(fields) == statuses[i], "answer fields #{i}")\n'
comparison = '''  check(HTTPFields.request_flaw(fields) == Std::Http::H2Connection.request_flaw(fields), "request helper differs #{i}")
  check(HTTPFields.answer_status(fields) == Std::Http::H2Connection.answer_status(fields), "status helper differs #{i}")
  original_headers = {} of String => String
  public_headers = {} of String => String
  fields.each do |field|
    check(HTTPFields.field_flaw(field) == Std::Http::H2Connection.field_flaw(field), "field helper differs #{i}")
    check(HTTPFields.connection_specific?(field.name) == Std::Http::H2Connection.connection_specific?(field.name), "connection helper differs #{i}")
    check(HTTPFields.field(fields, field.name) == Std::Http::H2Connection.field(fields, field.name), "lookup helper differs #{i}")
    Std::Http::H2Connection.join(original_headers, field.name, field.value)
    HTTPFields.join(public_headers, field.name, field.value)
  end
  check(HTTPFields.field(fields, "absent") == Std::Http::H2Connection.field(fields, "absent"), "missing field helper differs #{i}")
  check(original_headers == public_headers, "join helper differs #{i}")
'''
if program.count(anchor) != 1:
    raise SystemExit('field comparison insertion point missing or ambiguous')
program = program.replace(anchor, anchor + comparison, 1)
anchor = 'answer = HTTPFields.answer_fields(response, 5_i64, false)\n'
if program.count(anchor) != 1:
    raise SystemExit('answer comparison insertion point missing or ambiguous')
program = program.replace(anchor, anchor + 'fields_same(Std::Http::H2Connection.answer_fields(response, 5_i64, false), answer, "answer field helper")\n', 1)
Path(sys.argv[4]).write_text(program)
PY
then
  echo '  failed: could not prepare comparison'
  status=1
elif ! IYI_PATH="$WORK/reference${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/reference-bin" "$WORK/reference.iyi" >"$WORK/reference.build.log" 2>&1; then
  echo '  failed: comparison did not compile'
  tail -20 "$WORK/reference.build.log"
  status=1
elif ! "$WORK/reference-bin" >"$WORK/reference.out" 2>&1 || ! grep -qF 'ALL CHECKS PASSED' "$WORK/reference.out"; then
  echo '  failed: field helpers differ'
  tail -20 "$WORK/reference.out"
  status=1
else
  echo '  field helpers match HTTP/2 on all cases'
fi

echo '== negative control: pieces past the limit'
mkdir -p "$WORK/broken/std"
if ! python3 - "$REPO/src/std/http.iyi" "$WORK/broken/std/http.iyi" <<'PY'
import sys
from pathlib import Path
src = Path(sys.argv[1]).read_text()
old = '      if @limit < @total\n'
new = '      if false\n'
if src.count(old) != 1:
    raise SystemExit('pieces limit mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(src.replace(old, new))
PY
then
  echo '  failed: could not make the broken copy'
  status=1
elif ! IYI_PATH="$WORK/broken${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/http-seams-broken" "$REPO/bench/std_http_seams_exercise.iyi" >"$WORK/broken.build.log" 2>&1; then
  echo '  failed: broken copy did not compile'
  tail -20 "$WORK/broken.build.log"
  status=1
elif "$WORK/http-seams-broken" >"$WORK/broken.out" 2>&1; then
  echo '  failed: exercise accepted pieces past the limit'
  status=1
elif ! grep -qF 'pieces past the limit accepted' "$WORK/broken.out"; then
  echo '  failed: broken copy failed at the wrong assertion'
  tail -20 "$WORK/broken.out"
  status=1
else
  echo '  altered limit was rejected at the expected assertion'
fi

if [ "$status" -eq 0 ]; then
  echo 'the std/http seams exercise holds'
else
  echo 'the std/http seams exercise did not hold'
fi
exit "$status"
