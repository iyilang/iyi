#!/usr/bin/env bash
# Exercises std/mtc against the IETF demo fixtures and Python cryptography.
# The mutated copy must fail at the named CA cosignature assertion.
set -eu
REPO="$(cd "$(dirname "$0")/.." && pwd)"
IYI="${IYI:-$REPO/bin/iyi}"
PY="${PY:-python3}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-mtc.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*|Windows_NT) PSEP=';' ;;
  *) PSEP=':' ;;
esac
export IYI_PATH="$REPO/src${PSEP}$REPO/samples/iyi"
cd "$REPO"

"$PY" - "$WORK" <<'PY'
from pathlib import Path
import os, sys
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, ed25519, mldsa, padding, rsa

out = Path(sys.argv[1])
message = b"subtree/v1\n\0independent signing check"
(out / "message").write_bytes(message)
for size, cls in ((44, mldsa.MLDSA44PrivateKey), (65, mldsa.MLDSA65PrivateKey), (87, mldsa.MLDSA87PrivateKey)):
    key = cls.from_seed_bytes(os.urandom(32))
    (out / f"ml{size}.pub").write_bytes(key.public_key().public_bytes_raw())
    (out / f"ml{size}.sig").write_bytes(key.sign(message, b""))
ed = ed25519.Ed25519PrivateKey.generate()
(out / "ed.pub").write_bytes(ed.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw))
(out / "ed.sig").write_bytes(ed.sign(message))
ecdsa = ec.generate_private_key(ec.SECP256R1())
(out / "ec.pub").write_bytes(ecdsa.public_key().public_bytes(serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo))
rsa_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
(out / "rsa.pub").write_bytes(rsa_key.public_key().public_bytes(serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo))
for bits, cls in ((256, hashes.SHA256), (384, hashes.SHA384), (512, hashes.SHA512)):
    algorithm = cls()
    (out / f"ec{bits}.sig").write_bytes(ecdsa.sign(message, ec.ECDSA(algorithm)))
    (out / f"rsa-pk{bits}.sig").write_bytes(rsa_key.sign(message, padding.PKCS1v15(), algorithm))
    pss = padding.PSS(mgf=padding.MGF1(algorithm), salt_length=algorithm.digest_size)
    (out / f"rsa-pss{bits}.sig").write_bytes(rsa_key.sign(message, pss, algorithm))
PY

echo '== plain: IETF certificates and Python cryptography'
"$IYI" run bench/std_mtc_exercise.iyi -- "$WORK"
echo '== release: IETF certificates and Python cryptography'
"$IYI" run --release bench/std_mtc_exercise.iyi -- "$WORK"

echo '== negative control: CA signature guard removed'
mkdir -p "$WORK/broken/std"
"$PY" - "$REPO/src/std/mtc.iyi" "$WORK/broken/std/mtc.iyi" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
old = '    return MtcError.new("mtc: CA cosignature missing or invalid") unless valid.any? { |id| id == @ca.id }'
new = '    # CA signature guard removed for the negative control'
if source.count(old) != 1:
    raise SystemExit('negative control: guard did not match exactly once')
mutated = source.replace(old, new, 1)
if mutated == source or old in mutated or mutated.count(new) != 1:
    raise SystemExit('negative control: mutation did not reach the source')
Path(sys.argv[2]).write_text(mutated)
PY
if IYI_PATH="$WORK/broken${PSEP}$REPO/src${PSEP}$REPO/samples/iyi" "$IYI" run bench/std_mtc_exercise.iyi >"$WORK/broken.out" 2>&1; then
  echo 'negative control unexpectedly passed' >&2
  exit 1
fi
if ! grep -qF 'ASSERTION FAILED: modified reference cosignature' "$WORK/broken.out"; then
  cat "$WORK/broken.out" >&2
  echo 'negative control failed at the wrong assertion' >&2
  exit 1
fi
echo 'removed CA signature guard caught by modified reference cosignature'
