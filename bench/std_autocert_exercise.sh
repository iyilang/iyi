#!/usr/bin/env bash
# Exercises `std/autocert`: certificates got from an ACME CA as handshakes
# ask for them, kept, and renewed.
#
#     bash bench/std_autocert_exercise.sh
#
# The exercise holds the directory cache, the host policy refusing a name
# before a listener standing for the CA is reached, a failure remembered,
# a cached chain shown under the roots that issued it and refused under
# others, a handshake's wait for an order cut to its deadline against a
# CA that never answers (with `run`, the order going on for the next
# handshake; without, cancelled and not remembered), when a certificate
# is due, and tls-alpn-01's certificate shown under acme-tls/1 alone; it
# runs plain and --release. Python then reads the cache it wrote
# (os.stat's modes, cryptography's keys) and makes handshakes with the
# challenge certificate up (bench/std_autocert_client.py). Where Go is
# here to build Let's Encrypt's Pebble, an HTTPS server in the exercise
# gets its certificates from it while Python's ssl connects: a chain
# verified to Pebble's root, TLS 1.2 too; a name the policy refuses with
# no order in Pebble's log; ten first handshakes at once making one
# order; a name Pebble refuses asked for once in three handshakes; a
# second process taking the first's certificates from the cache with no
# order; http-01 answered on port 80; the cache's modes; from a second
# Pebble that issues certificates for 24 seconds, a renewal seen as a new
# serial before the first certificate ends; a manager that trusts
# only Pebble's minica refusing the chain Pebble issues, not caching it;
# and the server under `Server.serve(workers: 4)` with
# `frozen_tls_config`, run under `IYI_WORKERS=2` and staying up though a
# spawn started the pool before `serve` asked for its four: ten first
# handshakes at once making one order,
# answered on more than one worker, and ten more shown the held
# certificate with no order.
# Then `iyi doc`, the formatting, five targets, the artifacts, and broken
# copies of std/autocert, of std/tls's identity source and of the
# exercise's own pool size, each caught at the check that names it.
#
# Where Pebble runs in CI: the Linux module-exercise shards, whose job
# sets Go up for it (`actions/setup-go`); darwin's and Windows' runners
# run it where their image puts `go` on the PATH, and say so where not.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/end_process.sh"

case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT) PSEP=';' ;;
  *) PSEP=':' ;;
esac

# Windows answers `python3` with a store stub that prints and exits, so the
# interpreter is measured here instead of assumed.
PY=""
for candidate in python3 python; do
  if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import sys' >/dev/null 2>&1; then
    PY="$candidate"
    break
  fi
done
ORACLE=""
[ -n "$PY" ] && "$PY" -c 'from cryptography import x509; import ssl' >/dev/null 2>&1 && ORACLE=yes

IYI="${IYI:-$REPO/bin/iyi}"
WORK="$(mktemp -d)"
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    REPO="$(cygpath -m "$REPO")"
    WORK="$(cygpath -m "$WORK")"
    ;;
esac
CLIENT="$REPO/bench/std_autocert_client.py"

PIDS=""
cleanup() {
  for pid in $PIDS; do
    end_process "$pid"
    wait "$pid" >/dev/null 2>&1
  done
  chmod -R u+w "$WORK" >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

if [ "${IYI_PROOF_INPUTS_DIR+set}" = "set" ]; then
  if [ -z "$IYI_PROOF_INPUTS_DIR" ]; then
    echo "FAIL: IYI_PROOF_INPUTS_DIR must not be empty" >&2
    exit 1
  fi
  case "$(uname -s)" in
    MINGW* | MSYS* | CYGWIN* | Windows_NT)
      case "$IYI_PROOF_INPUTS_DIR" in
        /* | [a-zA-Z]:/* | [a-zA-Z]:\\* | \\\\*) ;;
        *)
          echo "FAIL: IYI_PROOF_INPUTS_DIR must be an absolute path: $IYI_PROOF_INPUTS_DIR" >&2
          exit 1
          ;;
      esac
      command -v cygpath >/dev/null 2>&1 && IYI_PROOF_INPUTS_DIR="$(cygpath -m "$IYI_PROOF_INPUTS_DIR")"
      ;;
    *)
      case "$IYI_PROOF_INPUTS_DIR" in
        /*) ;;
        *)
          echo "FAIL: IYI_PROOF_INPUTS_DIR must be an absolute path: $IYI_PROOF_INPUTS_DIR" >&2
          exit 1
          ;;
      esac
      ;;
  esac
  if [ ! -d "$IYI_PROOF_INPUTS_DIR" ]; then
    echo "FAIL: IYI_PROOF_INPUTS_DIR directory not found: $IYI_PROOF_INPUTS_DIR" >&2
    exit 1
  fi
fi
status=0
export IYI_PATH="$REPO/src${PSEP}$REPO/samples/iyi"

build() {
  local name="$1"
  shift
  if ! "$IYI" build "$@" -o "$WORK/$name" "$REPO/bench/std_autocert_exercise.iyi" >"$WORK/$name.build.log" 2>&1; then
    echo "  $name: build failed"
    tail -12 "$WORK/$name.build.log"
    status=1
    return 1
  fi
}

# local_run <binary> <cache dir> <out>: the exercise's own checks.
local_run() {
  rm -rf "$2"
  "$1" "$2" >"$3" 2>&1
}

# run_own <name> <cache dir> <out>: local_run on the binary `build <name>` wrote.
run_own() {
  local name="$1"
  rm -rf "$2"
  "$WORK/$name" "$2" >"$3" 2>&1
}

echo "== the std/autocert exercise, plain build"
if build autocert-plain; then
  run_own autocert-plain "$WORK/local-cache" "$WORK/plain.out"
  code=$?
  sed 's/^/  /' "$WORK/plain.out"
  if [ "$code" -ne 0 ] || ! grep -q "ALL CHECKS PASSED" "$WORK/plain.out"; then
    echo "  FAIL: the plain build exited $code"
    status=1
  fi
fi

echo
echo "== every section reported"
for phrase in "== the directory cache" "== the host policy, before the CA" "== a failure remembered" \
  "== chains checked to the manager's roots" "== a handshake's wait cut to its deadline" \
  "== when a certificate is due" "== tls-alpn-01 beside the certificates"; do
  if ! grep -qF "$phrase" "$WORK/plain.out" 2>/dev/null; then
    echo "  MISSING: $phrase"
    status=1
  fi
done
[ "$status" -eq 0 ] && echo "  sections reported"

echo
echo "== the same program with optimisation on (--release)"
if build autocert-release --release; then
  run_own autocert-release "$WORK/release-cache" "$WORK/release.out"
  if grep -q "ALL CHECKS PASSED" "$WORK/release.out"; then
    echo "  ALL CHECKS PASSED"
  else
    echo "  FAIL: --release: $(tail -2 "$WORK/release.out")"
    status=1
  fi
fi

echo
echo "== the cache the exercise wrote, by Python's os.stat and cryptography"
if [ -z "$ORACLE" ]; then
  echo "  no python with ssl and cryptography here, so the cache's files go unread by it"
elif ! "$PY" "$CLIENT" modes "$WORK/local-cache"; then
  status=1
fi

echo
echo "== tls-alpn-01 on the HTTPS listener, Python's ssl"
if [ -z "$ORACLE" ]; then
  echo "  no python with ssl and cryptography here, so no handshake is made"
elif ! "$PY" "$CLIENT" alpn "$WORK/autocert-release" "$WORK/alpn"; then
  status=1
fi

echo
echo "== certificates from Let's Encrypt's Pebble"
# Pebble is Let's Encrypt's test ACME server (github.com/letsencrypt/pebble)
# and pebble-challtestsrv its DNS for the challenges: every name resolves
# to 127.0.0.1. Built from source with `go install ...@latest`, as
# std/acme's gate builds them. Two Pebbles: A issues for Pebble's default
# 90 days; B for 24 seconds (a profile's validityPeriod), so that the
# manager's thirty days before expiry is longer than the certificate's
# life and it renews two thirds in, 16 seconds after issue. Both validate
# on the same ports, where one exercise server at a time listens.
# PEBBLE_VA_NOSLEEP takes out the validation's random sleep;
# PEBBLE_AUTHZREUSE=0 makes every order prove its name afresh; and
# PEBBLE_WFE_NONCEREJECT=0 refuses no nonce, so that every newOrder
# request in Pebble's log is one the manager made - std/acme's gate holds
# the badNonce retries.
GO="${GO:-go}"
PEBBLE=""
if [ -z "$ORACLE" ]; then
  if [ "${IYI_PROOF_INPUTS_DIR+set}" = "set" ]; then
    echo "  FAIL: IYI_PROOF_INPUTS_DIR requires Python cryptography to drive Pebble" >&2
    status=1
  else
    echo "  no Go here (or no python with cryptography to drive it), so Pebble is not built and nothing is ordered"
  fi
else
  acquire_res=0
  . "$REPO/bench/pebble_acquire.sh" || acquire_res=$?
  if [ "$acquire_res" -eq 1 ]; then
    status=1
  elif [ "$acquire_res" -eq 2 ]; then
    echo "  no Go here (or no python with cryptography to drive it), so Pebble is not built and nothing is ordered"
  elif [ "$acquire_res" -eq 3 ]; then
    echo "  Pebble could not be fetched or built here (no network?), so nothing is ordered: $(tail -1 "$WORK/go-install.log")"
  elif [ "$acquire_res" -eq 0 ]; then
    mkdir -p "$WORK/pebble"
    # Seven free ports, each held open until all are drawn so none is
    # drawn twice; the Pebbles' configs and the client's setup from them.
    # challtestsrv serves DNS on its port over UDP as well as TCP, and a
    # port free for TCP need not be free for UDP: Windows' DNS Client
    # service holds UDP ports of the ephemeral range on 0.0.0.0 for hours,
    # and on a Windows 11 machine, in 1 of 1,000 startups, challtestsrv's
    # UDP bind on one was refused ("An attempt was made to access a socket
    # in a way forbidden by its access permissions"; netstat named the
    # Dnscache svchost), logged, and its DNS never answered the wait below.
    # So the DNS port is drawn free for both - and drawn at random, not by
    # binding port 0: Windows hands port 0's binds out one after another,
    # TCP's and UDP's each from its own counter (on a Windows 11 machine 25
    # TCP binds got 62746 to 62770, 25 UDP binds 64423 to 64447), so a
    # hundred draws of TCP's next port tried one window of a hundred
    # neighbours for UDP, and a block of them refused for UDP refused every
    # draw: "no port free for both TCP and UDP in 100 draws" on a Windows
    # runner (job 142405704991). Ports drawn at random from 10000 to 32767,
    # below the range each platform hands port 0's binds from, all fail
    # only if most of that range is refused; if they do, the refusals are
    # named, with Windows' excluded port ranges.
    if ! "$PY" - "$WORK/pebble" "$certs" <<'PY'
import json, random, socket, subprocess, sys
out, certs = sys.argv[1], sys.argv[2]
held = []
def draw(udp=False):
    if not udp:
        s = socket.socket()
        s.bind(("127.0.0.1", 0))
        held.append(s)
        return s.getsockname()[1]
    refused = {}
    for _ in range(100):
        port = random.randrange(10000, 32768)
        s = socket.socket()
        u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            which = "TCP"
            s.bind(("127.0.0.1", port))
            which = "UDP"
            u.bind(("127.0.0.1", port))
        except OSError as error:
            s.close()
            u.close()
            refused[f"{which}: {error}"] = refused.get(f"{which}: {error}", 0) + 1
            continue
        held.extend((s, u))
        return port
    print("no port free for both TCP and UDP in 100 random draws from 10000 to 32767, refused:")
    for why, n in sorted(refused.items(), key=lambda r: -r[1]):
        print(f"    {n} x {why}")
    if sys.platform == "win32":
        for proto in ("tcp", "udp"):
            ranges = subprocess.run(["netsh", "int", "ipv4", "show", "excludedportrange", f"protocol={proto}"],
                                    capture_output=True, text=True).stdout
            print(f"  Windows' excluded {proto.upper()} ranges:", " ".join(ranges.split()))
    sys.exit(1)
acme_a, mgmt_a, acme_b, mgmt_b, http01, tlsalpn = (draw() for _ in range(6))
dns = draw(udp=True)
for s in held:
    s.close()
for which, acme, mgmt, validity in (("a", acme_a, mgmt_a, 0), ("b", acme_b, mgmt_b, 24)):
    profile = {"description": "the default"}
    if validity:
        profile["validityPeriod"] = validity
    json.dump({"pebble": {"listenAddress": f"127.0.0.1:{acme}", "managementListenAddress": f"127.0.0.1:{mgmt}",
        "certificate": f"{certs}/localhost/cert.pem", "privateKey": f"{certs}/localhost/key.pem",
        "httpPort": http01, "tlsPort": tlsalpn, "ocspResponderURL": "", "externalAccountBindingRequired": False,
        "domainBlocklist": ["blocked.example"], "retryAfter": {"authz": 1, "order": 1}, "keyAlgorithm": "ecdsa",
        "profiles": {"default": profile}}}, open(f"{out}/{which}.json", "w", newline="\n"))
setup = {"work": out, "minica": f"{certs}/pebble.minica.pem", "tls_port": tlsalpn, "http_port": http01}
for which, acme, mgmt in (("a", acme_a, mgmt_a), ("b", acme_b, mgmt_b)):
    setup[which] = {"directory": f"https://localhost:{acme}/dir", "management": f"https://localhost:{mgmt}",
                    "log": f"{out}/pebble-{which}.log", "root": f"{out}/root-{which}.pem"}
json.dump(setup, open(f"{out}/setup.json", "w", newline="\n"))
open(f"{out}/ports", "w", newline="\n").write(f"{acme_a} {acme_b} {dns}\n")
PY
    then
      echo "  FAIL: no ports for Pebble"
      status=1
    else
      read -r P_A P_B P_DNS <"$WORK/pebble/ports"
      "$GOBIN/pebble-challtestsrv" -defaultIPv4 127.0.0.1 -defaultIPv6 "" -dnsserver "127.0.0.1:$P_DNS" \
        -management "127.0.0.1:0" -http01 "" -https01 "" -tlsalpn01 "" -doh "" >"$WORK/pebble/challtestsrv.log" 2>&1 &
      PIDS="$PIDS $!"
      STARTED="challtestsrv:$!"
      for which in a b; do
        PEBBLE_VA_NOSLEEP=1 PEBBLE_WFE_NONCEREJECT=0 PEBBLE_AUTHZREUSE=0 "$GOBIN/pebble" -config "$WORK/pebble/$which.json" \
          -dnsserver "127.0.0.1:$P_DNS" >"$WORK/pebble/pebble-$which.log" 2>&1 &
        PIDS="$PIDS $!"
        STARTED="$STARTED pebble-$which:$!"
      done
      # Both Pebbles answer their directory, and challtestsrv answers a query
      # for a name the scenarios order: Pebble resolves every validation
      # through it, and one asked before it listens fails at once, the
      # name then remembered as failed - on the project's Mac, three CI jobs
      # at once, the first handshake was refused that way (job 134054737222),
      # and a challtestsrv started 3 s late refuses it every time. On Windows
      # CI this wait ran out three times in 190 runs (jobs 139064806332,
      # 139108403121, 139260265084) and said nothing of why; so what did not
      # answer is named with its last error and, for a directory, the
      # addresses localhost names, and each of the three is said to be
      # running or exited beside its log's last lines, where a port another
      # socket holds shows as its `bind` line.
      if ! "$PY" - "$P_A" "$P_B" "$certs/pebble.minica.pem" "$P_DNS" <<'PY'
import socket, ssl, struct, sys, time, urllib.request
ctx = ssl.create_default_context(cafile=sys.argv[3])
start = time.time()
deadline = start + 30
def unanswered(what, last):
    print(f"  FAIL: {what} did not answer from {time.strftime('%H:%M:%S', time.localtime(start))}"
          f" to {time.strftime('%H:%M:%S')}, the last try: {last!r}")
    sys.exit(1)
for which, port in (("a", sys.argv[1]), ("b", sys.argv[2])):
    while True:
        try:
            urllib.request.urlopen(f"https://localhost:{port}/dir", context=ctx, timeout=2).read()
            break
        except OSError as error:
            if time.time() > deadline:
                tried = sorted({a[4][0] for a in socket.getaddrinfo("localhost", port, type=socket.SOCK_STREAM)})
                unanswered(f"Pebble {which}'s directory on port {port} (localhost is {', '.join(tried)})", error)
            time.sleep(0.2)
# One A query for a.autocert.example, answered with its id.
query = struct.pack(">HHHHHH", 0x1d1, 0x0100, 1, 0, 0, 0) + b"".join(
    bytes([len(label)]) + label.encode() for label in "a.autocert.example".split(".")) + b"\0" + struct.pack(">HH", 1, 1)
last = "an answer with another id"
while True:
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(0.5)
    try:
        s.sendto(query, ("127.0.0.1", int(sys.argv[4])))
        if s.recv(512)[:2] == query[:2]:
            break
    except OSError as error:
        last = error
    finally:
        s.close()
    if time.time() > deadline:
        unanswered(f"challtestsrv's DNS on UDP port {sys.argv[4]}", last)
    time.sleep(0.2)
PY
      then
        for started in $STARTED; do
          name="${started%%:*}"
          pid="${started#*:}"
          if kill -0 "$pid" 2>/dev/null; then
            echo "    $name is running; its log ends:"
          else
            wait "$pid"
            echo "    $name exited with $?; its log ends:"
          fi
          tail -n 5 "$WORK/pebble/$name.log" | sed 's/^/      /'
        done
        status=1
      else
        PEBBLE=yes
        grep -h "validity period" "$WORK/pebble/pebble-a.log" "$WORK/pebble/pebble-b.log" | sed 's/^.*Loaded/  Pebble loaded/'
        if ! "$PY" "$CLIENT" pebble "$WORK/autocert-release" "$WORK/pebble/setup.json" all; then
          status=1
          tail -5 "$WORK/pebble/pebble-a.log" | sed 's/^/    pebble: /'
        fi
      fi
    fi
  fi
fi

echo
echo "== doc, format, other platforms and artifacts"
if "$IYI" doc "$REPO/src/std/autocert.iyi" >"$WORK/doc.txt" 2>&1 && grep -q "identity_for" "$WORK/doc.txt"; then
  echo "  iyi doc reads std/autocert, AutocertManager's identity_for included"
else
  echo "  FAIL: iyi doc: $(grep -m1 -E 'Error|BUG' "$WORK/doc.txt")"
  status=1
fi
if "$IYI" fmt --check "$REPO/src/std/autocert.iyi" "$REPO/src/std/tls.iyi" "$REPO/bench/std_autocert_exercise.iyi" >"$WORK/format.log" 2>&1; then
  echo "  the module, std/tls and the exercise are formatted"
else
  echo "  FAIL: not formatted: $(grep -m1 produced "$WORK/format.log")"
  status=1
fi
apart=""
for target in x86_64-linux-gnu aarch64-darwin x86_64-windows-msvc aarch64-linux-gnu x86_64-linux-musl; do
  if ! "$IYI" build --no-codegen --target "$target" -o "$WORK/cross" "$REPO/bench/std_autocert_exercise.iyi" >"$WORK/cross.log" 2>&1; then
    echo "  $target: $(grep -m1 -E 'Error|BUG' "$WORK/cross.log")"
    apart="$apart $target"
  fi
done
if [ -n "$apart" ]; then
  echo "  FAIL: does not typecheck for$apart"
  status=1
else
  echo "  the exercise typechecks for x86_64-linux-gnu, aarch64-darwin, x86_64-windows-msvc, aarch64-linux-gnu, x86_64-linux-musl"
fi
mkdir -p "$WORK/r1"
if (cd "$WORK/r1" && "$IYI" build --emit-iyimod mods -o from-source "$REPO/bench/std_autocert_exercise.iyi" &&
  "$IYI" build --use-iyimod mods -o from-artifact "$REPO/bench/std_autocert_exercise.iyi") >"$WORK/r1/build.log" 2>&1; then
  local_run "$WORK/r1/from-artifact" "$WORK/r1/cache" "$WORK/r1/artifact.out"
  # Compared byte for byte: the exercise prints no port, count or wording
  # of the system's, which differ run to run and platform to platform.
  if grep -q "ALL CHECKS PASSED" "$WORK/r1/artifact.out" && cmp -s "$WORK/plain.out" "$WORK/r1/artifact.out"; then
    echo "  built from its artifacts, the exercise prints what it prints from source"
  else
    echo "  FAIL: from its artifacts the exercise prints otherwise:"
    diff "$WORK/plain.out" "$WORK/r1/artifact.out" | sed -n '1,6p' | sed 's/^/    /'
    status=1
  fi
else
  echo "  FAIL: the artifacts did not build: $(grep -m1 -E 'Error|BUG' "$WORK/r1/build.log")"
  status=1
fi

echo
echo "== proving the checks can fail when the modules are broken"
# prove_broken <module> <label> <phrase> <part> <old> <new>: a copy of
# std/<module> - or of the exercise itself, when <module> is `exercise` -
# with <old> replaced must fail at the check that names
# <phrase>. <part> is where that check is: `local`, the exercise's own
# checks; `cache`, those and then Python's reading of the cache they
# wrote, which needs cryptography and POSIX's modes; `acl`, the same on
# Windows, where the reading is of access lists; `alpn`, Python's
# handshakes with the challenge up; or Pebble's parts, by commas
# (bench/std_autocert_client.py), which run only where Pebble does.
mutations=0
caught=0
prove_broken() {
  local module="$1" label="$2" phrase="$3" part="$4"
  mutations=$((mutations + 1))
  if [ -z "$PY" ]; then
    echo "  no python here, so the $label proof is unmeasured"
    return
  fi
  if [ "$part" = cache ] && { [ -z "$ORACLE" ] || [ "$PSEP" = ';' ]; }; then
    echo "  $label: unmeasured here, as its check is POSIX's modes read by Python's cryptography"
    return
  fi
  if [ "$part" = acl ] && { [ -z "$ORACLE" ] || [ "$PSEP" != ';' ]; }; then
    echo "  $label: unmeasured here, as its check is Windows' access lists read by PowerShell"
    return
  fi
  if [ "$part" = alpn ] && [ -z "$ORACLE" ]; then
    echo "  $label: unmeasured here, as its check is Python's ssl and cryptography"
    return
  fi
  case "$part" in
    local | cache | acl | alpn) ;;
    *)
      if [ -z "$PEBBLE" ]; then
        if [ "${IYI_PROOF_INPUTS_DIR+set}" = "set" ]; then
          echo "  FAIL: $label cannot be verified because Pebble is not running in proof mode" >&2
          status=1
        else
          echo "  $label: unmeasured here, as its check orders from Pebble and Pebble is not running"
        fi
        return
      fi
      ;;
  esac
  rm -rf "$WORK/patched" "$WORK/mutant-cache" "$WORK/mutant-alpn" "$WORK/pebble/cache" "$WORK/pebble/renew-cache" "$WORK/pebble/unknown-cache" "$WORK/pebble/root-"*.pem
  mkdir -p "$WORK/patched/std"
  local from="$REPO/src/std/$module.iyi" to="$WORK/patched/std/$module.iyi" program="$REPO/bench/std_autocert_exercise.iyi"
  if [ "$module" = exercise ]; then
    from="$program"
    to="$WORK/patched/std_autocert_exercise.iyi"
    program="$to"
  fi
  if ! OLD="$5" NEW="$6" "$PY" - <<PY
import os
from pathlib import Path
src = Path("$from").read_text(encoding="utf-8")
if src.count(os.environ["OLD"]) != 1:
    raise SystemExit("patch site missing or not one")
Path("$to").write_text(src.replace(os.environ["OLD"], os.environ["NEW"], 1), encoding="utf-8", newline="\n")
PY
  then
    echo "  the $label patch did not apply"
    status=1
    return
  fi
  if ! IYI_PATH="$WORK/patched${PSEP}$REPO/src${PSEP}$REPO/samples/iyi" "$IYI" build -o "$WORK/mutant" \
      "$program" >"$WORK/mutant.build.log" 2>&1; then
    echo "  the $label copy did not build: $(grep -m1 -E 'Error' "$WORK/mutant.build.log")"
    status=1
    return
  fi
  local passed=yes
  case "$part" in
    local | cache | acl)
      local_run "$WORK/mutant" "$WORK/mutant-cache" "$WORK/mut.out" || passed=""
      if [ "$part" != local ]; then
        "$PY" "$CLIENT" modes "$WORK/mutant-cache" >>"$WORK/mut.out" 2>&1 || passed=""
      fi
      ;;
    alpn) "$PY" "$CLIENT" alpn "$WORK/mutant" "$WORK/mutant-alpn" >"$WORK/mut.out" 2>&1 || passed="" ;;
    *) "$PY" "$CLIENT" pebble "$WORK/mutant" "$WORK/pebble/setup.json" "$part" >"$WORK/mut.out" 2>&1 || passed="" ;;
  esac
  if [ -n "$passed" ]; then
    echo "  the exercise PASSED on $label:"
    tail -3 "$WORK/mut.out" | sed 's/^/    /'
    status=1
  elif grep -F -e "ASSERTION FAILED: $phrase" -e "FAIL: $phrase" "$WORK/mut.out" >/dev/null; then
    echo "  $label is caught"
    caught=$((caught + 1))
  else
    echo "  $label failed, but not where it should have:"
    grep -m2 -E "FAIL|ASSERTION" "$WORK/mut.out" | sed 's/^/    /'
    status=1
  fi
}
prove_broken autocert "the host policy ignored" "a disallowed name is refused before the CA is asked" local \
  '    return AutocertError.new("#{name.inspect} is not a name this manager answers for") unless @host_policy.call(name)' \
  '    nil'
prove_broken autocert "the challenge certificate shown beside other protocols" "a challenge certificate is shown under acme-tls/1 alone" local \
  '    if alpn && alpn.size == 1 && alpn[0] == AcmeTlsAlpn01::PROTOCOL' \
  '    if @alpn_challenges.has_key?(name)'
prove_broken autocert "a private key written world-readable" "cache files are 0600" cache \
  'File.open(temporary, "w", perm: 0o600)' 'File.open(temporary, "w", perm: 0o644)'
prove_broken autocert "the cache's directory left with its parent's access list" "the cache's access list is its own" acl \
  '        AutocertFiles.keep(@dir)' ''
prove_broken autocert "no single flight: each handshake its own order" "ten concurrent first connections create one order" ten \
  '    if running = @flights[name]?' '    if running = nil.as(AutocertFlight?)'
prove_broken autocert "the cache not read" "the cache survives a restart: no new order" restart \
  '    text = @cache.get(name)' '    text = nil.as(String?)'
prove_broken autocert "renewal never scheduled" "a renewal before expiry: new handshakes see a new serial" renewal \
  '              renew(name, due, flight)' '              nil'
prove_broken tls "std/tls's identity source not asked in TLS 1.3" "under acme-tls/1 alone the challenge certificate is shown" alpn \
  '        given = source.call(server_name, alpn, left_ms)' '        given = nil.as(TlsIdentity | TlsError | Nil)'
prove_broken tls "std/tls's identity source not asked in TLS 1.2" "a TLS 1.2 client is shown the same certificate" first \
  '      given = source.call(offer.server_name, offer.alpn, left_ms)' '      given = nil.as(TlsIdentity | TlsError | Nil)'
# Each break below is the module as it was before the 0.19.0 PKI
# review's findings 2 and 3, one rule at a time.
prove_broken autocert "a cached chain kept unchecked" "a cached chain from a CA the manager does not trust is not shown" local \
  '    verified = X509.verify(identity.leaf, chain[1, chain.size - 1], trust!, name, distrusted: @roots ? nil : TlsConfig.new.distrusted)' '    verified = chain'
prove_broken autocert "an issued chain kept unchecked" "a chain from a CA the manager does not trust is refused, not cached" unknown \
  '    verified = X509.verify(identity.leaf, chain[1, chain.size - 1], trust!, name, distrusted: @roots ? nil : TlsConfig.new.distrusted)' '    verified = chain'
prove_broken autocert "a handshake's wait not cut to its deadline" "without run, a handshake waiting for an order ends by its" local \
  '    cut = left_ms ? left_ms < limit : false' '    cut = false'
prove_broken autocert "an order run in the handshake that asked, with run running" "with run, the order goes on past its handshake" local \
  '    if @running' '    if false'
prove_broken autocert "an order cancelled at the deadline remembered as a failure" "without run, an order cancelled at the deadline is not remembered as a failure" local \
  '      return made if flight.abandoned' ''
prove_broken autocert "a worker's ask that run never answers" "on four workers, ten concurrent first connections verify, one certificate" parallel \
  '          answer_ask(g, asked) if asked.is_a?(AutocertAsk)' '          nil'
prove_broken tls "a frozen config's identity source not asked" "on four workers, ten concurrent first connections verify, one certificate" parallel \
  '    if shared = @shared_source' '    if shared = nil.as(SharedProc({String?, Array(String)?, Int32?}, TlsIdentity | TlsError | Nil)?)'
prove_broken exercise "the pool's size asked for after a spawn started it" "on four workers, the server stays up beside the pool its first spawn started" parallel \
  '  IyiWorkers.count = 4 if parallel' '  0'
prove_broken tls "std/tls's identity source not told the time left" "without run, a handshake waiting for an order ends by its" local \
  '    return nil if @deadline_ns == 0_i64' '    return nil'

echo
if [ "$status" -eq 0 ]; then
  if [ "$caught" -eq "$mutations" ]; then
    echo "the std/autocert exercise holds ($caught breaks caught)"
  else
    echo "the std/autocert exercise holds ($caught of $mutations breaks caught, the rest unmeasured here as said above)"
  fi
else
  echo "the std/autocert exercise did not hold"
fi
exit $status
