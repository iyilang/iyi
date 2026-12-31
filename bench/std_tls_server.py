"""A TLS 1.3 server that breaks the protocol one rule at a time, for
bench/std_tls_exercise.sh.

    python3 bench/std_tls_server.py WORKDIR

Writes WORKDIR/roots.pem (the root its certificates chain to),
WORKDIR/client.pem and client.key (an Ed25519 certificate and key for the
client to present when asked), WORKDIR/mlkem when its cryptography has
ML-KEM-768 and WORKDIR/port, then answers connections, each in a thread of
its own, until killed.
The scenario is the first label of the name the client sends by SNI:
`ok.tls.test` is a correct handshake followed by an echo, `bad-finished`
sends a Finished that does not match, and so on - SCENARIOS below lists
each and what it breaks. A correct handshake ends with the server checking
the client's Finished and echoing `echo:` and what the client sent, so a
client whose Finished is wrong is answered with an alert and no echo.

Written for this one purpose over Python's cryptography: the key schedule,
the record layer and the messages of RFC 9846, no more than the scenarios
use, and for two scenarios a whole TLS 1.2 handshake over the scripted
client's PRF and records. Not a TLS server for anything else.
"""
import datetime as dt
import hashlib
import os
import socket
import struct
import time
import sys
import threading

from cryptography import x509
from cryptography.hazmat.primitives import hashes, hmac, serialization
from cryptography.hazmat.primitives.asymmetric import ec, ed25519, padding, rsa, x25519
from cryptography.hazmat.primitives.ciphers.aead import AESGCM, ChaCha20Poly1305
from cryptography.hazmat.primitives.kdf.hkdf import HKDFExpand
from cryptography.x509.oid import NameOID

# Optional MTC peer fixtures, used only by std_mtc_exercise.sh.
MTC_MODE = os.environ.get("IYI_MTC_SCENARIO")
MTC_DIR = os.environ.get("IYI_MTC_DIR")

SCENARIOS = {
    "ok": "a correct handshake, ECDSA P-256 leaf, AES-128-GCM",
    "rsa": "an RSA leaf signing CertificateVerify with RSASSA-PSS",
    "p384": "a P-384 leaf signing with ecdsa_secp384r1_sha384",
    "ed25519": "an Ed25519 leaf signing CertificateVerify with ed25519",
    "mldsa": "an ML-DSA-65 leaf signing CertificateVerify with empty context",
    "mldsa-bad-cv": "an ML-DSA-65 CertificateVerify signature one bit off",
    "mldsa-context": "an ML-DSA-65 CertificateVerify signed with a nonempty context",
    "mldsa-mismatch": "an ML-DSA-65 key named mldsa87",
    "mldsa-p256": "a P-256 key named mldsa65",
    "aes256": "TLS_AES_256_GCM_SHA384, the SHA-384 key schedule",
    "chacha": "TLS_CHACHA20_POLY1305_SHA256",
    "ccs": "a ChangeCipherSpec before the encrypted flight",
    "fragmented": "each message in its own record, one split across two",
    "certreq": "a CertificateRequest naming ecdsa_secp256r1_sha256 alone, answered by an empty Certificate",
    "certreq-ed25519": "a CertificateRequest naming ed25519, answered by the client's certificate and CertificateVerify",
    "alpn": "ALPN answered with http/1.1",
    "hrr-cookie": "a HelloRetryRequest with a cookie, then the handshake",
    "keyupdate": "a KeyUpdate asking for one back, answered before the client's next data",
    "big": "40000 bytes back, over three records",
    "ticket": "a NewSessionTicket before the echo",
    "bad-finished": "a Finished one bit off",
    "bad-cv": "a CertificateVerify signature one bit off",
    "bad-cv-ed25519": "an Ed25519 CertificateVerify one bit off",
    "cv-ed25519-p256": "a P-256 key's signature named ed25519",
    "cv-pkcs1": "CertificateVerify under rsa_pkcs1_sha256",
    "cv-wrong-curve": "a P-384 key named ecdsa_secp256r1_sha256",
    "suite-unoffered": "TLS_AES_128_CCM_SHA256, which was not offered",
    "tls12": "a ServerHello with no supported_versions: TLS 1.2, to a client that did not ask for it",
    "tls12-resume": "a TLS 1.2 ServerHello echoing the client's session id: a resumption",
    "tls12-hello": "a TLS 1.2 ServerHello as it should be, after the ClientHello's TLS 1.2 offer is checked, then a hang-up",
    "tls12-downgrade": "a TLS 1.2 ServerHello whose random ends with DOWNGRD 01",
    "tls12-downgrade11": "a TLS 1.2 ServerHello whose random ends with DOWNGRD 00",
    "tls12-no-ems": "a TLS 1.2 ServerHello without extended_master_secret",
    "tls12-reneg": "a TLS 1.2 ServerHello whose renegotiation_info is not empty",
    "tls12-suite13": "a TLS 1.2 ServerHello choosing TLS_AES_128_GCM_SHA256",
    "tls12-version11": "a ServerHello choosing TLS 1.1",
    "tls12-versions": "a ServerHello whose supported_versions names TLS 1.2",
    "tls12-key-share": "a TLS 1.2 ServerHello carrying a key_share",
    "tls12-split-by-data": "a whole TLS 1.2 handshake, then half a HelloRequest, the echo and the rest",
    "tls12-oversize": "a whole TLS 1.2 handshake, then the echo in a record of 2^14 + 1 bytes of plaintext",
    "no-echo": "a ServerHello that does not echo the session id",
    "hrr-group": "a HelloRetryRequest for secp521r1, which the client does not offer",
    "hrr-p256": "a HelloRetryRequest for secp256r1, then the handshake in it",
    "hrr-p384": "a HelloRetryRequest for secp384r1, then the handshake in it",
    "hrr-p384-bad": "a HelloRetryRequest for secp384r1, then a ServerHello whose share is off the curve",
    "sh-wrong-group": "a ServerHello's share in secp256r1, the client's having been X25519's",
    "unsolicited-ext": "an extension in EncryptedExtensions nobody offered",
    "alpn-unoffered": "ALPN answered with a protocol not offered",
    "wrong-host": "a certificate for another name",
    "untrusted": "a certificate from a root the client does not trust",
    # Named untrusted-late-<token>.tls.test; what this side read after the
    # refusal goes to WORKDIR/refusals/<token>.
    "untrusted-late": "that, then three full records of 0.5-RTT data in the same write: the client's alert read, then the end of the stream",
    "untrusted-hold": "that, then a record of 0.5-RTT data every 50 ms for 5 s, nothing read and nothing closed",
    "expired": "a certificate past its end",
    "bad-record-mac": "the first protected record's tag one bit off",
    "oversize": "a ServerHello record past 2^14 + 256 bytes",
    "alert": "handshake_failure instead of a ServerHello",
    "cert-empty": "a Certificate with no certificates",
    "app-data-in-handshake": "application data before Finished",
    "trailing-after-finished": "a NewSessionTicket in the Finished's record",
    "zero-share": "an X25519 share of small order",
    "compression": "a ServerHello with a compression method",
    "sh-extension": "an extension in the ServerHello nobody offered",
    "certreq-no-sigalgs": "a CertificateRequest without signature_algorithms",
    "cert-many": "a Certificate of twelve certificates, the chain six times over",
    "slow-server": "a ServerHello a byte every half second, for ten seconds, then a hang-up",
    "sh-and-more": "EncryptedExtensions in the clear, in the ServerHello's record",
    "ku-no-sign": "a leaf whose keyUsage is keyEncipherment alone",
    "keyupdate-bad": "a KeyUpdate whose request is 2",
    "slow-echo": "the echo a second and a half late",
    "client-rekey": "the client's records read across its KeyUpdates, counted",
    "certreq-context": "a CertificateRequest with a request context, in the handshake",
    "cert-entry-ext": "a certificate entry with a signed_certificate_timestamp extension nobody asked for",
    "staple-garbage": "a stapled OCSP response that is DER and no OCSPResponse",
    "staple-type": "a CertificateStatus of status_type 2, where ocsp (1) was asked for",
    "staple-empty": "a CertificateStatus whose OCSPResponse is empty",
    "staple-twice": "the leaf's entry with status_request twice",
    "staple-other-cert": "a staple the issuer signed, for another certificate of its own",
    "sni-ack-data": "a server_name acknowledgement that is not empty",
    "user-canceled": "a user_canceled warning before the echo",
    "idle-most": "32 application data records of no bytes before the echo, the most passed over",
    "idle-over": "33 application data records of no bytes before the echo",
    "idle-again": "20 records of no bytes, half the echo, 20 more, and the rest: never 33 in a row",
    "idle-kinds": "33 records without data before the echo: empty ones, user_canceled warnings and KeyUpdates, 11 of each",
    "empty-handshake": "a handshake record of no bytes before the echo",
    "padded-max": "the echo padded to 2^14 + 1 bytes of inner plaintext, the most section 5.4 allows",
    "padded-over": "the echo padded to 2^14 + 2 bytes of inner plaintext, one past section 5.4's limit",
    "split-by-data": "half a NewSessionTicket, then the echo inside it, then the rest",
    "split-by-close": "half a NewSessionTicket, then close_notify",
    # Resumption: the first connection to each is an ok handshake that ends
    # with a real NewSessionTicket; the second, offering it, is checked -
    # its binder over the ClientHello, its obfuscated age against the time
    # since the ticket went, psk_dhe_ke its one mode - and then answered.
    "resume": "the ticket taken: pre_shared_key in the ServerHello, then EncryptedExtensions and Finished",
    "resume-declined": "the ticket passed over: a full handshake",
    "resume-identity": "a ServerHello taking identity 1, of the one offered",
    "resume-hash": "a SHA-256 ticket taken under TLS_AES_256_GCM_SHA384",
    "resume-no-share": "the ticket taken with no key_share, which psk_dhe_ke requires",
    "resume-cert": "the ticket taken, then a Certificate",
    "ticket-many": "twenty NewSessionTickets before the echo",
    "ticket-huge": "a NewSessionTicket whose ticket is 16,385 bytes, over two records",
    "ticket-bad": "a NewSessionTicket cut short",
    "ticket-wide": "a NewSessionTicket with 16,370 extensions of no bytes, each of another type",
    "ticket-twice": "the same, the last extension the first's type again",
    # Early data: the first connection's ticket allows 1024 bytes (4 for
    # early-small, none for early-unoffered); the second's early data is
    # taken (early: read to EndOfEarlyData under the early keys, echoed as
    # "early:..."), refused and passed over (early-refused, and early-alpn,
    # which chooses h2 where the ticket's protocol was http/1.1), must not
    # come (early-small), or is "taken" though none came (early-unoffered).
    "early": "early data taken",
    "early-refused": "early data refused and passed over",
    "early-small": "a ticket allowing 4 bytes, for 5 of early data",
    "early-alpn": "early data under an http/1.1 ticket, h2 chosen and the early data refused",
    "early-unoffered": "early_data in EncryptedExtensions with no early data sent",
    "hybrid-offer": "the ClientHello's X25519MLKEM768 share checked, then X25519's, one X25519 key in both; answered in X25519",
    "hybrid": "a handshake in X25519MLKEM768, ML-KEM's secret before X25519's (when this cryptography has ML-KEM)",
    "hybrid-short-ct": "an X25519MLKEM768 share of 1119 bytes",
    "hybrid-long-ct": "an X25519MLKEM768 share of 1121 bytes",
    "hybrid-bad-ct": "an X25519MLKEM768 ciphertext of random bytes: the client's secret is its implicit rejection's",
    "hybrid-zero-x25519": "an X25519MLKEM768 share whose X25519 key is of small order",
    "p256-short-share": "SecP256r1MLKEM768 ServerHello one byte short",
    "p256-long-share": "SecP256r1MLKEM768 ServerHello one byte long",
    "p256-bad-point": "SecP256r1MLKEM768 ServerHello with an invalid point",
    "p384-short-share": "SecP384r1MLKEM1024 ServerHello one byte short",
    "p384-long-share": "SecP384r1MLKEM1024 ServerHello one byte long",
    "p384-bad-point": "SecP384r1MLKEM1024 ServerHello with an invalid point",
    "hrr-hybrid": "a HelloRetryRequest for X25519MLKEM768, whose share was sent",
}

# X25519MLKEM768 (RFC 10024): cryptography has ML-KEM
# from 48 on, over an OpenSSL that has it. Without it the scenario that
# completes a hybrid handshake is not served (main writes WORKDIR/mlkem
# when it is), and the refusals, which need no ML-KEM, still are.
try:
    from cryptography.hazmat.primitives.asymmetric import mlkem
    mlkem.MLKEM768PrivateKey.generate()
except Exception:
    mlkem = None

try:
    from cryptography.hazmat.primitives.asymmetric import mldsa
    mldsa.MLDSA65PrivateKey.generate()
except (ImportError, AttributeError, ValueError):
    mldsa = None

# The tickets issued, by their bytes: (PSK, suite, age_add, when).
TICKETS = {}
NOW = dt.datetime.now(dt.timezone.utc)
DAY = dt.timedelta(days=1)
# untrusted-late's verdicts, by token: WORKDIR/refusals.
REFUSALS = None


def name(cn):
    return x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, cn)])


def issue(subject, key, issuer, issuer_key, ca, sans=None, start=NOW - DAY, end=NOW + 30 * DAY, extra=()):
    b = (x509.CertificateBuilder().subject_name(name(subject)).issuer_name(issuer)
         .public_key(key.public_key()).serial_number(x509.random_serial_number())
         .not_valid_before(start).not_valid_after(end)
         .add_extension(x509.BasicConstraints(ca=ca, path_length=None), critical=True))
    if sans:
        b = b.add_extension(x509.SubjectAlternativeName([x509.DNSName(s) for s in sans]), critical=False)
    for extension, critical in extra:
        b = b.add_extension(extension, critical=critical)
    return b.sign(issuer_key, hashes.SHA256())


class Pki:
    def __init__(self):
        self.root_key = ec.generate_private_key(ec.SECP256R1())
        self.root = issue("Scripted Root", self.root_key, name("Scripted Root"), self.root_key, True)
        self.inter_key = ec.generate_private_key(ec.SECP256R1())
        self.inter = issue("Scripted Inter", self.inter_key, self.root.subject, self.root_key, True)
        other_key = ec.generate_private_key(ec.SECP256R1())
        other = issue("Other Root", other_key, name("Other Root"), other_key, True)
        self.keys = {"p256": ec.generate_private_key(ec.SECP256R1()), "p384": ec.generate_private_key(ec.SECP384R1()),
                     "rsa": rsa.generate_private_key(public_exponent=65537, key_size=2048),
                     "ed25519": ed25519.Ed25519PrivateKey.generate()}
        if mldsa:
            self.keys["mldsa65"] = mldsa.MLDSA65PrivateKey.generate()
        self.leaves = {k: issue("leaf", v, self.inter.subject, self.inter_key, False, ["*.tls.test"]) for k, v in self.keys.items()}
        self.wrong_host = issue("leaf", self.keys["p256"], self.inter.subject, self.inter_key, False, ["other.example"])
        self.expired = issue("leaf", self.keys["p256"], self.inter.subject, self.inter_key, False, ["*.tls.test"],
                             start=NOW - 30 * DAY, end=NOW - DAY)
        self.untrusted = issue("leaf", self.keys["p256"], other.subject, other_key, False, ["*.tls.test"])
        self.client_key = ed25519.Ed25519PrivateKey.generate()
        # Past 16 KiB, with an extension nobody reads: a client's Certificate
        # must come in more than one record.
        bulk = x509.UnrecognizedExtension(x509.ObjectIdentifier("1.3.6.1.4.1.32473.1"), b"\x04\x82\x4e\x20" + bytes(20000))
        self.client = issue("client", self.client_key, self.inter.subject, self.inter_key, False, extra=[(bulk, False)])
        # A leaf whose keyUsage is keyEncipherment alone: it may not sign.
        no_sign = x509.KeyUsage(False, False, True, False, False, False, False, False, False)
        self.no_sign = issue("leaf", self.keys["p256"], self.inter.subject, self.inter_key, False, ["*.tls.test"], extra=[(no_sign, True)])
        if MTC_MODE:
            if not MTC_DIR:
                raise ValueError("IYI_MTC_DIR is required with IYI_MTC_SCENARIO")
            with open(os.path.join(MTC_DIR, "leaf.der"), "rb") as f:
                self.mtc_leaf = x509.load_der_x509_certificate(f.read())
            with open(os.path.join(MTC_DIR, "ca.der"), "rb") as f:
                self.mtc_ca = x509.load_der_x509_certificate(f.read())
            with open(os.path.join(MTC_DIR, "key.pem"), "rb") as f:
                self.keys["mtc"] = serialization.load_pem_private_key(f.read(), password=None)

    def staple_for(self, cert):
        """A good OCSP response for *cert*, signed by the intermediate that
        issued it: valid in every way, and for *cert* alone."""
        from cryptography.x509 import ocsp
        b = (ocsp.OCSPResponseBuilder().add_response(cert=cert, issuer=self.inter, algorithm=hashes.SHA1(),
             cert_status=ocsp.OCSPCertStatus.GOOD, this_update=NOW - DAY, next_update=NOW + DAY,
             revocation_time=None, revocation_reason=None).responder_id(ocsp.OCSPResponderEncoding.NAME, self.inter))
        return b.sign(self.inter_key, hashes.SHA256()).public_bytes(serialization.Encoding.DER)


def der(cert):
    return cert.public_bytes(serialization.Encoding.DER)


class Schedule:
    def __init__(self, suite):
        self.sha384 = suite == 0x1302
        self.hash = hashes.SHA384() if self.sha384 else hashes.SHA256()
        self.size = 48 if self.sha384 else 32
        self.suite = suite

    def digest(self, data):
        h = hashes.Hash(self.hash); h.update(data); return h.finalize()

    def hmac(self, key, data):
        h = hmac.HMAC(key, self.hash); h.update(data); return h.finalize()

    def extract(self, salt, ikm):
        return self.hmac(salt, ikm)

    def expand_label(self, secret, label, context, length):
        full = b"tls13 " + label
        info = struct.pack(">HB", length, len(full)) + full + bytes([len(context)]) + context
        return HKDFExpand(self.hash, length, info).derive(secret)

    def derive(self, secret, label, transcript):
        return self.expand_label(secret, label, self.digest(transcript), self.size)

    def finished(self, secret, transcript):
        return self.hmac(self.expand_label(secret, b"finished", b"", self.size), self.digest(transcript))


class Cipher:
    def __init__(self, schedule, secret):
        size = 16 if schedule.suite == 0x1301 else 32
        key = schedule.expand_label(secret, b"key", b"", size)
        self.iv = schedule.expand_label(secret, b"iv", b"", 12)
        self.aead = ChaCha20Poly1305(key) if schedule.suite == 0x1303 else AESGCM(key)
        self.seq = 0

    def nonce(self):
        n = bytearray(self.iv)
        for i in range(8):
            n[11 - i] ^= (self.seq >> (8 * i)) & 0xFF
        return bytes(n)

    def seal(self, type_, content, corrupt=False, pad=0):
        inner = content + bytes([type_]) + bytes(pad)
        header = bytes([23, 3, 3]) + struct.pack(">H", len(inner) + 16)
        sealed = bytearray(self.aead.encrypt(self.nonce(), inner, header))
        if corrupt:
            sealed[-1] ^= 1
        self.seq += 1
        return header + bytes(sealed)

    def open(self, header, body):
        inner = self.aead.decrypt(self.nonce(), body, header)
        self.seq += 1
        inner = inner.rstrip(b"\x00")
        return inner[-1], inner[:-1]


def message(type_, body):
    return bytes([type_]) + len(body).to_bytes(3, "big") + body


def ext(type_, data):
    return struct.pack(">HH", type_, len(data)) + data


def key_shares(exts):
    """The ClientHello's key_share entries, in order: [(group, key)]."""
    ks = exts.get(51, b"")
    out, j = [], 2
    while j < len(ks):
        g, n = struct.unpack(">HH", ks[j:j + 4])
        out.append((g, ks[j + 4:j + 4 + n]))
        j += 4 + n
    return out


def plain(type_, content):
    return bytes([type_, 3, 3]) + struct.pack(">H", len(content)) + content


class Conn:
    def __init__(self, sock, pki):
        self.sock = sock
        self.pki = pki
        self.buf = b""

    def read_exact(self, n):
        while len(self.buf) < n:
            got = self.sock.recv(65536)
            if not got:
                raise EOFError
            self.buf += got
        out, self.buf = self.buf[:n], self.buf[n:]
        return out

    def record(self):
        header = self.read_exact(5)
        return header, self.read_exact(int.from_bytes(header[3:5], "big"))

    def client_hello(self):
        header, body = self.record()
        assert header[0] == 22, header
        ch = body
        while len(ch) < 4 or len(ch) < 4 + int.from_bytes(ch[1:4], "big"):
            _, more = self.record()
            ch += more
        assert ch[0] == 1
        b = ch[4:]
        i = 2
        random = b[i:i + 32]; i += 32
        sid = b[i + 1:i + 1 + b[i]]; i += 1 + b[i]
        n = int.from_bytes(b[i:i + 2], "big"); suites = [int.from_bytes(b[i + 2 + k:i + 4 + k], "big") for k in range(0, n, 2)]; i += 2 + n
        i += 1 + b[i]
        exts = {}
        end = i + 2 + int.from_bytes(b[i:i + 2], "big"); i += 2
        while i < end:
            t, l = struct.unpack(">HH", b[i:i + 4]); exts[t] = b[i + 4:i + 4 + l]; i += 4 + l
        sni = exts[0][5:].decode() if 0 in exts else ""
        share = None
        ks = exts.get(51, b"")
        j = 2
        while j < len(ks):
            g, l = struct.unpack(">HH", ks[j:j + 4])
            if g == 0x1d:
                share = ks[j + 4:j + 4 + l]
            j += 4 + l
        alpn = []
        if 16 in exts:
            a = exts[16][2:]
            while a:
                alpn.append(a[1:1 + a[0]].decode()); a = a[1 + a[0]:]
        return ch, sid, suites, sni, share, alpn, exts

    def serve12(self, s, ch):
        """A whole TLS 1.2 handshake, as a server of 1.2 alone - so no
        downgrade sentinel: ECDHE in X25519, the P-256 leaf signing under
        ecdsa_secp256r1_sha256, AES-128-GCM, the extended master secret -
        the client's request read, and then the scenario's one rule broken:
        tls12-split-by-data sends half a HelloRequest, the echo, then the
        rest; tls12-oversize the echo in a record of 2^14 + 1 bytes of
        plaintext, one past RFC 5246 section 6.2.1's limit."""
        # TLS 1.2's PRF and records are the scripted client's; bench/ is
        # left as it was found.
        sys.dont_write_bytecode = True
        from std_tls_client import Cipher12, prf
        client_random = ch[6:38]
        server_random = os.urandom(32)
        e = ext(23, b"") + ext(0xff01, b"\x00")
        sh = message(2, b"\x03\x03" + server_random + b"\x20" + os.urandom(32) + struct.pack(">HB", 0xc02b, 0) + struct.pack(">H", len(e)) + e)
        entries = b"".join(len(d).to_bytes(3, "big") + d for d in (der(self.pki.leaves["p256"]), der(self.pki.inter)))
        cert = message(11, len(entries).to_bytes(3, "big") + entries)
        key = x25519.X25519PrivateKey.generate()
        params = b"\x03\x00\x1d\x20" + key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
        signature = self.pki.keys["p256"].sign(client_random + server_random + params, ec.ECDSA(hashes.SHA256()))
        ske = message(12, params + struct.pack(">HH", 0x0403, len(signature)) + signature)
        done = message(14, b"")
        self.sock.sendall(plain(22, sh + cert + ske + done))
        transcript = ch + sh + cert + ske + done
        # The client's ClientKeyExchange, its ChangeCipherSpec, then its
        # Finished under its keys.
        flight = b""
        while True:
            header, body = self.record()
            if header[0] == 20:
                break
            assert header[0] == 22, f"a record of type {header[0]} in the client's TLS 1.2 flight"
            flight += body
        assert flight[0] == 16 and len(flight) == 4 + int.from_bytes(flight[1:4], "big"), "the client's flight is not one ClientKeyExchange"
        shared = key.exchange(x25519.X25519PublicKey.from_public_bytes(flight[5:5 + flight[4]]))
        transcript += flight
        master = prf("sha256", shared, b"extended master secret", hashlib.sha256(transcript).digest(), 48)
        block = prf("sha256", master, b"key expansion", server_random + client_random, 40)
        reader = Cipher12(0xc02b, block[:16], block[32:36])
        writer = Cipher12(0xc02b, block[16:32], block[36:40])
        type_, finished = reader.open(*self.record())
        assert type_ == 22 and finished == message(20, prf("sha256", master, b"client finished", hashlib.sha256(transcript).digest(), 12)), \
            "the client's TLS 1.2 Finished"
        transcript += finished
        ours = message(20, prf("sha256", master, b"server finished", hashlib.sha256(transcript).digest(), 12))
        self.sock.sendall(plain(20, b"\x01") + writer.seal(22, ours))
        type_, data = reader.open(*self.record())
        assert type_ == 23, f"a record of type {type_} where the client's request belongs"
        echo = b"echo:" + data
        if s == "tls12-split-by-data":
            hello_request = message(0, b"")
            out = writer.seal(22, hello_request[:2]) + writer.seal(23, echo) + writer.seal(22, hello_request[2:])
        else:
            out = writer.seal(23, echo + bytes(16385 - len(echo)))
        self.sock.sendall(out + writer.seal(21, b"\x01\x00"))

    def serve(self):
        ch, sid, suites, sni, share, alpn, exts = self.client_hello()
        s = sni.split(".")[0]
        if MTC_MODE:
            assert sni == "b.example", f"unexpected MTC test name {sni!r}"
            if MTC_MODE == "unoffered":
                assert 51764 not in exts, "trust_anchors was offered"
            else:
                assert exts.get(51764) == bytes.fromhex("00050481fd5901"), "incorrect trust_anchors offer"
            s = "mtc"
        token = None
        if s.startswith("untrusted-late-"):
            s, token = "untrusted-late", s[len("untrusted-late-"):]
        transcript = ch
        if s == "alert":
            self.sock.sendall(plain(21, bytes([2, 40])))
            return
        if s == "tls12":
            # The client was not asked for TLS 1.2: its ClientHello offers 1.3
            # alone, and nothing of 1.2's.
            assert exts.get(43) == b"\x02\x03\x04", f"supported_versions {exts.get(43)!r}, not TLS 1.3 alone"
            assert not [x for x in suites if x >> 8 != 0x13], f"TLS 1.2 suites offered: {suites}"
            assert 23 not in exts and 0xff01 not in exts, "TLS 1.2's extensions offered"
        if s in ("tls12-split-by-data", "tls12-oversize"):
            self.serve12(s, ch)
            return
        if s.startswith("tls12-"):
            # A TLS 1.2 ServerHello, one rule broken, then a hang-up: the
            # client must refuse it before reading on. tls12-hello checks the
            # ClientHello's offer of 1.2 first and breaks nothing.
            if s == "tls12-hello":
                assert exts.get(43) == b"\x04\x03\x04\x03\x03", f"supported_versions {exts.get(43)!r}, not TLS 1.3 then 1.2"
                assert exts.get(23) == b"", "no extended_master_secret offered"
                assert exts.get(0xff01) == b"\x00", "no empty renegotiation_info offered"
                assert exts.get(11) == b"\x01\x00", "ec_point_formats not uncompressed alone"
                offered12 = [x for x in suites if x in (0xc02b, 0xc02f, 0xc02c, 0xc030, 0xcca9, 0xcca8)]
                assert offered12 == [0xc02b, 0xc02f, 0xc02c, 0xc030, 0xcca9, 0xcca8], f"TLS 1.2 suites offered: {offered12}"
            tail = {"tls12-downgrade": b"DOWNGRD\x01", "tls12-downgrade11": b"DOWNGRD\x00"}.get(s, os.urandom(8))
            # tls12-hello's ServerHello is followed by access_denied, which the
            # client reads only if it took the ServerHello.
            e = b"" if s == "tls12-no-ems" else ext(23, b"")
            e += ext(0xff01, b"\x01\x00" if s == "tls12-reneg" else b"\x00")
            if s == "tls12-key-share":
                e += ext(51, b"\x00\x1d" + struct.pack(">H", 32) + os.urandom(32))
            if s == "tls12-versions":
                e = ext(43, b"\x03\x03")
            # tls12-versions is read as TLS 1.3 (it carries supported_versions),
            # so it echoes the session id and names a TLS 1.3 suite.
            own = sid if s in ("tls12-versions", "tls12-resume") else os.urandom(32)
            sh = message(2, (b"\x03\x02" if s == "tls12-version11" else b"\x03\x03") + os.urandom(24) + tail + bytes([len(own)]) + own
                         + struct.pack(">HB", 0x1301 if s in ("tls12-suite13", "tls12-versions") else 0xc02b, 0) + struct.pack(">H", len(e)) + e)
            self.sock.sendall(plain(22, sh) + (plain(21, bytes([2, 49])) if s == "tls12-hello" else b""))
            return
        suite = {"aes256": 0x1302, "chacha": 0x1303, "suite-unoffered": 0x1304}.get(s, 0x1301)
        psk = None
        if s.startswith(("resume", "early")) and 41 in exts:
            judged = self.judge_psk(ch, exts)
            if isinstance(judged, int):
                self.sock.sendall(plain(21, bytes([2, judged])))
                return
            psk = None if s == "resume-declined" else judged
            if s == "resume-hash":
                suite = 0x1302
        schedule = Schedule(0x1301 if suite == 0x1304 else suite)
        groups = exts.get(10, b"")
        if s == "hybrid-offer":
            offered = [int.from_bytes(groups[k:k + 2], "big") for k in range(2, len(groups), 2)]
            assert offered == [0x11ec, 0x1d, 0x17, 0x18], f"supported_groups {offered}, not X25519MLKEM768, X25519, secp256r1, secp384r1"
            entries = key_shares(exts)
            assert [(g, len(k)) for g, k in entries] == [(0x11ec, 1216), (0x1d, 32)], f"key shares {[(g, len(k)) for g, k in entries]}"
            assert entries[0][1][1184:] == entries[1][1], "the hybrid share's X25519 key is not the X25519 share"
        if s in ("hrr-cookie", "hrr-group", "hrr-p256", "hrr-p384", "hrr-p384-bad", "hrr-hybrid"):
            offered = [int.from_bytes(groups[k:k + 2], "big") for k in range(2, len(groups), 2)]
            assert 0x17 in offered and 0x18 in offered, f"secp256r1 and secp384r1 not among the client's groups {offered}"
            retry_random = bytes.fromhex("cf21ad74e59a6111be1d8c021e65b891c2a211167abb8c5e079e09e2c8a8339c")
            asked = {"hrr-cookie": ext(44, struct.pack(">H", 8) + b"cookie!!"), "hrr-group": ext(51, b"\x00\x19"),
                     "hrr-p256": ext(51, b"\x00\x17"), "hrr-p384": ext(51, b"\x00\x18"), "hrr-p384-bad": ext(51, b"\x00\x18"),
                     "hrr-hybrid": ext(51, b"\x11\xec")}[s]
            e = ext(43, b"\x03\x04") + asked
            hrr = message(2, b"\x03\x03" + retry_random + bytes([len(sid)]) + sid + struct.pack(">HB", suite, 0) + struct.pack(">H", len(e)) + e)
            self.sock.sendall(plain(22, hrr))
            if s in ("hrr-group", "hrr-hybrid"):
                return
            first = schedule.digest(ch)
            ch2, sid, suites, sni, share, alpn, exts = self.client_hello()
            if s == "hrr-cookie":
                assert exts.get(44) == struct.pack(">H", 8) + b"cookie!!", "no cookie echoed"
            transcript = bytes([254, 0, 0, len(first)]) + first + hrr + ch2
        # The curve a HelloRetryRequest asked for, and its group and point size.
        asked_curve = {"hrr-p256": (ec.SECP256R1(), 0x17, 65), "hrr-p384": (ec.SECP384R1(), 0x18, 97),
                       "hrr-p384-bad": (ec.SECP384R1(), 0x18, 97)}.get(s)
        if asked_curve:
            # The second ClientHello's one share, in that group.
            curve, wanted_group, size = asked_curve
            ks = exts.get(51, b"")
            g, l = struct.unpack(">HH", ks[2:6])
            assert g == wanted_group and l == size and len(ks) == 6 + l, f"the second ClientHello's share is not one point in group {wanted_group:#x}"
            peer_point = ks[6:6 + l]
            ec_key = ec.generate_private_key(curve)
        key = x25519.X25519PrivateKey.generate()
        mine = key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
        if s == "zero-share":
            mine = bytes(32)
        e = b""
        if s != "tls12":
            e += ext(43, b"\x03\x04")
        if asked_curve:
            curve, wanted_group, size = asked_curve
            mine = ec_key.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
            if s == "hrr-p384-bad":
                mine = mine[:-1] + bytes([mine[-1] ^ 1])
            e += ext(51, struct.pack(">HH", wanted_group, size) + mine)
        elif s == "sh-wrong-group":
            mine = ec.generate_private_key(ec.SECP256R1()).public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
            e += ext(51, b"\x00\x17" + struct.pack(">H", 65) + mine)
        elif s in ("p256-short-share", "p256-long-share", "p256-bad-point",
                   "p384-short-share", "p384-long-share", "p384-bad-point"):
            wide = s.startswith("p384")
            group, curve, ct_size = (0x11ed, ec.SECP384R1(), 1568) if wide else (0x11eb, ec.SECP256R1(), 1088)
            client_share = dict(key_shares(exts)).get(group)
            assert client_share is not None and len(client_share) == (1665 if wide else 1249)
            point = ec.generate_private_key(curve).public_key().public_bytes(
                serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
            if s.endswith("bad-point"):
                point = b"\x04" + bytes(len(point) - 1)
            mine = point + os.urandom(ct_size)
            if s.endswith("short-share"):
                mine = mine[:-1]
            elif s.endswith("long-share"):
                mine += b"\x00"
            e += ext(51, struct.pack(">HH", group, len(mine)) + mine)
        elif s.startswith("hybrid") and s != "hybrid-offer":
            # The client's hybrid share is its ML-KEM-768 encapsulation key,
            # then its X25519 key; this side answers the ciphertext, then
            # its own X25519 key.
            hybrid = dict(key_shares(exts)).get(0x11ec)
            assert hybrid is not None and len(hybrid) == 1216, "no X25519MLKEM768 share of 1216 bytes"
            if s == "hybrid":
                kem_secret, ciphertext = mlkem.MLKEM768PublicKey.from_public_bytes(hybrid[:1184]).encapsulate()
            else:
                ciphertext = os.urandom(1088)
            mine = ciphertext + (bytes(32) if s == "hybrid-zero-x25519" else mine)
            mine = {"hybrid-short-ct": mine[:1119], "hybrid-long-ct": mine + b"\x00"}.get(s, mine)
            e += ext(51, b"\x11\xec" + struct.pack(">H", len(mine)) + mine)
        elif s != "resume-no-share" or psk is None:
            e += ext(51, b"\x00\x1d" + struct.pack(">H", 32) + mine)
        if psk is not None:
            e += ext(41, struct.pack(">H", 1 if s == "resume-identity" else 0))
        if s == "sh-extension":
            e += ext(0xff00, b"")
        echo = b"\x00" * len(sid) if s == "no-echo" else sid
        sh = message(2, b"\x03\x03" + os.urandom(32) + bytes([len(echo)]) + echo + struct.pack(">HB", suite, 1 if s == "compression" else 0)
                     + struct.pack(">H", len(e)) + e)
        record = plain(22, sh + (message(8, b"\x00\x00") if s == "sh-and-more" else b""))
        if s == "oversize":
            record = bytes([22, 3, 3]) + struct.pack(">H", 16384 + 257) + sh + b"\x00" * (16384 + 257 - len(sh))
        if s == "slow-server":
            started = time.monotonic()
            for b in record:
                if time.monotonic() - started > 10:
                    return
                try:
                    self.sock.sendall(bytes([b]))
                except OSError:
                    return
                time.sleep(0.5)
            return
        self.sock.sendall(record)
        if s in ("p256-short-share", "p256-long-share", "p256-bad-point",
                 "p384-short-share", "p384-long-share", "p384-bad-point"):
            header, body = self.record()
            assert header[0] == 21 and body == b"\x02\x2f", f"{s}: expected fatal illegal_parameter, got {header.hex()} {body.hex()}"
            print(f"{s}: received fatal illegal_parameter", flush=True)
            return
        if s in ("tls12", "no-echo", "suite-unoffered", "zero-share", "compression", "sh-extension", "oversize", "sh-wrong-group",
                 "sh-and-more", "hybrid-short-ct", "hybrid-long-ct", "hybrid-zero-x25519", "hrr-p384-bad") or (psk is not None and s in ("resume-identity", "resume-hash", "resume-no-share")):
            return
        transcript += sh
        if asked_curve:
            shared = ec_key.exchange(ec.ECDH(), ec.EllipticCurvePublicKey.from_encoded_point(asked_curve[0], peer_point))
        elif s == "hybrid":
            # The draft's section 4.3: ML-KEM's secret, then X25519's.
            shared = kem_secret + key.exchange(x25519.X25519PublicKey.from_public_bytes(hybrid[1184:]))
        elif s == "hybrid-bad-ct":
            # The client decapsulates a random ciphertext to J(z || c), which
            # this side cannot know: its keys are not the client's.
            shared = os.urandom(64)
        else:
            shared = key.exchange(x25519.X25519PublicKey.from_public_bytes(share))
        early = schedule.extract(bytes(schedule.size), psk if psk is not None else bytes(schedule.size))
        hs = schedule.extract(schedule.derive(early, b"derived", b""), shared)
        c_hs = schedule.derive(hs, b"c hs traffic", transcript)
        s_hs = schedule.derive(hs, b"s hs traffic", transcript)
        writer = Cipher(schedule, s_hs)
        reader = Cipher(schedule, c_hs)
        if s == "ccs":
            self.sock.sendall(plain(20, b"\x01"))

        ee_ext = b""
        if MTC_MODE:
            # Valid IDs an implementation may not support: a component of
            # 2^64 (13 bytes), and one past TrustAnchorID<1..32>.
            known = bytes.fromhex("0481fd5901")
            huge = bytes.fromhex("0d81fd5982808080808080808000")
            long = b"\x21" + b"\x01" * 33
            unsupported = lambda *ids: struct.pack(">H", len(b"".join(ids))) + b"".join(ids)
            available = {
                "ee-unsupported": unsupported(huge, long, known),
                "ee-all-unsupported": unsupported(huge, long),
                "ee-empty": bytes.fromhex("0000"),
                "ee-zero-id": bytes.fromhex("000100"),
                "ee-truncated": bytes.fromhex("00020481"),
            }.get(MTC_MODE, bytes.fromhex("00050481fd5901"))
            ee_ext += ext(51764, available)
        if s == "alpn" and "http/1.1" in alpn:
            ee_ext += ext(16, struct.pack(">H", 9) + b"\x08http/1.1")
        if s == "alpn-unoffered":
            ee_ext += ext(16, struct.pack(">H", 7) + b"\x06spdy/3")
        if s == "unsolicited-ext":
            ee_ext += ext(0xff01, b"")
        if s == "early-alpn" and alpn:
            # http/1.1 for the ticket, h2 for the connection that resumes.
            ee_ext += ext(16, struct.pack(">H", 9) + b"\x08http/1.1") if psk is None else ext(16, struct.pack(">H", 3) + b"\x02h2")
        if psk is not None and s == "early-small" and 42 in exts:
            self.sock.sendall(plain(21, bytes([2, 47])))
            return
        if psk is not None and s in ("early", "early-unoffered"):
            ee_ext += ext(42, b"")
        if s == "sni-ack-data":
            ee_ext += ext(0, b"\x00")
        messages = [message(8, struct.pack(">H", len(ee_ext)) + ee_ext)]
        if s == "certreq":
            messages.append(message(13, b"\x00" + struct.pack(">H", 8) + ext(13, struct.pack(">H", 2) + b"\x04\x03")))
        if s == "certreq-ed25519":
            messages.append(message(13, b"\x00" + struct.pack(">H", 10) + ext(13, struct.pack(">H", 4) + b"\x04\x03\x08\x07")))
        if s == "certreq-context":
            messages.append(message(13, b"\x02ab" + struct.pack(">H", 8) + ext(13, struct.pack(">H", 2) + b"\x04\x03")))
        if s == "certreq-no-sigalgs":
            messages.append(message(13, b"\x00" + struct.pack(">H", 4) + ext(0xff02, b"")))
        kind = {"rsa": "rsa", "cv-pkcs1": "rsa", "p384": "p384", "cv-wrong-curve": "p384", "ed25519": "ed25519",
                "bad-cv-ed25519": "ed25519"}.get(s, "mldsa65" if s.startswith("mldsa") and s != "mldsa-p256" else "p256")
        leaf = {"wrong-host": self.pki.wrong_host, "expired": self.pki.expired, "untrusted": self.pki.untrusted,
                "untrusted-late": self.pki.untrusted, "untrusted-hold": self.pki.untrusted,
                "ku-no-sign": self.pki.no_sign}.get(s, self.pki.leaves[kind])
        sent = (leaf, self.pki.inter) * (6 if s == "cert-many" else 1)
        if MTC_MODE:
            kind = "mtc"
            sent = (self.pki.mtc_leaf, self.pki.mtc_ca) if MTC_MODE == "entry-second" else (self.pki.mtc_leaf,)
        # Extensions on the leaf's entry (on every entry for cert-entry-ext):
        # signed_certificate_timestamp, which nobody asked for, and the
        # status_request staples the client did ask for, broken one way each.
        leaf_ext = {"cert-entry-ext": ext(18, b""),
                    "staple-garbage": ext(5, b"\x01" + (5).to_bytes(3, "big") + b"\x30\x03\x02\x01\x00"),
                    "staple-type": ext(5, b"\x02" + (3).to_bytes(3, "big") + b"abc"),
                    "staple-empty": ext(5, b"\x01\x00\x00\x00"),
                    "staple-twice": ext(5, b"\x01\x00\x00\x01\x00") * 2}.get(s, b"")
        if s == "staple-other-cert":
            staple = self.pki.staple_for(self.pki.wrong_host)
            leaf_ext = ext(5, b"\x01" + len(staple).to_bytes(3, "big") + staple)
        entry_ext = [leaf_ext if i == 0 or s == "cert-entry-ext" else b"" for i in range(len(sent))]
        if MTC_MODE:
            entry_ext[0] = ext(51764, b"x" if MTC_MODE == "entry-data" else b"")
            if MTC_MODE == "entry-second":
                entry_ext[1] = ext(51764, b"")
        entries = b"" if s == "cert-empty" else b"".join(len(der(c)).to_bytes(3, "big") + der(c) + len(e).to_bytes(2, "big") + e
                                                         for c, e in zip(sent, entry_ext))
        messages.append(message(11, b"\x00" + len(entries).to_bytes(3, "big") + entries))
        if s == "cert-empty":
            messages.append(message(15, b"\x04\x03\x00\x00"))
        else:
            transcript_cv = transcript + b"".join(messages)
            signed = b" " * 64 + b"TLS 1.3, server CertificateVerify\x00" + schedule.digest(transcript_cv)
            k = self.pki.keys[kind]
            if kind == "rsa" and s == "cv-pkcs1":
                scheme, sig = 0x0401, k.sign(signed, padding.PKCS1v15(), hashes.SHA256())
            elif kind == "rsa":
                scheme, sig = 0x0804, k.sign(signed, padding.PSS(mgf=padding.MGF1(hashes.SHA256()), salt_length=32), hashes.SHA256())
            elif kind == "p384" and s != "cv-wrong-curve":
                scheme, sig = 0x0503, k.sign(signed, ec.ECDSA(hashes.SHA384()))
            elif kind == "p384":
                scheme, sig = 0x0403, k.sign(signed, ec.ECDSA(hashes.SHA256()))
            elif kind == "ed25519":
                scheme, sig = 0x0807, k.sign(signed)
            elif kind == "mldsa65":
                scheme = 0x0906 if s == "mldsa-mismatch" else 0x0905
                sig = k.sign(signed, context=b"wrong" if s == "mldsa-context" else b"")
            elif s == "mldsa-p256":
                scheme, sig = 0x0905, k.sign(signed, ec.ECDSA(hashes.SHA256()))
            elif s == "cv-ed25519-p256":
                scheme, sig = 0x0807, k.sign(signed, ec.ECDSA(hashes.SHA256()))
            else:
                scheme, sig = 0x0403, k.sign(signed, ec.ECDSA(hashes.SHA256()))
            if s in ("bad-cv", "bad-cv-ed25519", "mldsa-bad-cv"):
                sig = sig[:-1] + bytes([sig[-1] ^ 1])
            messages.append(message(15, struct.pack(">HH", scheme, len(sig)) + sig))
        if psk is not None and s != "resume-cert":
            # Resumed: EncryptedExtensions alone before Finished.
            messages = messages[:1]
        transcript += b"".join(messages)
        verify = schedule.finished(s_hs, transcript)
        if s == "bad-finished":
            verify = bytes([verify[0] ^ 1]) + verify[1:]
        finished = message(20, verify)
        transcript += finished
        flight = b"".join(messages) + finished
        if s == "app-data-in-handshake":
            self.sock.sendall(writer.seal(22, b"".join(messages)) + writer.seal(23, b"early"))
            return
        if s == "trailing-after-finished":
            self.sock.sendall(writer.seal(22, flight + message(4, b"\x00" * 13)))
            return
        if s == "untrusted-late":
            self.refused_late(schedule, hs, transcript, writer.seal(22, flight), reader, token)
            return
        if s == "untrusted-hold":
            self.held_refusal(schedule, hs, transcript, writer.seal(22, flight))
            return
        if s == "fragmented":
            out = b""
            for m in messages + [finished]:
                if m[0] == 11:
                    half = len(m) // 2
                    out += writer.seal(22, m[:half]) + writer.seal(22, m[half:])
                else:
                    out += writer.seal(22, m)
            self.sock.sendall(out)
        else:
            self.sock.sendall(writer.seal(22, flight, corrupt=(s == "bad-record-mac")))
        if s in ("bad-finished", "bad-cv", "cv-pkcs1", "cv-wrong-curve", "unsolicited-ext", "alpn-unoffered",
                 "mldsa-bad-cv", "mldsa-context", "mldsa-mismatch", "mldsa-p256",
                 "wrong-host", "untrusted", "expired", "bad-record-mac", "cert-empty", "certreq-no-sigalgs", "cert-many", "ku-no-sign",
                 "certreq-context", "cert-entry-ext", "sni-ack-data", "staple-garbage", "staple-type", "staple-empty",
                 "staple-twice", "staple-other-cert") or (psk is not None and s in ("resume-cert", "early-unoffered")):
            return

        master = schedule.extract(schedule.derive(hs, b"derived", b""), bytes(schedule.size))
        c_ap = schedule.derive(master, b"c ap traffic", transcript)
        s_ap = schedule.derive(master, b"s ap traffic", transcript)
        # The client's flight: its ChangeCipherSpec, then under c_hs.
        expected_client = transcript
        early_data = b""
        if psk is not None and s == "early":
            # The early data, under the client's early traffic keys over the
            # ClientHello, to EndOfEarlyData, which joins the transcript.
            early_reader = Cipher(schedule, schedule.derive(schedule.extract(bytes(schedule.size), psk), b"c e traffic", ch))
            while True:
                header, body = self.record()
                if header[0] == 20:
                    continue
                type_, data = early_reader.open(header, body)
                if type_ == 23:
                    early_data += data
                    continue
                assert type_ == 22 and data == message(5, b""), "no EndOfEarlyData after the early data"
                break
            expected_client += message(5, b"")
        # Early data refused: what does not open under the handshake keys
        # is passed over (section 4.2.10).
        skipping = psk is not None and 42 in exts and s != "early"
        answered = False
        verified = False
        # Alerts go under the server's application keys: its own Finished
        # switched them (section 7.3), and the client reads so.
        alert = lambda code: self.sock.sendall(Cipher(schedule, s_ap).seal(21, bytes([2, code])))
        pending = b""

        # The client's next handshake message, from as many records as it
        # takes, none past the 2^14 bytes of content section 5.1 allows.
        def next_message():
            nonlocal pending
            while len(pending) < 4 or len(pending) < 4 + int.from_bytes(pending[1:4], "big"):
                header, body = self.record()
                if header[0] == 20:
                    continue
                try:
                    type_, data = reader.open(header, body)
                except Exception:
                    if skipping:
                        continue
                    raise
                assert type_ == 22, f"a record of type {type_} in the client's flight"
                assert len(data) <= 16384, f"a record of {len(data)} bytes of content, past 2^14"
                pending += data
            size = 4 + int.from_bytes(pending[1:4], "big")
            out, pending = pending[:size], pending[size:]
            return out

        while True:
            content = next_message()
            if content[0] == 11 and s == "certreq-ed25519":
                # The identity's chain, its one certificate with no
                # extensions, under the request's empty context.
                own = der(self.pki.client)
                assert content == message(11, b"\x00" + (len(own) + 5).to_bytes(3, "big") + len(own).to_bytes(3, "big") + own + b"\x00\x00"), \
                    "the client's Certificate is not its identity's"
                expected_client += content
                answered = True
                continue
            if content[0] == 11:
                assert s == "certreq" and content[4:] == b"\x00\x00\x00\x00", "unexpected client Certificate"
                expected_client += content
                answered = True
                continue
            if content[0] == 15:
                assert s == "certreq-ed25519" and answered and not verified, "unexpected client CertificateVerify"
                scheme, size = struct.unpack(">HH", content[4:8])
                assert scheme == 0x0807 and size == len(content) - 8, "a client CertificateVerify not under ed25519"
                signed = b" " * 64 + b"TLS 1.3, client CertificateVerify\x00" + schedule.digest(expected_client)
                try:
                    self.pki.client_key.public_key().verify(content[8:], signed)
                except Exception:
                    alert(51)
                    return
                expected_client += content
                verified = True
                continue
            assert content[0] == 20
            # A CertificateRequest must be answered by a Certificate, if an
            # empty one (RFC 8446 section 4.4.2): certificate_required; a
            # certificate sent must be followed by its CertificateVerify.
            if s in ("certreq", "certreq-ed25519") and not answered:
                alert(116)
                return
            if s == "certreq-ed25519" and not verified:
                alert(10)
                return
            if content[4:] != schedule.finished(c_hs, expected_client):
                alert(51)
                return
            break
        writer = Cipher(schedule, s_ap)
        reader = Cipher(schedule, c_ap)
        if s == "ticket":
            self.sock.sendall(writer.seal(22, message(4, struct.pack(">IIB", 3600, 1, 4) + b"tick" + b"\x00\x04abcd\x00\x00")))
        if s == "ticket-bad":
            self.sock.sendall(writer.seal(22, message(4, struct.pack(">IIB", 3600, 1, 4) + b"tick" + b"\x00\x04ab")))
        if s in ("ticket-wide", "ticket-twice"):
            # As many extensions as a handshake message holds, none of them
            # early_data: each is passed over (section 4.6.1), and one that
            # comes twice is refused however far apart the two are.
            types = list(range(1000, 1000 + 16370))
            if s == "ticket-twice":
                types[-1] = types[0]
            extensions = b"".join(struct.pack(">HH", t, 0) for t in types)
            nst = message(4, struct.pack(">IIB", 3600, 1, 4) + b"tick" + b"\x00\x04abcd" + struct.pack(">H", len(extensions)) + extensions)
            self.sock.sendall(b"".join(writer.seal(22, nst[k:k + 16384]) for k in range(0, len(nst), 16384)))
        if early_data:
            self.sock.sendall(writer.seal(23, b"early:" + early_data))
        if (s.startswith(("resume", "early")) and psk is None) or s in ("ticket-many", "ticket-huge"):
            # Real tickets: each PSK from the resumption master secret, over
            # the handshake to the client's Finished, and its nonce.
            res_master = schedule.derive(master, b"res master", expected_client + content)
            out = b""
            for i in range(20 if s == "ticket-many" else 1):
                nonce = struct.pack(">Q", i)
                ticket = os.urandom(16385 if s == "ticket-huge" else 32)
                age_add = int.from_bytes(os.urandom(4), "big")
                TICKETS[ticket] = (schedule.expand_label(res_master, b"resumption", nonce, schedule.size), suite, age_add, time.monotonic())
                allows = {"early-small": 4, "early-unoffered": 0}.get(s, 1024 if s.startswith("early") else 0)
                extensions = ext(42, struct.pack(">I", allows)) if allows else b""
                nst = message(4, struct.pack(">IIB", 3600, age_add, len(nonce)) + nonce + struct.pack(">H", len(ticket)) + ticket +
                              struct.pack(">H", len(extensions)) + extensions)
                for k in range(0, len(nst), 16384):
                    out += writer.seal(22, nst[k:k + 16384])
            self.sock.sendall(out)
        header, body = self.record()
        type_, data = reader.open(header, body)
        assert type_ == 23
        if s == "keyupdate-bad":
            self.sock.sendall(writer.seal(22, message(24, b"\x02")))
            return
        def next_key(secret):
            return schedule.expand_label(secret, b"traffic upd", b"", schedule.size)

        if s == "keyupdate":
            # Asked once the client has written: the server's keys move at
            # once and the echo goes under them. The client's KeyUpdate is
            # owed before its next application data (section 4.6.3), so it
            # comes with the client's second write, not its reads.
            self.sock.sendall(writer.seal(22, message(24, b"\x01")))
            s_ap = next_key(s_ap)
            writer = Cipher(schedule, s_ap)
            self.sock.sendall(writer.seal(23, b"echo:" + data))
            header, body = self.record()
            type_, content = reader.open(header, body)
            assert type_ == 22 and content == message(24, b"\x00"), "no KeyUpdate before the client's next data"
            c_ap = next_key(c_ap)
            reader = Cipher(schedule, c_ap)
            header, body = self.record()
            type_, data = reader.open(header, body)
            assert type_ == 23, "the client's second write is not application data"
            self.sock.sendall(writer.seal(23, b"echo:" + data))
            self.sock.sendall(writer.seal(21, b"\x01\x00"))
            return
        if s == "user-canceled":
            self.sock.sendall(writer.seal(21, b"\x01\x5a"))
        if s in ("idle-most", "idle-over"):
            # Records that bring a read nothing, one after another: 32 are
            # passed over and the 33rd is refused.
            self.sock.sendall(b"".join(writer.seal(23, b"") for _ in range(32 if s == "idle-most" else 33)))
        if s == "idle-again":
            # Data starts the count again.
            idle = b"".join(writer.seal(23, b"") for _ in range(20))
            self.sock.sendall(idle + writer.seal(23, b"echo:") + b"".join(writer.seal(23, b"") for _ in range(20)) +
                              writer.seal(23, data) + writer.seal(21, b"\x01\x00"))
            return
        if s == "idle-kinds":
            # The same 33 over the kinds there are; each KeyUpdate moves
            # this side's keys.
            for _ in range(11):
                self.sock.sendall(writer.seal(23, b"") + writer.seal(21, b"\x01\x5a") + writer.seal(22, message(24, b"\x00")))
                s_ap = next_key(s_ap)
                writer = Cipher(schedule, s_ap)
        if s == "empty-handshake":
            self.sock.sendall(writer.seal(22, b""))
        if s == "slow-echo":
            # Past the client's read timeout: its first read times out, and
            # the same connection reads the echo after.
            time.sleep(1.5)
        if s == "client-rekey":
            # Everything the client writes, its KeyUpdates taken as they
            # come - two at its key limit of two records, then one asking
            # for this side's, which is answered - and counted in the echo.
            updates = asked = 0
            while True:
                header, body = self.record()
                type_, content = reader.open(header, body)
                if type_ == 22:
                    assert content[0] == 24 and len(content) == 5, "a handshake message that is not a KeyUpdate"
                    c_ap = next_key(c_ap)
                    reader = Cipher(schedule, c_ap)
                    if content[4] == 1:
                        asked += 1
                        self.sock.sendall(writer.seal(22, message(24, b"\x00")))
                        s_ap = next_key(s_ap)
                        writer = Cipher(schedule, s_ap)
                        break
                    updates += 1
                    continue
                assert type_ == 23
                data += content
            data += f" keyupdates={updates} asked={asked}".encode()
        if s in ("padded-max", "padded-over"):
            echo = b"echo:" + data
            pad = 16384 + 1 - len(echo) - 1 + (1 if s == "padded-over" else 0)
            self.sock.sendall(writer.seal(23, echo, pad=pad))
            self.sock.sendall(writer.seal(21, b"\x01\x00"))
            return
        if s in ("split-by-data", "split-by-close"):
            # Section 5.1: no record of another type between a handshake
            # message's pieces.
            ticket = message(4, struct.pack(">IIB", 3600, 1, 4) + b"tick" + b"\x00\x04abcd\x00\x00")
            self.sock.sendall(writer.seal(22, ticket[:6]))
            if s == "split-by-close":
                self.sock.sendall(writer.seal(21, b"\x01\x00"))
                return
            self.sock.sendall(writer.seal(23, b"echo:" + data))
            self.sock.sendall(writer.seal(22, ticket[6:]))
            self.sock.sendall(writer.seal(21, b"\x01\x00"))
            return
        if s == "big":
            payload = b"echo:" + data + bytes(i % 251 for i in range(40000 - 5 - len(data)))
            for k in range(0, len(payload), 16384):
                self.sock.sendall(writer.seal(23, payload[k:k + 16384]))
        else:
            self.sock.sendall(writer.seal(23, b"echo:" + data))
        self.sock.sendall(writer.seal(21, b"\x01\x00"))

    def refused_late(self, schedule, hs, transcript, flight, reader, token):
        """untrusted-late: the flight, then three full records of 0.5-RTT
        data (RFC 8446 section 2) under this side's application keys, in one
        write - more than a read of the client's takes, so some of it is
        still unread when the client refuses the certificate - and 300 ms
        later a fourth, after a client that closes at once has closed. What
        this side reads after it goes to WORKDIR/refusals/<token>: the
        client's alert, then the end of the stream; or a reset, before the
        alert or after it. Linux and darwin reset a socket closed with bytes
        unread; Windows closes it in order, and resets it only when bytes
        come after the close, which the fourth record does: without it a
        client that closed at once had the alert and the end of the stream
        read in each of 20 runs on Windows (CI job 122639709895). The end
        comes with the alert from a client that shuts its sending half after
        it, and from one that does not only when its linger gives up, a
        second after it began: past half a second, how long is named."""
        assert token and token.isalnum(), f"a token of {token!r}"
        master = schedule.extract(schedule.derive(hs, b"derived", b""), bytes(schedule.size))
        data = Cipher(schedule, schedule.derive(master, b"s ap traffic", transcript))
        self.sock.sendall(flight + b"".join(data.seal(23, bytes(16384)) for _ in range(3)))
        time.sleep(0.3)
        # A send to a reset connection is refused, and the refusal is the
        # reset's one report: the reads after it end as if closed in order.
        refused = ""
        try:
            self.sock.sendall(data.seal(23, bytes(16384)))
        except OSError as e:
            refused = f", the fourth record refused: {type(e).__name__}"
        said = "no alert"
        try:
            header, body = self.record()
            while header[0] == 20:
                header, body = self.record()
            type_, content = reader.open(header, body) if header[0] == 23 else (header[0], body)
            said = f"alert {content[1]}" if type_ == 21 and len(content) == 2 else f"a record of type {type_}"
            alerted = time.monotonic()
            if self.buf or self.sock.recv(65536):
                said += ", then more"
            else:
                after = round((time.monotonic() - alerted) * 1000)
                said += ", then the end of the stream" + (f", {after} ms after it" if after >= 500 else "")
        except EOFError:
            said += ", then the end of the stream"
        except OSError as e:
            said += f", then {type(e).__name__}"
        path = os.path.join(REFUSALS, token)
        with open(path + ".part", "w") as f:
            f.write(said + refused)
        os.replace(path + ".part", path)

    def held_refusal(self, schedule, hs, transcript, flight):
        """untrusted-hold: the flight, then a record of 0.5-RTT data every
        50 ms for 5 s, nothing read and nothing closed until then - a peer
        that would keep a refusing client lingering for as long as it
        likes."""
        master = schedule.extract(schedule.derive(hs, b"derived", b""), bytes(schedule.size))
        data = Cipher(schedule, schedule.derive(master, b"s ap traffic", transcript))
        self.sock.sendall(flight)
        until = time.monotonic() + 5
        try:
            while time.monotonic() < until:
                time.sleep(0.05)
                self.sock.sendall(data.seal(23, b"hold"))
        except OSError:
            pass

    def judge_psk(self, ch, exts):
        """A resumption's ClientHello, judged: its pre_shared_key last and
        offering one ticket this server issued, psk_dhe_ke its one mode, the
        ticket's age as the client gives it within a second of the time
        since it went, and its binder over the ClientHello to the binders.
        The PSK, or the alert a failure sends."""
        data = exts[41]
        if not ch.endswith(ext(41, data)) or exts.get(45) != b"\x01\x01":
            return 47
        size = int.from_bytes(data[:2], "big")
        identities, binders = data[2:2 + size], data[2 + size:]
        length = int.from_bytes(identities[:2], "big")
        ticket, obfuscated = identities[2:2 + length], int.from_bytes(identities[2 + length:6 + length], "big")
        if len(identities) != 6 + length or ticket not in TICKETS:
            return 47
        secret, suite, age_add, when = TICKETS[ticket]
        age = (obfuscated - age_add) % (1 << 32)
        elapsed = (time.monotonic() - when) * 1000
        if not elapsed - 1000 <= age <= elapsed + 1000:
            return 47
        schedule = Schedule(suite)
        binder_key = schedule.derive(schedule.extract(bytes(schedule.size), secret), b"res binder", b"")
        if binders != struct.pack(">HB", 1 + schedule.size, schedule.size) + schedule.finished(binder_key, ch[:len(ch) - len(binders)]):
            return 51
        return secret


def main():
    global REFUSALS
    work = sys.argv[1]
    REFUSALS = os.path.join(work, "refusals")
    os.makedirs(REFUSALS, exist_ok=True)
    pki = Pki()
    with open(os.path.join(work, "roots.pem"), "wb") as f:
        f.write(pki.root.public_bytes(serialization.Encoding.PEM))
    with open(os.path.join(work, "client.pem"), "wb") as f:
        f.write(pki.client.public_bytes(serialization.Encoding.PEM))
    with open(os.path.join(work, "client.key"), "wb") as f:
        f.write(pki.client_key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                             serialization.NoEncryption()))
    server = socket.socket()
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind(("127.0.0.1", 0))
    server.listen(16)
    if mlkem:
        with open(os.path.join(work, "mlkem"), "w") as f:
            f.write("cryptography has ML-KEM-768\n")
    if mldsa:
        with open(os.path.join(work, "mldsa"), "w") as f:
            f.write("cryptography has ML-DSA-65\n")
    with open(os.path.join(work, "port"), "w") as f:
        f.write(str(server.getsockname()[1]))
    # A thread a connection: the std/tls gate runs its broken copies side
    # by side, and those against this server would otherwise wait on each
    # other's slow scenarios, past their own clients' deadlines. A
    # connection shares nothing with another but TICKETS, whose keys are
    # random.
    while True:
        sock, _ = server.accept()
        threading.Thread(target=serve_one, args=(sock, pki), daemon=True).start()


# The close. What the client still sends once a scenario is done is read
# and dropped first, until the client closes, for at most LINGER_BYTES and
# LINGER_SECONDS in all, as std/tls's own server lingers after an alert:
# the second write of early-refused and early-small, whose echo is of the
# first alone, and the alert a client answers a refusal with. A close with
# it unread is a reset, which can take from the client what it has not
# yet read: when the second write landed after the read that took the
# first, early-small read "echo:hello" and then "the connection was reset
# by the peer" where the close_notify belonged (Windows, CI job
# 118946639209). This side's half ends first, a FIN after the
# close_notify, so the client reads the end of the stream while the rest
# is drained. shutdown(SHUT_RDWR) ended the reading half too, which on
# Windows alone resets a connection with data waiting or still to come.
LINGER_BYTES = 65536
LINGER_SECONDS = 1.0


def close_gracefully(sock):
    try:
        sock.shutdown(socket.SHUT_WR)
        deadline = time.monotonic() + LINGER_SECONDS
        left = LINGER_BYTES
        while left > 0:
            wait = deadline - time.monotonic()
            if wait <= 0:
                break
            sock.settimeout(wait)
            got = sock.recv(min(left, 16384))
            if not got:
                break
            left -= len(got)
    except OSError:
        pass
    sock.close()


def serve_one(sock, pki):
    sock.settimeout(10)
    try:
        Conn(sock, pki).serve()
    except Exception as e:
        print(f"server: {type(e).__name__}: {e}", file=sys.stderr)
    finally:
        close_gracefully(sock)


if __name__ == "__main__":
    main()
