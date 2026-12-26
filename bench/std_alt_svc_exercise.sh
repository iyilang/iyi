#!/usr/bin/env bash
# Exercise Alt-Svc parsing and caching in plain and optimized builds.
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
  if ! "$IYI" build "$@" -o "$WORK/$name" "$REPO/bench/std_alt_svc_exercise.iyi" >"$WORK/$name.build.log" 2>&1; then
    echo "$label: build failed"
    tail -30 "$WORK/$name.build.log"
    status=1
    return 1
  fi
  "$WORK/$name" >"$WORK/$name.out" 2>&1
  local result=$?
  if [ "$result" -ne 0 ]; then
    echo "$label: exited $result"
    tail -30 "$WORK/$name.out"
    status=1
    return 1
  fi
  if ! grep -qF 'ALL CHECKS PASSED' "$WORK/$name.out"; then
    echo "$label: missing pass sentinel"
    status=1
    return 1
  fi
  echo "  $label passed"
}

echo '== Alt-Svc exercise'
build_and_run plain alt-svc-plain || true
for phrase in \
  '== parsing' \
  '== formatting' \
  '== replacement and origin scope' \
  '== freshness and backoff' \
  '== capacity limits'; do
  if ! grep -qF "$phrase" "$WORK/alt-svc-plain.out" 2>/dev/null; then
    echo "  missing section: $phrase"
    status=1
  fi
done
build_and_run release alt-svc-release --release || true

echo '== negative control: ignore max-age'
mkdir -p "$WORK/broken/std"
if ! python3 - "$REPO/src/std/alt_svc.iyi" "$WORK/broken/std/alt_svc.iyi" <<'PY'
import sys
from pathlib import Path
src = Path(sys.argv[1]).read_text()
old = 'seconds = entry.max_age - age'
new = 'seconds = 86400_i64'
if src.count(old) != 1:
    raise SystemExit('max-age mutation site missing or ambiguous')
Path(sys.argv[2]).write_text(src.replace(old, new))
PY
then
  echo '  failed: could not make broken copy'
  status=1
elif ! IYI_PATH="$WORK/broken${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/alt-svc-broken" "$REPO/bench/std_alt_svc_exercise.iyi" >"$WORK/broken.build.log" 2>&1; then
  echo '  failed: broken copy did not compile'
  tail -30 "$WORK/broken.build.log"
  status=1
elif "$WORK/alt-svc-broken" >"$WORK/broken.out" 2>&1; then
  echo '  failed: exercise accepted ignored max-age'
  status=1
elif ! grep -qF 'expired alternative offered' "$WORK/broken.out"; then
  echo '  failed: ignored max-age was rejected at the wrong assertion'
  tail -30 "$WORK/broken.out"
  status=1
else
  echo '  ignored max-age was rejected at the expected assertion'
fi

if [ "$status" -eq 0 ]; then
  echo 'the std/alt_svc exercise holds'
else
  echo 'the std/alt_svc exercise did not hold'
fi
exit "$status"
