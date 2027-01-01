# The standard library

The prelude needs no import: numbers, `Bool`, `Char`, `String`, `Array`,
`Hash`, `Set`, `Range`, `Tuple`, `Channel`, `group`, `Atomic`, `puts` and the
test calls. Everything else is a `std/` module you import:

```iyi
import std/json::{JSON}

JSON.parse(%({"n": 3}))["n"].as_i64   # => 3
```

`iyi doc std/NAME` prints a module's signatures and docs; `iyi doc String`
prints a prelude type's.

## Text and data

| Module | For |
| --- | --- |
| `std/text` | stripping, splitting, searching, `gsub`, `tr` |
| `std/format` | `sprintf`, `printf`, `String#%` |
| `std/regex` | regular expressions, linear time |
| `std/json`, `std/yaml`, `std/toml`, `std/csv`, `std/ini`, `std/xml` | formats |
| `std/string_scanner`, `std/shlex`, `std/unicode`, `std/levenshtein` | parsing and text tools |
| `std/base64`, `std/base32`, `std/html`, `std/html5_entities`, `std/uri`, `std/idna` | encodings |
| `std/eiy` | templates compiled in |
| `std/number_format`, `std/semantic_version`, `std/uuid`, `std/colorize` | small formats |

## Collections and numbers

| Module | For |
| --- | --- |
| `std/enumerable`, `std/iterator`, `std/indexable`, `std/traits` | collection traits |
| `std/set`, `std/deque`, `std/heap`, `std/list`, `std/bit_array`, `std/slice`, `std/static_array` | more containers |
| `std/tuple`, `std/named_tuple`, `std/string_pool`, `std/symbol` | more of the prelude's types |
| `std/int`, `std/float`, `std/number`, `std/bool`, `std/enum`, `std/steppable` | the rest of the primitives |
| `std/big`, `std/complex`, `std/math`, `std/random` | numbers |

## System

| Module | For |
| --- | --- |
| `std/file`, `std/dir`, `std/file_utils`, `std/path`, `std/io` | files and streams |
| `std/tar`, `std/zip`, `std/compress`, `std/bzip2`, `std/xz`, `std/zstd` | archives and compression |
| `std/process`, `std/signal`, `std/env`, `std/system`, `std/user`, `std/term`, `std/errno` | the machine |
| `std/time`, `std/log`, `std/option_parser`, `std/kernel`, `std/benchmark` | programs |
| `std/png` | images |

## Concurrency and memory

| Module | For |
| --- | --- |
| `std/parallel` | map, sum and reduce across every core |
| `std/mutex`, `std/atomic`, `std/unit`, `std/shared_proc`, `std/lazy` | shared state |
| `std/gc`, `std/weak_ref`, `std/box`, `std/reference_storage`, `std/annotations`, `std/derives` | memory and compile time |
| `std/region` | raw bytes, bump-allocated and freed all at once; `@[Unsafe]` |
| `std/debug`, `std/observe` | backtraces with lines; test receipts |
| `std/property`, `std/budget` | property tests; a bound on what a block allocates |

## Network

| Module | For |
| --- | --- |
| `std/http`, `std/router`, `std/fileserver`, `std/cookie`, `std/sse`, `std/websocket` | web servers and clients |
| `std/socket`, `std/udp`, `std/dns`, `std/secure_dns`, `std/netip`, `std/http_proxy` | sockets and names |
| `std/smtp`, `std/mail`, `std/mime`, `std/hpack`, `std/capsule` | mail and protocol pieces |
| `std/http3`, `std/http3_session`, `std/http3_frame`, `std/qpack`, `std/alt_svc`, `std/alt_svc_client` | HTTP/3, and how a client finds it |
| `std/quic`, `std/quic_core`, `std/quic_stream`, `std/quic_packet`, `std/quic_params`, `std/quic_recovery`, `std/quic_endpoint` | QUIC |

## Cryptography and TLS

| Module | For |
| --- | --- |
| `std/digest`, `std/crypto`, `std/aead`, `std/password`, `std/otp` | hashing and encryption |
| `std/curve25519`, `std/ecdsa`, `std/p256`, `std/p384`, `std/rsa`, `std/mlkem`, `std/mldsa`, `std/hpke` | keys and signatures |
| `std/tls`, `std/x509`, `std/mtc`, `std/asn1`, `std/ocsp`, `std/system_roots`, `std/acme`, `std/autocert` | certificates and TLS |

`std/tls` has not been audited.
