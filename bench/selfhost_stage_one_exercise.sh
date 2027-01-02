#!/usr/bin/env bash
# Proves stage one exists as its own executable: the whole compiler source
# under src/compiler, built by the bootstrap compiler (bin/iyi) into
# .build/iyi-stage1, dispatched through the ported command driver.
#
# The heap boundary finding (STAGE_ONE.md) killed the in-process wiring
# frame: a Crystal method cannot dispatch on an ast.iyi node, so stage one
# is a separate executable and the wiring is a process boundary.
#
# This gate measures the phase the stage-one binary reaches, holds it
# against a committed floor, and proves the gate goes red under a guarded
# mutation confirmed to change the file.
#
#   bash bench/selfhost_stage_one_exercise.sh
#
set -u
status=0
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
. "$REPO/bench/floor_base.sh" || exit 1
REPO_NATIVE="$(native_path "$REPO")" || exit 1
BOOTSTRAP="$REPO/bin/iyi"
ENTRY="$REPO/src/compiler/stage1.iyi"
WORK="$(mktemp -d)"
WORK_NATIVE="$(native_path "$WORK")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
. "$REPO/bench/lib/mutation.sh"
. "$REPO/bench/lib/tripwire.sh"
. "$REPO/bench/lib/native_signature.sh"
STAGE1="$REPO/.build/iyi-stage1$EXE"
MUT_BINARY="$REPO/.build/iyi-stage1-mut-$$$EXE"
ORIGINAL_PATH="$PATH"
mkdir -p "$WORK/tmp" "$WORK/out" "$WORK/out2" "$WORK/dir"
tripwire_setup "$WORK/tripwire" "$WORK/tripwire.log" || exit 1
STAGE1_TMPDIR=""

run_stage1() {
  local arg
  local -a native_args=()
  for arg in "$@"; do
    case "$arg" in
      "$REPO"/*|"$WORK"/*) arg="$(native_path "$arg")" || return 2 ;;
    esac
    native_args+=("$arg")
  done
  # STAGE1_PATH replaces the tripwire's PATH for a build that links libc, which runs the host's cc by design.
  env -u IYI_PATH -u CRYSTAL_PATH -u IYI_OPTS -u CRYSTAL_OPTS \
    TMPDIR="${STAGE1_TMPDIR:-$WORK_NATIVE/tmp}" PATH="${STAGE1_PATH:-$TRIPWIRE_PATH:$ORIGINAL_PATH}" "$STAGE1" "${native_args[@]}"
}

invoke_stage1() {
  run_stage1 "$@" >"$WORK/stdout" 2>"$WORK/stderr"
  RC=$?
}

show_failure() {
  echo "  FAIL: $1"
  [ ! -s "$WORK/stdout" ] || { echo "    stdout:"; cat "$WORK/stdout"; }
  [ ! -s "$WORK/stderr" ] || { echo "    stderr:"; cat "$WORK/stderr"; }
  return 1
}

# The target stage one builds for on this host.
NATIVE_TARGET=aarch64-apple-darwin
if [ "$HOST_ID" = linux-x86_64 ]; then
  NATIVE_TARGET=x86_64-unknown-linux-gnu
fi
if [ "$HOST_ID" = windows-x86_64 ]; then
  NATIVE_TARGET=x86_64-pc-windows-msvc
fi

check_native() {
  local file="$1" libs
  [ -x "$file" ] || { echo "  FAIL: no executable at $file"; return 1; }
  if [ "$HOST_OS" = windows ]; then
    # An x86_64 Windows program is a PE image as the own linker writes one: it imports only names the linker's
    # table lists, each from its DLL of the dependency floor (so nothing from vcruntime140.dll), and is entered at
    # the start code's first instructions (`and rsp, -16; sub rsp, 32; call`).
    if ! "$PY" "$(native_path "$REPO/bench/fixtures/native_pe/check_pe.py")" "$(native_path "$file")" \
        --table "$(native_path "$REPO/src/compiler/native/link/pe_imports.iyi")" --entry-code 4883e4f04883ec20e8 >"$WORK/check_pe.log" 2>&1; then
      echo "  FAIL: $file is not a PE image of the dependency floor entered at the start code"
      cat "$WORK/check_pe.log"
      return 1
    fi
    return 0
  fi
  if [ "$HOST_OS" = linux ]; then
    # An x86_64 Linux program is a static ELF: no interpreter and no dynamic section, so it loads nothing.
    if ! readelf -hW "$file" 2>/dev/null | grep -q 'Machine: *Advanced Micro Devices X86-64' ||
       readelf -lW "$file" 2>/dev/null | grep -Eq '^ *(INTERP|DYNAMIC) '; then
      echo "  FAIL: $file is not an x86_64 ELF executable that loads nothing"
      return 1
    fi
    return 0
  fi
  native_signature_ok "$file" || return 1
  libs="$(/usr/bin/otool -L "$file" 2>/dev/null | awk 'NR>1 {print $1}' | grep -v '^$')"
  if [ -z "$libs" ] || echo "$libs" | grep -qv '^/usr/lib/libSystem.B.dylib$'; then
    echo "  FAIL: $file has non-libSystem dependencies: $libs"
    return 1
  fi
}

execute_native() {
  check_native "$1" || return 1
  "$1" >"$WORK/native.stdout" 2>"$WORK/native.stderr"
  NATIVE_RC=$?
  return 0
}

empty_tmp() {
  [ -z "$(ls -A "$WORK/tmp")" ] || { echo "  FAIL: run left files in $WORK/tmp"; ls -A "$WORK/tmp"; return 1; }
}
cleanup() {
  rm -rf "$WORK"
  rm -f "$MUT_BINARY"
}
trap cleanup EXIT
if [ "$HOST_OS" = darwin ] && command -v brew >/dev/null 2>&1; then LIBRARY_PATH="$(brew --prefix bdw-gc)/lib${LIBRARY_PATH:+:$LIBRARY_PATH}"; export LIBRARY_PATH; fi
export IYI_CACHE_DIR="${IYI_CACHE_DIR:-$WORK_NATIVE/cache}"

echo "== 0. The entry package bakes the configured search path"
if ! IYI_CONFIG_PATH="baked-search-root-219" "$BOOTSTRAP" build \
  -o "$WORK_NATIVE/config-path$EXE" "$REPO_NATIVE/bench/selfhost_loader_if_exercise.iyi" > "$WORK/config-path-build.log" 2>&1; then
  cat "$WORK/config-path-build.log"
  exit 1
fi
if ! env -u IYI_CONFIG_PATH -u IYI_PATH -u CRYSTAL_PATH "$WORK/config-path$EXE" --show-build-path > "$WORK/config-path.out"; then
  echo "  FAIL: configured path probe did not run"
  exit 1
fi
printf 'lib|baked-search-root-219\n' > "$WORK/config-path.expected"
if ! cmp -s "$WORK/config-path.expected" "$WORK/config-path.out"; then
  echo "  FAIL: configured path was not baked into the entry"
  cat "$WORK/config-path.out"
  exit 1
fi
echo "  build-time path survived with the runtime environment unset"

echo "== 1. Building the stage-one executable from src/compiler/stage1.iyi"
cd "$REPO"
rm -f "$STAGE1"
if ! LLVM_CONFIG="$(native_path "$TRIPWIRE_PATH/llvm-config")" "$BOOTSTRAP" build -o "$(native_path "$STAGE1")" "$(native_path "$ENTRY")" > "$WORK/build.log" 2>&1; then
  echo "  stage-one build failed:"
  cat "$WORK/build.log"
  exit 1
fi
if [ ! -x "$STAGE1" ]; then
  echo "  ERROR: .build/iyi-stage1$EXE was not built"
  exit 1
fi
echo "  built .build/iyi-stage1$EXE successfully"

echo
echo "== 2. Dependency floor on the stage-one binary itself"
# Inspect the host executable's dependency floor with the native platform tool.
case "$HOST_OS" in
  darwin)
    if ! command -v otool >/dev/null 2>&1; then
      echo "  ERROR: otool not found; the Darwin dependency floor needs otool -L"
      exit 1
    fi
    libs="$(otool -L "$STAGE1" 2>/dev/null | awk 'NR>1 {print $1}' | grep -v '^$')"
    echo "$libs" | sed 's/^/    /'
    if [ -z "$libs" ] || echo "$libs" | grep -qv '/usr/lib/libSystem.B.dylib'; then
      echo "  FLOOR BROKEN: the stage-one binary links more than the platform libc"
      status=1
    else
      echo "  stage-one binary links only the platform libc"
    fi
    ;;
  linux)
    if ! command -v readelf >/dev/null 2>&1; then
      echo "  ERROR: readelf not found; the Linux dependency floor needs readelf -d"
      exit 1
    fi
    # NEEDED entries print as "Shared library: [name]" in readelf -d output.
    libs="$(readelf -d "$STAGE1" 2>/dev/null | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p' | sort -u)"
    echo "$libs" | sed 's/^/    /'
    bad="$(echo "$libs" | grep -v -E '^(libc\.so|ld-linux|libgcc_s)' || true)"
    if [ -z "$libs" ] || [ -n "$bad" ]; then
      echo "  FLOOR BROKEN: the stage-one binary links more than the platform libc"
      status=1
    else
      echo "  stage-one binary links only the platform libc"
    fi
    ;;
  windows)
    DUMPBIN="$(find_dumpbin || true)"
    if [ -z "$DUMPBIN" ] || ! "$DUMPBIN" -nologo -dependents "$(native_path "$STAGE1")" >"$WORK/stage1.dlls" 2>&1; then
      echo "  ERROR: dumpbin could not inspect the stage-one dependency floor"
      [ ! -f "$WORK/stage1.dlls" ] || cat "$WORK/stage1.dlls"
      exit 1
    fi
    real_dumpbin="$DUMPBIN"
    dumpbin_lf() { tr -d '\r' <"$WORK/stage1.dlls"; }
    DUMPBIN=dumpbin_lf
    libs="$(pe_dlls "$(native_path "$STAGE1")")"
    DUMPBIN="$real_dumpbin"
    # The stage-one binary is built with the prelude, which keys String#hash with
    # RtlGenRandom (advapi32.dll, #212): the one program DLL it may carry, as the
    # Windows driver may in native_codegen_exercise.sh (FLOOR_DLLS_PROGRAM in bench/floor_base.sh).
    bad="$(extra_dlls "$FLOOR_DLLS_RUNTIME advapi32.dll" "$libs")"
    printf '    %s\n' "$libs"
    if [ -z "$libs" ] || [ -n "$bad" ]; then
      echo "  FLOOR BROKEN: the stage-one binary has unexpected DLL dependencies: $bad"
      status=1
    else
      echo "  stage-one binary links only the platform runtime and advapi32"
    fi
    ;;
esac
if [ "$HOST_OS" = darwin ] && ! check_native "$STAGE1"; then
  echo "  ERROR: refusing to execute an invalid stage-one binary"
  exit 1
fi

echo
echo "== 3. Measuring the stage-one phase against the committed floor"
# Phases: none < link < dispatch < build < run.
# Native build and run are available on Darwin arm64, on Linux x86_64 and on Windows x86_64.
# Other hosts must dispatch and refuse both verbs without writing an output.
STAGE1_FLOOR="dispatch"
if [ "$HOST_ID" = darwin-arm64 ] || [ "$HOST_ID" = linux-x86_64 ] || [ "$HOST_ID" = windows-x86_64 ]; then
  STAGE1_FLOOR="run"
fi

phase_rank() {
  case "$1" in
    none)     echo 0 ;;
    link)     echo 1 ;;
    dispatch) echo 2 ;;
    build)    echo 3 ;;
    run)      echo 4 ;;
    *)        echo -1 ;;
  esac
}

probe_stage1() {
  local out="$WORK/probe.out"
  local ok=1
  # version answers
  run_stage1 version > "$out" 2>&1 || ok=0
  # The version alone, or with the commit and the day of the source where the build was told them.
  expected_version="iyi $(tr -d ' \r\n' < "$REPO/src/IYI_VERSION" | sed 's/\./\\./g')"
  tr -d '\r' < "$out" | head -n 1 | grep -qE "^$expected_version( \([^()]+\))?$" || ok=0
  if grep -q '^LLVM:' "$out"; then ok=0; fi
  # help answers with the command banner
  run_stage1 help > "$out" 2>&1 || ok=0
  grep -q "Usage: iyi \[command\]" "$out" || ok=0
  # tool usage answers
  run_stage1 tool > "$out" 2>&1 || ok=0
  grep -q "Usage: iyi tool" "$out" || ok=0
  # unknown command is refused with exit 1
  run_stage1 definitely_not_a_command > "$out" 2>&1
  [ "$?" -eq 1 ] || ok=0
  grep -qx "iyi: unknown command or missing file: definitely_not_a_command" <(tr -d '\r' < "$out") || ok=0
  if [ "$ok" -eq 1 ]; then
    echo "dispatch"
  else
    echo "link"
  fi
}

case_run() {
  local name="$1"
  shift
  if "$@"; then
    echo "  PASS: $name"
  else
    echo "  FAIL: $name"
    status=1
  fi
}

check_hello_build() {
  local hello="$REPO/samples/iyi/hello.iyi"
  "$BOOTSTRAP" run "$hello" >"$WORK/hello.expected" 2>"$WORK/hello.hosted.stderr"
  local expected_rc=$?
  if [ "$expected_rc" -ne 0 ]; then
    echo "  FAIL: hosted hello exited $expected_rc"; cat "$WORK/hello.hosted.stderr"; return 1
  fi
  rm -f "$WORK/out/hello$EXE"
  invoke_stage1 build "$hello" -o "$WORK/out/hello$EXE"
  [ "$RC" -eq 0 ] && [ ! -s "$WORK/stdout" ] && [ ! -s "$WORK/stderr" ] ||
    { show_failure "stage-one hello build exited $RC"; return 1; }
  execute_native "$WORK/out/hello$EXE" || return 1
  [ "$NATIVE_RC" -eq "$expected_rc" ] && [ ! -s "$WORK/native.stderr" ] &&
    cmp -s "$WORK/hello.expected" "$WORK/native.stdout" ||
    { echo "  FAIL: stage-one hello differs from the hosted output or status"; return 1; }
}

check_hello_paths() {
  local old_pwd="$PWD" before after
  cd "$WORK" || return 1
  invoke_stage1 build "$REPO/samples/iyi/hello.iyi" -o "out2/hello$EXE"
  cd "$old_pwd" || return 1
  [ "$RC" -eq 0 ] && [ ! -s "$WORK/stdout" ] && [ ! -s "$WORK/stderr" ] ||
    { show_failure "build from another directory exited $RC"; return 1; }
  execute_native "$WORK/out2/hello$EXE" && [ "$NATIVE_RC" -eq 0 ] &&
    cmp -s "$WORK/hello.expected" "$WORK/native.stdout" || return 1
  invoke_stage1 build "$REPO/samples/iyi/hello.iyi" -o "$WORK/dir/"
  [ "$RC" -eq 0 ] && [ ! -s "$WORK/stdout" ] && [ ! -s "$WORK/stderr" ] ||
    { show_failure "directory output exited $RC"; return 1; }
  execute_native "$WORK/dir/hello$EXE" && [ "$NATIVE_RC" -eq 0 ] &&
    cmp -s "$WORK/hello.expected" "$WORK/native.stdout" || return 1
  # `ls -i`, not stat: BSD stat spells it `-f %i` and GNU stat (first on PATH on a
  # GitHub-hosted mac) `-c %i`; ls prints the inode first on both.
  # Without --force nothing is linked: the program is up to date.
  before="$(ls -i "$WORK/out/hello$EXE" | awk '{ print $1 }')"
  invoke_stage1 build --force "$REPO/samples/iyi/hello.iyi" -o "$WORK/out/hello$EXE"
  [ "$RC" -eq 0 ] && [ ! -s "$WORK/stdout" ] && [ ! -s "$WORK/stderr" ] ||
    { show_failure "rebuild exited $RC"; return 1; }
  after="$(ls -i "$WORK/out/hello$EXE" | awk '{ print $1 }')"
  [ "$before" != "$after" ] || { echo "  FAIL: rebuild reused executable inode $before"; return 1; }
  execute_native "$WORK/out/hello$EXE" && [ "$NATIVE_RC" -eq 0 ] &&
    cmp -s "$WORK/hello.expected" "$WORK/native.stdout"
}

# A missing temporary directory exercises linking without relying on a cross-volume path.
check_build_without_tmp() {
  rm -f "$WORK/out/notmp$EXE"
  STAGE1_TMPDIR="$WORK_NATIVE/no-such-tmp"
  invoke_stage1 build "$REPO/samples/iyi/hello.iyi" -o "$WORK/out/notmp$EXE"
  STAGE1_TMPDIR=""
  [ "$RC" -eq 0 ] && [ ! -s "$WORK/stdout" ] && [ ! -s "$WORK/stderr" ] ||
    { show_failure "build with no temporary directory exited $RC"; return 1; }
  [ ! -e "$WORK/no-such-tmp" ] || return 1
  [ -z "$(ls -A "$WORK/out" | grep '^\.iyi-link')" ] || return 1
  execute_native "$WORK/out/notmp$EXE" && [ "$NATIVE_RC" -eq 0 ] &&
    cmp -s "$WORK/hello.expected" "$WORK/native.stdout"
}

# A name the link would take is already a file (one a user keeps beside the output): the link goes on to the next name, writes the
# executable under it and leaves what was there as it was.
check_build_beside_taken_name() {
  rm -f "$WORK/out/taken$EXE"
  printf 'keep' > "$WORK/out/.iyi-link_0"
  invoke_stage1 build "$REPO/samples/iyi/hello.iyi" -o "$WORK/out/taken$EXE"
  local rc="$RC" kept
  kept=$(cat "$WORK/out/.iyi-link_0" 2>/dev/null)
  rm -f "$WORK/out/.iyi-link_0"
  [ "$rc" -eq 0 ] || { show_failure "build beside a taken link name exited $rc"; return 1; }
  [ "$kept" = keep ] || return 1
  [ -z "$(ls -A "$WORK/out" | grep '^\.iyi-link')" ] || return 1
  execute_native "$WORK/out/taken$EXE" && [ "$NATIVE_RC" -eq 0 ] &&
    cmp -s "$WORK/hello.expected" "$WORK/native.stdout"
}

# Eight lanes build into one directory at once, 120 times each, a program that exits with its lane's number: every
# output is its own program. A link that gives its name up before the rename lets two builds write one file (#409: 6 of
# 720 programs were another build's, with status 0). The first wrong one ends every lane. The broken copy waits 20 ms
# between the two, since a runner of four cores once made all 960 builds without two of them meeting there.
check_parallel_links() {
  rm -rf "$WORK/out/parallel"
  mkdir -p "$WORK/out/parallel"
  env -u IYI_PATH -u CRYSTAL_PATH -u IYI_OPTS -u CRYSTAL_OPTS TMPDIR="$WORK_NATIVE/tmp" PATH="$TRIPWIRE_PATH:$ORIGINAL_PATH" \
    "$PY" - "$(native_path "$STAGE1")" "$WORK_NATIVE/out/parallel" "$EXE" <<'PY'
import concurrent.futures, os, subprocess, sys, threading

stage1, work, suffix = sys.argv[1:]
wrong = []
# macOS checks a new program when it first runs, one program at a time, and that keeps the lanes' builds apart: there the
# lanes start each build together.
meet = threading.Barrier(8 if sys.platform == "darwin" else 1)


def lane(number):
    source = os.path.join(work, f"p{number}.iyi")
    output = os.path.join(work, f"p{number}{suffix or '.bin'}")
    env = dict(os.environ, IYI_CACHE_DIR=os.path.join(work, f"c{number}"))
    with open(source, "w") as f:
        f.write(f"fun main(argc : Int32, argv : Pointer(Pointer(UInt8))) : Int32\n  {number}\nend\n")
    for turn in range(120):
        if wrong:
            meet.abort()
            return
        try:
            meet.wait()
        except threading.BrokenBarrierError:
            return
        built = subprocess.run([stage1, "build", "--prelude=empty", source, "-o", output], env=env,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        try:
            status = subprocess.run([output]).returncode
            os.remove(output)
        except OSError as error:
            status = error.strerror
        if status != number:
            text = built.stdout.decode("utf-8", "replace").strip().splitlines()
            wrong.append(f"build {turn + 1} of program {number} exited {built.returncode} and the program {status}"
                         + (f": {text[0]}" if text else ""))


with concurrent.futures.ThreadPoolExecutor(8) as pool:
    list(pool.map(lane, range(1, 9)))
wrong += [f"{name} is left over" for name in os.listdir(work) if name.startswith(".iyi-link")]
for line in wrong[:3]:
    print(f"  FAIL: {line}")
sys.exit(1 if wrong else 0)
PY
}

# The output has the name the link takes for its own file: the link leaves what is at that name after the rename.
check_build_named_as_link() {
  local kept=0
  rm -f "$WORK/out/.iyi-link_0"
  invoke_stage1 build "$REPO/samples/iyi/hello.iyi" -o "$WORK/out/.iyi-link_0"
  [ ! -s "$WORK/out/.iyi-link_0" ] || kept=1
  rm -f "$WORK/out/.iyi-link_0"
  [ "$RC" -eq 0 ] || { show_failure "build named as the link's file exited $RC"; return 1; }
  [ "$kept" -eq 1 ]
}

# A stream the compiler was started without stays closed for the program it runs, and no file of its own takes the number:
# `run x.iyi >&-` ended 0 with what the program printed written into the build record's lock. A closed standard input
# is refused where the compiler reads a source from it.
check_closed_streams() {
  local rc
  rm -rf "$WORK/closed-cache"
  printf 'puts "printed to a closed stream"\n' >"$WORK/closed.iyi"
  IYI_CACHE_DIR="$WORK_NATIVE/closed-cache" run_stage1 run "$WORK/closed.iyi" 2>"$WORK/stderr" >&-
  rc=$?
  : >"$WORK/stdout"
  [ "$rc" -eq 1 ] && grep -q 'write failed' "$WORK/stderr" ||
    { show_failure "run with standard output closed exited $rc"; return 1; }
  ! grep -rqs 'printed to a closed stream' "$WORK/closed-cache" --include='*.lock' ||
    { echo "  FAIL: the program printed into a lock of the cache"; return 1; }
  # A refusal is told while the lock is held: macOS closes the lock in the program, so only this shows it there.
  printf 'puts undefined_name_here\n' >"$WORK/closed_refused.iyi"
  IYI_CACHE_DIR="$WORK_NATIVE/closed-cache" run_stage1 run "$WORK/closed_refused.iyi" >"$WORK/stdout" 2>&-
  rc=$?
  : >"$WORK/stderr"
  [ "$rc" -eq 1 ] || { show_failure "a refusal with standard error closed exited $rc"; return 1; }
  ! grep -rqs 'undefined_name_here' "$WORK/closed-cache" --include='*.lock' ||
    { echo "  FAIL: a refusal was written into a lock of the cache"; return 1; }
  run_stage1 tool format - <&- >"$WORK/stdout" 2>"$WORK/stderr"
  rc=$?
  [ "$rc" -eq 1 ] && grep -qx 'Error: cannot read standard input' "$WORK/stderr" ||
    { show_failure "format of a closed standard input exited $rc"; return 1; }
}

check_invalid_sources() {
  printf 'def broken(\n' >"$WORK/parse_error.iyi"
  printf 'unknown_stage_one_name_xyz\n' >"$WORK/name_error.iyi"
  local source
  for source in "$WORK/parse_error.iyi" "$WORK/name_error.iyi" "$WORK/missing.iyi"; do
    rm -f "$WORK/out/invalid"
    invoke_stage1 build "$source" -o "$WORK/out/invalid"
    [ "$RC" -eq 1 ] && [ ! -e "$WORK/out/invalid" ] &&
      grep -q '^Error:' "$WORK/stderr" ||
      { show_failure "invalid source $source exited $RC"; return 1; }
    if [ "$source" = "$WORK/missing.iyi" ]; then
      # The refusal names the file as stage one was given it, which on Windows is the native spelling.
      grep -Fq "Error: no such file: $(native_path "$source")" "$WORK/stderr" ||
        { show_failure "missing source had the wrong refusal"; return 1; }
    fi
  done
}

check_run_path() {
  printf 'puts Program.args.join(",")\nexit 3\n' >"$WORK/probe.iyi"
  printf 'alpha,beta\n' >"$WORK/probe.expected"
  printf 'alpha\n' >"$WORK/single.expected"
  printf 'def broken(\n' >"$WORK/parse_error.iyi"
  # The explicit-output form lets us inspect a probe executable before a run.
  rm -f "$WORK/out/probe$EXE"
  invoke_stage1 run -o "$WORK/out/probe$EXE" "$WORK/probe.iyi"
  [ "$RC" -eq 0 ] && [ ! -s "$WORK/stdout" ] && [ ! -s "$WORK/stderr" ] ||
    { show_failure "run -o exited $RC"; return 1; }
  check_native "$WORK/out/probe$EXE" && empty_tmp || return 1
  invoke_stage1 run "$WORK/probe.iyi" -- alpha beta
  [ "$RC" -eq 3 ] && [ ! -s "$WORK/stderr" ] &&
    cmp -s "$WORK/probe.expected" "$WORK/stdout" && empty_tmp ||
    { show_failure "run did not forward arguments and exit 3 (got $RC)"; return 1; }
  invoke_stage1 "$WORK/probe.iyi" alpha
  [ "$RC" -eq 3 ] && [ ! -s "$WORK/stderr" ] &&
    cmp -s "$WORK/single.expected" "$WORK/stdout" && empty_tmp ||
    { show_failure "script form did not forward its argument and exit 3 (got $RC)"; return 1; }
  invoke_stage1 run "$WORK/parse_error.iyi"
  [ "$RC" -eq 1 ] && grep -q '^Error:' "$WORK/stderr" && empty_tmp ||
    { show_failure "run accepted an invalid source (status $RC)"; return 1; }
}

check_unsupported_verb() {
  invoke_stage1 migrate "$REPO/samples/iyi"
  [ "$RC" -eq 1 ] && grep -Fq '`iyi migrate` was removed in 0.23.0, ' "$WORK/stderr" ||
    { show_failure "migrate did not refuse by name"; return 1; }
  IYI_WASMTIME="$WORK/none" invoke_stage1 run --sandbox "$REPO/samples/iyi/hello.iyi"
  [ "$RC" -eq 1 ] && grep -Fq 'run --sandbox: IYI_WASMTIME is' "$WORK/stderr" ||
    { show_failure "run --sandbox did not name the wasmtime that is not there"; return 1; }
  invoke_stage1 build --not-a-real-option
  [ "$RC" -eq 1 ] && grep -Fq -- '--not-a-real-option' "$WORK/stderr" ||
    { show_failure "unknown build option did not refuse by name"; return 1; }
  invoke_stage1 build
  [ "$RC" -eq 1 ] && grep -Fq 'Usage: iyi build' "$WORK/stderr" ||
    { show_failure "missing source did not print build usage"; return 1; }
}

refuse_build() {
  local named="$1"
  shift
  rm -f "$WORK/out/refused" "$WORK/out/refused.o"
  invoke_stage1 build -o "$WORK/out/refused" "$@" "$REPO/samples/iyi/hello.iyi"
  [ "$RC" -eq 1 ] && [ ! -e "$WORK/out/refused" ] && [ ! -e "$WORK/out/refused.o" ] &&
    grep -Fq -- "$named" "$WORK/stderr" ||
    { show_failure "refusal for $named exited $RC"; return 1; }
}

check_unsupported_options() {
  local failed=0
  refuse_build "--crystal was removed in 0.23.0: " --crystal || failed=1
  refuse_build "--prelude prelude was removed in 0.23.0: " --prelude prelude || failed=1
  refuse_build "can't find file 'other'" --prelude other || failed=1
  refuse_build x86_64-pc-windows-gnu --target x86_64-pc-windows-gnu || failed=1
  refuse_build aarch64-unknown-linux-android --target aarch64-linux-android || failed=1
  refuse_build "Invalid target triple: zz" --target zz || failed=1
  refuse_build "--emit llvm-ir was removed in 0.23.0, with LLVM: " --emit llvm-ir || failed=1
  refuse_build "--emit llvm-bc was removed in 0.23.0, with LLVM: " --emit llvm-bc || failed=1
  refuse_build "--emit asm was removed in 0.23.0, with LLVM: " --emit asm || failed=1
  refuse_build "--ll was removed in 0.23.0, with LLVM: " --ll || failed=1
  refuse_build "--x86-asm-syntax was removed in 0.23.0, with LLVM: " --x86-asm-syntax intel || failed=1
  refuse_build --mattr --mattr +test || failed=1
  local needed=sse2
  [ "$HOST_OS" = darwin ] && needed=neon
  refuse_build "--mattr -$needed" --mattr "+aes,-$needed" || failed=1
  refuse_build "--mcmodel was removed in 0.23.0: " --mcmodel large || failed=1
  refuse_build "--mcmodel was removed in 0.23.0: " --mcmodel small || failed=1
  # The C compiler driver takes the flags, once they are a shell's words; Microsoft's linker takes every word.
  if [ "$HOST_OS" != windows ]; then refuse_build --link-flags --link-flags '-L"' || failed=1; fi
  # darwin cannot link libSystem statically; an x86_64 Linux executable is static whether asked or not
  # (check_accepted_options builds with --static there).
  if [ "$HOST_OS" = darwin ]; then refuse_build --static --static || failed=1; fi
  refuse_build "--iyi-keep was removed in 0.23.0, with \`iyi bind\`: " --iyi-keep Test || failed=1
  refuse_build --use-iyimod --use-iyimod "$WORK/mods-in" || failed=1
  printf 'puts 1\n' >"$WORK/foreign.cr"
  invoke_stage1 build -o "$WORK/out/refused" "$WORK/foreign.cr"
  [ "$RC" -eq 1 ] && [ ! -e "$WORK/out/refused" ] && grep -Fq 'foreign.cr is no .iyi file, and iyi builds no other since 0.23.0. ' "$WORK/stderr" ||
    { show_failure '.cr boundary'; failed=1; }
  [ "$failed" -eq 0 ]
}

check_accepted_options() {
  local static_option=()
  [ "$HOST_OS" = linux ] && static_option=(--static)
  invoke_stage1 build -o "$WORK/out/accepted$EXE" --no-debug --frame-pointers always \
    --single-module --threads 2 --no-color --error-trace --force --verbose \
    -O 0 --warnings none -f text --target "$NATIVE_TARGET" ${static_option[@]+"${static_option[@]}"} "$REPO/samples/iyi/hello.iyi"
  [ "$RC" -eq 0 ] && [ "$(tr -d '\r' <"$WORK/stdout")" = "Up-to-date check: rebuilding: --force" ] && [ ! -s "$WORK/stderr" ] ||
    { show_failure "accepted options exited $RC"; return 1; }
  execute_native "$WORK/out/accepted$EXE" && [ "$NATIVE_RC" -eq 0 ] &&
    cmp -s "$WORK/hello.expected" "$WORK/native.stdout" || return 1
  # What names no more than the native backend does: every level above 0 is the one release tier, and the code is the
  # target's baseline, which any CPU --mcpu names runs.
  local named
  for named in "-O 1" "-O 2" "-O s" "-O z" "--mcpu generic" \
    "-D custom=1" "-f json" --error-on-warnings "--exclude-warnings lib"; do
    rm -f "$WORK/out/accepted$EXE"
    # shellcheck disable=SC2086
    invoke_stage1 build -o "$WORK/out/accepted$EXE" $named "$REPO/samples/iyi/hello.iyi"
    [ "$RC" -eq 0 ] && [ ! -s "$WORK/stdout" ] && [ ! -s "$WORK/stderr" ] ||
      { show_failure "build $named exited $RC"; return 1; }
  done
  rm -f "$WORK/out/accepted$EXE"
  invoke_stage1 build -o "$WORK/out/accepted$EXE" --no-codegen "$REPO/samples/iyi/hello.iyi"
  [ "$RC" -eq 0 ] && [ ! -s "$WORK/stdout" ] && [ ! -s "$WORK/stderr" ] && [ ! -e "$WORK/out/accepted$EXE" ] ||
    { show_failure "build --no-codegen exited $RC or wrote a program"; return 1; }
  # The release tier. The plain hello, the --release hello and the -O 3 hello are each written under one name in a
  # directory of its own: the darwin linker signs an executable under its name, so another name alone changes the
  # bytes. A tier's hello runs as the plain one does and is not the plain one, on every host stage one builds for.
  local tier
  local -a tier_flags
  mkdir -p "$WORK/tier/plain" "$WORK/tier/o0" "$WORK/tier/release" "$WORK/tier/o3" || return 1
  for tier in plain o0 release o3; do
    tier_flags=()
    [ "$tier" = o0 ] && tier_flags=(-O 0)
    [ "$tier" = release ] && tier_flags=(--release)
    [ "$tier" = o3 ] && tier_flags=(-O 3)
    invoke_stage1 build -o "$WORK/tier/$tier/hello$EXE" ${tier_flags[@]+"${tier_flags[@]}"} ${static_option[@]+"${static_option[@]}"} "$REPO/samples/iyi/hello.iyi"
    [ "$RC" -eq 0 ] && [ ! -s "$WORK/stdout" ] && [ ! -s "$WORK/stderr" ] ||
      { show_failure "the $tier hello build exited $RC"; return 1; }
    execute_native "$WORK/tier/$tier/hello$EXE" && [ "$NATIVE_RC" -eq 0 ] &&
      cmp -s "$WORK/hello.expected" "$WORK/native.stdout" ||
      { show_failure "the $tier hello differs from the hosted output or status"; return 1; }
  done
  if cmp -s "$WORK/tier/plain/hello$EXE" "$WORK/tier/release/hello$EXE"; then
    echo "  FAIL: --release built the plain hello"; return 1
  fi
  if cmp -s "$WORK/tier/o0/hello$EXE" "$WORK/tier/release/hello$EXE"; then
    echo "  FAIL: --release built the -O 0 hello"; return 1
  fi
  if cmp -s "$WORK/tier/plain/hello$EXE" "$WORK/tier/o3/hello$EXE"; then
    echo "  FAIL: -O 3 built the plain hello"; return 1
  fi
  # An empty-prelude program. darwin's calls libSystem's getpid; an x86_64 Linux program that calls C beyond its C
  # subset links libc, and the PE linker's import table lists no getpid (check_calls_c holds both), so Linux and
  # Windows build one that calls nothing.
  local fixture="$REPO/bench/fixtures/lowprim_tuple_metaclass.iyi"
  [ "$HOST_OS" != darwin ] && fixture="$REPO/bench/fixtures/lower_struct_if_join.iyi"
  IYI_PATH="$REPO_NATIVE/src" "$BOOTSTRAP" build --prelude empty -o "$(native_path "$WORK/out/empty.hosted$EXE")" "$(native_path "$fixture")" \
    >"$WORK/hosted-empty.log" 2>&1 || { cat "$WORK/hosted-empty.log"; return 1; }
  "$WORK/out/empty.hosted$EXE" >"$WORK/empty.expected" 2>"$WORK/empty.hosted.stderr"
  local expected_rc=$?
  invoke_stage1 build --prelude empty -o "$WORK/out/empty$EXE" "$fixture"
  [ "$RC" -eq 0 ] && [ ! -s "$WORK/stdout" ] && [ ! -s "$WORK/stderr" ] ||
    { show_failure "empty-prelude fixture exited $RC"; return 1; }
  execute_native "$WORK/out/empty$EXE" && [ "$NATIVE_RC" -eq "$expected_rc" ] &&
    cmp -s "$WORK/empty.expected" "$WORK/native.stdout"
}

# A program for each of the three targets, from this host. The one for this host is the program a build without --target
# writes, byte for byte; the others are files of their target's format, and the object of each is one too. That
# another host writes the same bytes for a target takes two hosts, and is not asked here.
check_targets() {
  local triple exe obj magic
  mkdir -p "$WORK/targets/own" "$WORK/targets/named" || return 1
  invoke_stage1 build -o "$WORK/targets/own/probe$EXE" "$WORK/probe.iyi"
  [ "$RC" -eq 0 ] || { show_failure "the probe did not build"; return 1; }
  for triple in aarch64-apple-darwin x86_64-unknown-linux-gnu x86_64-pc-windows-msvc; do
    exe="" obj=.o
    case "$triple" in
      aarch64-apple-darwin) magic=cffaedfe ;;
      x86_64-pc-windows-msvc) magic=4d5a exe=.exe obj=.obj ;;
      *) magic=7f454c46 ;;
    esac
    invoke_stage1 build --target "$triple" -o "$WORK/targets/named/probe$exe" "$WORK/probe.iyi"
    [ "$RC" -eq 0 ] && [ ! -s "$WORK/stderr" ] && has_magic "$WORK/targets/named/probe$exe" "$magic" ||
      { show_failure "the program for $triple (exit $RC)"; return 1; }
    if [ "$triple" = "$NATIVE_TARGET" ] && ! cmp -s "$WORK/targets/own/probe$EXE" "$WORK/targets/named/probe$exe"; then
      echo "  FAIL: --target $triple is not the program this host builds without it"; return 1
    fi
    [ "$magic" = 4d5a ] && magic=6486
    invoke_stage1 build --cross-compile --target "$triple" -o "$WORK/targets/$triple$obj" "$WORK/probe.iyi"
    [ "$RC" -eq 0 ] && [ ! -s "$WORK/stderr" ] && grep -Fq "$triple" "$WORK/stdout" && has_magic "$WORK/targets/$triple$obj" "$magic" ||
      { show_failure "the object for $triple (exit $RC)"; return 1; }
  done
  # Nor does the program hold the directory it was written in, which Windows may spell with either separator.
  [ "$HOST_OS" = windows ] || return 0
  invoke_stage1 build -o "$(cygpath -w "$WORK/targets/named/probe.exe")" "$WORK/probe.iyi"
  [ "$RC" -eq 0 ] && cmp -s "$WORK/targets/own/probe.exe" "$WORK/targets/named/probe.exe" ||
    { show_failure "a program written at a path with backslashes is another one (exit $RC)"; return 1; }
}

has_magic() {
  [ "$(od -An -tx1 -N$((${#2} / 2)) "$1" | tr -d ' \n')" = "$2" ]
}

# The `release` compile-time flag follows the hosted compiler's rule, `-O 3` in a single module: `--release` asks for
# both and sets it, -O 3 alone leaves it unset, a later -O 0 clears it, and -O 3 with --single-module in either order
# sets it. The program is bench/native_release_exercise.sh's twin, which holds the hosted compiler's answer on macOS
# arm64; this holds stage one's on every host it builds for.
check_release_flag() {
  local fixture="$REPO/bench/fixtures/native_release/f1_release_flag.iyi" spec want printed
  local -a flag_args
  for spec in 'plain:false' 'o3:false' 'release:true' 'release-o0:false' 'o3-single:true' 'single-o3:true'; do
    want="${spec##*:}"
    flag_args=()
    case "${spec%%:*}" in
      release) flag_args=(--release) ;;
      o3) flag_args=(-O 3) ;;
      release-o0) flag_args=(--release -O 0) ;;
      o3-single) flag_args=(-O 3 --single-module) ;;
      single-o3) flag_args=(--single-module -O 3) ;;
    esac
    rm -f "$WORK/out/flag$EXE"
    invoke_stage1 build -o "$WORK/out/flag$EXE" ${flag_args[@]+"${flag_args[@]}"} "$fixture"
    [ "$RC" -eq 0 ] && [ ! -s "$WORK/stdout" ] && [ ! -s "$WORK/stderr" ] ||
      { show_failure "the release flag program (${spec%%:*}) exited $RC"; return 1; }
    execute_native "$WORK/out/flag$EXE" && [ "$NATIVE_RC" -eq 0 ] || return 1
    printed="$(tr -d '\r' <"$WORK/native.stdout")"
    [ "$printed" = "release flag: $want" ] ||
      { echo "  FAIL: built ${spec%%:*}, the program printed '$printed'; expected 'release flag: $want'"; return 1; }
  done
}

# A program that calls a C function outside the C subset (rt/libc_linux_x86_64.ir, which has getpid): on x86_64 Linux
# it links libc, by the host's C compiler driver (native/link/libc_link.iyi), so the executable has an interpreter
# and runs; the PE linker's import table lists no getpid and Microsoft's linker, which then looks, finds none in the
# system's libraries, so a Windows program that calls it is refused by that name and nothing is written. On Windows the fixture takes its process id from kernel32's GetCurrentProcessId, which the
# table lists, so the case writes a program that calls getpid.
check_calls_c() {
  rm -f "$WORK/out/calls-c"
  if [ "$HOST_OS" = windows ]; then
    printf 'lib LibC\n  fun getpid : Int32\nend\n\nLibC.getpid\n' >"$WORK/calls-c.iyi"
    invoke_stage1 build --prelude empty -o "$WORK/out/calls-c" "$WORK/calls-c.iyi"
    [ "$RC" -eq 1 ] && [ ! -s "$WORK/stdout" ] && [ ! -e "$WORK/out/calls-c" ] &&
      grep -Fq "Error: the program calls getpid, which no library this compiler links itself has, so Microsoft's linker links it, which failed" "$WORK/stderr" &&
      grep -Fq 'unresolved external symbol getpid' "$WORK/stderr" ||
      { show_failure "a program that calls C was not refused by the symbol's name (exit $RC)"; return 1; }
    return 0
  fi
  cat >"$WORK/calls-c.iyi" <<'IYI'
lib LibC
  fun getppid : Int32
end

LibC.getppid
IYI
  STAGE1_PATH="$ORIGINAL_PATH" invoke_stage1 build --prelude empty -o "$WORK/out/calls-c" "$WORK/calls-c.iyi"
  [ "$RC" -eq 0 ] && [ -x "$WORK/out/calls-c" ] && readelf -lW "$WORK/out/calls-c" 2>/dev/null | grep -q INTERP ||
    { show_failure "a program that calls getppid was not linked with libc (exit $RC)"; return 1; }
  "$WORK/out/calls-c" >/dev/null 2>&1 || { show_failure "the program that calls getppid, linked with libc, exits $?"; return 1; }
}

# A used lib's library that is not libSystem: only a used lib's `@[Link]` is linked, as hosted links it. On Linux and
# macOS it goes on the C compiler's link line as `-lz`, so the executable needs libz and runs; on Windows the program
# names a library that is nowhere (Crystal's package brings a z.lib), so it is refused by its name, and nothing is
# written. bench/selfhost_link_libraries_exercise.sh links libraries on all three.
check_link_annotation() {
  if [ "$HOST_OS" = windows ]; then
    printf '@[Link("nosuchzork")]\nlib LibZork\n  fun zork_answer : Int32\nend\nLibZork.zork_answer\n' >"$WORK/library.iyi"
  else
    printf '@[Link("z")]\nlib LibZ\n  fun zlibVersion : UInt8*\nend\nLibZ.zlibVersion\n' >"$WORK/library.iyi"
  fi
  rm -f "$WORK/out/library"
  STAGE1_PATH="$ORIGINAL_PATH" invoke_stage1 build --prelude empty -o "$WORK/out/library" "$WORK/library.iyi"
  if [ "$HOST_OS" = linux ]; then
    [ "$RC" -eq 0 ] && [ -x "$WORK/out/library" ] && readelf -dW "$WORK/out/library" 2>/dev/null | grep -q 'NEEDED.*libz\.so' ||
      { show_failure 'the library annotation was not linked as -lz with libc'; return 1; }
  elif [ "$HOST_OS" = darwin ]; then
    [ "$RC" -eq 0 ] && [ -x "$WORK/out/library" ] && otool -L "$WORK/out/library" | grep -q '/libz\.' ||
      { show_failure 'the library annotation was not linked as -lz'; return 1; }
  else
    [ "$RC" -eq 1 ] && [ ! -e "$WORK/out/library" ] && grep -Fq 'the program links with nosuchzork.lib, and nosuchzork.lib is not found' "$WORK/stderr" ||
      { show_failure 'the library that is nowhere was not refused by its name'; return 1; }
    return 0
  fi
  "$WORK/out/library" >/dev/null 2>&1 || { show_failure "the program linked with libz exits $?"; return 1; }
}

check_source_protection() {
  mkdir -p "$WORK/src/safe"
  cat >"$WORK/src/safe/main.iyi" <<'IYI'
module safe/main
import safe/helper::{answer}
answer
IYI
  cat >"$WORK/src/safe/helper.iyi" <<'IYI'
module safe/helper
pub def answer : Int32
  42
end
IYI
  cat "$WORK/src/safe/main.iyi" >"$WORK/main.original"
  cat "$WORK/src/safe/helper.iyi" >"$WORK/helper.original"
  # The aliases are named with the host's executable extension: an `-o` name without an extension gets it (`.exe` on
  # Windows, as the hosted compiler does), so there an extensionless alias was never the output and the case proved
  # nothing; `-o root-hardlink.exe` names the hard link itself.
  # Git Bash answers a plain `ln -s` with a copy, so on Windows the symlink is asked for as a native one
  # (MSYS=winsymlinks:nativestrict fails rather than copies) and checked to be a link; where the account lacks the
  # symlink privilege, that one alias is not tried and says so.
  ln "$WORK/src/safe/main.iyi" "$WORK/root-hardlink$EXE"
  ln "$WORK/src/safe/helper.iyi" "$WORK/import-hardlink$EXE"
  local aliases=("$WORK/src/safe/main.iyi" "$WORK/root-hardlink$EXE" "$WORK/src/safe/helper.iyi" "$WORK/import-hardlink$EXE")
  if [ "$HOST_OS" = windows ]; then
    if MSYS=winsymlinks:nativestrict ln -s "$WORK/src/safe/helper.iyi" "$WORK/import-symlink$EXE" 2>/dev/null &&
       [ -L "$WORK/import-symlink$EXE" ]; then
      aliases+=("$WORK/import-symlink$EXE")
    else
      rm -f "$WORK/import-symlink$EXE"
      echo "host-limited: stage-one source protection through a symlink needs the symlink privilege to make a native link"
    fi
  else
    ln -s "$WORK/src/safe/helper.iyi" "$WORK/import-symlink$EXE"
    aliases+=("$WORK/import-symlink$EXE")
  fi
  local verb output
  for verb in build run; do
    for output in "${aliases[@]}"; do
      invoke_stage1 "$verb" --prelude empty -o "$output" "$WORK/src/safe/main.iyi"
      [ "$RC" -eq 1 ] && grep -Fq 'source' "$WORK/stderr" &&
        cmp -s "$WORK/main.original" "$WORK/src/safe/main.iyi" &&
        cmp -s "$WORK/helper.original" "$WORK/src/safe/helper.iyi" ||
        { show_failure "$verb failed to protect source alias $output"; return 1; }
    done
  done
}

check_other_host() {
  local verb
  for verb in build run; do
    rm -f "$WORK/out/other$EXE"
    invoke_stage1 "$verb" -o "$WORK/out/other$EXE" "$REPO/samples/iyi/hello.iyi"
    [ "$RC" -eq 1 ] && [ ! -e "$WORK/out/other$EXE" ] &&
      grep -Fq 'this host is not one' "$WORK/stderr" ||
      { show_failure "$verb did not refuse on this host"; return 1; }
  done
  invoke_stage1 test "$REPO/bench/std_bool_test.iyi"
  [ "$RC" -eq 1 ] && grep -Fq 'this host is not one' "$WORK/stderr" ||
    { show_failure "test did not refuse on this host"; return 1; }
}

# The test runner is compared with the hosted command from the same directory.
# Its compiler diagnostics and platform backtrace addresses are not shared.
run_stage_at() {
  local directory="$1" tmp="$2" arg
  shift 2
  local -a native_args=()
  for arg in "$@"; do
    case "$arg" in "$REPO"/*|"$WORK"/*) arg="$(native_path "$arg")" || return 2 ;; esac
    native_args+=("$arg")
  done
  (cd "$directory" && env -u IYI_PATH -u CRYSTAL_PATH -u IYI_OPTS -u CRYSTAL_OPTS \
    TMPDIR="$(native_path "$tmp")" PATH="$TRIPWIRE_PATH:$ORIGINAL_PATH" "$STAGE1" "${native_args[@]}")
}

run_hosted_test() {
  local directory="$1" out="$2" err="$3" arg
  shift 3
  local -a native_args=()
  for arg in "$@"; do
    case "$arg" in "$REPO"/*|"$WORK"/*) arg="$(native_path "$arg")" || return 2 ;; esac
    native_args+=("$arg")
  done
  (cd "$directory" && env -u IYI_DAEMON_SOCKET -u CRYSTAL_DAEMON_SOCKET -u IYI_OPTS -u CRYSTAL_OPTS \
    TMPDIR="$WORK_NATIVE/htmp" PATH="$ORIGINAL_PATH" "$BOOTSTRAP" test "${native_args[@]}") >"$out" 2>"$err"
}

normalize_test_report() {
  awk '
    function finish() { if (nobuild && !evidence) bad=1; nobuild=0; evidence=0 }
    /^  / {
      if (nobuild) { evidence=1; next }
      if ($0 ~ /^  [0-9]+ +[^ ]+ +0x[0-9a-f]+ .* \+ [0-9]+$/) next
      sub("^    at .*[/\\\\]", "    at ")
      print
      next
    }
    { finish(); print; if ($0 ~ /: does not build$/) nobuild=1 }
    END { finish(); if (bad) exit 1 }
  ' "$1" >"$2"
}

compare_test_output() {
  local name="$1" rc="$2"
  [ -f "$WORK/base/$name.rc" ] || return 2
  normalize_test_report "$WORK/base/$name.out" "$WORK/base/$name.normal" || return 2
  normalize_test_report "$WORK/port.out" "$WORK/port.normal" || return 1
  if [ "$rc" = "$(cat "$WORK/base/$name.rc")" ] &&
     cmp -s "$WORK/base/$name.normal" "$WORK/port.normal" &&
     cmp -s "$WORK/base/$name.err" "$WORK/port.err" && empty_tmp; then
    return 0
  fi
  echo "decisive: $name differs from the hosted command or left a temporary file"
  diff -u "$WORK/base/$name.normal" "$WORK/port.normal" || true
  diff -u "$WORK/base/$name.err" "$WORK/port.err" || true
  echo "  hosted exit $(cat "$WORK/base/$name.rc"), port exit $rc"
  return 1
}

same_as_hosted() {
  local name="$1" directory="$2" rc
  shift 2
  run_hosted_test "$directory" "$WORK/base/$name.out" "$WORK/base/$name.err" "$@"
  rc=$?
  printf '%s\n' "$rc" >"$WORK/base/$name.rc"
  [ -z "$(ls -A "$WORK/htmp")" ] || { echo "  hosted left temporary files"; ls -A "$WORK/htmp"; return 1; }
  run_stage_at "$directory" "$WORK/tmp" test "$@" >"$WORK/port.out" 2>"$WORK/port.err"
  rc=$?
  compare_test_output "$name" "$rc" || return 1
  touch "$WORK/base/$name.ok"
}

port_same_as_base() {
  local name="$1" directory="$2" rc
  shift 2
  [ -f "$WORK/base/$name.rc" ] || return 2
  run_stage_at "$directory" "$WORK/tmp" test "$@" >"$WORK/port.out" 2>"$WORK/port.err"
  rc=$?
  PORT_RC=$rc
  compare_test_output "$name" "$rc"
}

make_test_fixtures() {
  mkdir -p "$WORK/base" "$WORK/htmp" "$WORK/tests/mixed/sub" "$WORK/tests/mixed/lib" \
    "$WORK/tests/mixed/.hidden" "$WORK/tests/mixed/mod" "$WORK/tests/runs" "$WORK/tests/flags" \
    "$WORK/tests/dups" "$WORK/tests/stored" "$WORK/tests/miscased" "$WORK/tests/empty" \
    "$WORK/tests/hung" "$WORK/tests/sig" "$WORK/tests/sigself" "$WORK/tests/winexit" "$WORK/tests/reports" \
    "$WORK/tests/plain/sub"
  cat >"$WORK/tests/mixed/a_pass_test.iyi" <<'IYI'
test "first" do
  assert_eq 1, 1
end
test "second" do
  assert_eq 2, 2
end
IYI
  cat >"$WORK/tests/mixed/b_fail_test.iyi" <<'IYI'
puts "before"
test "good" do
  assert_eq 1, 1
end
test "bad" do
  assert_eq 1, 2, "one is two"
end
test "later" do
  assert_eq 3, 3
end
IYI
  cat >"$WORK/tests/mixed/c_plain_test.iyi" <<'IYI'
STDOUT.write("out one\n")
STDOUT.flush
STDERR.write("err two\n")
STDERR.flush
STDOUT.write("\n")
STDOUT.flush
STDOUT.write("crlf line\r\n")
STDOUT.flush
STDOUT.write("out three\n")
STDOUT.flush
STDOUT.write("no newline")
STDOUT.flush
exit 3
IYI
  printf 'this_name_is_not_defined\n' >"$WORK/tests/mixed/d_nobuild_test.iyi"
  cat >"$WORK/tests/mixed/e_skip_test.iyi" <<'IYI'
test "one" do
  assert_eq 1, 1
end
test "later", skip: "not today" do
  assert_eq 1, 2
end
IYI
  cat >"$WORK/tests/mixed/f_segv_test.iyi" <<'IYI'
@[Unsafe("this test exercises a memory fault")]
module mixed/f_segv_test
Pointer(Int32).new(8_u64).value = 1
IYI
  printf 'exit 0\n' >"$WORK/tests/mixed/sub/g_pass_test.iyi"
  printf 'exit 1\n' >"$WORK/tests/mixed/lib/z_test.iyi"
  printf 'exit 1\n' >"$WORK/tests/mixed/.hidden/z_test.iyi"
  printf 'exit 1\n' >"$WORK/tests/mixed/mod/z_test.iyi"
  printf 'name = "nested"\n' >"$WORK/tests/mixed/mod/iyi.mod"
  printf 'exit 1\n' >"$WORK/tests/mixed/not_a_spec.iyi"
  if [ "$HOST_OS" != windows ]; then
    ln -s a_pass_test.iyi "$WORK/tests/mixed/alias_test.iyi"
    ln -s sub "$WORK/tests/mixed/sub_alias"
  fi
  # The same walk with no named test in it: programs that only print and exit, which stage one builds on every host.
  cp "$WORK/tests/mixed/c_plain_test.iyi" "$WORK/tests/mixed/d_nobuild_test.iyi" "$WORK/tests/plain/"
  cat >"$WORK/tests/plain/f_segv_test.iyi" <<'IYI'
@[Unsafe("this test exercises a memory fault")]
module plain/f_segv_test
Pointer(Int32).new(8_u64).value = 1
IYI
  printf 'exit 0\n' >"$WORK/tests/plain/sub/g_pass_test.iyi"
  cat >"$WORK/tests/runs/r_cases_test.iyi" <<'IYI'
test "good" do
  assert_eq 1, 1
end
test "bad" do
  assert_eq 1, 2
end
IYI
  printf 'exit 0\n' >"$WORK/tests/runs/r_plain_test.iyi"
  cat >"$WORK/tests/reports/report_test.iyi" <<'IYI'
import std/file::{File}
report = Program.env("IYI_TEST_REPORT") || ""
puts "report exists: #{File.exists?(report)}"
exit 1
IYI
  cat >"$WORK/tests/flags/flag_test.iyi" <<'IYI'
def release_flag : Bool
  {{ flag?(:release) }}
end
def custom_flag : Bool
  {{ flag?(:custom_test_flag) }}
end
puts release_flag
puts custom_flag
exit 1 unless release_flag && custom_flag
IYI
  cat >"$WORK/tests/flags/define.iyi" <<'IYI'
def custom_flag : Bool
  {{ flag?(:custom_test_flag) }}
end
puts custom_flag
IYI
  printf 'exit 0\n' >"$WORK/tests/dups/d_test.iyi"
  if [ "$HOST_OS" != windows ]; then ln -s d_test.iyi "$WORK/tests/dups/alias.iyi"; fi
  printf 'puts "stored"\nexit 1\n' >"$WORK/tests/stored/x_test.iyi"
  printf 'puts "stored unicode"\nexit 1\n' >"$WORK/tests/stored/Ä_test.iyi"
  printf 'exit 0\n' >"$WORK/tests/miscased/y_test.IYI"
  cat >"$WORK/tests/hung/h_test.iyi" <<'IYI'
puts "started"
STDOUT.flush
loop do
  sleep(1000)
end
IYI
  cat >"$WORK/tests/sig/abort_test.iyi" <<'IYI'
@[Unsafe("this test calls abort")]
module sig/abort_test
lib LibC
  fun abort : NoReturn
end
LibC.abort
IYI
  # Tests a signal ends, each sending it to itself through /bin/sh, so no C call is linked and stage one builds them
  # on Linux too: a signal the hosted Signal enum names, and one it reads as an abnormal end. (A SIGBUS sent by kill
  # is not a fault: the runtime's handler lets the test go on, under both compilers.)
  for sig in USR1 TERM; do
    sed "s/SIGNAL/$sig/" >"$WORK/tests/sigself/$(printf %s "$sig" | tr 'A-Z' 'a-z')_test.iyi" <<'IYI'
import std/process::{Process}

puts "signalling"
STDOUT.flush
Process.run("/bin/sh", ["-c", "kill -SIGNAL #{Process.pid}"])
sleep(10)
puts "the signal did not end the test"
IYI
  done
  # Windows ends no test by a signal, and iyi's runtime prints its own memory-fault line and exits 1 there, so the
  # mixed walk's fault test gets no sentence from the runner. A test that exits with an NTSTATUS error code ends
  # abnormally for the hosted command (status.cr exit_reason), and the report gives that status's sentence:
  # STATUS_FATAL_APP_EXIT, STATUS_ACCESS_VIOLATION, and a code status.cr does not name (STATUS_STACK_BUFFER_OVERRUN).
  printf 'puts "aborting"\nexit(0x40000015)\n' >"$WORK/tests/winexit/aborted_test.iyi"
  printf 'puts "faulting"\nexit(-1073741819)\n' >"$WORK/tests/winexit/fault_test.iyi"
  printf 'puts "overrunning"\nexit(-1073740791)\n' >"$WORK/tests/winexit/unknown_test.iyi"
}

check_test_bench() {
  same_as_hosted bench "$WORK/tests" "$REPO/bench/std_bool_test.iyi" "$REPO/bench/std_box_test.iyi" \
    "$REPO/bench/std_heap_test.iyi" "$REPO/bench/std_string_pool_test.iyi"
}

check_test_walk() {
  same_as_hosted walk_abs "$WORK/tests" "$WORK/tests/mixed" || return 1
  grep -q '^3 passed, 4 failed' "$WORK/base/walk_abs.out" &&
    grep -q 'f_segv_test.iyi: fail' "$WORK/base/walk_abs.out" &&
    grep -q 'the program died of a memory fault' "$WORK/base/walk_abs.out" &&
    grep -q 'd_nobuild_test.iyi: does not build' "$WORK/base/walk_abs.out" &&
    grep -q 'err two' "$WORK/base/walk_abs.out" || return 1
  same_as_hosted walk_dot "$WORK/tests/mixed"
}

# The walk and the report on programs with no named test.
check_test_walk_plain() {
  same_as_hosted walk_plain "$WORK/tests" "$WORK/tests/plain" || return 1
  grep -q '^1 passed, 3 failed' "$WORK/base/walk_plain.out" &&
    grep -q 'c_plain_test.iyi: fail' "$WORK/base/walk_plain.out" &&
    grep -q 'err two' "$WORK/base/walk_plain.out" &&
    grep -q 'd_nobuild_test.iyi: does not build' "$WORK/base/walk_plain.out"
}

check_test_run_text() {
  same_as_hosted run_good "$WORK/tests" --run good runs/r_cases_test.iyi &&
    same_as_hosted run_none "$WORK/tests" --run nomatch runs/ &&
    IYI_TEST_RUN=good same_as_hosted run_inherited "$WORK/tests" runs/r_cases_test.iyi &&
    IYI_TEST_RUN=good same_as_hosted run_override "$WORK/tests" --run bad runs/r_cases_test.iyi
}

check_test_report() {
  same_as_hosted report_absent "$WORK/tests" reports/report_test.iyi &&
    grep -q 'report exists: false' "$WORK/base/report_absent.out"
}

check_test_build_flags() {
  same_as_hosted flags_none "$WORK/tests" flags/flag_test.iyi &&
    same_as_hosted flags_both "$WORK/tests" --release -D custom_test_flag flags/flag_test.iyi &&
    same_as_hosted flags_define "$WORK/tests" --define custom_test_flag flags/flag_test.iyi &&
    same_as_hosted flags_joined "$WORK/tests" -Dcustom_test_flag --release flags/flag_test.iyi
}

check_test_discovery() {
  local third=dups/../dups/d_test.iyi
  [ "$HOST_OS" = windows ] || third=dups/alias.iyi
  same_as_hosted dups "$WORK/tests" dups/d_test.iyi dups/../dups/d_test.iyi "$third" &&
    same_as_hosted stored "$WORK/tests" stored/X_TEST.iyi &&
    same_as_hosted miscased "$WORK/tests" miscased/ &&
    same_as_hosted empty "$WORK/tests" empty/ || return 1
  if [ -f "$WORK/tests/stored/ä_TEST.iyi" ]; then
    same_as_hosted stored_unicode "$WORK/tests" stored/ä_TEST.iyi &&
      grep -q 'stored/Ä_test.iyi: fail' "$WORK/base/stored_unicode.out" || return 1
  else
    host_limited "Unicode stored-name comparison requires a case-insensitive filesystem"
  fi
}

check_test_signal() {
  same_as_hosted signal "$WORK/tests" sig/abort_test.iyi
}

# The sentence for each signal is the hosted command's, on every POSIX host.
check_test_self_signals() {
  same_as_hosted sigself "$WORK/tests" sigself/ || return 1
  grep -q '^0 passed, 2 failed' "$WORK/base/sigself.out" &&
    grep -Fq "killed by signal USR1 (received and didn't handle signal USR1)" "$WORK/base/sigself.out" &&
    grep -Fq 'killed by signal TERM (terminated abnormally)' "$WORK/base/sigself.out" ||
    { echo "  the hosted report lacks a signal's sentence"; cat "$WORK/base/sigself.out"; return 1; }
}

# The sentence for each abnormal Windows exit status is the hosted command's.
check_test_windows_exits() {
  same_as_hosted winexit "$WORK/tests" winexit/ || return 1
  grep -q '^0 passed, 3 failed' "$WORK/base/winexit.out" &&
    grep -q 'Process terminated abnormally$' "$WORK/base/winexit.out" &&
    grep -Fq 'the program died of a memory fault' "$WORK/base/winexit.out" &&
    grep -Fq 'Process terminated abnormally, the cause is unknown (status 0xc0000409)' "$WORK/base/winexit.out" ||
    { echo "  the hosted report lacks an exit status's sentence"; cat "$WORK/base/winexit.out"; return 1; }
}

# The options of the environment stand before the command line's own.
check_options_variable() {
  local variable rc
  for variable in IYI_OPTS CRYSTAL_OPTS; do
    (cd "$WORK/tests" && env -u IYI_PATH -u CRYSTAL_PATH -u IYI_OPTS -u CRYSTAL_OPTS \
      "$variable=-D custom_test_flag" TMPDIR="$WORK_NATIVE/tmp" PATH="$TRIPWIRE_PATH:$ORIGINAL_PATH" \
      "$STAGE1" run flags/define.iyi) >"$WORK/port.out" 2>"$WORK/port.err"
    rc=$?
    [ "$rc" -eq 0 ] && [ "$(tr -d '\r' <"$WORK/port.out")" = true ] && [ ! -s "$WORK/port.err" ] ||
      { echo "  FAIL: $variable was not read"; cat "$WORK/port.out" "$WORK/port.err"; return 1; }
  done
}

check_define_flag() {
  invoke_stage1 build -D custom_test_flag -o "$WORK/out/define$EXE" "$WORK/tests/flags/define.iyi"
  [ "$RC" -eq 0 ] && [ ! -s "$WORK/stdout" ] && [ ! -s "$WORK/stderr" ] || return 1
  "$WORK/out/define$EXE" >"$WORK/define.out" 2>"$WORK/define.err"
  [ "$?" -eq 0 ] && [ "$(tr -d '\r' <"$WORK/define.out")" = true ] && [ ! -s "$WORK/define.err" ]
}

check_test_hung() {
  local hp sp watcher hrc prc
  rm -f "$WORK/hung-watchdog"
  run_hosted_test "$WORK/tests" "$WORK/base/hung.out" "$WORK/base/hung.err" hung/h_test.iyi &
  hp=$!
  run_stage_at "$WORK/tests" "$WORK/tmp" test hung/h_test.iyi >"$WORK/port.out" 2>"$WORK/port.err" &
  sp=$!
  (
    sleep 180 &
    sleeper=$!
    trap 'kill "$sleeper" 2>/dev/null || true' EXIT
    wait "$sleeper" || exit 0
    touch "$WORK/hung-watchdog"
    kill "$hp" "$sp" 2>/dev/null || true
  ) &
  watcher=$!
  wait "$hp"; hrc=$?
  wait "$sp"; prc=$?
  kill "$watcher" 2>/dev/null || true
  wait "$watcher" 2>/dev/null || true
  [ ! -e "$WORK/hung-watchdog" ] || { echo "  hung test watchdog fired"; return 1; }
  printf '%s\n' "$hrc" >"$WORK/base/hung.rc"
  compare_test_output hung "$prc" || return 1
  touch "$WORK/base/hung.ok"
}

measured_phase="$(probe_stage1)"
primary_ok=0
run_ok=0
if [ "$STAGE1_FLOOR" = run ]; then
  if check_hello_build; then
    echo "  PASS: stage-one builds and runs hello"
    primary_ok=1
    [ "$measured_phase" != dispatch ] || measured_phase=build
  else
    echo "  FAIL: stage-one builds and runs hello"
    status=1
  fi
  if check_run_path; then
    echo "  PASS: stage-one run forwards arguments and status"
    run_ok=1
    [ "$measured_phase" != build ] || measured_phase=run
  else
    echo "  FAIL: stage-one run forwards arguments and status"
    status=1
  fi
  if [ "$primary_ok" -eq 1 ]; then
    case_run "output directories and new-inode rebuild" check_hello_paths
    case_run "the link needs no temporary directory and leaves no file" check_build_without_tmp
    case_run "the link leaves a file it did not make alone" check_build_beside_taken_name
    case_run "builds into one directory at once each write their own program" check_parallel_links
    if [ "$HOST_OS" = windows ]; then
      host_limited "an output on Windows ends in .exe, so none has the name of the link's file"
    else
      case_run "the link leaves what is at its file's name after the rename" check_build_named_as_link
      case_run "a closed standard stream stays closed" check_closed_streams
    fi
    case_run "accepted options and empty prelude" check_accepted_options
    case_run "programs and objects of the three targets" check_targets
    case_run "--release sets the release flag and -O 3 does not" check_release_flag
    make_test_fixtures
    case_run "test walks and reports programs with no named test" check_test_walk_plain
    case_run "test runs the four standard-library tests" check_test_bench
    case_run "test walks and reports mixed results" check_test_walk
    case_run "test selects named cases" check_test_run_text
    case_run "test creates the report only for a named case" check_test_report
    case_run "test passes build flags" check_test_build_flags
    case_run "test discovers and deduplicates paths" check_test_discovery
    if [ "$HOST_OS" = darwin ]; then
      case_run "test reports an abort" check_test_signal
    else
      host_limited "test abort fixture requires the darwin native linker"
    fi
    if [ "$HOST_OS" != windows ]; then
      case_run "test reports a test a signal ended" check_test_self_signals
    else
      case_run "test reports a test that exits with an abnormal status" check_test_windows_exits
    fi
    case_run "the options of the environment" check_options_variable
    if check_define_flag; then
      touch "$WORK/base/define.ok"
      echo "  PASS: build passes -D to flag?"
    else
      echo "  FAIL: build passes -D to flag?"
      status=1
    fi
    case_run "test kills a hung program at the hosted deadline" check_test_hung
  else
    echo "  NOT PROVEN: output paths, rebuild and accepted-options execution need a working hello build"
  fi
  case_run "invalid and missing sources" check_invalid_sources
  case_run "unsupported options" check_unsupported_options
  case_run "resolved source identity protection" check_source_protection
  case_run "library annotations" check_link_annotation
  if [ "$HOST_OS" != darwin ]; then case_run "a program that calls C beyond the subset links libc, or is refused by the symbol" check_calls_c; fi
else
  host_limited 'stage-one native builds, runs, and build/run mutation probes require a host stage one builds for: macOS arm64, Linux x86_64 or Windows x86_64'
  case_run "build and run refuse this host" check_other_host
fi
case_run "unsupported commands" check_unsupported_verb
if tripwire_fired "$WORK/tripwire.log"; then
  echo "  FAIL: an LLVM or external tool was invoked:"
  cat "$WORK/tripwire.log"
  status=1
elif [ "$HOST_OS" = windows ]; then
  host_limited 'stage-one external-tool tripwire uses POSIX shell shims and cannot establish interception of native Windows process launches'
else
  echo "  PASS: no LLVM or external build tool was invoked"
fi
measured_rank="$(phase_rank "$measured_phase")"
floor_rank="$(phase_rank "$STAGE1_FLOOR")"

matched=0
total=1
regressions=0

if [ "$measured_rank" -ge "$floor_rank" ]; then
  printf "  %-22s %-10s %-10s %s\n" "Unit" "Floor" "Measured" "Status"
  printf "  %-22s %-10s %-10s %s\n" "stage-one exe" "$STAGE1_FLOOR" "$measured_phase" "matched"
  matched=$((matched + 1))
else
  printf "  %-22s %-10s %-10s %s\n" "stage-one exe" "$STAGE1_FLOOR" "$measured_phase" "REGRESSION"
  regressions=$((regressions + 1))
  status=1
fi
echo "  Phase summary: $matched/$total stage-one targets match or exceed committed floor ($regressions regressions)"

echo
echo "== 4. Guarded mutation proof: compile each mutant before probing it"
mutations_caught=0
mutations_run=0

build_mutant() {
  rm -f "$MUT_BINARY"
  if ! LLVM_CONFIG="$(native_path "$TRIPWIRE_PATH/llvm-config")" "$BOOTSTRAP" build -o "$(native_path "$MUT_BINARY")" "$(native_path "$ENTRY")" >"$WORK/mut_build.log" 2>&1; then
    echo "  mutant did not compile; it cannot count as caught"
    cat "$WORK/mut_build.log"
    return 2
  fi
  if [ "$HOST_OS" = darwin ]; then
    check_native "$MUT_BINARY" || return 2
  fi
  STAGE1="$MUT_BINARY"
}

# A failed mutant compilation is not a caught regression. Each check returns
# nonzero only for the particular wrong behaviour the mutation introduces.
check_dispatch_regresses() {
  build_mutant || return 2
  [ "$(phase_rank "$measured_phase")" -ge 2 ] || return 2
  invoke_stage1 version
  if [ "$RC" -eq 0 ] && grep -qx 'mutated' "$WORK/stdout"; then return 1; fi
  return 0
}

check_build_regresses() {
  build_mutant || return 2
  [ "$primary_ok" -eq 1 ] || { echo "  hello baseline failed; mutation detection is unproven"; return 2; }
  rm -f "$WORK/out/mut-build$EXE"
  invoke_stage1 build "$REPO/samples/iyi/hello.iyi" -o "$WORK/out/mut-build$EXE"
  if [ "$RC" -eq 0 ] && [ ! -e "$WORK/out/mut-build$EXE" ]; then return 1; fi
  return 0
}

check_run_regresses() {
  build_mutant || return 2
  [ "$run_ok" -eq 1 ] || { echo "  run baseline failed; mutation detection is unproven"; return 2; }
  invoke_stage1 run "$WORK/probe.iyi" -- alpha beta
  if [ "$RC" -eq 0 ] && cmp -s "$WORK/probe.expected" "$WORK/stdout"; then return 1; fi
  return 0
}

# A stage one that gives --release no tier builds the -O 0 hello for it, of a program that is told `release` as --release tells it:
# the prelude copies bytes in another way there.
check_tier_regresses() {
  build_mutant || return 2
  [ "$primary_ok" -eq 1 ] || { echo "  hello baseline failed; mutation detection is unproven"; return 2; }
  mkdir -p "$WORK/mut-tier/plain" "$WORK/mut-tier/release" || return 2
  rm -f "$WORK/mut-tier/plain/hello$EXE" "$WORK/mut-tier/release/hello$EXE"
  invoke_stage1 build -O 0 -Drelease -o "$WORK/mut-tier/plain/hello$EXE" "$REPO/samples/iyi/hello.iyi"
  [ "$RC" -eq 0 ] && [ -e "$WORK/mut-tier/plain/hello$EXE" ] || return 2
  invoke_stage1 build --release -o "$WORK/mut-tier/release/hello$EXE" "$REPO/samples/iyi/hello.iyi"
  [ "$RC" -eq 0 ] && [ -e "$WORK/mut-tier/release/hello$EXE" ] || return 2
  if cmp -s "$WORK/mut-tier/plain/hello$EXE" "$WORK/mut-tier/release/hello$EXE"; then return 1; fi
  return 0
}

# A stage one that does not pass --release on as the flag compiles the program with `release` unset.
check_release_flag_regresses() {
  build_mutant || return 2
  [ "$primary_ok" -eq 1 ] || { echo "  hello baseline failed; mutation detection is unproven"; return 2; }
  rm -f "$WORK/out/mut-flag$EXE"
  invoke_stage1 build --release -o "$WORK/out/mut-flag$EXE" "$REPO/bench/fixtures/native_release/f1_release_flag.iyi"
  [ "$RC" -eq 0 ] && [ -e "$WORK/out/mut-flag$EXE" ] || return 2
  "$WORK/out/mut-flag$EXE" >"$WORK/mut-flag.stdout" 2>/dev/null || return 2
  if [ "$(tr -d '\r' <"$WORK/mut-flag.stdout")" = 'release flag: false' ]; then return 1; fi
  return 0
}

# Windows: `--target` with another Windows triple must be refused. A stage one that takes it builds this host's
# MSVC program under the other triple's name.
check_tmp_regresses() {
  build_mutant || return 2
  [ "$primary_ok" -eq 1 ] || return 2
  STAGE1_TMPDIR="$WORK_NATIVE/no-such-tmp"
  invoke_stage1 build "$REPO/samples/iyi/hello.iyi" -o "$WORK/out/mut-notmp$EXE"
  STAGE1_TMPDIR=""
  if [ "$RC" -ne 0 ] && [ ! -e "$WORK/out/mut-notmp$EXE" ]; then return 1; fi
  return 0
}

check_parallel_links_regresses() {
  build_mutant || return 2
  [ "$primary_ok" -eq 1 ] || return 2
  check_parallel_links
}

check_named_as_link_regresses() {
  build_mutant || return 2
  [ "$primary_ok" -eq 1 ] || return 2
  check_build_named_as_link
}

check_taken_name_regresses() {
  build_mutant || return 2
  [ "$primary_ok" -eq 1 ] || return 2
  rm -f "$WORK/out/mut-taken$EXE"
  printf 'keep' > "$WORK/out/.iyi-link_0"
  invoke_stage1 build "$REPO/samples/iyi/hello.iyi" -o "$WORK/out/mut-taken$EXE"
  local rc="$RC"
  rm -f "$WORK/out/.iyi-link_0"
  if [ "$rc" -ne 0 ] && [ ! -e "$WORK/out/mut-taken$EXE" ]; then return 1; fi
  return 0
}

check_closed_streams_regresses() {
  build_mutant || return 2
  [ "$run_ok" -eq 1 ] || { echo "  run baseline failed; mutation detection is unproven"; return 2; }
  check_closed_streams >"$WORK/closed.log" || return 1
  return 0
}

check_targets_regress() {
  build_mutant || return 2
  [ "$primary_ok" -eq 1 ] || { echo "  hello baseline failed; mutation detection is unproven"; return 2; }
  check_targets
}

check_test_mutant() {
  local name="$1" directory="$2" rc
  shift 2
  [ -f "$WORK/base/$name.ok" ] || { echo "  $name baseline did not pass"; return 2; }
  build_mutant || return 2
  port_same_as_base "$name" "$directory" "$@"
  rc=$?
  rm -f "$WORK/tmp"/*
  # A crash, or a test that no longer builds, also differs from the base; neither is the wrong behaviour the proof
  # names, so neither counts as caught.
  case "$PORT_RC" in 0 | 1) ;; *) echo "  INVALID MUTANT: the test command ended with status $PORT_RC"; return 2 ;; esac
  if [ "$rc" -eq 1 ] && grep -q ': does not build$' "$WORK/port.out" && ! grep -q ': does not build$' "$WORK/base/$name.out"; then
    echo "  INVALID MUTANT: $name no longer builds its tests"
    return 2
  fi
  return "$rc"
}

check_define_mutant() {
  [ -f "$WORK/base/define.ok" ] || return 2
  build_mutant || return 2
  check_define_flag
}

prove_test_mutation() {
  mutations_run=$((mutations_run + 1))
  if prove_mutation "$@"; then
    mutations_caught=$((mutations_caught + 1))
  else
    status=1
  fi
}

mutations_run=$((mutations_run + 1))
if prove_mutation "the version line severed from the command" "$REPO/src/compiler/command/front.iyi" \
  "      return said(description)" '      return said("mutated")' \
  -- check_dispatch_regresses; then
  mutations_caught=$((mutations_caught + 1))
else
  status=1
fi
if [ "$STAGE1_FLOOR" = run ]; then
  mutations_run=$((mutations_run + 1))
  if prove_mutation "the link makes its file under the temporary directory" "$REPO/src/compiler/lower/program.iyi" \
    '  temp = fresh_link_file(File.dirname(File.expand_path(output)))' '  temp = File.tempfile(".iyi-link")' \
    -- check_tmp_regresses; then
    mutations_caught=$((mutations_caught + 1))
  else
    status=1
  fi
  mutations_run=$((mutations_run + 1))
  if prove_mutation "the link's name is the same whatever is at it" "$REPO/src/compiler/lower/program.iyi" \
    '    path = File.join(dir, ".iyi-link_#{attempt}")' '    path = File.join(dir, ".iyi-link_0")' \
    -- check_taken_name_regresses; then
    mutations_caught=$((mutations_caught + 1))
  else
    status=1
  fi
  mutations_run=$((mutations_run + 1))
  if prove_mutation "the link gives its name up before it writes" "$REPO/src/compiler/lower/program.iyi" \
    $'  defer begin\n    File.delete(temp) if !renamed && File.exists?(temp)\n  end' $'  File.delete(temp)\n  sleep(20)' \
    -- check_parallel_links_regresses; then
    mutations_caught=$((mutations_caught + 1))
  else
    status=1
  fi
  if [ "$HOST_OS" != windows ]; then
    mutations_run=$((mutations_run + 1))
    if prove_mutation "the link deletes what is at its file's name after the rename" "$REPO/src/compiler/lower/program.iyi" \
      $'    File.rename(temp, output)\n    renamed = true' $'    File.rename(temp, output)\n    renamed = false' \
      -- check_named_as_link_regresses; then
      mutations_caught=$((mutations_caught + 1))
    else
      status=1
    fi
    mutations_run=$((mutations_run + 1))
    if prove_mutation "a closed standard stream is not held" "$REPO/src/compiler/stage1.iyi" \
      $'\nhold_closed_streams\n' $'\n' \
      -- check_closed_streams_regresses; then
      mutations_caught=$((mutations_caught + 1))
    else
      status=1
    fi
  fi
  mutations_run=$((mutations_run + 1))
  if prove_mutation "build returns without compiling" "$REPO/src/compiler/command/execute.iyi" \
    '    result = compile(opts, output, config_path)' '    result = 0' \
    -- check_build_regresses; then
    mutations_caught=$((mutations_caught + 1))
  else
    status=1
  fi
  mutations_run=$((mutations_run + 1))
  if prove_mutation "run drops the child exit status" "$REPO/src/compiler/command/execute.iyi" \
    '      return ended.exit_code if sentence.nil?' '      return 0 if sentence.nil?' \
    -- check_run_regresses; then
    mutations_caught=$((mutations_caught + 1))
  else
    status=1
  fi
  mutations_run=$((mutations_run + 1))
  if prove_mutation "--release is given no tier" "$REPO/src/compiler/command/analysis.iyi" \
    '    config.opt_tier = OptTier::Release unless opts.optimization_mode == "0"' \
    '    config.opt_tier = OptTier::None unless opts.optimization_mode == "0"' \
    -- check_tier_regresses; then
    mutations_caught=$((mutations_caught + 1))
  else
    status=1
  fi
  mutations_run=$((mutations_run + 1))
  if prove_mutation "--release does not set the release flag" "$REPO/src/compiler/command/analysis.iyi" \
    '    config.release = opts.optimization_mode == "3" && opts.single_module' '    config.release = false' \
    -- check_release_flag_regresses; then
    mutations_caught=$((mutations_caught + 1))
  else
    status=1
  fi
  RUNNER="$REPO/src/compiler/command/test_runner.iyi"
  DRIVER="$REPO/src/compiler/command/driver.iyi"
  prove_test_mutation "nonzero test exit reported as pass" "$RUNNER" \
    '    TestVerdict.new(file, "fail", evidence, cases)' '    TestVerdict.new(file, "pass", evidence, cases)' \
    -- check_test_mutant walk_plain "$WORK/tests" "$WORK/tests/plain"
  prove_test_mutation "test stderr discarded" "$RUNNER" \
    'error: Redirect::Output, env: environment' 'error: Redirect::Null, env: environment' \
    -- check_test_mutant walk_plain "$WORK/tests" "$WORK/tests/plain"
  prove_test_mutation "test selection omitted" "$RUNNER" \
    '    environment["IYI_TEST_RUN"] = only if only' '    nil' \
    -- check_test_mutant run_good "$WORK/tests" --run good runs/r_cases_test.iyi
  # On Windows the mixed walk's fault test exits 1 and gets no sentence; the abnormal exit statuses do.
  death_fixture=(walk_abs "$WORK/tests" "$WORK/tests/mixed")
  [ "$HOST_OS" != windows ] || death_fixture=(winexit "$WORK/tests" winexit/)
  prove_test_mutation "test death sentence omitted" "$RUNNER" \
    '      evidence += sentence + "\n"' '      evidence += ""' \
    -- check_test_mutant "${death_fixture[@]}"
  prove_test_mutation "nilable type answered false" "$REPO/src/compiler/macros/methods.iyi" \
    '          return BoolLiteral.new(nilable.as(Bool)) unless nilable.nil?' '          return BoolLiteral.new(false) unless nilable.nil?' \
    -- check_test_mutant bench "$WORK/tests" "$REPO/bench/std_bool_test.iyi" "$REPO/bench/std_box_test.iyi" \
      "$REPO/bench/std_heap_test.iyi" "$REPO/bench/std_string_pool_test.iyi"
  case "$HOST_OS" in
    linux) usr1='        when 10 then "USR1"' ;;
    darwin) usr1='        when 30 then "USR1"' ;;
    *) usr1= ;;
  esac
  if [ -n "$usr1" ]; then
    prove_test_mutation "a signal named as another" "$RUNNER" \
      "$usr1" "${usr1%\"USR1\"}\"USR2\"" \
      -- check_test_mutant sigself "$WORK/tests" sigself/
  fi
  prove_test_mutation "test build flags omitted" "$RUNNER" \
    '    arguments = ["build", file, "-o", binary] + @options.build_flags' '    arguments = ["build", file, "-o", binary]' \
    -- check_test_mutant flags_both "$WORK/tests" --release -D custom_test_flag flags/flag_test.iyi
  prove_test_mutation "test executable left in temp" "$RUNNER" \
    '    OutputFiles.remove(binary)' '    nil' \
    -- check_test_mutant walk_plain "$WORK/tests" "$WORK/tests/plain"
  prove_test_mutation "default test deadline changed" "$DRIVER" \
    '    timeout = 60.0' '    timeout = 1.0' \
    -- check_test_mutant hung "$WORK/tests" hung/h_test.iyi
  third=dups/../dups/d_test.iyi
  [ "$HOST_OS" = windows ] || third=dups/alias.iyi
  prove_test_mutation "test path deduplication omitted" "$DRIVER" \
    '    files = files.uniq { |file| test_file_key(file) }.sorted' '    files = files.sorted' \
    -- check_test_mutant dups "$WORK/tests" dups/d_test.iyi dups/../dups/d_test.iyi "$third"
  if [ "$HOST_OS" != linux ]; then
    prove_test_mutation "test stored filename ignored" "$DRIVER" \
      '        files << CommandDriver.stored_name(path)' '        files << path' \
      -- check_test_mutant stored "$WORK/tests" stored/X_TEST.iyi
  else
    host_limited "stored filename mutation needs darwin or Windows"
  fi
  # "nilable type answered false" is proven above, beside the other proofs that run a named test.
  prove_test_mutation "build does not pass its defines" "$REPO/src/compiler/command/analysis.iyi" \
    '    config.flags = opts.flags.dup' '    config.flags = [] of String' \
    -- check_define_mutant
  mutations_run=$((mutations_run + 1))
  if prove_mutation "--target is not passed on" "$REPO/src/compiler/command/analysis.iyi" \
    '    config = CompilerConfig.new(output, target.to_s)' '    config = CompilerConfig.new(output, host_target)' \
    -- check_targets_regress; then
    mutations_caught=$((mutations_caught + 1))
  else
    status=1
  fi
fi
if tripwire_fired "$WORK/tripwire.log"; then
  echo "  FAIL: an LLVM or external tool was invoked during mutation checks"
  cat "$WORK/tripwire.log"
  status=1
fi

echo "  Mutation summary: $mutations_caught/$mutations_run regressions caught"
if ! STAGE1="$STAGE1" IYI_PATH="$REPO_NATIVE/src" bash "$REPO/bench/up_to_date_typed.sh"; then
  status=1
fi
# The code kept from build to build: a program edited at random is what it is without it, whatever the edit and whatever
# became of the kept file.
if ! "$PY" "$REPO/bench/code_cache_edits.py" --iyi "$STAGE1" --iyi-path "$REPO_NATIVE/src" --edits 40 --work "$WORK_NATIVE/edits"; then
  status=1
fi
# And the --release executable written again from the last build's: after each edit it is what a build without it writes.
if ! "$PY" "$REPO/bench/code_cache_edits.py" --iyi "$STAGE1" --iyi-path "$REPO_NATIVE/src" --record --edits 25 --seed 2 --work "$WORK_NATIVE/whole"; then
  status=1
fi

echo
if [ "$status" -eq 0 ]; then
  echo "ALL SELFHOST STAGE ONE CHECKS PASSED"
else
  echo "SELFHOST STAGE ONE CHECKS FAILED"
fi
exit $status
