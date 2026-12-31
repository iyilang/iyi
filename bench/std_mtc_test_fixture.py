#!/usr/bin/env python3
"""Create local MTC test material from the IETF demo's public test CA.

The CA seed below is public test data from demo/mtc.json, never a real key.
All generated keys and certificates go to the supplied scratch directory.
"""
from pathlib import Path
import hashlib
import sys

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec, mldsa

root = Path(sys.argv[1])
out = Path(sys.argv[2])
raw = (root / "bench/std_mtc_fixture/standalone.der").read_bytes()


def tlv(data, at=0):
    tag = data[at]
    n = data[at + 1]
    pos = at + 2
    if n & 0x80:
        width = n & 0x7F
        n = int.from_bytes(data[pos:pos + width], "big")
        pos += width
    end = pos + n
    if end > len(data):
        raise ValueError("truncated DER")
    return tag, data[pos:end], end


def fields(content):
    pos = 0
    result = []
    while pos < len(content):
        _, _, end = tlv(content, pos)
        result.append(content[pos:end])
        pos = end
    return result


def wrap(tag, value):
    size = len(value)
    if size < 128:
        length = bytes([size])
    else:
        width = (size.bit_length() + 7) // 8
        length = bytes([0x80 + width]) + size.to_bytes(width, "big")
    return bytes([tag]) + length + value


def pem(label, data):
    import base64
    encoded = base64.b64encode(data).decode()
    lines = "\n".join(encoded[i:i + 64] for i in range(0, len(encoded), 64))
    return f"-----BEGIN {label}-----\n{lines}\n-----END {label}-----\n"


_, outer, end = tlv(raw)
assert end == len(raw)
outer_fields = fields(outer)
_, tbs, _ = tlv(outer_fields[0])
tbs_fields = fields(tbs)
assert tbs_fields[0][0] == 0xA0 and tbs_fields[1][0] == 2
private = ec.derive_private_key(7, ec.SECP256R1())
spki = private.public_key().public_bytes(serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
_, spki_contents, _ = tlv(spki)
spki_algorithm = fields(spki_contents)[0]
tbs_fields[1] = wrap(2, (1 << 48).to_bytes(7, "big"))
tbs_fields[6] = spki
new_tbs = wrap(0x30, b"".join(tbs_fields))
proof_old = tlv(outer_fields[2])[1][1:]
ext_size = int.from_bytes(proof_old[:2], "big")
extensions = proof_old[2:2 + ext_size]
entry = (len(extensions).to_bytes(2, "big") + extensions + b"\x00\x01" + tbs_fields[0]
         + b"".join(tbs_fields[3:6]) + spki_algorithm + wrap(4, hashlib.sha256(spki).digest())
         + b"".join(tbs_fields[7:]))
assert len(entry) <= 65535
leaf_hash = hashlib.sha256(b"\x00" + entry).digest()
ca_id = bytes.fromhex("81fd5901")
name = b"oid/1.3.6.1.4.1.32473.1"
origin = b"oid/1.3.6.1.4.1.32473.1.0.1"
message = (b"subtree/v1\n\0" + bytes([len(name)]) + name + bytes(8) + bytes([len(origin)])
           + origin + bytes(8) + (1).to_bytes(8, "big") + leaf_hash)
ca_key = mldsa.MLDSA44PrivateKey.from_seed_bytes(bytes(range(32)))
assert ca_key.public_key().public_bytes_raw() == (root / "bench/std_mtc_fixture/ca-public.bin").read_bytes()
sig = ca_key.sign(message, b"")
signature = bytes([len(ca_id)]) + ca_id + len(sig).to_bytes(2, "big") + sig
proof = (len(extensions).to_bytes(2, "big") + extensions + bytes(6) + (1).to_bytes(6, "big")
         + bytes(2) + len(signature).to_bytes(3, "big") + signature)
cert = wrap(0x30, new_tbs + outer_fields[1] + wrap(3, b"\x00" + proof))
out.mkdir(parents=True, exist_ok=True)
(out / "leaf.der").write_bytes(cert)
(out / "leaf.pem").write_text(pem("CERTIFICATE", cert))
landmark_proof = len(extensions).to_bytes(2, "big") + extensions + bytes(6) + (1).to_bytes(6, "big") + bytes(5)
landmark_cert = wrap(0x30, new_tbs + outer_fields[1] + wrap(3, b"\x00" + landmark_proof))
(out / "leaf-landmark.pem").write_text(pem("CERTIFICATE", landmark_cert))
(out / "key.pem").write_bytes(private.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))

# Two roots with identical subject and SPKI. The first is an MTC CA that
# excludes b.example; the second has no MTC extension. An SPKI-only cache
# must not reuse the first root's valid MTC proof for the second root.
ca_der = (root / "bench/std_mtc_fixture/ca.der").read_bytes()
(out / "ca.der").write_bytes(ca_der)
_, ca_outer, _ = tlv(ca_der)
ca_parts = fields(ca_outer)
_, ca_tbs, _ = tlv(ca_parts[0])
ca_tbs_fields = fields(ca_tbs)
assert ca_tbs_fields[-1][0] == 0xA3
_, explicit, _ = tlv(ca_tbs_fields[-1])
_, extensions, _ = tlv(explicit)
exts = fields(extensions)
mtc_oid = bytes.fromhex("06082b06010505070126")
assert sum(mtc_oid in ext for ext in exts) == 1
excluded = wrap(0xA1, wrap(0x30, wrap(0x82, b"b.example")))
name_constraints = wrap(0x30, bytes.fromhex("0603551d1e0101ff") + wrap(4, wrap(0x30, excluded)))


def with_extensions(items):
    new_fields = ca_tbs_fields[:-1] + [wrap(0xA3, wrap(0x30, b"".join(items)))]
    return wrap(0x30, wrap(0x30, b"".join(new_fields)) + ca_parts[1] + ca_parts[2])


(out / "ca-excluded.der").write_bytes(with_extensions(exts + [name_constraints]))
(out / "ca-non-mtc.der").write_bytes(with_extensions([ext for ext in exts if mtc_oid not in ext]))
print("generated local MTC identity and X.509 cache controls")
