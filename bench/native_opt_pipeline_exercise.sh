#!/usr/bin/env bash
# native_opt_pipeline: the optimizer tiers of the typed pipeline (compiler/ir/opt/pipeline, tier_passes).
#
#   no -O flag           the default tier runs, on each function where its code is made (native/driver NativeStream), or on
#                        the module where `--emit ir`, IYI_VERIFY_PASSES or IYI_TIME_PASSES asks for it.
#   -O0                  no optimizer pass runs.
#   --release, -O3       the release tier runs between the verifier and the back end.
#   -O1, -O2, -Os, -Oz   refused by name, with no output written.
#
# The tool (src/compiler/tools/compile_native.iyi) spells the flags -O0, -O3 and --release; the command
# (src/compiler/stage1.iyi) spells them -O 0, -O 3 and --release, and bench/selfhost_stage_one_exercise.sh holds its
# refusals.
#
#   1. the hosted compiler builds the tool, the optimizer tool (tools/ir_opt.iyi) and stage one
#   2. the tool's IR for two fixtures at each flag: no flag runs the default tier, and -O0 runs no opt phase;
#      --release and -O3 are byte-identical, run the opt phase after verify, and equal `iyi-opt run --verify-each
#      release` applied to the unoptimized IR; the four other levels are refused. With no --pipeline typed the tool
#      takes --release and -O3 the same way; on an IR input it refuses them by name. A program that reads the `release`
#      compile-time flag prints true built with --release, and false built with no flag, -O0 or -O3. IYI_GC_GROWTH
#      sets the growth of the compiler's own collector (compiler/collector_growth): a program that calls the setter
#      alone reads the growth back, the tool's IR does not depend on it, and a value that is not a whole percentage
#      from 1 to 100000 is refused by name with nothing written
#   3. stage one builds the same fixtures: -O 0, no flag and --release are three executables, -O 3 is the one of
#      --release, and each exits as the fixture computes. With IYI_GC_GROWTH set stage one builds the same
#      executable, and it refuses the value the tool refuses. On 1 and on 8 threads (IYI_COMPILER_THREADS), and with no
#      flag under IYI_VERIFY_PASSES=1, it builds the same executables too. --debug alone runs no pass: the executable of
#      --debug -O 0
#   4. every samples/iyi/*.iyi program: stage one builds it plain and at --release, the release build verifying the
#      IR after every pass (IYI_VERIFY_PASSES=1). The two builds refuse with the same first diagnostic, or both build
#      and the two executables give the same exit status, stdout and stderr. Which samples build is the samples
#      gate's floor (bench/selfhost_samples.floor), not this gate's.
#   5. mutation proofs, one for each place a tier is chosen or run, one for the refusal on an IR input,
#      one for the release flag and one for the collector's growth
#   6. the release tier compiles the compiler: the tool builds its own source at --release, that compiler builds it
#      again, and the two are byte-identical
#
# Sections 1 to 5 build and run this host's own executables, and are measured on macOS arm64 and on Linux x86_64;
# every other host reports itself host-limited and exits 0. Section 6 builds the compile_native root at the release
# tier and runs what it built, a darwin arm64 executable, so it is measured on macOS arm64 only. It takes the
# fixed-point gate's memory rule: a host with less than SELFHOST_PIPELINE_ROOT_MIN_GB (12) GB skips it.
#
#   bash bench/native_opt_pipeline_exercise.sh
set -uo pipefail
export LC_ALL=C

REPO="$(cd "$(dirname "$0")/.." && pwd -P)" || exit 1
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
case "$HOST_ID" in
  darwin-arm64|linux-x86_64) ;;
  *)
    host_limited 'native_opt_pipeline: the tier checks build and run executables of macOS arm64 or Linux x86_64; they are measured on those two hosts only'
    exit 0
    ;;
esac
[ -n "$PY" ] || { echo 'FAIL: a working Python interpreter is required' >&2; exit 1; }
. "$REPO/bench/lib/mutation.sh" || exit 1
cd "$REPO" || exit 1
WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-opt-pipeline.XXXXXX")" || exit 1
WORK="$(cd "$WORK" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT

IYI="${IYI_COMPILER:-$REPO/bin/iyi}"
TOOL="$WORK/bin/iyi-compile-native"
OPT="$WORK/bin/iyi-opt"
STAGE1="$WORK/bin/iyi"
FIX="$REPO/bench/fixtures/native_opt_pipeline"
COMPILER_SRC="$REPO/src/compiler/compiler.iyi"
TOOL_SRC="$REPO/src/compiler/tools/compile_native.iyi"
EXECUTE_SRC="$REPO/src/compiler/command/analysis.iyi"
GROWTH_SRC="$REPO/src/compiler/collector_growth.iyi"
GROWTH_RULE="it is the collector's growth while the compiler runs, a whole percentage from 1 to 100000 (200 when unset)"
PLAIN_PHASES='parse declarations bodies lower verify'
RELEASE_PHASES='parse declarations bodies lower verify opt'
export IYI_PATH="$REPO/src"
export IYI_CACHE_DIR="$WORK/cache"
unset IYI_OPTS IYI_NATIVE_REGALLOC IYI_VERIFY_PASSES IYI_TIME_PASSES IYI_GC_GROWTH IYI_COMPILER_THREADS
mkdir -p "$WORK/bin" "$WORK/ir" "$WORK/mutant" "$WORK/runs" "$WORK/samples/plain" "$WORK/samples/release" "$WORK/samples/threaded" "$WORK/growth/exe"

failures=0
fail() { echo "FAIL: $*"; failures=$((failures + 1)); }
stop() { echo 'SOME NATIVE OPT PIPELINE CHECKS FAILED'; exit 1; }

# hosted_build <output> <source under src/compiler> <log>: a build by the hosted compiler.
hosted_build() {
  "$IYI" build -o "$1" "$REPO/src/compiler/$2" >"$3" 2>&1
}

# emit_ir <tool> <fixture> <out.ir> <trace> [flag]: a tool's IR for a fixture, and its phase trace.
emit_ir() {
  local tool="$1" fixture="$2" out="$3" trace="$4"
  shift 4
  rm -f "$out"
  "$tool" "$FIX/$fixture.iyi" -o "$out" --pipeline typed --probe-phase --emit ir "$@" >"$trace" 2>&1
}

# phases_passed <trace>: the phases that passed, in order, on one line.
phases_passed() {
  awk '/^\[phase\] [a-z]+: pass$/ { sub(/:$/, "", $2); printf "%s%s", sep, $2; sep = " " } END { print "" }' "$1"
}

# build_fixture <stage one> <fixture> <dir> [flags]: an empty-prelude executable at <dir>/probe. Every build writes
# the same basename: the darwin linker signs the executable under it, so another name alone changes the bytes.
build_fixture() {
  local stage="$1" fixture="$2" dir="$3"
  shift 3
  mkdir -p "$dir" || return 1
  rm -f "$dir/probe"
  "$stage" build --prelude empty -o "$dir/probe" "$@" "$FIX/$fixture.iyi" >"$dir/build.log" 2>&1
}

# run_program <exe> <dir>: runs it in <dir>, writing <dir>/stdout and <dir>/stderr, and prints its exit status.
# Anything that is not an ordinary exit (a signal, a launch failure, more than 20 seconds) prints a word instead.
run_program() {
  "$PY" - "$1" "$2" <<'PY'
import subprocess, sys
exe, cwd = sys.argv[1:]
try:
    with open(cwd + '/stdout', 'wb') as out, open(cwd + '/stderr', 'wb') as err:
        run = subprocess.run([exe], cwd=cwd, stdin=subprocess.DEVNULL, stdout=out, stderr=err, timeout=20)
except subprocess.TimeoutExpired:
    print('timeout')
except OSError as exc:
    print('launch-error')
else:
    print(run.returncode if run.returncode >= 0 else 'signal-%d' % -run.returncode)
PY
}

# runs_differ <dir a> <status a> <dir b> <status b>: says how two runs differ, and prints nothing when they agree.
runs_differ() {
  if [ "$2" != "$4" ]; then
    echo "exit status $2 against $4"
  elif ! cmp -s "$1/stdout" "$3/stdout"; then
    echo 'stdout differs'
  elif ! cmp -s "$1/stderr" "$3/stderr"; then
    echo 'stderr differs'
  fi
}

# first_line <log>: a build log's first line, with addresses replaced.
first_line() {
  awk 'NR == 1 { gsub(/0x[0-9a-fA-F]+/, "<address>"); print; exit }' "$1"
}

echo '== 1. the hosted compiler builds the tool, the optimizer tool and stage one'
if ! hosted_build "$TOOL" tools/compile_native.iyi "$WORK/tool.build.log"; then
  cat "$WORK/tool.build.log"; echo 'FAIL: the hosted compiler did not build tools/compile_native.iyi'; stop
fi
if ! hosted_build "$OPT" tools/ir_opt.iyi "$WORK/opt.build.log"; then
  cat "$WORK/opt.build.log"; echo 'FAIL: the hosted compiler did not build tools/ir_opt.iyi'; stop
fi
if ! hosted_build "$STAGE1" stage1.iyi "$WORK/stage1.build.log"; then
  cat "$WORK/stage1.build.log"; echo 'FAIL: the hosted compiler did not build stage1.iyi'; stop
fi
echo '  built iyi-compile-native, iyi-opt and stage one'

echo '== 2. the tool: IR at each flag'
for fixture in tier release; do
  ir="$WORK/ir/$fixture"
  if ! emit_ir "$TOOL" "$fixture" "$ir.plain.ir" "$ir.plain.trace" ||
     ! emit_ir "$TOOL" "$fixture" "$ir.o0.ir" "$ir.o0.trace" -O0 ||
     ! emit_ir "$TOOL" "$fixture" "$ir.release.ir" "$ir.release.trace" --release ||
     ! emit_ir "$TOOL" "$fixture" "$ir.o3.ir" "$ir.o3.trace" -O3; then
    cat "$ir".*.trace
    fail "$fixture: the tool did not emit IR at every flag"
    continue
  fi
  if [ "$(phases_passed "$ir.plain.trace")" != "$RELEASE_PHASES" ] || [ "$(phases_passed "$ir.o0.trace")" != "$PLAIN_PHASES" ]; then
    fail "$fixture: default phases were '$(phases_passed "$ir.plain.trace")' and -O0 phases were '$(phases_passed "$ir.o0.trace")'"
  elif ! "$OPT" run --verify-each default "$ir.o0.ir" >"$ir.expected-default.ir" 2>"$ir.default-opt.log" ||
       ! "$OPT" print "$ir.plain.ir" >"$ir.canonical-default.ir" 2>"$ir.default-print.log" ||
       ! cmp -s "$ir.expected-default.ir" "$ir.canonical-default.ir"; then
    fail "$fixture: the compiler's default IR differs from iyi-opt default on its -O0 IR"
  else
    echo "  $fixture: the default tier matches iyi-opt, and -O0 runs no optimizer"
  fi
  if ! cmp -s "$ir.release.ir" "$ir.o3.ir"; then
    fail "$fixture: --release and -O3 emitted different IR"
  elif cmp -s "$ir.release.ir" "$ir.o0.ir"; then
    fail "$fixture: --release emitted the unoptimized IR"
  elif [ "$(phases_passed "$ir.release.trace")" != "$RELEASE_PHASES" ]; then
    fail "$fixture: at --release the phases were '$(phases_passed "$ir.release.trace")'; expected '$RELEASE_PHASES'"
  elif ! "$OPT" run --verify-each release "$ir.o0.ir" >"$ir.expected.ir" 2>"$ir.opt.log" ||
       ! "$OPT" print "$ir.release.ir" >"$ir.canonical.ir" 2>"$ir.print.log"; then
    cat "$ir.opt.log" "$ir.print.log" 2>/dev/null
    fail "$fixture: iyi-opt refused the fixture's IR"
  elif ! cmp -s "$ir.expected.ir" "$ir.canonical.ir"; then
    fail "$fixture: the compiler's release IR differs from iyi-opt's release passes applied to its unoptimized IR"
  else
    echo "  $fixture: --release and -O3 emit the same IR, optimized after verify, equal to iyi-opt release on the unoptimized IR"
  fi
done
for level in 1 2 s z; do
  rm -f "$WORK/refused.ir"
  rc=0
  "$TOOL" "$FIX/tier.iyi" -o "$WORK/refused.ir" --pipeline typed --emit ir "-O$level" >"$WORK/refused.out" 2>"$WORK/refused.err" || rc=$?
  if [ "$rc" -ne 1 ] || [ -e "$WORK/refused.ir" ] ||
     ! grep -Fxq "iyi-compile-native: -O $level is not in the self-hosted compiler yet" "$WORK/refused.err"; then
    fail "the tool did not refuse -O$level by name without output (exit $rc)"
    cat "$WORK/refused.err"
  else
    echo "  -O$level: refused by name, nothing written"
  fi
done
# A tier flag names a tier of the source pipeline, with or without --pipeline typed, which names the only pipeline.
# An IR input runs no optimizer pass, so the tool refuses the flag there by name and writes nothing.
for flag in --release -O3; do
  rm -f "$WORK/unnamed.ir"
  if ! "$TOOL" "$FIX/tier.iyi" -o "$WORK/unnamed.ir" --probe-phase --emit ir "$flag" >"$WORK/unnamed.trace" 2>&1; then
    fail "the tool did not take $flag with no --pipeline typed"
    cat "$WORK/unnamed.trace"
  elif ! cmp -s "$WORK/unnamed.ir" "$WORK/ir/tier.release.ir"; then
    fail "$flag with no --pipeline typed emitted IR that differs from the release IR"
  else
    echo "  $flag with no --pipeline typed: the same release IR"
  fi
  rm -f "$WORK/untyped.out"
  rc=0
  "$TOOL" "$WORK/ir/tier.plain.ir" -o "$WORK/untyped.out" "$flag" >"$WORK/untyped.stdout" 2>"$WORK/untyped.err" || rc=$?
  if [ "$rc" -ne 1 ] || [ -e "$WORK/untyped.out" ] ||
     ! grep -Fxq "iyi-compile-native: $flag optimizes a source program, and $WORK/ir/tier.plain.ir is already IR" "$WORK/untyped.err"; then
    fail "the tool did not refuse $flag on an IR input (exit $rc)"
    cat "$WORK/untyped.err"
  else
    echo "  $flag on tier.plain.ir: refused by name, nothing written"
  fi
done
# --release also sets the `release` compile-time flag, as the hosted compiler's does, and a tier named by -O3 alone
# leaves it unset. The program is bench/native_release_exercise.sh's twin; the tool builds it for this host.
FLAG_FIXTURE="$REPO/bench/fixtures/native_release/f1_release_flag.iyi"
TOOL_TARGET=()
[ "$HOST_ID" = linux-x86_64 ] && TOOL_TARGET=(--target x86_64-unknown-linux-gnu)
# flag_printed <tool> <dir> [flag]: the tool builds the program into <dir>, it is run there, and its stdout is printed.
flag_printed() {
  local tool="$1" dir="$2"
  shift 2
  mkdir -p "$dir" || return 1
  rm -f "$dir/probe"
  "$tool" "$FLAG_FIXTURE" -o "$dir/probe" --pipeline typed --prelude ${TOOL_TARGET[@]+"${TOOL_TARGET[@]}"} "$@" >"$dir/build.log" 2>&1 || return 1
  [ "$(run_program "$dir/probe" "$dir")" = 0 ] || return 1
  cat "$dir/stdout"
}
# The flag follows the hosted compiler's rule (`-O 3` in a single module, which `--release` asks for), not the flag
# typed: a later -O0 clears it, and -O3 before --release sets it.
for spec in 'plain:false' 'o0:false' 'o3:false' 'release:true' 'release-o0:false' 'o3-release:true'; do
  flag_args=()
  case "${spec%%:*}" in
    o0) flag_args=(-O0) ;;
    o3) flag_args=(-O3) ;;
    release) flag_args=(--release) ;;
    release-o0) flag_args=(--release -O0) ;;
    o3-release) flag_args=(-O3 --release) ;;
  esac
  printed="$(flag_printed "$TOOL" "$WORK/flag/${spec%%:*}" ${flag_args[@]+"${flag_args[@]}"})" || printed='(the program was not built or did not exit 0)'
  if [ "$printed" != "release flag: ${spec##*:}" ]; then
    fail "the tool's ${spec%%:*} build of the program that reads the release flag printed '$printed'; expected 'release flag: ${spec##*:}'"
    cat "$WORK/flag/${spec%%:*}/build.log" 2>/dev/null
  else
    echo "  the release flag, built ${spec%%:*}: $printed"
  fi
done
# Stage one's `iyi build` reads -O and --single-module apart, in either order, as the hosted compiler does.
for spec in 'release-o0:false' 'o3-single:true' 'single-o3:true'; do
  flag_args=()
  case "${spec%%:*}" in
    release-o0) flag_args=(--release -O 0) ;;
    o3-single) flag_args=(-O 3 --single-module) ;;
    single-o3) flag_args=(--single-module -O 3) ;;
  esac
  dir="$WORK/flag/stage1-${spec%%:*}"
  mkdir -p "$dir" && rm -f "$dir/probe"
  printed='(the program was not built or did not exit 0)'
  if "$STAGE1" build -o "$dir/probe" "${flag_args[@]}" "$FLAG_FIXTURE" >"$dir/build.log" 2>&1 &&
     [ "$(run_program "$dir/probe" "$dir")" = 0 ]; then
    printed="$(cat "$dir/stdout")"
  fi
  if [ "$printed" != "release flag: ${spec##*:}" ]; then
    fail "stage one's ${spec%%:*} build of the program that reads the release flag printed '$printed'; expected 'release flag: ${spec##*:}'"
    cat "$dir/build.log" 2>/dev/null
  else
    echo "  the release flag, stage one built ${spec%%:*}: $printed"
  fi
done
# IYI_GC_GROWTH names the growth of the compiler's own collector (compiler/collector_growth): what the compiler may
# allocate before its next collection, in hundredths of what survived the last one. A program that calls the setter
# alone prints the growth the collector then has, or the refusal. What the tool writes does not depend on the
# setting, and a value that is not a whole percentage from 1 to 100000 is refused by name with nothing written.
cat >"$WORK/growth/readback.iyi" <<'IYI'
import compiler/collector_growth::{set_collector_growth}

if refusal = set_collector_growth
  puts "refused: #{refusal}"
else
  puts "growth #{IyiMark.growth}"
end
IYI
# growth_read <readback> [value]: what the program prints with IYI_GC_GROWTH unset, or set to <value>.
growth_read() {
  if [ "$#" -eq 1 ]; then
    "$1" 2>&1
  else
    IYI_GC_GROWTH="$2" "$1" 2>&1
  fi
}
if ! "$IYI" build -o "$WORK/growth/readback" "$WORK/growth/readback.iyi" >"$WORK/growth/readback.build.log" 2>&1; then
  cat "$WORK/growth/readback.build.log"
  fail 'the hosted compiler did not build the program that reads the growth back'
else
  growth_before="$failures"
  printed="$(growth_read "$WORK/growth/readback")"
  [ "$printed" = 'growth 200' ] || fail "with IYI_GC_GROWTH unset the collector's growth read '$printed'; expected 'growth 200'"
  for spec in ':200' '1:1' '400:400' '0800:800' '100000:100000'; do
    printed="$(growth_read "$WORK/growth/readback" "${spec%%:*}")"
    [ "$printed" = "growth ${spec##*:}" ] || fail "IYI_GC_GROWTH='${spec%%:*}' read '$printed'; expected 'growth ${spec##*:}'"
  done
  for value in 0 100001 1000000 4x -1 ' 400' 4.5; do
    printed="$(growth_read "$WORK/growth/readback" "$value")"
    [ "$printed" = "refused: IYI_GC_GROWTH is $value; $GROWTH_RULE" ] || fail "IYI_GC_GROWTH='$value' read '$printed'; expected the refusal"
  done
  [ "$failures" -ne "$growth_before" ] ||
    echo '  IYI_GC_GROWTH: unset and empty leave 200, a whole percentage from 1 to 100000 is set, 7 other values are refused'
fi
# Without the variable the growth follows the live set (CollectorGrowth.growth_for): 400 for a small one, 200 for a larger,
# and from a live set of 1 GiB on, or in a compile whose heap came to 1.5 GiB, what the ceiling leaves it, never under
# 50. A lowered program under 1.5 GiB that is optimized is collected after 1.3 times what the last collection kept, and 96 MiB at the least
# (CollectorGrowth.paced_for).
cat >"$WORK/growth/ceiling.iyi" <<'IYI'
import compiler/collector_growth::{CollectorGrowth}

[1_u64, 33554431_u64, 33554432_u64, 1073741824_u64, 1610612736_u64, 2147483648_u64, 17179869184_u64].each do |live|
  puts "#{live} #{CollectorGrowth.growth_for(live, false, 4294967296_u64)} #{CollectorGrowth.growth_for(live, true, 4294967296_u64)}"
end
puts "eight #{CollectorGrowth.growth_for(1073741824_u64, false, 8589934592_u64)} #{CollectorGrowth.growth_for(3221225472_u64, true, 8589934592_u64)}"
[0_u64, 67108864_u64, 77433400_u64, 629145600_u64].each do |live|
  puts "#{live} #{CollectorGrowth.paced_for(live)}"
end
IYI
if ! "$IYI" build -o "$WORK/growth/ceiling" "$WORK/growth/ceiling.iyi" >"$WORK/growth/ceiling.build.log" 2>&1; then
  cat "$WORK/growth/ceiling.build.log"
  fail 'the hosted compiler did not build the program that reads the growth and the pace'
else
  printed="$("$WORK/growth/ceiling" 2>&1 | tr '\n' ' ')"
  expected='1 400 400 33554431 400 400 33554432 200 200 1073741824 100 100 1610612736 55 55 2147483648 50 50 17179869184 50 50 eight 200 55 0 100663296 67108864 100663296 77433400 100663420 629145600 817889280 '
  [ "$printed" = "$expected" ] || fail "the growth and the pace by live set read '$printed'; expected '$expected'"
  [ "$printed" != "$expected" ] || echo '  the collector growth: 400 under 32 MiB, 200 above, 100 to 50 from 1 GiB on or in a compile of 1.5 GiB; the pace: 1.3 times the live set, 96 MiB at the least'
fi
# The ceiling is a quarter of the memory the process may have, from 4 to 8 GiB (CollectorGrowth.ceiling): of the machine,
# or of the control group's limit on Linux, where a fake mount stands in for /sys/fs/cgroup. A machine of 16 GB or less
# keeps 4 GiB, and so does one whose memory is not known.
CGROUP="$WORK/growth/cgroup"
mkdir -p "$CGROUP/v2/user.slice/build.scope" "$CGROUP/v1/memory" "$CGROUP/none"
# The group between the leaf and the root holds the lowest limit, so a walk that skips it reads the root's.
echo 8589934592 >"$CGROUP/v2/user.slice/memory.max"
echo max >"$CGROUP/v2/user.slice/build.scope/memory.max"
echo 12884901888 >"$CGROUP/v2/memory.max"
echo 6442450944 >"$CGROUP/v1/memory/memory.limit_in_bytes"
cat >"$WORK/growth/machine.iyi" <<'IYI'
import compiler/collector_growth::{CollectorGrowth}

def gib(count : UInt64) : UInt64
  count * 1073741824_u64
end

# (GiB of memory, GiB of the limit), 0 for unknown.
[{0, 0}, {8, 0}, {16, 0}, {24, 0}, {32, 0}, {64, 0}, {128, 0}, {128, 8}, {128, 24}, {32, 64}, {0, 64}].each do |pair|
  puts "#{pair[0]}/#{pair[1]} #{CollectorGrowth.ceiling_for(gib(pair[0].to_u64), gib(pair[1].to_u64))}"
end
puts "total #{CollectorGrowth.meminfo_total("MemTotal:       16316412 kB\nMemFree:  1 kB\n")} #{CollectorGrowth.meminfo_total("Other: 1 kB\n")}"
# A count past UInt64, in digits or once in bytes, reads as the largest one.
puts "huge #{CollectorGrowth.meminfo_total("MemTotal: 99999999999999999999 kB\n")} #{CollectorGrowth.meminfo_total("MemTotal: 18014398509481984 kB\n")}"
root = Program.env("IYI_GATE_CGROUP").as(String)
puts "v2 #{CollectorGrowth.cgroup_limit(root + "/v2", "0::/user.slice/build.scope\n")}"
puts "top #{CollectorGrowth.cgroup_limit(root + "/v2", "0::/other.slice\n")}"
puts "v1 #{CollectorGrowth.cgroup_limit(root + "/v1", "7:cpu,cpuacct:/x\n4:memory:/docker/abc\n0::/\n")}"
puts "none #{CollectorGrowth.cgroup_limit(root + "/none", "0::/\n")}"
puts "machine #{CollectorGrowth.ceiling}"
IYI
# The ceiling of this machine, from its own memory and the lowest limit of this shell's control group and those above
# it, as CollectorGrowth.cgroup_limit walks them.
host_ceiling() {
  local bytes limit id controllers group mount file
  if [ -r /proc/meminfo ]; then
    bytes="$(awk '/^MemTotal:/ { printf "%.0f", $2 * 1024 }' /proc/meminfo)"
  else
    bytes="$(/usr/sbin/sysctl -n hw.memsize 2>/dev/null || sysctl -n hw.memsize)"
  fi
  if [ -r /proc/self/cgroup ]; then
    while IFS=: read -r id controllers group; do
      case ",$controllers," in
        *,memory,*) mount=/sys/fs/cgroup/memory file=memory.limit_in_bytes ;;
        *)
          [ "$id" = 0 ] && [ -z "$controllers" ] || continue
          mount=/sys/fs/cgroup file=memory.max
          ;;
      esac
      group="${group%/}"
      while :; do
        limit="$mount$group/$file"
        [ ! -r "$limit" ] ||
          bytes="$(awk -v bytes="$bytes" '$1 ~ /^[0-9]+$/ && $1 + 0 > 0 && $1 + 0 < bytes + 0 { bytes = $1 } END { print bytes }' "$limit")"
        [ -n "$group" ] || break
        group="${group%/*}"
      done
    done </proc/self/cgroup
  fi
  awk -v bytes="$bytes" 'BEGIN { q = int(bytes / 4); if (q < 4294967296) q = 4294967296; if (q > 8589934592) q = 8589934592; printf "%.0f", q }'
}
MACHINE_EXPECTED="0/0 4294967296 8/0 4294967296 16/0 4294967296 24/0 6442450944 32/0 8589934592 64/0 8589934592 128/0 8589934592 128/8 4294967296 128/24 6442450944 32/64 8589934592 0/64 4294967296 total 16708005888 0 huge 18446744073709551615 18446744073709551615 v2 8589934592 top 12884901888 v1 6442450944 none 0 machine $(host_ceiling) "
# machine_read <program>: what it prints of the ceiling, one line.
machine_read() {
  IYI_GATE_CGROUP="$CGROUP" "$1" 2>&1 | tr '\n' ' '
}
if ! "$IYI" build -o "$WORK/growth/machine" "$WORK/growth/machine.iyi" >"$WORK/growth/machine.build.log" 2>&1; then
  cat "$WORK/growth/machine.build.log"
  fail 'the hosted compiler did not build the program that reads the ceiling'
else
  printed="$(machine_read "$WORK/growth/machine")"
  [ "$printed" = "$MACHINE_EXPECTED" ] || fail "the ceiling read '$printed'; expected '$MACHINE_EXPECTED'"
  [ "$printed" != "$MACHINE_EXPECTED" ] || echo "  the ceiling: a quarter of memory or of the cgroup limit, 4 to 8 GiB; this machine's is $(host_ceiling) bytes"
fi
rm -f "$WORK/growth/tier.ir"
if ! IYI_GC_GROWTH=800 "$TOOL" "$FIX/tier.iyi" -o "$WORK/growth/tier.ir" --pipeline typed --probe-phase --emit ir >"$WORK/growth/tier.trace" 2>&1; then
  cat "$WORK/growth/tier.trace"
  fail 'the tool did not emit IR with IYI_GC_GROWTH=800'
elif ! cmp -s "$WORK/growth/tier.ir" "$WORK/ir/tier.plain.ir"; then
  fail 'the tool emitted different IR with IYI_GC_GROWTH=800'
else
  echo '  the tool with IYI_GC_GROWTH=800: the IR it emits with the variable unset'
fi
for value in 0 many; do
  rm -f "$WORK/growth/refused.ir"
  rc=0
  IYI_GC_GROWTH="$value" "$TOOL" "$FIX/tier.iyi" -o "$WORK/growth/refused.ir" --pipeline typed --emit ir >"$WORK/growth/refused.out" 2>"$WORK/growth/refused.err" || rc=$?
  if [ "$rc" -ne 1 ] || [ -e "$WORK/growth/refused.ir" ] ||
     ! grep -Fxq "iyi-compile-native: IYI_GC_GROWTH is $value; $GROWTH_RULE" "$WORK/growth/refused.err"; then
    fail "the tool did not refuse IYI_GC_GROWTH=$value by name without output (exit $rc)"
    cat "$WORK/growth/refused.err"
  else
    echo "  the tool with IYI_GC_GROWTH=$value: refused by name, nothing written"
  fi
done

echo '== 3. stage one: executables at each flag'
for fixture in tier release; do
  expected=6
  [ "$fixture" = release ] && expected=3
  exe="$WORK/exe/$fixture"
  if ! build_fixture "$STAGE1" "$fixture" "$exe/plain" ||
     ! build_fixture "$STAGE1" "$fixture" "$exe/o0" -O 0 ||
     ! build_fixture "$STAGE1" "$fixture" "$exe/release" --release ||
     ! build_fixture "$STAGE1" "$fixture" "$exe/o3" -O 3; then
    cat "$exe"/*/build.log
    fail "$fixture: stage one did not build at every flag"
    continue
  fi
  if [ "$fixture" = tier ] && cmp -s "$exe/plain/probe" "$exe/o0/probe"; then
    fail "$fixture: no flag and -O 0 built the same executable"
  elif ! cmp -s "$exe/release/probe" "$exe/o3/probe"; then
    fail "$fixture: --release and -O 3 built different executables"
  elif cmp -s "$exe/plain/probe" "$exe/release/probe"; then
    fail "$fixture: --release built the plain executable"
  else
    plain_status="$(run_program "$exe/plain/probe" "$exe/plain")"
    o0_status="$(run_program "$exe/o0/probe" "$exe/o0")"
    release_status="$(run_program "$exe/release/probe" "$exe/release")"
    if [ "$plain_status" != "$expected" ] || [ "$o0_status" != "$expected" ] || [ "$release_status" != "$expected" ] ||
       ! cmp -s "$exe/plain/stdout" "$exe/o0/stdout" || ! cmp -s "$exe/plain/stdout" "$exe/release/stdout"; then
      fail "$fixture: the plain build exited $plain_status and the release build $release_status; expected $expected from both, with the same stdout"
    else
      echo "  $fixture: --release and -O 3 match, and all three programs exit $expected"
    fi
  fi
done
# The command reads IYI_GC_GROWTH as the tool does: the same executable with it set, and the tool's refusal.
rm -f "$WORK/growth/exe/probe"
if ! IYI_GC_GROWTH=800 "$STAGE1" build --prelude empty -o "$WORK/growth/exe/probe" "$FIX/tier.iyi" >"$WORK/growth/exe/build.log" 2>&1; then
  cat "$WORK/growth/exe/build.log"
  fail 'stage one did not build with IYI_GC_GROWTH=800'
elif ! cmp -s "$WORK/growth/exe/probe" "$WORK/exe/tier/plain/probe"; then
  fail 'stage one built a different executable with IYI_GC_GROWTH=800'
else
  echo '  stage one with IYI_GC_GROWTH=800: the executable it builds with the variable unset'
fi
rm -f "$WORK/growth/exe/probe"
rc=0
IYI_GC_GROWTH=0 "$STAGE1" build --prelude empty -o "$WORK/growth/exe/probe" "$FIX/tier.iyi" >"$WORK/growth/exe/refused.out" 2>"$WORK/growth/exe/refused.err" || rc=$?
if [ "$rc" -ne 1 ] || [ -e "$WORK/growth/exe/probe" ] || [ -s "$WORK/growth/exe/refused.out" ] ||
   ! grep -Fxq "Error: IYI_GC_GROWTH is 0; $GROWTH_RULE" "$WORK/growth/exe/refused.err"; then
  fail "stage one did not refuse IYI_GC_GROWTH=0 by name without output (exit $rc)"
  cat "$WORK/growth/exe/refused.err"
else
  echo '  stage one with IYI_GC_GROWTH=0: refused by name, nothing written'
fi
# The compile's own threads (IYI_COMPILER_THREADS, compiler/foundation/parallel) are not in what it writes.
threads_failures="$failures"
for spec in 1:plain: 8:plain: 1:release:--release 8:release:--release; do
  IFS=: read -r threads tier flag <<<"$spec"
  rm -f "$WORK/growth/exe/probe"
  if ! IYI_COMPILER_THREADS="$threads" "$STAGE1" build --prelude empty $flag -o "$WORK/growth/exe/probe" "$FIX/tier.iyi" >"$WORK/growth/exe/build.log" 2>&1; then
    cat "$WORK/growth/exe/build.log"
    fail "stage one did not make the $tier build on $threads threads"
  elif ! cmp -s "$WORK/growth/exe/probe" "$WORK/exe/tier/$tier/probe"; then
    fail "stage one made another $tier executable on $threads threads"
  fi
done
# --debug alone keeps every variable where a debugger reads it.
debug_failures="$failures"
if ! build_fixture "$STAGE1" tier "$WORK/exe/tier/debug" --debug || ! build_fixture "$STAGE1" tier "$WORK/exe/tier/debug_o0" --debug -O 0; then
  cat "$WORK"/exe/tier/debug*/build.log
  fail 'stage one did not build with --debug'
elif ! cmp -s "$WORK/exe/tier/debug/probe" "$WORK/exe/tier/debug_o0/probe"; then
  fail 'stage one built another executable with --debug than with --debug -O 0'
fi
[ "$failures" -ne "$debug_failures" ] || echo '  stage one with --debug: the executable of --debug -O 0'
# The default tier as a phase of its own, over the whole module, makes what it makes function by function.
for fixture in tier release; do
  rm -f "$WORK/growth/exe/probe"
  if ! IYI_VERIFY_PASSES=1 "$STAGE1" build --prelude empty -o "$WORK/growth/exe/probe" "$FIX/$fixture.iyi" >"$WORK/growth/exe/build.log" 2>&1; then
    cat "$WORK/growth/exe/build.log"
    fail "stage one did not build $fixture with IYI_VERIFY_PASSES=1"
  elif ! cmp -s "$WORK/growth/exe/probe" "$WORK/exe/$fixture/plain/probe"; then
    fail "stage one built a different $fixture with IYI_VERIFY_PASSES=1"
  fi
done
[ "$failures" -ne "$threads_failures" ] || echo '  stage one on 1 and on 8 threads: the plain and the release executable it builds with IYI_COMPILER_THREADS unset'
# A function with exception funclets (Windows) is not a thread's to make; the constants its tail pools are the module's all
# the same (native/driver NativeStream#adopt_globals).
funclet_failures="$failures"
mkdir -p "$WORK/funclet/serial" "$WORK/funclet/threaded"
if ! IYI_VERIFY_PASSES=1 "$STAGE1" build --release --cross-compile --target x86_64-windows-msvc -o "$WORK/funclet/serial/probe" "$FIX/funclet.iyi" >"$WORK/funclet/serial.log" 2>&1 ||
   ! "$STAGE1" build --release --cross-compile --target x86_64-windows-msvc -o "$WORK/funclet/threaded/probe" "$FIX/funclet.iyi" >"$WORK/funclet/threaded.log" 2>&1; then
  cat "$WORK"/funclet/*.log
  fail 'funclet: stage one did not cross-compile it at --release'
elif ! cmp -s "$WORK"/funclet/serial/probe* "$WORK"/funclet/threaded/probe*; then
  fail 'funclet: the object made on the threads differs from the one made on the module'
fi
[ "$failures" -ne "$funclet_failures" ] || echo '  funclet: the windows object made on the threads is the one made on the module'

echo '== 4. every sample: the plain and the release build agree'
# The comparison is shown to tell two runs apart by each thing it reads, on shell scripts run as a sample is.
control() {
  mkdir -p "$WORK/control/$1" && printf '#!/bin/sh\n%s\n' "$2" >"$WORK/control/$1/program" &&
    chmod +x "$WORK/control/$1/program" && run_program "$WORK/control/$1/program" "$WORK/control/$1"
}
base_status="$(control base 'echo out; echo err >&2; exit 3')"
twin_status="$(control twin 'echo out; echo err >&2; exit 3')"
out_status="$(control out 'echo other; echo err >&2; exit 3')"
err_status="$(control err 'echo out; echo other >&2; exit 3')"
exit_status="$(control exit 'echo out; echo err >&2; exit 4')"
if [ "$base_status" != 3 ] || [ -n "$(runs_differ "$WORK/control/base" "$base_status" "$WORK/control/twin" "$twin_status")" ] ||
   [ "$(runs_differ "$WORK/control/base" "$base_status" "$WORK/control/out" "$out_status")" != 'stdout differs' ] ||
   [ "$(runs_differ "$WORK/control/base" "$base_status" "$WORK/control/err" "$err_status")" != 'stderr differs' ] ||
   [ "$(runs_differ "$WORK/control/base" "$base_status" "$WORK/control/exit" "$exit_status")" != 'exit status 3 against 4' ]; then
  fail 'the run comparison did not tell its control runs apart'
else
  echo '  the run comparison tells runs apart by exit status, stdout and stderr'
fi
built=0
refused=0
total=0
for sample in samples/iyi/*.iyi; do
  [ -f "$sample" ] || { fail 'no sample programs found'; break; }
  name="$(basename "$sample" .iyi)"
  total=$((total + 1))
  plain="$WORK/samples/plain/$name"
  release="$WORK/samples/release/$name"
  plain_rc=0
  release_rc=0
  "$STAGE1" build -o "$plain" "$sample" >"$plain.log" 2>&1 || plain_rc=$?
  IYI_VERIFY_PASSES=1 "$STAGE1" build --release -o "$release" "$sample" >"$release.log" 2>&1 || release_rc=$?
  if [ "$plain_rc" -eq 0 ] && [ "$release_rc" -eq 0 ] && [ -f "$plain" ] && [ -f "$release" ]; then
    mkdir -p "$WORK/runs/$name.plain" "$WORK/runs/$name.release"
    plain_status="$(run_program "$plain" "$WORK/runs/$name.plain")"
    release_status="$(run_program "$release" "$WORK/runs/$name.release")"
    case "$plain_status" in
      *[!0-9]*|'') fail "$sample: the plain executable did not exit normally ($plain_status)"; continue ;;
    esac
    difference="$(runs_differ "$WORK/runs/$name.plain" "$plain_status" "$WORK/runs/$name.release" "$release_status")"
    if [ -n "$difference" ]; then
      fail "$sample: the plain and the release executable differ: $difference"
      diff "$WORK/runs/$name.plain/stdout" "$WORK/runs/$name.release/stdout" | head -10
      diff "$WORK/runs/$name.plain/stderr" "$WORK/runs/$name.release/stderr" | head -10
    else
      built=$((built + 1))
    fi
    # The release tier's tail on the back end's threads, with nothing kept and then over what that build kept, writes what
    # the whole tier on the module wrote.
    threaded="$WORK/samples/threaded/$name"
    rm -rf "$WORK/tail-cache"
    for threads in 1 8; do
      rm -f "$threaded"
      if ! IYI_CACHE_DIR="$WORK/tail-cache" IYI_COMPILER_THREADS="$threads" "$STAGE1" build --release -o "$threaded" "$sample" >"$threaded.log" 2>&1; then
        fail "$sample: the release build did not build on $threads threads"
        head -5 "$threaded.log"
      elif ! cmp -s "$threaded" "$release"; then
        fail "$sample: the release build on $threads threads differs from the IYI_VERIFY_PASSES=1 one"
      fi
    done
  elif [ "$plain_rc" -eq 1 ] && [ "$release_rc" -eq 1 ] && [ ! -e "$plain" ] && [ ! -e "$release" ]; then
    plain_line="$(first_line "$plain.log")"
    release_line="$(first_line "$release.log")"
    case "$plain_line" in
      'Error: '*|'iyi: panic: '*)
        if [ "$plain_line" = "$release_line" ]; then
          refused=$((refused + 1))
        else
          fail "$sample: the two builds refused differently"
          printf '  plain:   %s\n  release: %s\n' "$plain_line" "$release_line"
        fi
        ;;
      *) fail "$sample: the plain build exited 1 without a diagnostic: $plain_line" ;;
    esac
  else
    fail "$sample: the plain build exited $plain_rc and the release build $release_rc"
    head -5 "$release.log"
  fi
done
echo "  $total samples: $built build at both tiers and run the same, $refused refuse the same at both"
[ "$built" -gt 0 ] || fail 'no sample was built at both tiers'

echo '== 5. mutation proofs'
# Each check rebuilds the tool or stage one from the mutated source and answers 1 only when the mutant shows the
# changed tier. A mutant that does not build, or that shows neither the baseline nor the changed tier, is an
# invalid proof (2), which prove_mutation reports as a failure.
check_release_ir_unoptimized() {
  [ -s "$WORK/ir/release.o0.ir" ] && [ -s "$WORK/ir/release.release.ir" ] || { echo 'INVALID: the IR baseline is missing'; return 2; }
  hosted_build "$WORK/mutant/tool" tools/compile_native.iyi "$WORK/mutant/tool.build.log" || { cat "$WORK/mutant/tool.build.log"; return 2; }
  emit_ir "$WORK/mutant/tool" release "$WORK/mutant/release.ir" "$WORK/mutant/release.trace" --release || { cat "$WORK/mutant/release.trace"; return 2; }
  if cmp -s "$WORK/mutant/release.ir" "$WORK/ir/release.o0.ir" && [ "$(phases_passed "$WORK/mutant/release.trace")" = "$PLAIN_PHASES" ]; then
    echo 'decisive: --release emitted the unoptimized IR and ran no opt phase'
    return 1
  fi
  cmp -s "$WORK/mutant/release.ir" "$WORK/ir/release.release.ir" && return 0
  echo 'INVALID: the mutant emitted neither the unoptimized nor the release IR'
  return 2
}
check_plain_ir_optimized() {
  [ -s "$WORK/ir/tier.plain.ir" ] && [ -s "$WORK/ir/tier.release.ir" ] || { echo 'INVALID: the IR baseline is missing'; return 2; }
  hosted_build "$WORK/mutant/tool" tools/compile_native.iyi "$WORK/mutant/tool.build.log" || { cat "$WORK/mutant/tool.build.log"; return 2; }
  emit_ir "$WORK/mutant/tool" tier "$WORK/mutant/tier.ir" "$WORK/mutant/tier.trace" || { cat "$WORK/mutant/tier.trace"; return 2; }
  if cmp -s "$WORK/mutant/tier.ir" "$WORK/ir/tier.release.ir"; then
    echo 'decisive: a build with no flag emitted the release IR'
    return 1
  fi
  cmp -s "$WORK/mutant/tier.ir" "$WORK/ir/tier.plain.ir" && return 0
  echo 'INVALID: the mutant emitted neither the unoptimized nor the release IR'
  return 2
}
check_release_exe_plain() {
  [ -s "$WORK/exe/release/o0/probe" ] && [ -s "$WORK/exe/release/release/probe" ] || { echo 'INVALID: the executable baseline is missing'; return 2; }
  hosted_build "$WORK/mutant/iyi" stage1.iyi "$WORK/mutant/stage1.build.log" || { cat "$WORK/mutant/stage1.build.log"; return 2; }
  build_fixture "$WORK/mutant/iyi" release "$WORK/mutant/exe" --release || { cat "$WORK/mutant/exe/build.log"; return 2; }
  if cmp -s "$WORK/mutant/exe/probe" "$WORK/exe/release/o0/probe"; then
    echo 'decisive: --release built the plain executable'
    return 1
  fi
  cmp -s "$WORK/mutant/exe/probe" "$WORK/exe/release/release/probe" && return 0
  echo 'INVALID: the mutant built neither the plain nor the release executable'
  return 2
}
check_plain_exe_optimized() {
  [ -s "$WORK/exe/tier/plain/probe" ] && [ -s "$WORK/exe/tier/release/probe" ] || { echo 'INVALID: the executable baseline is missing'; return 2; }
  hosted_build "$WORK/mutant/iyi" stage1.iyi "$WORK/mutant/stage1.build.log" || { cat "$WORK/mutant/stage1.build.log"; return 2; }
  build_fixture "$WORK/mutant/iyi" tier "$WORK/mutant/exe" || { cat "$WORK/mutant/exe/build.log"; return 2; }
  if cmp -s "$WORK/mutant/exe/probe" "$WORK/exe/tier/release/probe"; then
    echo 'decisive: a build with no flag is the release executable'
    return 1
  fi
  cmp -s "$WORK/mutant/exe/probe" "$WORK/exe/tier/plain/probe" && return 0
  echo 'INVALID: the mutant built neither the plain nor the release executable'
  return 2
}
check_plain_exe_unoptimized() {
  [ -s "$WORK/exe/tier/plain/probe" ] && [ -s "$WORK/exe/tier/o0/probe" ] || { echo 'INVALID: the executable baseline is missing'; return 2; }
  hosted_build "$WORK/mutant/iyi" stage1.iyi "$WORK/mutant/stage1.build.log" || { cat "$WORK/mutant/stage1.build.log"; return 2; }
  build_fixture "$WORK/mutant/iyi" tier "$WORK/mutant/exe" || { cat "$WORK/mutant/exe/build.log"; return 2; }
  if cmp -s "$WORK/mutant/exe/probe" "$WORK/exe/tier/o0/probe"; then
    echo 'decisive: a build with no flag is the -O 0 executable'
    return 1
  fi
  cmp -s "$WORK/mutant/exe/probe" "$WORK/exe/tier/plain/probe" && return 0
  echo 'INVALID: the mutant built neither the plain nor the -O 0 executable'
  return 2
}
check_debug_optimized() {
  [ -s "$WORK/exe/tier/debug_o0/probe" ] || { echo 'INVALID: the executable baseline is missing'; return 2; }
  hosted_build "$WORK/mutant/iyi" stage1.iyi "$WORK/mutant/stage1.build.log" || { cat "$WORK/mutant/stage1.build.log"; return 2; }
  build_fixture "$WORK/mutant/iyi" tier "$WORK/mutant/exe" --debug || { cat "$WORK/mutant/exe/build.log"; return 2; }
  cmp -s "$WORK/mutant/exe/probe" "$WORK/exe/tier/debug_o0/probe" && return 0
  echo 'decisive: a build with --debug alone is optimized'
  return 1
}
prove_mutation '--debug alone runs the default tier' "$COMPILER_SRC" \
  '(wasm32? || @config.debug_info)' \
  'wasm32?' -- check_debug_optimized || fail 'mutation: --debug alone runs the default tier'
prove_mutation 'the back end leaves the default tier out' "$REPO/src/compiler/native/driver.iyi" \
  '    return fn if @passes.empty?' \
  '    return fn' -- check_plain_exe_unoptimized || fail 'mutation: the back end leaves the default tier out'
prove_mutation 'the pipeline ignores the tier it was given' "$COMPILER_SRC" \
  '    tier_passes(tier)' \
  '    tier_passes(OptTier::None)' -- check_release_ir_unoptimized || fail 'mutation: the pipeline ignores the tier'
prove_mutation 'the tool gives --release no tier' "$TOOL_SRC" \
  $'      elsif args[i] == "--release" || args[i] == "-O3"\n        opt_tier = OptTier::Release' \
  $'      elsif args[i] == "--release" || args[i] == "-O3"\n        opt_tier = OptTier::None' -- check_release_ir_unoptimized || fail 'mutation: the tool gives --release no tier'
prove_mutation 'the tool runs the release tier with no flag' "$TOOL_SRC" \
  $'    opt_tier = OptTier::Default\n    i = 3' \
  $'    opt_tier = OptTier::Release\n    i = 3' -- check_plain_ir_optimized || fail 'mutation: the tool runs the release tier with no flag'
prove_mutation 'the command gives --release no tier' "$EXECUTE_SRC" \
  '    config.opt_tier = OptTier::Release unless opts.optimization_mode == "0"' \
  '    config.opt_tier = OptTier::None unless opts.optimization_mode == "0"' -- check_release_exe_plain || fail 'mutation: the command gives --release no tier'
prove_mutation 'the command runs the release tier with no flag' "$EXECUTE_SRC" \
  '    config.opt_tier = OptTier::Release unless opts.optimization_mode == "0"' \
  '    config.opt_tier = OptTier::Release' -- check_plain_exe_optimized || fail 'mutation: the command runs the release tier with no flag'
prove_mutation 'a configuration that names no tier gets the release tier' "$COMPILER_SRC" \
  '    @opt_tier : OptTier = OptTier::Default,' \
  '    @opt_tier : OptTier = OptTier::Release,' -- check_plain_exe_optimized || fail 'mutation: a configuration that names no tier gets the release tier'
check_ir_tier_taken() {
  hosted_build "$WORK/mutant/tool" tools/compile_native.iyi "$WORK/mutant/tool.build.log" || { cat "$WORK/mutant/tool.build.log"; return 2; }
  rm -f "$WORK/mutant/untyped.out"
  local rc=0
  "$WORK/mutant/tool" "$WORK/ir/tier.plain.ir" -o "$WORK/mutant/untyped.out" --release >"$WORK/mutant/untyped.stdout" 2>"$WORK/mutant/untyped.err" || rc=$?
  if [ "$rc" -eq 0 ] && [ -e "$WORK/mutant/untyped.out" ]; then
    echo 'decisive: an IR input took --release and built'
    return 1
  fi
  [ "$rc" -eq 1 ] && [ ! -e "$WORK/mutant/untyped.out" ] &&
    grep -Fxq "iyi-compile-native: --release optimizes a source program, and $WORK/ir/tier.plain.ir is already IR" "$WORK/mutant/untyped.err" && return 0
  echo "INVALID: the mutant neither built nor refused by name (exit $rc)"
  cat "$WORK/mutant/untyped.err"
  return 2
}
check_release_flag_unset() {
  hosted_build "$WORK/mutant/tool" tools/compile_native.iyi "$WORK/mutant/tool.build.log" || { cat "$WORK/mutant/tool.build.log"; return 2; }
  local printed
  printed="$(flag_printed "$WORK/mutant/tool" "$WORK/mutant/flag" --release)" || { echo 'INVALID: the mutant did not build the program'; cat "$WORK/mutant/flag/build.log" 2>/dev/null; return 2; }
  if [ "$printed" = 'release flag: false' ]; then
    echo 'decisive: built with --release, the program read the release flag as unset'
    return 1
  fi
  [ "$printed" = 'release flag: true' ] && return 0
  echo "INVALID: the program printed '$printed'"
  return 2
}
prove_mutation 'the tool takes a tier flag on an IR input' "$TOOL_SRC" \
  '    fail("#{tier_flag} optimizes a source program, and #{input} is already IR") if !tier_flag.empty? && !input.ends_with?(".iyi")' \
  '    fail("#{tier_flag} optimizes a source program, and #{input} is already IR") if false' -- check_ir_tier_taken || fail 'mutation: the tool takes a tier flag on an IR input'
prove_mutation 'the tool does not pass --release on as the flag' "$TOOL_SRC" \
  '      config.release = opt_tier == OptTier::Release && single_module' \
  '      config.release = false' -- check_release_flag_unset || fail 'mutation: the tool does not pass --release on as the flag'
# The setter checks the value and must also hand it to the collector: a mutant that only checks reads back 200.
check_growth_not_set() {
  [ -x "$WORK/growth/readback" ] || { echo 'INVALID: the readback baseline is missing'; return 2; }
  "$IYI" build -o "$WORK/mutant/readback" "$WORK/growth/readback.iyi" >"$WORK/mutant/readback.build.log" 2>&1 || { cat "$WORK/mutant/readback.build.log"; return 2; }
  local printed
  printed="$(growth_read "$WORK/mutant/readback" 400)"
  if [ "$printed" = 'growth 200' ]; then
    echo 'decisive: with IYI_GC_GROWTH=400 the collector kept a growth of 200'
    return 1
  fi
  [ "$printed" = 'growth 400' ] && return 0
  echo "INVALID: the mutant readback printed '$printed'"
  return 2
}
prove_mutation 'IYI_GC_GROWTH is checked and never handed to the collector' "$GROWTH_SRC" \
  '    IyiMark.growth = percent' \
  '    percent' -- check_growth_not_set || fail 'mutation: IYI_GC_GROWTH is checked and never handed to the collector'
# A ceiling that stays at 4 GiB, and one that passes the control group's limit by.
check_ceiling_changed() {
  "$IYI" build -o "$WORK/mutant/machine" "$WORK/growth/machine.iyi" >"$WORK/mutant/machine.build.log" 2>&1 || { cat "$WORK/mutant/machine.build.log"; return 2; }
  local printed
  printed="$(machine_read "$WORK/mutant/machine")"
  if [ "$printed" != "$MACHINE_EXPECTED" ]; then
    echo "decisive: the ceiling read '$printed'"
    return 1
  fi
  return 0
}
prove_mutation 'the ceiling stays at 4 GiB' "$GROWTH_SRC" \
  '    quarter < CEILING_MOST ? quarter : CEILING_MOST' \
  '    CEILING_LEAST' -- check_ceiling_changed || fail 'mutation: the ceiling stays at 4 GiB'
prove_mutation 'the ceiling passes the control group limit by' "$GROWTH_SRC" \
  '    memory = limit > 0_u64 && limit < physical ? limit : physical' \
  '    memory = physical' -- check_ceiling_changed || fail 'mutation: the ceiling passes the control group limit by'

# check_tail_apart <source> [flags]: the mutant's release build on the threads against its own on the module.
check_tail_apart() {
  local source="$1"
  shift
  hosted_build "$WORK/mutant/iyi" stage1.iyi "$WORK/mutant/stage1.build.log" || { cat "$WORK/mutant/stage1.build.log"; return 2; }
  rm -rf "$WORK/mutant/tail-cache" "$WORK/mutant/serial" "$WORK/mutant/threaded"
  mkdir -p "$WORK/mutant/serial" "$WORK/mutant/threaded"
  IYI_CACHE_DIR="$WORK/mutant/tail-cache" IYI_VERIFY_PASSES=1 "$WORK/mutant/iyi" build --release "$@" -o "$WORK/mutant/serial/probe" "$source" >"$WORK/mutant/serial.log" 2>&1 ||
    { echo 'INVALID: the mutant did not build on the module'; cat "$WORK/mutant/serial.log"; return 2; }
  rm -rf "$WORK/mutant/tail-cache"
  if ! IYI_CACHE_DIR="$WORK/mutant/tail-cache" "$WORK/mutant/iyi" build --release "$@" -o "$WORK/mutant/threaded/probe" "$source" >"$WORK/mutant/threaded.log" 2>&1; then
    echo "decisive: the release build on the threads failed: $(first_line "$WORK/mutant/threaded.log")"
    return 1
  fi
  # File by file: a macOS build writes probe.dwarf beside probe.
  diff -r -q "$WORK/mutant/serial" "$WORK/mutant/threaded" >/dev/null && return 0
  echo 'decisive: the release build on the threads differs from the one on the module'
  return 1
}
prove_mutation 'the release tier keeps what its code no longer reaches' "$COMPILER_SRC" \
  'made.sweeps = release if made' \
  'made.sweeps = false if made' -- check_tail_apart samples/iyi/basics.iyi || fail 'mutation: the release tier keeps what its code no longer reaches'
# A pass run again over what it settled often writes the same code; this program is one where it does not.
prove_mutation 'a thread runs again what the head left settled' "$REPO/src/compiler/ir/function.iyi" \
  '    made.settled = @settled # copied-settled' \
  '    made.settled = 0_u64' -- check_tail_apart bench/fixtures/compile_late_again/main.iyi || fail 'mutation: a thread runs again what the head left settled'
prove_mutation 'a thread forgets which functions may jump' "$REPO/src/compiler/ir/function.iyi" \
  '    made.jump_free = @jump_free # copied-jumps' \
  '    made.jump_free = false' -- check_tail_apart "$FIX/tailjump.iyi" || fail 'mutation: a thread forgets which functions may jump'
prove_mutation 'a function no thread made leaves its constants out' "$REPO/src/compiler/native/driver.iyi" \
  '      @views[0].take_globals.each { |g| @module.adopt_global(g) }' \
  '      @views[0].take_globals' -- check_tail_apart "$FIX/funclet.iyi" --cross-compile --target x86_64-windows-msvc || fail 'mutation: a function no thread made leaves its constants out'

echo '== 6. the release tier compiles the compiler'
ROOT_MIN_GB="${SELFHOST_PIPELINE_ROOT_MIN_GB:-12}"
HOST_GB=0
if [ "$HOST_ID" = darwin-arm64 ]; then
  HOST_GB="$({ /usr/sbin/sysctl -n hw.memsize 2>/dev/null || sysctl -n hw.memsize; } | awk '{ printf "%.0f", int($1 / 1073741824) }')"
  case "$HOST_GB:$ROOT_MIN_GB" in
    *[!0-9:]*|:*|*:) fail 'cannot determine the host memory or the required memory in GB'; HOST_GB=0; ROOT_MIN_GB=0 ;;
  esac
fi
if [ "$HOST_ID" != darwin-arm64 ]; then
  host_limited 'native_opt_pipeline: section 6 runs the compile_native root it builds at the release tier, a darwin arm64 executable; it is measured on macOS arm64 only'
elif [ "$HOST_GB" -lt "$ROOT_MIN_GB" ]; then
  echo "SKIPPED by host: the stages build src/compiler/tools/compile_native.iyi, which needs $ROOT_MIN_GB GB; this host has $HOST_GB GB"
elif [ "$failures" -eq 0 ]; then
  # As bench/selfhost_fixed_point_exercise.sh builds its stages: one source path (a symlink to this checkout), one
  # working directory, one IYI_PATH and one output basename, so only the compiler that runs differs.
  ROOT=src/compiler/tools/compile_native.iyi
  NAME=iyi-compile-native
  SRC="$WORK/src"
  ln -sfn "$REPO" "$SRC" && mkdir -p "$WORK/r2" "$WORK/r3" || { echo 'FAIL: cannot prepare the stage directories'; stop; }
  # release_stage <n> <tool>: <tool> builds the compiler's source at --release into r<n>.
  release_stage() {
    local n="$1" tool="$2" out="$WORK/r$1/$NAME" log="$WORK/r$1.log" rc=0
    (cd "$SRC" && IYI_PATH="$SRC/src" /usr/bin/time -l "$tool" "$ROOT" -o "$out" --pipeline typed --prelude --probe-phase --release >"$WORK/r$n.probe" 2>"$log") || rc=$?
    printf '  stage %s at --release: rc=%s phases=%s peak_rss=%s MB time=%s s\n' "$n" "$rc" "$(phases_passed "$WORK/r$n.probe" | tr ' ' ',')" \
      "$(awk '/maximum resident set size/ { r = int($1 / 1048576) } END { print (r == "" ? "?" : r) }' "$log")" \
      "$(awk '$2 == "real" && $4 == "user" { w = $1 } END { print (w == "" ? "?" : w) }' "$log")"
    [ "$rc" -eq 0 ] && [ -x "$out" ] || { tail -20 "$log"; return 1; }
  }
  if ! release_stage 2 "$TOOL"; then
    fail 'the tool did not build its own source at --release'
  elif ! release_stage 3 "$WORK/r2/$NAME"; then
    fail 'the compiler built at the release tier did not build its own source at --release'
  elif ! cmp -s "$WORK/r2/$NAME" "$WORK/r3/$NAME"; then
    fail "the release tier does not reproduce itself: stage two is $(wc -c <"$WORK/r2/$NAME" | tr -d ' ') bytes, stage three $(wc -c <"$WORK/r3/$NAME" | tr -d ' ')"
    cmp "$WORK/r2/$NAME" "$WORK/r3/$NAME" | head -1
  else
    echo "  the compiler built at the release tier builds itself again to the same $(wc -c <"$WORK/r2/$NAME" | tr -d ' ') bytes"
  fi
else
  echo '  not run: an earlier section failed'
fi

if [ "$failures" -eq 0 ]; then
  echo 'ALL NATIVE OPT PIPELINE CHECKS PASSED'
  exit 0
fi
echo "SOME NATIVE OPT PIPELINE CHECKS FAILED ($failures)"
exit 1
