#!/usr/bin/env bash
# Fails when the port writes a module's artifact another way than the hosted compiler does, or cannot read one.
#
# `--emit-iyimod` writes what a consumer compiles against instead of a module's source: its surface, the bodies that travel,
# where each node of them was written, what its functions reach and the hashes a stale artifact is known by. For every module
# of std and of a program of its own (bench/fixtures/artifact), a build that generates no code writes the same bytes under
# both compilers, but for the numbers of the temporaries in some modules' bodies and what the hosted compiler writes wrong
# (bench/selfhost_artifact_compare.py). Then each reads the other's: the program checks against them with no source of its
# modules there, and an error is told alike.
#
# A build that generates code differs, because the hosted compiler puts the module's machine code in the file and the port
# has none that another program could link: it holds the bodies that machine code would answer for, in a section hosted goes
# past. The program builds from such artifacts alone and runs as it does from source, hosted refuses to link one by name, and
# the port refuses to link hosted's. The samples and the declarations of bench/samples_roundtrip.sh, which the hosted compiler
# runs in a job of its own, are built twice here too: from source, and from artifacts with every module's source gone.
#
#   bash bench/selfhost_artifact_exercise.sh
set -uo pipefail
status=0
REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$REPO" || exit 1
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if [ "$HOST_OS" != linux ]; then
  host_limited "the hosted compiler names a Mac's and Windows' target by its SDK's version, which the port's triple has none of, so neither reads the other's artifacts there"
  echo "ALL SELFHOST ARTIFACT CHECKS PASSED"
  exit 0
fi
if [ -z "$PY" ]; then
  echo "  FAILED: a functional Python interpreter is required" >&2
  exit 1
fi
. "$REPO/bench/lib/mutation.sh"
export IYI_PATH="$REPO/src"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export IYI_CACHE_DIR="${IYI_CACHE_DIR:-$WORK/cache}"
ENTRY="$REPO/src/compiler/stage1.iyi"
HOSTED="$REPO/bin/iyi"
PORT="$WORK/stage1"
FIXTURE="$REPO/bench/fixtures/artifact"
TRIPLE="$HOST_ARCH-unknown-linux-gnu"
[ "$HOST_ARCH" = arm64 ] && TRIPLE=aarch64-unknown-linux-gnu
MUTATIONS_RUN=0

fail() {
  echo "  FAILED: $*"
  status=1
}

compare() {
  "$PY" "$REPO/bench/selfhost_artifact_compare.py" "$@"
}

# emit COMPILER DIR ENTRY: the artifacts of what ENTRY imports, from a build that generates no code.
emit() {
  rm -rf "$2"
  IYI_COMPILER_THREADS=1 "$1" build --target "$TRIPLE" --no-codegen --emit-iyimod "$2" "$3"
}

# alike LABEL ARGS...: both compilers run ARGS here and say the same.
alike() {
  local label="$1"
  shift
  "$HOSTED" "$@" >"$WORK/said.hosted" 2>&1
  echo "status $?" >>"$WORK/said.hosted"
  "$PORT" "$@" >"$WORK/said.port" 2>&1
  echo "status $?" >>"$WORK/said.port"
  if cmp -s "$WORK/said.hosted" "$WORK/said.port"; then
    echo "  $label: alike"
  else
    fail "$label"
    diff "$WORK/said.hosted" "$WORK/said.port" | head -20
  fi
}

echo "== 1. Building stage one"
if ! "$HOSTED" build -o "$PORT" "$ENTRY" >"$WORK/build.log" 2>&1; then
  echo "  FAILED: stage one did not build"
  cat "$WORK/build.log"
  exit 1
fi

echo
echo "== 2. Every std module's artifact under both compilers"
std_entry() {
  find "$REPO/src/std" -name '*.iyi' | LC_ALL=C sort | while read -r file; do
    local path="${file#"$REPO/src/"}"
    path="${path%.iyi}"
    grep -q "^module $path\$" "$file" && echo "import $path"
  done
}
std_entry >"$WORK/all.iyi"
if emit "$HOSTED" "$WORK/std.hosted" "$WORK/all.iyi" && emit "$PORT" "$WORK/std.port" "$WORK/all.iyi"; then
  compare --temporaries --mended -v "$WORK/std.hosted" "$WORK/std.port" || fail "a std module's artifact is not the hosted compiler's"
else
  fail "std was not described"
fi

echo
echo "== 3. A program's modules, written and read by both"
cp -R "$FIXTURE" "$WORK/whole"
cd "$WORK/whole" || exit 1
emit "$HOSTED" "$WORK/hosted" app/main.iyi && emit "$PORT" "$WORK/port" app/main.iyi || fail "the program was not described"
compare --mended -v "$WORK/hosted" "$WORK/port" || fail "the program's artifacts are not the hosted compiler's"
cd pack || exit 1
emit "$HOSTED" "$WORK/pack.hosted" solo.iyi && emit "$PORT" "$WORK/pack.port" solo.iyi || fail "the package was not described"
compare -v "$WORK/pack.hosted" "$WORK/pack.port" || fail "the package's artifact is not the hosted compiler's"
cd ..
"$PORT" build -o "$WORK/from_source" app/main.iyi || fail "the program did not build from source"
"$WORK/from_source" >"$WORK/expected"
# Its own program: the lowered body names temporaries, which the two compilers number apart.
"$PORT" build -o "$WORK/from_source" app/leaves.iyi || fail "the program with cleanups did not build from source"
"$WORK/from_source" >"$WORK/left"
"$PORT" build -o "$WORK/from_source" app/scoped.iyi || fail "the program whose types import did not build from source"
"$WORK/from_source" >"$WORK/scoped"
printf 'scope\nscope, scope in, scope, scopes\n' | diff "$WORK/scoped" - || fail "what a type imports for itself, from source"
"$PORT" build -o "$WORK/from_source" app/mixed.iyi || fail "the program whose types include modules did not build from source"
"$WORK/from_source" >"$WORK/mixed"
printf 'true\nfalse\nworded\nworded [4] true\nlate\nlate late far early kind Int32 early\ntooled 5 tool\ntooled s tool\ncounted 5 lent\nfile 3 hook file again\n' | diff "$WORK/mixed" - || fail "the modules an exported type includes, from source"
"$PORT" build -o "$WORK/from_source" app/keeps.iyi || fail "the program whose module keeps traits to itself did not build from source"
"$WORK/from_source" >"$WORK/keeps"
printf 'saytag!\nx 7 9 saytag!\n3 7 9 saytag!\ninside\n' | diff "$WORK/keeps" - || fail "the traits a module keeps to itself, from source"
emit "$HOSTED" "$WORK/hosted.left" app/leaves.iyi || fail "the program with cleanups was not described"
"$PORT" build -o "$WORK/from_source" app/ordered.iyi || fail "the program with overloads did not build from source"
"$WORK/from_source" >"$WORK/ordered"
printf 'square\nshape\nsquare\nsquare\nsquare\n' | diff "$WORK/ordered" - || fail "which overload is called, from source"
"$PORT" build -o "$WORK/from_source" app/written.iyi || fail "the program whose library writes its names did not build from source"
"$WORK/from_source" >"$WORK/written"
printf 'App::WrittenKinds::Status\nLive\nApp::Posted::Hidden\nUnseen\nInt32\n16\nApp::WrittenKinds::Status\nApp::Animals::Dog\n' | diff "$WORK/written" - || fail "what a library writes of a type, from source"
# What the functions of a module reach of module state, and those of a module that calls it.
emit "$HOSTED" "$WORK/hosted.tallied" app/tallied.iyi && emit "$PORT" "$WORK/port.tallied" app/tallied.iyi || fail "the program with module state was not described"
compare -v "$WORK/hosted.tallied" "$WORK/port.tallied" || fail "the artifacts of the program with module state are not the hosted compiler's"

# late_told COMPILER ARTIFACTS: a constant the task makes itself reaches what its initializer calls behind an artifact, and one
# made before the task starts does not. The hosted compiler has no such rule.
late_told() {
  (cd "$WORK/alone" && "$1" build --no-codegen --target "$TRIPLE" --use-iyimod "$2" app/late_early.iyi) >"$WORK/said.late" 2>&1 || return 1
  if (cd "$WORK/alone" && "$1" build --no-codegen --target "$TRIPLE" --use-iyimod "$2" app/late_far.iyi) >"$WORK/said.late" 2>&1; then return 1; fi
  grep -q 'through `size` → `Tally.add` → `@@seen.size`.*whose artifact recorded it' "$WORK/said.late"
}

# From here on the modules have no source.
mkdir -p "$WORK/alone/app"
cp "$FIXTURE/app/holds.iyi" "$FIXTURE/app/includes.iyi" "$FIXTURE/app/writes.iyi" "$FIXTURE"/app/races_*.iyi "$FIXTURE"/app/late_*.iyi "$WORK/alone/app"
cp "$FIXTURE/app/notes.iyi" "$FIXTURE/app/main.iyi" "$FIXTURE/app/wrong.iyi" "$FIXTURE/app/leaves.iyi" "$FIXTURE/app/leaves.eiy" "$FIXTURE/app/scoped.iyi" "$FIXTURE/app/ordered.iyi" "$FIXTURE/app/mixed.iyi" "$FIXTURE/app/keeps.iyi" "$FIXTURE/app/marks.iyi" "$FIXTURE/app/string_late.iyi" "$FIXTURE/app/kinds.iyi" "$FIXTURE/app/guards.iyi" "$FIXTURE/app/levels.iyi" "$FIXTURE/app/observed.iyi" "$FIXTURE/app/numbered.iyi" "$FIXTURE/app/declared.iyi" "$FIXTURE/app/inited.iyi" "$FIXTURE/app/started.iyi" "$FIXTURE/app/written.iyi" "$FIXTURE/app/written_refused.iyi" "$WORK/alone/app"
cd "$WORK/alone" || exit 1
for written in hosted port; do
  alike "the program against the $written compiler's artifacts" build --no-codegen --target "$TRIPLE" --use-iyimod "$WORK/$written" app/main.iyi
  alike "a wrong program against the $written compiler's artifacts" build --no-codegen --target "$TRIPLE" --use-iyimod "$WORK/$written" app/wrong.iyi
  alike "a link against the $written compiler's declarations" build --target "$TRIPLE" --use-iyimod "$WORK/$written" -o "$WORK/none" app/main.iyi
  # A task that may run on another thread reaches module state through a function whose body stayed in its module.
  for racing in app/races_*.iyi; do
    alike "$racing against the $written compiler's artifacts" build --no-codegen --explain-spawn --target "$TRIPLE" --use-iyimod "$WORK/$written.tallied" "$racing"
  done
  grep -q "whose artifact recorded it" "$WORK/said.port" || fail "$racing is not refused for what the artifact recorded"
  late_told "$PORT" "$WORK/$written.tallied" || fail "a constant declared late, against the $written compiler's artifacts: $(cat "$WORK/said.late")"
done
# A module whose source changed since its artifact was written is named by its file's whole path.
mkdir -p "$WORK/moved"
printf '%s\n' 'module dep' 'pub def one : Int32' '  1' 'end' >"$WORK/moved/dep.iyi"
printf '%s\n' 'module main' 'import dep::{one}' 'puts one' >"$WORK/moved/main.iyi"
(cd "$WORK/moved" && emit "$PORT" "$WORK/moved.mods" main.iyi) || fail "the module that is to change was not described"
printf '%s\n' 'module dep' 'pub def one : Int32' '  2' 'end' >"$WORK/moved/dep.iyi"
cd "$WORK/moved" || exit 1
alike "a module changed since its artifact was written" build --no-codegen --target "$TRIPLE" --use-iyimod "$WORK/moved.mods" main.iyi
cd "$WORK/alone" || exit 1
# Hosted refuses its own here: the cleanup of a `defer` it reads back takes a variable's type from it.
"$PORT" build --no-codegen --target "$TRIPLE" --use-iyimod "$WORK/hosted.left" app/leaves.iyi || fail "a body with a \`defer\` against the hosted compiler's artifacts"

echo
echo "== 4. A build from artifacts alone"
(cd "$WORK/whole" && "$PORT" build --emit-iyimod "$WORK/coded" -o "$WORK/first" app/main.iyi) || fail "a build that writes artifacts"
builds_alone() {
  "$PORT" build --use-iyimod "$WORK/coded" -o "$WORK/second" app/main.iyi || return 1
  "$WORK/second" >"$WORK/answered" || return 1
  diff "$WORK/expected" "$WORK/answered"
}
if builds_alone; then echo "  the program built from its modules' artifacts prints what it prints from source"; else fail "a build from artifacts"; fi
(cd "$WORK/whole" && "$PORT" build --emit-iyimod "$WORK/leaves" -o "$WORK/first" app/leaves.iyi) || fail "a build that writes cleanups"
# leaves_alone TOOL: the program whose module defers, from its artifact.
leaves_alone() {
  (cd "$WORK/alone" && "$1" build --use-iyimod "$WORK/leaves" -o "$WORK/second" app/leaves.iyi) || return 1
  "$WORK/second" 2>&1 | diff "$WORK/left" -
}
if leaves_alone "$PORT"; then echo "  and a body that travels keeps its cleanups"; else fail "a build from an artifact whose body defers"; fi
# scoped_alone TOOL: what a type's own body imports, which its methods read, from the artifacts TOOL writes.
scoped_alone() {
  (cd "$WORK/whole" && "$1" build --emit-iyimod "$WORK/scopes" -o "$WORK/first" app/scoped.iyi) || return 1
  (cd "$WORK/alone" && "$1" build --use-iyimod "$WORK/scopes" -o "$WORK/second" app/scoped.iyi) || return 1
  "$WORK/second" 2>&1 | diff "$WORK/scoped" -
}
if scoped_alone "$PORT"; then echo "  and a type keeps what its body imports"; else fail "a build from an artifact whose types import"; fi
# numbered_alone TOOL: a `defer`'s flag travels under a temporary's name, and the build that reads it numbers an array
# literal's temporaries past it. The module between is written anew before that build, as a caller a person edits.
numbered_alone() {
  cp "$FIXTURE/app/numberer.iyi" "$WORK/alone/app/numberer.iyi" || return 1
  (cd "$WORK/whole" && "$1" build --emit-iyimod "$WORK/numbers" -o "$WORK/first" app/numbered.iyi) || return 1
  printf '\npub def other : Int32\n  2\nend\n' >>"$WORK/alone/app/numberer.iyi"
  (cd "$WORK/alone" && "$1" build --use-iyimod "$WORK/numbers" --emit-iyimod "$WORK/numbers" -o "$WORK/second" app/numbered.iyi) || return 1
  "$WORK/second" 2>&1 | diff <(printf '[2]\n[1]\n') -
}
if numbered_alone "$PORT"; then echo "  and a cleanup's flag keeps its name to itself"; else fail "a build from an artifact whose body defers beside an array literal"; fi
# ordered_alone TOOL: overloads that differ in a class and its child, from the artifacts TOOL writes.
ordered_alone() {
  (cd "$WORK/whole" && "$1" build --emit-iyimod "$WORK/orders" -o "$WORK/first" app/ordered.iyi) || return 1
  (cd "$WORK/alone" && "$1" build --use-iyimod "$WORK/orders" -o "$WORK/second" app/ordered.iyi) || return 1
  "$WORK/second" 2>&1 | diff "$WORK/ordered" -
}
if ordered_alone "$PORT"; then echo "  and overloads keep their order"; else fail "a build from an artifact with overloads"; fi
# as_written_alone TOOL: what a library writes of a type's signature and of its subclasses (T.as_written), from the
# artifacts TOOL writes, and a subclass its module does not export refused there too. The hosted compiler has no method.
as_written_alone() {
  (cd "$WORK/whole" && "$1" build --emit-iyimod "$WORK/writtens" -o "$WORK/first" app/written.iyi) || return 1
  (cd "$WORK/alone" && "$1" build --use-iyimod "$WORK/writtens" -o "$WORK/second" app/written.iyi) || return 1
  "$WORK/second" 2>&1 | diff "$WORK/written" - || return 1
  (cd "$WORK/whole" && "$1" build --emit-iyimod "$WORK/writtens" -o "$WORK/first" app/written_strays.iyi) || return 1
  (cd "$WORK/alone" && ! "$1" build --use-iyimod "$WORK/writtens" -o "$WORK/second" app/written_refused.iyi) >"$WORK/refused" 2>&1 || return 1
  grep -q '`App::Strays::Fox` is not `pub` and is declared in another module' "$WORK/refused"
}
if as_written_alone "$PORT"; then echo "  and a library writes a type's names as its file does"; else fail "a build from artifacts whose library writes with as_written"; fi
# as_written_placed TOOL: what is wrong in what a library wrote of a type is reported at the type's own line.
as_written_placed() {
  (cd "$WORK/whole" && ! "$1" build -o "$WORK/none" app/written_placed.iyi) >"$WORK/placed.said" 2>&1 || return 1
  grep -q '^In .*app/posted\.iyi:' "$WORK/placed.said"
}
if as_written_placed "$PORT"; then echo "  and an error in what it wrote names the writer's line"; else fail "the place of an error in what a library wrote"; fi
# mixed_alone TOOL: the modules an exported type includes, which the bodies of its module ask for.
mixed_alone() {
  (cd "$WORK/whole" && "$1" build --emit-iyimod "$WORK/mixes" -o "$WORK/first" app/mixed.iyi) || return 1
  (cd "$WORK/alone" && "$1" build --use-iyimod "$WORK/mixes" -o "$WORK/second" app/mixed.iyi) || return 1
  "$WORK/second" 2>&1 | diff "$WORK/mixed" -
}
# strings_alone TOOL: what modules include in a type of the library, which no module's text says again.
strings_alone() {
  (cd "$WORK/whole" && "$1" build --emit-iyimod "$WORK/strings" -o "$WORK/first" app/string_late.iyi) || return 1
  "$WORK/first" 2>&1 | diff <(printf 'mid\nmid\nmid\n') - || return 1
  (cd "$WORK/alone" && "$1" build --use-iyimod "$WORK/strings" -o "$WORK/second" app/string_late.iyi) || return 1
  "$WORK/second" 2>&1 | diff <(printf 'mid\nmid\nmid\n') -
}
if strings_alone "$PORT"; then echo "  and a type of the library keeps the order of what was included"; else fail "a build from artifacts that include modules in String"; fi
if mixed_alone "$PORT"; then echo "  and an exported type includes what it did"; else fail "a build from an artifact whose exported type includes a module"; fi
# kept_alone TOOL: traits that are not `pub`, which a body that travels asks for. The hosted compiler writes `private trait`,
# which no compiler reads.
kept_alone() {
  (cd "$WORK/whole" && "$1" build --emit-iyimod "$WORK/kept" -o "$WORK/first" app/keeps.iyi) || return 1
  (cd "$WORK/alone" && "$1" build --use-iyimod "$WORK/kept" -o "$WORK/second" app/keeps.iyi) || return 1
  "$WORK/second" 2>&1 | diff "$WORK/keeps" -
}
if kept_alone "$PORT"; then echo "  and a module's own traits are read back"; else fail "a build from an artifact with a trait that is not \`pub\`"; fi
# marks_alone TOOL: the class variables of a trait in a type that takes it, whose first values name what only the trait reaches.
# The hosted compiler refuses a trait's variable with a first value.
marks_alone() {
  (cd "$WORK/whole" && "$1" build --emit-iyimod "$WORK/marked" -o "$WORK/first" app/marks.iyi) || return 1
  printf '8 ["a", "n7", "m"] nil\n9 ["a", "n7", "m", "m"] "last"\n8 ["a", "n7", "m"] nil\n9 ["a", "n7", "m", "m"] "last"\n8 ["a", "n7", "m"] nil\n[4, 5] nil\n[4, 5, 5] "told"\n7\n' >"$WORK/marks"
  "$WORK/first" 2>&1 | diff "$WORK/marks" - || return 1
  (cd "$WORK/alone" && "$1" build --use-iyimod "$WORK/marked" -o "$WORK/second" app/marks.iyi) || return 1
  "$WORK/second" 2>&1 | diff "$WORK/marks" - || return 1
  # An artifact of declarations alone holds no bodies, and its first values are no more written on the taker.
  (cd "$WORK/whole" && "$1" build --no-codegen --target "$TRIPLE" --emit-iyimod "$WORK/marked.said" app/marks.iyi) || return 1
  (cd "$WORK/alone" && "$1" build --no-codegen --target "$TRIPLE" --use-iyimod "$WORK/marked.said" app/marks.iyi)
}
if marks_alone "$PORT"; then echo "  and a type has the variables of the trait it takes"; else fail "a build from an artifact whose trait has class variables"; fi
# kinds_alone TOOL: a def that asks for `@type` is copied for each class a call reaches, the class object of a hierarchy among
# them. The artifact holds the copies, as `@type.methods` counts them from source. Macro code that adds to a local is read as its module's.
# A copy that goes on to `super` has nothing to go on from there, and is refused, as is a copy
# that lies on the one of a nearer class's def. A def whose `&` the body never names takes a block.
kinds_alone() {
  (cd "$WORK/whole" && "$1" build --emit-iyimod "$WORK/kinds" -o "$WORK/first" app/kinds.iyi) || return 1
  printf 'fields,told,written\nApp::Kind::Shape\nApp::Kind::Square\nown 1\nown 2\nown 1\nown 2\nown 2\na App::Kind::Cube\na App::Kind::Square\nsides=6;deep="d";\nApp::Kind::Ring\na ring\nApp::Kind::Wire\na ring of wire\n<a size again>\na name\nab\nworn twice\nwalked 3\nwalked 6 in the fair\n5\n32\nApp::Kind::Oak, a pair, a pair\n' >"$WORK/kinds.told"
  "$WORK/first" 2>&1 | diff "$WORK/kinds.told" - || return 1
  (cd "$WORK/alone" && "$1" build --use-iyimod "$WORK/kinds" -o "$WORK/second" app/kinds.iyi) || return 1
  "$WORK/second" 2>&1 | diff "$WORK/kinds.told" - || return 1
  (cd "$WORK/whole" && ! "$1" build --emit-iyimod "$WORK/handed" -o "$WORK/first" app/hands.iyi) >"$WORK/refused" 2>&1 || return 1
  grep -q "\`told\` calls the def above it and asks a macro for \`@type\`, and a call through a class above it reaches it for \`Saucer\`" "$WORK/refused" || return 1
  (cd "$WORK/whole" && ! "$1" build --emit-iyimod "$WORK/shelved" -o "$WORK/first" app/shelves.iyi) >"$WORK/refused" 2>&1 || return 1
  grep -q "\`add\` is written again in a class above \`Map\`, a macro in one of its overloads asks for \`@type\`" "$WORK/refused" || return 1
  (cd "$WORK/whole" && ! "$1" build --emit-iyimod "$WORK/racked" -o "$WORK/first" app/racks.iyi) >"$WORK/refused" 2>&1 || return 1
  grep -q "\`put\` is written again in a class above \`Slot\`, a macro in one of its overloads asks for \`@type\`" "$WORK/refused" || return 1
  (cd "$WORK/whole" && ! "$1" build --emit-iyimod "$WORK/tagged" -o "$WORK/first" app/tags.iyi) >"$WORK/refused" 2>&1 || return 1
  grep -q "\`same\` takes a \`self\`, a macro in it asks for \`@type\`" "$WORK/refused" || return 1
  (cd "$WORK/whole" && ! "$1" build --emit-iyimod "$WORK/tagged" -o "$WORK/first" app/labels.iyi) >"$WORK/refused" 2>&1 || return 1
  grep -q "\`all\` takes a \`self\`, a macro in it asks for \`@type\`" "$WORK/refused" || return 1
  (cd "$WORK/whole" && ! "$1" build --emit-iyimod "$WORK/tagged" -o "$WORK/first" app/coins.iyi) >"$WORK/refused" 2>&1 || return 1
  grep -q "a value compared through a class above \`Penny\` gives it std's \`==\`" "$WORK/refused" || return 1
  (cd "$WORK/whole" && ! "$1" build --emit-iyimod "$WORK/tagged" -o "$WORK/first" app/mints.iyi) >"$WORK/refused" 2>&1 || return 1
  grep -q "gives it std's \`==\`" "$WORK/refused" || return 1
  (cd "$WORK/whole" && ! "$1" build --emit-iyimod "$WORK/tagged" -o "$WORK/first" app/tolds.iyi) >"$WORK/refused" 2>&1 || return 1
  grep -q "\`fields\` asks a macro for \`@type\` and is told in a class above \`Mid\` too" "$WORK/refused"
}
if kinds_alone "$PORT"; then echo "  and a def copied for a class is held as a copy"; else fail "a build from an artifact whose defs ask for \`@type\`"; fi
# observed_alone TOOL: std/observe is read back, for its functions and its thread-local variables say their types.
observed_alone() {
  (cd "$WORK/whole" && "$1" build --emit-iyimod "$WORK/observed" -o "$WORK/first" app/observed.iyi) || return 1
  "$WORK/first" 2>&1 | diff <(printf 'false\nseen\n') - || return 1
  (cd "$WORK/alone" && "$1" build --use-iyimod "$WORK/observed" -o "$WORK/second" app/observed.iyi) || return 1
  "$WORK/second" 2>&1 | diff <(printf 'false\nseen\n') -
}
if observed_alone "$PORT"; then echo "  and std/observe"; else fail "a build from std/observe's artifact"; fi
# Broken copies of the library, one without each kind of word: the tool refuses them by itself, and takes the copy that is whole.
mkdir "$WORK/untyped"
for library in iyi std; do cp -R "$REPO/src/$library" "$WORK/untyped/$library"; done
IYI_PATH="$WORK/untyped" observed_alone "$PORT" || fail "a build from the artifact of a copy of std/observe"
untyped() { # untyped LABEL WRITTEN WITHOUT SAID
  sed "s/$2/$3/" "$REPO/src/std/observe.iyi" >"$WORK/untyped/std/observe.iyi"
  if IYI_PATH="$WORK/untyped" observed_alone "$PORT" >"$WORK/refused" 2>&1; then
    fail "$1, and nobody says it"
  elif grep -qF "$4" "$WORK/refused"; then
    echo "  caught: $1"
  else
    fail "$1: refused for another reason"
    cat "$WORK/refused"
  fi
}
untyped "std/observe has a function that does not say what it takes" '(fiber : IyiFiber)' '(fiber)' 'is exported and does not say what `fiber` is'
untyped "std/observe's thread-local variable is written without its type" '@@thread_depth : ::Int32 = ' '@@thread_depth = ' 'the analysis did not flag it thread-local'
rm -rf "$WORK/untyped"
# levels_alone TOOL: a symbol that stands for the member of an enum, which the module's own text never names.
levels_alone() {
  (cd "$WORK/whole" && "$1" build --emit-iyimod "$WORK/levelled" -o "$WORK/first" app/levels.iyi) || return 1
  "$WORK/first" 2>&1 | diff <(printf 'High\nLow\n[Low]\n') - || return 1
  (cd "$WORK/alone" && "$1" build --use-iyimod "$WORK/levelled" -o "$WORK/second" app/levels.iyi) || return 1
  "$WORK/second" 2>&1 | diff <(printf 'High\nLow\n[Low]\n') -
}
if levels_alone "$PORT"; then echo "  and a symbol is the member it stands for"; else fail "a build from an artifact whose symbols stand for members"; fi
# walls_alone TOOL: a body that travels reads its names by its module's imports, as from source: `LIM` of the module around
# it, which it does not import, is not the one it reads, nor is `Array` the module of that name beside it.
walls_alone() {
  printf "the unit's\nroot\nroot 0\n0\n" >"$WORK/walls.told"
  (cd "$WORK/whole" && "$1" build --emit-iyimod "$WORK/walled" -o "$WORK/first" app/walls.iyi) || return 1
  "$WORK/first" 2>&1 | diff "$WORK/walls.told" - || return 1
  cp "$FIXTURE/app/walls.iyi" "$WORK/alone/app" || return 1
  (cd "$WORK/alone" && "$1" build --use-iyimod "$WORK/walled" -o "$WORK/second" app/walls.iyi) || return 1
  "$WORK/second" 2>&1 | diff "$WORK/walls.told" -
}
if walls_alone "$PORT"; then echo "  and a body reads what its module's imports reach"; else fail "a build from an artifact whose bodies name what their module does not import"; fi
# remade_alone TOOL: a def of the module made again, by the module or by the hook of one it takes in, is the one made last,
# as from source.
remade_alone() {
  printf 'own\nown union\nhook\n' >"$WORK/remade.told"
  (cd "$WORK/whole" && "$1" build --emit-iyimod "$WORK/remaking" -o "$WORK/first" app/remade.iyi) || return 1
  "$WORK/first" 2>&1 | diff "$WORK/remade.told" - || return 1
  cp "$FIXTURE/app/remade.iyi" "$WORK/alone/app" || return 1
  (cd "$WORK/alone" && "$1" build --use-iyimod "$WORK/remaking" -o "$WORK/second" app/remade.iyi) || return 1
  "$WORK/second" 2>&1 | diff "$WORK/remade.told" -
}
if remade_alone "$PORT"; then echo "  and a def made again is the one made last"; else fail "a build from an artifact whose hooks make a def again"; fi
# noted_alone TOOL: what a macro of another module reads of this one's annotations and of the order of its methods. With the
# source beside the artifact the source is compiled, and the artifact is written over by no build, one that generates no code
# among them. From the artifact alone the annotations, which the hosted compiler's declarations leave out, and the order of
# the methods, which theirs write by name, are read as from source.
noted_alone() {
  printf '{"userName":"ada"}\nmixed a a=first enum\n9\n7\n2\na zz aa \n' >"$WORK/noted.told"
  (cd "$WORK/whole" && "$1" build --emit-iyimod "$WORK/noted" -o "$WORK/first" app/notes.iyi) || return 1
  "$WORK/first" 2>&1 | diff "$WORK/noted.told" - || return 1
  (cd "$WORK/whole" && "$1" build --use-iyimod "$WORK/noted" -o "$WORK/second" app/notes.iyi) || return 1
  "$WORK/second" 2>&1 | diff "$WORK/noted.told" - || return 1
  (cd "$WORK/whole" && "$1" build --no-codegen --emit-iyimod "$WORK/noted" --use-iyimod "$WORK/noted" app/notes.iyi) || return 1
  (cd "$WORK/whole" && "$1" build --emit-iyimod "$WORK/placed" -o "$WORK/first" app/places.iyi) || return 1
  (cd "$WORK/whole" && "$1" build --use-iyimod "$WORK/placed" -o "$WORK/second" app/places.iyi) || return 1
  "$WORK/second" 2>&1 | diff <(printf 'counted:6\n') - || return 1
  (cd "$WORK/alone" && "$1" build --use-iyimod "$WORK/noted" -o "$WORK/second" app/notes.iyi) || return 1
  "$WORK/second" 2>&1 | diff "$WORK/noted.told" -
}
if noted_alone "$PORT"; then echo "  and a macro reads what the module wrote"; else fail "a build from an artifact whose annotations and order a macro reads"; fi
# Modules an artifact cannot hold the order of, or a hook of: each is refused where it is written, one line of the refusal
# after it.
mkdir -p "$WORK/unheld/app"
printf 'module app/again\n\nmodule Early\nend\n\nclass Kept\n  @n : Int32 = 1\nend\n\nmodule Early\n  @n : Int32 = 5\nend\n\nclass Kept\n  include Early\nend\n\npub def told : Int32\n  1\nend\n' >"$WORK/unheld/app/again.iyi"
printf 'module app/relisted\n\nmodule Listed\nend\n\nclass Zeta\nend\n\nclass Alpha\n  include Listed\nend\n\nclass Zeta\n  include Listed\nend\n\npub def told : String\n  {{ Listed.includers.map(&.stringify).join(",") }}\nend\n' >"$WORK/unheld/app/relisted.iyi"
printf 'module app/hooked\n\nmodule Listed\n  macro finished\n    def self.all : String\n      {{ Listed.includers.size.stringify }}\n    end\n  end\nend\n\npub def told : String\n  Listed.all\nend\n' >"$WORK/unheld/app/hooked.iyi"
printf 'module app/counted\n\nmodule Listed\n  FIRST = 1\n\n  class Second\n  end\nend\n\npub def told : String\n  {{ Listed.constants.map(&.stringify).join(",") }}\nend\n' >"$WORK/unheld/app/counted.iyi"
printf 'module app/written\n\nmacro finished\n  {%% for name in ["MADE"] %%}\n    {{ name.id }} = 1\n  {%% end %%}\nend\n\npub def told : Int32\n  MADE\nend\n' >"$WORK/unheld/app/written.iyi"
printf 'module app/topped\n\nLIMIT = 10\n\nclass Held\nend\n\npub def told : String\n  {{ @type.constants.map(&.stringify).join(",") }}\nend\n' >"$WORK/unheld/app/topped.iyi"
printf 'module app/extended\n\nmodule Lists\n  def list : String\n    {{ @type.constants.map(&.stringify).join(",") }}\n  end\nend\n\nclass Box\n  extend Lists\n  FIRST = 1\n\n  class Inner\n  end\nend\n\npub def told : String\n  Box.list\nend\n' >"$WORK/unheld/app/extended.iyi"
printf 'module app/early\n\nmodule Hooking\n  macro included\n    @h : Int32 = 2\n  end\nend\n\nclass Kept\n  @a : Int32 = 1\n  include Hooking\n  @b : Int32 = 3\nend\n\npub def told : Int32\n  1\nend\n' >"$WORK/unheld/app/early.iyi"
for unheld in again relisted counted topped extended hooked written early; do printf 'module app/use_%s\n\nimport app/%s\n\nputs App::%s.told\n' "$unheld" "$unheld" "${unheld^}" >"$WORK/unheld/app/use_$unheld.iyi"; done
# declared_alone TOOL: what a type takes from its modules in the order declared, from the artifacts TOOL writes, and what
# no artifact holds.
declared_alone() {
  (cd "$WORK/whole" && "$1" build --emit-iyimod "$WORK/declaring" -o "$WORK/first" app/declared.iyi) || return 1
  "$WORK/first" 2>&1 | diff <(printf 'f6 named named App::Declares::Zeta,App::Declares::Alpha tagged later WX Red,Green10\n') - || return 1
  (cd "$WORK/alone" && "$1" build --use-iyimod "$WORK/declaring" -o "$WORK/second" app/declared.iyi) || return 1
  "$WORK/second" 2>&1 | diff <(printf 'f6 named named App::Declares::Zeta,App::Declares::Alpha tagged later WX Red,Green10\n') - || return 1
  local unheld said
  for unheld in again relisted counted topped extended hooked written; do
    case $unheld in
      again) said='takes this default after `App::Again::Kept` wrote its own' ;;
      relisted) said='lists `App::Relisted::Zeta` after a type an artifact would declare later' ;;
      counted) said='lists `App::Counted::Listed::FIRST` before `App::Counted::Listed::Second`' ;;
      topped) said='lists `App::Topped::LIMIT` before `App::Topped::Held`' ;;
      extended) said='lists `App::Extended::Box::FIRST` before `App::Extended::Box::Inner`' ;;
      written) said='an artifact cannot hold the hook' ;;
      hooked) said='an artifact cannot hold the hook' ;;
    esac
    (cd "$WORK/unheld" && ! "$1" build --emit-iyimod "$WORK/unheld.mods" -o "$WORK/first" "app/use_$unheld.iyi") >"$WORK/refused" 2>&1 || return 1
    grep -qF "$said" "$WORK/refused" || return 1
  done
}
if declared_alone "$PORT"; then echo "  and a type takes from its modules what it does from source"; else fail "a build from an artifact whose declarations have an order"; fi
# inits_alone TOOL: the initialisers of types a module opens twice, from TOOL's artifacts, in the order from source.
inits_alone() {
  local ran='p q r u s2 c f x1 x2 - i m j - h g - n k n2 - hook after - heir - t w t2 01'
  (cd "$WORK/whole" && "$1" build --emit-iyimod "$WORK/initing" -o "$WORK/first" app/inited.iyi) || return 1
  "$WORK/first" 2>&1 | diff <(printf '%s\n' "$ran") - || return 1
  (cd "$WORK/alone" && "$1" build --use-iyimod "$WORK/initing" -o "$WORK/second" app/inited.iyi) || return 1
  "$WORK/second" 2>&1 | diff <(printf '%s\n' "$ran") - || return 1
  (cd "$WORK/unheld" && ! "$1" build --emit-iyimod "$WORK/unheld.mods" -o "$WORK/first" app/use_early.iyi) >"$WORK/refused" 2>&1 || return 1
  grep -qF 'takes its value before a hook gives one' "$WORK/refused"
}
if inits_alone "$PORT"; then echo "  and initialisers run in the order the source writes them"; else fail "a build from an artifact whose types are written in two places"; fi
# started_alone TOOL: what runs as the program starts, statements, constants and class variables' first values, in the order
# from source, and the libs a module writes outside itself, from TOOL's artifacts.
started_alone() {
  local ran='early late mix hidden deep wrap string own mid last main mix late 97'
  (cd "$WORK/whole" && "$1" build --emit-iyimod "$WORK/starting" -o "$WORK/first" app/started.iyi) || return 1
  "$WORK/first" 2>&1 | diff <(printf '%s\n' "$ran") - || return 1
  (cd "$WORK/alone" && "$1" build --use-iyimod "$WORK/starting" -o "$WORK/second" app/started.iyi) || return 1
  "$WORK/second" 2>&1 | diff <(printf '%s\n' "$ran") -
}
if started_alone "$PORT"; then echo "  and class variables start where the source writes them, and a module's libs outside it are read with it"; else fail "a build from an artifact whose module starts class variables between its statements"; fi
# guards_alone TOOL: a class that is Share on the word of a module marked `@[Unsafe]` is so when both are read back, as from source, and
# what std marked in its modules counts. A lib whose functions a macro writes, and a field named by a word of the language, are read back.
guards_alone() {
  printf '2\na 2 3\nca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb\ntrue\n' >"$WORK/guards.told"
  (cd "$WORK/whole" && "$1" build --emit-iyimod "$WORK/guards" -o "$WORK/first" app/guards.iyi) || return 1
  "$WORK/first" 2>&1 | diff "$WORK/guards.told" - || return 1
  (cd "$WORK/alone" && "$1" build --use-iyimod "$WORK/guards" -o "$WORK/second" app/guards.iyi) || return 1
  "$WORK/second" 2>&1 | diff "$WORK/guards.told" -
}
if guards_alone "$PORT"; then echo "  and a module's word for what is Share is read with it"; else fail "a build from an artifact whose class holds a Mutex"; fi
# needs_alone TOOL: a module of a package gets no artifact, and is asked nothing one would need.
needs_alone() {
  rm -rf "$WORK/needed"
  (cd "$WORK/whole/needs" && "$1" build --emit-iyimod "$WORK/needed" -o "$WORK/first" main.iyi) || return 1
  [ "$("$WORK/first")" = "laid with 2 plates" ] && [ "$(cd "$WORK/needed" && find . -name '*.iyimod')" = ./table.iyimod ]
}
if needs_alone "$PORT"; then echo "  and a package's module is asked nothing an artifact would need"; else fail "a build that writes artifacts and imports a package"; fi
(cd "$WORK/whole" && "$PORT" build --emit-iyimod "$WORK/held" -o "$WORK/first" app/holds.iyi) || fail "a build that writes what is Share"
# shares_alone TOOL: `@[Share]` in an artifact is what the producer found of the types it knew. The program that adds none to
# them builds; one that adds an includer that counts, and one whose `impl` writes a field, are refused.
shares_alone() {
  (cd "$WORK/alone" && "$1" build --use-iyimod "$WORK/held" -o "$WORK/second" app/holds.iyi && [ "$("$WORK/second")" = 0 ]) || return 1
  (cd "$WORK/alone" && ! "$1" build --use-iyimod "$WORK/held" -o "$WORK/second" app/includes.iyi) >"$WORK/refused" 2>&1 || return 1
  grep -q "Shape may be App::Includes::Counter: App::Includes::Counter's field @n is assigned in \`up\`" "$WORK/refused" || return 1
  (cd "$WORK/alone" && ! "$1" build --use-iyimod "$WORK/held" -o "$WORK/second" app/writes.iyi) >"$WORK/refused" 2>&1 || return 1
  grep -q "Tally's field @n is assigned in \`bump\`" "$WORK/refused"
}
if shares_alone "$PORT"; then echo "  and what is Share there is asked again of what the program adds"; else fail "a class that is Share in its module's artifact"; fi
# claimed_alone TOOL: an artifact's initialiser runs in its module's place among the others, as a source module's does:
# a `@[SafeReach]` it writes before its own first task is proven, whatever a module it does not import starts.
claimed_alone() {
  rm -rf "$WORK/claim"
  mkdir -p "$WORK/claim/dep" "$WORK/claim/alone"
  printf '%s\n' 'module dep/first' '@[SafeReach("filled before anyone reads it")]' 'pub S0 = [] of Int32' \
    'pub def read0 : Int32' '  S0.size' 'end' 'S0 << 1' >"$WORK/claim/dep/first.iyi"
  printf '%s\n' 'module dep/second' 'pub def one : Int32' '  1' 'end' 'group do |g|' '  g.spawn { one; nil }' 'end' >"$WORK/claim/dep/second.iyi"
  printf '%s\n' 'module main' 'import dep/first::{read0}' 'import dep/second::{one}' 'group do |g|' '  g.spawn { read0; nil }' 'end' \
    'puts read0 + one' >"$WORK/claim/app.iyi"
  (cd "$WORK/claim" && "$1" build --emit-iyimod mods -o first app.iyi && [ "$(./first)" = 2 ]) || return 1
  cp -r "$WORK/claim/app.iyi" "$WORK/claim/mods" "$WORK/claim/alone/"
  (cd "$WORK/claim/alone" && "$1" build --use-iyimod mods -o second app.iyi && [ "$(./second)" = 2 ])
}
if claimed_alone "$PORT"; then echo "  and a claim its module's initialiser proves is proven from its artifact"; else fail "a \`@[SafeReach]\` from a module's artifact"; fi
"$HOSTED" build --no-codegen --target "$TRIPLE" --use-iyimod "$WORK/coded" app/main.iyi || fail "the hosted compiler reads the declarations of a build's artifacts"
if "$HOSTED" build --target "$TRIPLE" --use-iyimod "$WORK/coded" -o "$WORK/none" app/main.iyi >"$WORK/refused" 2>&1; then
  fail "the hosted compiler linked an artifact with no machine code"
elif grep -q "holds declarations only" "$WORK/refused"; then
  echo "  the hosted compiler refuses to link one by name"
else
  fail "the hosted compiler's refusal: $(cat "$WORK/refused")"
fi
(cd "$WORK/whole" && "$HOSTED" build --target "$TRIPLE" --emit-iyimod "$WORK/machine" -o "$WORK/first" app/main.iyi) || fail "a hosted build that writes artifacts"
"$PORT" build --no-codegen --target "$TRIPLE" --use-iyimod "$WORK/machine" app/main.iyi || fail "the port reads the declarations beside machine code"
if "$PORT" build --use-iyimod "$WORK/machine" -o "$WORK/none" app/main.iyi >"$WORK/refused" 2>&1; then
  fail "the port linked machine code"
elif grep -q "holds the machine code of the compiler that wrote it, which this one does not link" "$WORK/refused"; then
  echo "  and the port refuses to link the hosted compiler's"
else
  fail "the port's refusal: $(cat "$WORK/refused")"
fi

# kept_refused TOOL: a `pub` def or macro a later unmarked one replaced leaves no `pub` in what a reader parses, so the
# artifact is refused where it is written.
KEPT="$REPO/bench/fixtures/compile_export_redef"
kept_refused() {
  local main
  for main in art_def art_macro; do
    rm -rf "$WORK/redef"
    (cd "$KEPT" && ! "$1" build --emit-iyimod "$WORK/redef" -o "$WORK/redef.out" "$main.iyi") >"$WORK/refused" 2>&1 || return 1
    grep -q "replaced by one that is not, and an artifact keeps only the declaration that stands" "$WORK/refused" || return 1
  done
}
if kept_refused "$PORT"; then echo "  and a name whose \`pub\` declaration was replaced is refused, not lost"; else fail "an artifact of a module that replaced a \`pub\` declaration"; cat "$WORK/refused"; fi

echo
echo "== 5. The samples and what travels, from artifacts with the modules' sources gone"
if ROUNDTRIP_PORT=1 IYI="$PORT" bash "$REPO/bench/samples_roundtrip.sh" >"$WORK/roundtrip" 2>&1; then
  echo "  $(grep -c "" "$WORK/roundtrip") cases answer as from source"
else
  fail "a program built from its modules' artifacts"
  cat "$WORK/roundtrip"
fi

echo
echo "== 6. Mutation proofs"
cd "$REPO" || exit 1
mutant() {
  if ! "$HOSTED" build -o "$WORK/mutant" "$ENTRY" >"$WORK/mutant.log" 2>&1; then
    echo "  INVALID MUTANT: stage one did not build"
    tail -20 "$WORK/mutant.log"
    return 2
  fi
}
# races_alike: the tasks that reach module state behind an artifact, under a stage one built from the source as it stands; 1
# when one is not told as hosted tells it.
races_alike() {
  mutant || return 2
  local racing
  for racing in "$FIXTURE"/app/races_*.iyi; do
    racing="app/$(basename "$racing")"
    (cd "$WORK/alone" && "$HOSTED" build --no-codegen --explain-spawn --target "$TRIPLE" --use-iyimod "$WORK/hosted.tallied" "$racing") >"$WORK/said.hosted" 2>&1
    (cd "$WORK/alone" && "$WORK/mutant" build --no-codegen --explain-spawn --target "$TRIPLE" --use-iyimod "$WORK/hosted.tallied" "$racing") >"$WORK/said.port" 2>&1
    cmp -s "$WORK/said.hosted" "$WORK/said.port" || return 1
  done
}
# late_alike: late_told of a stage one built from the source as it stands.
late_alike() {
  mutant || return 2
  late_told "$WORK/mutant" "$WORK/port.tallied"
}
# writes_alike: the program's artifacts under a stage one built from the source as it stands; 1 when one differs.
writes_alike() {
  mutant || return 2
  (cd "$WORK/whole" && emit "$WORK/mutant" "$WORK/mutated" app/main.iyi) || return 1
  compare --mended "$WORK/hosted" "$WORK/mutated"
}
# reads_alone: the program from the artifacts of a build, with no source of its modules there.
reads_alone() {
  mutant || return 2
  (cd "$WORK/alone" && "$WORK/mutant" build --use-iyimod "$WORK/coded" -o "$WORK/second" app/main.iyi) >"$WORK/read.log" 2>&1 || return 1
  "$WORK/second" 2>&1 | diff -q "$WORK/expected" - >/dev/null
}
# cleans_alone: a body with a `defer`, from its module's artifact.
cleans_alone() {
  mutant || return 2
  leaves_alone "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# scopes_alone: what a type's own body imports.
scopes_alone() {
  mutant || return 2
  scoped_alone "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# places_writer: the place of what a library wrote of a type.
places_writer() {
  mutant || return 2
  as_written_placed "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# orders_alone: overloads, from their module's artifact.
orders_alone() {
  mutant || return 2
  ordered_alone "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# mixes_alone: the modules an exported type includes.
mixes_alone() {
  mutant || return 2
  mixed_alone "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# strings_again: what is included in a type of the library.
strings_again() {
  mutant || return 2
  strings_alone "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# keeps_alone: the traits a module keeps to itself.
keeps_alone() {
  mutant || return 2
  kept_alone "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# kinds_again: the defs copied for a class.
kinds_again() {
  mutant || return 2
  kinds_alone "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# numbers_again: the temporaries that travel.
numbers_again() {
  mutant || return 2
  numbered_alone "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# levels_again: the member a symbol stands for.
levels_again() {
  mutant || return 2
  levels_alone "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# walls_again: what a body that travels reads by its module's imports.
walls_again() {
  mutant || return 2
  walls_alone "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# remade_again: which of a def made twice is there.
remade_again() {
  mutant || return 2
  remade_alone "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# noted_again: what a macro reads of an artifact's module.
noted_again() {
  mutant || return 2
  noted_alone "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# declared_again: the order of a module's declarations.
declared_again() {
  mutant || return 2
  declared_alone "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# inits_again: the order of the initialisers.
inits_again() {
  mutant || return 2
  inits_alone "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# started_again: what runs as the program starts.
started_again() {
  mutant || return 2
  started_alone "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# guards_again: what a marked module vouches for.
guards_again() {
  mutant || return 2
  guards_alone "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# needs_again: a package's modules, which get no artifact.
needs_again() {
  mutant || return 2
  needs_alone "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# marks_again: the variables of a trait in a type that takes it.
marks_again() {
  mutant || return 2
  marks_alone "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# claims_again: a claim from a module's artifact.
claims_again() {
  mutant || return 2
  claimed_alone "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# shares_again: what is Share in an artifact, of what the program adds.
shares_again() {
  mutant || return 2
  shares_alone "$WORK/mutant" >"$WORK/read.log" 2>&1
}
# refuses_stale: an artifact of a module whose source changed.
refuses_stale() {
  mutant || return 2
  local shapes="$WORK/whole/app/shapes.iyi" refused=0
  cp "$shapes" "$WORK/shapes"
  echo "# changed" >>"$shapes"
  (cd "$WORK/whole" && ! "$WORK/mutant" build --no-codegen --target "$TRIPLE" --use-iyimod "$WORK/hosted" app/main.iyi) >/dev/null 2>&1 || refused=1
  cp "$WORK/shapes" "$shapes"
  return $refused
}
# moved_again: how a module changed since its artifact was written is named.
moved_again() {
  mutant || return 2
  (cd "$WORK/moved" && "$HOSTED" build --no-codegen --target "$TRIPLE" --use-iyimod "$WORK/moved.mods" main.iyi) >"$WORK/said.hosted" 2>&1
  (cd "$WORK/moved" && "$WORK/mutant" build --no-codegen --target "$TRIPLE" --use-iyimod "$WORK/moved.mods" main.iyi) >"$WORK/said.port" 2>&1
  cmp -s "$WORK/said.hosted" "$WORK/said.port"
}
SOURCE="$REPO/src/compiler"
prove() {
  MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
  prove_mutation "$@" || status=1
}

prove "what an artifact recorded its functions reach is not read" "$SOURCE/semantic/share_reach.iyi" \
  '      if a_def.header_only' '      if false' \
  -- races_alike
prove "a late constant's initializer is not followed into an artifact" "$SOURCE/semantic/share_reach.iyi" \
  '      initialized_by(inner, late, seen, from, queue, made)
    end
    enqueue(facts, from, queue)' '      initialized_by(inner, late, seen, from, queue, made)
    end' \
  -- late_alike
prove "a state an artifact recorded refuses no parallel block" "$SOURCE/semantic/spawn_placement.iyi" \
  '        next if record.kind.empty?' '        next' \
  -- races_alike
prove "a block's body stays behind" "$SOURCE/artifact/travel.iyi" \
  '    return true if item.block_arg || DeclarationOrder.block_arity(item)' '    nil' \
  -- writes_alike
prove "a type's name is letters of ASCII" "$SOURCE/artifact/iyimod.iyi" \
  '            if Lexer.ident_part?(chars[ending])' '            if chars[ending].ascii_alphanumeric?' \
  -- writes_alike
prove "a named tuple's key is taken for a type" "$SOURCE/artifact/iyimod.iyi" \
  " && chars[ending]? != ':'" '' \
  -- writes_alike
prove "a named tuple's key in quotes is read for types" "$SOURCE/artifact/iyimod.iyi" \
  "        if chars[at] == '\"'" "        if chars[at] == '\\0'" \
  -- writes_alike
prove "a spawn's block is hashed from a byte, not a character" "$SOURCE/artifact/write.iyi" \
  'ErrorText.first_chars(line, start.expanded_column - 1)' 'line[0, start.expanded_column - 1]' \
  -- writes_alike
prove "a body that asks an open set stays behind" "$SOURCE/artifact/travel.iyi" \
  '      if facts.open_dispatch' '      if false' \
  -- writes_alike
prove "a parameter wider than its calls keeps the body" "$SOURCE/artifact/travel.iyi" \
  '    declared.is_a?(UnionType) || declared.module? ||' '    declared.is_a?(UnionType) ||' \
  -- writes_alike
prove "the place of a node after a line break is one off" "$SOURCE/artifact/travelling_text.iyi" \
  'SourcePosition.new(mark.pos, ' 'SourcePosition.new(mark.pos + 1, ' \
  -- writes_alike
prove "a blank line between statements is dropped" "$SOURCE/syntax/ast.iyi" \
  'write_extra_newlines(prev.end_location, exp.location, sb)' 'nil' \
  -- writes_alike
prove "what a function reaches is no part of the interface" "$SOURCE/artifact/iyimod.iyi" \
  '    if reaches = artifact.reaches
      iface_buf' '    if (reaches = artifact.reaches) && reaches.size > 100000
      iface_buf' \
  -- writes_alike
prove "a claim proven for this program holds for every importer" "$SOURCE/semantic/reach_proof.iyi" \
  '        @robust.add(claim.key) if holds_everywhere?(claim)' '        @robust.add(claim.key)' \
  -- writes_alike
prove "a comment is lost" "$SOURCE/syntax/lexer.iyi" \
  '      @token.doc = line_doc' '      @token.doc = nil' \
  -- writes_alike
prove "a member that came with an artifact has no value" "$SOURCE/lower/const.iyi" \
  ' || literal_of_type(low, member.value, enum_type.as(EnumType).base_type)' '' \
  -- reads_alone
prove "a module's own bodies are not in a build's artifact" "$SOURCE/artifact/declarations.iyi" \
  '    if @whole && body.nil?' '    if false && body.nil?' \
  -- reads_alone
prove "a \`defer\` that travelled is a written \`ensure\`" "$SOURCE/artifact/declarations.iyi" \
  '    node.iyi_defer = true' '    nil' \
  -- cleans_alone
prove "the cleanup of a \`defer\` that travelled is any closure" "$SOURCE/artifact/declarations.iyi" \
  '      cleanup.def.iyi_defer = true' '      nil' \
  -- cleans_alone
prove "what a type imports for itself stays behind" "$SOURCE/artifact/collect.iyi" \
  '    @program.type_import_names["#{type.object_id} #{@key}"]? || [] of String' '    [] of String' \
  -- scopes_alone
prove "a named mark moves the lexer's place" "$SOURCE/syntax/lexer.iyi" \
  'mark.kind == LocMark::ORIGIN || mark.kind == LocMark::NAMED' 'mark.kind == LocMark::ORIGIN' \
  -- places_writer
prove "an artifact's overloads are placed anew" "$SOURCE/semantic/top_level.iyi" \
  '    at = @program.placed_by_artifact(l, a_def)' '    at = 0' \
  -- orders_alone
prove "what an exported type includes stays behind" "$SOURCE/artifact/iyimod.iyi" \
  '        declaration.includes = modules.split("\n") if modules' '        nil' \
  -- mixes_alone
prove "what a module itself includes stays behind" "$SOURCE/artifact/declarations.iyi" \
  '    included = claims[IyiMod.claim_key("", IyiMod::INCLUDED)]?' '    included = nil.as(String?)' \
  -- mixes_alone
prove "what a module extends stays behind" "$SOURCE/artifact/declarations.iyi" \
  '    extended = claims[IyiMod.claim_key("", IyiMod::EXTENDED)]?' '    extended = nil.as(String?)' \
  -- mixes_alone
prove "a class method a hook makes again goes before those of the file" "$SOURCE/artifact/declarations.iyi" \
  $'      add_class_functions\n      if add_taken_modules\n        add_functions\n        add_class_functions\n      end' $'      if add_taken_modules\n        add_functions\n      end\n      add_class_functions' \
  -- mixes_alone
prove "a class method a hook makes again is the one there is" "$SOURCE/artifact/declarations.iyi" \
  $'        add_functions\n        add_class_functions' '        add_functions' \
  -- mixes_alone
prove "a class method of a module's file stays behind" "$SOURCE/artifact/collect.iyi" \
  '        next if compiler_made?(item) || class_object_copy?(meta, unit, item) || item.body.is_a?(Primitive)' '        next' \
  -- mixes_alone
prove "the def a class method's previous_def calls stays behind" "$SOURCE/artifact/collect.iyi" \
  '    if asks_previous?(item) && (earlier = item.previous)' '    if false && (earlier = item.previous)' \
  -- mixes_alone
prove "what a type includes is read back the last one first" "$SOURCE/artifact/declarations.iyi" \
  '    declaration.includes.reverse_each { |name| line("#{inner}include #{name}") }' '    declaration.includes.each { |name| line("#{inner}include #{name}") }' \
  -- mixes_alone
prove "an include the included module's artifact notes keeps that place" "$SOURCE/artifact/declarations.iyi" \
  '      body.noted = true' '      nil' \
  -- mixes_alone
prove "what an artifact includes in a type of the library is a note" "$SOURCE/semantic/top_level.iyi" \
  '    !place.nil? && @program.artifact_sources.has_key?(place.filename)' '    true' \
  -- strings_again
prove "a trait a module keeps to itself is written with a word no trait takes" "$SOURCE/artifact/collect.iyi" \
  'methods: carried_methods(container, type), visibility: ""' 'methods: carried_methods(container, type), visibility: "private"' \
  -- keeps_alone
prove "the initialisers of an artifact's types run in the order of its blocks" "$SOURCE/artifact/collect.iyi" \
  '    return initialiser ? initialiser.written : nil unless @held && unit' '    return initialiser ? initialiser.written : nil' \
  -- inits_again
prove "a class variable's value runs before the statements written above it" "$SOURCE/artifact/collect.iyi" \
  '        late[key] = write.index if !write.quiet && write.index > initialiser.first_loud && spots.has_key?(key)' '        nil' \
  -- started_again
prove "a private class's variables are not placed among the statements" "$SOURCE/artifact/travelling_text.iyi" \
  '        collect(node.as(VisibilityModifier).exp, statements, writes)' '        nil' \
  -- started_again
prove "a copy of a class variable is declared with its value" "$SOURCE/artifact/collect.iyi" \
  '      next if @held && value && !type.class_vars.has_key?(name) && !ModuleInitialiser.quiet?(value)' '      nil' \
  -- started_again
prove "a lib outside the module stays behind" "$SOURCE/artifact/collect.iyi" \
  '        if @held && (declaration = reopened_lib(type.as(LibType), container))' '        if false && (declaration = reopened_lib(type.as(LibType), container))' \
  -- started_again
prove "a lib's type is not declared" "$SOURCE/artifact/collect.iyi" \
  '      elsif declared.is_a?(TypeDefType)' '      elsif false && declared.is_a?(TypeDefType)' \
  -- started_again
prove "a lib's constant is taken for code that has to run" "$SOURCE/artifact/travelling_text.iyi" \
  '    elsif node.is_a?(Assign) && node.as(Assign).target.is_a?(Path)
      false' '    elsif false
      false' \
  -- started_again
prove "a value said behind the types leaves its annotations behind" "$SOURCE/artifact/collect.iyi" \
  '          note_above(spots, path, field[0], [] of String)' '          nil' \
  -- inits_again
prove "what a hook wrote is written by the artifact too" "$SOURCE/artifact/written.iyi" \
  '      next if WrittenIndex.hook_wrote?(entry.value)' '      nil' \
  -- inits_again
# No proof for add_class_var's `return if moved?`: declared in its block too, a class variable runs once, at the last
# declaration, which is the one behind the types.
prove "a type writes the first value of its trait's variable" "$SOURCE/artifact/collect.iyi" \
  '      next if value && !type.class_vars.has_key?(name) && trait_class_var?(type, name)' '      nil' \
  -- marks_again
prove "the class variables of an enum stay behind" "$SOURCE/artifact/declarations.iyi" \
  '      add_enum_vars(record.type_name)' '      nil' \
  -- marks_again
prove "the macros of an enum stay behind" "$SOURCE/artifact/collect.iyi" \
  'class_vars_written_here(type), macros: macros_on(type, true),' 'class_vars_written_here(type),' \
  -- marks_again
prove "a def the class object was given is written down as the objects' own" "$SOURCE/artifact/collect.iyi" \
  '    side.object_id != type.object_id && item.receiver.nil? && @program.inherited_copy?(item)' \
  '    false' \
  -- kinds_again
prove "a copy that lies on a nearer class's def is written down" "$SOURCE/artifact/collect.iyi" \
  '    if @program.farther_copy?(item)' \
  '    if false' \
  -- kinds_again
prove "a copy's self is the class it was given to" "$SOURCE/artifact/collect.iyi" \
  '(type = arg.restriction) ? ArgRestriction.mentions_self?(type) : false' \
  'false' \
  -- kinds_again
prove "std's == is copied over a struct's own" "$SOURCE/semantic/main_visitor.iyi" \
  'if own || hides_nearer?(match.definition, subtype)' \
  'if hides_nearer?(match.definition, subtype)' \
  -- kinds_again
prove "a def told above the class it is written in is held as a copy" "$SOURCE/semantic/main_visitor.iyi" \
  '!above.macro_def && takes_same?(above, written)' \
  'false' \
  -- kinds_again
prove "a trait's requirement is in the way of the def that meets it" "$SOURCE/semantic/main_visitor.iyi" \
  ' || declaring.is_a?(TraitType)' \
  '' \
  -- kinds_again
prove "a second copy hides nothing" "$SOURCE/semantic/main_visitor.iyi" \
  '!@program.inherited_copy?(near) || @program.farther_copy?(near)' \
  '!@program.inherited_copy?(near)' \
  -- kinds_again
prove "a def copied for a class goes on to super from there" "$SOURCE/artifact/collect.iyi" \
  '    if finder.found || item.calls_super? || item.calls_previous_def?' \
  '    if finder.found' \
  -- kinds_again
prove "a package's module is described as the program's own" "$SOURCE/artifact/write.iyi" \
  '    if ArtifactWriter.packaged?(name)' '    if false' \
  -- needs_again
prove "a module of std read back is not std's" "$SOURCE/semantic/share_reach.iyi" \
  '      source = @visitor.program.artifact_sources[file]? || file' \
  '      source = file' \
  -- guards_again
prove "a macro in a lib's body is code that runs" "$SOURCE/artifact/travelling_text.iyi" \
  '    elsif node.is_a?(MacroIf) || node.is_a?(MacroFor) || node.is_a?(MacroExpression)
      # What' \
  '    elsif false
      # What' \
  -- guards_again
prove "a word of the language is no parameter where it stands alone" "$SOURCE/syntax/parser.iyi" \
  '    return false if @def_nest == 0 ||' \
  '    return false if true ||' \
  -- guards_again
prove "a module's mark is looked for under the name of its artifact" "$SOURCE/semantic/share.iyi" \
  '      file = type.program.artifact_sources[place.filename]? || place.filename' \
  '      file = place.filename' \
  -- guards_again
prove "an until on a comparison is written without its parentheses" "$SOURCE/syntax/ast.iyi" \
  '      call.name != "[]" && call.name != "[]?"' \
  '      !["[]", "[]?", "<", "<=", ">", ">="].includes?(call.name)' \
  -- kinds_again
prove "a constant of a module read back is made whoever names it" "$SOURCE/semantic/top_level.iyi" \
  '    location.macro_expansion || !(from_artifact?(location) || ' \
  '    location.macro_expansion || !(' \
  -- kinds_again
prove "a copy hides a nearer class's def of the same parameters alone" "$SOURCE/semantic/main_visitor.iyi" \
  '      return false if one && other && apart?(one, other)' \
  '      return false if one && other && one != other' \
  -- kinds_again
prove "the member a symbol stands for has no type of its own" "$SOURCE/semantic/main_visitor.iyi" \
  '    set_type(member.as(Const).value, enum_type.as(EnumType))' \
  '    nil' \
  -- levels_again
prove "a symbol beside an operator is written in parentheses" "$SOURCE/syntax/ast.iyi" \
  ' && !(sb.placing && @args[0].is_a?(SymbolLiteral))' \
  '' \
  -- levels_again
prove "a bare block parameter is left out of a def's header" "$SOURCE/artifact/iyimod.iyi" \
  'a_def.macro_yields ? "&" : ""' \
  '""' \
  -- kinds_again
prove "a temporary of the build takes the name of one that travelled" "$SOURCE/compiler.iyi" \
  'loader.travelled_temps.each { |prefix, last| prog.normalizer.reserve_temp_vars(prefix, last) }' \
  'nil' \
  -- numbers_again
prove "a longer word is taken for super" "$SOURCE/syntax/lexer.iyi" \
  '      return true unless (found > 0 && word_byte?(text.byte_at(found - 1))) || (after < text.bytesize && word_byte?(text.byte_at(after)))' \
  '      return true' \
  -- kinds_again
prove "macro code read for what is Share knows no local but the parameters" "$SOURCE/semantic/share.iyi" \
  '    @locals << target.as(Var).name if target.is_a?(Var)' \
  '    nil' \
  -- kinds_again
prove "the def that previous_def calls is left out of a type's defs" "$SOURCE/artifact/collect.iyi" \
  '    hold_previous(key, item) if held && asks_previous?(item)' \
  '    nil' \
  -- kinds_again
prove "macro code's previous_def is not looked for" "$SOURCE/artifact/collect.iyi" \
  '    item.calls_previous_def? || item.macro_def' \
  '    item.calls_previous_def?' \
  -- kinds_again
prove "the claim on a class variable stays behind" "$SOURCE/artifact/declarations.iyi" \
  '    if @whole && (claim = @artifact.held_claims[IyiMod.claim_key(path, class_var.name)]?)' '    if claim = nil.as(String?)' \
  -- cleans_alone
prove "an impl written in a struct is asked where it lives" "$SOURCE/artifact/declarations.iyi" \
  '    node.from_artifact = true' '    nil' \
  -- cleans_alone
prove "a macro that travelled runs the program beside the artifact" "$SOURCE/macros/confinement.iyi" \
  '    @@sources[file]? || file' '    file' \
  -- cleans_alone
prove "a block's type in parentheses is not the type inside them" "$SOURCE/syntax/transformer.iyi" \
  '    block_arg.transform(self) if block_arg' '    nil' \
  -- reads_alone
prove "what is Share in an artifact is Share whatever the program adds" "$SOURCE/semantic/share.iyi" \
  '    return true if places.nil? || places.empty?' '    return true' \
  -- shares_again
prove "an artifact is read whatever its module's source says" "$SOURCE/artifact/shelf.iyi" \
  'unless IyiMod.digest(File.read(source)) == summary.hashes.source' 'unless true' \
  -- refuses_stale
prove "a module changed since its artifact was written is named as the import finds it" "$SOURCE/artifact/shelf.iyi" \
  'HostNames.native(here)} has changed' 'HostNames.native(source)} has changed' \
  -- moved_again
prove "a module whose source is here is read from its artifact" "$SOURCE/loader.iyi" \
  'return ImportTarget.new(path, kept, kept, kept) if source.nil? || path.starts_with?("std/")' 'return ImportTarget.new(path, kept, kept, kept)' \
  -- noted_again
prove "a module compiled from source beside its artifact is described over it" "$SOURCE/compiler.iyi" \
  'current = @loader.artifacts.merge(@loader.fresh_artifacts)' 'current = @loader.artifacts' \
  -- noted_again
prove "a body that travels reads past its module's imports" "$SOURCE/semantic/top_level.iyi" \
  '    return name if @artifact_sources.empty?' '    return name' \
  -- walls_again
prove "a module's functions stay behind the hooks of what it takes in" "$SOURCE/artifact/declarations.iyi" \
  '        add_functions
        add_class_functions' '        add_class_functions' \
  -- remade_again
prove "a module's variables stay behind" "$SOURCE/artifact/collect.iyi" \
  '          fields: @held ? fields_of(declared) : [] of {String, String, String},' '          fields: [] of {String, String, String},' \
  -- noted_again
prove "a default for an inherited variable stays behind" "$SOURCE/artifact/collect.iyi" \
  '    add_inherited_defaults(type.as(ModuleType), defaults, fields) if @held && defaults' '    nil' \
  -- noted_again
prove "a variable's annotations stay behind" "$SOURCE/artifact/collect.iyi" \
  '      hold_annotations(type.as(ModuleType), variable, name) if @held' '      nil' \
  -- noted_again
prove "an enum's annotations stay behind" "$SOURCE/artifact/collect.iyi" \
  '    written = @held ? read_annotations(type) : [] of String' '    written = [] of String' \
  -- noted_again
prove "an artifact's types are declared by their names" "$SOURCE/artifact/collect.iyi" \
  '    types.sorted { |a, b| places[a.name] <=> places[b.name] }' '    types.sorted { |a, b| a.name <=> b.name }' \
  -- declared_again
prove "what a type extends stays behind" "$SOURCE/artifact/collect.iyi" \
  '    hold_extended(name, extended_modules(holder))' '    nil' \
  -- declared_again
prove "a default an artifact would put in another order is written" "$SOURCE/artifact/collect.iyi" \
  '        check_default_order(unit, types)' '        nil' \
  -- declared_again
prove "includers an artifact would list in another order are written" "$SOURCE/artifact/collect.iyi" \
  '        check_includer_order(types, listed_types(unit, "includers", asks))' '        nil' \
  -- declared_again
prove "constants an artifact would list in another order are written" "$SOURCE/artifact/collect.iyi" \
  '        check_constant_order(types, listed_types(unit, "constants", asks))' '        nil' \
  -- declared_again
prove "a reopening wears an annotation declared behind the type" "$SOURCE/artifact/iyimod.iyi" \
  '    ordered.select { |declaration| declaration.kind == "annotation" } + ordered.reject { |declaration| declaration.kind == "annotation" }' '    ordered' \
  -- declared_again
prove "a reopening extends what is declared behind the type" "$SOURCE/artifact/iyimod.iyi" \
  '    block_needs(decl, "#{prefix}#{decl.name}", false, by_name, claims, aliased) if claims' '    nil' \
  -- declared_again
prove "a constant a hook writes is lost in silence" "$SOURCE/artifact/collect.iyi" \
  '      next unless asks.found || writes.found' '      next unless asks.found' \
  -- declared_again
prove "a list asked of one type is taken for every type's" "$SOURCE/artifact/collect.iyi" \
  '    return tree if path.nil?' '    return tree' \
  -- declared_again
prove "the module's own list is not looked at" "$SOURCE/artifact/collect.iyi" \
  '        next if segment.empty?' '        nil' \
  -- declared_again
prove "what extends the type that asks is not looked at" "$SOURCE/artifact/collect.iyi" \
  '    tree.select { |type| named.any? { |one| one.object_id == type.object_id || descends?(type, one) || descends?(type.metaclass, one) } }' '    tree.select { |type| named.any? { |one| one.object_id == type.object_id || descends?(type, one) } }' \
  -- declared_again
prove "a hook over the whole program is left out in silence" "$SOURCE/artifact/collect.iyi" \
  '        check_finished_hooks' '        nil' \
  -- declared_again
# kept_again: the names a reader would lose.
kept_again() {
  mutant || return 2
  kept_refused "$WORK/mutant" >"$WORK/read.log" 2>&1
}
prove "a replaced pub def is written without its mark" "$SOURCE/artifact/collect.iyi" \
  '        check_name_kept(unit, name) if @held' '        nil' \
  -- kept_again
prove "a replaced pub macro is written without its mark" "$SOURCE/artifact/collect.iyi" \
  '      return if macros.any? { |item| item.visibility == Visibility::Public }' '      return' \
  -- kept_again

prove "an artifact's initialiser is its module's, among the others" "$SOURCE/semantic/reach_proof.iyi" \
  '    loaded[file]? || file' '    file' \
  -- claims_again
echo "  $MUTATIONS_RUN mutations tried"
echo
if [ "$status" -eq 0 ]; then
  echo "ALL SELFHOST ARTIFACT CHECKS PASSED"
else
  echo "SELFHOST ARTIFACT CHECKS FAILED"
fi
exit $status
