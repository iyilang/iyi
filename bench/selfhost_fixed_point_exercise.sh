#!/usr/bin/env bash
# selfhost_fixed_point: does the iyi-written compiler reach a fixed point when it compiles itself?
#
#   stage one    the hosted compiler (bin/iyi build) builds src/compiler/tools/compile_native.iyi
#   stage two    stage one builds the same source (--pipeline typed --prelude)
#   stage three  stage two builds the same source again
#
# Stage two and stage three must be byte-identical. Every stage runs with the same source path (a symlink to this
# checkout at a fixed path, IYI_FP_SRC, default <work>/src), the same working directory and the same IYI_PATH, and
# stages two and three write the same output basename (in different directories): the darwin linker embeds the
# output's basename as the ad-hoc signature's identifier, and the UUID hashes the header that holds the signature's
# size, so a different name alone changes the bytes.
#
# For each stage it prints the phase reached, the peak RSS and the wall time. Afterwards, informational and not part
# of the verdict: stage one and stage two each build every samples/iyi/*.iyi (the same basename per sample), and the
# script reports which samples stage one builds and whether stage two's executable is byte-identical to stage one's
# (IYI_FP_SAMPLES=0 skips this).
#
# A self-host gate (bench/selfhost_gates.sh runs it in one shard on each host). It builds and runs darwin arm64
# executables, so it measures on macOS arm64 only; every other host reports itself host-limited and exits 0.
# Stages two and three are the build of the compile_native root that bench/selfhost_pipeline_exercise.sh makes, and
# take its memory rule: a host with less than SELFHOST_PIPELINE_ROOT_MIN_GB (12) GB skips them and exits 0. On tmac
# (16 GB) at b25822e45 the stages peaked at 2.24, 3.23 and 3.54 GiB and the gate took 175 s, the samples included;
# the project's Macs run it, and GitHub's 7 GB macos-15 skips it.
#
#   bash bench/selfhost_fixed_point_exercise.sh
#
# Environment:
#   IYI_FP_SRC=<path>    the fixed source path, a symlink to this checkout (default <work>/src)
#   IYI_FP_WORK=<dir>    where the stages and samples are written, emptied first and kept (default: a fresh temporary
#                        directory, removed at exit)
#   IYI_FP_SAMPLES=0     skip the samples comparison
#
# Exit status: 0 when stage two and stage three are byte-identical, or on a host that skips them; 1 when they differ
# (the first differing offsets, and the `llvm-objdump -h` and `llvm-nm -n` diffs, are printed); 2 for a setup
# failure, including a stage that does not build.
set -u
export LC_ALL=C

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
. "$REPO/bench/lib/host.sh" || exit 2
require_test_host || exit 2
if [ "$HOST_ID" != darwin-arm64 ]; then
  host_limited "selfhost_fixed_point: stages two and three are darwin arm64 executables; they build and run on macOS arm64 only"
  exit 0
fi
ROOT_MIN_GB="${SELFHOST_PIPELINE_ROOT_MIN_GB:-12}"
HOST_GB="$({ /usr/sbin/sysctl -n hw.memsize 2>/dev/null || sysctl -n hw.memsize; } | awk '{printf "%.0f", int($1 / 1073741824)}')"
case "$HOST_GB:$ROOT_MIN_GB" in
  *[!0-9:]*|:*|*:) echo "selfhost_fixed_point: cannot determine valid host or required memory in GB"; exit 2 ;;
esac
if [ "$HOST_GB" -lt "$ROOT_MIN_GB" ]; then
  echo "SKIPPED by host: the stages build src/compiler/tools/compile_native.iyi, which needs $ROOT_MIN_GB GB; this host has $HOST_GB GB"
  exit 0
fi
ROOT=src/compiler/tools/compile_native.iyi
NAME=iyi-compile-native

setup_fail() { echo "selfhost_fixed_point: SETUP FAILURE: $*"; exit 2; }

if [ -n "${IYI_FP_WORK:-}" ]; then
  WORK="$IYI_FP_WORK"
  rm -rf "$WORK" && mkdir -p "$WORK" || setup_fail "cannot create $WORK"
else
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-fp.XXXXXX")" || setup_fail "cannot create a temporary directory"
  trap 'rm -rf "$WORK"' EXIT
fi
SRC="${IYI_FP_SRC:-$WORK/src}"
[ -x "$REPO/bin/iyi" ] || setup_fail "$REPO/bin/iyi is not built (make iyi)"
[ -f "$REPO/$ROOT" ] || setup_fail "$REPO/$ROOT is missing"
if [ -e "$SRC" ] && [ ! -L "$SRC" ]; then
  setup_fail "$SRC exists and is not a symlink"
fi
ln -sfn "$REPO" "$SRC" || setup_fail "cannot link $SRC to $REPO"
cd "$SRC" || setup_fail "cannot enter $SRC"
export IYI_PATH="$SRC/src"
mkdir -p "$WORK/s1" "$WORK/s2" "$WORK/s3" || setup_fail "cannot create $WORK"

md5_of() { if command -v md5 >/dev/null 2>&1; then md5 -q "$1"; else md5sum "$1" | awk '{print $1}'; fi; }
# rss_mb TIMELOG / wall_s TIMELOG: from the `/usr/bin/time -l` lines at the end of TIMELOG (macOS reports bytes).
rss_mb() { awk '/maximum resident set size/ { r = int($1 / 1048576) } END { print (r == "" ? "?" : r) }' "$1"; }
wall_s() { awk '$2 == "real" && $4 == "user" { w = $1 } END { print (w == "" ? "?" : w) }' "$1"; }
phase_of() { awk '/^reached:/ { r = $2 } END { print (r == "" ? "none" : r) }' "$1"; }

echo "== selfhost fixed point: $(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo '?') on $(uname -sm), source $SRC -> $REPO"
echo "   IYI_PATH=$IYI_PATH, work $WORK"

# stage N TOOL: build stage N of the compiler with TOOL (the hosted compiler for stage one).
stage() {
  local n=$1 tool=$2 out="$WORK/s$1/$NAME" log="$WORK/s$1.log" rc phase
  if [ "$n" = 1 ]; then
    /usr/bin/time -l "$tool" build -o "$out" "$ROOT" >"$log" 2>&1
    rc=$?
    phase=$([ "$rc" = 0 ] && [ -x "$out" ] && echo "built (hosted)" || echo "failed (hosted)")
  else
    /usr/bin/time -l "$tool" "$ROOT" -o "$out" --pipeline typed --prelude --probe-phase >"$WORK/s$n.probe" 2>"$log"
    rc=$?
    phase=$(phase_of "$WORK/s$n.probe")
  fi
  printf "stage %s: rc=%s phase=%s peak_rss=%s MB time=%s s md5=%s\n" "$n" "$rc" "$phase" "$(rss_mb "$log")" "$(wall_s "$log")" \
    "$([ -f "$out" ] && md5_of "$out" || echo none)"
  if [ "$rc" != 0 ] || [ ! -x "$out" ]; then
    tail -20 "$log"
    setup_fail "stage $n did not build (log $log)"
  fi
}

stage 1 "$REPO/bin/iyi"
stage 2 "$WORK/s1/$NAME"
stage 3 "$WORK/s2/$NAME"

S2="$WORK/s2/$NAME"; S3="$WORK/s3/$NAME"
verdict=0
if cmp -s "$S2" "$S3"; then
  echo "FIXED POINT: stage two and stage three are byte-identical ($(wc -c <"$S2" | tr -d ' ') bytes, md5 $(md5_of "$S2"))"
else
  verdict=1
  echo "NO FIXED POINT: stage two and stage three differ"
  echo "  sizes: stage two $(wc -c <"$S2" | tr -d ' '), stage three $(wc -c <"$S3" | tr -d ' ') bytes"
  cmp -l "$S2" "$S3" 2>/dev/null >"$WORK/cmp.txt"
  echo "  differing bytes: $(wc -l <"$WORK/cmp.txt" | tr -d ' ') (cmp -l; a size difference counts only the common prefix)"
  echo "  first differing offsets (0-based, hex: stage two byte, stage three byte):"
  head -16 "$WORK/cmp.txt" | awk 'function oct(s,  v, i) { v = 0; for (i = 1; i <= length(s); i++) v = v * 8 + substr(s, i, 1); return v }
    { printf "    0x%08x: %02x %02x\n", $1 - 1, oct($2), oct($3) }'
  tool_path() { # tool_path NAME: the LLVM tool from LLVM_CONFIG's bindir, PATH, Homebrew's LLVM or Xcode
    local t
    if [ -n "${LLVM_CONFIG:-}" ] && t="$("$LLVM_CONFIG" --bindir 2>/dev/null)/$1" && [ -x "$t" ]; then echo "$t"; return; fi
    command -v "$1" 2>/dev/null && return
    [ -x "/opt/homebrew/opt/llvm/bin/$1" ] && { echo "/opt/homebrew/opt/llvm/bin/$1"; return; }
    xcrun -f "$1" 2>/dev/null
  }
  objdump=$(tool_path llvm-objdump); nm=$(tool_path llvm-nm)
  if [ -n "$objdump" ]; then
    echo "  llvm-objdump -h diff (stage two < > stage three):"
    diff <("$objdump" -h "$S2" | sed 1,2d) <("$objdump" -h "$S3" | sed 1,2d) | sed 's/^/    /' | head -60
    [ "${PIPESTATUS[0]}" = 0 ] && echo "    (identical)"
  else
    echo "  llvm-objdump not found: no section diff"
  fi
  if [ -n "$nm" ]; then
    echo "  llvm-nm -n diff (stage two < > stage three):"
    diff <("$nm" -n "$S2") <("$nm" -n "$S3") | sed 's/^/    /' | head -60
    [ "${PIPESTATUS[0]}" = 0 ] && echo "    (identical)"
  else
    echo "  llvm-nm not found: no symbol diff"
  fi
fi

if [ "${IYI_FP_SAMPLES:-1}" != 0 ]; then
  echo "== samples (informational): stage one and stage two build each samples/iyi/*.iyi"
  built=0 same=0 differ=""
  for f in samples/iyi/*.iyi; do
    n=$(basename "$f" .iyi)
    for s in 1 2; do
      mkdir -p "$WORK/samples/s$s"
      "$WORK/s$s/$NAME" "$f" -o "$WORK/samples/s$s/$n" --pipeline typed --prelude --probe-phase \
        >"$WORK/samples/s$s/$n.probe" 2>"$WORK/samples/s$s/$n.err"
    done
    p1=$(phase_of "$WORK/samples/s1/$n.probe") p2=$(phase_of "$WORK/samples/s2/$n.probe")
    if [ -f "$WORK/samples/s1/$n" ]; then
      built=$((built + 1))
      if cmp -s "$WORK/samples/s1/$n" "$WORK/samples/s2/$n"; then
        same=$((same + 1)); echo "  $n: byte-identical (phase $p1)"
      else
        differ="$differ $n"; echo "  $n: DIFFERS (stage one phase $p1, stage two phase $p2)"
      fi
    else
      echo "  $n: not built by stage one (phase $p1; stage two phase $p2)"
    fi
  done
  echo "samples: stage one builds $built; stage two's executable is byte-identical for $same${differ:+; differ:$differ}"
fi

exit $verdict
