#!/usr/bin/env python3
"""Cross-connect iyi and OpenSSL QUIC TLS over local pipes."""

import argparse
import os
from pathlib import Path
import selectors
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
FIXTURES = ROOT / "bench" / "fixtures"
CLIENT_PARAMS = bytes.fromhex("0f0411223344")
SERVER_PARAMS = bytes.fromhex("0004556677880f0499aabbcc")
HELLO_RETRY_RANDOM = bytes.fromhex("cf21ad74e59a6111be1d8c021e65b891c2a211167abb8c5e079e09e2c8a8339c")
ALLOWED_TYPES = {0: {1, 2}, 2: {8, 11, 13, 15, 20}, 3: {4}}
MAX_MESSAGE = 1 << 20


class HarnessError(Exception):
    pass


def command(args, *, env=None):
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
    if result.returncode:
        raise HarnessError(f"command failed: {args[0]}\n{result.stderr.decode(errors='replace')[-4000:]}")


def build(work, iyi, cc, prefix):
    env = os.environ.copy()
    env["IYI_PATH"] = os.pathsep.join([str(ROOT / "src"), str(ROOT / "samples" / "iyi")])
    env["CRYSTAL_CACHE_DIR"] = str(work / "crystal-cache")
    env["LIBRARY_PATH"] = os.pathsep.join(filter(None, ["/opt/homebrew/opt/bdw-gc/lib", env.get("LIBRARY_PATH")]))
    iyi_bin = work / "iyi-peer"
    ssl_bin = work / "openssl-peer"
    command([str(iyi), "build", "-o", str(iyi_bin), str(FIXTURES / "quic_tls_interop.iyi")], env=env)
    command([cc, "-std=c11", "-D_DARWIN_C_SOURCE", "-Wall", "-Wextra", "-Werror",
             f"-I{prefix / 'include'}", str(FIXTURES / "quic_tls_openssl.c"),
             f"-L{prefix / 'lib'}", f"-Wl,-rpath,{prefix / 'lib'}",
             "-lssl", "-lcrypto", "-o", str(ssl_bin)])
    return iyi_bin, ssl_bin


def make_certificates(work, openssl):
    (work / "ca.cnf").write_text(
        "[req]\ndistinguished_name=dn\nprompt=no\n[dn]\nCN=QUIC Test Root\n"
        "[ca]\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign\n")
    (work / "leaf.cnf").write_text("[req]\ndistinguished_name=dn\nprompt=no\n[dn]\nCN=localhost\n")
    (work / "leaf.ext").write_text(
        "subjectAltName=DNS:localhost\nbasicConstraints=critical,CA:FALSE\n"
        "keyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth,clientAuth\n")
    for name in ("ca", "wrong"):
        command([str(openssl), "req", "-x509", "-config", str(work / "ca.cnf"),
                 "-extensions", "ca", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
                 "-nodes", "-keyout", str(work / f"{name}.key"), "-out", str(work / f"{name}.pem"),
                 "-days", "1"])
    command([str(openssl), "req", "-new", "-config", str(work / "leaf.cnf"), "-newkey", "ec",
             "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes", "-keyout", str(work / "leaf.key"),
             "-out", str(work / "leaf.csr")])
    command([str(openssl), "x509", "-req", "-in", str(work / "leaf.csr"), "-CA", str(work / "ca.pem"),
             "-CAkey", str(work / "ca.key"), "-set_serial", "1", "-out", str(work / "leaf.pem"),
             "-days", "1", "-extfile", str(work / "leaf.ext")])


def mutate_client_hello(message, fault):
    """Remove or change a ClientHello extension while keeping its framing valid."""
    if message[0] != 1:
        raise HarnessError("expected ClientHello for mutation")
    if fault == "malformed":
        return bytes([255]) + message[1:]
    body = message[4:]
    pos = 34
    if len(body) <= pos:
        raise HarnessError("short ClientHello")
    pos += 1 + body[pos]
    if pos + 2 > len(body):
        raise HarnessError("short ClientHello cipher list")
    pos += 2 + int.from_bytes(body[pos:pos + 2], "big")
    if pos >= len(body):
        raise HarnessError("short ClientHello compression list")
    pos += 1 + body[pos]
    if pos + 2 > len(body):
        raise HarnessError("short ClientHello extensions")
    end = pos + 2 + int.from_bytes(body[pos:pos + 2], "big")
    if end != len(body):
        raise HarnessError("invalid ClientHello extension length")
    target = 16 if fault == "missing-alpn" else 57
    ext = bytearray()
    cursor = pos + 2
    count = 0
    while cursor < end:
        if cursor + 4 > end:
            raise HarnessError("short ClientHello extension header")
        typ = int.from_bytes(body[cursor:cursor + 2], "big")
        size = int.from_bytes(body[cursor + 2:cursor + 4], "big")
        next_cursor = cursor + 4 + size
        if next_cursor > end:
            raise HarnessError("short ClientHello extension")
        item = bytearray(body[cursor:next_cursor])
        if typ == target:
            count += 1
            if fault == "bad-params":
                if size == 0:
                    raise HarnessError("empty parameter extension")
                item[-1] ^= 1
                ext.extend(item)
        else:
            ext.extend(item)
        cursor = next_cursor
    if count != 1:
        raise HarnessError("target ClientHello extension absent or duplicated")
    changed = body[:pos] + len(ext).to_bytes(2, "big") + ext
    return bytes([1]) + len(changed).to_bytes(3, "big") + changed


def mutate_encrypted_extensions(message, fault):
    body = message[4:]
    if message[0] != 8 or len(body) < 2 or int.from_bytes(body[:2], "big") != len(body) - 2:
        raise HarnessError("invalid EncryptedExtensions")
    target = 16 if fault.endswith("alpn") else 57
    extensions = bytearray()
    pos = 2
    count = 0
    while pos < len(body):
        if pos + 4 > len(body):
            raise HarnessError("short EncryptedExtensions header")
        typ = int.from_bytes(body[pos:pos + 2], "big")
        size = int.from_bytes(body[pos + 2:pos + 4], "big")
        end = pos + 4 + size
        if end > len(body):
            raise HarnessError("short EncryptedExtensions body")
        item = bytearray(body[pos:end])
        if typ == target:
            count += 1
            if fault == "bad-server-params":
                if size == 0:
                    raise HarnessError("empty server transport parameters")
                item[-1] ^= 1
                extensions.extend(item)
            elif fault == "wrong-server-alpn":
                if bytes(item[4:]) != b"\x00\x03\x02h3":
                    raise HarnessError("unexpected server ALPN")
                item[-1] = ord("2")
                extensions.extend(item)
        else:
            extensions.extend(item)
        pos = end
    if count != 1:
        raise HarnessError("target server extension absent or duplicated")
    changed = len(extensions).to_bytes(2, "big") + extensions
    return bytes([8]) + len(changed).to_bytes(3, "big") + changed


def run_pair(iyi_bin, ssl_bin, work, iyi_role, group, fault=None):
    roles = {"iyi": iyi_role, "openssl": "server" if iyi_role == "client" else "client"}
    processes = {}
    streams = selectors.DefaultSelector()
    buffers = {"iyi": b"", "openssl": b""}
    fragments = {}
    queues = {"iyi": {}, "openssl": {}}
    waiting = {}
    secrets = {"iyi": {}, "openssl": {}}
    params = {}
    done = set()
    mutated = False
    client_finished_delivered = False
    client_hellos = 0
    hello_retries = 0
    version_seen = False
    failure = None

    def opposite(name):
        return "openssl" if name == "iyi" else "iyi"

    def deliver(name):
        nonlocal client_finished_delivered
        if name not in waiting:
            return
        level = waiting[name]
        items = queues[name].get(level, [])
        if not items:
            return
        message = items.pop(0)
        if (roles[name] == "server" and level == 2 and len(message) >= 4 and message[0] == 20
                and int.from_bytes(message[1:4], "big") == len(message) - 4):
            client_finished_delivered = True
        try:
            processes[name].stdin.write(f"DATA {level} {message.hex()}\n".encode())
        except (BrokenPipeError, OSError) as exc:
            raise HarnessError(f"{name} closed CRYPTO input: {exc}") from exc
        del waiting[name]

    def handle(name, line):
        nonlocal mutated, version_seen, failure, client_hellos, hello_retries
        words = line.split()
        if not words:
            raise HarnessError(f"{name} emitted an empty event")
        event = words[0]
        if event == "VERSION":
            if name != "openssl" or version_seen or not line.startswith("VERSION OpenSSL 4.1."):
                raise HarnessError("wrong OpenSSL runtime")
            version_seen = True
        elif event == "DATA":
            if len(words) != 3:
                raise HarnessError(f"{name} emitted malformed CRYPTO")
            try:
                level = int(words[1])
                data = bytes.fromhex(words[2])
            except ValueError as exc:
                raise HarnessError(f"{name} emitted malformed CRYPTO") from exc
            if not data or level not in ALLOWED_TYPES:
                raise HarnessError(f"{name} sent data at invalid encryption level")
            key = (name, level)
            buf = fragments.get(key, b"") + data
            while len(buf) >= 4:
                size = int.from_bytes(buf[1:4], "big")
                if size > MAX_MESSAGE:
                    raise HarnessError("oversized TLS handshake message")
                if len(buf) < size + 4:
                    break
                message, buf = buf[:size + 4], buf[size + 4:]
                if message[0] not in ALLOWED_TYPES[level]:
                    raise HarnessError(f"{name} sent handshake type {message[0]} at level {level}")
                if roles[name] == "client" and message[0] == 1:
                    client_hellos += 1
                if roles[name] == "server" and message[0] == 2 and message[6:38] == HELLO_RETRY_RANDOM:
                    hello_retries += 1
                if roles[name] == "client" and message[0] == 1 and fault in (
                        "missing-params", "bad-params", "missing-alpn", "malformed") and not mutated:
                    message = mutate_client_hello(message, fault)
                    mutated = True
                elif roles[name] == "server" and message[0] == 8 and fault in (
                        "missing-server-params", "bad-server-params", "missing-server-alpn", "wrong-server-alpn") and not mutated:
                    message = mutate_encrypted_extensions(message, fault)
                    mutated = True
                dest = opposite(name)
                if fault == "fragment" and dest == "iyi" and message[0] != 20 and len(message) > 4:
                    queues[dest].setdefault(level, []).extend((message[:1], message[1:4], message[4:]))
                    mutated = True
                else:
                    queues[dest].setdefault(level, []).append(message)
                deliver(dest)
            fragments[key] = buf
        elif event == "WAIT":
            if len(words) != 2 or name in waiting:
                raise HarnessError(f"{name} emitted an invalid receive request")
            try:
                level = int(words[1])
            except ValueError as exc:
                raise HarnessError(f"{name} requested an invalid level") from exc
            if level not in ALLOWED_TYPES:
                raise HarnessError(f"{name} requested an invalid level")
            waiting[name] = level
            deliver(name)
        elif event == "PARAM":
            if len(words) != 2 or name in params:
                raise HarnessError(f"{name} emitted duplicate or invalid parameters")
            try:
                params[name] = bytes.fromhex(words[1])
            except ValueError as exc:
                raise HarnessError(f"{name} emitted invalid parameters") from exc
        elif event == "SECRET":
            if len(words) != 5:
                raise HarnessError(f"{name} emitted an invalid secret digest")
            try:
                level, direction, suite, digest = int(words[1]), words[2], int(words[3]), words[4]
                digest_bytes = bytes.fromhex(digest)
            except ValueError as exc:
                raise HarnessError(f"{name} emitted an invalid secret digest") from exc
            key = (level, direction)
            if level not in (2, 3) or direction not in ("r", "w") or len(digest_bytes) != 32 or key in secrets[name]:
                raise HarnessError(f"{name} emitted duplicate or invalid secret metadata")
            if roles[name] == "server" and key == (3, "r") and not client_finished_delivered:
                raise HarnessError("server exported 1-RTT read secret before client Finished")
            if fault == "bad-secret" and name == "iyi" and key == (2, "r"):
                digest_bytes = bytes([digest_bytes[0] ^ 1]) + digest_bytes[1:]
                mutated = True
            secrets[name][key] = (suite, digest_bytes)
        elif event == "OK":
            if len(words) != 4 or words[1] != "h3" or not words[2].isdigit() or int(words[2]) < 1 or words[3] != group:
                raise HarnessError(f"{name} reported invalid handshake results")
            done.add(name)
        elif event == "ALERT":
            if len(words) != 2 or not words[1].isdigit():
                raise HarnessError(f"{name} emitted invalid alert metadata")
        elif event == "ERR":
            failure = (name, " ".join(words[1:]))
        else:
            raise HarnessError(f"{name} emitted an unknown event {event!r}")

    try:
        for name, binary in (("iyi", iyi_bin), ("openssl", ssl_bin)):
            role = roles[name]
            wrong_root = (fault == "wrong-ca" and role == "client") or (fault == "wrong-client-ca" and role == "server")
            roots = work / ("wrong.pem" if wrong_root else "ca.pem")
            alpn = "h2" if fault == "wrong-alpn" and role == "client" else "h3"
            processes[name] = subprocess.Popen(
                [str(binary), role, str(work / "leaf.pem"), str(work / "leaf.key"), str(roots), alpn, group],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=0)
            streams.register(processes[name].stdout, selectors.EVENT_READ, name)
        deadline = time.monotonic() + 30
        while len(done) < 2 and failure is None:
            left = deadline - time.monotonic()
            if left <= 0:
                raise HarnessError("handshake timed out")
            ready = streams.select(left)
            if not ready:
                raise HarnessError("handshake timed out")
            for key, _ in ready:
                name = key.data
                chunk = os.read(key.fileobj.fileno(), 65536)
                if not chunk:
                    streams.unregister(key.fileobj)
                    if name in done:
                        continue
                    code = processes[name].wait(timeout=2)
                    detail = processes[name].stderr.read().decode(errors="replace")[-1000:]
                    raise HarnessError(f"{name} exited {code} without a result: {detail}")
                buffers[name] += chunk
                if len(buffers[name]) > MAX_MESSAGE * 2 + 1024:
                    raise HarnessError(f"{name} emitted an oversized event")
                while b"\n" in buffers[name]:
                    raw, buffers[name] = buffers[name].split(b"\n", 1)
                    try:
                        line = raw.decode("ascii")
                    except UnicodeDecodeError as exc:
                        raise HarnessError(f"{name} emitted a non-ASCII event") from exc
                    handle(name, line)
                    if failure is not None:
                        break
                if failure is not None:
                    break
        if failure is not None:
            name, _ = failure
            if processes[name].wait(timeout=2) == 0:
                raise HarnessError(f"{name} reported an error but exited successfully")
            return ("rejected", failure, mutated)
        for name, proc in processes.items():
            code = proc.wait(timeout=2)
            if code != 0:
                detail = proc.stderr.read().decode(errors="replace")[-1000:]
                raise HarnessError(f"{name} reported success but exited {code}: {detail}")
        if not version_seen:
            raise HarnessError("OpenSSL runtime version was not reported")
        if any(fragments.values()):
            raise HarnessError("incomplete handshake message")
        if group == "secp384r1" and (hello_retries != 1 or client_hellos != 2):
            raise HarnessError("P-384 handshake did not send one HelloRetryRequest and two ClientHellos")
        for name in roles:
            expected_params = CLIENT_PARAMS if roles[name] == "server" else SERVER_PARAMS
            if params.get(name) != expected_params:
                raise HarnessError(f"{name} received incorrect transport parameters")
            expected_keys = {(2, "r"), (2, "w"), (3, "r"), (3, "w")}
            if set(secrets[name]) != expected_keys:
                raise HarnessError(f"{name} did not export all four traffic secrets")
        for level in (2, 3):
            for direction, other in (("r", "w"), ("w", "r")):
                if secrets["iyi"][(level, direction)] != secrets["openssl"][(level, other)]:
                    return ("secret-mismatch", None, mutated)
        if fault in ("missing-params", "bad-params", "missing-alpn", "malformed") and not mutated:
            raise HarnessError("negative control did not reach its mutation")
        return ("ok", None, mutated)
    finally:
        streams.close()
        for proc in processes.values():
            if proc.poll() is None:
                proc.terminate()
        for proc in processes.values():
            try:
                proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
            for pipe in (proc.stdin, proc.stdout, proc.stderr):
                if pipe is not None:
                    pipe.close()


def expect_pair(iyi_bin, ssl_bin, work, role, group, fault, expected):
    result, detail, mutated = run_pair(iyi_bin, ssl_bin, work, role, group, fault)
    if result != expected:
        raise HarnessError(f"iyi {role}, {group}, {fault or 'normal'}: expected {expected}, got {result} {detail}")
    if fault in ("missing-params", "bad-params", "missing-alpn", "malformed", "bad-secret",
                 "missing-server-params", "bad-server-params", "missing-server-alpn", "wrong-server-alpn") and not mutated:
        raise HarnessError(f"iyi {role}, {fault}: mutation was not applied")
    if fault == "fragment" and not mutated:
        raise HarnessError(f"iyi {role}, {group}: no handshake message was fragmented")
    if result == "rejected" and detail[0] == "iyi":
        codes = {
            "missing-params": 0x16D, "missing-server-params": 0x16D,
            "bad-params": 0x08, "bad-server-params": 0x08,
            "missing-alpn": 0x178, "wrong-alpn": 0x178,
            "missing-server-alpn": 0x178, "wrong-server-alpn": 0x178,
        }
        if fault in codes and f"code={codes[fault]}" not in detail[1].split():
            raise HarnessError(f"iyi {role}, {fault}: wrong QUIC error code: {detail[1]}")
    if fault in ("wrong-ca", "wrong-client-ca"):
        name, reason = detail
        verifying_role = "client" if fault == "wrong-ca" else "server"
        verifier = "iyi" if role == verifying_role else "openssl"
        if name != verifier:
            raise HarnessError(f"iyi {role}, {fault}: expected {verifier} to reject, got {detail}")
        if verifier == "iyi" and "not trusted" not in reason:
            raise HarnessError(f"iyi {role}, {fault}: CA failed for another reason: {reason}")
        verify = next((word for word in reason.split() if word.startswith("verify=")), "")
        if verifier == "openssl" and verify in ("", "verify=0", "verify=-1"):
            raise HarnessError(f"iyi {role}: OpenSSL did not report a certificate verification error: {reason}")
    if fault in ("missing-params", "bad-params", "missing-alpn", "wrong-alpn", "malformed"):
        name, reason = detail
        server = "openssl" if role == "client" else "iyi"
        if name != server:
            raise HarnessError(f"iyi {role}, {fault}: expected the server to reject, got {detail}")
        if fault in ("missing-params", "bad-params", "missing-alpn") and server == "openssl":
            if f"reason={fault}" not in reason:
                raise HarnessError(f"iyi {role}, {fault}: unexpected OpenSSL rejection: {reason}")
        if fault == "missing-params" and server == "iyi" and "no QUIC transport parameters" not in reason:
            raise HarnessError(f"iyi {role}: unexpected transport-parameter rejection: {reason}")
        if fault == "bad-params" and server == "iyi" and "incorrect peer transport parameters" not in reason:
            raise HarnessError(f"iyi {role}: unexpected transport-parameter rejection: {reason}")
        if fault == "missing-alpn" and server == "iyi" and "ALPN" not in reason:
            raise HarnessError(f"iyi {role}: unexpected ALPN rejection: {reason}")
    if fault in ("missing-server-params", "bad-server-params", "missing-server-alpn", "wrong-server-alpn"):
        name, reason = detail
        client = "iyi" if role == "client" else "openssl"
        if name != client:
            raise HarnessError(f"iyi {role}, {fault}: expected the client to reject, got {detail}")
        if client == "iyi":
            needle = {"missing-server-params": "no QUIC transport parameters",
                      "bad-server-params": "incorrect peer transport parameters",
                      "missing-server-alpn": "ALPN",
                      "wrong-server-alpn": "ALPN"}[fault]
            if needle not in reason:
                raise HarnessError(f"iyi {role}, {fault}: unexpected rejection: {reason}")
        else:
            needle = {"missing-server-params": "reason=missing-params",
                      "bad-server-params": "reason=bad-params",
                      "missing-server-alpn": "reason=missing-alpn",
                      "wrong-server-alpn": "openssl_reason=bad extension"}[fault]
            if needle not in reason:
                raise HarnessError(f"iyi {role}, {fault}: unexpected OpenSSL rejection: {reason}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--iyi", type=Path, default=ROOT / ".build" / "iyi")
    parser.add_argument("--openssl-prefix", type=Path, default=Path("/opt/homebrew/opt/openssl@4"))
    parser.add_argument("--cc", default="cc")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="iyi-quic-tls-") as temp:
        work = Path(temp)
        make_certificates(work, args.openssl_prefix / "bin" / "openssl")
        iyi_bin, ssl_bin = build(work, args.iyi, args.cc, args.openssl_prefix)
        for group in ("X25519", "X25519MLKEM768"):
            for role in ("client", "server"):
                expect_pair(iyi_bin, ssl_bin, work, role, group, None, "ok")
                expect_pair(iyi_bin, ssl_bin, work, role, group, "fragment", "ok")
                expect_pair(iyi_bin, ssl_bin, work, role, group, "wrong-ca", "rejected")
                expect_pair(iyi_bin, ssl_bin, work, role, group, "wrong-client-ca", "rejected")
                for fault in ("wrong-alpn", "missing-alpn", "missing-params", "bad-params", "malformed"):
                    expect_pair(iyi_bin, ssl_bin, work, role, group, fault, "rejected")
                for fault in ("missing-server-params", "bad-server-params", "missing-server-alpn", "wrong-server-alpn"):
                    expect_pair(iyi_bin, ssl_bin, work, role, group, fault, "rejected")
                expect_pair(iyi_bin, ssl_bin, work, role, group, "bad-secret", "secret-mismatch")
        for role in ("client", "server"):
            expect_pair(iyi_bin, ssl_bin, work, role, "secp384r1", None, "ok")
            expect_pair(iyi_bin, ssl_bin, work, role, "secp384r1", "fragment", "ok")
        print("OpenSSL QUIC TLS: both roles, fragmented CRYPTO, X25519/X25519MLKEM768 and P-384 HelloRetryRequest, mutual authentication, ALPN, transport parameters and traffic secrets passed; negative controls rejected")


if __name__ == "__main__":
    try:
        main()
    except (HarnessError, OSError, subprocess.SubprocessError) as exc:
        raise SystemExit(f"OpenSSL QUIC TLS interop failed: {exc}") from exc
