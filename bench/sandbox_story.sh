#!/usr/bin/env bash
# The sandbox story, measured — SPEC.md III.12, AI_FIRST.md §2 #8.
#
#     WASI_SDK=~/.local/opt/wasi-sdk WASMTIME=~/.wasmtime/bin/wasmtime \
#       bash bench/sandbox_story.sh
#
# The claim: an iyi program compiled for wasm32-wasi is the cheapest
# container for running code nobody trusts — generated code most of all.
# Three steps, the second and third being what a sandbox is *for*:
#
#   1. An honest program computes and prints through the boundary.
#   2. A program that tries to read the host's files dies with the refusal
#      named, and not one byte of the file in its output — under a default
#      wasmtime, which preopens nothing.
#   3. The refusal is the prelude's own, so it names iyi's rule rather
#      than a trap code: File has no wasm32 surface at all.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"

# Overridable for the same reason `bench/wasm32_exercise.sh` says: in CI the
# compiler here is the tarball's, because that is the one that runs beside
# wasmtime.
IYI="${IYI:-$REPO/bin/iyi}"
WASI_SDK="${WASI_SDK:-/opt/wasi-sdk}"
WASMTIME="${WASMTIME:-$HOME/.wasmtime/bin/wasmtime}"
WORK="$(mktemp -d)"
# A native compiler cannot resolve this shell's own path mapping: a search
# path built from `pwd` is `/c/...` and finds no prelude at all, and a
# scratch directory named `/tmp/tmp.X` is silently ignored on that path, so
# the patched copy is never read and the proof that a check can fail quietly
# stops proving it.
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    REPO="$(cygpath -m "$REPO")"
    WORK="$(cygpath -m "$WORK")"
    ;;
esac

cd "$WORK" || exit 1
step() { echo "== $1"; }

for tool in "$WASI_SDK/bin/clang" "$WASMTIME"; do
  command -v "$tool" > /dev/null || { echo "missing: $tool"; exit 1; }
done
ln -sf "$WASI_SDK/bin/clang" "$WASI_SDK/bin/cc" 2>/dev/null || true
export PATH="$WASI_SDK/bin:$PATH"

build_wasm() {
  "$IYI" build --cross-compile --target wasm32-wasi -o "$1" "$1.iyi" > "$1.link" 2>&1 || { cat "$1.link"; exit 1; }
  eval "$(cat "$1.link")" || exit 1
}

step "an honest program computes through the boundary"
printf 'total = 0\nindex = 1\nwhile index <= 10\n  total = total + index\n  index = index + 1\nend\nputs total\n' > honest.iyi
build_wasm honest
"$WASMTIME" honest > honest.txt 2>&1 || { cat honest.txt; exit 1; }
grep -qx '55' honest.txt || { echo "wrong answer through the boundary:"; cat honest.txt; exit 1; }

# wasi-libc comes with wasi-sdk's linker, and its malloc with it: a module without it is our own linker's.
step "a program without C of its own needs no wasi-sdk"
"$IYI" build --target wasm32-wasi -o own honest.iyi > own.txt 2>&1 || { cat own.txt; exit 1; }
"$WASMTIME" own > own.txt 2>&1 && grep -qx '55' own.txt || { echo "wrong answer from the module linked here:"; cat own.txt; exit 1; }
grep -q dlmalloc own && { echo "wasi-libc is in it"; exit 1; }
grep -q dlmalloc honest || { echo "wasi-sdk's link has no dlmalloc either, so that proves nothing"; exit 1; }

step "a theft dies named, and empty-handed"
printf 'secret = File.read("/etc/passwd")\nputs secret\n' > theft.iyi
build_wasm theft
"$WASMTIME" theft > theft.txt 2>&1
status=$?
[ $status -ne 0 ] || { echo "the theft exited 0:"; cat theft.txt; exit 1; }
grep -q 'root:' theft.txt && { echo "the host's file leaked through:"; cat theft.txt; exit 1; }

step "the refusal is the prelude's rule, by name"
grep -q 'File is not available on wasm32-wasi' theft.txt || { echo "the refusal is unnamed:"; cat theft.txt; exit 1; }

step "File.exists? is refused by name, not answered false"
printf 'puts File.exists?("/etc/passwd")\n' > exists.iyi
build_wasm exists
"$WASMTIME" exists > exists.txt 2>&1
status=$?
[ $status -ne 0 ] || { echo "exists? exited 0:"; cat exists.txt; exit 1; }
grep -q 'root:' exists.txt && { echo "the host's file leaked through exists?:"; cat exists.txt; exit 1; }
grep -q 'File.exists? is not available on wasm32-wasi' exists.txt || { echo "exists? was not named:"; cat exists.txt; exit 1; }

# A target with no concurrency runtime has its own arm of the hook, and
# bench/panics.sh runs only the other. The hook's panic and the defer's come
# after the program was told of the first.
step "a dying program tells its panic hook once"
cat > told.iyi <<'IYI'
IyiPanic.hook = ->(panic : IyiPanic::Report) {
  puts "told #{panic.message}"
  raise "the hook broke"
}

def boom : Nil
  defer raise "second"
  raise "first"
end

boom
IYI
build_wasm told
"$WASMTIME" told > told.txt 2> told.err && { echo "the panic exited 0:"; cat told.txt told.err; exit 1; }
[ "$(cat told.txt)" = "told first" ] || { echo "the hook was not told once:"; cat told.txt told.err; exit 1; }
grep -q 'panic: the hook broke' told.err && grep -q 'panic: second' told.err || { echo "a later panic was not printed:"; cat told.err; exit 1; }

# The verb: the same three facts with no command of ours between them.
export IYI_WASMTIME="$WASMTIME"
# The hosted compiler links by a clang. The other needs none, and would say so of one that is not there.
if "$IYI" run --sandbox --help | grep -q 'Needs a wasi-sdk clang'; then
  hosted=1 IYI_WASI_CC="$WASI_SDK/bin/clang"
else
  hosted=0 IYI_WASI_CC="$WORK/none"
fi
export IYI_WASI_CC
step "run --sandbox runs the program, with its arguments and its exit code"
printf 'puts Program.args.join(",")\nexit(Program.args.size)\n' > told_args.iyi
"$IYI" run --sandbox told_args.iyi -- one "two words" > verb.txt 2> verb.err
status=$?
# The hosted compiler hands the program the `--` too.
want="2 one,two words"
[ $hosted -eq 0 ] || want="3 --,one,two words"
[ "$status $(cat verb.txt)" = "$want" ] || { echo "run --sandbox answered $status:"; cat verb.txt verb.err; exit 1; }

step "run --sandbox refuses the theft by name"
"$IYI" run --sandbox theft.iyi > verb.txt 2>&1 && { echo "the theft exited 0:"; cat verb.txt; exit 1; }
grep -q 'root:' verb.txt && { echo "the host's file leaked through:"; cat verb.txt; exit 1; }
grep -q 'File is not available on wasm32-wasi' verb.txt || { echo "the refusal is unnamed:"; cat verb.txt; exit 1; }

step "run --sandbox fails as the build does, and names a wasmtime that is not there"
printf 'puts 1 + "a"\n' > wrong.iyi
"$IYI" run --sandbox wrong.iyi > verb.txt 2>&1 && { echo "a program that does not compile exited 0"; exit 1; }
grep -q 'wrong.iyi:1' verb.txt || { echo "the build's error is not told:"; cat verb.txt; exit 1; }
IYI_WASMTIME="$WORK/none" "$IYI" run --sandbox honest.iyi > verb.txt 2>&1 && { echo "it ran without wasmtime:"; cat verb.txt; exit 1; }
grep -qF "run --sandbox: IYI_WASMTIME is $WORK/none, and there is no file there. Point it at wasmtime, or unset it" verb.txt ||
  { echo "the missing wasmtime is not named:"; cat verb.txt; exit 1; }

echo "workdir $WORK"
echo "sandbox gate: every step held"
exit 0
