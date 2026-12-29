# What only this repository holds

[NOTICE.md](NOTICE.md) covers what a release ships, and every package carries
it. This file covers the rest of the repository and is in no package.

Please see [REUSE.toml](REUSE.toml) and [LICENSE](LICENSE) for additional
copyright and licensing information.

- A shard installed into `/lib/` carries its own licence. See
  [REUSE.toml](REUSE.toml) for details. iyi vendors none: `markd` and
  `sanitize` went with the documentation generator, `reply` with the
  interpreter.

## The compiler written in Crystal

iyi's compiler (`src/compiler/**/*.iyi`) links none of the libraries below. They
belong to the compiler written in Crystal (`src/compiler/**/*.cr`) and to
Crystal's standard library, which are in this repository and in no release since
0.23.0.

## External libraries information

Crystal compiler links the following libraries, which have their own license:

- [LLVM][] - [Apache-2.0 with LLVM exceptions][]
- [PCRE or PCRE2][] - [BSD-3][]
- [libevent2][] - [BSD-3][]
- [libiconv][] - [LGPLv3][]
- [bdwgc][] - [MIT][]

Crystal compiler calls the following tools as external process on compiling, which have their own license:

- [pkg-config](https://www.freedesktop.org/wiki/Software/pkg-config/) - [GPLv3]

Crystal standard library uses the following libraries, which have their own licenses:

- [LLVM][] - [Apache-2.0 with LLVM exceptions][]
- [PCRE or PCRE2][] - [BSD-3][]
- [libevent2][] - [BSD-3][]
- [libiconv][] - [LGPLv3][]
- [bdwgc][] - [MIT][]
- [Zlib][] - [Zlib][Zlib-license]
- [OpenSSL][] - [Apache-2.0][]
- [Libxml2][] - [MIT][]
- [LibYAML][] - [MIT][]
- [readline][] - [GPLv3][]
- [GMP][] - [LGPLv3][]

The compiler written in Crystal also includes golang.org/x/mod's note and
transparency log packages (`client.cr`, `note.cr` and `tlog.cr` in
`src/compiler/iyi/mod/sumdb`), Copyright 2019 The Go Authors - [BSD-3][]; the
license is beside them.

## Benches and compiler specs

Ports and oracles:

- [crystal-metric][] (`bench/metric/`) - [MIT][]
- `bench/libm_oracle/` holds the math code `std/math` is derived from, as
  published, with its own headers (see [NOTICE.md](NOTICE.md))

Vendored test vectors:

- [NIST's ACVP-Server][] (`bench/std_mlkem_fixture/`, ML-KEM-768 vectors,
  a subset) - NIST's notice for NIST-developed software, kept whole with
  the source and what was changed in `bench/std_mlkem_fixture/NOTICE`
- [the CFRG's HPKE draft repository][] (`bench/std_hpke_fixture/`, RFC
  9180's test vectors, a subset) - Contributions to the IETF Standards
  Process under BCP 78 and the IETF Trust Legal Provisions, code
  components under the Simplified BSD License; the source, its terms and
  what was changed are in `bench/std_hpke_fixture/NOTICE`
- [Wycheproof Ed25519 vectors](https://github.com/C2SP/wycheproof/tree/65ca494727a52944c204441c860b039e6786b99b/testvectors_v1)
  (`spec/compiler/fixtures/sumdb/wycheproof_ed25519.json`) - Copyright Google
  LLC, [Apache-2.0][].

<!-- licenses -->
[Apache-2.0]: https://www.openssl.org/source/apache-license-2.0.txt
[Apache-2.0 with LLVM exceptions]: https://raw.githubusercontent.com/llvm/llvm-project/main/llvm/LICENSE.TXT
[BSD-3]: https://opensource.org/licenses/BSD-3-Clause
[GPLv3]: https://www.gnu.org/licenses/gpl-3.0.en.html
[LGPLv3]: https://www.gnu.org/licenses/lgpl-3.0.en.html
[MIT]: https://opensource.org/licenses/MIT
[Zlib-license]: https://opensource.org/licenses/Zlib
<!-- libraries -->
[crystal-metric]: https://github.com/kostya/crystal-metric
[NIST's ACVP-Server]: https://github.com/usnistgov/ACVP-Server
[the CFRG's HPKE draft repository]: https://github.com/cfrg/draft-irtf-cfrg-hpke
[bdwgc]: http://www.hboehm.info/gc/
[GMP]: https://gmplib.org/
[libevent2]: http://libevent.org/
[libiconv]: https://www.gnu.org/software/libiconv/
[Libxml2]: http://xmlsoft.org/
[LibYAML]: http://pyyaml.org/wiki/LibYAML
[LLVM]: http://llvm.org/
[OpenSSL]: https://www.openssl.org/
[PCRE or PCRE2]: http://pcre.org/
[readline]: https://tiswww.case.edu/php/chet/readline/rltop.html
[Zlib]: http://www.zlib.net/
