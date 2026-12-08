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
MUT_TARGET="$REPO/src/compiler/command/driver.iyi"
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
  env -u IYI_PATH -u CRYSTAL_PATH -u IYI_OPTS \
    TMPDIR="$WORK_NATIVE/tmp" PATH="${STAGE1_PATH:-$TRIPWIRE_PATH:$ORIGINAL_PATH}" "$STAGE1" "${native_args[@]}"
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

# The target stage one builds for on this host, and another one it must refuse.
NATIVE_TARGET=aarch64-apple-darwin
OTHER_TARGET=x86_64-unknown-linux-gnu
if [ "$HOST_ID" = linux-x86_64 ]; then
  NATIVE_TARGET=x86_64-unknown-linux-gnu
  OTHER_TARGET=aarch64-apple-darwin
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
  expected_version="iyi $(tr -d ' \r\n' < "$REPO/src/IYI_VERSION")"
  grep -qF "$expected_version" "$out" || ok=0
  local expected_target="${IYI_CONFIG_TARGET:-}"
  if [ -z "$expected_target" ]; then
    case "$HOST_ID" in
      darwin-arm64) expected_target=aarch64-apple-darwin ;;
      darwin-x86_64) expected_target=x86_64-apple-darwin ;;
      linux-arm64) expected_target=aarch64-unknown-linux-gnu ;;
      linux-x86_64) expected_target=x86_64-unknown-linux-gnu ;;
      windows-x86_64) expected_target=x86_64-pc-windows-msvc ;;
      *) echo "unsupported stage-one target: $HOST_ID" >&2; return 1 ;;
    esac
  fi
  case "$expected_target" in arm64-*) expected_target="aarch64-${expected_target#arm64-}" ;; esac
  grep -Fq "Default target: $expected_target" "$out" || ok=0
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
  grep -q "unknown command: definitely_not_a_command" "$out" || ok=0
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
  before="$(ls -i "$WORK/out/hello$EXE" | awk '{ print $1 }')"
  invoke_stage1 build "$REPO/samples/iyi/hello.iyi" -o "$WORK/out/hello$EXE"
  [ "$RC" -eq 0 ] && [ ! -s "$WORK/stdout" ] && [ ! -s "$WORK/stderr" ] ||
    { show_failure "rebuild exited $RC"; return 1; }
  after="$(ls -i "$WORK/out/hello$EXE" | awk '{ print $1 }')"
  [ "$before" != "$after" ] || { echo "  FAIL: rebuild reused executable inode $before"; return 1; }
  execute_native "$WORK/out/hello$EXE" && [ "$NATIVE_RC" -eq 0 ] &&
    cmp -s "$WORK/hello.expected" "$WORK/native.stdout"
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
  invoke_stage1 check "$REPO/samples/iyi/hello.iyi"
  [ "$RC" -eq 1 ] && grep -Fq 'check' "$WORK/stderr" ||
    { show_failure "check did not refuse by name"; return 1; }
  invoke_stage1 run --sandbox "$REPO/samples/iyi/hello.iyi"
  [ "$RC" -eq 1 ] && grep -Fq 'run --sandbox' "$WORK/stderr" ||
    { show_failure "run --sandbox did not refuse by name"; return 1; }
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
  refuse_build 'multiple source' "$REPO/samples/iyi/hello.iyi" || failed=1
  invoke_stage1 build -o "$WORK/out/refused" --stdin-filename stdin.iyi
  [ "$RC" -eq 1 ] && [ ! -e "$WORK/out/refused" ] && grep -Fq -- '--stdin-filename' "$WORK/stderr" ||
    { show_failure '--stdin-filename'; failed=1; }
  refuse_build --crystal --crystal || failed=1
  refuse_build --prelude --prelude prelude || failed=1
  refuse_build --prelude --prelude other || failed=1
  refuse_build --target --target "$OTHER_TARGET" || failed=1
  # Another Windows triple is not this host's target: the code generator has a description for the MSVC
  # environment and no other.
  if [ "$HOST_OS" = windows ]; then refuse_build --target --target x86_64-pc-windows-gnu || failed=1; fi
  refuse_build --cross-compile --cross-compile || failed=1
  refuse_build --emit --emit llvm-ir || failed=1
  refuse_build --emit --emit llvm-bc || failed=1
  refuse_build --emit --emit obj || failed=1
  refuse_build --emit --emit asm || failed=1
  refuse_build --ll --ll || failed=1
  refuse_build --x86-asm-syntax --x86-asm-syntax intel || failed=1
  refuse_build --debug --debug || failed=1
  local flag flag_file
  for flag in stale-key stale-accept stale-block stale-dump-elements stale-inputs; do
    flag_file="$WORK/out/$flag"
    rm -f "$WORK/out/refused" "$WORK/out/refused.o" "$flag_file"
    invoke_stage1 build -o "$WORK/out/refused" "--$flag" "$flag_file" "$REPO/samples/iyi/hello.iyi"
    printf 'Error: --%s is not in the self-hosted compiler yet\n' "$flag" >"$WORK/stale.expected"
    if [ "$RC" -eq 1 ] && [ ! -s "$WORK/stdout" ] &&
       [ ! -e "$WORK/out/refused" ] && [ ! -e "$WORK/out/refused.o" ] && [ ! -e "$flag_file" ] &&
       cmp -s "$WORK/stale.expected" "$WORK/stderr"; then
      echo "  --$flag refused without creating output"
    else
      show_failure "--$flag did not refuse exactly or created output (exit $RC)"
      failed=1
    fi
  done
  local level
  for level in 1 2 s z; do
    refuse_build "-O $level is not in the self-hosted compiler yet" -O "$level" || failed=1
  done
  refuse_build -D -D CUSTOM || failed=1
  refuse_build --mcpu --mcpu generic || failed=1
  refuse_build --mattr --mattr +test || failed=1
  refuse_build --mcmodel --mcmodel small || failed=1
  refuse_build --link-flags --link-flags -ltest || failed=1
  # darwin cannot link libSystem statically; an x86_64 Linux executable is static whether asked or not
  # (check_accepted_options builds with --static there).
  if [ "$HOST_OS" = darwin ]; then refuse_build --static --static || failed=1; fi
  refuse_build --no-codegen --no-codegen || failed=1
  refuse_build '-f json' -f json || failed=1
  refuse_build --error-on-warnings --error-on-warnings || failed=1
  refuse_build --exclude-warnings --exclude-warnings test || failed=1
  refuse_build --stats --stats || failed=1
  refuse_build --progress --progress || failed=1
  refuse_build --time --time || failed=1
  refuse_build --iyi-keep --iyi-keep Test || failed=1
  refuse_build --emit-bind --emit-bind "$WORK/bind" || failed=1
  refuse_build --emit-iyimod --emit-iyimod "$WORK/mods-out" || failed=1
  refuse_build --use-iyimod --use-iyimod "$WORK/mods-in" || failed=1
  printf 'puts 1\n' >"$WORK/foreign.cr"
  invoke_stage1 build -o "$WORK/out/refused" "$WORK/foreign.cr"
  [ "$RC" -eq 1 ] && [ ! -e "$WORK/out/refused" ] && grep -Fq 'foreign.cr' "$WORK/stderr" ||
    { show_failure '.cr boundary'; failed=1; }
  mkdir -p "$WORK/workspace/mods"
  printf 'puts 1\n' >"$WORK/workspace/main.iyi"
  invoke_stage1 build -o "$WORK/out/refused" "$WORK/workspace/main.iyi"
  [ "$RC" -eq 1 ] && [ ! -e "$WORK/out/refused" ] && grep -Fq 'workspace mods' "$WORK/stderr" ||
    { show_failure 'workspace mods'; failed=1; }
  env -u IYI_PATH -u CRYSTAL_PATH TMPDIR="$WORK/tmp" PATH="$TRIPWIRE_PATH:$ORIGINAL_PATH" \
    IYI_OPTS=--release "$STAGE1" build -o "$WORK/out/refused" "$REPO/samples/iyi/hello.iyi" \
    >"$WORK/stdout" 2>"$WORK/stderr"
  RC=$?
  [ "$RC" -eq 1 ] && [ ! -e "$WORK/out/refused" ] && grep -Fq IYI_OPTS "$WORK/stderr" ||
    { show_failure 'IYI_OPTS'; failed=1; }
  [ "$failed" -eq 0 ]
}

check_accepted_options() {
  local static_option=()
  [ "$HOST_OS" = linux ] && static_option=(--static)
  invoke_stage1 build -o "$WORK/out/accepted$EXE" --no-debug --frame-pointers always \
    --single-module --threads 2 --no-color --error-trace --force --verbose \
    -O 0 --warnings none -f text --target "$NATIVE_TARGET" ${static_option[@]+"${static_option[@]}"} "$REPO/samples/iyi/hello.iyi"
  [ "$RC" -eq 0 ] && [ ! -s "$WORK/stdout" ] && [ ! -s "$WORK/stderr" ] ||
    { show_failure "accepted options exited $RC"; return 1; }
  execute_native "$WORK/out/accepted$EXE" && [ "$NATIVE_RC" -eq 0 ] &&
    cmp -s "$WORK/hello.expected" "$WORK/native.stdout" || return 1
  # The release tier. The plain hello, the --release hello and the -O 3 hello are each written under one name in a
  # directory of its own: the darwin linker signs an executable under its name, so another name alone changes the
  # bytes. A tier's hello runs as the plain one does and is not the plain one, on every host stage one builds for.
  local tier
  local -a tier_flags
  mkdir -p "$WORK/tier/plain" "$WORK/tier/release" "$WORK/tier/o3" || return 1
  for tier in plain release o3; do
    tier_flags=()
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
# and runs; the PE linker's import table lists no getpid, so a Windows program that calls it is refused by that name
# and nothing is written. On Windows the fixture takes its process id from kernel32's GetCurrentProcessId, which the
# table lists, so the case writes a program that calls getpid.
check_calls_c() {
  rm -f "$WORK/out/calls-c"
  if [ "$HOST_OS" = windows ]; then
    printf 'lib LibC\n  fun getpid : Int32\nend\n\nLibC.getpid\n' >"$WORK/calls-c.iyi"
    invoke_stage1 build --prelude empty -o "$WORK/out/calls-c" "$WORK/calls-c.iyi"
    printf 'Error: link: undefined symbol getpid, referenced from object 1: no object defines it, and the import table (compiler/native/link/pe_imports) lists it under no DLL of the floor\n' >"$WORK/calls-c.expected"
    tr -d '\r' <"$WORK/stderr" >"$WORK/stderr.lf" && cp "$WORK/stderr.lf" "$WORK/stderr"
    [ "$RC" -eq 1 ] && [ ! -s "$WORK/stdout" ] && [ ! -e "$WORK/out/calls-c" ] && cmp -s "$WORK/calls-c.expected" "$WORK/stderr" ||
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

# A used lib's library that is not libSystem: only a used lib's `@[Link]` is linked, as hosted links it. On x86_64
# Linux it goes on the libc link line as `-lz`, so the executable needs libz and runs; elsewhere the native linker
# refuses it by its name, and nothing is written.
check_link_annotation() {
  cat >"$WORK/library.iyi" <<'IYI'
@[Link("z")]
lib LibZ
  fun zlibVersion : UInt8*
end
LibZ.zlibVersion
IYI
  rm -f "$WORK/out/library"
  # On Linux the link runs the host's cc (libc); elsewhere the tripwire still guards it.
  STAGE1_PATH="$([ "$HOST_OS" = linux ] && printf %s "$ORIGINAL_PATH")" invoke_stage1 build --prelude empty -o "$WORK/out/library" "$WORK/library.iyi"
  if [ "$HOST_OS" = linux ]; then
    [ "$RC" -eq 0 ] && [ -x "$WORK/out/library" ] && readelf -dW "$WORK/out/library" 2>/dev/null | grep -q 'NEEDED.*libz\.so' ||
      { show_failure 'the library annotation was not linked as -lz with libc'; return 1; }
    "$WORK/out/library" >/dev/null 2>&1 || { show_failure "the program linked with libz exits $?"; return 1; }
    return 0
  fi
  [ "$RC" -eq 1 ] && [ ! -e "$WORK/out/library" ] && grep -Fq 'library z' "$WORK/stderr" ||
    { show_failure 'library annotation was not refused by the linker'; return 1; }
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
    case_run "accepted options and empty prelude" check_accepted_options
    case_run "--release sets the release flag and -O 3 does not" check_release_flag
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

# A stage one that gives --release no tier builds the plain hello for it.
check_tier_regresses() {
  build_mutant || return 2
  [ "$primary_ok" -eq 1 ] || { echo "  hello baseline failed; mutation detection is unproven"; return 2; }
  mkdir -p "$WORK/mut-tier/plain" "$WORK/mut-tier/release" || return 2
  rm -f "$WORK/mut-tier/plain/hello$EXE" "$WORK/mut-tier/release/hello$EXE"
  invoke_stage1 build -o "$WORK/mut-tier/plain/hello$EXE" "$REPO/samples/iyi/hello.iyi"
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
check_windows_triple_regresses() {
  build_mutant || return 2
  [ "$primary_ok" -eq 1 ] || { echo "  hello baseline failed; mutation detection is unproven"; return 2; }
  rm -f "$WORK/out/mut-gnu$EXE"
  invoke_stage1 build -o "$WORK/out/mut-gnu$EXE" --target x86_64-pc-windows-gnu "$REPO/samples/iyi/hello.iyi"
  if [ "$RC" -eq 0 ] && [ -e "$WORK/out/mut-gnu$EXE" ]; then return 1; fi
  return 0
}

mutations_run=$((mutations_run + 1))
if prove_mutation "version banner severed from the driver" "$MUT_TARGET" \
  "puts CommandDriver.version_description" 'puts "mutated"' \
  -- check_dispatch_regresses; then
  mutations_caught=$((mutations_caught + 1))
else
  status=1
fi
if [ "$STAGE1_FLOOR" = run ]; then
  mutations_run=$((mutations_run + 1))
  if prove_mutation "build returns without compiling" "$REPO/src/compiler/command/execute.iyi" \
    '    compile(opts, opts.output_filename.as(String), config_path)' '    0' \
    -- check_build_regresses; then
    mutations_caught=$((mutations_caught + 1))
  else
    status=1
  fi
  mutations_run=$((mutations_run + 1))
  if prove_mutation "run drops the child exit status" "$REPO/src/compiler/command/execute.iyi" \
    '      return child.exit_code' '      return 0' \
    -- check_run_regresses; then
    mutations_caught=$((mutations_caught + 1))
  else
    status=1
  fi
  mutations_run=$((mutations_run + 1))
  if prove_mutation "--release is given no tier" "$REPO/src/compiler/command/execute.iyi" \
    '    config.opt_tier = OptTier::Release if opts.optimization_mode == "3"' \
    '    config.opt_tier = OptTier::None if opts.optimization_mode == "3"' \
    -- check_tier_regresses; then
    mutations_caught=$((mutations_caught + 1))
  else
    status=1
  fi
  mutations_run=$((mutations_run + 1))
  if prove_mutation "--release does not set the release flag" "$REPO/src/compiler/command/execute.iyi" \
    '    config.release = opts.optimization_mode == "3" && opts.single_module' '    config.release = false' \
    -- check_release_flag_regresses; then
    mutations_caught=$((mutations_caught + 1))
  else
    status=1
  fi
  if [ "$HOST_OS" = windows ]; then
    mutations_run=$((mutations_run + 1))
    if prove_mutation "another Windows triple is taken for this host's target" "$REPO/src/compiler/command/execute.iyi" \
      ' && target.linux? == host.linux? && target.msvc? == host.msvc?' ' && target.linux? == host.linux?' \
      -- check_windows_triple_regresses; then
      mutations_caught=$((mutations_caught + 1))
    else
      status=1
    fi
  else
    host_limited "mutation: another Windows triple is taken for this host's target: its detector builds on a Windows x86_64 host"
  fi
fi
if tripwire_fired "$WORK/tripwire.log"; then
  echo "  FAIL: an LLVM or external tool was invoked during mutation checks"
  cat "$WORK/tripwire.log"
  status=1
fi

echo "  Mutation summary: $mutations_caught/$mutations_run regressions caught"

echo
if [ "$status" -eq 0 ]; then
  echo "ALL SELFHOST STAGE ONE CHECKS PASSED"
else
  echo "SELFHOST STAGE ONE CHECKS FAILED"
fi
exit $status
