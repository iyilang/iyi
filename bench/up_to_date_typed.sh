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
times = []
for _ in range(5):
    start = time.perf_counter()
    result = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
    assert b' is up to date' in result.stdout
    times.append((time.perf_counter() - start) * 1000)
print('unchanged build median: %.2f ms' % statistics.median(times))
PY
