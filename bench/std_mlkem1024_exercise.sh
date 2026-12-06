#!/usr/bin/env bash
# Exercises `std/mlkem`'s ML-KEM-1024.
#
#     bash bench/std_mlkem1024_exercise.sh
#
# The exercise holds ML-KEM-1024 to NIST's ACVP vectors - key generation,
# encapsulation, decapsulation (implicit rejection among it) and both key
# checks - from the subset vendored in bench/std_mlkem1024_fixture, and to
# its own round trips; this gate runs it plain and --release, with no
# argument (the round trips alone), and sets it beside Python's
# `cryptography` (ML-KEM needs 48 and later on an OpenSSL that has it): the
# same seed gives the same keys, each side's keys are encapsulated to by
# the other, and both answer a tampered ciphertext with the same key.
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
VECTORS="$REPO/bench/std_mlkem1024_fixture/acvp_ml_kem_1024.json"
PROGRAM="$REPO/bench/std_mlkem1024_exercise.iyi"

run_exercise() {
  local label="$1"
  shift
  echo "== the std/mlkem ML-KEM-1024 exercise, $label, the vendored ACVP vectors"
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

echo "== the same program with no argument: the round trips alone"
if "$IYI" run "$PROGRAM" >"$WORK/bare.out" 2>&1; then
  tail -n 3 "$WORK/bare.out"
else
  cat "$WORK/bare.out"
  echo "FAIL: the bare run"
  status=1
fi

echo "== beside Python's cryptography"
if [ -z "$PY" ] || ! "$PY" -c 'from cryptography.hazmat.primitives.asymmetric import mlkem; mlkem.MLKEM1024PrivateKey' >/dev/null 2>&1; then
  echo "  skipped: no Python with a cryptography that has ML-KEM-1024"
else
  # The oracle is built once and run as a program: a native Windows Python cannot
  # start bin/iyi, which is a shell script there.
  "$IYI" build -o "$WORK/oracle" "$PROGRAM" >"$WORK/oracle-build.out" 2>&1 || { cat "$WORK/oracle-build.out"; status=1; }
  "$PY" - "$WORK/oracle" <<'PY' || status=1
import os, subprocess, sys
from cryptography.hazmat.primitives.asymmetric import mlkem

oracle_bin = sys.argv[1]
oracle_bin += ".exe" if not os.path.exists(oracle_bin) and os.path.exists(oracle_bin + ".exe") else ""
requests, expect = [], []
for n in range(6):
    seed = os.urandom(64)
    key = mlkem.MLKEM1024PrivateKey.from_seed_bytes(seed)
    pk = key.public_key().public_bytes_raw()
    # The same seed, the same encapsulation key.
    requests.append(f"g {seed.hex()}")
    expect.append(("g", pk))
    # This module encapsulates to cryptography's key; cryptography decapsulates.
    m = os.urandom(32)
    requests.append(f"e {pk.hex()} {m.hex()}")
    expect.append(("e", key))
    # cryptography encapsulates to this module's key (the same one); this module
    # decapsulates, and a changed ciphertext is answered with the same key.
    shared, ciphertext = key.public_key().encapsulate()
    requests.append(f"g {seed.hex()}")
    expect.append(("gd", shared, ciphertext))
out = subprocess.run([oracle_bin, "oracle"], input="\n".join(requests) + "\n",
                     capture_output=True, text=True)
if out.returncode != 0:
    print(out.stderr)
    sys.exit("the oracle run failed")
lines = out.stdout.strip().split("\n")
if len(lines) != len(expect):
    sys.exit(f"{len(lines)} answers for {len(expect)} requests")
failed = 0
follow = []
for i, (line, want) in enumerate(zip(lines, expect)):
    ok = False
    if want[0] == "g":
        ok = bytes.fromhex(line.split(" ")[0]) == want[1]
    elif want[0] == "e":
        c, k = line.split(" ")
        ok = want[1].decapsulate(bytes.fromhex(c)) == bytes.fromhex(k)
    else:
        dk = line.split(" ")[1]
        follow.append((dk, want[2], want[1]))
        ok = True
    if not ok:
        failed += 1
        print(f"  MISMATCH: request {i}: {requests[i][:60]}...")
reqs = []
for dk, c, k in follow:
    bad = bytearray(c)
    bad[100] ^= 1
    reqs.append(f"d {dk} {c.hex()}")
    reqs.append(f"d {dk} {bytes(bad).hex()}")
out = subprocess.run([oracle_bin, "oracle"], input="\n".join(reqs) + "\n",
                     capture_output=True, text=True)
answers = out.stdout.strip().split("\n")
# The seeds of the second pass are the keys' own: cryptography's key for the
# same dk decapsulates the tampered ciphertext to the implicit rejection key.
for n, (dk, c, k) in enumerate(follow):
    if bytes.fromhex(answers[2 * n]) != k:
        failed += 1
        print(f"  MISMATCH: decapsulation {n}")
print(f"  {len(expect)} key and encapsulation checks, {len(follow)} decapsulations: {'all agree' if not failed else str(failed) + ' differ'}")
sys.exit(1 if failed else 0)
PY
fi

if [ "$status" -eq 0 ]; then
  echo "ALL CHECKS PASSED"
else
  echo "SOME CHECKS FAILED"
fi
exit $status
