#!/usr/bin/env python3
"""Test double for the gate's own self-test, never a production helper."""
import gzip
import http.client
import os
import socket
import ssl
import sys
import time
import urllib.parse

mode = os.environ.get('FETCH_DOUBLE_MODE', '')
if mode == 'always-zero':
    sys.exit(0)

def fail(code, message):
    print('iyi-fetch: ' + message, file=sys.stderr)
    sys.exit(code)

args = sys.argv[1:]
if args == ['--version']:
    print('iyi-fetch contract 1')
    sys.exit(0)
try:
    split = args.index('--')
    flags, urls = args[:split], args[split + 1:]
    if len(urls) != 1 or len(flags) != 12:
        raise ValueError()
    opts = dict(zip(flags[::2], flags[1::2]))
    if set(opts) != {'--contract', '--output', '--max-bytes', '--idle-timeout-ms', '--deadline-ms', '--user-agent'} or opts['--contract'] != '1':
        raise ValueError()
    url = urllib.parse.urlsplit(urls[0])
    if url.scheme != 'https' or not url.hostname or url.username or url.password or url.query or url.fragment or any(ord(c) < 32 or ord(c) == 127 for c in opts['--user-agent']):
        raise ValueError()
    cap, idle, deadline = int(opts['--max-bytes']), int(opts['--idle-timeout-ms']) / 1000, int(opts['--deadline-ms']) / 1000
except (ValueError, IndexError):
    fail(64, 'invalid arguments')

start = time.monotonic()
try:
    for hop in range(11):
        remaining = deadline - (time.monotonic() - start)
        if remaining <= 0:
            raise TimeoutError('deadline exceeded')
        url = urllib.parse.urlsplit(urls[0])
        if url.scheme != 'https' and mode != 'downgrade':
            raise ValueError('redirect must use https')
        proxy = os.environ.get('https_proxy') or os.environ.get('HTTPS_PROXY')
        if url.hostname in ('127.0.0.1', 'localhost'):
            proxy = None
        ctx = ssl.create_default_context()
        ctx.minimum_version = ssl.TLSVersion.TLSv1_3
        timeout = min(idle, remaining)
        if proxy:
            p = urllib.parse.urlsplit(proxy)
            if p.scheme != 'http':
                raise ValueError('unsupported proxy scheme')
            conn = http.client.HTTPSConnection(p.hostname, p.port, timeout=timeout, context=ctx)
            conn.set_tunnel(url.hostname, url.port or 443)
        elif url.scheme == 'http':
            conn = http.client.HTTPConnection(url.hostname, url.port, timeout=timeout)
        else:
            conn = http.client.HTTPSConnection(url.hostname, url.port, timeout=timeout, context=ctx)
        conn.putrequest('GET', url.path or '/', skip_accept_encoding=True)
        conn.putheader('User-Agent', opts['--user-agent'])
        conn.putheader('Accept-Encoding', 'gzip, deflate, zstd')
        conn.putheader('Connection', 'close')
        conn.endheaders()
        response = conn.getresponse()
        if response.status in (301, 302, 303, 307, 308) and response.getheader('Location'):
            if hop == 10:
                raise ValueError('too many redirects')
            urls[0] = urllib.parse.urljoin(urls[0], response.getheader('Location'))
            conn.close()
            continue
        if response.status != 200:
            print(response.status)
            fail(1, 'HTTP status ' + str(response.status))
        length = response.getheader('Content-Length')
        encoding = response.getheader('Content-Encoding')
        if encoding not in (None, 'identity', 'gzip'):
            raise ValueError('unsupported encoding')
        if mode != 'no-cap' and not encoding and length and int(length) > cap:
            fail(3, 'body exceeds cap')
        reader = gzip.GzipFile(fileobj=response) if encoding == 'gzip' else response
        chunks = []
        total = 0
        while True:
            remaining = deadline - (time.monotonic() - start)
            if remaining <= 0:
                raise TimeoutError('deadline exceeded')
            if conn.sock:
                conn.sock.settimeout(min(idle, remaining))
            chunk = reader.read1(4096) if hasattr(reader, 'read1') else reader.read(4096)
            if not chunk:
                break
            total += len(chunk)
            if mode != 'no-cap' and total > cap:
                fail(3, 'body exceeds cap')
            chunks.append(chunk)
        if length and not encoding and total != int(length):
            raise ValueError('truncated body')
        with open(opts['--output'], 'wb') as out:
            for chunk in chunks:
                out.write(chunk)
        print('200')
        sys.exit(0)
    raise ValueError('too many redirects')
except Exception as exc:
    try:
        os.unlink(opts['--output'])
    except FileNotFoundError:
        pass
    fail(2, str(exc).replace('\n', ' '))
