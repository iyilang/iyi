#!/usr/bin/env python3
"""Local HTTPS and CONNECT fixtures for the iyi-fetch contract gate."""
import argparse
import gzip
import http.server
import json
import os
import select
import socket
import socketserver
import ssl
import threading
import time
import urllib.parse
from pathlib import Path


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True
    def server_bind(self):
        self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.socket.bind(self.server_address)
        self.server_address = self.socket.getsockname()
        self.server_name, self.server_port = self.server_address


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.server.hits += 1
        path = urllib.parse.urlsplit(self.path)
        query = urllib.parse.parse_qs(path.query)
        route = path.path
        parts = route.strip("/").split("/")
        if parts[0] in ("bytes", "chunked", "gzip") and len(parts) == 2:
            route, query = "/" + parts[0], {"n": [parts[1]]}
        elif parts[0] == "drip" and len(parts) == 3:
            route, query = "/drip", {"gap_ms": [parts[1]], "count": [parts[2]]}
        elif route in ("/relative", "/absolute", "/downgrade"):
            target = {"/relative": "/ok",
                      "/absolute": "https://127.0.0.1:%d/ok" % self.server.good_port,
                      "/downgrade": "http://127.0.0.1:%d/ok" % self.server.plain_port}[route]
            route, query = "/redirect", {"to": [target]}
        elif route.startswith("/chain/"):
            remaining = int(parts[1])
            route, query = "/redirect", {"to": ["/chain/%d" % (remaining - 1) if remaining else "/ok"]}
        elif route in ("/empty-location", "/blank-location", "/ftp-location", "/file-location",
                       "/javascript-location", "/dot-location", "/long-location", "/redirect-body"):
            target = {
                "/empty-location": "",
                "/blank-location": "   ",
                "/ftp-location": "ftp://127.0.0.1/ok",
                "/file-location": "file:///tmp/ok",
                "/javascript-location": "javascript:alert(1)",
                "/dot-location": "/../../ok",
                "/long-location": "/" + "a" * 9000,
                "/redirect-body": "/ok",
            }[route]
            route, query = "/redirect-body" if route == "/redirect-body" else "/redirect", {"to": [target]}
        status, body, headers = 200, b"", {}
        if route == "/hits":
            body = str(self.server.hits - 1).encode()
        elif route == "/ok":
            body = b"ok"
        elif route == "/echo":
            body = ("UA=" + self.headers.get("User-Agent", "-") + "\nAE=" + self.headers.get("Accept-Encoding", "-") + "\nAUTH=" + self.headers.get("Authorization", "-") + "\n").encode()
        elif route.startswith(("/status/", "/fail/")):
            status = int(route.split("/")[2])
        elif route in ("/302", "/loop", "/redirect", "/redirect-body"):
            status = 302
            if route == "/loop":
                headers["Location"] = "/loop"
            elif route in ("/redirect", "/redirect-body"):
                headers["Location"] = query.get("to", [""])[0]
        elif route in ("/bytes", "/chunked", "/gzip"):
            body = b"x" * int(query.get("n", [0])[0])
            if route == "/gzip":
                body = gzip.compress(body)
                headers["Content-Encoding"] = "gzip"
        elif route == "/truncated":
            body = b"x" * 10
        elif route == "/drip":
            body = b"x" * int(query.get("count", [1])[0])
        elif route.startswith("/files/") and self.server.root:
            root = self.server.root.resolve()
            target = (root / urllib.parse.unquote(route[len('/files/'):])).resolve()
            if root not in target.parents or not target.is_file():
                status = 404
            else:
                body = target.read_bytes()
        else:
            status = 404
        self.send_response(status)
        for key, value in headers.items():
            self.send_header(key, value)
        if route == "/chunked":
            self.send_header("Transfer-Encoding", "chunked")
        else:
            self.send_header("Content-Length", str(1000 if route in ("/truncated", "/redirect-body") else len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        try:
            if route == "/chunked":
                self.wfile.write(("%x\r\n" % len(body)).encode() + body + b"\r\n0\r\n\r\n")
            elif route == "/drip":
                for byte in body:
                    self.wfile.write(bytes([byte]))
                    self.wfile.flush()
                    time.sleep(int(query.get("gap_ms", [0])[0]) / 1000)
            else:
                self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError, ssl.SSLError):
            pass
        self.close_connection = True


class Proxy(socketserver.StreamRequestHandler):
    def handle(self):
        line = self.rfile.readline(8192).decode("ascii", "replace").strip()
        parts = line.split()
        while self.rfile.readline(8192) not in (b"\r\n", b"\n", b""):
            pass
        if len(parts) != 3 or parts[0] != "CONNECT":
            return
        target = parts[1]
        with open(self.server.log, "a", encoding="utf-8") as log:
            log.write(target + "\n")
        if target.startswith("denied.test:"):
            self.wfile.write(b"HTTP/1.1 407 Proxy Authentication Required\r\nContent-Length: 0\r\n\r\n")
            return
        if target != "proxied.test:%d" % self.server.good_port:
            self.wfile.write(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n")
            return
        with socket.create_connection(("127.0.0.1", self.server.good_port)) as upstream:
            self.wfile.write(b"HTTP/1.1 200 Connection Established\r\n\r\n")
            self.wfile.flush()
            while True:
                ready, _, _ = select.select([self.connection, upstream], [], [], 30)
                if not ready:
                    break
                for source in ready:
                    data = source.recv(65536)
                    if not data:
                        return
                    (upstream if source is self.connection else self.connection).sendall(data)


class ProxyServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--certs", required=True)
    parser.add_argument("--root")
    args = parser.parse_args()
    certs = Path(args.certs)
    servers = {}
    for name in ("good", "wrong_host", "expired", "impostor", "tampered", "tls12", "plain"):
        server = Server(("127.0.0.1", 0), Handler)
        server.hits = 0
        server.root = Path(args.root) if args.root else None
        if name != "plain":
            context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            context.minimum_version = ssl.TLSVersion.TLSv1_2 if name == "tls12" else ssl.TLSVersion.TLSv1_3
            if name == "tls12":
                context.maximum_version = ssl.TLSVersion.TLSv1_2
            cert = {"wrong_host": "wrong-host", "tls12": "good"}.get(name, name)
            key = "good" if name == "tampered" else cert
            context.load_cert_chain(str(certs / (cert + ".pem")), str(certs / (key + ".key")))
            server.socket = context.wrap_socket(server.socket, server_side=True)
        servers[name] = server
    for server in servers.values():
        server.good_port = servers["good"].server_port
        server.plain_port = servers["plain"].server_port
    proxy = ProxyServer(("127.0.0.1", 0), Proxy)
    proxy.good_port = servers["good"].server_port
    proxy.log = str(certs / "proxy.log")
    servers["proxy"] = proxy
    for server in servers.values():
        threading.Thread(target=server.serve_forever, daemon=True).start()
    print(json.dumps({name: server.server_address[1] for name, server in servers.items()}), flush=True)
    threading.Event().wait()


if __name__ == "__main__":
    main()
