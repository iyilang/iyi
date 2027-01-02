#!/usr/bin/env bash
# selfhost_fixed_point: does the iyi-written compiler reach a fixed point when it compiles itself?
#
#   stage one    the hosted compiler (bin/iyi build --release) builds src/compiler/tools/compile_native.iyi: an
#                optimised stage one compiles stage two several times faster than an -O0 one, and stage two must come
#                out the same whichever way stage one was optimised
#   stage two    stage one builds the same source (--pipeline typed --prelude)
#   stage three  stage two builds the same source again
#
# Stage two and stage three must be byte-identical. Every stage runs with the same source path (a symlink to this
# checkout at a fixed path, IYI_FP_SRC, default <work>/src; on Windows the checkout itself, as Git Bash's `ln -s`
# copies), the same working directory and the same IYI_PATH, and stages two and three write the same output basename
# (in different directories): the darwin linker embeds the output's basename as the ad-hoc signature's identifier,
# and the UUID hashes the header that holds the signature's size, so a different name alone changes the bytes.
#
# For each stage it prints the phase reached, the peak memory (RSS; on Windows the peak working set, from
# bench/lib/peak_working_set.ps1) and the wall time. Afterwards, informational and not part of the verdict: stage one
# and stage two each build every samples/iyi/*.iyi (the same basename per sample), and the script reports which
# samples stage one builds and whether stage two's executable is byte-identical to stage one's (IYI_FP_SAMPLES=0 skips
# this).
#
# A self-host gate (bench/selfhost_gates.sh runs it in one shard on each host). It builds and runs executables for the
# host it runs on: darwin arm64 executables on macOS arm64, static x86_64 ELF executables (--target
# x86_64-unknown-linux-gnu) on Linux x86_64, PE32+ executables (--target x86_64-pc-windows-msvc) on Windows x86_64;
# every other host reports itself host-limited and exits 0.
# Stages two and three are the build of the compile_native root that bench/lib/selfhost_pipeline.sh makes, and
# take its memory rule: a host with less than SELFHOST_PIPELINE_ROOT_MIN_GB (12) GB skips them and exits 0. On tmac
# (16 GB) at 4c919926f the stages peaked at 2.93, 3.54 and 3.58 GiB and the gate took 176 s, the samples included;
# the project's Macs run it, and GitHub's 7 GB macos-15 skips it. On tasus (Linux x86_64, 13 GB) at c202c79c4 the
# stages peaked at 3.14, 3.37 and 3.48 GiB in 14, 80 and 84 s, and the gate took 436 s, the proof and samples included.
# On tssh (Windows x86_64, 10.9 GB, run with SELFHOST_PIPELINE_ROOT_MIN_GB=10) at e469cad44 the stages peaked at 2,774,
# 3,485 and 4,797 MB working set in 29, 75 and 87 s, and the gate took 459 s, the proof and samples included.
#
# The mutation proof (Linux and Windows x86_64, after a fixed point): the typed pipeline's link
# (src/compiler/lower/program.iyi) is patched to append the size of the running compiler (Linux: /proc/self/exe;
# Windows: the file IYI_FP_SELF names, which each stage sets to its compiler's path, as iyi's prelude has no
# executable path and Program.args drops the program's name) to every executable it writes, so a compiler's output
# depends on which compiler built it, and the three stages are built again from the patched source; the gate's own
# comparison of stage two and stage three must then report NO FIXED POINT (stage one and stage two differ in size:
# 23 and 17 MB on Linux, 12.6 and 14.3 MB on Windows). darwin runs no proof.
# The patched file's backup is kept next to it (<file>.fixed-point-proof) while the proof runs, and the proof's stages
# run in the background, so an interrupt (INT, TERM) stops the stage and restores the source at once; a run that
# could not restore it (SIGKILL, an out-of-memory kill) leaves the backup, and the next run restores it before
# anything else.
#
#   bash bench/selfhost_fixed_point_exercise.sh
#
# Environment:
#   IYI_FP_SRC=<path>    the fixed source path, a symlink to this checkout (default <work>/src; not on Windows)
#   IYI_FP_WORK=<dir>    where the stages and samples are written, emptied first and kept (default: a fresh temporary
#                        directory, removed at exit)
#   IYI_FP_SEED_OUT=<dir> keep stage two and seed.json in a fresh directory after the fixed point and its proof pass
#   IYI_FP_SAMPLES=0     skip the samples comparison
#   IYI_FP_PROOF=0       skip the mutation proof
#
# Exit status: 0 when stage two and stage three are byte-identical (and the proof, where it runs, makes them differ),
# or on a host that skips them; 1 when they differ (the first differing offsets, and the `llvm-objdump -h` and
# `llvm-nm -n` diffs, are printed) or the proof's stages are still identical; 2 for a setup failure, including a stage
# that does not build.
set -u
export LC_ALL=C

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
. "$REPO/bench/lib/host.sh" || exit 2
require_test_host || exit 2
SELF_SIZE=""
# The stages' peak RSS and wall time: macOS's /usr/bin/time -l; on Linux, Python's wait4 (GNU time is not in every
# image: CI's crystallang/crystal build image has none). wait4 reports the stage's peak RSS, its waited-for children's
# included, as GNU time -v does, and the script writes it and the wall time to stderr as one `wait4:` line. Windows
# measures with bench/lib/peak_working_set.ps1 instead (TIME stays empty there).
WAIT4_PY='import os, sys, time
start = time.monotonic()
pid = os.posix_spawnp(sys.argv[1], sys.argv[1:], os.environ)
_, status, usage = os.wait4(pid, 0)
sys.stderr.write("wait4: peak_rss_kb=%d wall_s=%.2f\n" % (usage.ru_maxrss, time.monotonic() - start))
sys.exit(os.WEXITSTATUS(status) if os.WIFEXITED(status) else 128 + os.WTERMSIG(status))'
case "$HOST_ID" in
  darwin-arm64)
    TARGET_ARGS=()
    TIME=(/usr/bin/time -l)
    HOST_BYTES="$({ /usr/sbin/sysctl -n hw.memsize 2>/dev/null || sysctl -n hw.memsize; })" ;;
  linux-x86_64)
    TARGET_ARGS=(--target x86_64-unknown-linux-gnu)
    TIME=("$PY" -c "$WAIT4_PY")
    SELF_SIZE='File.size("/proc/self/exe")'
    HOST_BYTES="$(awk '/^MemTotal:/ { print $2 * 1024 }' /proc/meminfo)" ;;
  windows-x86_64)
    TARGET_ARGS=(--target x86_64-pc-windows-msvc)
    TIME=()
    SELF_SIZE='File.size(::Program.env("IYI_FP_SELF") || "")'
    HOST_BYTES="$(powershell.exe -NoProfile -NonInteractive -Command '(Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory' | tr -d '\r\n')" ;;
  *)
    host_limited "selfhost_fixed_point: stages two and three are darwin arm64, Linux x86_64 or Windows x86_64 executables; they build and run on those hosts only"
    exit 0 ;;
esac
# Resolve the destination before changing to the fixed source path. A skipped build must never reuse an old seed.
seed_out="${IYI_FP_SEED_OUT:-}"
if [ -n "$seed_out" ]; then
  case "$seed_out" in /*|[A-Za-z]:*) ;; *) seed_out="$PWD/$seed_out" ;; esac
  if [ -e "$seed_out" ] || [ -L "$seed_out" ]; then
    echo "SEED NOT KEPT: $seed_out already exists" >&2
    exit 2
  fi
  if [ -n "$SELF_SIZE" ] && [ "${IYI_FP_PROOF:-1}" = 0 ]; then
    echo "SEED NOT KEPT: the mutation proof is disabled" >&2
    exit 2
  fi
fi
ROOT_MIN_GB="${SELFHOST_PIPELINE_ROOT_MIN_GB:-12}"
HOST_GB="$(echo "$HOST_BYTES" | awk '{printf "%.0f", int($1 / 1073741824)}')"
case "$HOST_GB:$ROOT_MIN_GB" in
  *[!0-9:]*|:*|*:) echo "selfhost_fixed_point: cannot determine valid host or required memory in GB"; exit 2 ;;
esac
if [ "$HOST_GB" -lt "$ROOT_MIN_GB" ]; then
  echo "SKIPPED by host: the stages build src/compiler/tools/compile_native.iyi, which needs $ROOT_MIN_GB GB; this host has $HOST_GB GB"
  exit 0
fi
ROOT=src/compiler/tools/compile_native.iyi
PROOF_FILE=src/compiler/lower/program.iyi
NAME=iyi-compile-native$EXE
PROOF_BAK="$REPO/$PROOF_FILE.fixed-point-proof"

setup_fail() { echo "selfhost_fixed_point: SETUP FAILURE: $*"; exit 2; }
[ "$HOST_OS" = windows ] || [ -n "${TIME[0]}" ] || setup_fail "Python is required to measure the stages' peak RSS and wall time"

# The proof's patch: the source line it replaces and the line it writes (SELF_SIZE: the running compiler's size).
PROOF_OLD='  refusal = write_image(String.new(image.executable), '
PROOF_NEW="  refusal = write_image(String.new(image.executable) + $SELF_SIZE.to_s, "

# A backup left by a run that was killed before it could restore the source. It is untracked, so it survives a
# checkout or reset: restore it only while the source still carries the proof's patch, else it is stale.
if [ -f "$PROOF_BAK" ]; then
  if grep -qF "$PROOF_NEW" "$REPO/$PROOF_FILE"; then
    cp "$PROOF_BAK" "$REPO/$PROOF_FILE" && rm -f "$PROOF_BAK" || setup_fail "cannot restore $PROOF_FILE from $PROOF_BAK"
    echo "restored $PROOF_FILE from $PROOF_BAK, left by an interrupted run"
  else
    rm -f "$PROOF_BAK" || setup_fail "cannot remove the stale $PROOF_BAK"
    echo "removed the stale $PROOF_BAK: $PROOF_FILE does not carry the proof's patch"
  fi
fi

# The running stage (a background job in its own process group) and the proof's patch, both undone at exit whatever
# the exit. On Windows the stage's compiler is a grandchild that stopping the job leaves running
# (bench/lib/peak_working_set.ps1 starts it), so it is stopped by the process id the script records in <log>.pid.
STAGE_PID=""
STAGE_LOG=""
PROOF_ARMED=0
TEMP_WORK=""
cleanup() {
  if [ -n "$STAGE_PID" ]; then
    kill -TERM -- "-$STAGE_PID" 2>/dev/null || kill -TERM "$STAGE_PID" 2>/dev/null
    if [ "$HOST_OS" = windows ] && [ -f "$STAGE_LOG.pid" ]; then
      taskkill //F //T //PID "$(tr -d '\r\n' <"$STAGE_LOG.pid")" >/dev/null 2>&1
    fi
    wait "$STAGE_PID" 2>/dev/null
  fi
  if [ "$PROOF_ARMED" = 1 ]; then cp "$PROOF_BAK" "$REPO/$PROOF_FILE" && rm -f "$PROOF_BAK"; fi
  if [ -n "$TEMP_WORK" ]; then rm -rf "$TEMP_WORK"; fi
}
trap cleanup EXIT
trap 'exit 2' INT TERM
if [ -n "${IYI_FP_WORK:-}" ]; then
  WORK="$IYI_FP_WORK"
  rm -rf "$WORK" && mkdir -p "$WORK" || setup_fail "cannot create $WORK"
else
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-fp.XXXXXX")" || setup_fail "cannot create a temporary directory"
  TEMP_WORK="$WORK"
fi
# The hosted compiler: bin/iyi, or on Windows the binary it runs (bench/lib/peak_working_set.ps1 starts an executable,
# not a shell script).
HOSTED="$REPO/bench/lib/hosted"
[ "$HOST_OS" = windows ] && HOSTED="$REPO/.build/iyi.exe"
[ -x "$HOSTED" ] || setup_fail "$HOSTED is not built (make iyi)"
[ -f "$REPO/$ROOT" ] || setup_fail "$REPO/$ROOT is missing"
if [ "$HOST_OS" = windows ]; then
  SRC="$REPO"
  cd "$SRC" || setup_fail "cannot enter $SRC"
  export IYI_PATH="$(cygpath -m "$SRC/src")"
else
  SRC="${IYI_FP_SRC:-$WORK/src}"
  if [ -e "$SRC" ] && [ ! -L "$SRC" ]; then
    setup_fail "$SRC exists and is not a symlink"
  fi
  ln -sfn "$REPO" "$SRC" || setup_fail "cannot link $SRC to $REPO"
  cd "$SRC" || setup_fail "cannot enter $SRC"
  export IYI_PATH="$SRC/src"
fi
mkdir -p "$WORK/s1" "$WORK/s2" "$WORK/s3" "$WORK/m1" "$WORK/m2" "$WORK/m3" || setup_fail "cannot create $WORK"

md5_of() { if command -v md5 >/dev/null 2>&1; then md5 -q "$1"; else md5sum "$1" | awk '{print $1}'; fi; }
# native PATH: PATH as the compilers take it (a mixed C:/... path on Windows).
native() { if [ "$HOST_OS" = windows ]; then cygpath -m "$1"; else printf '%s\n' "$1"; fi; }
# timed OUT ERR CMD...: runs CMD with its output in OUT and its errors in ERR, and its peak memory and wall time in
# ERR.time: from TIME (written to ERR, copied) or, on Windows, bench/lib/peak_working_set.ps1.
timed() {
  local out=$1 err=$2 rc=0
  shift 2
  if [ "$HOST_OS" = windows ]; then
    local exe
    exe="$(cygpath -w "$1")"; shift
    powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$(cygpath -w "$REPO/bench/lib/peak_working_set.ps1")" \
      "$(cygpath -w "$out")" "$(cygpath -w "$err")" "$exe" "$@" >"$err.time" 2>&1 || rc=$?
  else
    "${TIME[@]}" "$@" >"$out" 2>"$err" || rc=$?
    cp "$err" "$err.time"
  fi
  return $rc
}
# rss_mb TIMELOG / wall_s TIMELOG: from the measurement at the end of TIMELOG: macOS's `-l` reports bytes and `real`
# seconds, the Linux `wait4:` line kbytes and seconds, bench/lib/peak_working_set.ps1 MB and seconds. "?" when
# TIMELOG has none.
rss_mb() {
  awk '/maximum resident set size/ { r = int($1 / 1048576) }
    /^wait4: peak_rss_kb=[0-9]+ / { sub(/^wait4: peak_rss_kb=/, ""); r = int($1 / 1024) }
    /^peak working set: / { r = $4 } END { print (r == "" ? "?" : r) }' "$1"
}
wall_s() {
  awk '$2 == "real" && $4 == "user" { w = $1 } /^wait4: peak_rss_kb=[0-9]+ wall_s=/ { sub(/.* wall_s=/, ""); w = $1 }
    /^wall time: / { w = $3 } END { print (w == "" ? "?" : w) }' "$1"
}
phase_of() { awk '/^reached:/ { r = $2 } END { print (r == "" ? "none" : r) }' "$1"; }

echo "== selfhost fixed point: $(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo '?') on $(uname -sm), source $SRC -> $REPO"
echo "   IYI_PATH=$IYI_PATH, work $WORK"

# stage N TOOL [P]: build stage N of the compiler with TOOL (the hosted compiler for stage one) into <work>/<P>N, P
# being s (the default) for the stages and m for the mutation proof's, with IYI_FP_SELF naming TOOL (the Windows
# proof's patch reads it). The build runs as a background job in its own process group, so a signal reaches the traps
# at once and the cleanup stops the build.
stage() {
  local n=$1 tool=$2 p=${3:-s} rc=0 phase rss wall
  local out="$WORK/$p$n/$NAME" log="$WORK/$p$n.log"
  IYI_FP_SELF="$(native "$tool")"
  export IYI_FP_SELF
  set -m
  if [ "$n" = 1 ]; then
    { timed "$WORK/$p$n.out" "$log" "$tool" build --release -o "$(native "$out")" "$ROOT" & } 2>/dev/null
  else
    { timed "$WORK/$p$n.probe" "$log" "$tool" "$ROOT" -o "$(native "$out")" ${TARGET_ARGS[@]+"${TARGET_ARGS[@]}"} \
      --pipeline typed --prelude --probe-phase & } 2>/dev/null
  fi
  STAGE_PID=$! STAGE_LOG=$log
  set +m
  wait "$STAGE_PID" || rc=$?
  STAGE_PID=""
  if [ "$n" = 1 ]; then
    phase=$([ "$rc" = 0 ] && [ -x "$out" ] && echo "built (hosted)" || echo "failed (hosted)")
  else
    phase=$(phase_of "$WORK/$p$n.probe")
  fi
  rss=$(rss_mb "$log.time") wall=$(wall_s "$log.time")
  printf "%s %s: rc=%s phase=%s peak_rss=%s MB time=%s s md5=%s\n" "$([ "$p" = s ] && echo stage || echo "proof stage")" \
    "$n" "$rc" "$phase" "$rss" "$wall" "$([ -f "$out" ] && md5_of "$out" || echo none)"
  if [ "$rc" != 0 ] || [ ! -x "$out" ]; then
    # Windows keeps what the measuring script itself says apart, in the .time file.
    tail -n 20 "$log" "$log.time" "$WORK/$p$n.out" "$WORK/$p$n.probe" 2>/dev/null
    setup_fail "$([ "$p" = s ] || echo "proof ")stage $n did not build (log $log)"
  fi
  [ "$rss" != "?" ] && [ "$wall" != "?" ] ||
    setup_fail "$([ "$p" = s ] || echo "proof ")stage $n's peak RSS or wall time was not measured (log $log)"
}

# compare TWO THREE: the verdict on two stages: 0 and FIXED POINT when they are byte-identical, else 1 and NO FIXED
# POINT with the first differing offsets and the section and symbol diffs.
compare() {
  local two=$1 three=$2
  if cmp -s "$two" "$three"; then
    echo "FIXED POINT: stage two and stage three are byte-identical ($(wc -c <"$two" | tr -d ' ') bytes, md5 $(md5_of "$two"))"
    return 0
  fi
  echo "NO FIXED POINT: stage two and stage three differ"
  echo "  sizes: stage two $(wc -c <"$two" | tr -d ' '), stage three $(wc -c <"$three" | tr -d ' ') bytes"
  cmp -l "$two" "$three" 2>/dev/null >"$WORK/cmp.txt"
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
  local objdump nm
  objdump=$(tool_path llvm-objdump); nm=$(tool_path llvm-nm)
  if [ -n "$objdump" ]; then
    echo "  llvm-objdump -h diff (stage two < > stage three):"
    diff <("$objdump" -h "$two" | sed 1,2d) <("$objdump" -h "$three" | sed 1,2d) | sed 's/^/    /' | head -60
    [ "${PIPESTATUS[0]}" = 0 ] && echo "    (identical)"
  else
    echo "  llvm-objdump not found: no section diff"
  fi
  if [ -n "$nm" ]; then
    echo "  llvm-nm -n diff (stage two < > stage three):"
    diff <("$nm" -n "$two" 2>&1 | sed 's/^.*: no symbols$/no symbols/') \
      <("$nm" -n "$three" 2>&1 | sed 's/^.*: no symbols$/no symbols/') | sed 's/^/    /' | head -60
    [ "${PIPESTATUS[0]}" = 0 ] && echo "    (identical)"
  else
    echo "  llvm-nm not found: no symbol diff"
  fi
  return 1
}

stage 1 "$HOSTED"
stage 2 "$WORK/s1/$NAME"
stage 3 "$WORK/s2/$NAME"

verdict=0
compare "$WORK/s2/$NAME" "$WORK/s3/$NAME" || verdict=1

if [ "$verdict" = 0 ] && [ -n "$SELF_SIZE" ] && [ "${IYI_FP_PROOF:-1}" != 0 ]; then
  echo "== mutation proof: every executable the compiler writes ends with the running compiler's size"
  old=$PROOF_OLD
  new=$PROOF_NEW
  cp "$REPO/$PROOF_FILE" "$PROOF_BAK" || setup_fail "cannot back up $PROOF_FILE"
  PROOF_ARMED=1
  text="$(cat "$PROOF_BAK")"
  patched="${text/"$old"/"$new"}"
  [ "$patched" != "$text" ] || setup_fail "PATCH CHANGED NOTHING: the proof's line is not in $PROOF_FILE"
  printf '%s\n' "$patched" >"$REPO/$PROOF_FILE" || setup_fail "cannot patch $PROOF_FILE"
  stage 1 "$HOSTED" m
  stage 2 "$WORK/m1/$NAME" m
  stage 3 "$WORK/m2/$NAME" m
  cp "$PROOF_BAK" "$REPO/$PROOF_FILE" && rm -f "$PROOF_BAK" && PROOF_ARMED=0 || setup_fail "cannot restore $PROOF_FILE from $PROOF_BAK"
  echo "-- the gate's verdict on the patched source's stages two and three (lines prefixed 'proof: '):"
  proof_rc=0
  compare "$WORK/m2/$NAME" "$WORK/m3/$NAME" >"$WORK/proof-compare.txt" || proof_rc=1
  sed 's/^/proof: /' "$WORK/proof-compare.txt"
  if [ "$proof_rc" = 0 ]; then
    verdict=1
    echo "MUTATION NOT CAUGHT: with the patched source the gate reports a fixed point"
  else
    echo "mutation caught: with the patched source the gate's verdict is no fixed point (expected)"
  fi
fi

if [ "${IYI_FP_SAMPLES:-1}" != 0 ]; then
  echo "== samples (informational): stage one and stage two build each samples/iyi/*.iyi"
  built=0 same=0 differ=""
  for f in samples/iyi/*.iyi; do
    n=$(basename "$f" .iyi)
    for s in 1 2; do
      mkdir -p "$WORK/samples/s$s"
      "$WORK/s$s/$NAME" "$f" -o "$(native "$WORK/samples/s$s/$n$EXE")" ${TARGET_ARGS[@]+"${TARGET_ARGS[@]}"} --pipeline typed \
        --prelude --probe-phase \
        >"$WORK/samples/s$s/$n.probe" 2>"$WORK/samples/s$s/$n.err"
    done
    p1=$(phase_of "$WORK/samples/s1/$n.probe") p2=$(phase_of "$WORK/samples/s2/$n.probe")
    if [ -f "$WORK/samples/s1/$n$EXE" ]; then
      built=$((built + 1))
      if cmp -s "$WORK/samples/s1/$n$EXE" "$WORK/samples/s2/$n$EXE"; then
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

# A failed mutation proof changes the verdict even if the first comparison passed.
# Only the shard that ran the stages can announce a seed to the upload step.
if [ "$verdict" = 0 ] && [ -n "$seed_out" ]; then
  [ -n "$PY" ] || setup_fail "Python is required to keep a seed"
  "$PY" - "$(native "$WORK/s2/$NAME")" "$(native "$WORK/s3/$NAME")" "$(native "$seed_out")" \
    "$HOST_ID" "$(native "$WORK/s1/$NAME")" "$ROOT" ${TARGET_ARGS[@]+"${TARGET_ARGS[@]}"} <<'PY' || exit 2
import hashlib
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile

stage2, stage3, output, host, tool, root, *target = sys.argv[1:]
out = Path(output)

def hashes(path, *algorithms):
    digests = [hashlib.new(name) for name in algorithms]
    with open(path, "rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            for digest in digests:
                digest.update(chunk)
    return [digest.hexdigest() for digest in digests]

try:
    commit = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out.parent) as tmp:
        binary = Path(tmp) / "iyi-compile-native"
        shutil.copy(stage2, binary)
        sha256, stage2_md5 = hashes(binary, "sha256", "md5")
        (stage3_md5,) = hashes(stage3, "md5")
        metadata = {
            "host": host, "commit": commit, "run_id": os.environ.get("GITHUB_RUN_ID", ""),
            "run_attempt": os.environ.get("GITHUB_RUN_ATTEMPT", ""),
            "sha256": sha256, "bytes": binary.stat().st_size,
            "stage2_md5": stage2_md5, "stage3_md5": stage3_md5,
            "command": shlex.join([tool, root, "-o", stage2] + target + ["--pipeline", "typed", "--prelude", "--probe-phase"]),
            "iyi_path": os.environ["IYI_PATH"],
        }
        (Path(tmp) / "seed.json").write_text(json.dumps(metadata) + "\n", encoding="utf-8")
        os.rename(tmp, out)
    print(f"seed: stage two kept at {out}/iyi-compile-native (sha256 {sha256})")
except (OSError, subprocess.CalledProcessError) as error:
    sys.exit(f"SEED NOT KEPT: {error}")
PY
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    echo "fixed_point_seed=true" >> "$GITHUB_OUTPUT" || setup_fail "cannot report the seed"
  fi
fi

exit $verdict
