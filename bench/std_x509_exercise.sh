#!/usr/bin/env bash
# Exercises `std/x509`.
#
#     bash bench/std_x509_exercise.sh
#
# The exercise holds chains Python's cryptography made, each judged as
# Python's own verifier judges it and each refusal for its reason, hosts
# matched, certificates that are not certificates, Ed25519 keys and
# signatures (RFC 8410), what a search costs, bounded, IPv4-mapped IPv6
# addresses under IPv4 ranges, and certificates given as distrusted -
# chains it writes itself; this gate runs it plain and --release, holds
# 200 fresh chains - random keys (P-256, P-384, RSA, Ed25519), depths and
# defects - to Python's verifier, holds chains with an RSA key at or under
# the 2048-bit floor to OpenSSL's verify at security level 2, reads every
# certificate in the machine's CA bundle as Python reads it, shows an
# error value's sentence through `.or_panic`, and proves on broken copies
# of the module that the checks fail where they say.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"

# The search path is a list, and the byte between its entries is the
# platform's: `;` where a drive letter already owns the colon.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT) PSEP=';' ;;
  *) PSEP=':' ;;
esac

# the patches and oracles below are written in python, and windows answers
# `python3` with a store stub that prints and exits rather than running it, so
# the interpreter is measured here instead of assumed.
PY=""
for candidate in python3 python; do
  if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import sys' >/dev/null 2>&1; then
    PY="$candidate"
    break
  fi
done

IYI="${IYI:-$REPO/bin/iyi}"
WORK="$(mktemp -d)"
# A native compiler cannot resolve this shell's own path mapping: a search
# path built from `pwd` is `/c/...` and finds no prelude at all, and a
# scratch directory named `/tmp/tmp.X` is silently ignored on that path, so
# the patched copy is never read and the proof that a check can fail quietly
# stops proving it.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    REPO="$(cygpath -m "$REPO")"
    WORK="$(cygpath -m "$WORK")"
    ;;
esac

trap 'rm -rf "$WORK"' EXIT

status=0
export IYI_PATH="$REPO/src${PSEP}$REPO/samples/iyi"

build_and_run() {
  local label="$1" name="$2"
  shift 2
  if ! "$IYI" build "$@" -o "$WORK/$name" "$REPO/bench/std_x509_exercise.iyi" \
       >"$WORK/$name.build.log" 2>&1; then
    echo "$label: build failed"
    tail -12 "$WORK/$name.build.log"
    status=1
    return 1
  fi
  "$WORK/$name" >"$WORK/$name.out" 2>&1
  local exit_code=$?
  sed 's/^/  /' "$WORK/$name.out"
  if [ "$exit_code" -ne 0 ]; then
    echo "$label: exited $exit_code"
    status=1
    return 1
  fi
  return 0
}

echo "== the std/x509 exercise, plain build"
build_and_run "plain" x509-plain
if ! grep -q "ALL CHECKS PASSED" "$WORK/x509-plain.out" 2>/dev/null; then
  echo "plain: missing pass sentinel"
  status=1
fi

echo
echo "== every x509 section reported"
for phrase in "== chains Python's cryptography made" "== hosts matched" "== certificates that are not certificates" "== Ed25519 (RFC 8410)" "== RSA keys under 2048 bits" "== a client's certificate (X509Purpose::Client)" "== a search for a chain, bounded" "== what a search costs, bounded" "== IPv4-mapped IPv6 addresses" "== certificates that are distrusted" "== certificates written (X509.self_signed)"; do
  if ! grep -q "$phrase" "$WORK/x509-plain.out" 2>/dev/null; then
    echo "  missing section: $phrase"
    status=1
  fi
done
[ "$status" -eq 0 ] && echo "  sections reported"

echo
echo "== the same program with optimisation on (--release)"
build_and_run "release" x509-release --release >/dev/null
if ! grep -q "ALL CHECKS PASSED" "$WORK/x509-release.out" 2>/dev/null; then
  echo "release: missing pass sentinel"
  status=1
fi


echo
echo "== ML-DSA certificates, PKCS #8 forms and OpenSSL"
PQ_OPENSSL="${OPENSSL:-openssl}"
if [ -x /opt/homebrew/bin/openssl ]; then PQ_OPENSSL=/opt/homebrew/bin/openssl; fi
# On Windows the shell rewrites the '/CN=...' subject of the commands below as a
# path, and the exercise's own certificate paths are native ones, so the interop
# is asked on the other platforms.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT) PQ_OPENSSL=none ;;
esac
if [ -z "$PY" ] || ! command -v "$PQ_OPENSSL" >/dev/null 2>&1 ||
   ! "$PQ_OPENSSL" list -signature-algorithms 2>/dev/null | grep -qi 'ML-DSA-65'; then
  echo "  no OpenSSL with ML-DSA here (or Windows), so ML-DSA certificate interop goes unasked"
else
  PQ="$WORK/mldsa"
  mkdir -p "$PQ"
  printf 'subjectAltName=DNS:localhost\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\n' >"$PQ/leaf.ext"
  pq_ok=1
  for level in 44 65 87; do
    "$PQ_OPENSSL" genpkey -algorithm "ML-DSA-$level" -out "$PQ/root-$level.key" >/dev/null 2>&1 &&
      "$PQ_OPENSSL" req -new -x509 -key "$PQ/root-$level.key" -out "$PQ/root-$level.pem" \
        -subj "/CN=ML-DSA-$level root" -days 30 -addext 'basicConstraints=critical,CA:TRUE' \
        -addext 'keyUsage=critical,keyCertSign,cRLSign' >/dev/null 2>&1 &&
      "$PQ_OPENSSL" genpkey -algorithm "ML-DSA-$level" -out "$PQ/leaf-$level.key" >/dev/null 2>&1 &&
      "$PQ_OPENSSL" req -new -key "$PQ/leaf-$level.key" -out "$PQ/leaf-$level.csr" -subj '/CN=localhost' >/dev/null 2>&1 &&
      "$PQ_OPENSSL" x509 -req -in "$PQ/leaf-$level.csr" -CA "$PQ/root-$level.pem" -CAkey "$PQ/root-$level.key" \
        -set_serial "$level" -days 20 -extfile "$PQ/leaf.ext" -out "$PQ/leaf-$level.pem" >/dev/null 2>&1 || pq_ok=0
  done
  if [ "$pq_ok" -eq 0 ] || ! "$WORK/x509-release" mldsa "$PQ" >"$WORK/mldsa.out" 2>&1; then
    echo "  ML-DSA generation or x509 exercise failed"
    tail -5 "$WORK/mldsa.out" 2>/dev/null
    status=1
  else
    cat "$WORK/mldsa.out"
    for level in 44 65 87; do
      if "$PQ_OPENSSL" x509 -inform DER -in "$PQ/iyi-$level.der" -out "$PQ/iyi-$level.pem" &&
         "$PQ_OPENSSL" verify -CAfile "$PQ/iyi-$level.pem" "$PQ/iyi-$level.pem"; then
        echo "  OpenSSL verified iyi's ML-DSA-$level certificate"
      else
        status=1
      fi
    done
    mkdir -p "$WORK/pq-broken/std"
    if ! "$PY" - "$REPO/src/std/x509.iyi" "$WORK/pq-broken/std/x509.iyi" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
old = 'return nil if key.key.verify(signed, signature, "")'
assert source.count(old) == 1
Path(sys.argv[2]).write_text(source.replace(old, 'return nil', 1))
PY
    then
      echo "  ML-DSA signature mutation did not apply"
      status=1
    elif IYI_PATH="$WORK/pq-broken${PSEP}$REPO/src${PSEP}$REPO/samples/iyi" \
      "$IYI" run "$REPO/bench/std_x509_exercise.iyi" -- mldsa "$PQ" >"$WORK/pq-broken.out" 2>&1; then
      echo "  ML-DSA signature mutation was not caught"
      status=1
    elif grep -qF 'tampered certificate accepted' "$WORK/pq-broken.out"; then
      echo "  an unchecked ML-DSA signature is caught"
    else
      echo "  ML-DSA mutation failed elsewhere: $(tail -2 "$WORK/pq-broken.out")"
      status=1
    fi
  fi
fi
echo
echo "== 200 fresh chains held to Python's verifier"
# Keys drawn from a pool of P-256, P-384, 2048-bit RSA and Ed25519; zero
# to two intermediates; and one defect or none: a host the leaf does not
# name, a certificate out of its time, an issuer that is not a CA or may
# not sign or allows no CA under it, extKeyUsage without serverAuth, a
# leaf that is a CA, an unknown critical extension, a signature by another
# key under the issuer's name, an intermediate left out, a wildcard, an IP,
# a name with a final dot under a constraint excluding the name, a
# wildcard over a name a constraint excludes.
# Python's verifier refuses an Ed25519 issuer outright (the Web PKI's
# rule; std/x509 takes one, as OpenSSL and Go do), so a chain with one is
# judged as its twin - the same chain, each Ed25519 key swapped for an EC
# key of its own - and every link of the real one is held to Python's own
# Ed25519 check.
if [ -z "$PY" ] || ! "$PY" -c 'from cryptography.x509 import verification' >/dev/null 2>&1; then
  echo "  no python cryptography with a verifier here, so the chains go uncompared"
else
  "$PY" - "$WORK/cases.txt" "$WORK/want.txt" <<'PY'
import datetime as dt, ipaddress, os, random, sys, zlib
from cryptography import x509
from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, ed25519, rsa
from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID
from cryptography.x509 import verification as v
NOW = dt.datetime(2026, 6, 1, tzinfo=dt.timezone.utc)
DAY = dt.timedelta(days=1)
rng = random.Random(int.from_bytes(os.urandom(8), "big"))
pool = [ec.generate_private_key(ec.SECP256R1()) for _ in range(6)] + \
       [ec.generate_private_key(ec.SECP384R1()) for _ in range(4)] + \
       [rsa.generate_private_key(public_exponent=65537, key_size=2048) for _ in range(4)] + \
       [ed25519.Ed25519PrivateKey.generate() for _ in range(4)]
def is_ed(key): return isinstance(key, ed25519.Ed25519PrivateKey)
TWIN = {id(k): ec.generate_private_key(ec.SECP256R1()) for k in pool if is_ed(k)}
def name(cn): return x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, cn)])
# The hash by the name, not a draw, so a chain and its twin are signed alike.
def cert(cn, key, issuer, issuer_key, ca, path_len=None, cert_sign=True, eku=None, sans=None,
         start=NOW - 30 * DAY, end=NOW + 300 * DAY, unknown=False, bc=True, excluded=None):
    b = (x509.CertificateBuilder().subject_name(name(cn)).issuer_name(issuer)
         .public_key(key.public_key()).serial_number(x509.random_serial_number())
         .not_valid_before(start).not_valid_after(end))
    if bc:
        b = b.add_extension(x509.BasicConstraints(ca=ca, path_length=path_len), critical=True)
    b = b.add_extension(x509.KeyUsage(digital_signature=not ca, content_commitment=False, key_encipherment=False,
                                      data_encipherment=False, key_agreement=False, key_cert_sign=ca and cert_sign,
                                      crl_sign=ca, encipher_only=False, decipher_only=False), critical=True)
    if eku: b = b.add_extension(x509.ExtendedKeyUsage(eku), critical=False)
    if sans is not None: b = b.add_extension(x509.SubjectAlternativeName(sans), critical=False)
    b = b.add_extension(x509.SubjectKeyIdentifier.from_public_key(key.public_key()), critical=False)
    if issuer != name(cn) or issuer_key is not key:
        b = b.add_extension(x509.AuthorityKeyIdentifier.from_issuer_public_key(issuer_key.public_key()), critical=False)
    if unknown:
        b = b.add_extension(x509.UnrecognizedExtension(x509.ObjectIdentifier("1.3.6.1.4.1.55555.7"), b"\x05\x00"), critical=True)
    if excluded:
        b = b.add_extension(x509.NameConstraints(permitted_subtrees=None,
                                                 excluded_subtrees=[x509.DNSName(e) for e in excluded]), critical=True)
    if is_ed(issuer_key):
        return b.sign(issuer_key, None)
    sha384 = not isinstance(issuer_key, rsa.RSAPrivateKey) and zlib.crc32(cn.encode()) % 10 < 3
    return b.sign(issuer_key, hashes.SHA384() if sha384 else hashes.SHA256())
# excluded_dot: the top intermediate excludes example.com, and the leaf
# names the host with a final dot, which Python matches to no host and
# std/x509 to the host itself - so the constraint must hold it out.
# excluded_wildcard: it excludes a name the leaf's *.example.com stands
# for, not the host.
DEFECTS = ["none", "none", "none", "host", "leaf_expired", "leaf_early", "issuer_expired", "not_ca", "no_bc", "no_cert_sign",
           "path_len", "leaf_client", "issuer_client", "leaf_ca", "unknown_leaf", "unknown_issuer", "wrong_signer",
           "missing", "wildcard", "wildcard_deep", "ip", "ip_other", "excluded_dot", "excluded_wildcard"]
# One case built from its drawn keys, each passed through *swap*: the
# leaf, the intermediates as handed over, the root, and the chain in order
# from the root down.
def build(i, defect, depth, keys, wrong, order, sans, swap, excluded=None):
    def k_(k): return swap(k)
    root_key = k_(keys[0])
    root = cert(f"Root {i}", root_key, name(f"Root {i}"), root_key, True)
    chain, issuer, issuer_key = [], root, root_key
    for d in range(depth):
        k = k_(keys[d + 1])
        top = d == depth - 1
        kw = {}
        if top:
            if defect == "issuer_expired": kw["end"] = NOW - DAY
            if defect == "not_ca": kw["ca_flag"] = False
            if defect == "no_bc": kw["bc"] = False
            if defect == "no_cert_sign": kw["cert_sign"] = False
            if defect == "issuer_client": kw["eku"] = [ExtendedKeyUsageOID.CLIENT_AUTH]
            if defect == "unknown_issuer": kw["unknown"] = True
            if excluded: kw["excluded"] = excluded
        if defect == "path_len" and d == 0: kw["path_len"] = 0
        ca_flag = kw.pop("ca_flag", True)
        inter = cert(f"Inter {i}.{d}", k, issuer.subject, issuer_key, ca_flag, **kw)
        chain.append(inter); issuer, issuer_key = inter, k
    kw = {}
    if defect == "leaf_expired": kw["end"] = NOW - DAY
    if defect == "leaf_early": kw["start"] = NOW + DAY
    if defect == "leaf_client": kw["eku"] = [ExtendedKeyUsageOID.CLIENT_AUTH]
    if defect == "unknown_leaf": kw["unknown"] = True
    signer = k_(wrong) if defect == "wrong_signer" else issuer_key
    leaf = cert(f"leaf {i}", k_(keys[-1]), issuer.subject, signer, defect == "leaf_ca", sans=sans, **kw)
    inters = list(reversed(chain))
    if defect == "missing": inters = inters[1:]
    return leaf, [inters[j] for j in order], root, [root] + chain + [leaf]
cases, want = [], []
twinned = 0
ed_keys = 0
def hexes(cs): return ",".join(c.public_bytes(serialization.Encoding.DER).hex() for c in cs) or "-"
for i in range(200):
    defect = rng.choice(DEFECTS)
    depth = rng.randrange(3)
    if defect in ("path_len", "missing"): depth = 2
    if defect in ("issuer_expired", "not_ca", "no_bc", "no_cert_sign", "issuer_client", "unknown_issuer", "excluded_dot",
                  "excluded_wildcard"): depth = max(depth, 1)
    keys = rng.sample(pool, depth + 2)
    wrong = rng.choice([k for k in pool if k is not keys[-2]]) if defect == "wrong_signer" else None
    order = list(range(depth - 1 if defect == "missing" else depth))
    rng.shuffle(order)
    host = f"www{i}.example.com"
    sans = [x509.DNSName(host)]
    if defect == "host": host = f"mail{i}.example.com"
    if defect == "wildcard": sans = [x509.DNSName("*.example.com")]
    if defect == "wildcard_deep": sans = [x509.DNSName("*.example.com")]; host = f"a.www{i}.example.com"
    excluded = None
    if defect == "excluded_dot": sans = [x509.DNSName(host + ".")]; excluded = ["example.com"]
    if defect == "excluded_wildcard": sans = [x509.DNSName("*.example.com")]; excluded = [f"bad{i}.example.com"]
    if defect in ("ip", "ip_other"):
        sans = [x509.IPAddress(ipaddress.ip_address(f"192.0.2.{i % 250 + 1}"))]
        host = f"192.0.2.{i % 250 + 1}" if defect == "ip" else f"198.51.100.{i % 250 + 1}"
    leaf, inters, root, ordered = build(i, defect, depth, keys, wrong, order, sans, lambda k: k, excluded)
    ed_keys += sum(1 for k in keys if is_ed(k))
    if any(is_ed(k) for k in keys[:-1]) or (wrong is not None and is_ed(wrong)):
        twinned += 1
        # Every link of the real chain, by Python's own signature check:
        # each holds but the leaf's when another key signed it - which
        # Python answers with ValueError when that key is of another kind
        # than the issuer's.
        for upper, lower in zip(ordered, ordered[1:]):
            try:
                lower.verify_directly_issued_by(upper)
                good = True
            except (InvalidSignature, ValueError):
                good = False
            if good != (lower is not leaf or defect != "wrong_signer"):
                raise SystemExit(f"case {i} ({defect}): Python's check of {lower.subject.rfc4514_string()} says {good}")
        judged = build(i, defect, depth, keys, wrong, order, sans, lambda k: TWIN.get(id(k), k), excluded)
    else:
        judged = (leaf, inters, root, ordered)
    subject = v.IPAddress(ipaddress.ip_address(host)) if defect in ("ip", "ip_other") else v.DNSName(host)
    try:
        v.PolicyBuilder().store(v.Store([judged[2]])).time(NOW).build_server_verifier(subject).verify(judged[0], judged[1])
        verdict = "true"
    except v.VerificationError:
        verdict = "false"
    cases.append(f"{host} {hexes([leaf])} {hexes(inters)} {hexes([root])} {defect}")
    want.append(verdict)
print(f"  {ed_keys} Ed25519 keys among the cases; {twinned} chains with an Ed25519 signer judged by their twins")
open(sys.argv[1], "w").write("\n".join(cases) + "\n")
open(sys.argv[2], "w").write("\n".join(want) + "\n")
PY
  "$WORK/x509-release" verify "$WORK/cases.txt" >"$WORK/got.txt" 2>&1
  if ! "$PY" - "$WORK/want.txt" "$WORK/got.txt" "$WORK/cases.txt" <<'PY'
import sys
want = open(sys.argv[1]).read().split()
got = [g.split(":")[0] for g in open(sys.argv[2]).read().splitlines()]
full = open(sys.argv[2]).read().splitlines()
cases = open(sys.argv[3]).read().splitlines()
bad = [(i, w, g) for i, (w, g) in enumerate(zip(want, got)) if w != g]
if len(want) != len(got):
    bad.append((-1, f"{len(want)} answers", f"{len(got)} answers"))
if bad:
    print(f"  {len(bad)} of {len(want)} verdicts differ from Python's:")
    for i, w, g in bad[:6]:
        defect = cases[i].split()[-1] if i >= 0 else "?"
        print(f"    case {i} ({defect}): python {w}, iyi {full[i] if i >= 0 else g}")
    sys.exit(1)
defects = {c.split()[-1] for c in cases}
print(f"  {len(want)} verdicts as Python's: {want.count('true')} chains held, {want.count('false')} refused, over {len(defects)} kinds of defect")
PY
  then
    status=1
  fi
fi

echo
echo "== RSA keys under the 2048-bit floor, held to OpenSSL's security level 2"
# Chains of RSA keys, one of them 1024 or 1536 bits at the leaf, the
# intermediate or the root, or none: each verdict OpenSSL's `verify
# -auth_level 2` gives, which refuses such a key at any depth. OpenSSL
# takes 1990 bits and up (NIST SP 800-56B's estimate), so 1990 to 2047,
# where std/x509's floor is the stricter, are left out. Python's verifier
# is no oracle here: it takes a 1024-bit leaf.
if [ -z "$PY" ] || ! command -v openssl >/dev/null 2>&1 || ! openssl verify -help 2>&1 | grep -q auth_level; then
  echo "  no python or no OpenSSL with -auth_level here, so the RSA floor goes uncompared"
else
  mkdir -p "$WORK/weak"
  if ! "$PY" - "$WORK/weak" <<'PY'
import datetime as dt, subprocess, sys
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.x509.oid import NameOID
work = sys.argv[1]
NOW = dt.datetime(2026, 6, 1, tzinfo=dt.timezone.utc)
DAY = dt.timedelta(days=1)
def name(cn): return x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, cn)])
def cert(cn, key, issuer, issuer_key, ca, sans=None):
    b = (x509.CertificateBuilder().subject_name(name(cn)).issuer_name(issuer).public_key(key.public_key())
         .serial_number(x509.random_serial_number()).not_valid_before(NOW - 30 * DAY).not_valid_after(NOW + 300 * DAY)
         .add_extension(x509.BasicConstraints(ca=ca, path_length=None), critical=True))
    if sans: b = b.add_extension(x509.SubjectAlternativeName([x509.DNSName(s) for s in sans]), critical=False)
    return b.sign(issuer_key, hashes.SHA256())
keys = {bits: rsa.generate_private_key(public_exponent=65537, key_size=bits) for bits in (1024, 1536)}
strong = [rsa.generate_private_key(public_exponent=65537, key_size=2048) for _ in range(3)]
cases, want = [], []
for where in ("none", "leaf", "intermediate", "root"):
    for bits in ((2048,) if where == "none" else (1024, 1536)):
        r, i, l = strong
        if where == "root": r = keys[bits]
        if where == "intermediate": i = keys[bits]
        if where == "leaf": l = keys[bits]
        root = cert(f"Root {where} {bits}", r, name(f"Root {where} {bits}"), r, True)
        inter = cert(f"Inter {where} {bits}", i, root.subject, r, True)
        leaf = cert(f"leaf {where} {bits}", l, inter.subject, i, False, ["www.example.com"])
        stem = f"{work}/{where}-{bits}"
        for part, c in (("root", root), ("inter", inter), ("leaf", leaf)):
            open(f"{stem}-{part}.pem", "wb").write(c.public_bytes(serialization.Encoding.PEM))
        run = subprocess.run(["openssl", "verify", "-auth_level", "2", "-attime", str(int(NOW.timestamp())),
                              "-CAfile", f"{stem}-root.pem", "-untrusted", f"{stem}-inter.pem", f"{stem}-leaf.pem"],
                             capture_output=True, text=True)
        want.append("true" if run.returncode == 0 else "false")
        h = lambda c: c.public_bytes(serialization.Encoding.DER).hex()
        cases.append(f"www.example.com {h(leaf)} {h(inter)} {h(root)} {where}-{bits}")
open(f"{work}/cases.txt", "w").write("\n".join(cases) + "\n")
open(f"{work}/want.txt", "w").write("\n".join(want) + "\n")
PY
  then
    echo "  the chains for OpenSSL could not be made"
    status=1
  else
    "$WORK/x509-release" verify "$WORK/weak/cases.txt" >"$WORK/weak/got.txt" 2>&1
    if ! "$PY" - "$WORK/weak" <<'PY'
import sys
work = sys.argv[1]
want = open(f"{work}/want.txt").read().split()
full = open(f"{work}/got.txt").read().splitlines()
cases = [c.split()[-1] for c in open(f"{work}/cases.txt").read().splitlines()]
got = [g.split(":")[0] for g in full]
bad = [(c, w, g) for c, w, g in zip(cases, want, full) if w != g.split(":")[0]]
if len(got) != len(want) or bad:
    print(f"  verdicts that differ from OpenSSL's ({len(got)} of {len(want)} answered):")
    for c, w, g in bad[:7]:
        print(f"    {c}: openssl {w}, iyi {g}")
    sys.exit(1)
if want != ["true"] + ["false"] * 6:
    print(f"  OpenSSL at level 2 answered {want}, not one chain held and six refused")
    sys.exit(1)
print(f"  {len(want)} verdicts as OpenSSL's at level 2: 2048-bit keys held; 1024 and 1536 bits refused at the leaf, the intermediate and the root")
PY
    then
      status=1
    fi
  fi
fi

echo
echo "== every certificate in the CA bundle, read as Python reads it"
BUNDLE=""
for candidate in /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt /etc/ssl/cert.pem; do
  if [ -f "$candidate" ]; then
    BUNDLE="$candidate"
    break
  fi
done
if [ -z "$PY" ] || [ -z "$BUNDLE" ] || ! "$PY" -c 'from cryptography import x509' >/dev/null 2>&1; then
  echo "  no python cryptography or no CA bundle here, so the roots go unread"
else
  "$PY" - "$BUNDLE" "$WORK/roots_want.txt" <<'PY'
import re, sys, warnings
warnings.simplefilter("ignore")
from cryptography import x509
from cryptography.exceptions import InvalidSignature, UnsupportedAlgorithm
from cryptography.x509.oid import ExtensionOID, SignatureAlgorithmOID
text = open(sys.argv[1], encoding="ascii", errors="replace").read()
lines = []
KU = ["digital_signature", "content_commitment", "key_encipherment", "data_encipherment", "key_agreement",
      "key_cert_sign", "crl_sign", "encipher_only", "decipher_only"]
for i, body in enumerate(re.findall(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", text, re.S)):
    c = x509.load_pem_x509_certificate(body.encode())
    ext = lambda cls: next((e.value for e in c.extensions if isinstance(e.value, cls)), None)
    bc = ext(x509.BasicConstraints)
    ku = ext(x509.KeyUsage)
    bits = "-"
    if ku is not None:
        n = 0
        for k, f in enumerate(KU):
            try:
                if getattr(ku, f): n |= 1 << k
            except ValueError:
                pass
        bits = str(n)
    eku = ext(x509.ExtendedKeyUsage)
    san = ext(x509.SubjectAlternativeName)
    dns = san.get_values_for_type(x509.DNSName) if san else []
    if c.signature_algorithm_oid in (SignatureAlgorithmOID.RSA_WITH_SHA1, SignatureAlgorithmOID.ECDSA_WITH_SHA1):
        verdict = "sha1"
    else:
        try:
            c.verify_directly_issued_by(c); verdict = "true"
        except (InvalidSignature, ValueError, UnsupportedAlgorithm):
            verdict = "false"
    lines.append(" ".join([str(i), str(c.version.value + 1), "true" if bc and bc.ca else "false",
                           str(bc.path_length) if bc and bc.path_length is not None else "-", bits,
                           ",".join(o.dotted_string for o in eku) if eku else "-",
                           ",".join(d.lower() for d in dns) or "-", verdict]))
open(sys.argv[2], "w").write("\n".join(lines) + "\n")
PY
  "$WORK/x509-release" roots "$BUNDLE" >"$WORK/roots_got.txt" 2>&1
  if cmp -s "$WORK/roots_want.txt" "$WORK/roots_got.txt"; then
    echo "  $(wc -l <"$WORK/roots_got.txt" | tr -d ' ') certificates read as Python reads them: version, basicConstraints, keyUsage, extKeyUsage, DNS names; $(grep -c ' true$' "$WORK/roots_got.txt") self-signatures checked, $(grep -c ' sha1$' "$WORK/roots_got.txt") under SHA-1 refused"
  else
    echo "  the bundle reads differently from Python:"
    diff "$WORK/roots_want.txt" "$WORK/roots_got.txt" | head -6 | cut -c1-200 | sed 's/^/    /'
    status=1
  fi
fi

echo
echo "== an error value's sentence, through .or_panic"
cat >"$WORK/refuse.iyi" <<'IYI'
module refuse

import std/x509::{Certificate}

Certificate.parse([2_u8, 1_u8, 1_u8]).or_panic
puts "accepted"
IYI
if "$IYI" run "$WORK/refuse.iyi" >"$WORK/refuse.out" 2>&1; then
  echo "  an INTEGER was accepted as a certificate"
  status=1
elif ! grep -qF "x509: asn1: expected a SEQUENCE, found INTEGER at offset 0" "$WORK/refuse.out"; then
  echo "  an INTEGER was refused without saying why: $(tr -d '\r' <"$WORK/refuse.out" | tail -1)"
  status=1
else
  echo "  x509: asn1: expected a SEQUENCE, found INTEGER at offset 0"
fi

echo
echo "== proving the checks can fail when the module is broken"
# prove_broken <label> <phrase> <old> <new> [module]: the exercise must
# fail on a copy of the module (std/x509 unless named) with <old>
# replaced, at the check that names <phrase>.
mutations=0
prove_broken() {
  mutations=$((mutations + 1))
  rm -rf "$WORK/patched"
  mkdir -p "$WORK/patched/std"
  if [ -z "$PY" ]; then
    echo "  no python3 on this machine, so the $1 proof is unmeasured"
    return
  fi
  if ! OLD="$3" NEW="$4" MODULE="${5:-x509}" "$PY" - <<PY
import os
from pathlib import Path
module = os.environ["MODULE"]
src = Path("$REPO/src/std/" + module + ".iyi").read_text(encoding="utf-8")
if src.count(os.environ["OLD"]) != 1:
    raise SystemExit("patch site missing or not one")
Path("$WORK/patched/std/" + module + ".iyi").write_text(src.replace(os.environ["OLD"], os.environ["NEW"], 1), encoding="utf-8")
PY
  then
    echo "  the $1 patch did not apply"
    status=1
  elif IYI_PATH="$WORK/patched${PSEP}$REPO/src${PSEP}$REPO/samples/iyi" "$IYI" run "$REPO/bench/std_x509_exercise.iyi" >"$WORK/mut.out" 2>&1; then
    echo "  the exercise PASSED on $1"
    status=1
  elif grep -qF -e "$2" "$WORK/mut.out"; then
    echo "  $1 is caught"
  else
    echo "  $1 failed, but not where it should have:"
    tail -2 "$WORK/mut.out" | sed 's/^/    /'
    status=1
  fi
}
prove_broken "a leaf out of its time taken" "a leaf past its end: expected a refusal" \
  '    return "#{leaf.subject_name} is not valid at #{now}' '    return nil if false && "#{leaf.subject_name} is not valid at #{now}'
prove_broken "an issuer out of its time taken" "an intermediate past its end: expected a refusal" \
  '    return "#{name} is not valid at #{now}' '    return nil if false && "#{name} is not valid at #{now}'
prove_broken "an issuer that is no CA taken" "an intermediate that is not a CA: expected a refusal" \
  '    return "#{name} is not a CA" unless issuer.basic_constraints && issuer.ca' ''
prove_broken "keyCertSign unchecked" "an intermediate not allowed keyCertSign: expected a refusal" \
  'if usage && (usage >> Certificate::KEY_CERT_SIGN) & 1 == 0' 'if false'
prove_broken "pathLenConstraint off by one" "a pathLenConstraint of 0 over another CA: expected a refusal" \
  'if length && chain.size - 1 > length' 'if length && chain.size - 2 > length'
prove_broken "extKeyUsage unchecked" "a leaf for clientAuth only: expected a refusal" \
  '    return true unless usages' '    return true'
prove_broken "a CA taken as the leaf" "a leaf that is a CA: expected a refusal" \
  '    return "#{leaf.subject_name} is a CA certificate, not a #{purpose.holder}'"'"'s" if leaf.ca' ''
prove_broken "unknown critical extensions passed over" "a leaf with an unknown critical extension: expected a refusal" \
  '        @unhandled_critical << oid if critical' ''
prove_broken "the issuer's signature unchecked" "a leaf signed by another key under the same name: expected a refusal" \
  '    problem = signed_error(child, child_at, issuer, search)' '    problem = nil'
prove_broken "the first candidate issuer only" "a decoy intermediate under the same name, tried first: refused" \
  '        search.failures << problem
        next' '        search.failures << problem
        return nil'
prove_broken "SHA-1 taken" "a leaf signed under SHA-1: expected a refusal" \
  '    when X509Oids::SHA1_RSA, X509Oids::ECDSA_SHA1
      return "#{what} is signed under SHA-1, which is refused"' '    when X509Oids::SHA1_RSA, X509Oids::ECDSA_SHA1
      return nil'
prove_broken "a wildcard for any number of labels" "a wildcard for two labels: expected a refusal" \
  '      return host[dot + 1, host.size - dot - 1] == rest' '      return host.ends_with?("." + rest)'
prove_broken "a host matched as a suffix" "another host: expected a refusal" \
  '    pattern == host
  end' '    pattern.ends_with?(host[host.index('"'"'.'"'"') || 0, host.size - (host.index('"'"'.'"'"') || 0)])
  end'
prove_broken "a name constraint matched as a bare suffix" "a name that only ends like the permitted one: expected a refusal" \
  '    name == constraint || name.ends_with?("." + constraint)' '    name.ends_with?(constraint)'
prove_broken "excluded names unchecked" "a name in the excluded subtree: expected a refusal" \
  '      if issuer.excluded_dns.any? { |c| X509Names.within?(dns, c) || X509Names.dns_matches?(dns, c) }' '      if false'
prove_broken "an IP range compared unmasked" "an address inside the permitted range: refused" \
  '      return false unless byte & mask == range[i] & mask' '      return false unless byte == range[i]'
prove_broken "IPv6 :: unexpanded" "an IPv6 address: refused" \
  '    head + Array(UInt8).new(16 - head.size - tail.size, 0_u8) + tail' '    head + tail'
# An IPv4-mapped IPv6 address is the IPv4 address it stands for: each
# break below reads one of the two spellings as written only.
prove_broken "an IPv4-mapped address kept from IPv4 ranges" "an IPv4-mapped address in an excluded IPv4 range, for ::ffff:10.0.0.1: expected a refusal" \
  '    ip_within?(plain, narrow)
  end' '    false
  end'
prove_broken "an IPv4-mapped range kept from IPv4 addresses" "an IPv4 address in an excluded IPv4-mapped range, for 10.0.0.1: expected a refusal" \
  '    range[12, 4] + range[28, 4]' '    range'
prove_broken "an IPv4-mapped address permitted by a range of IPv6 addresses" "an IPv4-mapped address under a permitted ::/0 alone, for 10.0.0.1" \
  'issuer.permitted_ips.any? { |c| X509Names.ip_under?(plain, c) }' 'issuer.permitted_ips.any? { |c| X509Names.ip_under?(ip, c) }'
prove_broken "a host matched to an address as written only" "a host written as its IPv4-mapped address, against the IPv4 entry" \
  '      return @ip_addresses.any? { |a| X509Names.unmapped(a) == plain }' '      return @ip_addresses.any? { |a| a == address }'
prove_broken "inner and outer algorithms unchecked" "an outer algorithm that is not the inner one refused" \
  '    unless inner_algorithm.raw == outer_algorithm.raw' '    if false'
prove_broken "a duplicate extension taken" "an extension written twice refused" \
  '      return X509Error.new("extension #{oid} appears twice") if seen.includes?(oid)' ''
# Unchecked, the bad byte reaches std/base64, which panics: the refusal
# the check expects never comes.
prove_broken "PEM's base64 unchecked" "base64: invalid byte" \
  '      return X509Error.new("a #{label} block with byte #{b} in its base64, at #{i}") unless ok' ''
prove_broken "a private key's block read by the reader for texts that are no secret" "a private key's block with bits past its data refused" \
  '    if label.ends_with?("PRIVATE KEY")' '    if false'
prove_broken "the purpose passed over: serverAuth asked of every chain" "a leaf for clientAuth only, as a client's" \
  '    usages.includes?(purpose.oid) || usages.includes?(X509Oids::ANY_EXTENDED_KEY_USAGE)' '    usages.includes?(X509Oids::SERVER_AUTH) || usages.includes?(X509Oids::ANY_EXTENDED_KEY_USAGE)'
prove_broken "an Ed25519 key's parameters taken" "an Ed25519 key whose algorithm carries parameters refused" \
  '      return X509Error.new("an Ed25519 key with parameters, which RFC 8410 says are absent") unless algorithm.size == 1' ''
prove_broken "an Ed25519 signature unchecked" "an Ed25519 leaf signed by another key under the root's name: expected a refusal" \
  '      return nil if key.verify(signed, signature)' '      return nil'
prove_broken "an Ed25519 signature's parameters taken" "an Ed25519 signature whose algorithm carries parameters: expected a refusal" \
  '    when X509Oids::ED25519
      return "#{algorithm} with parameters" unless parameters.nil?
      return "an Ed25519 signature under' '    when X509Oids::ED25519
      return "an Ed25519 signature under'
prove_broken "a search for a chain without a bound" "seven intermediates signing each other: refused with" \
  '  MAX_SIGNATURE_CHECKS = 100' '  MAX_SIGNATURE_CHECKS = 1_000_000'
prove_broken "an Ed25519 key off the curve taken" "an Ed25519 key off the curve refused" \
  '    return CurveError.new("Ed25519: the public key is not a point on the curve, or not its canonical encoding") unless CurvePoint.decode(p)' '' curve25519
# A name under constraints, judged as the host matcher reads it: each
# break below is the module as it was before SECURITY_REVIEW_TLS.md's
# finding, one rule at a time.
prove_broken "a name's final dot kept from its constraints" "a name under the excluded subtree with a final dot: expected a refusal" \
  '      dns = X509Names.unrooted(written)
      return "#{written} is no host name for #{name}'"'"'s constraints to judge" unless X509Names.labels?(dns)' '      dns = written'
prove_broken "a name with an empty label judged by its constraints" "a name with two final dots under the excluded subtree: expected a refusal" \
  '      return "#{written} is no host name for #{name}'"'"'s constraints to judge" unless X509Names.labels?(dns)' ''
prove_broken "a constraint with an empty label taken" "an excluded constraint with a final dot: expected a refusal" \
  '        return "#{name} constrains names by #{c.inspect}, which is no name" unless c.empty? || X509Names.labels?(c, leading_dot: true)' ''
prove_broken "a wildcard judged as one name by an excluded constraint" "a wildcard over a name in the excluded subtree: expected a refusal" \
  ' || X509Names.dns_matches?(dns, c) }' ' }'
prove_broken "a leaf's RSA key of any size taken" "a leaf whose key is 1024-bit RSA: expected a refusal" \
  '    weak = weak_key(leaf)
    return weak if weak' ''
prove_broken "an issuer's RSA key of any size taken" "an intermediate whose key is 1024-bit RSA: expected a refusal" \
  '    weak = weak_key(issuer)
    return weak if weak' ''
# What a search costs: each break below is the module as it was before
# the search was bounded by its work, one bound at a time.
prove_broken "a candidate's constraints judged before its signature" "a forged leaf under an issuer of 500 constraints: refused with" \
  '    problem = signed_error(child, child_at, issuer, search)
    return problem if problem
    judged_error(chain[0], issuer, issuer_at, search)' '    problem = judged_error(chain[0], issuer, issuer_at, search)
    return problem if problem
    signed_error(child, child_at, issuer, search)'
prove_broken "name constraint comparisons without a bound" "a leaf's 501 names under 500 constraints: expected a refusal" \
  '  MAX_CONSTRAINT_COMPARISONS = 250_000_i64' '  MAX_CONSTRAINT_COMPARISONS = 1_000_000_000_i64'
prove_broken "an issuer's constraints judged again on every path" "five intermediates signing each other under 200 constraints each: refused with" \
  '    return search.verdicts[issuer_at] if search.judged[issuer_at]' ''
prove_broken "a signature checked again under a key that answered" "seven intermediates under one key, answered together" \
  '      return search.signatures[child_at][i] if key == issuer.public_key_info' ''
prove_broken "an RSA key of 8193 bits taken" "a leaf whose key is 8193-bit RSA: expected a refusal" \
  '  MAX_RSA_BITS = 8192' '  MAX_RSA_BITS = 16384'
# Certificates given as distrusted: each break below passes one over.
prove_broken "a distrusted leaf taken" "a distrusted leaf: expected a refusal" \
  '    problem = distrusted_error(leaf, search.distrusted, search.distrusted_keys)
    return X509Error.new(problem) if problem' ''
prove_broken "a distrusted issuer taken" "a distrusted intermediate: expected a refusal" \
  '    distrusted = distrusted_error(issuer, search.distrusted, search.distrusted_keys)
    return distrusted if distrusted' ''
prove_broken "a distrusted key under another certificate taken" "an intermediate holding a distrusted certificate's key: expected a refusal" \
  '    if keys.any? { |info| info == certificate.public_key_info }' '    if false'
prove_broken "a distrusted key read only from a certificate that can be read" "an intermediate holding the key of a distrusted certificate that cannot be read: expected a refusal" \
  '      info = X509Keys.info_of(der)' '      read = Certificate.parse(der)
      info = read.is_a?(Certificate) ? read.public_key_info : nil'
prove_broken "a second extensions block read over the first" "a TBSCertificate with two extensions blocks refused" \
  '      return X509Error.new("#{field.describe} after [#{last}], where RFC 5280 has each of [1], [2] and [3] once and in order") unless tag > last' ''
prove_broken "an empty RelativeDistinguishedName taken" "an empty RDN refused: accepted" \
  '      return X509Error.new("an empty RelativeDistinguishedName") if attributes.empty?' ''
prove_broken "a name constraint's mask with a hole taken" "a name constraint's mask with a hole refused: accepted" \
  '          unless X509Names.prefix_mask?(range[range.size // 2, range.size // 2])' '          if false'
# X509.self_signed held to RFC 5280's bounds: each break below is the
# module as it was before the 0.19.0 PKI review's finding 4.
prove_broken "a common name over 64 characters written" "a first name of 65 characters refused" \
  '    if names[0].bytesize > MAX_COMMON_NAME' '    if false'
prove_broken "a serial's length judged before its sign byte" "a 20-byte serial with its top bit set refused" \
  '    if octets.size > MAX_SERIAL_OCTETS' '    if number.size > MAX_SERIAL_OCTETS'
prove_broken "a zero serial taken" "a zero serial refused" \
  '    return X509Error.new("a serial of 0, where RFC 5280 asks a positive number") unless number.any? { |b| b != 0_u8 }' ''
prove_broken "a version past Int64 added to" "arithmetic overflow" \
  'version #{number &+ 1}, past 3' 'version #{number + 1}, past 3'
prove_broken "an extension's name written unread" "an extension named" \
  '      return X509Error.new("#{e.oid.inspect} is not an object identifier") unless X509Der.oid?(e.oid)' ''
prove_broken "an arc of ten digits refused" "an extension named 1.2.1000000000 written" \
  'arc.bytesize > 10 || (arc.bytesize == 10 && arc > "2147483647")' 'arc.bytesize > 9'
prove_broken "a year DER cannot write taken" "a notAfter in year 10000 refused" \
  '    if not_before.to_utc.year < 0 || not_after.to_utc.year > 9999' '    if false'

echo
if [ "$status" -eq 0 ]; then
  echo "the std/x509 exercise holds ($mutations breaks caught)"
else
  echo "the std/x509 exercise did not hold"
fi
exit $status
