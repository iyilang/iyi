#!/usr/bin/env bash
# `iyi init` writes a project that runs - two files, the manifest and the
# root module its name promises - and refuses to write over one.
#
#     bash bench/init_project.sh
#
# The verb was refused for as long as this fork has had a binary: `init`
# sat in the list of verbs that belong to Crystal, and the refusal told the
# reader to run it "with the `crystal` binary in this checkout" - a person
# who installed the zip has neither. It then wrote four files, an entry, a
# module it imported and a test, which every project began by deleting.
# Now `iyi init kemal` is `iyi.mod` and `kemal.iyi`, and the claim is that
# both are right the moment they land: the module runs, a consumer's
# `import` of the package reads it, and a second `init` changes not one
# byte. Exits non-zero if any of that does not hold.

set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
IYI="${IYI:-$REPO/bin/iyi}"
WORK="$(mktemp -d)"
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    REPO="$(cygpath -m "$REPO")"
    WORK="$(cygpath -m "$WORK")"
    ;;
esac
trap 'rm -rf "$WORK"' EXIT

export IYI_PATH="$REPO/src"
status=0

say() {
  if [ "$2" -eq 0 ]; then
    echo "  ok   $1"
  else
    echo "  FAIL $1"
    status=1
  fi
}

cd "$WORK" || exit 1

# ── the project, and what it does on arrival ─────────────────────────────
"$IYI" init example.com/me/hello app > init.txt 2>&1
say "init writes a project and says what it wrote" \
  "$([ $? -eq 0 ] && grep -qE 'wrote app[/\\]hello.iyi' init.txt && grep -q 'run hello.iyi' init.txt; echo $?)"
say "two files and no more: iyi.mod and hello.iyi" \
  "$([ "$(ls app | sort | tr '\n' ' ')" = "hello.iyi iyi.mod " ]; echo $?)"
grep -q '^module example.com/me/hello$' app/iyi.mod
say "the manifest names the module" $?
grep -q '^module hello$' app/hello.iyi
say "the file is the root module the name promises" $?

(cd app && "$IYI" run hello.iyi) > run.txt 2>&1
say "it runs: $(tail -1 run.txt)" "$([ "$(tail -1 run.txt)" = "hello from hello" ]; echo $?)"

(cd app && "$IYI" run .) > project.txt 2>&1
say "run . finds the module written by init" "$([ $? -eq 0 ] && cmp -s run.txt project.txt; echo $?)"
(cd app && "$IYI" build . && ./hello) > built.txt 2>&1
say "build . names the executable after the root module" "$([ $? -eq 0 ] && cmp -s run.txt built.txt; echo $?)"

mkdir -p project/src
(cd project && "$IYI" run .) > missing.txt 2>&1
say "run . explains a missing entry" "$([ $? -ne 0 ] && grep -q 'no entry file' missing.txt; echo $?)"
(cd project && "$IYI" build .) > missing.txt 2>&1
say "build . explains a missing entry" "$([ $? -ne 0 ] && grep -q 'build: no entry file' missing.txt; echo $?)"
printf 'puts "root"\n' > project/main.iyi
(cd project && "$IYI" run .) > root.txt 2>&1
say "run . finds main.iyi" "$([ $? -eq 0 ] && grep -qx root root.txt; echo $?)"
(cd project && "$IYI" build . && ./main) > built.txt 2>&1
say "build . finds main.iyi" "$([ $? -eq 0 ] && grep -qx root built.txt; echo $?)"
printf 'puts Program.args[0]\n' > project/src/main.iyi
(cd project && "$IYI" run . -- "from src") > src.txt 2>&1
say "run . prefers src/main.iyi and forwards arguments" "$([ $? -eq 0 ] && grep -qx 'from src' src.txt; echo $?)"
(cd project && "$IYI" build . -o custom && ./custom "from src") > built.txt 2>&1
say "build . prefers src/main.iyi and respects -o" "$([ $? -eq 0 ] && grep -qx 'from src' built.txt; echo $?)"
(
  export IYI_CACHE_DIR="$WORK/cache"
  cd app || exit 1
  "$IYI" build hello.iyi -o demo && "$IYI" build hello.iyi -o changed || exit 1
  suffix=""
  if [ -f demo.exe ]; then suffix=".exe"; fi
  printf 'replacement\n' > "changed$suffix"
  "$IYI" clean --dry-run | grep -q demo && [ -f "demo$suffix" ] || exit 1
  (cd .. && "$IYI" clean) && [ -f "demo$suffix" ] || exit 1
  "$IYI" clean && [ ! -f "demo$suffix" ] && [ -f hello.iyi ] &&
    grep -qx replacement "changed$suffix" && "$IYI" clean
)
say "clean only removes unchanged local executables and supports a dry run" $?

"$IYI" doctor > doctor.txt 2>&1
say "doctor verifies a native build" "$([ $? -eq 0 ] && grep -q 'Native build: OK' doctor.txt; echo $?)"
IYI_PATH="$WORK/missing" "$IYI" doctor > doctor.txt 2>&1
say "doctor names a missing prelude" "$([ $? -ne 0 ] && grep -q IYI_PATH doctor.txt; echo $?)"

# A consumer's `import` of the package reads that file: the root module is
# what `import example.com/me/hello` means.
mkdir -p user && printf 'module example.com/me/user\nrequire example.com/me/hello v0.0.1\nreplace example.com/me/hello => ../app\n' > user/iyi.mod
printf 'import example.com/me/hello\n' > user/main.iyi
(cd user && "$IYI" run main.iyi) > use.txt 2>&1
say "a consumer's import of the package reads it" "$([ "$(tail -1 use.txt)" = "hello from hello" ]; echo $?)"

# ── nothing written twice ────────────────────────────────────────────────
before="$(cat app/iyi.mod app/hello.iyi | cksum)"
"$IYI" init example.com/me/hello app > again.txt 2>&1
rc=$?
after="$(cat app/iyi.mod app/hello.iyi | cksum)"
say "a second init is refused by name" \
  "$([ $rc -ne 0 ] && grep -q 'already has `iyi.mod`' again.txt; echo $?)"
say "and changes not one byte" "$([ "$before" = "$after" ]; echo $?)"

# The next step, as lines any shell takes: a `cd` of its own, quoted
# when the directory has a space, and none into the directory it is in.
# It was one line joined with `&&`, which Windows PowerShell 5.1 refuses,
# and the directory went unquoted.
"$IYI" init example.com/me/spaced "my app" > spaced.txt 2>&1
say "the next step is a cd of its own, quoted, and a run" \
  "$(grep -qx 'cd "my app"' spaced.txt && grep -q '^iyi run spaced.iyi' spaced.txt && ! grep -q '&&' spaced.txt; echo $?)"
mkdir -p inplace && (cd inplace && "$IYI" init example.com/me/inplace .) > inplace.txt 2>&1
say "and no cd into the directory it is in" "$([ -f inplace/inplace.iyi ] && ! grep -q "^cd " inplace.txt; echo $?)"
# Quoted for whatever a shell would read as more than a name: `cd x;y` was
# printed bare and ran `cd x`, then `y`; `cd d$x` went to `d`. Double quotes
# where all three shells read them alike, single where `$` is inside.
"$IYI" init example.com/me/semi 'x;y' > semi.txt 2>&1
"$IYI" init example.com/me/dollar 'd$x' > dollar.txt 2>&1
say "a directory with ; or \$ in its name is one word to cd" \
  "$(grep -qx 'cd "x;y"' semi.txt && grep -qx "cd 'd\$x'" dollar.txt; echo $?)"

# ── the name, the current directory, and the refusals ────────────────────
mkdir -p here && (cd here && "$IYI" init kemal) > here.txt 2>&1
say "init kemal writes iyi.mod and kemal.iyi into the current directory" \
  "$([ "$(ls here | sort | tr '\n' ' ')" = "iyi.mod kemal.iyi " ] && grep -q '^module kemal$' here/iyi.mod; echo $?)"
"$IYI" init github.com/me/iyi-web dash > dash.txt 2>&1
say "a repository name with - is a module name with _" \
  "$([ -f dash/iyi_web.iyi ] && grep -q '^module iyi_web$' dash/iyi_web.iyi; echo $?)"
# And a consumer's import of it reads that file, by the package's short name
# and by its whole path, bare and bringing a name in: the import looked for
# `iyi-web.iyi`, which no module can be named, and the names half of it for
# a type called `Iyi-web` (#328).
printf '\npub def greeting : String\n  "hi from iyi_web"\nend\n' >> dash/iyi_web.iyi
mkdir -p dashuser && printf 'module example.com/me/dashuser\nrequire github.com/me/iyi-web v0.0.1 as web\nreplace github.com/me/iyi-web => ../dash\n' > dashuser/iyi.mod
printf 'import web\n' > dashuser/short.iyi
printf 'import github.com/me/iyi-web\n' > dashuser/full.iyi
printf 'import web::*\nputs greeting\n' > dashuser/short_names.iyi
printf 'import github.com/me/iyi-web::{greeting}\nputs greeting\n' > dashuser/full_names.iyi
for file in short full short_names full_names; do
  (cd dashuser && "$IYI" run "$file.iyi") > "dash_$file.txt" 2>&1
done
say "a consumer imports it by its short name and by its path" \
  "$([ "$(tail -1 dash_short.txt)" = "hello from iyi_web" ] && [ "$(tail -1 dash_full.txt)" = "hello from iyi_web" ]; echo $?)"
say "a consumer brings a name in by the short name and by the path" \
  "$([ "$(tail -1 dash_short_names.txt)" = "hi from iyi_web" ] && [ "$(tail -1 dash_full_names.txt)" = "hi from iyi_web" ]; echo $?)"
"$IYI" init example.com/me/lib/v2 major > major.txt 2>&1
say "a /v2 suffix is a version, and the file is the name before it" "$([ -f major/lib.iyi ]; echo $?)"
"$IYI" init "example.com/me/../app" bad > bad.txt 2>&1
say "a path the manifest would refuse is refused before anything is written" \
  "$([ $? -ne 0 ] && grep -q 'is not a module path' bad.txt && [ ! -e bad ]; echo $?)"
# A newline in the path made two directives of `module <path>`: `module x`
# and a `require` nobody asked for were written, exit 0.
"$IYI" init "$(printf 'x\nrequire a.b/c v1.0.0\n#/hello')" inj > inj.txt 2>&1
say "a path with a newline in it is refused, and nothing written" \
  "$([ $? -ne 0 ] && grep -q 'is not a module path' inj.txt && [ ! -e inj ]; echo $?)"
# A name whose camelcase is a type of the prelude names that type: `init
# class` wrote `module class`, whose first run was "Class is not a module,
# it's a metaclass", and `string`, `set`, `file` and twenty more wrote a
# project that did not build. Refused by name, and nothing written.
"$IYI" init example.com/me/string clash > clash.txt 2>&1
say "a name that is a prelude type is refused, naming the type" \
  "$([ $? -ne 0 ] && grep -q "String is already the prelude's class" clash.txt && [ ! -e clash ]; echo $?)"
"$IYI" init class klass > klass.txt 2>&1
say "and so is one that is the prelude's metaclass" \
  "$([ $? -ne 0 ] && grep -q "Class is already the prelude's metaclass" klass.txt && [ ! -e klass ]; echo $?)"
# No module path is the current directory's name (#156), held to the same
# checks as a typed one. A valid path whose last segment cannot name a root
# module is refused, as is an invalid path, without writing anything.
mkdir -p my-project && (cd my-project && "$IYI" init) > inferred.txt 2>&1
say "no module path is the directory's name, and init says so" \
  "$([ $? -eq 0 ] && grep -q '^module my-project$' my-project/iyi.mod && grep -q '^module my_project$' my-project/my_project.iyi && grep -q 'using my-project, this directory' inferred.txt; echo $?)"
mkdir -p MyProject && (cd MyProject && "$IYI" init) > upper.txt 2>&1
say "a path whose last segment cannot name a module is refused, and nothing written" \
  "$([ $? -ne 0 ] && grep -q "'MyProject'.*cannot name a module" upper.txt && [ -z "$(ls MyProject)" ]; echo $?)"
mkdir -p 'bad name' && (cd 'bad name' && "$IYI" init) > invalid.txt 2>&1
say "a directory name that is not a module path is refused, and nothing written" \
  "$([ $? -ne 0 ] && grep -q "this directory's name, 'bad name', is not one" invalid.txt && grep -q 'example.com/me/hello' invalid.txt && [ -z "$(ls 'bad name')" ]; echo $?)"
mkdir -p dot && (cd dot && "$IYI" init .) > dot.txt 2>&1
say "init . is refused, pointing at init with no arguments" \
  "$([ $? -ne 0 ] && grep -q 'with no arguments' dot.txt && [ -z "$(ls dot)" ]; echo $?)"
"$IYI" init --help > help.txt 2>&1
say "--help is init's own usage" "$(head -1 help.txt | grep -q '^Usage: .* init MODULE'; echo $?)"
# The top-level help describes the verb too, and it kept describing the
# four files after `init` stopped writing them: "iyi.mod, main.iyi, a
# module and a test". Held to what `init kemal` wrote above.
"$IYI" help > top.txt 2>&1
init_line="$(grep -m1 '^ *init ' top.txt)"
say "iyi help's init line names what init writes, and nothing it does not" \
  "$(echo "$init_line" | grep -q 'iyi.mod' && ! echo "$init_line" | grep -qE 'main\.iyi|test'; echo $?)"

echo
if [ "$status" -eq 0 ]; then
  echo "init gate: every step held"
else
  echo "init gate: a step failed"
fi
exit "$status"
