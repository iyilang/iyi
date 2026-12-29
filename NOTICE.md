# iyi

iyi is derived from the Crystal Programming Language: its compiler is the
Crystal compiler, translated into iyi, and its library (`iyi` and `std`) has
parts derived from Crystal's standard library.

Copyright 2012-2026 Manas Technology Solutions.

This product includes software developed at Manas Technology Solutions (<https://manas.tech/>).

Apache License v2.0 with Swift exception applies to all works unless specified
otherwise: see [LICENSE](LICENSE).

## Code from elsewhere

The compiler includes:

- [golang.org/x/mod v0.29.0](https://pkg.go.dev/golang.org/x/mod@v0.29.0/sumdb)
  (`mod/sumdb.iyi`), adapted from its note and transparency log packages.
  Copyright 2019 The Go Authors - [BSD-3][]. A release keeps the license in
  `GO_LICENSE`, beside this file.

The standard library (`std/math`) includes code derived from the following,
each with its notice beside the code:

- [Arm optimized-routines][] (`Math.exp`, `exp2`, `log`, `log2` and `pow`) -
  [MIT][]
- fdlibm, as glibc carries it (`Math.log10`, `expm1`, `log1p`, `sinh`, `cosh`,
  `tanh` and the Bessel functions) - Sun Microsystems' notice: "Permission to
  use, copy, modify, and distribute this software is freely granted, provided
  that this notice is preserved."
- [musl][] (`Math.fma`'s software arm) - [MIT][]
- [CORE-MATH][], as glibc 2.43 carries it and as published (`Math.erf`,
  `erfc`, `asinh`, `acosh`, `atanh`, `lgamma`, `tgamma`, `atan`, `asin`,
  `acos`, `sin`, `cos`, `tan`, `cbrt`, `hypot` and `atan2`) - [MIT][]

<!-- licenses -->
[BSD-3]: https://opensource.org/licenses/BSD-3-Clause
[MIT]: https://opensource.org/licenses/MIT
<!-- libraries -->
[Arm optimized-routines]: https://github.com/ARM-software/optimized-routines
[musl]: https://musl.libc.org/
[CORE-MATH]: https://core-math.gitlabpages.inria.fr/
