#!/usr/bin/env bash
# Exercise the self-hosted driver's recorded inputs against real builds.
set -eu
REPO="$(cd "$(dirname "$0")/.." && pwd)"
STAGE1="${STAGE1:-$REPO/.build/iyi-stage1}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/tmp" "$WORK/app"
export TMPDIR="$WORK/tmp" IYI_PATH="${IYI_PATH:-$REPO/src}"
cd "$WORK/app"
printf 'name = "app"\n' > iyi.mod
cat > main.iyi <<'EOF'
import dep
fun main(argc : Int32, argv : Pointer(Pointer(UInt8))) : Int32
  dep_value
end
EOF
printf 'fun dep_value : Int32\n  20\nend\n' > dep.iyi
build() { "$STAGE1" build --prelude=empty -o program main.iyi >"$WORK/build.log" 2>&1; }
rebuilt() {
  build || { cat "$WORK/build.log"; exit 1; }
  if grep -q ' is up to date' "$WORK/build.log"; then
    echo "FAIL: $1 skipped"; exit 1
  fi
  echo "PASS: $1 rebuilt"
}
skipped() {
  build || { cat "$WORK/build.log"; exit 1; }
  grep -q ' is up to date' "$WORK/build.log" || { echo "FAIL: $1 rebuilt"; cat "$WORK/build.log"; exit 1; }
  echo "PASS: $1 skipped"
}
rebuilt initial
skipped unchanged
python3 - "$STAGE1" "$WORK/tmp" <<'PY'
import pathlib, subprocess, sys

cmd = [sys.argv[1], 'build', '--prelude=empty', '-o', 'program', 'main.iyi']
root = pathlib.Path.cwd().resolve()
records = list(pathlib.Path(sys.argv[2]).glob('up-to-date-*'))
if len(records) != 1:
    raise SystemExit('FAIL: expected exactly one build record, found %d' % len(records))
record = records[0]
cases = []
for line in record.read_text().splitlines()[1:]:
    kind, encoded, value = line.split(' ')
    path = pathlib.Path(bytes.fromhex(encoded).decode()).resolve()
    stamp = bytes.fromhex(value).decode()
    if kind != 'f' or not path.is_relative_to(root) or path == root / 'program':
        continue
    if stamp.startswith('file:'):
        cases.append((path, True))
    elif stamp == 'absent' and path.parent.is_dir():
        cases.append((path, False))
if not cases:
    raise SystemExit('FAIL: no fixture inputs recorded')
subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
for path, exists in cases:
    baseline = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
    if b' is up to date' not in baseline.stdout:
        raise SystemExit('FAIL: mutation baseline rebuilt: ' + str(path))
    old = path.read_bytes() if exists else None
    try:
        path.write_bytes(old + b'\n# mutation\n' if exists else b'\n')
        result = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if b' is up to date' in result.stdout:
            raise SystemExit('FAIL: mutation skipped: ' + str(path))
    finally:
        if exists:
            path.write_bytes(old)
        else:
            path.unlink()
    subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
    print('PASS: recorded input mutation:', path.relative_to(root))
PY
printf '\n# source change\n' >> main.iyi
rebuilt source
skipped source-stable
printf '\n# dependency change\n' >> dep.iyi
rebuilt dependency
skipped dependency-stable
printf '\n# manifest change\n' >> iyi.mod
rebuilt manifest
skipped manifest-stable
chmod a-x program
rebuilt output-permissions
skipped permissions-stable
printf x >> program
rebuilt output-content
skipped output-stable
"$STAGE1" build --force --prelude=empty -o program main.iyi >"$WORK/build.log" 2>&1 || { cat "$WORK/build.log"; exit 1; }
! grep -q ' is up to date' "$WORK/build.log" || { echo 'FAIL: force skipped'; exit 1; }
echo 'PASS: force rebuilt'
skipped force-stable
mkdir mods
if build; then echo 'FAIL: workspace mods accepted'; exit 1; fi
grep -q 'workspace mods are not in the self-hosted compiler yet' "$WORK/build.log" || { cat "$WORK/build.log"; exit 1; }
echo 'PASS: workspace mods refused'
rmdir mods
skipped workspace-restored
python3 - "$STAGE1" <<'PY'
import statistics, subprocess, sys, time
cmd = [sys.argv[1], 'build', '--prelude=empty', '-o', 'program', 'main.iyi']
subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
times = []
for _ in range(5):
    start = time.perf_counter()
    result = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
    assert b' is up to date' in result.stdout
    times.append((time.perf_counter() - start) * 1000)
print('unchanged build median: %.2f ms' % statistics.median(times))
PY
