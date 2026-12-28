#!/usr/bin/env bash
# Exercises `std/icmp`.
#
#     bash bench/std_icmp_exercise.sh
#
# Runs bench/std_icmp_exercise.iyi plain and --release against this
# machine's loopback; as root on Linux, runs it again in network namespaces
# whose loopback ignores pings, for the timeout and the cancelled wait, over
# the raw and the datagram socket; type-checks the other platforms' arms;
# and proves on broken copies of the module that the checks can fail.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
# The gate runs the compiler the caller names; bin/iyi is a POSIX shell
# wrapper a Windows build cannot run.
IYI="${IYI:-$REPO/bin/iyi}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# A native compiler cannot resolve this shell's own path mapping, and the
# search path's separator is the platform's.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    REPO="$(cygpath -m "$REPO")"
    WORK="$(cygpath -m "$WORK")"
    PSEP=';'
    ;;
  *) PSEP=':' ;;
esac

# A machine can answer `python3` with a store stub, so it is proven to run.
PY=""
for candidate in python3 python; do
  if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import sys' >/dev/null 2>&1; then
    PY="$candidate"
    break
  fi
done

status=0
SEARCH="$REPO/src${PSEP}$REPO/samples/iyi"
export IYI_PATH="$SEARCH"
EXERCISE="$REPO/bench/std_icmp_exercise.iyi"

# IPv6 is asked of a loopback that has it.
V6=""
if [ -n "$PY" ] && "$PY" -c 'import socket; socket.socket(socket.AF_INET6, socket.SOCK_DGRAM).bind(("::1", 0))' >/dev/null 2>&1; then
  V6="v6"
fi

for mode in plain release; do
  echo "== the std/icmp exercise, $mode build"
  flags=""
  [ "$mode" = release ] && flags="--release"
  # shellcheck disable=SC2086
  if ! "$IYI" build $flags -o "$WORK/$mode" "$EXERCISE" >"$WORK/$mode.log" 2>&1; then
    echo "  build failed"
    tail -12 "$WORK/$mode.log"
    status=1
    continue
  fi
  # shellcheck disable=SC2086
  "$WORK/$mode" $V6 >"$WORK/$mode.out" 2>&1
  code=$?
  sed 's/^/  /' "$WORK/$mode.out"
  if [ "$code" -ne 0 ] || ! grep -q "ALL CHECKS PASSED" "$WORK/$mode.out"; then
    echo "  $mode: exited $code"
    status=1
  fi
done
[ -n "$V6" ] || echo "  SKIPPED: IPv6, which this machine's loopback does not have"

echo
echo "== a host that does not answer"
cat > "$WORK/silent.py" <<'PY'
import fcntl, os, socket, struct, sys
# lo up (SIOCSIFFLAGS, IFF_UP), its pings ignored.
fcntl.ioctl(socket.socket(), 0x8914, struct.pack("16sH14x", b"lo", 1))
with open("/proc/sys/net/ipv4/icmp_echo_ignore_all", "w") as f: f.write("1")
with open("/proc/sys/net/ipv4/ping_group_range", "w") as f: f.write(sys.argv[1])
os.execv(sys.argv[2], sys.argv[2:])
PY
# silent <binary> <ping_group_range>
silent() { unshare -n "$PY" "$WORK/silent.py" "$2" "$1" silent; }
SILENT=""
if [ "$(uname -s)" = Linux ] && [ "$(id -u)" = 0 ] && [ -n "$PY" ] && [ -x "$WORK/plain" ] &&
   unshare -n "$PY" "$WORK/silent.py" "1 0" /bin/true >/dev/null 2>&1; then
  SILENT=1
  for range in "1 0" "0 0"; do
    if silent "$WORK/plain" "$range" >"$WORK/silent.out" 2>&1 && grep -q "SILENT CHECKS PASSED" "$WORK/silent.out"; then
      echo "  times out and is cancelled (ping_group_range $range)"
    else
      sed 's/^/  /' "$WORK/silent.out"
      status=1
    fi
  done
else
  echo "  SKIPPED: it takes root on Linux and a network namespace"
fi

echo
echo "== every platform's arm type-checks"
for target in x86_64-linux-gnu aarch64-linux-gnu aarch64-apple-darwin x86_64-pc-windows-msvc; do
  if "$IYI" build --no-codegen --target "$target" -o "$WORK/cross" "$EXERCISE" >"$WORK/cross.log" 2>&1; then
    echo "  $target"
  else
    echo "  $target: refused"
    tail -12 "$WORK/cross.log"
    status=1
  fi
done

echo
echo "== proving the checks can fail when the module is broken"
# breaks <label> <old> <new> [silent]: the exercise fails on the module with
# *old* replaced; `silent` runs the namespace's checks.
breaks() {
  mkdir -p "$WORK/patched/std"
  if ! OLD="$2" NEW="$3" "$PY" - "$REPO/src/std/icmp.iyi" "$WORK/patched/std/icmp.iyi" <<'PY'
import os, sys
text = open(sys.argv[1], encoding="utf-8").read()
if text.count(os.environ["OLD"]) != 1:
    raise SystemExit("patch site missing")
open(sys.argv[2], "w", encoding="utf-8", newline="\n").write(text.replace(os.environ["OLD"], os.environ["NEW"]))
PY
  then
    echo "  $1: the patch did not apply"
    status=1
    return
  fi
  if ! IYI_PATH="$WORK/patched${PSEP}$SEARCH" "$IYI" build -o "$WORK/broken" "$EXERCISE" >"$WORK/broken.log" 2>&1; then
    echo "  $1: the broken copy did not build"
    tail -8 "$WORK/broken.log"
    status=1
    return
  fi
  if [ "${4:-}" = silent ]; then
    silent "$WORK/broken" "1 0" >"$WORK/broken.out" 2>&1
  else
    "$WORK/broken" >"$WORK/broken.out" 2>&1
  fi
  if [ $? -eq 0 ]; then
    echo "  $1: the exercise PASSED on a broken module"
    status=1
  elif ! grep -q "ASSERTION FAILED" "$WORK/broken.out"; then
    echo "  $1: died of something else"
    sed 's/^/    /' "$WORK/broken.out"
    status=1
  else
    echo "  $1: caught"
  fi
}
if [ -z "$PY" ]; then
  echo "  SKIPPED: no working python3, so the broken copies could not be made"
else
  breaks "a checksum that does not fold" 'sum = (sum & 0xFFFF_u32) + (sum >> 16)' 'sum = sum & 0xFFFF_u32'
  breaks "a request taken for its reply" '(request[0] == 8_u8 ? 0_u8 : 129_u8)' 'request[0]'
  breaks "an identifier not compared" 'index = own_id ? 4 : 6' 'index = 6'
  if [ -n "$SILENT" ]; then
    breaks "a timeout longer than asked" 'timeout_ms.to_i64 * 1000000_i64' 'timeout_ms.to_i64 * 20000000_i64' silent
  fi
fi

echo
if [ "$status" -eq 0 ]; then
  echo "the std/icmp exercise holds"
else
  echo "the std/icmp exercise did not hold"
fi
exit "$status"
