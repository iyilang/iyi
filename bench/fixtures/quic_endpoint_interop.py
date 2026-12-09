#!/usr/bin/env python3
"""Loopback QUIC interoperability and deterministic datagram loss."""

import argparse
import asyncio
import datetime
import hashlib
import ipaddress
import json
import tempfile
from pathlib import Path

import aioquic
from aioquic.asyncio import QuicConnectionProtocol, connect, serve
from aioquic.quic.configuration import QuicConfiguration
from aioquic.quic.events import ConnectionTerminated, HandshakeCompleted
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID

if not __debug__:
    raise RuntimeError("QUIC interoperability checks require Python assertions")

ALPN = "iyi-quic-test"
SCENARIO_TIMEOUT = 60


def varint(data, offset):
    if offset >= len(data):
        raise ValueError("missing QUIC variable integer")
    width = 1 << (data[offset] >> 6)
    if offset + width > len(data):
        raise ValueError("truncated QUIC variable integer")
    return int.from_bytes(data[offset : offset + width], "big") & ((1 << (8 * width - 2)) - 1), offset + width


def classify(data):
    """Return whether a datagram contains Handshake and short-header packets."""
    offset = 0
    handshake = False
    short = False
    try:
        while offset < len(data):
            first = data[offset]
            if first & 0x80 == 0:
                short = True
                break
            if len(data) - offset < 7:
                break
            version = int.from_bytes(data[offset + 1 : offset + 5], "big")
            cursor = offset + 5
            dcid_len = data[cursor]
            cursor += 1 + dcid_len
            if cursor >= len(data):
                break
            scid_len = data[cursor]
            cursor += 1 + scid_len
            if cursor > len(data) or version != 1:
                break
            kind = (first >> 4) & 3
            if kind == 3:  # Retry has no Length and occupies the rest.
                break
            if kind == 0:
                token_len, cursor = varint(data, cursor)
                cursor += token_len
            payload_len, cursor = varint(data, cursor)
            end = cursor + payload_len
            if end > len(data) or end <= offset:
                break
            if kind == 2:
                handshake = True
            offset = end
    except (IndexError, ValueError):
        pass
    return handshake, short


class Relay(asyncio.DatagramProtocol):
    def __init__(self, server, schedules):
        self.server = server
        self.schedules = set(schedules)
        self.client = None
        self.transport = None
        self.client_datagrams = 0
        self.first_client_size = None
        self.short = {"client": 0, "server": 0}
        self.drops = {"h1": 0, "h2": 0, "d1_client": 0, "d1_server": 0}
        self.d1_indices = {"client": [], "server": []}

    def connection_made(self, transport):
        self.transport = transport

    def datagram_received(self, data, addr):
        if addr == self.server:
            if self.client is None:
                return
            direction = "server"
            target = self.client
        else:
            if self.client is None:
                self.client = addr
            if addr != self.client:
                return
            direction = "client"
            target = self.server
            self.client_datagrams += 1
            if self.client_datagrams == 1:
                self.first_client_size = len(data)

        handshake, short = classify(data)
        if short:
            self.short[direction] += 1
        if direction == "client" and "H1" in self.schedules and self.client_datagrams == 1:
            self.drops["h1"] += 1
            return
        if direction == "server" and "H2" in self.schedules and handshake and self.drops["h2"] == 0:
            self.drops["h2"] += 1
            return
        drop_key = "d1_" + direction
        short_index = self.short[direction]
        if short and "D1" in self.schedules and short_index > 20 and (short_index - 20) % 13 == 0 and self.drops[drop_key] < 12:
            self.drops[drop_key] += 1
            self.d1_indices[direction].append(short_index)
            return
        self.transport.sendto(data, target)

    def report(self):
        return {"drops": self.drops, "short_datagrams": self.short}


async def open_relay(server, schedules):
    loop = asyncio.get_running_loop()
    transport, protocol = await loop.create_datagram_endpoint(
        lambda: Relay(server, schedules), local_addr=("127.0.0.1", 0)
    )
    return transport, protocol, transport.get_extra_info("sockname")


def write_certificates(directory):
    now = datetime.datetime.now(datetime.timezone.utc)
    root_key = ec.generate_private_key(ec.SECP256R1())
    root_name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "iyi QUIC test root")])
    root = (
        x509.CertificateBuilder()
        .subject_name(root_name)
        .issuer_name(root_name)
        .public_key(root_key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - datetime.timedelta(days=1))
        .not_valid_after(now + datetime.timedelta(days=2))
        .add_extension(x509.BasicConstraints(ca=True, path_length=None), critical=True)
        .add_extension(x509.KeyUsage(False, False, False, False, False, True, True, False, False), critical=True)
        .sign(root_key, hashes.SHA256())
    )
    leaf_key = ec.generate_private_key(ec.SECP256R1())
    leaf = (
        x509.CertificateBuilder()
        .subject_name(x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "localhost")]))
        .issuer_name(root_name)
        .public_key(leaf_key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - datetime.timedelta(days=1))
        .not_valid_after(now + datetime.timedelta(days=2))
        .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=True)
        .add_extension(x509.KeyUsage(True, False, False, False, False, False, False, False, False), critical=True)
        .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]), critical=False)
        .add_extension(x509.SubjectAlternativeName([x509.DNSName("localhost"), x509.IPAddress(ipaddress.ip_address("127.0.0.1"))]), critical=False)
        .sign(root_key, hashes.SHA256())
    )
    root_file = Path(directory) / "ca.pem"
    cert_file = Path(directory) / "leaf.pem"
    key_file = Path(directory) / "leaf.key"
    root_file.write_bytes(root.public_bytes(serialization.Encoding.PEM))
    cert_file.write_bytes(leaf.public_bytes(serialization.Encoding.PEM))
    key_file.write_bytes(leaf_key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
    return root_file, cert_file, key_file


class Observer:
    def __init__(self):
        self.handshakes = []
        self.terminations = []
        self.terminated = asyncio.Event()


class ObservedProtocol(QuicConnectionProtocol):
    def __init__(self, quic, *, observer, stream_handler=None):
        super().__init__(quic, stream_handler=stream_handler)
        self.observer = observer

    def quic_event_received(self, event):
        super().quic_event_received(event)
        if isinstance(event, HandshakeCompleted):
            self.observer.handshakes.append(event)
        elif isinstance(event, ConnectionTerminated):
            self.observer.terminations.append(event)
            self.observer.terminated.set()


def configs(root, cert, key):
    server = QuicConfiguration(is_client=False, alpn_protocols=[ALPN])
    server.load_cert_chain(cert, key)
    client = QuicConfiguration(is_client=True, alpn_protocols=[ALPN])
    client.load_verify_locations(cafile=str(root))
    return server, client


def classifier_selftest():
    def long_packet(kind):
        # A v1 header with eight-byte IDs and a 20-byte protected payload.
        head = bytes([0xC0 | (kind << 4)]) + b"\0\0\0\1" + b"\x08" + b"abcdefgh" + b"\x08" + b"ABCDEFGH"
        return head + (b"\0" if kind == 0 else b"") + bytes([20]) + bytes(20)

    assert classify(long_packet(0)) == (False, False)
    assert classify(long_packet(0) + long_packet(2)) == (True, False)
    assert classify(long_packet(0) + long_packet(2) + b"\x40" + bytes(24)) == (True, True)
    assert classify(b"\x40" + bytes(24)) == (False, True)
    assert classify(b"\xc0\0") == (False, False)


async def relay_selftest():
    classifier_selftest()
    with tempfile.TemporaryDirectory(prefix="iyi-quic-selftest-") as tmp:
        root, cert, key = write_certificates(tmp)
        server_config, client_config = configs(root, cert, key)
        observer = Observer()
        tasks = set()

        async def echo(reader, writer):
            while chunk := await reader.read(65536):
                writer.write(chunk)
                await writer.drain()
            writer.write_eof()

        def stream_handler(reader, writer):
            task = asyncio.create_task(echo(reader, writer))
            tasks.add(task)
            task.add_done_callback(tasks.discard)

        def protocol(quic, stream_handler=None):
            return ObservedProtocol(quic, observer=observer, stream_handler=stream_handler)

        server = await serve("127.0.0.1", 0, configuration=server_config, create_protocol=protocol, stream_handler=stream_handler)
        server_addr = server._transport.get_extra_info("sockname")
        transport, relay, relay_addr = await open_relay(server_addr, {"H1", "H2", "D1"})
        try:
            async with connect(relay_addr[0], relay_addr[1], configuration=client_config) as client:
                reader, writer = await client.create_stream()
                payload = bytes(range(256)) * 2048
                writer.write(payload)
                writer.write_eof()
                received = await reader.read()
                assert received == payload, f"selftest echo mismatch: {len(received)} of {len(payload)}"
                client.close(error_code=0)
                await client.wait_closed()
            await observer.terminated.wait()
            assert observer.handshakes and observer.handshakes[0].alpn_protocol == ALPN, "selftest handshake missing"
            assert observer.terminations[0].error_code == 0, "selftest peer close was not NO_ERROR"
            assert relay.drops["h1"] == 1 and relay.drops["h2"] == 1, relay.report()
            for direction in ("client", "server"):
                expected = min(12, max(0, relay.short[direction] - 20) // 13)
                actual = relay.drops["d1_" + direction]
                assert expected == 12 and actual == expected, relay.report()
                assert relay.d1_indices[direction] == [20 + 13 * n for n in range(1, 13)], relay.d1_indices
            print(json.dumps({"scenario": "selftest", "aioquic": aioquic.__version__, **relay.report()}, sort_keys=True), flush=True)
        finally:
            transport.close()
            server.close()
            for task in tasks:
                task.cancel()
            if tasks:
                await asyncio.gather(*tasks, return_exceptions=True)


def parse_stats(stdout):
    lines = [line[6:] for line in stdout.splitlines() if line.startswith("STATS ")]
    if len(lines) != 1:
        raise AssertionError(f"expected one STATS line, got {stdout!r}")
    return json.loads(lines[0])


def echo_payload():
    return bytes((index * 31 + 7) & 255 for index in range(65536))


def parse_digest(stdout):
    lines = [line[7:] for line in stdout.splitlines() if line.startswith("DIGEST ")]
    if len(lines) != 1:
        raise AssertionError(f"expected one DIGEST line, got {stdout!r}")
    return lines[0]


async def iyi_client(peer, scenario):
    with tempfile.TemporaryDirectory(prefix="iyi-quic-peer-") as tmp:
        root, cert, key = write_certificates(tmp)
        server_config, _ = configs(root, cert, key)
        observer = Observer()

        def protocol(quic, stream_handler=None):
            return ObservedProtocol(quic, observer=observer, stream_handler=stream_handler)

        retry = scenario in ("iyi-client-retry", "iyi-client-retry-stream")
        echo = scenario in ("iyi-client-stream", "iyi-client-retry-stream")
        echo_tasks = []
        peer_digests = []

        async def echo_stream(reader, writer):
            data = await reader.read()
            peer_digests.append(hashlib.sha256(data).hexdigest())
            writer.write(data)
            writer.write_eof()

        def stream_handler(reader, writer):
            echo_tasks.append(asyncio.create_task(echo_stream(reader, writer)))

        server = await serve(
            "127.0.0.1", 0, configuration=server_config, create_protocol=protocol,
            retry=retry, stream_handler=stream_handler if echo else None,
        )
        address = server._transport.get_extra_info("sockname")
        process = None
        relay_transport = None
        relay = None
        try:
            if scenario in ("iyi-client-loss", "iyi-client-loss-hybrid"):
                relay_transport, relay, address = await open_relay(address, {"H1", "H2"})
            elif scenario == "iyi-client-no-padding":
                relay_transport, relay, address = await open_relay(address, set())
            roots = "-" if scenario == "iyi-client-untrusted" else str(root)
            handshake_ms = "2000" if scenario == "iyi-client-no-padding" else "6000"
            # The default hybrid ClientHello spans two Initials. An ACK of
            # the second can trigger loss recovery before a probe timeout.
            key_share = "classic" if scenario in ("iyi-client-loss", "iyi-client-no-padding") else "default"
            process = await asyncio.create_subprocess_exec(
                peer, "client", address[0], str(address[1]), "localhost", roots, handshake_ms, key_share, "echo" if echo else "handshake",
                stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
            )
            raw_stdout, raw_stderr = await process.communicate()
            stdout = raw_stdout.decode(errors="replace")
            stderr = raw_stderr.decode(errors="replace")
            if scenario in ("iyi-client-untrusted", "iyi-client-no-padding"):
                assert process.returncode != 0, f"{scenario} unexpectedly completed: {stdout!r}"
                assert "ERROR handshake did not complete" in stdout, f"{scenario} failed for the wrong reason: {stdout!r} {stderr!r}"
                assert "HANDSHAKE" not in stdout.splitlines(), f"{scenario} ran its client block"
                lines = stdout.splitlines()
                assert lines[-1].startswith("STATS "), f"{scenario} did not end with STATS: {stdout!r}"
                stats = parse_stats(stdout)
                assert stats["pto_count"] is None and stats["remote"] is None, stats
                error = next(line for line in lines if line.startswith("ERROR "))
                report = {"scenario": scenario, "error": error, "stats": stats}
                if scenario == "iyi-client-untrusted":
                    assert "certificat" in stdout.lower(), f"untrusted refusal did not name the certificate: {stdout!r}"
                else:
                    assert relay and relay.first_client_size is not None and relay.first_client_size < 1200, "mutated Initial was not below 1200 bytes"
                    assert not observer.handshakes, "aioquic accepted an unpadded Initial"
                    report["first_initial_bytes"] = relay.first_client_size
                print(json.dumps(report, sort_keys=True), flush=True)
                return
            if process.returncode:
                raise AssertionError(f"{scenario} exited {process.returncode}: {stdout}\n{stderr}")
            assert "HANDSHAKE" in stdout.splitlines(), f"iyi handshake did not complete: {stdout!r}"
            assert stdout.splitlines()[-1].startswith("STATS "), f"iyi client did not end with STATS: {stdout!r}"
            stats = parse_stats(stdout)
            assert stats["code"] == 0 and not stats["remote"] and not stats["idle"], stats
            await asyncio.wait_for(observer.terminated.wait(), timeout=10)
            assert observer.handshakes and observer.handshakes[0].alpn_protocol == ALPN, "aioquic handshake missing"
            assert observer.terminations[0].error_code == 0, observer.terminations[0]
            if echo:
                expected = hashlib.sha256(echo_payload()).hexdigest()
                assert parse_digest(stdout) == expected and peer_digests == [expected], (stdout, peer_digests)
            if retry:
                assert stats["retry_received"] == 1, stats
            if relay:
                assert relay.drops["h1"] == 1 and relay.drops["h2"] == 1, relay.report()
                if scenario == "iyi-client-loss":
                    assert stats["pto_count"] >= 1, stats
                else:
                    assert stats["pto_count"] >= 1 or stats["crypto_retransmit_bytes"] > 0, stats
            report = {"scenario": scenario, "stats": stats, "peer_error_code": observer.terminations[0].error_code}
            if echo:
                report["sha256"] = parse_digest(stdout)
            if relay:
                report.update(relay.report())
            print(json.dumps(report, sort_keys=True), flush=True)
        finally:
            if process and process.returncode is None:
                process.kill()
                await process.wait()
            if relay_transport:
                relay_transport.close()
            server.close()
            for task in echo_tasks:
                if not task.done():
                    task.cancel()
            if echo_tasks:
                await asyncio.gather(*echo_tasks, return_exceptions=True)


async def iyi_server(peer, scenario):
    with tempfile.TemporaryDirectory(prefix="iyi-quic-peer-") as tmp:
        root, cert, key = write_certificates(tmp)
        _, client_config = configs(root, cert, key)
        observer = Observer()

        def protocol(quic, stream_handler=None):
            return ObservedProtocol(quic, observer=observer, stream_handler=stream_handler)

        echo = scenario == "iyi-server-stream"
        process = await asyncio.create_subprocess_exec(
            peer, "server", "127.0.0.1", str(cert), str(key), "6000", "echo" if echo else "handshake",
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
        )
        relay_transport = None
        relay = None
        try:
            port_line = await asyncio.wait_for(process.stdout.readline(), timeout=10)
            if not port_line.startswith(b"PORT "):
                error = (await process.stderr.read()).decode(errors="replace")
                raise AssertionError(f"iyi server did not print PORT: {port_line!r} {error}")
            address = ("127.0.0.1", int(port_line.split()[1]))
            if scenario == "iyi-server-loss":
                relay_transport, relay, address = await open_relay(address, {"H1", "H2"})
            async with connect(address[0], address[1], configuration=client_config, create_protocol=protocol) as client:
                line = await asyncio.wait_for(process.stdout.readline(), timeout=10)
                if line.strip() != b"HANDSHAKE":
                    error = (await process.stderr.read()).decode(errors="replace")
                    raise AssertionError(f"iyi server handshake did not complete: {line!r} {error}")
                if echo:
                    payload = echo_payload()
                    reader, writer = await client.create_stream()
                    writer.write(payload)
                    writer.write_eof()
                    received = await reader.read()
                    assert received == payload, f"iyi server echo differs: {len(received)} of {len(payload)}"
                client.close(error_code=0)
                await client.wait_closed()
            raw_stdout, raw_stderr = await process.communicate()
            stdout = raw_stdout.decode(errors="replace")
            stderr = raw_stderr.decode(errors="replace")
            if process.returncode:
                raise AssertionError(f"iyi server exited {process.returncode}: {stdout}\n{stderr}")
            assert stdout.splitlines() and stdout.splitlines()[-1].startswith("STATS "), f"iyi server did not end with STATS: {stdout!r}"
            stats = parse_stats(stdout)
            assert stats["remote"] and stats["code"] == 0 and not stats["idle"], stats
            assert observer.handshakes and observer.handshakes[0].alpn_protocol == ALPN, "aioquic client handshake missing"
            if echo:
                expected = hashlib.sha256(echo_payload()).hexdigest()
                assert parse_digest(stdout) == expected, (stdout, expected)
            if relay:
                assert relay.drops["h1"] == 1 and relay.drops["h2"] == 1, relay.report()
                assert stats["pto_count"] >= 1 or stats["crypto_retransmit_bytes"] > 0, stats
            report = {"scenario": scenario, "stats": stats}
            if echo:
                report["sha256"] = parse_digest(stdout)
            if relay:
                report.update(relay.report())
            print(json.dumps(report, sort_keys=True), flush=True)
        finally:
            if process.returncode is None:
                process.kill()
                await process.wait()
            if relay_transport:
                relay_transport.close()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=[
        "selftest", "iyi-client", "iyi-client-retry", "iyi-client-loss",
        "iyi-client-loss-hybrid", "iyi-client-untrusted", "iyi-client-no-padding",
        "iyi-server", "iyi-server-loss", "iyi-client-stream",
        "iyi-client-retry-stream", "iyi-server-stream",
    ])
    parser.add_argument("--peer")
    args = parser.parse_args()
    if args.mode == "selftest":
        run = relay_selftest()
    else:
        if not args.peer:
            parser.error("--peer is required for interoperability")
        run = iyi_server(args.peer, args.mode) if args.mode.startswith("iyi-server") else iyi_client(args.peer, args.mode)
    asyncio.run(asyncio.wait_for(run, timeout=SCENARIO_TIMEOUT))


if __name__ == "__main__":
    main()
