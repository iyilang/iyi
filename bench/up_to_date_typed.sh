#!/usr/bin/env bash
# Exercise the self-hosted driver's recorded inputs against real builds.
set -eu
REPO="$(cd "$(dirname "$0")/.." && pwd)"
STAGE1="${STAGE1:-$REPO/.build/iyi-stage1}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/tmp" "$WORK/cache" "$WORK/app"
EXE=""
NATIVE_TMP="$WORK/tmp"
NATIVE_CACHE="$WORK/cache"
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*)
    EXE=".exe"
    STAGE1="$(cygpath -m "$STAGE1")"
    NATIVE_TMP="$(cygpath -m "$WORK/tmp")"
    NATIVE_CACHE="$(cygpath -m "$WORK/cache")"
    ;;
esac
export TMPDIR="$NATIVE_TMP" IYI_CACHE_DIR="$NATIVE_CACHE" IYI_PATH="${IYI_PATH:-$REPO/src}"
cd "$WORK/app"
printf 'module app\n' > iyi.mod
cat > main.iyi <<'EOF'
import dep
fun main(argc : Int32, argv : Pointer(Pointer(UInt8))) : Int32
  dep_value
end
EOF
printf 'fun dep_value : Int32\n  20\nend\n' > dep.iyi
build() { "$STAGE1" build --prelude=empty -o "program$EXE" main.iyi >"$WORK/build.log" 2>&1; }
rebuilt() {
  build || { cat "$WORK/build.log"; exit 1; }
  if grep -q ' is up to date' "$WORK/build.log"; then
    echo "FAIL: $1 skipped"; exit 1
  fi
  echo "PASS: $1 rebuilt"
}
skipped() {
  build || { cat "$WORK/build.log"; exit 1; }
  grep -q ' is up to date' "$WORK/build.log" || { echo "FAIL: $1 rebuilt"; cat "$WORK/build.log"; exit 1; }
  echo "PASS: $1 skipped"
}
rebuilt initial
skipped unchanged
python3 - "$STAGE1" "$NATIVE_CACHE" "$EXE" <<'PY'
import pathlib, subprocess, sys

output = 'program' + sys.argv[3]
cmd = [sys.argv[1], 'build', '--prelude=empty', '-o', output, 'main.iyi']
root = pathlib.Path.cwd().resolve()
records = [p for p in pathlib.Path(sys.argv[2]).glob('up-to-date-*') if not p.name.endswith('.lock')]
if len(records) != 1:
    raise SystemExit('FAIL: expected exactly one build record, found %d' % len(records))
record = records[0]
cases = []
for line in record.read_text().splitlines()[1:]:
    # `f` is a file or a directory the build asked for; the lines before are what it was asked with.
    if not line.startswith('f '):
        continue
    _, encoded, value = line.split(' ')
    path = pathlib.Path(bytes.fromhex(encoded).decode()).resolve()
    stamp = bytes.fromhex(value).decode()
    if not path.is_relative_to(root) or path == root / output:
        continue
    if stamp.startswith('file:'):
        cases.append((path, True))
    elif stamp == 'absent' and path.parent.is_dir():
        cases.append((path, False))
if not cases:
    raise SystemExit('FAIL: no fixture inputs recorded')
subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
for path, exists in cases:
    baseline = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
    if b' is up to date' not in baseline.stdout:
        raise SystemExit('FAIL: mutation baseline rebuilt: ' + str(path))
    old = path.read_bytes() if exists else None
    try:
        # A line before the rest moves every line after it; a comment after the code would be the same program.
        path.write_bytes(b'\n' + old if exists else b'\n')
        result = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if b' is up to date' in result.stdout:
            raise SystemExit('FAIL: mutation skipped: ' + str(path))
    finally:
        if exists:
            path.write_bytes(old)
        else:
            path.unlink()
    subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
    print('PASS: recorded input mutation:', path.relative_to(root))
PY
printf '\nfun source_change : Int32\n  1\nend\n' >> main.iyi
rebuilt source
skipped source-stable
printf '\n# dependency change\nfun dependency_change : Int32\n  1\nend\n' >> dep.iyi
rebuilt dependency
skipped dependency-stable
# What a shell says of itself is another build's only where a macro asks for it.
(export OLDPWD=/another SHLVL=7 WINDOWID=9; skipped another-window) || exit 1
(export LANG=another; rebuilt another-variable) || exit 1
rebuilt variable-as-it-was
cp main.iyi "$WORK/main.kept"
printf '\n{%% if env("WINDOWID") == "9" %%}\nfun ninth : Int32\n  9\nend\n{%% end %%}\n' >> main.iyi
(export WINDOWID=8; rebuilt window-asked; skipped window-asked-stable) || exit 1
(export WINDOWID=9; rebuilt window-changed) || exit 1
(export WINDOWID=9 SHLVL=8; skipped window-kept) || exit 1
cp "$WORK/main.kept" main.iyi
rebuilt window-not-asked
skipped window-not-asked-stable
# The words of a comment are in no program; its line is.
sed 's/# dependency change/# the dependency, changed/' dep.iyi >"$WORK/dep.new" && cp "$WORK/dep.new" dep.iyi
skipped comment-reworded
printf '# a line more\n' >> dep.iyi
skipped comment-after-the-code
printf '\n\n   # and another, indented\n' >> dep.iyi
skipped lines-after-the-code
cp dep.iyi "$WORK/dep.kept"
printf '# {%% a macro in a comment %%}\n' >> dep.iyi
rebuilt macro-after-the-code
cp "$WORK/dep.kept" dep.iyi
rebuilt macro-gone
printf 'fun more : Int32\n  1\nend\n' >> dep.iyi
rebuilt code-after-the-comments
cp "$WORK/dep.kept" dep.iyi
rebuilt code-gone
{ echo '# a line before'; cat "$WORK/dep.kept"; } > dep.iyi
rebuilt comment-added
sed 's/  20/  21 # was 20/' dep.iyi >"$WORK/dep.new" && cp "$WORK/dep.new" dep.iyi
rebuilt code-beside-comment
sed 's/  21 # was 20/  20 # was 21/' dep.iyi >"$WORK/dep.new" && cp "$WORK/dep.new" dep.iyi
rebuilt code-and-comment
# A macro that reads the file reads its comments.
cp main.iyi "$WORK/main.kept"
printf '\n{%% if read_file("dep.iyi").includes?("was 22") %%}\nfun read : Int32\n  9\nend\n{%% end %%}\n' >> main.iyi
rebuilt reader
sed 's/# was 21/# was 22/' dep.iyi >"$WORK/dep.new" && cp "$WORK/dep.new" dep.iyi
rebuilt comment-read-by-a-macro
{ echo '# and more'; cat "$WORK/main.kept"; } > main.iyi
rebuilt reader-gone
sed 's/# and more/# or less/' main.iyi >"$WORK/main.new" && cp "$WORK/main.new" main.iyi
skipped entry-comment-reworded
# A macro that asks something other than a file's words leaves the comments of its own file out of the program:
# the compiler looks for that file only to say what the macro may read.
cp dep.iyi "$WORK/dep.kept"
printf 'fun dep_value : Int32\n  {{ env("UPTODATE_VALUE") || 20 }}\nend\n# a word\n' > dep.iyi
rebuilt plain-env-macro
sed 's/# a word/# another word/' dep.iyi >"$WORK/dep.new" && cp "$WORK/dep.new" dep.iyi
skipped comment-in-a-macro-file
# A macro that reads its own file reads its comments, however it names it.
printf 'fun dep_value : Int32\n  20\nend\nfun dep_length : Int32\n  {{ read_file(__FILE__).size }}\nend\n# a word\n' > dep.iyi
rebuilt reads-itself
sed 's/# a word/# another word/' dep.iyi >"$WORK/dep.new" && cp "$WORK/dep.new" dep.iyi
rebuilt comment-in-a-file-that-reads-itself
if ln -s "$WORK/app/dep.iyi" "$WORK/app/mirror.txt" 2>/dev/null && [ -L "$WORK/app/mirror.txt" ]; then
  sed 's/__FILE__/"mirror.txt"/' dep.iyi >"$WORK/dep.new" && cp "$WORK/dep.new" dep.iyi
  rebuilt reads-itself-through-a-link
  sed 's/# another word/# a word/' dep.iyi >"$WORK/dep.new" && cp "$WORK/dep.new" dep.iyi
  rebuilt comment-in-a-file-that-reads-itself-through-a-link
fi
rm -f mirror.txt
cp "$WORK/dep.kept" dep.iyi
rebuilt dep-as-it-was
# A library in the program's own tree, as the compiler's is, has its comments reused too: the prelude is looked
# for, to say which directories are the library's, and read as a source of the program.
mkdir -p library
cp -R "$REPO/src/iyi" "$REPO/src/std" "$REPO/src/IYI_VERSION" library/
printf 'puts "library"\n' > uses.iyi
library_build() {
  IYI_PATH=library IYI_CACHE_DIR="$NATIVE_CACHE/../library-cache" \
    "$STAGE1" build -o "uses$EXE" uses.iyi >"$WORK/build.log" 2>&1 || { cat "$WORK/build.log"; exit 1; }
}
library_build
printf '# a word in the prelude\n' >> library/iyi/prelude.iyi
library_build
grep -q ' is up to date' "$WORK/build.log" || { echo "FAIL: comment-in-the-prelude rebuilt"; exit 1; }
echo "PASS: comment-in-the-prelude skipped"
# A --release build whose lowered program is the last one's writes that build's executable again and runs no pass
# (Compiler#output_memo); any other is compiled.
mkdir -p "$WORK/kept"
cd "$WORK/kept"
# The `fun` is written for its name: a backtrace's, which is not its symbol.
printf '@[Unsafe("c")]\nimport std/int\n\nfun alpha = "shared_symbol"(x : Int32) : Int32\n  x &+ 1\nend\n\ndef shout(word : String) : String\n  "#{word}!"\nend\nputs shout("kept")\n' >kept.iyi
kept_build() {
  IYI_CACHE_DIR="$NATIVE_CACHE/../kept-cache" "$STAGE1" build --release -s -o "kept$EXE" "$@" kept.iyi >"$WORK/kept.log" 2>&1 ||
    { cat "$WORK/kept.log"; exit 1; }
}
unused=0
unread() { unused=$((unused + 1)); printf 'UNREAD_%s = %s\n' "$unused" "$unused" >>kept.iyi; }
written() { # written again|compiled WORD LABEL [build's words...]
  local how=$1 word=$2 label=$3 got=compiled
  shift 3
  kept_build "$@"
  ! grep -q 'its executable is kept' "$WORK/kept.log" || got=again
  if [ "$got" != "$how" ] || [ "$("./kept$EXE" | tr -d '\r')" != "$word!" ]; then
    echo "FAIL: $label: $got, and it says '$("./kept$EXE")'"; cat "$WORK/kept.log"; exit 1
  fi
  echo "PASS: $label"
}
as_forced() {
  cp "kept$EXE" "$WORK/kept.was"
  kept_build --force
  cmp -s "kept$EXE" "$WORK/kept.was" || { echo "FAIL: $1 is not what a forced build writes"; exit 1; }
  echo "PASS: $1 is what a forced build writes"
}
written compiled kept kept-first
unread
written again kept kept-unread-constant
as_forced kept-unread-constant
unread
written compiled kept kept-forced --force
sed 's/shout("kept")/shout("other")/' kept.iyi >"$WORK/kept.new" && cp "$WORK/kept.new" kept.iyi
written compiled other kept-code-changed
unread
printf 'x' >>"kept$EXE"
written compiled other kept-output-changed
unread
rm "kept$EXE"
written compiled other kept-output-gone
sed 's/fun alpha/fun beta/' kept.iyi >"$WORK/kept.new" && cp "$WORK/kept.new" kept.iyi
written compiled other kept-function-renamed
as_forced kept-function-renamed
# The lines the program names are in it: code that only moved is another program.
{ echo '# a line before'; cat kept.iyi; } >"$WORK/kept.new" && cp "$WORK/kept.new" kept.iyi
written compiled other kept-lines-moved
as_forced kept-lines-moved
cd "$WORK/app"
rm -rf library uses.iyi "uses$EXE" uses.dwarf
# Nor where the directory is reached by a link, and the entry is read under both names of it.
if ln -s "$WORK/app" "$WORK/linked" 2>/dev/null && [ -L "$WORK/linked" ]; then
  mkdir "$WORK/linked-cache"
  (
    export IYI_CACHE_DIR="$NATIVE_CACHE/../linked-cache"
    cd "$WORK/linked"
    rebuilt linked-directory
    sed 's/# or less/# and more/' main.iyi >"$WORK/main.new" && cp "$WORK/main.new" main.iyi
    skipped linked-entry-comment-reworded
  ) || exit 1
  build
fi
printf '\n# manifest change\n' >> iyi.mod
rebuilt manifest
skipped manifest-stable
# iyi.sum is read whenever the manifest is: a change to it, or its first appearance, is a different build.
printf '\n' > iyi.sum
rebuilt sum-created
skipped sum-created-stable
printf '\n\n' > iyi.sum
rebuilt sum-changed
rm iyi.sum
rebuilt sum-removed
skipped sum-removed-stable
# A file the build writes beside the program (a Mach-O's line tables) is part of its output.
if [ -f "program.dwarf" ]; then
  rm "program.dwarf"
  rebuilt companion-deleted
  skipped companion-stable
  printf x >> "program.dwarf"
  rebuilt companion-edited
  skipped companion-edited-stable
fi
if [ -z "$EXE" ]; then
  chmod a-x "program$EXE"
  rebuilt output-permissions
  skipped permissions-stable
fi
printf x >> "program$EXE"
rebuilt output-content
skipped output-stable
rm "program$EXE"
rebuilt missing-output
skipped missing-output-stable
python3 - "$NATIVE_CACHE" <<'PY'
import pathlib, sys
records = [p for p in pathlib.Path(sys.argv[1]).glob('up-to-date-*') if not p.name.endswith('.lock')]
assert len(records) == 1
lines = records[0].read_text().splitlines()
records[0].write_text('\n'.join(lines[:2]) + '\n')
PY
rebuilt truncated-record
skipped record-stable
"$STAGE1" build --force --prelude=empty -o "program$EXE" main.iyi >"$WORK/build.log" 2>&1 || { cat "$WORK/build.log"; exit 1; }
! grep -q ' is up to date' "$WORK/build.log" || { echo 'FAIL: force skipped'; exit 1; }
echo 'PASS: force rebuilt'
skipped force-successor
"$STAGE1" build -D --force --no-color --prelude=empty -o "program$EXE" main.iyi >"$WORK/build.log" 2>&1 || { cat "$WORK/build.log"; exit 1; }
"$STAGE1" build -D --no-color --prelude=empty -o "program$EXE" main.iyi >"$WORK/build.log" 2>&1 || { cat "$WORK/build.log"; exit 1; }
! grep -q ' is up to date' "$WORK/build.log" || { echo 'FAIL: literal define collided'; exit 1; }
echo 'PASS: literal --force define invalidated'
rebuilt normal-after-define
skipped normal-after-define-stable
mkdir mods
rebuilt workspace-made
skipped workspace-made-stable
rmdir mods
rebuilt workspace-gone
# `check`: a program that passed with nothing to say passes again unread, and any other is checked.
check() { "$STAGE1" check --stats --prelude=empty "$@" main.iyi >"$WORK/check.log" 2>&1; }
checked() {
  check || { cat "$WORK/check.log"; exit 1; }
  grep -q '^Up-to-date check: checking: ' "$WORK/check.log" && grep -q '^Bodies:' "$WORK/check.log" || { echo "FAIL: $1 was not checked"; cat "$WORK/check.log"; exit 1; }
  echo "PASS: $1 checked"
}
unread() {
  check || { cat "$WORK/check.log"; exit 1; }
  grep -q '^Bodies:' "$WORK/check.log" && { echo "FAIL: $1 checked again"; cat "$WORK/check.log"; exit 1; }
  echo "PASS: $1 passed unread"
}
checked first-check
unread check-unchanged
printf '\n# another change\nfun another_change : Int32\n  1\nend\n' >> dep.iyi
checked check-dependency
unread check-dependency-stable
sed 's/# another change/# another one/' dep.iyi >"$WORK/dep.new" && cp "$WORK/dep.new" dep.iyi
unread check-comment-reworded
cp dep.iyi "$WORK/dep.kept"
printf '\nfun broken : Int32\n  "text"\nend\n' >> dep.iyi
for turn in 1 2; do
  if check; then echo "FAIL: a program with an error passed, turn $turn"; exit 1; fi
done
echo 'PASS: an error is found each time'
cp "$WORK/dep.kept" dep.iyi
unread check-as-it-was
if check -D spare && grep -q '^Up-to-date check: checking: ' "$WORK/check.log"; then
  echo 'PASS: another command line is checked'
else
  echo 'FAIL: a flag did not have the program checked'; cat "$WORK/check.log"; exit 1
fi
checked check-flag-gone
# A build of the program leaves its record alone, and the other way round.
rebuilt after-check
unread check-after-build
skipped build-after-check
cat > noted.iyi <<'EOF'
@[Deprecated("no more")]
def old : Int32
  3
end
fun main(argc : Int32, argv : Pointer(Pointer(UInt8))) : Int32
  old
end
EOF
for turn in 1 2; do
  "$STAGE1" check --prelude=empty noted.iyi >"$WORK/noted.$turn" 2>&1 || { cat "$WORK/noted.$turn"; exit 1; }
done
if [ -s "$WORK/noted.1" ] && cmp -s "$WORK/noted.1" "$WORK/noted.2"; then
  echo 'PASS: a warning is given each time'
else
  echo 'FAIL: the second check of a program with a warning does not give it'; cat "$WORK/noted.1" "$WORK/noted.2"; exit 1
fi
# `iyi run` keeps the program as a build does, for each command line. Its own arguments build nothing.
cat > told.iyi <<'EOF'
fun main(argc : Int32, argv : Pointer(Pointer(UInt8))) : Int32
  argc &+ 10 # as many as it was given
end
EOF
ran() { # ran STATUS WORDS built|kept ARG...: the run ends with STATUS and says whether it built
  local want=$1 words=$2 how=$3 rc=0
  shift 3
  "$STAGE1" run --stats --prelude=empty told.iyi "$@" >"$WORK/ran.log" 2>&1 || rc=$?
  [ "$rc" -eq "$want" ] || { echo "FAIL: $words ended with $rc, not $want"; cat "$WORK/ran.log"; exit 1; }
  case "$(grep -c '^Link:' "$WORK/ran.log")$how" in
    1built|0kept) echo "PASS: $words, $how" ;;
    *) echo "FAIL: $words is not $how"; cat "$WORK/ran.log"; exit 1 ;;
  esac
}
ran 11 run-first built
ran 11 run-again kept
ran 13 run-with-arguments kept -- one two
sed 's/as many as/how many/' told.iyi >"$WORK/told.new" && cp "$WORK/told.new" told.iyi
ran 11 run-comment-reworded kept
sed 's/&+ 10/\&+ 20/' told.iyi >"$WORK/told.new" && cp "$WORK/told.new" told.iyi
ran 21 run-edited built
for file in "$NATIVE_CACHE"/ran-*-told$EXE; do printf x >> "$file"; done
ran 21 run-damaged built
"$STAGE1" run --prelude=empty -D spare told.iyi >/dev/null 2>&1 || true
ran 21 run-beside-another-command-line kept
"$STAGE1" run --prelude=empty noted.iyi >"$WORK/noted.1" 2>&1 || true
"$STAGE1" run --prelude=empty noted.iyi >"$WORK/noted.2" 2>&1 || true
if [ -s "$WORK/noted.1" ] && cmp -s "$WORK/noted.1" "$WORK/noted.2" && ! ls "$NATIVE_CACHE"/ran-*-noted* "$NATIVE_CACHE"/iyi-run-* >/dev/null 2>&1; then
  echo 'PASS: a run with a warning gives it each time and leaves no program'
else
  echo 'FAIL: a run with a warning'; cat "$WORK/noted.1" "$WORK/noted.2"; ls "$NATIVE_CACHE"; exit 1
fi
{ echo; cat told.iyi; } > "$WORK/told.new" && cp "$WORK/told.new" told.iyi
for turn in 1 2 3 4; do
  ( rc=0; "$STAGE1" run --prelude=empty told.iyi || rc=$?; echo "$rc" > "$WORK/at-once.$turn" ) &
done
wait
[ "$(cat "$WORK"/at-once.*)" = "$(printf '21\n21\n21\n21')" ] || { echo 'FAIL: four runs at once'; cat "$WORK"/at-once.*; exit 1; }
echo 'PASS: four runs at once'
# A program that goes on holds nobody up: the lock is let go once it runs.
printf 'sleep 20000 if Program.args.size == 1\nputs Program.args.size\n' > waits.iyi
"$STAGE1" run waits.iyi >"$WORK/waits" 2>&1 || { cat "$WORK/waits"; exit 1; }
"$STAGE1" run waits.iyi -- on >"$WORK/waits.on" 2>&1 &
going=$!
sleep 1
began=$SECONDS
"$STAGE1" run waits.iyi >"$WORK/waits" 2>&1 || { cat "$WORK/waits"; exit 1; }
took=$((SECONDS - began))
# Nor is the program that goes on in the way of the one an edit makes.
printf 'puts "edited"\n' >> waits.iyi
"$STAGE1" run waits.iyi >"$WORK/waits.edited" 2>&1 || { cat "$WORK/waits.edited"; exit 1; }
kill "$going" 2>/dev/null || true
wait "$going" 2>/dev/null || true
[ "$took" -lt 15 ] && [ "$(tr -d '\r' <"$WORK/waits")" = 0 ] || { echo "FAIL: a run waited $took s for the one before it"; cat "$WORK/waits"; exit 1; }
echo 'PASS: a program that goes on holds no other run up'
[ "$(tr -d '\r' <"$WORK/waits.edited" | tr '\n' ' ')" = '0 edited ' ] || { echo 'FAIL: an edit while the program runs'; cat "$WORK/waits.edited"; exit 1; }
echo 'PASS: an edit while the program runs'
cat > race.iyi <<'EOF'
fun main(argc : Int32, argv : Pointer(Pointer(UInt8))) : Int32
  {% if flag?(:race_a) %} 1 {% else %} 2 {% end %}
end
EOF
"$STAGE1" build --prelude=empty -D race_a -o "race$EXE" race.iyi >"$WORK/a.log" 2>&1 &
a=$!
"$STAGE1" build --prelude=empty -D race_b -o "race$EXE" race.iyi >"$WORK/b.log" 2>&1 &
b=$!
wait "$a" || { cat "$WORK/a.log"; exit 1; }
wait "$b" || { cat "$WORK/b.log"; exit 1; }
for pair in 'race_a 1' 'race_b 2'; do
  set -- $pair
  "$STAGE1" build --prelude=empty -D "$1" -o "race$EXE" race.iyi >"$WORK/build.log" 2>&1 || { cat "$WORK/build.log"; exit 1; }
  if "./race$EXE"; then rc=0; else rc=$?; fi
  [ "$rc" -eq "$2" ] || { echo "FAIL: concurrent build left wrong executable for $1: $rc"; exit 1; }
done
echo 'PASS: concurrent builds preserve output identity'
python3 - "$STAGE1" "$NATIVE_TMP" "$EXE" <<'PY'
import os, pathlib, shutil, subprocess, sys

candidate = pathlib.Path(sys.argv[2]) / ('compiler' + sys.argv[3])
shutil.copyfile(sys.argv[1], candidate)
os.chmod(candidate, os.stat(sys.argv[1]).st_mode)
cmd = [str(candidate), 'build', '--prelude=empty', '-o', 'identity' + sys.argv[3], 'main.iyi']
def build():
    return subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True).stdout
build()
if b' is up to date' not in build():
    raise SystemExit('FAIL: compiler identity baseline rebuilt')
if sys.platform != 'darwin':
    # A PE image has no build ID to stand for its content, nor an ELF one this compiler linked: the content is read, and
    # the file's time says nothing. A new file takes its place: the old one can be busy for a moment after its run, while
    # something else on the machine reads that process (ETXTBSY). Windows can refuse to replace an image just run
    # (WinError 5) but lets it be renamed, so the old one is moved aside first.
    changed = candidate.with_name('changed' + sys.argv[3])
    changed.write_bytes(candidate.read_bytes() + b'\0')
    os.chmod(changed, os.stat(sys.argv[1]).st_mode)
    os.replace(candidate, candidate.with_name('ran' + sys.argv[3]))
    os.replace(changed, candidate)
else:
    stamp = candidate.stat().st_mtime
    os.utime(candidate, (stamp + 5, stamp + 5))
if b' is up to date' in build():
    raise SystemExit('FAIL: changed compiler skipped')
if b' is up to date' not in build():
    raise SystemExit('FAIL: compiler identity did not stabilize')
data = candidate.read_bytes()
if sys.platform == 'linux' and b'\3\0\0\0GNU\0' not in data[:65536]:
    # No build ID, as this compiler links: other bytes of the same count, and the time of the write taken back.
    before = candidate.stat()
    candidate.write_bytes(data[:-1] + b'\1')
    os.utime(candidate, ns=(before.st_atime_ns, before.st_mtime_ns))
    if b' is up to date' in build():
        raise SystemExit('FAIL: a compiler written over in place, its time put back, skipped')
print('PASS: compiler identity invalidated')
PY
# A cache keeps the records of the 256 outputs built last, each with its lock and what a killed build left beside it.
python3 - "$STAGE1" "$NATIVE_CACHE" "$EXE" <<'PY'
import hashlib, os, pathlib, subprocess, sys

cache = pathlib.Path(sys.argv[2])
def build(output):
    return subprocess.run([sys.argv[1], 'build', '--prelude=empty', '-o', output + sys.argv[3], 'main.iyi'],
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True).stdout
def record(i):
    return 'up-to-date-' + hashlib.sha256(b'%d' % i).hexdigest()
build('program')
if b' is up to date' not in build('program'):
    raise SystemExit('FAIL: rotation baseline rebuilt')
for i in range(300):
    for name in (record(i), record(i) + '.lock') + ((record(i) + '.tmp-9-0',) if i == 7 else ()):
        (cache / name).write_bytes(b'')
        os.utime(cache / name, (1000 + i, 1000 + i))
(cache / 'up-to-date-').write_bytes(b'')
build('rotated')
names = {p.name for p in cache.glob('up-to-date-*')}
outputs = {name[:75] for name in names if len(name) >= 75}
if len(outputs) != 256:
    raise SystemExit('FAIL: the cache keeps the records of %d outputs, not of 256' % len(outputs))
old = [name for i in range(40) for name in names if name.startswith(record(i))]
if old or record(299) not in names or 'up-to-date-' not in names:
    raise SystemExit('FAIL: the rotation kept %s or dropped the last built' % old[:3])
if b' is up to date' not in build('rotated') or b' is up to date' not in build('program'):
    raise SystemExit('FAIL: the rotation dropped the record of a build that had just been made')
print('PASS: records rotate')
# So does a cache with the programs that passed `iyi check`.
for i in range(300):
    name = 'checked-' + hashlib.sha256(b'%d' % i).hexdigest()
    (cache / name).write_bytes(b'')
    os.utime(cache / name, (1000 + i, 1000 + i))
kept = len(list(cache.glob('up-to-date-*')))
subprocess.run([sys.argv[1], 'check', '--prelude=empty', '-D', 'rotated', 'main.iyi'], check=True)
if len(list(cache.glob('checked-*'))) != 256 or len(list(cache.glob('up-to-date-*'))) != kept:
    raise SystemExit('FAIL: the cache keeps %d checks, not 256' % len(list(cache.glob('checked-*'))))
print('PASS: checks rotate')
PY
# What a command line or a name stands for changes with no file that was read changed, and what a program a macro runs
# was built from is more than the size and the second of its files: each case builds, changes one such thing, and what
# runs after has to be the changed program. Every case is run, then the script fails if any served the old one.
SEP=':'
[ -z "$EXE" ] || SEP=';'
stale=0
says() { # says WORDS LABEL ARG...: `iyi run ARG...` prints WORDS
  local want=$1 label=$2 got
  shift 2
  got=$("$STAGE1" run "$@" 2>"$WORK/says.log" | tr -d '\r' | tr '\n' ' ') || true
  if [ "$got" = "$want " ]; then
    echo "PASS: $label"
  else
    echo "FAIL: $label: '$got', not '$want'"; cat "$WORK/says.log"; stale=1
  fi
}
export IYI_CACHE_DIR="$NATIVE_CACHE/../stands-cache"
# `.` is src/main.iyi from when that is there.
mkdir -p "$WORK/dot" && cd "$WORK/dot"
printf 'puts "root"\n' >main.iyi
says root 'run . of main.iyi' .
"$STAGE1" build . >"$WORK/build.log" 2>&1 || { cat "$WORK/build.log"; exit 1; }
mkdir src
printf 'puts "src"\n' >src/main.iyi
says src 'run . once src/main.iyi is there' .
"$STAGE1" build . >"$WORK/build.log" 2>&1 || { cat "$WORK/build.log"; exit 1; }
if [ "$("./main$EXE" | tr -d '\r')" = src ]; then
  echo 'PASS: build . once src/main.iyi is there'
else
  echo 'FAIL: build . once src/main.iyi is there'; cat "$WORK/build.log"; stale=1
fi
# The program a macro runs is kept: a file its macros read, a variable they read, a module of it written again with its
# size and time kept, and one that appears where its imports are looked for first.
mkdir -p "$WORK/macro/p2/sub" && cd "$WORK/macro"
word() { printf 'module sub/word\n\npub def word : String\n  "%s"\nend\n' "$2" >"$1"; touch -t 202001010000 "$1"; }
printf '{{ run("./gen") }}\n' >main.iyi
cat >gen.iyi <<'EOF'
module gen

import sub/word::{word}

file = {{ read_file("#{__DIR__}/v.txt") }}
variable = {{ env("GEN_WORD") || "e0" }}
puts "puts \"#{word} #{file} #{variable}\""
EOF
printf f0 >v.txt
word p2/sub/word.iyi w0
export IYI_PATH="p2$SEP$IYI_PATH"
says 'w0 f0 e0' 'a program a macro runs' main.iyi
printf f1 >v.txt
says 'w0 f1 e0' 'a file its macro reads changed' main.iyi
export GEN_WORD=e1
says 'w0 f1 e1' 'a variable its macro reads changed' main.iyi
word p2/sub/word.iyi w1
says 'w1 f1 e1' 'a module of it changed, its size and time kept' main.iyi
mkdir sub
word sub/word.iyi w2
says 'w2 f1 e1' 'a module appears where its imports look first' main.iyi
unset GEN_WORD
export IYI_PATH="${IYI_PATH#p2"$SEP"}"
# One that says what it read lets the program that runs it be kept: another of its name, found first, is noticed.
mkdir -p "$WORK/named/p1" "$WORK/named/p2" && cd "$WORK/named"
told() {
  cat >"$1" <<EOF
module gen

import std/env::{ENV}
import std/file::{File}

if path = ENV["IYI_RUN_INPUTS"]?
  File.write(path, "")
end
puts "puts \\"$2\\""
EOF
}
printf '{{ run("gen") }}\n' >main.iyi
told p2/gen.iyi second
export IYI_PATH="p1$SEP""p2$SEP$IYI_PATH"
says second 'a program a macro finds on the path' main.iyi
# Twice: `--stats` makes a command line of its own to keep a program for.
for turn in 1 2; do
  "$STAGE1" run --stats main.iyi >"$WORK/says.log" 2>&1 || { cat "$WORK/says.log"; exit 1; }
done
if grep -q '^Link:' "$WORK/says.log"; then
  echo 'FAIL: a program whose macro says what it read is not kept'; cat "$WORK/says.log"; stale=1
fi
told p1/gen.iyi first
says first 'one of its name appears earlier on the path' main.iyi
export IYI_PATH="${IYI_PATH#p1"$SEP"p2"$SEP"}"
# A program a macro's program runs that says nothing of what it read: neither that one nor the program built is kept.
mkdir -p "$WORK/nested" && cd "$WORK/nested"
printf '{{ run("./gen") }}\n' >main.iyi
cat >gen.iyi <<'EOF'
module gen

import std/env::{ENV}
import std/file::{File}

if path = ENV["IYI_RUN_INPUTS"]?
  File.write(path, "")
end
word = {{ run("./inner").stringify }}
puts "puts #{word.strip.inspect}"
EOF
printf 'module inner\n\nimport std/file::{File}\n\nputs File.read("data.txt")\n' >inner.iyi
printf d0 >data.txt
says d0 'a program a macro'"'"'s program runs' main.iyi
printf d1 >data.txt
says d1 'what that one read without saying so changed' main.iyi
# A directory `replace` names is given a module that hides one of std's from that package.
mkdir -p "$WORK/replaced/dep" && cd "$WORK/replaced"
printf 'module example.com/app\n\nrequire example.com/lib v1.0.0\n\nreplace example.com/lib => ./dep\n' >iyi.mod
printf 'module example.com/lib\n' >dep/iyi.mod
printf 'module lib\n\nimport std/digest::{SHA256}\n\npub def value : String\n  SHA256.hexdigest("x")[0, 3]\nend\n' >dep/lib.iyi
printf 'module main\n\nimport example.com/lib::{value}\n\nputs value\n' >main.iyi
says 2d7 'a package of a replaced directory' main.iyi
mkdir dep/std
printf 'module std/digest\n\npub class SHA256\n  def self.hexdigest(text : String) : String\n    "own"\n  end\nend\n' >dep/std/digest.iyi
says own 'the package is given a module of its own for std'"'"'s' main.iyi
export IYI_CACHE_DIR="$NATIVE_CACHE"
cd "$WORK/app"
[ "$stale" -eq 0 ] || exit 1
python3 - "$STAGE1" "$EXE" <<'PY'
import statistics, subprocess, sys, time
cmd = [sys.argv[1], 'build', '--prelude=empty', '-o', 'program' + sys.argv[2], 'main.iyi']
subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
times = []
for _ in range(5):
    start = time.perf_counter()
    result = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
    assert b' is up to date' in result.stdout
    times.append((time.perf_counter() - start) * 1000)
print('unchanged build median: %.2f ms' % statistics.median(times))
PY
