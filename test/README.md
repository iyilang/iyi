# Tests

Tests of iyi's behavior live here as named cases in `*_test.iyi` files.
Language behavior belongs under `language/`; fixtures belong beside the tests
that use them. Each module header matches its path without the extension.

Run `./bin/iyi test test/` to run this tree, or name a file to run it alone.
`make iyi_test` runs the same tests. `MOVED.tsv` records examples moved from
`spec/`, and the ledger check verifies them.
