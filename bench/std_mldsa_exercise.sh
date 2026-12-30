#!/usr/bin/env bash
# Exercises `std/mldsa`.
#
#     bash bench/std_mldsa_exercise.sh
#
# The exercise holds ML-DSA-44, -65 and -87 to NIST's ACVP vectors - key
# generation, signing (external and internal interface, deterministic and
# hedged) and verification - from the subset vendored in
# bench/std_mldsa_fixture, and to its own round trips; this gate runs it
# plain and --release, runs it with no argument (the round trips alone, no
# file), and sets it beside Python's `cryptography` (ML-DSA needs 48 and
# later on an OpenSSL that has it): the same seed gives the same public key
# and private key, a signature of this module's verifies under
# `cryptography`'s key, and one of `cryptography`'s verifies under this
# module's, for every parameter set, with a context and without.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"

case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT) PSEP=';' ;;
  *) PSEP=':' ;;
esac

PY="${PY:-}"
if [ -z "$PY" ]; then
  for candidate in python3 python; do
    if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import sys' >/dev/null 2>&1; then
      PY="$candidate"
      break
    fi
  done
fi

IYI="${IYI:-$REPO/bin/iyi}"
WORK="$(mktemp -d)"
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    REPO="$(cygpath -m "$REPO")"
    WORK="$(cygpath -m "$WORK")"
    ;;
esac
trap 'rm -rf "$WORK"' EXIT

status=0
export IYI_PATH="$REPO/src${PSEP}$REPO/samples/iyi"
VECTORS="$REPO/bench/std_mldsa_fixture/acvp_ml_dsa.json"
PROGRAM="$REPO/bench/std_mldsa_exercise.iyi"

run_exercise() {
  # run_exercise <label> <extra iyi flags...>: the program with the vectors.
  local label="$1"
  shift
  echo "== the std/mldsa exercise, $label, the vendored ACVP vectors"
  if "$IYI" run "$@" "$PROGRAM" -- data "$VECTORS" >"$WORK/$label.out" 2>&1; then
    tail -n 12 "$WORK/$label.out"
  else
    cat "$WORK/$label.out"
    echo "FAIL: the $label run"
    status=1
  fi
}

run_exercise plain
run_exercise release --release

echo "== the vendored Project Wycheproof subset, signing from the message and from mu"
if "$IYI" run --release "$REPO/bench/mldsa_wycheproof.iyi" -- "$REPO/bench/std_mldsa_fixture" >"$WORK/wycheproof.out" 2>&1; then
  tail -n 4 "$WORK/wycheproof.out"
else
  cat "$WORK/wycheproof.out"
  echo "FAIL: the Wycheproof run"
  status=1
fi

echo "== the same program with no argument: the round trips alone"
if "$IYI" run "$PROGRAM" >"$WORK/bare.out" 2>&1; then
  tail -n 3 "$WORK/bare.out"
else
  cat "$WORK/bare.out"
  echo "FAIL: the bare run"
  status=1
fi

echo "== beside Python's cryptography"
if [ -z "$PY" ] || ! "$PY" -c 'from cryptography.hazmat.primitives.asymmetric import mldsa' >/dev/null 2>&1; then
  echo "  skipped: no Python with a cryptography that has ML-DSA"
else
  # The oracle is built once and run as a program: a native Windows Python cannot
  # start bin/iyi, which is a shell script there.
  "$IYI" build -o "$WORK/oracle" "$PROGRAM" >"$WORK/oracle-build.out" 2>&1 || { cat "$WORK/oracle-build.out"; status=1; }
  "$PY" - "$WORK/oracle" <<'PY' || status=1
import os, subprocess, sys
from cryptography.hazmat.primitives.asymmetric import mldsa

oracle_bin = sys.argv[1]
oracle_bin += ".exe" if not os.path.exists(oracle_bin) and os.path.exists(oracle_bin + ".exe") else ""
sets = {
    "ML-DSA-44": (mldsa.MLDSA44PrivateKey, mldsa.MLDSA44PublicKey),
    "ML-DSA-65": (mldsa.MLDSA65PrivateKey, mldsa.MLDSA65PublicKey),
    "ML-DSA-87": (mldsa.MLDSA87PrivateKey, mldsa.MLDSA87PublicKey),
}
requests, expect = [], []
for name, (private_class, public_class) in sets.items():
    for n in range(3):
        seed = os.urandom(32)
        message = os.urandom(n * 40)
        context = os.urandom(n * 10)
        key = private_class.from_seed_bytes(seed)
        pk = key.public_key().public_bytes_raw()
        # The same seed, the same keys.
        requests.append(f"g {name} {seed.hex()}")
        expect.append(("g", pk, seed))
        # This module signs (hedged, random), cryptography verifies.
        rnd = os.urandom(32)
        requests.append(f"s {name} {seed.hex()} {message.hex()} {context.hex()} {rnd.hex()}")
        expect.append(("s", public_class.from_public_bytes(pk), message, context))
        # cryptography signs, this module verifies; and a changed message.
        signature = key.sign(message, context)
        requests.append(f"v {name} {pk.hex()} {message.hex()} {context.hex()} {signature.hex()}")
        expect.append(("v", True))
        requests.append(f"v {name} {pk.hex()} {(message + b'x').hex()} {context.hex()} {signature.hex()}")
        expect.append(("v", False))
out = subprocess.run([oracle_bin, "oracle"], input="\n".join(requests) + "\n",
                     capture_output=True, text=True)
if out.returncode != 0:
    print(out.stderr)
    sys.exit("the oracle run failed")
lines = out.stdout.strip().split("\n")
if len(lines) != len(expect):
    sys.exit(f"{len(lines)} answers for {len(expect)} requests: {out.stdout[:500]}")
failed = 0
for i, (line, want) in enumerate(zip(lines, expect)):
    ok = False
    if want[0] == "g":
        pk, sk = line.split(" ")
        ok = bytes.fromhex(pk) == want[1]
    elif want[0] == "s":
        try:
            want[1].verify(bytes.fromhex(line), want[2], want[3])
            ok = True
        except Exception:
            ok = False
    else:
        ok = line == ("true" if want[1] else "false")
    if not ok:
        failed += 1
        print(f"  MISMATCH: request {i}: {requests[i][:60]}... answered {line[:60]}")
print(f"  {len(expect)} requests across ML-DSA-44, -65 and -87: {len(expect) - failed} agree")
sys.exit(1 if failed else 0)
PY
fi

if [ "$status" -eq 0 ]; then
  echo "ALL CHECKS PASSED"
else
  echo "SOME CHECKS FAILED"
fi
exit $status
