# Documenting the standard library

The doc comments in `src/std` are the standard library's reference. `iyi doc
std/json` prints them in a terminal, `iyi mod context` hands them to an agent
grounding an edit, and iyi.dev renders them as the library's pages. One text,
three readers, and all three are *callers*: someone who wants to use the
module, not someone who maintains it.

`bench/std_docs.py` holds every module to this page:

    python3 bench/std_docs.py std/json         # one module: coverage, lint, examples
    python3 bench/std_docs.py --list std/json  # every item without a doc comment
    python3 bench/std_docs.py --anchors std/x  # the strings the exercises patch are intact
    python3 bench/std_docs.py                  # the whole library, as CI runs it

## What is documented

Everything `iyi doc` prints, and the module itself:

* **The module.** The comment above the `module` line is its overview, the
  first thing a reader sees. It says what the module is for, shows it in use,
  and points at the names a reader reaches for first.
* **Every item.** A `pub` function or macro, a `pub` type and every type
  nested in it, every method `iyi doc` lists (protected ones too, and the
  methods of an `impl`), and every method the module adds to a type it does
  not own (`class ::Set(T)` in std/set). Generated methods are documented in
  the macro that writes them: the comment goes directly above the `def`
  inside the `{% for %}`, so every expansion carries it.

A doc comment is the contiguous block of `#` lines directly above the
declaration. A blank line between them detaches it.

## The module overview

In this order, each part as long as it needs to be and no longer:

1. **One sentence** saying what the module does, in the reader's terms. This
   sentence is the module's summary in every listing.
2. **An example** that a reader can copy into a file and run: the imports it
   needs, the common case, its results as `# =>` lines.
3. **The names to reach for**: the main types and functions, as a list, each
   with a few words. A reader scans this to find their entry point.
4. **How it fails**: which calls answer an error value (an error union, or
   nil from a `?` form) and which panic, and what the reader is expected to
   do about each. iyi has no exceptions: an error is a value the caller
   handles, a panic ends the task. Never write "raises".
5. **What it does not do** or what to use instead, where a reader would
   otherwise go looking (`std/json` does not stream; `std/csv` does not guess
   a dialect), and the standards it implements (`RFC 8259`).

## An item

    # Parses *input* as one JSON document.
    #
    # Numbers without a fraction or exponent become integers, the others
    # `Float64`; object keys keep the order they were written in. Panics with
    # the line and column of the first byte that is not JSON: for input that
    # comes from outside the program, use `JSON.parse?`, which answers nil.
    #
    # ```iyi
    # import std/json::{JSON}
    #
    # JSON.parse(%({"a": [1, 2.5]}))["a"][1].as_f # => 2.5
    # JSON.parse?("[1,")                           # => nil
    # ```
    def self.parse(input : String) : Any

* **The first sentence is the summary**, on its own line or ending the first
  paragraph: what the item does or is, in the third person present ("Parses",
  "Returns", "Adds"), or a noun phrase for a type or an accessor ("The byte
  at *index*.", "A set of unique values kept in insertion order."). It must
  make sense alone: listings show nothing else.
* **Then what a caller needs and the signature does not say**: what each
  argument means where its name does not say it (*text*, in asterisks); what
  comes back and when each member of a union comes back; what panics and
  on what input; edge cases (empty, zero, negative, nil, out of
  range, the end of the input); whether the receiver changes; ordering;
  cost when it is not what a reader would guess (`O(n)` for a lookup on a
  list).
* **An example** for every type, every module-level function, and every
  method whose behaviour is not obvious from its name and signature. An
  accessor (`def size : Int32` on a collection) or an operator whose meaning
  is the usual one does not need one; a parser, a formatter, anything with
  options or edge cases does.
* **See also** the alternatives a reader should know about: the `?` form
  that answers nil, the mutating twin, the faster variant.

Write for someone who knows programming and does not know iyi's internals.
A comparison with Crystal's library, for someone porting from it, names
Crystal only where `bench/identity_floor.py` allows the line; elsewhere the
house term is "the other library".
Plain words, short sentences, no history. "Answers" and "returns" are both
fine; pick one per module. British spelling, as the rest of the repository.

## Markup

Only what the terminal, the agent and the site all read the same way:

* paragraphs, separated by a `#` line;
* lists, `* item` or `- item`, continued with two spaces of indent;
* `code` in backticks: names, literals, expressions;
* *argument* in single asterisks, for the item's own parameters;
* fenced code, ```` ```iyi ```` for examples, plain ```` ``` ```` for text that is
  not iyi (output, a protocol exchange, a grammar).

No headings, tables, links or HTML. Indented code (four spaces) renders as
code but is not checked, so iyi in a doc comment is always fenced.

## Examples

Every ```` ```iyi ```` block is compiled and run by `bench/std_docs.py`, and every
line written

    expression # => value

is checked: `expression.inspect` must equal `value` exactly. So `value` is
written as `inspect` writes it: `"text"` with its quotes, `[1, 2]`, `nil`,
`1.5`, `{"k" => 2}`, `Set{1, 2}`. A line `name = expression # => value`
assigns, then checks `name`.

* **A block is a whole program**, minus the `module` line the gate supplies:
  it writes its own imports, so a reader can copy it. Imports go at the top
  of the block.
* **Blocks do not share names.** Each is compiled as a module of its own; a
  name defined in one block is not seen by the next.
* **Deterministic.** Nothing that depends on the clock, randomness, the
  network, the machine or the environment is checked with `# =>`. A block
  that needs a server, a socket, a real file system or a sleep is fenced
  ```` ```iyi compile ````: it is type-checked and not run. Prefer a run block
  that works on a value in memory (an `IO::Memory`, a string) to a compile
  block that works on the world.
* **Show the result, not a print.** `format(1.5) # => "1.50"` is checked;
  `puts format(1.5)` only runs.
* **Short.** An example shows one thing; the overview's may show several.

## Maintainers' notes

Why the code is the way it is - the bug a check prevents, the measurement
that chose an algorithm, the SPEC.md section a rule comes from, what another
library does differently - is worth keeping and is not the reader's. It goes
in an ordinary comment directly above the doc comment, with a blank line
between them, where the next person to change the code reads it and no
reader of the reference does:

    # splitmix64's finaliser on each member before a wrapping sum: summed
    # raw, {1, 4} and {2, 3} were one key, and ...

    # A hash code that agrees with `==`: equal sets hash alike whatever their
    # order, so a set can be a `Hash` key.
    def hash : Int32

A note about one line of the body may go beside that line instead. When an
item's comment mixes the two, the reader's half stays above the `def` and
the maintainers' half moves, unchanged. Nothing is deleted in the move, and
no line of code changes: the exercises in `bench/` prove their checks bite by
patching the library's text (`src.replace('old', 'new')`), and a note moved
into the middle of `old` leaves a patch that no longer applies.
`python3 bench/std_docs.py --anchors std/x` finds every such string in a
second, against `origin/master`.

The gate refuses, in a doc comment: `SPEC.md` and the other design
documents, their section numbers (`III.4.6`) and rules (`R-2`), a path in the
repository (`src/...`, `bench/...`), an `iyi:` note, a divider line (`──`,
`----`), and `TODO`/`FIXME`.

## Accuracy

A doc comment is a promise. Every sentence is checked against the code it
sits on, and every example runs. Where the code does something the doc would
have to call surprising, say so plainly; where it looks like a bug, document
what it does today and report it rather than describing what it should do.
