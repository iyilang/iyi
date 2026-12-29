#!/usr/bin/env bash
# Exercises `std/icmp`.
#
#     bash bench/std_icmp_exercise.sh
#
# Runs bench/std_icmp_exercise.iyi plain and --release against this
# machine's loopback; as root on Linux, runs it again in network namespaces
# whose loopback ignores pings, for the timeout and the cancelled wait, and
# then with the pings answered from here - late, all together, and some
# wrongly - each over the raw and the datagram socket; type-checks the
# other platforms' arms; and proves on broken copies of the module that
# the checks can fail.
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
echo "== a host that does not answer, and one that answers late and wrongly"
cat > "$WORK/lonely.py" <<'PY'
# lonely.py <ping_group_range> <silent|crowd|mangled> <host> <command...>:
# runs the command in this network namespace, with the mode and the host,
# its loopback's 127.0.0.1 or ::1, as its last arguments.
import fcntl, select, socket, struct, subprocess, sys, threading, time

host = sys.argv[3]
six = ":" in host
# lo up (SIOCSIFFLAGS, IFF_UP), its pings ignored by the kernel.
fcntl.ioctl(socket.socket(), 0x8914, struct.pack("16sH14x", b"lo", 1))
with open("/proc/sys/net/ipv4/ping_group_range", "w") as f: f.write(sys.argv[1])
ignore = "/proc/sys/net/ipv6/icmp/echo_ignore_all" if six else "/proc/sys/net/ipv4/icmp_echo_ignore_all"
with open(ignore, "w") as f: f.write("1")
if six:
    socket.socket(socket.AF_INET6, socket.SOCK_DGRAM).bind((host, 0))

def reply(raw, request, data):
    body = bytearray(request[:8]) + data
    body[0] = 129 if six else 0
    body[2:4] = b"\0\0"
    if not six:
        # An ICMPv6 checksum is the kernel's to fill in.
        padded = bytes(body) + b"\0" * (len(body) % 2)
        total = sum(struct.unpack("!%dH" % (len(padded) // 2), padded))
        while total >> 16:
            total = (total & 0xFFFF) + (total >> 16)
        body[2:4] = struct.pack("!H", ~total & 0xFFFF)
    raw.sendto(bytes(body), (host, 0))

# Every echo request is held until none has come for 150 ms, and then all
# are answered at once: a crowd's replies arrive together, as they do from
# a network, where the kernel's own come back one by one, each before the
# next request is sent. A request's size says how it is answered: 100 with
# a byte of the data changed, 101 with the data cut short, 102 with a
# changed reply and then, 300 ms on, the true one.
def answer(raw):
    held = []
    while True:
        if select.select([raw], [], [], 0.15 if held else None)[0]:
            packet = raw.recv(70000)
            # An IPv4 message comes behind its header.
            start = 0 if six else (packet[0] & 15) * 4
            if packet[start] == (128 if six else 8):
                held.append(packet[start:])
            continue
        for request in held:
            data = bytearray(request[8:])
            if len(data) == 100 or len(data) == 102:
                data[50] ^= 1
            if len(data) == 101:
                data = data[:91]
            reply(raw, request, bytes(data))
        if any(len(request) == 110 for request in held):
            time.sleep(0.3)
            for request in held:
                if len(request) == 110:
                    reply(raw, request, request[8:])
        held = []

if sys.argv[2] != "silent":
    if six:
        raw = socket.socket(socket.AF_INET6, socket.SOCK_RAW, socket.IPPROTO_ICMPV6)
    else:
        raw = socket.socket(socket.AF_INET, socket.SOCK_RAW, socket.IPPROTO_ICMP)
    # SO_RCVBUFFORCE: the crowd's requests wait here.
    raw.setsockopt(socket.SOL_SOCKET, 33, 1 << 24)
    threading.Thread(target=answer, args=(raw,), daemon=True).start()
sys.exit(subprocess.call(sys.argv[4:] + [sys.argv[2], host]))
PY
# lonely <ping_group_range> <mode> <host> <command...>
lonely() { unshare -n "$PY" "$WORK/lonely.py" "$@"; }
LONELY=""
if [ "$(uname -s)" = Linux ] && [ "$(id -u)" = 0 ] && [ -n "$PY" ] && [ -x "$WORK/plain" ] &&
   lonely "1 0" silent 127.0.0.1 /bin/true >/dev/null 2>&1; then
  LONELY=1
  hosts="127.0.0.1"
  if [ -n "$V6" ]; then
    if lonely "1 0" silent ::1 /bin/true >/dev/null 2>&1; then
      hosts="127.0.0.1 ::1"
    else
      echo "  SKIPPED: ::1, which a namespace here does not have or cannot silence"
    fi
  fi
  for host in $hosts; do
    for range in "1 0" "0 0"; do
      for mode in silent crowd mangled; do
        case "$mode" in
          silent) said="SILENT CHECKS PASSED" does="times out and is cancelled" ;;
          crowd) said="CROWD CHECKS PASSED" does="400 at once, then 10 of the longest, get each its own reply" ;;
          *) said="MANGLED CHECKS PASSED" does="a changed and a cut reply are not taken for the reply" ;;
        esac
        if lonely "$range" "$mode" "$host" "$WORK/plain" >"$WORK/lonely.out" 2>&1 && grep -q "$said" "$WORK/lonely.out"; then
          echo "  $host, ping_group_range $range: $does"
        else
          echo "  $host, ping_group_range $range, $mode:"
          sed 's/^/    /' "$WORK/lonely.out"
          status=1
        fi
      done
    done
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
# breaks <label> <old> <new> [mode]: the exercise fails on the module with
# *old* replaced; a mode runs the namespace's checks of that name, over the
# raw socket.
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
  if [ -n "${4:-}" ]; then
    lonely "1 0" "$4" 127.0.0.1 "$WORK/broken" >"$WORK/broken.out" 2>&1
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
  if [ -n "$LONELY" ]; then
    breaks "a timeout longer than asked" 'started + timeout_ms.to_i64 * 1000000_i64' 'started + timeout_ms.to_i64 * 20000000_i64' silent
    breaks "a raw socket that keeps every message" 'only(fd, token, v6) if own_id' 'own_id' crowd
    breaks "data compared only where it is random" 'while index < request.size' 'while index < request.size && index < 16' mangled
  fi
fi

echo
if [ "$status" -eq 0 ]; then
  echo "the std/icmp exercise holds"
else
  echo "the std/icmp exercise did not hold"
fi
exit "$status"
