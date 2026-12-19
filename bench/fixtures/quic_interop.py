import random
import subprocess
import sys
from aioquic.quic.crypto import CryptoContext
from aioquic.tls import CipherSuite

p = subprocess.Popen([sys.argv[1]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)

def call(*words):
    p.stdin.write(' '.join(map(str, words)) + '\n')
    p.stdin.flush()
    answer = p.stdout.readline().strip()
    if not answer:
        raise AssertionError('iyi peer stopped')
    return answer

rng = random.Random(9001)
count = 0
try:
    for suite in (CipherSuite.TLS_AES_128_GCM_SHA256, CipherSuite.TLS_AES_256_GCM_SHA384, CipherSuite.TLS_CHACHA20_POLY1305_SHA256):
        for long_header in (False, True):
            for width in range(1, 5):
                for i in range(20):
                    secret = rng.randbytes(48 if suite == CipherSuite.TLS_AES_256_GCM_SHA384 else 32)
                    number = 100000 + i * 100 + width
                    prefix = bytes([(0xc0 if long_header else 0x40) | (width - 1)]) + rng.randbytes(8)
                    truncated = number % (1 << (8 * width))
                    header = prefix + truncated.to_bytes(width, 'big')
                    payload = rng.randbytes(8 + i)
                    peer = CryptoContext()
                    peer.setup(cipher_suite=suite, secret=secret, version=1)
                    packet = peer.encrypt_packet(header, payload, number)
                    result = call('seal', int(suite), secret.hex(), header.hex(), payload.hex(), len(prefix), number)
                    assert bytes.fromhex(result) == packet, (suite, long_header, width, i)
                    result = call('open', int(suite), secret.hex(), packet.hex(), len(prefix), number - 1).split()
                    assert result == [str(number), header.hex(), payload.hex()], (suite, long_header, width, i, result)
                    bad = bytearray(packet)
                    bad[-1] ^= 1
                    assert call('open', int(suite), secret.hex(), bad.hex(), len(prefix), number - 1) == 'ERR'
                    count += 1
finally:
    p.stdin.close()
    status = p.wait(timeout=10)
    if status:
        raise SystemExit(f'iyi peer exited {status}')
print(f'aioquic {count} packets: 3 ciphers, long and short headers, packet numbers of 1 to 4 bytes, and altered tags')
