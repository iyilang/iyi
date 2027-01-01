#!/usr/bin/env python3
"""Drive the iyi QPACK peer against pylsqpack without a network service."""

import random
import subprocess
import sys

import pylsqpack


def token(data):
    return data.hex() if data else "-"


def untoken(text):
    return bytes.fromhex(text) if text != "-" else b""


class Peer:
    def __init__(self, executable):
        self.process = subprocess.Popen(
            [executable], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            text=True, bufsize=1,
        )

    def call(self, *args):
        self.process.stdin.write(" ".join(map(str, args)) + "\n")
        self.process.stdin.flush()
        response = self.process.stdout.readline()
        if not response:
            raise AssertionError("iyi peer exited while handling " + str(args[:2]))
        words = response.strip().split(" ")
        if words[0] == "ERR":
            raise AssertionError("iyi peer rejected input: " + response.strip())
        return words

    def close(self):
        self.process.stdin.close()
        status = self.process.wait(timeout=10)
        if status:
            raise AssertionError(f"iyi peer exited {status}")


def fields(words, at):
    count = int(words[at])
    at += 1
    result = []
    for _ in range(count):
        result.append((untoken(words[at]), untoken(words[at + 1])))
        at += 3  # the third word preserves the QPACK N bit
    return result, at


def commands(peer, stream, headers, sensitive=False):
    words = ["encode", stream]
    for i, (name, value) in enumerate(headers):
        words.extend((token(name), token(value), int(sensitive and i == len(headers) - 1)))
    answer = peer.call(*words)
    assert answer[0] == "E", answer
    return untoken(answer[1]), untoken(answer[2])


def feed_iyi(peer, instructions, reference, expected_stream, expected_headers):
    """Feed one byte at a time and collect any previously blocked section."""
    decoded = False
    for b in instructions:
        words = peer.call("feed", bytes([b]).hex())
        assert words[0] == "F", words
        feedback = untoken(words[1])
        if feedback:
            reference.feed_decoder(feedback)
        at = 3
        for _ in range(int(words[2])):
            stream = int(words[at])
            got, at = fields(words, at + 1)
            assert stream == expected_stream and not decoded, (stream, expected_stream)
            assert got == expected_headers, (got, expected_headers)
            decoded = True
        assert at == len(words), words
    return decoded


def to_iyi(peer, reference, stream, headers, counters):
    instructions, section = reference.encode(stream, headers)
    if section[0] != 0:
        counters["pylsqpack_dynamic"] += 1
    words = peer.call("section", stream, token(section))
    if words[0] == "B":
        counters["iyi_blocked"] += 1
        feedback = untoken(words[2])
        decoded = False
    else:
        assert words[0] == "H", words
        feedback = untoken(words[1])
        got, at = fields(words, 2)
        assert at == len(words) and got == headers, (got, headers)
        decoded = True
    if feedback:
        reference.feed_decoder(feedback)
    resumed = feed_iyi(peer, instructions, reference, stream, headers)
    assert not (decoded and resumed), "section delivered twice"
    assert decoded or resumed, "blocked iyi section did not resume"


def to_pylsqpack(peer, reference, stream, headers, counters):
    instructions, section = commands(peer, stream, headers, sensitive=True)
    if section[0] != 0:
        counters["iyi_dynamic"] += 1
    blocked = False
    try:
        feedback, decoded = reference.feed_header(stream, section)
        assert decoded == headers, (decoded, headers)
    except pylsqpack.StreamBlocked:
        counters["pylsqpack_blocked"] += 1
        blocked = True
        feedback = b""
    if feedback:
        assert peer.call("ack", token(feedback)) == ["A"]
    resumed = False
    for b in instructions:
        for ready in reference.feed_encoder(bytes([b])):
            assert blocked and ready == stream and not resumed, (ready, stream)
            feedback, decoded = reference.resume_header(ready)
            assert decoded == headers, (decoded, headers)
            if feedback:
                assert peer.call("ack", token(feedback)) == ["A"]
            resumed = True
    assert not blocked or resumed, "blocked pylsqpack section did not resume"


def headers_for(i, random_source):
    value = bytes(random_source.randrange(256) for _ in range(i % 13))
    return [
        (b":method", b"GET"),
        (b":scheme", b"https"),
        (b":path", f"/products/{i % 5}".encode()),
        (b"content-type", b"application/json"),
        (b"x-product", f"sku-{i % 9}".encode()),
        (b"x-binary", value),
    ]


def exercise(executable):
    peer = Peer(executable)
    counters = {key: 0 for key in (
        "iyi_dynamic", "pylsqpack_dynamic", "iyi_blocked", "pylsqpack_blocked"
    )}
    checked = 0
    try:
        assert peer.call("reset", 0, 0, 0) == ["R", "-"]
        static_reference = pylsqpack.Decoder(0, 0)
        for index in range(99):
            # Indexed field line, static table, six-bit integer prefix.
            encoded = bytes([0xc0 + index]) if index < 63 else bytes([0xff, index - 63])
            section = b"\x00\x00" + encoded
            _, expected = static_reference.feed_header(index * 4, section)
            answer = peer.call("section", index * 4, section.hex())
            assert answer[0:2] == ["H", "-"], answer
            actual, at = fields(answer, 2)
            assert at == len(answer) and actual == expected, (index, actual, expected)
            instructions, encoded_section = commands(peer, index * 4 + 1, expected)
            assert not instructions, (index, instructions)
            _, encoded_result = static_reference.feed_header(index * 4 + 1, encoded_section)
            assert encoded_result == expected, (index, encoded_result, expected)
        print("pylsqpack: all 99 static entries match")
        for capacity, blocked in ((0, 0), (256, 0), (256, 4), (4096, 4)):
            for huffman in (False, True):
                answer = peer.call("reset", capacity, blocked, int(huffman))
                assert answer[0] == "R", answer
                reference_decoder = pylsqpack.Decoder(capacity, blocked)
                initial = untoken(answer[1])
                if initial:
                    assert not reference_decoder.feed_encoder(initial)
                reference_encoder = pylsqpack.Encoder()
                initial = reference_encoder.apply_settings(capacity, blocked)
                assert not feed_iyi(peer, initial, reference_encoder, 0, [])
                random_source = random.Random(20261205)
                for i in range(40):
                    headers = headers_for(i, random_source)
                    to_iyi(peer, reference_encoder, i * 4, headers, counters)
                    to_pylsqpack(peer, reference_decoder, i * 4, headers, counters)
                    checked += 2
    finally:
        peer.close()
    assert counters["iyi_dynamic"] > 0, counters
    assert counters["pylsqpack_dynamic"] > 0, counters
    assert counters["iyi_blocked"] > 0, counters
    assert counters["pylsqpack_blocked"] > 0, counters
    print(f"pylsqpack {pylsqpack.__version__}: {checked} field sections, " +
          ", ".join(f"{key}={value}" for key, value in counters.items()))


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("usage: qpack_interop.py IYI_PEER")
    exercise(sys.argv[1])
