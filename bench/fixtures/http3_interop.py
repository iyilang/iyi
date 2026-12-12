#!/usr/bin/env python3
"""Verify iyi HTTP/3 against aioquic clients and servers."""

import argparse
import asyncio
import hashlib
import json
import ssl
import sys
from dataclasses import dataclass, field
from pathlib import Path

import aioquic
from aioquic.asyncio import QuicConnectionProtocol, connect, serve
from aioquic.h3.connection import FrameType, H3Connection, encode_frame
from aioquic.h3.events import DataReceived, HeadersReceived
from aioquic.quic.configuration import QuicConfiguration
from aioquic.quic.logger import QuicLogger
from aioquic.quic.events import ConnectionTerminated, StreamDataReceived, StreamReset

BLOCK = bytes((i * 31 + 7) & 255 for i in range(256))

def prefixed_integer(value, bits, prefix=0):
    maximum = (1 << bits) - 1
    if value < maximum:
        return bytes([prefix | value])
    output = bytearray([prefix | maximum])
    value -= maximum
    while value >= 128:
        output.append((value & 127) | 128)
        value >>= 7
    output.append(value)
    return bytes(output)


def literal_field(name, value):
    # RFC 9204 section 4.5.4, literal name and value without Huffman coding.
    return prefixed_integer(len(name), 3, 0x20) + name + prefixed_integer(len(value), 7) + value


def pattern(size):
    return BLOCK * (size // len(BLOCK)) + BLOCK[: size % len(BLOCK)]


def pattern_digest(size):
    digest = hashlib.sha256()
    for _ in range(size // 65536):
        digest.update(BLOCK * 256)
    digest.update(pattern(size % 65536))
    return digest.hexdigest()


@dataclass
class Outcome:
    kind: str = "response"
    status: int | None = None
    headers: dict = field(default_factory=dict)
    size: int = 0
    digest: object = field(default_factory=hashlib.sha256)
    sample: bytes = b""
    code: int | None = None
    reason: str = ""

    def describe(self):
        data = {"kind": self.kind}
        if self.kind == "response":
            data.update(status=self.status, bytes=self.size, sha256=self.digest.hexdigest())
        else:
            data.update(code=self.code, reason=self.reason)
        return data


class HeadLengthObserver(H3Connection):
    def _check_content_length(self, stream):
        self.length_checks.append((stream.expected_content_length, stream.content_length))


class Peer(QuicConnectionProtocol):
    def __init__(self, *args, http_type=H3Connection, **kwargs):
        super().__init__(*args, **kwargs)
        self.http = http_type(self._quic)
        if http_type is HeadLengthObserver:
            self.http.length_checks = []
        self.pending = {}
        self.terminated = asyncio.get_running_loop().create_future()
        self.port = 0

    def complete(self, stream_id, outcome):
        pending = self.pending.get(stream_id)
        if pending and not pending[1].done():
            pending[1].set_result(outcome)

    def quic_event_received(self, event):
        if isinstance(event, ConnectionTerminated):
            result = Outcome(kind="connection_close", code=event.error_code, reason=event.reason_phrase)
            if not self.terminated.done():
                self.terminated.set_result(result)
            for stream_id in list(self.pending):
                self.complete(stream_id, result)
        elif isinstance(event, StreamReset):
            self.complete(event.stream_id, Outcome(kind="stream_reset", code=event.error_code))
        for http_event in self.http.handle_event(event):
            if not isinstance(http_event, (HeadersReceived, DataReceived)):
                continue
            item = self.pending.get(http_event.stream_id)
            if item is None:
                continue
            outcome, _ = item
            if isinstance(http_event, HeadersReceived):
                fields = dict(http_event.headers)
                status = fields.get(b":status")
                if status and int(status) >= 200:
                    outcome.status = int(status)
                    outcome.headers = fields
            else:
                outcome.size += len(http_event.data)
                outcome.digest.update(http_event.data)
                if len(outcome.sample) < 1024:
                    outcome.sample += http_event.data[: 1024 - len(outcome.sample)]
            if http_event.stream_ended:
                self.complete(http_event.stream_id, outcome)

    def headers(self, method, path, extra=()):
        authority = f"localhost:{self.port}".encode()
        if method == b"CONNECT":
            return [(b":method", method), (b":authority", authority), *extra]
        return [(b":method", method), (b":scheme", b"https"), (b":authority", authority), (b":path", path.encode()), *extra]

    async def request(self, method, path, *, body=None, extra=(), raw=False, raw_literal=b"", timeout=10):
        stream_id = self._quic.get_next_available_stream_id()
        outcome = Outcome()
        future = asyncio.get_running_loop().create_future()
        self.pending[stream_id] = (outcome, future)
        headers = self.headers(method, path, extra)
        if body is not None and not any(name == b"content-length" for name, _ in extra):
            headers.append((b"content-length", str(len(body)).encode()))
        if raw:
            block = self.http._encode_headers(stream_id, headers) + raw_literal
            wire = encode_frame(FrameType.HEADERS, block)
            if body is not None:
                wire += encode_frame(FrameType.DATA, body)
            self._quic.send_stream_data(stream_id, wire, end_stream=True)
        else:
            self.http.send_headers(stream_id, headers, end_stream=body is None)
            if body is not None:
                self.http.send_data(stream_id, body, end_stream=True)
        self.transmit()
        try:
            return await asyncio.wait_for(future, timeout=timeout)
        finally:
            self.pending.pop(stream_id, None)

    async def invalid_connection(self, case):
        if case == "R2":
            stream_id = self._quic.get_next_available_stream_id()
            self._quic.send_stream_data(stream_id, encode_frame(FrameType.DATA, b"x"), end_stream=True)
        else:
            stream_id = self._quic.get_next_available_stream_id(is_unidirectional=True)
            self._quic.send_stream_data(stream_id, b"\x00" if case == "R4" else b"\x01")
        self.transmit()
        return await asyncio.wait_for(asyncio.shield(self.terminated), timeout=10)


def emit(case, outcome, ok, **extra):
    print(json.dumps({"case": case, "pass": ok, **outcome.describe(), **extra}, sort_keys=True), flush=True)


def require(case, outcome, *, status=None, code=None, kind="response", size=None, digest=None, sample=None):
    ok = outcome.kind == kind
    ok = ok and (status is None or outcome.status == status)
    ok = ok and (code is None or outcome.code == code)
    ok = ok and (size is None or outcome.size == size)
    ok = ok and (digest is None or outcome.digest.hexdigest() == digest)
    ok = ok and (sample is None or outcome.sample == sample)
    emit(case, outcome, ok)
    if not ok:
        raise AssertionError(f"{case}: expected kind={kind} status={status} code={code} size={size}; observed {outcome.describe()}")


def head_matches(outcome, length):
    return outcome.kind == "response" and outcome.status == 200 and outcome.size == 0 and outcome.headers.get(b"content-length") == str(length).encode()


async def check_long_head(peer):
    stock = await peer.request(b"HEAD", "/bytes/70000")
    if head_matches(stock, 70000):
        emit("A5L", stock, True, content_length=stock.headers[b"content-length"].decode(), peer_behavior="stock accepted HEAD", aioquic_version=aioquic.__version__)
        return
    local_refusal = (
        stock.kind == "connection_close"
        and stock.code == 0x10E
        and stock.reason == "content-length does not match data size"
        and getattr(peer.http, "_is_done", False)
    )
    if not local_refusal or not callable(getattr(H3Connection, "_check_content_length", None)):
        emit("A5L", stock, False, peer_behavior="unexpected stock outcome", aioquic_version=aioquic.__version__)
        raise AssertionError(f"A5L: unexpected stock HEAD result {stock.describe()}")
    factory = lambda *args, **kwargs: Peer(*args, http_type=HeadLengthObserver, **kwargs)
    async with asyncio.timeout(30):
        async with connect("127.0.0.1", peer.port, configuration=peer._quic.configuration, create_protocol=factory) as observer:
            observer.port = peer.port
            repeated = await observer.request(b"HEAD", "/bytes/70000")
            checks = observer.http.length_checks
            ok = head_matches(repeated, 70000) and (70000, 0) in checks
            length = repeated.headers.get(b"content-length")
            emit(
                "A5L", repeated, ok,
                content_length=length.decode("ascii", "replace") if length else None,
                stock=stock.describe(), length_checks=checks,
                aioquic_version=aioquic.__version__,
                peer_behavior=f"aioquic {aioquic.__version__} applies the content-length check to HEAD responses",
            )
            if not ok:
                raise AssertionError(f"A5L: observer saw {repeated.describe()} and length checks {checks}")


async def run_case(peer, case):
    try:
        if case == "A1":
            out = await peer.request(b"GET", "/bytes/1000")
            require(case, out, status=200, size=1000, digest=pattern_digest(1000))
        elif case == "A2":
            data = pattern(1048576)
            out = await peer.request(b"POST", "/echo", body=data, timeout=120)
            require(case, out, status=200, size=len(data), digest=hashlib.sha256(data).hexdigest())
        elif case == "A3":
            out = await peer.request(b"GET", "/bytes/16777216", timeout=120)
            require(case, out, status=200, size=16777216, digest=pattern_digest(16777216))
        elif case == "A4":
            outcomes = await asyncio.wait_for(asyncio.gather(*(peer.request(b"GET", "/barrier/16", timeout=30) for _ in range(16))), timeout=30)
            ok = all(out.kind == "response" and out.status == 200 and out.sample == b"16" and out.size == 2 for out in outcomes)
            print(json.dumps({"case": case, "pass": ok, "connections": 1, "responses": [out.describe() for out in outcomes]}, sort_keys=True), flush=True)
            if not ok:
                raise AssertionError("A4: sixteen concurrent answers did not all equal 16")
        elif case == "A5":
            out = await peer.request(b"HEAD", "/bytes/0")
            ok = head_matches(out, 0)
            length = out.headers.get(b"content-length")
            emit(case, out, ok, content_length=length.decode("ascii", "replace") if length else None)
            if not ok:
                raise AssertionError(f"A5: invalid HEAD response {out.describe()}")
        elif case == "A5L":
            await check_long_head(peer)
        elif case == "A6":
            out = await peer.request(b"GET", "/missing")
            require(case, out, status=404, sample=b"missing")
        elif case == "A7":
            out = await peer.request(b"GET", "/upgrade")
            require(case, out, kind="stream_reset", code=0x110)
        elif case == "A8":
            out = await peer.request(b"GET", "/panic")
            if out.kind != "stream_reset" or out.code != 0x102:
                emit(case, out, False)
                raise AssertionError(f"A8: expected reset 0x102, observed {out.describe()}")
            after = await peer.request(b"GET", "/bytes/1000")
            ok = after.kind == "response" and after.status == 200 and after.digest.hexdigest() == pattern_digest(1000)
            emit(case, out, ok, subsequent=after.describe())
            if not ok:
                raise AssertionError("A8: subsequent request on the same connection failed")
        elif case == "A9":
            out = await peer.request(b"POST", "/echo", body=pattern(2097152), timeout=120)
            require(case, out, status=413)
        elif case == "A10":
            repeated = [(b"x-repeat", b"same-dynamic-value-for-every-request-" * 4), (b"x-another-repeat", b"another-constant-header-value-" * 4)]
            outcomes = []
            for _ in range(10):
                out = await peer.request(b"GET", "/bytes/1000", extra=repeated, timeout=10)
                if out.kind != "response" or out.status != 200 or out.digest.hexdigest() != pattern_digest(1000):
                    emit(case, out, False, completed=len(outcomes))
                    raise AssertionError(f"A10: unexpected response {out.describe()}")
                outcomes.append(out)
            emit(case, outcomes[-1], True, responses=len(outcomes))
        elif case == "R1":
            out = await peer.request(b"GET", "/bytes/1000", extra=[(b"X-Upper", b"value")], raw=True)
            require(case, out, kind="stream_reset", code=0x10E)
        elif case in {"R2", "R4", "R5"}:
            out = await peer.invalid_connection(case)
            require(case, out, kind="connection_close", code=0x105 if case == "R2" else 0x103)
        elif case == "R3":
            out = await peer.request(b"POST", "/echo", body=b"123456789", extra=[(b"content-length", b"10")], raw=True)
            if out.kind == "response":
                emit(case, out, False)
                raise AssertionError("R3: mismatched content-length was answered")
            require(case, out, kind="stream_reset", code=0x10E)
        elif case == "R6":
            out = await peer.request(b"GET", "/bytes/1000", raw=True, raw_literal=literal_field(b"x-big", b"h" * 70000))
            require(case, out, status=431)
        elif case == "R7":
            out = await peer.request(b"CONNECT", "", raw=True)
            require(case, out, status=501)
        else:
            raise AssertionError(f"unknown case {case}")
    except asyncio.TimeoutError as exc:
        seconds = 30 if case == "A4" else 120 if case in {"A2", "A3", "A9"} else 10
        print(json.dumps({"case": case, "pass": False, "kind": "timeout", "seconds": seconds}, sort_keys=True), flush=True)
        raise AssertionError(f"{case}: no response within {seconds} s") from exc


async def main(args):
    failures = []
    for case in args.cases.split(","):
        configuration = QuicConfiguration(is_client=True, alpn_protocols=["h3"], server_name="localhost", verify_mode=ssl.CERT_REQUIRED, idle_timeout=120)
        configuration.load_verify_locations(cafile=args.ca)
        try:
            async with asyncio.timeout(150):
                async with connect("127.0.0.1", args.port, configuration=configuration, create_protocol=Peer) as peer:
                    peer.port = args.port
                    await run_case(peer, case)
        except (AssertionError, asyncio.TimeoutError, ConnectionError) as error:
            failures.append(case)
            print(str(error), file=sys.stderr, flush=True)
    return len(failures)


class ServerPeer(QuicConnectionProtocol):
    def __init__(self, quic, *, stats, stream_handler=None):
        super().__init__(quic, stream_handler=stream_handler)
        self.http = H3Connection(quic)
        self.stats = stats
        self.stats["connections"] += 1
        self.requests = {}
        self.barrier = []
        self.barrier_timer = None
        self.goaway_limit = None
        self.after_goaway = set()
        self.datagrams = []

    def datagram_received(self, data, addr):
        trace = self._quic._quic_logger
        before = len(trace._events) if trace is not None else 0
        super().datagram_received(data, addr)
        if trace is not None:
            events = list(trace._events)[before:]
            drops = [e["data"].get("trigger") for e in events if e["name"] == "quic:packet_dropped"]
            packets = [e["data"].get("header") for e in events if e["name"] == "quic:packet_received"]
            if drops or packets:
                first = data[0]
                kind = ("initial", "0rtt", "handshake", "retry")[(first >> 4) & 3] if first & 0x80 else "1rtt"
                dcid_len = data[5] if first & 0x80 else 8
                start = 6 if first & 0x80 else 1
                self.datagrams.append({"kind": kind, "length": len(data), "dcid": data[start : start + dcid_len].hex(), "drops": drops, "packets": packets})

    def quic_event_received(self, event):
        if isinstance(event, StreamDataReceived) and self.goaway_limit is not None:
            if event.stream_id % 4 == 0 and event.stream_id >= self.goaway_limit and event.stream_id not in self.after_goaway:
                self.after_goaway.add(event.stream_id)
                self.stats["after_goaway_streams"] += 1
        for item in self.http.handle_event(event):
            if isinstance(item, HeadersReceived) and not item.is_trailers:
                fields = dict(item.headers)
                observed = {name: fields.get(name.encode(), b"").decode("utf-8", errors="replace")
                            for name in (":method", ":path", ":authority", "alt-used")}
                print("REQUEST_FIELDS " + json.dumps(observed, sort_keys=True), flush=True)
                self.requests[item.stream_id] = {
                    "method": fields.get(b":method", b""),
                    "path": fields.get(b":path", b""),
                    "body": bytearray(),
                }
                self.stats["requests"] += 1
            elif isinstance(item, DataReceived):
                request = self.requests.get(item.stream_id)
                if request is not None:
                    request["body"].extend(item.data)
                    self.stats["body_bytes_received"] += len(item.data)
            else:
                continue
            if item.stream_ended:
                request = self.requests.pop(item.stream_id, None)
                if request is not None:
                    self.answer(item.stream_id, request)

    def respond(self, stream_id, status, body=b"", *, head=False, length=None):
        if length is None:
            length = len(body)
        headers = [(b":status", str(status).encode()), (b"content-length", str(length).encode())]
        self.http.send_headers(stream_id, headers, end_stream=head or not body)
        if body and not head:
            self.http.send_data(stream_id, body, end_stream=True)

    def barrier_expired(self):
        for stream_id in self.barrier:
            self.respond(stream_id, 504, b"barrier deadline")
        self.barrier.clear()
        self.transmit()

    def answer(self, stream_id, request):
        method, path = request["method"], request["path"]
        if path.startswith(b"/bytes/"):
            size = int(path[7:])
            self.respond(stream_id, 200, b"" if method == b"HEAD" else pattern(size), head=method == b"HEAD", length=size)
        elif path == b"/echo":
            self.respond(stream_id, 200, bytes(request["body"]))
        elif path == b"/barrier/16":
            self.barrier.append(stream_id)
            if len(self.barrier) == 1:
                self.barrier_timer = asyncio.get_running_loop().call_later(15, self.barrier_expired)
            if len(self.barrier) == 16:
                self.barrier_timer.cancel()
                for waiting in self.barrier:
                    self.respond(waiting, 200, b"16")
                self.barrier.clear()
        elif path == b"/trailers":
            body = pattern(1000)
            self.http.send_headers(stream_id, [(b":status", b"200"), (b"content-length", b"1000")])
            self.http.send_data(stream_id, body, end_stream=False)
            self.http.send_headers(stream_id, [(b"x-trailer", b"done")], end_stream=True)
        elif path == b"/uppercase":
            fields = [(b":status", b"200"), (b"X-Upper", b"invalid"), (b"content-length", b"0")]
            block = self.http._encode_headers(stream_id, fields)
            self._quic.send_stream_data(stream_id, encode_frame(FrameType.HEADERS, block), end_stream=True)
        elif path == b"/goaway":
            self.respond(stream_id, 200, b"ok")
            self.http.send_goaway()
            self.goaway_limit = self.http._sent_goaway_id
            self.stats["goaway_sent"] += 1
        else:
            self.respond(stream_id, 404, b"missing")
        self.transmit()


async def server_main(args):
    logger = QuicLogger() if args.qlog else None
    configuration = QuicConfiguration(is_client=False, alpn_protocols=["h3"], idle_timeout=120, quic_logger=logger)
    configuration.load_cert_chain(args.cert, args.key)
    stats = {"connections": 0, "requests": 0, "body_bytes_received": 0, "goaway_sent": 0, "after_goaway_streams": 0}
    peers = []
    def factory(quic, stream_handler=None):
        peer = ServerPeer(quic, stats=stats, stream_handler=stream_handler)
        peers.append(peer)
        return peer
    server = await serve("127.0.0.1", 0, configuration=configuration, create_protocol=factory)
    print(f"PORT {server._transport.get_extra_info('sockname')[1]}", flush=True)
    try:
        async with asyncio.timeout(600):
            while not Path(args.stop_file).exists():
                await asyncio.sleep(0.05)
    finally:
        server.close()
    if logger is not None:
        Path(args.qlog).write_text(json.dumps({"qlog": logger.to_dict(), "datagrams": [p.datagrams for p in peers]}))
    print("SERVER_STATS " + json.dumps(stats, sort_keys=True), flush=True)
    return 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--server", action="store_true")
    parser.add_argument("--port", type=int)
    parser.add_argument("--ca")
    parser.add_argument("--cases")
    parser.add_argument("--cert")
    parser.add_argument("--key")
    parser.add_argument("--stop-file")
    parser.add_argument("--qlog")
    options = parser.parse_args()
    if options.server:
        if not all((options.cert, options.key, options.stop_file)):
            parser.error("--server needs --cert, --key and --stop-file")
    elif not all((options.port, options.ca, options.cases)):
        parser.error("client mode needs --port, --ca and --cases")
    try:
        result = asyncio.run(server_main(options) if options.server else main(options))
        sys.exit(1 if result else 0)
    except (AssertionError, asyncio.TimeoutError, ConnectionError) as error:
        print(str(error), file=sys.stderr, flush=True)
        sys.exit(1)
