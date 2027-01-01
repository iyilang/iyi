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
from aioquic import tls
from aioquic.asyncio import QuicConnectionProtocol, connect, serve
from aioquic.quic.configuration import QuicConfiguration
from aioquic.quic.events import ConnectionTerminated, HandshakeCompleted, StreamDataReceived
from aioquic.quic.logger import QuicLogger
from aioquic.quic.packet import decode_packet_number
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
        self.held = {"client": None, "server": None}
        self.reordered = {"client": 0, "server": 0}
        self.phase_watch = None
        self.phase_crossing = None

    def watch_phase(self, direction, observer, sender_is_aioquic, after, on_hold=None):
        self.phase_watch = {
            "direction": direction, "observer": observer,
            "sender_is_aioquic": sender_is_aioquic, "after": after,
            "on_hold": on_hold, "held": None,
        }

    def release(self, direction):
        pending = self.held[direction]
        if pending:
            data, target = pending
            self.held[direction] = None
            if not self.transport.is_closing():
                self.transport.sendto(data, target)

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
        watch = self.phase_watch
        if watch and short and data[0] & 0x80 == 0 and direction == watch["direction"] and short_index >= watch["after"]:
            protocol = watch["observer"].protocol
            if protocol is not None:
                pair = protocol._quic._cryptos[tls.Epoch.ONE_RTT]
                context = pair.send if watch["sender_is_aioquic"] else pair.recv
                try:
                    unmasked, truncated = context.hp.remove(data, 9)
                    phase = 1 if unmasked[0] & 0x04 else 0
                    expected = (protocol._quic._packet_number if watch["sender_is_aioquic"]
                                else protocol._quic._spaces[tls.Epoch.ONE_RTT].expected_packet_number)
                    number = decode_packet_number(truncated, ((unmasked[0] & 3) + 1) * 8, expected)
                except ValueError:
                    phase = None
                if phase is not None:
                    pending = watch["held"]
                    if pending is None and phase == context.key_phase:
                        watch["held"] = (data, target, phase, short_index, number)
                        if watch["on_hold"]:
                            asyncio.get_running_loop().call_soon(watch["on_hold"])
                        return
                    if pending and phase != pending[2]:
                        self.transport.sendto(data, target)
                        self.transport.sendto(pending[0], pending[1])
                        self.phase_crossing = {
                            "direction": direction, "forwarded_phase": phase,
                            "late_phase": pending[2], "held_at": pending[3],
                            "new_at": short_index, "late_packet": pending[4],
                            "new_packet": number,
                            "late_sha256": hashlib.sha256(pending[0]).hexdigest(),
                            "new_sha256": hashlib.sha256(data).hexdigest(),
                        }
                        self.phase_watch = None
                        return
        # R1 is an explicit deterministic reorder in addition to the
        # plan's loss schedules: hold each 17th short datagram after the
        # first 20, then send the next datagram ahead of it, at most 12
        # times per direction. A timer releases a final unpaired datagram.
        if self.held[direction]:
            self.transport.sendto(data, target)
            self.reordered[direction] += 1
            self.release(direction)
        elif short and "R1" in self.schedules and short_index > 20 and (short_index - 20) % 17 == 0 and self.reordered[direction] < 12:
            self.held[direction] = (data, target)
            asyncio.get_running_loop().call_later(0.01, self.release, direction)
        else:
            self.transport.sendto(data, target)

    def report(self):
        return {"drops": self.drops, "short_datagrams": self.short, "reordered": self.reordered, "phase_crossing": self.phase_crossing}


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
        .add_extension(x509.AuthorityKeyIdentifier.from_issuer_public_key(root_key.public_key()), critical=False)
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
        self.protocol = None
        self.update_at = None
        self.relay = None
        self.phase_arrivals = []


class ObservedProtocol(QuicConnectionProtocol):
    def __init__(self, quic, *, observer, stream_handler=None):
        super().__init__(quic, stream_handler=stream_handler)
        self.observer = observer
        observer.protocol = self

    def datagram_received(self, data, addr):
        relay = self.observer.relay
        crossing = relay.phase_crossing if relay else None
        digest = hashlib.sha256(data).hexdigest() if crossing else None
        label = None
        if crossing and digest == crossing["new_sha256"]:
            label = "new"
        elif crossing and digest == crossing["late_sha256"]:
            label = "late"
        trace = self._quic._quic_logger if label else None
        before = len(trace._events) if trace else 0
        super().datagram_received(data, addr)
        if label:
            outcomes = []
            if trace:
                for event in list(trace._events)[before:]:
                    if event["name"] in ("quic:packet_received", "quic:packet_dropped"):
                        outcomes.append({"event": event["name"], "trigger": event["data"].get("trigger")})
            self.observer.phase_arrivals.append({"packet": label, "outcomes": outcomes})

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
        transport, relay, relay_addr = await open_relay(server_addr, {"H1", "H2", "D1", "R1"})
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
                assert 0 < relay.reordered[direction] <= 12, relay.report()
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
        upload = scenario == "iyi-client-upload"
        upload_bytes = [0]

        def protocol(quic, stream_handler=None):
            if upload:
                # Same three peer streams that precede HTTP/3 requests, without HTTP/3.
                for prelude in (b"\x00\x04\x00", b"\x02", b"\x03"):
                    stream_id = quic.get_next_available_stream_id(is_unidirectional=True)
                    quic.send_stream_data(stream_id, prelude)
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

        async def upload_stream(reader, writer):
            digest = hashlib.sha256()
            while True:
                data = await reader.read(65536)
                if not data:
                    break
                upload_bytes[0] += len(data)
                digest.update(data)
            peer_digests.append(digest.hexdigest())
            writer.write(digest.digest())
            writer.write_eof()

        def stream_handler(reader, writer):
            echo_tasks.append(asyncio.create_task(upload_stream(reader, writer) if upload else echo_stream(reader, writer)))

        server = await serve(
            "127.0.0.1", 0, configuration=server_config, create_protocol=protocol,
            retry=retry, stream_handler=stream_handler if echo or upload else None,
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
                peer, "client", address[0], str(address[1]), "localhost", roots, handshake_ms, key_share, "upload" if upload else "echo" if echo else "handshake",
                stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
            )
            if upload:
                try:
                    raw_stdout, raw_stderr = await asyncio.wait_for(process.communicate(), timeout=20)
                except asyncio.TimeoutError:
                    raise AssertionError(f"iyi-client-upload: 20-second deadline expired after {upload_bytes[0]} of 1048576 bytes") from None
            else:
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
            if upload:
                expected = hashlib.sha256(echo_payload() * 16).hexdigest()
                assert upload_bytes[0] == 1048576 and peer_digests == [expected], (upload_bytes[0], peer_digests)
                assert f"UPLOAD 1048576 {expected}" in stdout.splitlines(), stdout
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
            if upload:
                report["sha256"] = peer_digests[0]
                report["bytes"] = upload_bytes[0]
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


def full_pattern(size, seed):
    return bytes((index * 31 + seed) & 255 for index in range(size))


def transfers(stdout):
    result = {}
    for line in stdout.splitlines():
        if line.startswith("TRANSFER "):
            _, label, count, digest = line.split()
            assert label not in result, f"duplicate transfer {label}"
            result[label] = {"bytes": int(count), "sha256": digest}
    return result


def expected_transfer(payload):
    return {"bytes": len(payload), "sha256": hashlib.sha256(payload).hexdigest()}


def check_full_transfers(results, prefix, mode):
    big = full_pattern(524288, 7)
    small = full_pattern(3072, 93)
    uni = full_pattern(4096, 41) if mode == "full1" else hashlib.sha256(full_pattern(8192, 59)).digest()
    expected = {
        prefix + "0": expected_transfer(big),
        prefix + "4": expected_transfer(small),
        "server-uni": expected_transfer(uni),
    }
    assert results == expected, (results, expected)
    return expected


def check_relay(relay):
    report = relay.report()
    assert relay.drops["h1"] == 1 and relay.drops["h2"] == 1, report
    for direction in ("client", "server"):
        expected = min(12, max(0, relay.short[direction] - 20) // 13)
        assert relay.drops["d1_" + direction] == expected, report
        assert relay.d1_indices[direction] == [20 + 13 * n for n in range(1, expected + 1)], report
        assert relay.reordered[direction] > 0, report


def check_loss_stats(stats, client):
    assert stats["packets_lost"] >= 1 and stats["stream_retransmit_bytes"] > 0, stats
    if client:
        assert stats["pto_count"] >= 1 and stats["blocked_frames_sent"] >= 1, stats
    else:
        assert stats["pto_count"] >= 1 or stats["crypto_retransmit_bytes"] > 0, stats


def qlog_key_updates(logger, is_client):
    # Each aioquic phase change logs both traffic secrets. Counting only
    # the local send secret counts the phase transition once.
    label = ("client" if is_client else "server") + "_1rtt_secret"
    result = {"local": 0, "remote": 0}
    traces = logger.to_dict()["traces"]
    assert len(traces) == 1, f"expected one aioquic trace: {len(traces)}"
    for event in traces[0]["events"]:
        data = event["data"]
        if event["name"] == "quic:key_updated" and data.get("key_type") == label:
            if data.get("trigger") == "local_update":
                result["local"] += 1
            elif data.get("trigger") == "remote_update":
                result["remote"] += 1
    return result


def qlog_phase_receipt(logger, crossing):
    events = logger.to_dict()["traces"][0]["events"]
    wanted = {crossing["new_packet"], crossing["late_packet"]}
    received = []
    acknowledged = set()
    for event in events:
        if event["name"] != "quic:packet_received":
            continue
        data = event["data"]
        header = data.get("header", {})
        if header.get("packet_type") != "1RTT":
            continue
        number = header.get("packet_number")
        if number in wanted:
            received.append(number)
        for frame in data.get("frames", []):
            if frame.get("frame_type") == "ack":
                for low, high in frame.get("acked_ranges", []):
                    acknowledged.update(number for number in wanted if low <= number <= high)
    return {"received": received, "acknowledged": sorted(acknowledged)}


def check_phase_receipt(observer, logger, crossing, origin):
    receipt = qlog_phase_receipt(logger, crossing)
    if origin == "aioquic":
        # The held datagram was never forwarded before the new phase. Its
        # 1-RTT ACK proves the iyi receiver accepted the delayed packet.
        expected = {crossing["late_packet"], crossing["new_packet"]}
        assert expected.issubset(set(receipt["acknowledged"])), (crossing, receipt)
        receipt = {"acknowledged": receipt["acknowledged"], "evidence": "both packet numbers acknowledged by iyi"}
    else:
        # Observe the exact encrypted datagrams at aioquic's own UDP
        # callback, including whether its qlog accepted or dropped them.
        arrivals = observer.phase_arrivals
        assert [item["packet"] for item in arrivals[:2]] == ["new", "late"], (crossing, arrivals)
        assert any(item["event"] == "quic:packet_received" for item in arrivals[0]["outcomes"]), arrivals
        assert arrivals[1]["outcomes"], arrivals
        receipt = {"evidence": "encrypted datagrams reached aioquic in new-then-old order", "arrivals": arrivals}
    return receipt


def initiate_aioquic_update(observer, relay, direction, loss):
    protocol = observer.protocol

    def update():
        protocol.request_key_update()
        # Ensure a new-phase packet is sent even when only ACKs are pending.
        protocol._quic.send_ping(0x5149)
        protocol.transmit()

    if loss:
        # Retain one authenticated-header old-phase datagram, trigger the
        # update, then forward the first new-phase datagram ahead of it.
        relay.watch_phase(direction, observer, True, 0, update)
        protocol._quic.send_ping(0x5148)
        protocol.transmit()
    else:
        update()


async def full_s1(peer, loss=True, negative=None, update=None):
    with tempfile.TemporaryDirectory(prefix="iyi-quic-full-s1-") as tmp:
        root, cert, key = write_certificates(tmp)
        server_config, _ = configs(root, cert, key)
        server_config.max_stream_data = 32768
        server_config.max_data = 65536
        logger = QuicLogger() if update else None
        server_config.quic_logger = logger
        observer = Observer()
        echoed = {}
        received_sizes = {}
        tasks = []

        async def echo_stream(reader, writer):
            stream_id = writer.get_extra_info("stream_id")
            data = bytearray()
            while True:
                take = min(8192, 131072 - len(data)) if update == "aioquic" and stream_id == 0 and len(data) < 131072 else 8192
                chunk = await reader.read(take)
                if not chunk:
                    break
                data.extend(chunk)
                received_sizes[stream_id] = len(data)
                writer.write(chunk)
                if update == "aioquic" and stream_id == 0 and len(data) == 131072 and observer.update_at is None:
                    observer.update_at = len(data)
                    initiate_aioquic_update(observer, relay, "server", loss)
                await writer.drain()
            writer.write_eof()
            echoed[stream_id] = expected_transfer(bytes(data))

        def stream_handler(reader, writer):
            tasks.append(asyncio.create_task(echo_stream(reader, writer)))

        class ServerProtocol(ObservedProtocol):
            def quic_event_received(self, event):
                super().quic_event_received(event)
                if isinstance(event, StreamDataReceived) and event.stream_id == 0:
                    # Delay the first credit replenishment until the initial
                    # 32 KiB window is used. This is legal flow-control
                    # behavior and makes the BLOCKED-frame assertion load
                    # bearing even when loopback updates normally arrive early.
                    stream = self._quic._streams[event.stream_id]
                    if stream.max_stream_data_local == 32768:
                        consumed = stream.receiver.starting_offset()
                        stream.max_stream_data_local_window = 1 if consumed < 32768 else 32768
                if isinstance(event, HandshakeCompleted):
                    stream_id = self._quic.get_next_available_stream_id(is_unidirectional=True)
                    self._quic.send_stream_data(stream_id, full_pattern(4096, 41), end_stream=True)
                    self.transmit()

        def protocol(quic, stream_handler=None):
            return ServerProtocol(quic, observer=observer, stream_handler=stream_handler)

        server = await serve("127.0.0.1", 0, configuration=server_config, create_protocol=protocol, stream_handler=stream_handler)
        server_address = server._transport.get_extra_info("sockname")
        transport, relay, address = await open_relay(server_address, {"H1", "H2", "D1", "R1"} if loss else set())
        if loss and update:
            observer.relay = relay
        if loss and update == "iyi":
            relay.watch_phase("client", observer, False, 120)
        process = None
        try:
            process = await asyncio.create_subprocess_exec(
                peer, "client", address[0], str(address[1]), "localhost", str(root), "12000", "classic", "full1", "128" if update == "iyi" else "0",
                stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
            )
            first = await process.stdout.readline()
            assert first.strip() == b"HANDSHAKE", f"handshake did not complete: {first!r}"
            communication = asyncio.create_task(process.communicate())
            if negative in ("n1", "hp"):
                try:
                    raw_stdout, raw_stderr = await asyncio.wait_for(asyncio.shield(communication), timeout=15)
                except asyncio.TimeoutError:
                    assert observer.handshakes, "mutation never reached the handshake"
                    count = received_sizes.get(0, 0)
                    assert 0 < count < 524288, f"mutation did not reach a partial stream: {received_sizes}"
                    if negative == "n1":
                        assert relay.drops["d1_client"] > 0, relay.report()
                    else:
                        assert observer.update_at == 131072, f"mutation stalled before update: {observer.update_at}"
                        assert qlog_key_updates(logger, False)["local"] >= 1, "mutation did not initiate an aioquic key update"
                    process.kill()
                    await communication
                    message = "echo incomplete" if negative == "n1" else "header protection update stalled echo"
                    print(json.dumps({"scenario": negative.upper(), "failure": message, "server_received": count, "update_at_bytes": observer.update_at, **relay.report()}, sort_keys=True), flush=True)
                    return
                raise AssertionError(f"{negative} did not stall the echo: {raw_stdout!r} {raw_stderr!r}")
            raw_stdout, raw_stderr = await communication
            stdout, stderr = raw_stdout.decode(errors="replace"), raw_stderr.decode(errors="replace")
            if negative == "n3":
                await asyncio.wait_for(observer.terminated.wait(), timeout=5)
                code = observer.terminations[0].error_code
                assert process.returncode != 0 and code == 0x3, f"N3 did not provoke FLOW_CONTROL_ERROR: {code} {stdout} {stderr}"
                print(json.dumps({"scenario": "N3", "failure": "peer closed 0x3", "peer_error_code": code, **relay.report()}, sort_keys=True), flush=True)
                return
            assert process.returncode == 0, f"iyi full S1 failed: {stdout}\n{stderr}"
            result = transfers(stdout)
            check_full_transfers(result, "bidi", "full1")
            assert echoed == {0: expected_transfer(full_pattern(524288, 7)), 4: expected_transfer(full_pattern(3072, 93))}, echoed
            stats = parse_stats(stdout)
            assert stats["code"] == 0 and not stats["remote"] and not stats["idle"], stats
            await observer.terminated.wait()
            assert observer.terminations[0].error_code == 0, observer.terminations[0]
            if loss:
                check_relay(relay)
                check_loss_stats(stats, True)
            report = {"scenario": "full-s1", "transfers": result, "stats": stats, **relay.report()}
            if update:
                if loss:
                    assert relay.phase_crossing is not None, f"update did not cross an old-phase datagram: {relay.report()}"
                counts = qlog_key_updates(logger, False)
                if update == "aioquic":
                    assert observer.update_at == 131072 and counts["local"] >= 1, (observer.update_at, counts)
                    assert stats["key_updates"] >= 1, stats
                else:
                    assert stats["key_updates"] >= 2 and counts["remote"] >= 2, (stats, counts)
                report.update({"initiator": update, "aioquic_updates": counts, "update_at_bytes": observer.update_at})
                if loss:
                    report["phase_receipt"] = check_phase_receipt(observer, logger, relay.phase_crossing, update)
            print(json.dumps(report, sort_keys=True), flush=True)
        finally:
            if process and process.returncode is None:
                process.kill()
                await process.wait()
            transport.close()
            server.close()
            for task in tasks:
                if not task.done():
                    task.cancel()
            if tasks:
                await asyncio.gather(*tasks, return_exceptions=True)


async def full_s3(peer, loss=True, update=None):
    with tempfile.TemporaryDirectory(prefix="iyi-quic-full-s3-") as tmp:
        root, cert, key = write_certificates(tmp)
        _, client_config = configs(root, cert, key)
        client_config.max_stream_data = 32768
        client_config.max_data = 65536
        logger = QuicLogger() if update else None
        client_config.quic_logger = logger
        observer = Observer()
        uni_reply = asyncio.get_running_loop().create_future()
        tasks = []

        async def receive_uni(reader, writer):
            result = await reader.read()
            if not uni_reply.done():
                uni_reply.set_result((writer.get_extra_info("stream_id"), result))

        def stream_handler(reader, writer):
            tasks.append(asyncio.create_task(receive_uni(reader, writer)))

        def protocol(quic, stream_handler=None):
            return ObservedProtocol(quic, observer=observer, stream_handler=stream_handler)

        process = await asyncio.create_subprocess_exec(
            peer, "server", "127.0.0.1", str(cert), str(key), "12000", "full3", "128" if update == "iyi" else "0",
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
        )
        transport = None
        try:
            port_line = await process.stdout.readline()
            assert port_line.startswith(b"PORT "), f"server did not print port: {port_line!r}"
            server = ("127.0.0.1", int(port_line.split()[1]))
            transport, relay, address = await open_relay(server, {"H1", "H2", "D1", "R1"} if loss else set())
            if loss and update:
                observer.relay = relay
            if loss and update == "iyi":
                relay.watch_phase("server", observer, False, 120)
            async with connect(address[0], address[1], configuration=client_config, create_protocol=protocol, stream_handler=stream_handler) as client:
                line = await process.stdout.readline()
                assert line.strip() == b"HANDSHAKE", f"server handshake did not complete: {line!r}"
                reader0, writer0 = await client.create_stream()
                reader4, writer4 = await client.create_stream()
                _, uni = await client.create_stream(is_unidirectional=True)

                async def exchange(reader, writer, payload):
                    writer.write(payload)
                    writer.write_eof()
                    received = bytearray()
                    stream_id = writer.get_extra_info("stream_id")
                    while True:
                        take = min(8192, 131072 - len(received)) if update == "aioquic" and stream_id == 0 and len(received) < 131072 else 8192
                        chunk = await reader.read(take)
                        if not chunk:
                            break
                        received.extend(chunk)
                        if update == "aioquic" and stream_id == 0 and len(received) == 131072 and observer.update_at is None:
                            observer.update_at = len(received)
                            initiate_aioquic_update(observer, relay, "client", loss)
                    assert received == payload, f"echo incomplete: {len(received)} of {len(payload)}"
                    return expected_transfer(bytes(received))

                uni.write(full_pattern(8192, 59))
                uni.write_eof()
                big, small = await asyncio.gather(
                    exchange(reader0, writer0, full_pattern(524288, 7)),
                    exchange(reader4, writer4, full_pattern(3072, 93)),
                )
                stream_id, digest = await uni_reply
                expected_uni = hashlib.sha256(full_pattern(8192, 59)).digest()
                assert stream_id == 3 and digest == expected_uni, (stream_id, digest.hex())
                result = {"bidi0": big, "bidi4": small, "server-uni": expected_transfer(digest)}
                check_full_transfers(result, "bidi", "full3")
                client.close(error_code=0)
                await client.wait_closed()
            raw_stdout, raw_stderr = await process.communicate()
            stdout, stderr = raw_stdout.decode(errors="replace"), raw_stderr.decode(errors="replace")
            assert process.returncode == 0, f"iyi full S3 failed: {stdout}\n{stderr}"
            server_transfers = transfers(stdout)
            expected_server = {
                "server-bidi0": expected_transfer(full_pattern(524288, 7)),
                "server-bidi4": expected_transfer(full_pattern(3072, 93)),
                "client-uni": expected_transfer(full_pattern(8192, 59)),
            }
            assert server_transfers == expected_server, (server_transfers, expected_server)
            stats = parse_stats(stdout)
            assert stats["remote"] and stats["code"] == 0 and not stats["idle"], stats
            if loss:
                check_relay(relay)
                check_loss_stats(stats, False)
            report = {"scenario": "full-s3", "transfers": result, "server_transfers": server_transfers, "stats": stats, **relay.report()}
            if update:
                if loss:
                    assert relay.phase_crossing is not None, f"update did not cross an old-phase datagram: {relay.report()}"
                counts = qlog_key_updates(logger, True)
                if update == "aioquic":
                    assert observer.update_at == 131072 and counts["local"] >= 1, (observer.update_at, counts)
                    assert stats["key_updates"] >= 1, stats
                else:
                    assert stats["key_updates"] >= 2 and counts["remote"] >= 2, (stats, counts)
                report.update({"initiator": update, "aioquic_updates": counts, "update_at_bytes": observer.update_at})
                if loss:
                    report["phase_receipt"] = check_phase_receipt(observer, logger, relay.phase_crossing, update)
            print(json.dumps(report, sort_keys=True), flush=True)
        finally:
            if process.returncode is None:
                process.kill()
                await process.wait()
            if transport:
                transport.close()
            for task in tasks:
                if not task.done():
                    task.cancel()
            if tasks:
                await asyncio.gather(*tasks, return_exceptions=True)


async def full_iyi(peer, mode, loss=True):
    with tempfile.TemporaryDirectory(prefix="iyi-quic-full-pair-") as tmp:
        root, cert, key = write_certificates(tmp)
        server = await asyncio.create_subprocess_exec(
            peer, "server", "127.0.0.1", str(cert), str(key), "12000", mode,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
        )
        client = None
        transport = None
        try:
            port_line = await server.stdout.readline()
            assert port_line.startswith(b"PORT "), f"server did not print port: {port_line!r}"
            server_address = ("127.0.0.1", int(port_line.split()[1]))
            transport, relay, address = await open_relay(server_address, {"H1", "H2", "D1", "R1"} if loss else set())
            client = await asyncio.create_subprocess_exec(
                peer, "client", address[0], str(address[1]), "localhost", str(root), "12000", "classic", mode,
                stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
            )
            client_out, client_err = await client.communicate()
            server_out, server_err = await server.communicate()
            client_stdout = client_out.decode(errors="replace")
            server_stdout = server_out.decode(errors="replace")
            assert client.returncode == 0, f"iyi client failed: {client_stdout}\n{client_err.decode(errors='replace')}"
            assert server.returncode == 0, f"iyi server failed: {server_stdout}\n{server_err.decode(errors='replace')}"
            client_transfers = transfers(client_stdout)
            check_full_transfers(client_transfers, "bidi", mode)
            server_transfers = transfers(server_stdout)
            expected_server = {
                "server-bidi0": expected_transfer(full_pattern(524288, 7)),
                "server-bidi4": expected_transfer(full_pattern(3072, 93)),
            }
            if mode == "full3":
                expected_server["client-uni"] = expected_transfer(full_pattern(8192, 59))
            assert server_transfers == expected_server, (server_transfers, expected_server)
            client_stats = parse_stats(client_stdout)
            server_stats = parse_stats(server_stdout)
            assert client_stats["code"] == 0 and not client_stats["remote"], client_stats
            assert server_stats["code"] == 0 and server_stats["remote"], server_stats
            if loss:
                check_relay(relay)
                check_loss_stats(client_stats, True)
                check_loss_stats(server_stats, False)
            print(json.dumps({"scenario": "iyi-" + mode, "transfers": client_transfers, "server_transfers": server_transfers, "client_stats": client_stats, "server_stats": server_stats, **relay.report()}, sort_keys=True), flush=True)
        finally:
            for process in (client, server):
                if process and process.returncode is None:
                    process.kill()
                    await process.wait()
            if transport:
                transport.close()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=[
        "selftest", "iyi-client", "iyi-client-retry", "iyi-client-loss",
        "iyi-client-loss-hybrid", "iyi-client-untrusted", "iyi-client-no-padding",
        "iyi-server", "iyi-server-loss", "iyi-client-stream", "iyi-client-upload",
        "iyi-client-retry-stream", "iyi-server-stream", "full-s1", "full-s3",
        "full-iyi1", "full-iyi3", "negative-n1", "negative-n3", "negative-hp",
    ])
    parser.add_argument("--peer")
    parser.add_argument("--no-loss", action="store_true")
    parser.add_argument("--update", choices=["aioquic", "iyi"])
    args = parser.parse_args()
    if args.mode == "selftest":
        run = relay_selftest()
    else:
        if not args.peer:
            parser.error("--peer is required for interoperability")
        if args.mode == "full-s1":
            run = full_s1(args.peer, not args.no_loss, update=args.update)
        elif args.mode in ("negative-n1", "negative-n3"):
            run = full_s1(args.peer, True, args.mode[-2:])
        elif args.mode == "negative-hp":
            run = full_s1(args.peer, False, "hp", "aioquic")
        elif args.mode == "full-s3":
            run = full_s3(args.peer, not args.no_loss, update=args.update)
        elif args.mode in ("full-iyi1", "full-iyi3"):
            run = full_iyi(args.peer, "full1" if args.mode == "full-iyi1" else "full3", not args.no_loss)
        else:
            run = iyi_server(args.peer, args.mode) if args.mode.startswith("iyi-server") else iyi_client(args.peer, args.mode)
    asyncio.run(asyncio.wait_for(run, timeout=SCENARIO_TIMEOUT))


if __name__ == "__main__":
    main()
